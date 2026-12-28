"""核心接口：状态、配对、条目、附件、提醒、同步。"""
import asyncio
import time
from collections import deque
from typing import Literal
from uuid import UUID

from fastapi import Depends, Header, Query, Request
from fastapi.responses import FileResponse, HTMLResponse
from starlette.concurrency import run_in_threadpool

from . import account_ops, auth, items, login, media, privacy, quota
from . import models as m
from .auth import current_device, device_or_admin
from .config import get_settings
from .db import control_tx, current_user, multi, shared_tx, tx, write
from .errors import ApiError, not_found, unavailable
from .store import item_json, items_json, list_page, load_entities, reminders_json, snapshot_json
from .util import iso, now, plain
from .web import Op, app, operation

VERSION, CONTRACT = "1.0.0", "1.0"


# ---------- 状态 ----------
@app.get("/v1/health", response_model=m.Health, tags=["状态"])
def health():
    with shared_tx() as conn:
        r = conn.execute("SELECT value FROM meta WHERE key = 'server_id'").fetchone()
    return {"status": "ok", "service": "shiye", "version": VERSION, "contract_version": CONTRACT,
            "server_id": r["value"], "time": iso(now()), "supported_platforms": m.DEVICE_PLATFORMS,
            "login_method": "email" if multi() else "pairing"}


@app.get("/v1/ready", response_model=m.Ready, tags=["状态"])
def ready():
    from fastapi.responses import JSONResponse
    with shared_tx() as conn:
        ok = conn.execute("SELECT 1 FROM worker_heartbeat WHERE seen_at > now() - interval '60 seconds'").fetchone()
    body = {"status": "ok" if ok else "degraded", "database": "ok", "worker": "ok" if ok else "stale"}
    return JSONResponse(body, 200 if ok else 503)


@app.get("/privacy", include_in_schema=False, response_class=HTMLResponse)
def privacy_page():
    return HTMLResponse(privacy.render_html())


# ---------- 配对与设备 ----------
_attempts: dict[str, deque] = {}


def _limit(ip: str) -> None:
    t = time.monotonic()
    if len(_attempts) > 10_000:
        _attempts.clear()
    q = _attempts.setdefault(ip, deque())
    while q and t - q[0] > 60:
        q.popleft()
    if len(q) >= 10:
        raise ApiError(429, "rate_limited", "尝试过于频繁，请一分钟后再试。", retryable=True, headers={"Retry-After": "60"})
    q.append(t)


@app.post("/v1/pairing/codes", response_model=m.PairingCode, status_code=201, tags=["设备"])
def pairing_code(device: dict | None = Depends(device_or_admin)):
    with write() as conn:
        return auth.new_code(conn, device and device["id"])


@app.post("/v1/pairing/claim", response_model=m.ClaimOut, status_code=201, tags=["设备"])
def pairing_claim(b: m.ClaimIn, request: Request):
    _limit(login.client_ip(request))
    if multi() and not b.account_isolation:  # 旧客户端换账号会把上一个人的内容并进来；在认领配对码之前拒绝
        raise ApiError(409, "client_upgrade_required", "请先更新应用再登录。")
    with auth.code_user(b.code), write() as conn:
        return auth.claim(conn, b)


# ---------- 邮箱登录与账号（多用户模式） ----------
@app.post("/v1/auth/email/code", response_model=m.EmailCodeOut, status_code=202, tags=["账号"])
def email_code(b: m.EmailCodeIn, request: Request):
    login.request_code(b.email, b.invite_code, login.client_ip(request))
    return {"status": "accepted", "expires_in": int(login.CODE_TTL.total_seconds())}


@app.post("/v1/auth/email/verify", response_model=m.EmailVerifyOut, status_code=201, tags=["账号"])
def email_verify(b: m.EmailVerifyIn, request: Request):
    return login.verify(b.email, b.code, b.invite_code)


@app.get("/v1/account", response_model=m.Account, tags=["账号"])
def account(_: dict = Depends(current_device)):
    if not multi():
        raise unavailable("account", "这个服务器没有账号和额度。")
    return quota.account(current_user())


