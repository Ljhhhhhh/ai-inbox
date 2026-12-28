import hashlib
import uuid
from concurrent.futures import ThreadPoolExecutor

from conftest import MULTI, Api, pair

U = lambda: str(uuid.uuid4())  # noqa: E731


def sync(api, cursor="", **kw):
    out = []
    while True:
        r = api("GET", f"/v1/sync/changes?cursor={cursor}&limit=3")
        out += r["changes"]
        cursor = r["next_cursor"]
        if not r["has_more"]:
            return out, cursor


# ---------- 配对 ----------
def test_pairing_lifecycle(http, phone, mac):
    code = phone("POST", "/v1/pairing/codes", expect=201)["code"]
    did = U()
    body = {"code": code.lower().replace("-", " "), "device_id": did, "device_name": "x", "platform": "other", "timezone": "UTC", "account_isolation": True}
    first = http.post("/v1/pairing/claim", json=body).json()["token"]
    again = http.post("/v1/pairing/claim", json=body).json()["token"]
    Api(http, first)("GET", "/v1/devices", expect=401)
    third = Api(http, again)
    assert len(third("GET", "/v1/devices")["devices"]) == 3
    other = http.post("/v1/pairing/claim", json={**body, "device_id": U()})
    assert other.status_code == 403 and other.json()["error"]["code"] == "pairing_code_invalid"
    mac("DELETE", f"/v1/devices/{did}")
    assert third("GET", "/v1/items", expect=401)["error"]["code"] == "device_revoked"
    assert third("POST", "/v1/items", {"id": U(), "text": "x", "captured_at": "2026-12-19T01:00:00Z", "timezone": "UTC"}, expect=401)


def test_expired_code_and_rate_limit(http):
    from shiye import auth, db
    with db.write() as c:
        code = auth.new_code(c)["code"]
        c.execute("UPDATE pairing_codes SET expires_at = now() - interval '1 second'")
    b = {"code": code, "device_id": U(), "device_name": "x", "platform": "other", "timezone": "UTC", "account_isolation": True}
    assert http.post("/v1/pairing/claim", json=b).status_code == 403
    codes = [http.post("/v1/pairing/claim", json=b).status_code for _ in range(10)]
    assert codes[-1] == 429


def test_auth_required_everywhere(http):
    from shiye.main import app
    open_ = {"/v1/health", "/v1/ready", "/v1/pairing/claim", "/v1/auth/email/code", "/v1/auth/email/verify",
             "/v1/openapi.json", "/v1/docs"}
    for path, ops in app.openapi()["paths"].items():
        if path in open_:
            continue
        url = path.replace("{", "").replace("}", "")
        for k in ("item_id", "attachment_id", "reminder_id", "message_id", "question_id", "card_id", "draft_id", "device_id", "conflict_id"):
            url = url.replace(k, U())
        for method in ops:
            r = http.request(method, url, headers={"Idempotency-Key": U(), "Upload-Offset": "0"}, json={})
            assert r.status_code == 401, (method, path, r.status_code, r.text)
    admin = http.post("/v1/pairing/codes", headers={"Authorization": "Bearer test-admin-token"})
    assert admin.status_code == (401 if MULTI else 201)  # 多用户模式不接受管理令牌
    assert http.get("/v1/items", headers={"Authorization": "Bearer test-admin-token"}).status_code == 401


# ---------- 幂等与收录 ----------
def test_idempotency(phone, mac):
    b = {"id": U(), "text": "能不能用语音做交接", "captured_at": "2026-12-19T01:00:00Z", "timezone": "Asia/Taipei"}
    op = U()
    a = phone("POST", "/v1/items", b, op=op, expect=201)
    assert phone("POST", "/v1/items", b, op=op, expect=201) == a
    assert phone("POST", "/v1/items", {**b, "text": "y"}, op=op, expect=409)["error"]["code"] == "idempotency_key_reused"
    assert mac("POST", "/v1/items", b, op=op)["result"] == "exists"  # 操作 ID 按设备隔离
    r = phone.http.post("/v1/items", json=b, headers={"Authorization": f"Bearer {phone.token}"})
    assert r.status_code == 400 and r.json()["error"]["code"] == "idempotency_key_required"


