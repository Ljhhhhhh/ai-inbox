"""多用户模式：明确没有计费的失败记 0，拿不准的保留估价；能恢复的失败保留原文并能重试。零外网、零真实模型。"""
import json
import socket
import threading
import time
import uuid
from decimal import Decimal
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest
import stubs
from pydantic import BaseModel, SecretStr
from test_login_quota import clock, control, ledger, limits, plans  # noqa: F401
from test_multi_user import User, clean, database  # noqa: F401  自建数据库与逐个测试清理
from test_social_multimodal import _json_route, _make_png, media_stub  # noqa: F401
from test_video_frames import douyin, needs_ffmpeg, use_stt

from shiye import config, db, quota, search, transcribe
from shiye.jobs import JobError
from shiye.llm import complete
from shiye.social import TikHubProvider

U = lambda: str(uuid.uuid4())  # noqa: E731
DOUYIN = "https://www.douyin.com/video/7350810998023949599"
DOUYIN_API = "/api/v1/douyin/app/v3/fetch_one_video"
TOO_LONG = "内容太长，这次没能提炼完整。原文已保留，可以稍后重试。"
TEXT = "夜班交接要核对温度和压力，记录异常并签字确认。" * 10


class Out(BaseModel):
    answer: str


class Provider(BaseHTTPRequestHandler):
    status, body, delay = 200, {}, 0.0

    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        time.sleep(Provider.delay)
        data = json.dumps(Provider.body).encode()
        try:
            self.send_response(Provider.status)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        except OSError:
            pass

    def log_message(self, *_):
        pass


@pytest.fixture
def provider():
    server = ThreadingHTTPServer(("127.0.0.1", 0), Provider)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    Provider.status, Provider.body, Provider.delay = 200, {}, 0.0
    yield f"http://127.0.0.1:{server.server_port}"
    server.shutdown()
    server.server_close()


def closed_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def settings(monkeypatch, **kw):
    for k, v in kw.items():
        monkeypatch.setattr(config.get_settings(), k, v)


def last_cost() -> Decimal:
    return ledger()[-1]["cost"]


# ---------- 计费：模型与识图 ----------
@pytest.mark.parametrize("vision", [False, True])
@pytest.mark.parametrize("mode,billed", [("unauthorized", False), ("unpaid", False), ("bad_request", False),
                                         ("rate_limited", False), ("refused", False), ("error", True), ("garbage", True),
                                         ("timeout", True)])
def test_llm_billing(http, monkeypatch, vision, mode, billed):
    settings(monkeypatch, ai_price_input=1.0, ai_price_output=2.0)
    if mode == "refused":
        settings(monkeypatch, ai_base_url=f"http://127.0.0.1:{closed_port()}/v1")
    if mode == "timeout":
        settings(monkeypatch, ai_timeout_seconds=1)
        monkeypatch.setattr(stubs.Llm, "gate", gate := threading.Event())
    monkeypatch.setattr(stubs.Llm, "mode", mode if mode not in ("refused", "timeout") else "ok")
    if mode == "garbage":  # 解析不了，而且没有用量可算
        monkeypatch.setattr("shiye.quota.tokens_cost", lambda prices, i, o: 0.0 if i < 100 else 0.03)
    a = User(http)
    with a:
        with pytest.raises(JobError):
            complete(Out, "说明", "内容", purpose="vision" if vision else "article", version="v",
                     images=[("image/png", _make_png())] if vision else None, use_vision_config=vision)
        assert (last_cost() > 0) is billed, mode
        assert a.phone("GET", "/v1/account")["used"]["daily_model_calls"] == 1  # 次数仍计
    if mode == "timeout":
        gate.set()


def test_rejected_calls_do_not_drain_the_budget(http, monkeypatch):
    """密钥配错时反复调用，月度预算一分不少。"""
    settings(monkeypatch, ai_price_input=1.0, ai_price_output=2.0)
    monkeypatch.setattr(stubs.Llm, "mode", "unauthorized")
    a = User(http)
    with a:
        for _ in range(20):
            with pytest.raises(JobError):
                complete(Out, "说明", "内容", purpose="article", version="v")
    assert sum(r["cost"] for r in ledger()) == 0 and len(ledger()) == 20