@app.post("/v1/account/delete", response_model=m.AccountDeleteOut, tags=["账号"])
def account_delete(b: m.AccountDeleteIn, _: dict = Depends(current_device)):
    if not multi():
        raise unavailable("account", "这个服务器没有账号可注销。")
    if b.confirm.strip() != "注销账号":
        raise ApiError(400, "validation_error", "请输入“注销账号”以确认注销。",
                       {"fields": [{"field": "confirm", "message": "请输入“注销账号”以确认注销。"}]})
    uid = current_user()
    with control_tx() as conn:
        u = conn.execute("SELECT email FROM users WHERE id = %s AND status = 'active'", (uid,)).fetchone()
    if not u:
        raise ApiError(401, "unauthorized", "设备令牌无效，请重新配对。")
    if u["email"] is not None:
        if not b.email or not b.email.strip():
            raise ApiError(400, "validation_error", "请输入当前账号绑定的邮箱以确认注销。",
                           {"fields": [{"field": "email", "message": "请输入当前账号绑定的邮箱以确认注销。"}]})
        try:
            normalized = login.normalize_email(b.email)
        except ApiError:
            normalized = None
        if normalized != u["email"]:
            raise ApiError(400, "validation_error", "输入的邮箱与当前账号不一致。",
                           {"fields": [{"field": "email", "message": "输入的邮箱与当前账号不一致。"}]})
    account_ops.delete_user(uid)
    return {"status": "deleted", "account_id": str(uid)}


@app.get("/v1/devices", response_model=m.DeviceList, tags=["设备"])
def devices(device: dict = Depends(current_device)):
    with tx() as conn:
        rows = conn.execute("SELECT * FROM devices ORDER BY paired_at").fetchall()
    return {"devices": [auth.device_json(d, device["id"]) for d in rows]}


@app.patch("/v1/devices/me", response_model=m.Device, tags=["设备"])
def device_patch(b: m.DevicePatch, op: Op = Depends(operation)):
    return op.run(lambda c: auth.patch_device(c, op.device, b))


@app.delete("/v1/devices/{device_id}", response_model=m.Device, tags=["设备"])
def device_revoke(device_id: UUID, op: Op = Depends(operation)):
    return op.run(lambda c: auth.revoke(c, device_id, op.device))


# ---------- 条目 ----------
@app.post("/v1/items", response_model=m.CaptureOut, status_code=201, tags=["条目"],
          responses={200: {"model": m.CaptureOut, "description": "重复链接或已存在"}})
def item_create(b: m.ItemIn, op: Op = Depends(operation)):
    return op.run(lambda c: items.capture(c, b, op.device_id, require_protection=op.storage_only), item_id=b.id)


@app.get("/v1/items", response_model=m.ItemList, tags=["条目"])
def item_list(type: m.ItemType | None = None, source_kind: str | None = None,
              archived: Literal["true", "false", "all"] = "false", trashed: bool = False, q: str | None = None,
              limit: int = Query(50, ge=1, le=200), page_token: str | None = None, _: dict = Depends(current_device)):
    with tx() as conn:
        ids, next_token = list_page(conn, item_type=type, source_kind=source_kind, archived=archived, trashed=trashed,
                                    q=q, limit=limit, page_token=page_token)
        data = items_json(conn, ids)
        c = conn.execute(
            """SELECT count(*) FILTER (WHERE NOT archived) inbox, count(*) FILTER (WHERE archived) archived,
                 count(*) FILTER (WHERE NOT archived AND type = 'article') article,
                 count(*) FILTER (WHERE NOT archived AND type = 'idea') idea,
                 count(*) FILTER (WHERE NOT archived AND type = 'task') task,
                 count(*) FILTER (WHERE NOT archived AND type = 'note') note FROM items WHERE deleted_at IS NULL""").fetchone()
    return {"items": [data[str(i)] for i in ids], "next_page_token": next_token,
            "counts": c}


@app.get("/v1/items/{item_id}", response_model=m.Item, tags=["条目"])
def item_get(item_id: UUID, _: dict = Depends(current_device)):
    with tx() as conn:
        items.get_item(conn, item_id, trashed=True)
        return item_json(conn, item_id)


@app.patch("/v1/items/{item_id}", response_model=m.Item, tags=["条目"])
def item_patch(item_id: UUID, b: m.ItemPatch, op: Op = Depends(operation)):
    return op.run(lambda c: items.patch(c, item_id, b, op.device_id, op.key,
                                        require_protection=op.storage_only, agreed_scope=op.agreed_scope), item_id=item_id)