def test_concurrent_retries_create_one(phone):
    b = {"id": U(), "text": "并发重发", "captured_at": "2026-12-19T01:00:00Z", "timezone": "Asia/Taipei"}
    op = U()
    with ThreadPoolExecutor(8) as ex:
        rs = list(ex.map(lambda i: phone.http.post("/v1/items", json=b, headers={
            "Authorization": f"Bearer {phone.token}", "Idempotency-Key": op if i % 2 else U()}), range(24)))
    assert {r.status_code for r in rs} <= {200, 201} and sum(r.json()["result"] == "created" for r in rs) >= 1
    assert phone("GET", "/v1/items")["counts"]["inbox"] == 1


def test_classification(capture):
    cases = {"明天下午提醒我核对试产清单": "task", "把清单发给供应商": "task", "整理供应商打样反馈": "task",
             "能不能让班长说一段话，自动整理出夜班交接清单？": "idea", "看 https://example.com/a": "article"}
    for text, typ in cases.items():
        it = capture(text)
        assert it["type"] == typ, text
        assert it["raw_text"] == text
        assert (it["source"]["kind"] == "web") == (typ == "article")
    assert capture("随便记", type="note")["type_source"] == "user"


def test_vague_time_is_only_candidate(phone, capture):
    it = capture("明天下午提醒我核对试产清单")
    c = it["task"]["candidate"]
    assert c["remind_at"] == "2026-12-20T07:00:00Z" and c["needs_confirmation"] and c["source_text"] == "明天下午"
    assert it["title"] == "核对试产清单" and it["task"]["reminder"] is None
    assert phone("GET", "/v1/reminders")["reminders"] == []


def test_duplicate_link(phone, mac, capture):
    a = capture("先看 https://example.com/p?utm_source=x&id=3#top")
    phone("PATCH", f"/v1/items/{a['id']}", {"base_version": a["version"], "read": True})
    b = {"id": U(), "url": "https://EXAMPLE.com/p?id=3", "note": "又看到了", "captured_at": "2026-12-19T02:00:00Z", "timezone": "Asia/Taipei"}
    op = U()
    r = mac("POST", "/v1/items", b, op=op)
    assert r["result"] == "duplicate" and r["item"]["id"] == a["id"] and r["item"]["capture_notes"][0]["text"] == "又看到了"
    assert r["item"]["read"] is True and phone("GET", f"/v1/items/{a['id']}")["read"] is True
    assert len(mac("POST", "/v1/items", b)["item"]["capture_notes"]) == 1  # 换了操作 ID 也不重复加附言
    gone = [c for c in sync(phone)[0] if c["entity_id"] == b["id"]]
    assert gone[0]["op"] == "delete" and gone[0]["merged_into"] == a["id"]
    assert mac("POST", "/v1/items", {**b, "id": U(), "allow_duplicate": True}, expect=201)["result"] == "created"
    assert capture("https://example.com/p?id=4")["id"] != a["id"]


def test_validation(phone):
    b = {"id": U(), "text": "x", "captured_at": "2026-12-19T01:00:00", "timezone": "Asia/Taipei"}
    e = phone("POST", "/v1/items", b, expect=422)["error"]
    assert e["details"]["fields"][0]["field"] == "captured_at"
    phone("POST", "/v1/items", {**b, "captured_at": "2026-12-19T01:00:00Z", "timezone": "Mars/X"}, expect=422)
    phone("POST", "/v1/items", {**b, "captured_at": "2026-12-19T01:00:00Z", "text": "  "}, expect=422)
    phone("POST", "/v1/items", {**b, "captured_at": "2026-12-19T01:00:00Z", "text": "", "url": "file:///etc/passwd"}, expect=422)
    phone("GET", f"/v1/items/{U()}", expect=404)