# ---------- 计费：转写、向量 ----------
CASES = [(401, False), (403, False), (429, False), (400, False), ("refused", False), (500, True), (200, True), (408, True),
         ("timeout", True)]


def aim(mode, provider) -> str:
    if mode == "refused":
        return f"http://127.0.0.1:{closed_port()}"
    if mode == "timeout":
        Provider.delay = 2.0
    else:
        Provider.status = mode  # 200：响应里没有要的字段
    return provider


@pytest.mark.parametrize("mode,billed", CASES)
def test_transcription_billing(http, monkeypatch, provider, tmp_path, mode, billed):
    settings(monkeypatch, stt_provider="openai_compatible", stt_base_url=aim(mode, provider), stt_model="w",
             stt_price_per_minute=0.006, stt_timeout_seconds=1)
    audio = tmp_path / "a.mp3"
    audio.write_bytes(b"x" * 100)
    a = User(http)
    with a:
        with pytest.raises(JobError):
            transcribe._cloud(audio, "a.mp3", "audio/mpeg", 60.0, None, None)
        assert last_cost() == (Decimal("0.006") if billed else 0)
        assert ledger()[-1]["seconds"] == 60


@pytest.mark.parametrize("mode,billed", CASES)
def test_embedding_billing(http, monkeypatch, provider, mode, billed):
    settings(monkeypatch, embed_provider="openai_compatible", embed_base_url=aim(mode, provider), embed_model="e",
             embed_price_input=1.0)
    if mode == "timeout":
        import httpx
        real = httpx.post
        monkeypatch.setattr(search.httpx, "post", lambda url, **kw: real(url, **kw | {"timeout": 1}))
    a = User(http)
    with a:
        with pytest.raises(JobError):
            search.embed(["一二三四五六七八九十"])
        assert last_cost() == (Decimal("0.00001") if billed else 0)


# ---------- 计费：TikHub ----------
@pytest.mark.parametrize("mode,billed", [(401, False), (402, False), (403, False), (429, False), (400, False), (404, False),
                                         ("refused", False), (500, True), ("timeout", True), ("body_error", True),
                                         ("not_json", True)])
def test_tikhub_billing(http, monkeypatch, media_stub, mode, billed):  # noqa: F811
    _, stub = media_stub
    settings(monkeypatch, social_price_per_call=0.01)
    if mode == "refused":
        port = closed_port()
        settings(monkeypatch, tikhub_base_url=f"http://127.0.0.1:{port}",
                 fetch_allow_private_hosts=f"127.0.0.1:{port}")
    elif mode == "timeout":
        settings(monkeypatch, social_timeout_seconds=0.001)
    elif mode == "body_error":
        stub.routes[DOUYIN_API] = _json_route({"code": 401})  # HTTP 200，对方可能已经计费
    elif mode == "not_json":
        stub.routes[DOUYIN_API] = (200, {"Content-Type": "application/json"}, b"oops")
    else:
        stub.routes[DOUYIN_API] = _json_route({"code": mode}, mode)
    if mode == "timeout":  # 连上了但迟迟没有回应
        from shiye import fetch

        def slow(*a, **kw):
            raise JobError("timeout", "页面响应超时。", retryable=True)
        monkeypatch.setattr(fetch, "get_with_options", slow)
    a = User(http)
    with a:
        with pytest.raises(JobError):
            TikHubProvider().fetch("douyin", DOUYIN)
        assert last_cost() == (Decimal("0.01") if billed else 0), mode
        assert a.phone("GET", "/v1/account")["used"]["daily_social_calls"] == 1
    if mode not in ("refused", "timeout"):  # 确实打到了替身
        assert [c for c in stub.calls if c[1].startswith(DOUYIN_API)]


def test_transport_errors_say_whether_the_request_was_sent(monkeypatch):
    import httpcore
    import httpx

    from shiye import fetch
    for cause, unbilled in ((httpx.ConnectError("x"), True), (httpx.ConnectTimeout("x"), True), (httpx.ReadTimeout("x"), False),
                            (httpx.RemoteProtocolError("x"), False), (httpcore.NetworkError("x"), False)):
        assert fetch._transport_error("network_error", "m", cause, True).unbilled is unbilled, cause
        assert fetch._transport_error("network_error", "m", cause, False).unbilled is False  # 跳转之后