@app.delete("/v1/items/{item_id}", response_model=m.DeleteOut, tags=["条目"])
def item_delete(item_id: UUID, remove_external_copies: bool = False, op: Op = Depends(operation)):
    return op.run(lambda c: items.delete(c, item_id, remove_external_copies, op.device_id))


@app.post("/v1/items/{item_id}/restore", response_model=m.Item, tags=["条目"])
def item_restore(item_id: UUID, op: Op = Depends(operation)):
    return op.run(lambda c: items.restore(c, item_id), item_id=item_id)


@app.put("/v1/items/{item_id}/manual-content", response_model=m.Item, tags=["条目"])
def item_manual(item_id: UUID, b: m.ManualContentIn, op: Op = Depends(operation)):
    return op.run(lambda c: items.manual_content(c, item_id, b), item_id=item_id)


@app.post("/v1/items/{item_id}/reprocess", response_model=m.Item, status_code=202, tags=["条目"])
def item_reprocess(item_id: UUID, b: m.ReprocessIn, op: Op = Depends(operation)):
    return op.run(lambda c: items.reprocess(c, item_id, b.stage, require_protection=op.storage_only,
                                             agreed_scope=op.agreed_scope), status=202, item_id=item_id)


@app.post("/v1/items/{item_id}/processing/cancel", response_model=m.Item, tags=["条目"])
def item_cancel(item_id: UUID, op: Op = Depends(operation)):
    return op.run(lambda c: items.cancel_processing(c, item_id), item_id=item_id)


@app.post("/v1/items/{item_id}/conflicts/{conflict_id}/resolve", response_model=m.Item, tags=["条目"])
def item_resolve(item_id: UUID, conflict_id: UUID, b: m.ResolveIn, op: Op = Depends(operation)):
    return op.run(lambda c: items.resolve(c, item_id, conflict_id, b,
                                           require_protection=op.storage_only, agreed_scope=op.agreed_scope), item_id=item_id)


@app.post("/v1/items/{item_id}/processing-consent", response_model=m.Item, tags=["条目"])
def item_processing_consent(item_id: UUID, b: m.ProcessingConsentIn, op: Op = Depends(operation)):
    return op.run(lambda c: items.consent_processing(c, item_id, b.processing_scope), item_id=item_id)


@app.get("/v1/items/{item_id}/snapshot", response_model=m.Snapshot, tags=["条目"])
def item_snapshot(item_id: UUID, snapshot_id: UUID | None = None, _: dict = Depends(current_device)):
    with tx() as conn:
        it = items.get_item(conn, item_id)
        row = conn.execute("SELECT * FROM snapshots WHERE id = %s AND item_id = %s",
                           (snapshot_id or it["extraction"]["snapshot_id"], item_id)).fetchone()
    if not row:
        raise not_found("原文快照")
    return snapshot_json(row)


# ---------- 附件 ----------
@app.get("/v1/attachments/{attachment_id}", response_model=m.Attachment, tags=["附件"])
def attachment_get(attachment_id: UUID, _: dict = Depends(current_device)):
    with tx() as conn:
        return plain(items.get_attachment(conn, attachment_id))


@app.patch("/v1/attachments/{attachment_id}/content", response_model=m.Attachment, tags=["附件"], openapi_extra={
    "requestBody": {"required": True, "content": {"application/octet-stream": {
        "schema": {"type": "string", "format": "binary"}}}}})
async def attachment_put(attachment_id: UUID, request: Request, upload_offset: int = Header(ge=0),
                         _: dict = Depends(current_device)):
    buf = bytearray()
    async for part in request.stream():
        buf += part
        if len(buf) > items.MAX_CHUNK:
            raise ApiError(413, "payload_too_large", "单块不能超过 8 MiB。", {"max_chunk_bytes": items.MAX_CHUNK})

    def save():
        error = None
        with write() as conn:
            try:
                return plain(items.append_chunk(conn, attachment_id, upload_offset, bytes(buf)))
            except ApiError as e:
                if not e.commit:
                    raise
                error = e
        raise error
    return await run_in_threadpool(save)