def test_capture_rejects_read(phone):
    body = {"id": U(), "text": "阅读", "captured_at": "2026-12-19T01:00:00Z", "timezone": "UTC", "read": True}
    phone("POST", "/v1/items", body, expect=422)
    assert phone("GET", "/v1/items")["items"] == []


# ---------- 编辑与冲突 ----------
def test_read_last_write_wins_and_syncs(phone, mac, capture):
    item = capture("https://example.com/read")
    assert item["read"] is False
    path = f"/v1/items/{item['id']}"
    base = {"base_version": item["version"]}

    assert phone("PATCH", path, base | {"read": True})["read"] is True
    edited = mac("PATCH", path, base | {"title": "设备上的新标题"})
    assert edited["read"] is True
    _, cursor = sync(mac)

    updated = phone("PATCH", path, base | {"read": False})
    assert updated["title"] == edited["title"] and updated["read"] is False
    assert updated["version"] == edited["version"] + 1 and updated["conflicts"] == []
    changes, _ = sync(mac, cursor)
    assert len(changes) == 1 and changes[0]["op"] == "upsert" and changes[0]["data"] == updated

    error = mac("PATCH", path, base | {"read": None}, expect=422)["error"]
    assert error["details"]["fields"][0]["field"] == "read"
    assert mac("GET", path) == updated


def test_field_merge_and_conflict_copy(phone, mac, capture):
    i = capture("原话")["id"]
    phone("PATCH", f"/v1/items/{i}", {"base_version": 1, "body_text": "手机改"})
    assert mac("PATCH", f"/v1/items/{i}", {"base_version": 1, "title": "新标题"})["version"] == 3
    op = U()
    for _ in range(2):  # 重发不产生第二份副本
        e = mac("PATCH", f"/v1/items/{i}", {"base_version": 1, "body_text": "Mac 改", "note": "一起提交"}, op=op, expect=409)["error"]
    cur = e["details"]["current"]
    assert cur["body_text"] == "手机改" and cur["note"] == "" and {c["field"]: c["text"] for c in cur["conflicts"]} == {"body_text": "Mac 改", "note": "一起提交"} and len(cur["conflicts"]) == 2
    assert cur["raw_text"] == "原话"
    assert next(c for c in reversed(sync(phone)[0]) if c["entity_id"] == i)["data"]["conflicts"]
    ids = {c["field"]: c["id"] for c in cur["conflicts"]}
    r = mac("POST", f"/v1/items/{i}/conflicts/{ids['body_text']}/resolve", {"base_version": cur["version"], "choice": "use_copy"})
    assert r["body_text"] == "Mac 改" and [c["field"] for c in r["conflicts"]] == ["note"]
    r = mac("POST", f"/v1/items/{i}/conflicts/{ids['note']}/resolve", {"base_version": r["version"], "choice": "keep_current"})
    assert r["note"] == "" and r["conflicts"] == []
    # 相同内容不算冲突
    assert phone("PATCH", f"/v1/items/{i}", {"base_version": 1, "body_text": "Mac 改"})["body_text"] == "Mac 改"
    phone("PATCH", f"/v1/items/{i}", {"base_version": 99, "title": "x"}, expect=422)
    phone("PATCH", f"/v1/items/{i}", {"base_version": 1, "title": None}, expect=422)


def test_archive_keeps_searchable(phone, capture):
    i = capture("夜班交接想法，能不能更简单")["id"]
    phone("PATCH", f"/v1/items/{i}", {"base_version": 1, "archived": True})
    assert phone("GET", "/v1/items")["items"] == []
    assert phone("GET", "/v1/items?archived=true")["items"][0]["archived_at"]
    assert phone("GET", "/v1/search?q=夜班交接")["hits"][0]["item_id"] == i