# ---------- 保留原文，恢复后手动重试 ----------
def analyzed_item(a: User) -> str:
    item = a.capture("记录")["id"]
    a.phone("PUT", f"/v1/items/{item}/manual-content", {"base_version": 1, "text": TEXT})
    a.drain()
    return item


def retry(a: User, item: str) -> dict:
    a.phone("POST", f"/v1/items/{item}/reprocess", {"stage": "analyze"}, expect=202)
    a.drain()
    return a.phone("GET", f"/v1/items/{item}")


@pytest.mark.parametrize("problem,code", [("unauthorized", "ai_unauthorized"), ("unpaid", "ai_unavailable"),
                                          ("unconfigured", "ai_unavailable"), ("length", "output_truncated")])
def test_recoverable_failures_keep_the_original(http, monkeypatch, problem, code):
    settings(monkeypatch, ai_api_key=SecretStr("k"))
    base = config.get_settings().ai_base_url
    if problem == "unconfigured":
        settings(monkeypatch, ai_base_url="")
    else:
        monkeypatch.setattr(stubs.Llm, "mode", problem)
    a = User(http)
    item = analyzed_item(a)
    got = a.phone("GET", f"/v1/items/{item}")
    error = got["processing"]["error"]
    assert got["processing"]["state"] == "failed" and error["code"] == code and not error["retryable"]
    assert len(stubs.Llm.calls) == (0 if problem == "unconfigured" else 1)  # 不自动重试
    assert not a.rows("SELECT 1 FROM jobs WHERE state = 'queued' AND kind = 'analyze'")
    assert a.phone("GET", f"/v1/items/{item}/snapshot")["paragraphs"]
    assert error["message"] == (TOO_LONG if problem == "length" else "智能处理暂时不可用，内容已保存，可以稍后重试。")
    if problem == "length":
        assert last_cost() > 0  # 已经生成出来的内容要付费
    monkeypatch.setattr(stubs.Llm, "mode", "ok")
    settings(monkeypatch, ai_base_url=base)
    assert retry(a, item)["analysis"]
    assert a.phone("GET", f"/v1/items/{item}/snapshot")["paragraphs"] == []  # 成功后照旧丢弃


@pytest.mark.parametrize("mode,code", [("timeout", "ai_timeout"), ("error", "ai_failed"),
                                       ("rate_limited", "ai_rate_limited"), ("garbage", "invalid_output")])
def test_exhausted_analyze_retries_keep_original_and_allow_manual_retry(http, monkeypatch, mode, code):
    gate = None
    if mode == "timeout":
        settings(monkeypatch, ai_timeout_seconds=0.05)
        monkeypatch.setattr(stubs.Llm, "gate", gate := threading.Event())
    else:
        monkeypatch.setattr(stubs.Llm, "mode", mode)
    a = User(http)
    item = a.capture("记录")["id"]
    a.phone("PUT", f"/v1/items/{item}/manual-content", {"base_version": 1, "text": TEXT})
    if mode == "rate_limited":
        # 第一次失败仍在自动重试期内，文案可以说明稍后会重试
        a.drain()
        retrying = a.phone("GET", f"/v1/items/{item}")
        assert retrying["processing"]["state"] == "retrying" and retrying["processing"]["next_retry_at"]
        assert "稍后会重试" in retrying["processing"]["error"]["message"]
    for _ in range(4):
        a.run("UPDATE jobs SET run_at = now() WHERE state = 'queued' AND item_id = %s", item)
        a.drain()
    if gate:
        gate.set()
    got = a.phone("GET", f"/v1/items/{item}")
    error = got["processing"]["error"]
    assert got["processing"]["state"] == "failed" and got["processing"]["attempts"] == 3 and got["processing"]["next_retry_at"] is None
    assert error["code"] == code and "稍后会重试" not in error["message"] and "手动重试" in error["message"]
    assert len(stubs.Llm.calls) == 3
    assert not a.rows("SELECT 1 FROM jobs WHERE state = 'queued' AND kind = 'analyze'")
    assert a.phone("GET", f"/v1/items/{item}/snapshot")["paragraphs"]  # 重试耗尽后仍保留原文正文
    # 恢复后手动重试：提炼成功并照旧丢弃原文
    settings(monkeypatch, ai_timeout_seconds=180)
    monkeypatch.setattr(stubs.Llm, "gate", None)
    monkeypatch.setattr(stubs.Llm, "mode", "ok")
    assert retry(a, item)["analysis"]
    assert a.phone("GET", f"/v1/items/{item}/snapshot")["paragraphs"] == []


