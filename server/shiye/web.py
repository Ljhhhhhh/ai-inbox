"""应用外壳：错误格式、请求编号、幂等写入。"""
import logging
import time
from contextlib import asynccontextmanager
from uuid import UUID, uuid4

import psycopg
from fastapi import Depends, FastAPI, Header, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from psycopg_pool import PoolTimeout
from starlette.concurrency import run_in_threadpool
from starlette.datastructures import Headers
from starlette.exceptions import HTTPException

from . import models as m
from .auth import current_device, library_id, token_user
from .db import J, check_mode, close_pool, multi, tx, use_user, write
from .errors import ApiError
from .util import digest

log = logging.getLogger("shiye.api")


@asynccontextmanager
async def lifespan(_: FastAPI):
    from . import mcp_app
    try:
        await run_in_threadpool(check_mode)
    except SystemExit as e:  # SystemExit 穿过事件循环会丢掉原因
        raise RuntimeError(str(e)) from None
    async with mcp_app.running():
        yield
    close_pool()


def error(request: Request, status: int, code: str, message: str, details: dict | None = None, retryable: bool = False,
          headers: dict | None = None) -> JSONResponse:
    rid = getattr(request.state, "request_id", str(uuid4()))
    return JSONResponse({"error": {"code": code, "message": message, "retryable": retryable, "details": details or {},
                                   "request_id": rid}}, status, {"X-Request-Id": rid, **(headers or {})})


ERRORS = {s: {"model": m.ErrorOut} for s in (400, 401, 403, 404, 409, 410, 413, 422, 429, 503)}
app = FastAPI(title="拾页 API", version="1.0.0", lifespan=lifespan, docs_url="/v1/docs", redoc_url=None,
              openapi_url="/v1/openapi.json", responses=ERRORS)


class UserContext:
    """多用户模式：按令牌里的用户编号设置本次请求的当前用户。只解析不认证，认证在 auth 里。

    同步依赖在线程池里设置的 contextvar 传不到接口函数，所以放在纯 ASGI 中间件里。"""

    def __init__(self, inner):
        self.inner = inner

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http" or not multi():
            return await self.inner(scope, receive, send)
        token = (Headers(scope=scope).get("authorization") or "").partition(" ")[2].strip()
        with use_user(token_user(token)):
            await self.inner(scope, receive, send)


app.add_middleware(UserContext)


@app.middleware("http")
async def request_id(request: Request, call_next):
    request.state.request_id = str(uuid4())
    t = time.monotonic()
    try:
        resp = await call_next(request)
    except Exception:
        log.exception("unhandled request_id=%s", request.state.request_id)
        resp = error(request, 500, "internal_error", "服务器处理出错，请稍后重试。", retryable=True)
    resp.headers.setdefault("X-Request-Id", request.state.request_id)
    resp.headers["Cache-Control"] = "no-store"
    resp.headers["X-Content-Type-Options"] = "nosniff"
    # 只记录路由模板，不记录查询词、正文或令牌
    route = request.scope.get("route")
    log.info("%s %s %s %dms request_id=%s", request.method, getattr(route, "path", "-"), resp.status_code,
             (time.monotonic() - t) * 1000, request.state.request_id)
    return resp


@app.exception_handler(ApiError)
def _api(request: Request, e: ApiError):
    return error(request, e.status, e.code, e.message, e.details, e.retryable, e.headers)


@app.exception_handler(RequestValidationError)
def _val(request: Request, e: RequestValidationError):
    fields = [{"field": ".".join(str(x) for x in d["loc"][1:]) or str(d["loc"][0]),
               "message": d["msg"].removeprefix("Value error, ")} for d in e.errors()]
    if any(f["field"].lower() == "idempotency-key" for f in fields):
        return error(request, 400, "idempotency_key_required", "写操作需要 Idempotency-Key，值为 UUID。")
    return error(request, 422, "validation_error", "请求内容不符合要求。", {"fields": fields})


@app.exception_handler(HTTPException)
def _http(request: Request, e: HTTPException):
    code = {404: "not_found", 405: "method_not_allowed"}.get(e.status_code, "http_error")
    return error(request, e.status_code, code, "请求的地址或方法不存在。")