def test_cleared_body_is_not_searchable_until_rewritten(phone, capture):
    i = capture("夜班交接\n铜制校验尺放在三号柜", title="夜班交接")["id"]
    found = lambda q: [h["field"] for h in phone("GET", f"/v1/search?q={q}")["hits"]]  # noqa: E731
    assert found("铜制校验尺") == ["body"]
    x = phone("PATCH", f"/v1/items/{i}", {"base_version": 1, "body_text": ""})
    assert "铜制校验尺" in x["raw_text"]  # 原文按契约保留
    assert found("铜制校验尺") == [] and found("夜班交接") == ["title"]
    phone("PATCH", f"/v1/items/{i}", {"base_version": x["version"], "body_text": "改放五号柜"})
    assert "body" in found("改放五号柜") and found("铜制校验尺") == ["body"]


def test_upgrade_drops_indexed_text_of_cleared_bodies(phone, capture):
    from shiye import db
    cleared, kept = (capture(f"标题\n铜制校验尺 {n}", title="标题")["id"] for n in range(2))
    upgrade = (db.MIGRATIONS / "0010_cleared_body_index.sql").read_text("utf-8")
    with db.tx() as c:  # 旧版本留下的状态：正文已清空，原文片段还在索引里
        c.execute("UPDATE items SET body_text = E' \\n', body_edited = true WHERE id = %s", (cleared,))
        c.execute(upgrade)
    assert {h["item_id"] for h in phone("GET", "/v1/search?q=铜制校验尺")["hits"]} == {kept}


def test_list_pagination(phone, capture):
    ids = {capture(f"记录 {n}，也许有用")["id"] for n in range(7)}
    seen, tok = [], ""
    while True:
        r = phone("GET", "/v1/items?limit=3" + (f"&page_token={tok}" if tok else ""))
        seen += [i["id"] for i in r["items"]]
        tok = r["next_page_token"]
        if not tok:
            break
    assert len(seen) == 7 and set(seen) == ids
    phone("GET", "/v1/items?page_token=bad", expect=422)


# ---------- 附件 ----------
def upload(api, aid, data, off=0, expect=200):
    return api("PATCH", f"/v1/attachments/{aid}/content", headers={"Upload-Offset": str(off)}, content=data, expect=expect)


def test_resumable_attachment(phone, mac, capture):
    data = b"0123456789" * 1000
    aid = U()
    att = {"id": aid, "kind": "file", "filename": "../../x.bin", "mime_type": "application/octet-stream", "byte_size": len(data), "sha256": hashlib.sha256(data).hexdigest()}
    it = capture(attachments=[att])
    assert upload(phone, aid, data[:4000])["state"] == "pending"
    assert upload(phone, aid, data[:4000], expect=409)["error"]["details"]["uploaded_bytes"] == 4000
    assert mac("GET", f"/v1/attachments/{aid}")["uploaded_bytes"] == 4000
    phone("GET", f"/v1/attachments/{aid}/content", expect=404)
    assert upload(phone, aid, data[4000:], 4000)["state"] == "ready"
    assert upload(phone, aid, data[4000:], 4000)["state"] == "ready"  # 末块响应丢失后重发
    r = mac("GET", f"/v1/attachments/{aid}/content", headers={"Range": "bytes=10-19"}, expect=206)
    assert r.content == data[10:20]
    from shiye.items import blob_path
    assert blob_path(aid).is_file() and blob_path(aid).name == aid
    assert mac("GET", f"/v1/items/{it['id']}")["attachments"][0]["state"] == "ready"