def test_purging_failed_item_deletes_kept_original(http, monkeypatch):
    from shiye import worker
    monkeypatch.setattr(stubs.Llm, "mode", "error")
    a = User(http)
    secret = "绝密夜班交接原文内容"
    item = a.capture("记录")["id"]
    a.phone("PUT", f"/v1/items/{item}/manual-content", {"base_version": 1, "text": secret * 5})
    a.drain()
    assert a.phone("GET", f"/v1/items/{item}")["processing"]["state"] == "failed"
    assert secret in json.dumps(a.phone("GET", f"/v1/items/{item}/snapshot")["paragraphs"], ensure_ascii=False)
    a.phone("DELETE", f"/v1/items/{item}")
    a.run("UPDATE items SET purge_at = now() WHERE id = %s", item)
    worker.tick()
    with a, db.tx() as c:
        assert c.execute("SELECT count(*) n FROM snapshots WHERE item_id = %s", (item,)).fetchone()["n"] == 0
        tables = [r["tablename"] for r in c.execute("SELECT tablename FROM pg_tables WHERE schemaname = current_schema()").fetchall()]
        left = [n for n in tables if c.execute(f'SELECT 1 FROM "{n}" x WHERE x::text LIKE %s LIMIT 1', (f"%{secret}%",)).fetchone()]
        assert left == []


def test_truncated_reply_is_not_called_an_extraction(http, monkeypatch):
    monkeypatch.setattr(stubs.Llm, "mode", "length")
    a = User(http)
    with a, pytest.raises(JobError) as e:
        complete(Out, "s", "u", purpose="reply", version="v")
    assert e.value.message == "内容太长，这次没能生成完整。可以稍后重试。" and not e.value.retryable


@pytest.mark.parametrize("problem", ["unauthorized", "misconfigured", "quota"])
def test_failed_attachments_can_be_retried(http, monkeypatch, problem):
    if problem == "unauthorized":
        monkeypatch.setattr(stubs.Llm, "mode", "unauthorized")
    elif problem == "misconfigured":
        settings(monkeypatch, vision_provider="broken")
    else:
        limits(daily_model_calls=0)
    a = User(http)
    item, att = U(), U()
    a.upload(item, att, _make_png())
    a.drain()
    [row] = a.rows("SELECT extract_state, extract_error FROM attachments")
    assert row["extract_state"] in ("failed", "unavailable") and row["extract_error"]["code"] in quota.RETRY_ATTACHMENT
    monkeypatch.setattr(stubs.Llm, "mode", "ok")
    settings(monkeypatch, vision_provider="auto")
    limits(daily_model_calls=100)
    a.phone("POST", f"/v1/items/{item}/reprocess", {"stage": "analyze"}, expect=202)
    a.drain()
    assert a.rows("SELECT extract_state FROM attachments")[0]["extract_state"] == "succeeded"


@needs_ffmpeg
def test_link_media_problem_never_claims_a_recording_was_saved(http, monkeypatch, media_stub):  # noqa: F811
    base, stub = media_stub
    use_stt(monkeypatch, base)
    settings(monkeypatch, stt_model="")  # 运营者配置缺失
    douyin(stub, base, "/v.mp4")
    a = User(http)
    item = a.capture(DOUYIN)["id"]
    a.drain()
    got = a.phone("GET", f"/v1/items/{item}")
    said = json.dumps([got["extraction"], got["processing"]], ensure_ascii=False)
    assert "录音已保存" not in said and "缺少" not in said, said
    with a, db.tx() as c:
        assert c.execute("SELECT count(*) n FROM items").fetchone()["n"] == 1
    assert control("SELECT count(*) n FROM usage WHERE purpose = 'transcribe'")[0]["n"] == 0