@app.get("/v1/attachments/{attachment_id}/content", tags=["附件"], response_class=FileResponse)
def attachment_download(attachment_id: UUID, _: dict = Depends(current_device)):
    with tx() as conn:
        a = items.get_attachment(conn, attachment_id)
    path = items.blob_path(attachment_id)
    if a["state"] != "ready" or not path.is_file():
        raise not_found("附件内容")
    disp = "inline" if media.is_safe_inline(a["mime_type"]) else "attachment"
    return FileResponse(path, media_type=a["mime_type"], filename=a["filename"], content_disposition_type=disp,
                        headers={"X-Content-Type-Options": "nosniff"})


@app.get("/v1/attachments/{attachment_id}/thumbnail", tags=["附件"], response_class=FileResponse)
def attachment_thumbnail(attachment_id: UUID, max_px: int = Query(480, ge=64, le=1024), _: dict = Depends(current_device)):
    with tx() as conn:
        a = items.get_attachment(conn, attachment_id)
    src = items.blob_path(attachment_id)
    if a["state"] != "ready" or a["kind"] != "image" or not src.is_file():
        raise not_found("图片缩略图")
    dst = items.thumb_path(attachment_id, max_px)
    if not dst.is_file() and not media.make_thumbnail(src, dst, max_px=max_px):
        disp = "inline" if media.is_safe_inline(a["mime_type"]) else "attachment"
        return FileResponse(src, media_type=a["mime_type"], filename=a["filename"], content_disposition_type=disp,
                            headers={"X-Content-Type-Options": "nosniff"})
    return FileResponse(dst, media_type="image/jpeg", content_disposition_type="inline",
                        headers={"X-Content-Type-Options": "nosniff"})


# ---------- 待办与提醒 ----------
@app.get("/v1/reminders", response_model=m.ReminderList, tags=["提醒"])
def reminder_list(status: str = "scheduled,due", _: dict = Depends(current_device)):
    with tx() as conn:
        return {"reminders": reminders_json(conn, "r.status = ANY(%s) AND i.deleted_at IS NULL", (status.split(","),))}


@app.put("/v1/items/{item_id}/reminder", response_model=m.Reminder, tags=["提醒"])
def reminder_put(item_id: UUID, b: m.ReminderIn, op: Op = Depends(operation)):
    return op.run(lambda c: items.set_reminder(c, item_id, b, op.device_id), item_id=item_id)


@app.delete("/v1/items/{item_id}/reminder", response_model=m.Reminder, tags=["提醒"])
def reminder_delete(item_id: UUID, base_version: int = Query(ge=1), op: Op = Depends(operation)):
    return op.run(lambda c: items.cancel_reminder(c, item_id, base_version, op.device_id), item_id=item_id)


@app.post("/v1/items/{item_id}/task-status", response_model=m.Item, tags=["提醒"])
def task_status(item_id: UUID, b: m.TaskStatusIn, op: Op = Depends(operation)):
    return op.run(lambda c: items.set_task_status(c, item_id, b.status, op.device_id), item_id=item_id)


@app.post("/v1/items/{item_id}/task-candidate/dismiss", response_model=m.Item, tags=["提醒"])
def task_candidate_dismiss(item_id: UUID, b: m.TaskCandidateDismissIn, op: Op = Depends(operation)):
    return op.run(lambda c: items.dismiss_task_candidate(c, item_id, b, op.device_id), item_id=item_id)


@app.get("/v1/voice-proposals", response_model=m.VoiceProposalList, tags=["提醒"])
def voice_proposal_list(status: str = "pending", source_item_id: UUID | None = None,
                        target_item_id: UUID | None = None, _: dict = Depends(current_device)):
    from .voice_followup import proposals_json
    where, args = ["status = ANY(%s)"], [status.split(",")]
    if source_item_id:
        where.append("source_item_id = %s"), args.append(source_item_id)
    if target_item_id:
        where.append("target_item_id = %s"), args.append(target_item_id)
    with tx() as conn:
        return {"proposals": proposals_json(conn, " AND ".join(where), tuple(args))}


@app.post("/v1/voice-proposals/{proposal_id}/select-target", response_model=m.VoiceProposal, tags=["提醒"])
def voice_proposal_select(proposal_id: UUID, b: m.VoiceProposalSelectIn, op: Op = Depends(operation)):
    from .voice_followup import select_target
    return op.run(lambda c: select_target(c, proposal_id, b.target_item_id, b.expected_proposal_revision))