def test_attachment_checksum_and_size(phone, capture):
    aid = U()
    capture(attachments=[{"id": aid, "kind": "file", "filename": "a", "mime_type": "text/plain", "byte_size": 4, "sha256": "0" * 64}])
    assert upload(phone, aid, b"abcd", expect=422)["error"]["code"] == "checksum_mismatch"
    assert phone("GET", f"/v1/attachments/{aid}")["uploaded_bytes"] == 0
    upload(phone, aid, b"abcde", expect=413)
    upload(phone, aid, b"x" * (8 * 1024 * 1024 + 1), expect=413)


# ---------- 提醒 ----------
def remind(api, i, v, at, expect=200):
    return api("PUT", f"/v1/items/{i}/reminder", {"base_version": v, "remind_at": at, "timezone": "Asia/Taipei"}, expect=expect)


def deliver(api, r, state, plan=None, expect=200):
    return api("POST", f"/v1/reminders/{r['id']}/deliveries", {"plan_version": plan or r["plan_version"], "state": state, "occurred_at": "2026-12-19T02:00:00Z"}, expect=expect)


def test_reminder_devices_are_not_exclusive(phone, mac, capture):
    """两台都响：Mac 认领提醒不会挤掉手机，关掉一台后另一台的登记照算。"""
    assert mac("PATCH", "/v1/devices/me", {"is_primary_reminder": True})["is_primary_reminder"]
    assert [d["is_primary_reminder"] for d in phone("GET", "/v1/devices")["devices"]] == [True, True]
    r = remind(phone, capture("明天下午提醒我核对试产清单")["id"], 0, "2040-01-01T07:00:00Z")
    phone("PATCH", "/v1/devices/me", {"is_primary_reminder": False})
    assert deliver(phone, r, "registered")["setup_state"] == "awaiting_device"  # 已关掉提醒的设备不算
    assert deliver(mac, r, "registered")["setup_state"] == "registered"


def test_reminder_flow(phone, mac, capture):
    i = capture("明天下午提醒我核对试产清单")["id"]
    r = remind(phone, i, 0, "2040-01-01T07:00:00Z")
    assert r["setup_state"] == "awaiting_device"
    assert deliver(mac, r, "registered")["setup_state"] == "registered"  # 手机和 Mac 都是提醒设备
    assert deliver(phone, r, "registered")["setup_state"] == "registered"
    phone("PATCH", "/v1/devices/me", {"notification_permission": "denied"})
    assert phone("GET", "/v1/reminders")["reminders"][0]["setup_state"] == "registered"  # Mac 还能响
    mac("PATCH", "/v1/devices/me", {"notification_permission": "denied"})
    assert phone("GET", "/v1/reminders")["reminders"][0]["setup_state"] == "permission_denied"
    phone("PATCH", "/v1/devices/me", {"notification_permission": "granted"})
    mac("PATCH", "/v1/devices/me", {"notification_permission": "granted"})
    r2 = remind(mac, i, 1, "2040-01-01T08:00:00Z")
    assert (r2["id"], r2["plan_version"], r2["setup_state"]) == (r["id"], 2, "awaiting_device")
    assert remind(phone, i, 1, "2040-01-01T09:00:00Z", expect=409)["error"]["details"]["current"]["remind_at"] == "2040-01-01T08:00:00Z"
    assert deliver(phone, r, "delivered", plan=1, expect=409)["error"]["code"] == "stale_plan"
    assert len(phone("GET", "/v1/reminders")["reminders"]) == 1
    done = phone("POST", f"/v1/items/{i}/task-status", {"status": "done"})
    assert done["task"]["reminder"]["status"] == "completed" and done["task"]["completed_at"]
    remind(mac, i, 2, "2040-01-02T08:00:00Z", expect=409)
    assert phone("GET", "/v1/reminders")["reminders"] == []
    assert remind(mac, i, 3, "2040-01-02T08:00:00Z", expect=409)["error"]["code"] == "invalid_state"
    phone("POST", f"/v1/items/{i}/task-status", {"status": "open"})
    assert remind(mac, i, 3, "2040-01-02T08:00:00Z")["status"] == "scheduled"
    assert [h["action"] for h in phone("GET", f"/v1/items/{i}")["task"]["reminder"]["history"]] == ["confirmed", "rescheduled", "completed", "confirmed"]