@app.exception_handler(psycopg.OperationalError)
@app.exception_handler(PoolTimeout)
def _db(request: Request, e: Exception):
    log.error("database unavailable request_id=%s type=%s", request.state.request_id, type(e).__name__)
    return error(request, 503, "database_unavailable", "数据库暂时不可用，请稍后重试。", retryable=True,
                 headers={"Retry-After": "5"})


class Op:
    """一次写操作。业务写入与幂等记录在同一事务提交。"""

    def __init__(self, request: Request, key: UUID, device: dict, raw: bytes):
        self.request, self.key, self.device = request, key, device
        import json
        try:
            body = json.loads(raw) if raw else None
        except ValueError:
            body = None
        q = sorted(request.query_params.multi_items())
        self.storage_only = device["platform"] == "ios" or request.headers.get("X-Shiye-Processing-Policy") == "storage_only_v1"
        parts = [request.method, request.url.path, q, body]
        self.agreed_scope = request.headers.get("X-Shiye-Processing-Scope")  # 授权信息，不进幂等指纹
        if request.headers.get("X-Shiye-Processing-Policy") == "storage_only_v1":
            parts.append("storage_only_v1")
            self.agreed_scope = None
        self.hash = digest(parts)

    @property
    def device_id(self) -> UUID:
        return self.device["id"]

    def _seen(self, conn):
        r = conn.execute("SELECT * FROM idempotency WHERE device_id = %s AND key = %s",
                         (self.device_id, self.key)).fetchone()
        if r and r["request_hash"] != self.hash:
            raise ApiError(409, "idempotency_key_reused", "同一操作 ID 对应了不同的请求内容。")
        return r

    def run(self, fn, *, status: int = 200, item_id=None, prepare=None, after=None) -> JSONResponse:
        """fn(conn[, prepared]) 返回响应体，或 (状态码, 响应体)。prepare 在加锁前执行，after 在提交后补充响应。"""
        replay = False
        with tx() as conn:
            seen = self._seen(conn)
        prepared = prepare() if prepare and not seen else None
        caught = None
        with write() as conn:
            expected = self.request.headers.get("X-Shiye-Server-ID")
            if expected and expected != library_id(conn):
                raise ApiError(409, "different_library", "服务器资料库与确认的资料库不同。")
            seen = self._seen(conn)
            if seen:
                status, body, replay = seen["status"], seen["body"], True
                if status >= 400:
                    e = body["error"]
                    raise ApiError(status, e["code"], e["message"], e["details"], headers={"Idempotent-Replay": "true"})
            else:
                # 撤销与写入并发时，以锁内状态为准
                if conn.execute("SELECT 1 FROM devices WHERE id = %s AND revoked_at IS NULL",
                                (self.device_id,)).fetchone() is None:
                    raise ApiError(401, "device_revoked", "这台设备已被撤销，请重新配对。")
                try:
                    body = fn(conn, prepared) if prepare else fn(conn)
                except ApiError as e:
                    if not e.commit:
                        raise
                    caught = e  # 已保存冲突副本，记下结果，重发不会再产生一份
                    conn.execute("INSERT INTO idempotency (device_id, key, request_hash, status, body, item_id) "
                                 "VALUES (%s,%s,%s,%s,%s,%s)", (self.device_id, self.key, self.hash, e.status, J(
                                     {"error": {"code": e.code, "message": e.message, "details": e.details}}), item_id))
                else:
                    if isinstance(body, tuple):
                        status, body = body
                    conn.execute("INSERT INTO idempotency (device_id, key, request_hash, status, body, item_id) "
                                 "VALUES (%s,%s,%s,%s,%s,%s)",
                                 (self.device_id, self.key, self.hash, status, J(body), item_id))
        if caught:
            raise caught
        if after:
            body = after(body)
        return JSONResponse(body, status, {"Idempotent-Replay": "true"} if replay else None)


async def operation(request: Request,
                    idempotency_key: UUID = Header(description="操作 ID，重试时保持不变"),
                    device: dict = Depends(current_device)) -> Op:
    return Op(request, idempotency_key, device, await request.body())