@app.post("/v1/voice-proposals/{proposal_id}/apply", response_model=m.VoiceProposalApplyOut, tags=["提醒"])
def voice_proposal_apply(proposal_id: UUID, b: m.VoiceProposalApplyIn, op: Op = Depends(operation)):
    from .voice_followup import apply_proposal
    return op.run(lambda c: apply_proposal(c, proposal_id, b, op.device_id, op.key))


@app.post("/v1/voice-proposals/{proposal_id}/reject", response_model=m.VoiceProposal, tags=["提醒"])
def voice_proposal_reject(proposal_id: UUID, b: m.VoiceProposalRejectIn, op: Op = Depends(operation)):
    from .voice_followup import reject_proposal
    return op.run(lambda c: reject_proposal(c, proposal_id, b.reason, op.device_id))


@app.post("/v1/reminders/{reminder_id}/deliveries", response_model=m.Reminder, tags=["提醒"])
def reminder_delivery(reminder_id: UUID, b: m.DeliveryIn, op: Op = Depends(operation)):
    return op.run(lambda c: items.report_delivery(c, reminder_id, b, op.device_id))


# ---------- 同步 ----------
def _pull(cursor: str, limit: int, device_id) -> dict:
    with tx(repeatable=True) as conn:
        if multi() and not conn.execute("SELECT 1 FROM control.users WHERE id = %s AND status = 'active'",
                                        (current_user(),)).fetchone():
            raise ApiError(401, "unauthorized", "设备令牌无效，请重新配对。")  # 长轮询期间用户被停用
        if not conn.execute("SELECT 1 FROM devices WHERE id = %s AND revoked_at IS NULL", (device_id,)).fetchone():
            raise ApiError(401, "device_revoked", "这台设备已被撤销，请重新配对。")  # 长轮询期间被撤销
        epoch = conn.execute("SELECT value FROM meta WHERE key = 'epoch'").fetchone()["value"]
        top = conn.execute("SELECT coalesce(max(seq), 0) s FROM changes").fetchone()["s"]
        after = 0
        if cursor:
            e, _, n = cursor.rpartition(".")
            if e != epoch or not n.isdigit() or int(n) > top:
                raise ApiError(410, "cursor_expired", "同步位置已失效，请保留待传内容后重新全量同步。")
            after = int(n)
        rows = conn.execute("SELECT * FROM changes WHERE seq > %s ORDER BY seq LIMIT %s", (after, limit + 1)).fetchall()
        more, rows = len(rows) > limit, rows[:limit]
        data: dict[tuple, dict] = {}
        for t in {r["entity_type"] for r in rows}:
            ids = [r["entity_id"] for r in rows if r["entity_type"] == t and r["op"] == "upsert"]
            for k, v in load_entities(conn, t, ids).items():
                data[t, k] = v
    changes = []
    for r in rows:
        d = data.get((r["entity_type"], str(r["entity_id"])))
        if r["op"] == "upsert" and d is None:
            continue
        changes.append(plain({k: r[k] for k in ("entity_type", "entity_id", "op", "version", "merged_into", "changed_at")})
                       | {"data": d if r["op"] == "upsert" else None})
    return {"changes": changes, "next_cursor": f"{epoch}.{rows[-1]['seq'] if rows else after}", "has_more": more,
            "server_time": iso(now())}


@app.get("/v1/sync/changes", response_model=m.Changes, tags=["同步"])
async def sync_changes(request: Request, cursor: str = "", limit: int = Query(200, ge=1, le=500),
                       wait_seconds: int = Query(0, ge=0, le=25), device: dict = Depends(current_device)):
    end = time.monotonic() + wait_seconds
    while True:
        out = await run_in_threadpool(_pull, cursor, limit, device["id"])
        if out["changes"] or time.monotonic() >= end or await request.is_disconnected():
            return out
        await asyncio.sleep(1)


def limits() -> dict:
    return {"max_attachment_bytes": get_settings().max_attachment_bytes, "max_chunk_bytes": items.MAX_CHUNK,
            "max_text_chars": 200_000}