def test_due_missed_and_delivered(phone, capture):
    from shiye import db, worker
    i = capture("明天下午提醒我核对试产清单")["id"]
    r = remind(phone, i, 0, "2040-01-01T07:00:00Z")
    with db.write() as c:
        c.execute("UPDATE reminders SET remind_at = now() - interval '1 second'")
    worker.tick()
    worker.tick()
    r = phone("GET", "/v1/reminders?status=due")["reminders"][0]
    assert r["status"] == "due" and r["version"] == 2 and r["plan_version"] == 1 and r["setup_state"] == "awaiting_device"
    with db.write() as c:
        c.execute("UPDATE reminders SET remind_at = now() - interval '1 hour'")
    worker.tick()
    assert phone("GET", "/v1/reminders?status=due")["reminders"][0]["setup_state"] == "missed"
    assert deliver(phone, r, "delivered")["setup_state"] == "delivered"
    assert deliver(phone, r, "registered")["setup_state"] == "delivered"  # 迟到的登记不覆盖送达
    i2 = capture("整理清单")["id"]
    assert remind(phone, i2, 0, "2020-01-01T00:00:00Z")["status"] == "due"


def test_retype_cancels_reminder(phone, capture):
    i = capture("整理清单")["id"]
    remind(phone, i, 0, "2040-01-01T07:00:00Z")
    r = phone("PATCH", f"/v1/items/{i}", {"base_version": 1, "type": "note"})
    assert r["task"] is None and phone("GET", "/v1/reminders")["reminders"] == []


# ---------- 删除与同步 ----------
def test_delete_restore_purge(phone, mac, capture):
    from shiye import db, worker
    from shiye.items import blob_path
    data, aid, op = b"secret", U(), U()
    b = {"id": U(), "text": "明天提醒我处理绝密事项", "captured_at": "2026-12-19T01:00:00Z", "timezone": "Asia/Taipei", "attachments": [
        {"id": aid, "kind": "file", "filename": "a", "mime_type": "text/plain", "byte_size": 6, "sha256": hashlib.sha256(data).hexdigest()}]}
    i = phone("POST", "/v1/items", b, op=op, expect=201)["item"]["id"]
    upload(phone, aid, data)
    r = remind(phone, i, 0, "2040-01-01T07:00:00Z")
    phone("PATCH", f"/v1/items/{i}", {"base_version": 1, "read": True})
    mac("DELETE", f"/v1/items/{i}")
    assert phone("GET", "/v1/search?q=绝密事项")["hits"] == [] and phone("GET", "/v1/items")["items"] == []
    ch = {c["entity_id"]: c["op"] for c in sync(phone)[0]}
    assert ch[i] == "delete" and ch[r["id"]] == "delete"
    assert phone("PATCH", f"/v1/items/{i}", {"base_version": 1, "title": "x"}, expect=410)["error"]["code"] == "item_deleted"
    back = phone("POST", f"/v1/items/{i}/restore")
    assert back["read"] is True
    assert back["task"]["reminder"]["status"] == "cancelled" and phone("GET", "/v1/search?q=绝密事项")["hits"]
    mac("DELETE", f"/v1/items/{i}")
    with db.write() as c:
        c.execute("UPDATE items SET purge_at = now()")
    worker.tick()
    assert not blob_path(aid).exists()
    phone("POST", f"/v1/items/{i}/restore", expect=410)
    phone("POST", "/v1/items", b, op=op, expect=410)  # 旧操作重发也不能复活
    with db.tx() as c:
        for t in [x["tablename"] for x in c.execute("SELECT tablename FROM pg_tables WHERE schemaname = current_schema()")]:
            assert not c.execute(f"SELECT 1 FROM {t} t WHERE t::text LIKE '%%绝密%%'").fetchone(), t


def test_sync_incremental_and_epoch(phone, capture):
    from shiye import db
    a = capture("第一条也许")
    _, cur = sync(phone)
    assert sync(phone, cur)[0] == []
    phone("PATCH", f"/v1/items/{a['id']}", {"base_version": 1, "title": "改"})
    phone("PATCH", f"/v1/items/{a['id']}", {"base_version": 2, "title": "再改"})
    ch, cur2 = sync(phone, cur)
    assert len(ch) == 1 and ch[0]["data"]["title"] == "再改"
    with db.write() as c:
        c.execute("UPDATE meta SET value = 'restored' WHERE key = 'epoch'")
    assert phone("GET", f"/v1/sync/changes?cursor={cur2}", expect=410)["error"]["code"] == "cursor_expired"


def test_long_poll(phone, capture):
    import threading
    import time
    _, cur = sync(phone)
    threading.Timer(0.5, lambda: capture("等待中的变更，也许")).start()
    t = time.monotonic()
    assert phone("GET", f"/v1/sync/changes?cursor={cur}&wait_seconds=10")["changes"]
    assert time.monotonic() - t < 4


def test_hundred_mixed_operations(http, phone, mac):
    """随机重发与并发混合，收据一致，数据不丢不重。"""
    import random
    rnd = random.Random(7)
    ops = []
    for n in range(100):
        ops.append((rnd.choice([phone, mac]), {"id": U(), "text": f"混合操作编号 {n:03d} 也许", "note": f"备注{n}", "captured_at": "2026-12-19T01:00:00Z", "timezone": "Asia/Taipei"}, U()))
    sends = ops + rnd.choices(ops, k=60)
    rnd.shuffle(sends)
    with ThreadPoolExecutor(8) as ex:
        rs = list(ex.map(lambda x: x[0].http.post("/v1/items", json=x[1], headers={"Authorization": f"Bearer {x[0].token}", "Idempotency-Key": x[2]}), sends))
    assert all(r.status_code == 201 for r in rs)
    items = {c["entity_id"]: c["data"] for c in sync(pair(http, "other"))[0] if c["entity_type"] == "item"}
    assert len(items) == 100
    for _, b, _ in ops:
        assert items[b["id"]]["raw_text"] == b["text"] and items[b["id"]]["note"] == b["note"]


def test_export(phone, capture):
    import io
    import json
    import zipfile
    item = capture("导出内容也许")
    phone("PATCH", f"/v1/items/{item['id']}", {"base_version": item["version"], "read": True})
    z = zipfile.ZipFile(io.BytesIO(phone("GET", "/v1/export").content))
    [exported] = json.loads(z.read("items.json"))
    assert "导出内容" in exported["raw_text"] and exported["read"] is True


def test_unstorable_text_is_rejected_not_altered(phone):
    import json
    for bad in ("甲\\u0000乙", "甲\\ud800乙"):
        for field in ("text", "note"):
            b = {"id": U(), "text": "正常也许", "captured_at": "2026-12-19T01:00:00Z", "timezone": "Asia/Taipei"} | {field: "@"}
            r = phone.http.post("/v1/items", content=json.dumps(b).replace("@", bad), headers={
                "Authorization": f"Bearer {phone.token}", "Idempotency-Key": U(), "Content-Type": "application/json"})
            assert r.status_code == 422 and r.json()["error"]["details"]["fields"][0]["field"] == field
    assert phone("GET", "/v1/items")["items"] == []
    text = "  前导空白\n\ttab 👨‍👩‍👧 é e\u0301 \u200b 末尾 \n"
    i = U()
    phone("POST", "/v1/items", {"id": i, "text": text, "note": text, "captured_at": "2026-12-19T01:00:00Z", "timezone": "UTC"}, expect=201)
    it = phone("GET", f"/v1/items/{i}")
    assert it["raw_text"] == text and it["note"] == text
