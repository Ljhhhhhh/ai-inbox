"""独立一致性审查发现的问题，逐项防止复发。"""
import uuid

import pytest
from test_knowledge import confirm, draft, files, get, vault  # noqa: F401

U = lambda: str(uuid.uuid4())  # noqa: E731
AT = {"remind_at": "2040-01-01T01:00:00Z", "timezone": "Asia/Taipei"}


def recover(keep=True, floor=0):
    from shiye import db
    from shiye.recovery import after_restore
    with db.write() as c:
        return after_restore(c, keep, floor)


def remind(api, i, base=0, **kw):
    return api("PUT", f"/v1/items/{i}/reminder", AT | {"base_version": base} | kw)


def report(api, r, plan, state, at="2026-12-19T02:00:00Z", expect=200):
    return api("POST", f"/v1/reminders/{r['id']}/deliveries", {"plan_version": plan, "state": state, "occurred_at": at}, expect=expect)


def test_restore_raises_versions(phone, capture):
    i = capture("初始正文，也许")["id"]
    phone("PATCH", f"/v1/items/{i}", {"base_version": 1, "read": True})
    t = capture("提醒我核对")["id"]
    r = remind(phone, t)
    report(phone, r, 1, "registered")
    cur = phone("GET", "/v1/sync/changes")["next_cursor"]
    recover()
    phone("GET", f"/v1/sync/changes?cursor={cur}", expect=410)
    # 客户端在恢复前见过更高版本，离线修改仍能提交
    edited = phone("PATCH", f"/v1/items/{i}", {"base_version": 7, "body_text": "离线重要内容"})
    assert edited["body_text"] == "离线重要内容" and edited["read"] is True
    n = phone("GET", f"/v1/items/{t}")["task"]["reminder"]
    assert n["plan_version"] > 1000 and n["deliveries"] == [] and n["setup_state"] == "awaiting_device"
    for c in phone("GET", "/v1/sync/changes")["changes"]:
        if c["entity_type"] in ("item", "reminder", "settings"):
            assert c["version"] == c["data"]["version"]
    recover()  # 再次恢复仍然更高
    assert phone("GET", f"/v1/items/{t}")["task"]["reminder"]["plan_version"] > n["plan_version"]


def test_restore_revokes_devices_by_default(phone, http):
    from shiye import auth, db
    with db.write() as c:
        code = auth.new_code(c)["code"]
    assert recover(keep=False) == []
    phone("GET", "/v1/items", expect=401)
    b = {"code": code, "device_id": U(), "device_name": "x", "platform": "other", "timezone": "UTC", "account_isolation": True}
    assert http.post("/v1/pairing/claim", json=b).status_code == 403


def test_future_plan_report_is_rejected(phone, capture):
    r = remind(phone, capture("提醒我核对")["id"])
    report(phone, r, 3, "unregistered", expect=409)
    assert report(phone, r, 1, "registered")["setup_state"] == "registered"


@pytest.mark.parametrize("late", ["registered", "failed", "permission_denied", "unregistered"])
def test_delivered_is_final(phone, capture, late):
    r = remind(phone, capture("提醒我核对")["id"])
    report(phone, r, 1, "delivered", "2026-12-19T02:00:05Z")
    assert report(phone, r, 1, late, "2026-12-19T03:00:00Z")["setup_state"] == "delivered"


def test_older_report_does_not_override_newer(phone, capture):
    r = remind(phone, capture("提醒我核对")["id"])
    report(phone, r, 1, "registered", "2026-12-19T02:00:05Z")
    assert report(phone, r, 1, "failed", "2026-12-19T02:00:00Z")["setup_state"] == "registered"
    assert report(phone, r, 1, "failed", "2026-12-19T02:01:00Z")["setup_state"] == "failed"


@pytest.mark.parametrize("after", ["reminder", "done"])
def test_retranscribe_keeps_confirmed_task(phone, capture, drain, monkeypatch, after):
    from shiye import transcribe
    from shiye.config import get_settings
    said = ["明天下午三点提醒我核对试产清单"]
    monkeypatch.setattr(get_settings(), "stt_provider", "whisper_cpp")
    monkeypatch.setattr(transcribe, "transcribe", lambda *a, **k: {"text": said[0], "language": "zh", "provider": "t"})
    a = {"id": U(), "kind": "audio", "filename": "v.m4a", "mime_type": "audio/mp4", "byte_size": 3,
         "sha256": __import__("hashlib").sha256(b"abc").hexdigest(), "duration_ms": None}
    i = capture("", attachments=[a])["id"]
    phone("PATCH", f"/v1/attachments/{a['id']}/content", content=b"abc", headers={"Upload-Offset": "0"})
    drain()
    assert phone("GET", f"/v1/items/{i}")["type"] == "task"
    if after == "reminder":
        remind(phone, i)
    else:
        phone("POST", f"/v1/items/{i}/task-status", {"status": "done"})
    before = phone("GET", f"/v1/items/{i}")["task"]
    said[0] = "随便记录一下想法"
    phone("POST", f"/v1/items/{i}/reprocess", {"stage": "transcribe"}, expect=202)
    drain()
    x = phone("GET", f"/v1/items/{i}")
    assert x["type"] == "task" and x["transcription"]["text"] == said[0] and x["task"] == before
    assert before["reminder"]["status"] == "scheduled" if after == "reminder" else before["status"] == "done"


@pytest.mark.parametrize("early", [True, False])
def test_transcript_never_fills_text_the_user_left_blank(phone, capture, drain, monkeypatch, early):
    from shiye import transcribe
    from shiye.config import get_settings
    monkeypatch.setattr(get_settings(), "stt_provider", "whisper_cpp")
    monkeypatch.setattr(transcribe, "transcribe", lambda *a, **k: {"text": "机器听到的话", "language": "zh", "provider": "t"})
    ids = []
    for _ in range(2):
        a = {"id": U(), "kind": "audio", "filename": "v.m4a", "mime_type": "audio/mp4", "byte_size": 3,
             "sha256": __import__("hashlib").sha256(b"abc").hexdigest(), "duration_ms": None}
        ids.append((capture("", attachments=[a])["id"], a["id"]))
    (kept, _), (plain, _) = ids
    blank = lambda: phone("PATCH", f"/v1/items/{kept}", {"base_version": 1, "body_text": ""})  # noqa: E731
    if early:
        assert blank()["version"] == 1  # 内容没变，版本不变，其他设备的离线修改不会因此冲突
    phone("PATCH", f"/v1/items/{plain}", {"base_version": 1, "note": "只改备注"})
    for _, a in ids:
        phone("PATCH", f"/v1/attachments/{a}/content", content=b"abc", headers={"Upload-Offset": "0"})
    drain()
    if not early:
        blank()
    phone("POST", f"/v1/items/{kept}/reprocess", {"stage": "transcribe"}, expect=202)
    drain()
    x = phone("GET", f"/v1/items/{kept}")
    assert x["body_text"] == "" and x["transcription"]["text"] == "机器听到的话"
    assert phone("GET", f"/v1/items/{plain}")["body_text"] == "机器听到的话"  # 没提交正文的照常填入


def conflict(phone, mac, capture):
    i = capture("原文，也许")["id"]
    phone("PATCH", f"/v1/items/{i}", {"base_version": 1, "body_text": "手机改"})
    op, body = U(), {"base_version": 1, "body_text": "Mac 改"}
    return i, op, body, mac("PATCH", f"/v1/items/{i}", body, op=op, expect=409)["error"]


def test_resolved_conflict_does_not_come_back(phone, mac, capture):
    i, op, body, e = conflict(phone, mac, capture)
    phone("POST", f"/v1/items/{i}/conflicts/{e['details']['conflict_ids'][0]}/resolve", {"base_version": 2, "choice": "keep_current"})
    again = mac("PATCH", f"/v1/items/{i}", body, op=op, expect=409)["error"]
    assert again["code"] == "version_conflict" and again["details"] == e["details"]
    assert phone("GET", f"/v1/items/{i}")["conflicts"] == []


def test_conflict_key_cannot_carry_other_text(phone, mac, capture):
    i, op, body, _ = conflict(phone, mac, capture)
    e = mac("PATCH", f"/v1/items/{i}", body | {"body_text": "别的"}, op=op, expect=409)["error"]
    assert e["code"] == "idempotency_key_reused" and phone("GET", f"/v1/items/{i}")["conflicts"][0]["text"] == "Mac 改"


def test_rejected_patch_keeps_unconflicted_text(phone, mac, capture):
    i = capture("原文，也许")["id"]
    phone("PATCH", f"/v1/items/{i}", {"base_version": 1, "title": "手机标题"})
    e = mac("PATCH", f"/v1/items/{i}", {"base_version": 1, "title": "Mac 标题", "body_text": "很长的内容"}, expect=409)["error"]
    assert e["details"]["fields"] == ["title"] and len(e["details"]["conflict_ids"]) == 1
    x = phone("POST", f"/v1/items/{i}/conflicts/{e['details']['conflict_ids'][0]}/resolve", {"base_version": 2, "choice": "use_copy"})
    assert x["body_text"] == "很长的内容" and x["title"] == "手机标题"


def test_missing_upload_restarts_at_once(phone, capture):
    from shiye.items import blob_path
    data = b"x" * 100
    a = {"id": U(), "kind": "file", "filename": "a.bin", "mime_type": "application/octet-stream", "byte_size": 100,
         "sha256": __import__("hashlib").sha256(data).hexdigest(), "duration_ms": None}
    capture("附件", attachments=[a])
    put = lambda off, d, **k: phone("PATCH", f"/v1/attachments/{a['id']}/content", content=d, headers={"Upload-Offset": str(off)}, **k)  # noqa: E731
    put(0, data[:40])
    blob_path(a["id"]).unlink()
    assert put(40, data[40:80], expect=409)["error"]["details"]["uploaded_bytes"] == 0
    put(0, data[:40])
    with blob_path(a["id"]).open("ab") as f:
        f.write(b"tail")  # 崩溃前写入但未提交的尾部
    assert put(40, data[40:])["state"] == "ready"


def test_stale_withdraw_cannot_delete(phone, capture, drain, vault, monkeypatch):  # noqa: F811
    from shiye import db, knowledge, worker
    from shiye.jobs import Superseded
    d = draft(phone, capture("写出再撤，也许")["id"])
    confirm(phone, d)
    drain()
    phone("POST", f"/v1/knowledge/drafts/{d['id']}/withdraw", expect=202)
    with db.tx() as c:
        job = worker.claim(c, "old")
        c.execute("UPDATE jobs SET attempts = attempts + 1, worker_id = 'new' WHERE id = %s", (job["id"],))
    with pytest.raises(Superseded):
        knowledge.run_withdraw(job)
    assert len(files(vault)) == 1


def test_purge_before_withdraw_still_removes_file(phone, capture, drain, vault, monkeypatch):  # noqa: F811
    from shiye import db, items
    i = capture("机密内容，也许")["id"]
    d = draft(phone, i)
    confirm(phone, d)
    drain()
    with db.write() as c:  # 写盘后、记录前崩溃
        w = c.execute("SELECT writes FROM knowledge_drafts WHERE id = %s", (d["id"],)).fetchone()["writes"][0]
        c.execute("UPDATE knowledge_drafts SET status = 'writing', file_hashes = '{}', writes = %s WHERE id = %s",
                  (db.J([{**w, "status": "pending", "external_ref": None}]), d["id"]))
    phone("DELETE", f"/v1/items/{i}?remove_external_copies=true")
    with db.write() as c:
        items.purge(c, uuid.UUID(i))
    drain()
    assert files(vault) == [] and get(phone, d)["status"] == "withdrawn"


def test_interrupted_embedding_is_requeued(phone, capture, monkeypatch):
    import threading

    from shiye import db, processing, search
    from shiye.jobs import Superseded, enqueue
    i = uuid.UUID(capture("向量，也许")["id"])
    monkeypatch.setattr(search, "embed_model", lambda: "m")
    with db.write() as c:
        c.execute("DELETE FROM jobs")
        enqueue(c, "embed", item_id=i, entity_id=i)
    from shiye import worker
    with db.tx() as c:
        job = worker.claim(c, "t")
    stop = threading.Event()
    stop.set()
    with pytest.raises(Superseded):
        processing.run_embed(job, stop)
    with db.tx() as c:
        assert c.execute("SELECT state FROM jobs WHERE id = %s", (job["id"],)).fetchone()["state"] == "running"


def test_restoring_same_backup_twice_never_repeats_versions(phone, capture):
    import time

    from shiye import db
    t = capture("提醒我核对")["id"]
    remind(phone, t)
    seen = []
    for _ in range(2):
        with db.write() as c:  # 回到同一份备份的状态
            c.execute("UPDATE reminders SET version = 1, plan_version = 1")
            c.execute("UPDATE items SET version = 1")
        recover()
        x = phone("GET", f"/v1/items/{t}")
        seen.append((x["version"], x["task"]["reminder"]["plan_version"]))
        time.sleep(1.1)
    assert seen[1][0] > seen[0][0] and seen[1][1] > seen[0][1] and seen[1][0] < 2**31


def test_restore_after_burst_of_edits_stays_above_old_database(phone, capture):
    """首次恢复后一秒内多次修改，版本会跑到时间基准前面，再恢复同一备份仍须更高。"""
    from shiye import db
    t = capture("提醒我核对")["id"]
    remind(phone, t)
    recover()
    x = phone("GET", f"/v1/items/{t}")
    for n in range(12):
        x = phone("PATCH", f"/v1/items/{t}", {"base_version": x["version"], "note": f"第 {n} 次"})
        remind(phone, t, x["task"]["reminder"]["version"], remind_at=f"2040-01-{n + 2:02d}T01:00:00Z")
        x = phone("GET", f"/v1/items/{t}")
    old = x["version"], x["task"]["reminder"]["plan_version"]
    with db.write() as c:
        floor = c.execute("SELECT greatest((SELECT max(version) FROM changes), (SELECT max(plan_version) FROM reminders)) v").fetchone()["v"]
        c.execute("UPDATE items SET version = 1, field_versions = '{}'")  # 回到同一份备份的状态
        c.execute("UPDATE reminders SET version = 1, plan_version = 1")
    recover(floor=floor)
    y = phone("GET", f"/v1/items/{t}")
    assert y["version"] > old[0] and y["task"]["reminder"]["plan_version"] > old[1]
    # 恢复前离线留下的修改带着旧版本号，仍能提交
    assert phone("PATCH", f"/v1/items/{t}", {"base_version": old[0], "note": "离线备注"})["note"] == "离线备注"
    r = y["task"]["reminder"]
    assert report(phone, r, r["plan_version"], "registered")["setup_state"] == "registered"
    report(phone, r, old[1], "delivered", expect=409)


@pytest.mark.parametrize("keep", [True, False])
def test_queue_resumes_after_restore(phone, mac, capture, http, keep):
    from shiye import auth, db
    data = b"0123456789"
    a = {"id": U(), "kind": "file", "filename": "a.bin", "mime_type": "application/octet-stream", "byte_size": 10,
         "sha256": __import__("hashlib").sha256(data).hexdigest(), "duration_ms": None}
    i = capture("恢复前的记录，也许", attachments=[a])["id"]
    put = lambda off, d: phone("PATCH", f"/v1/attachments/{a['id']}/content", content=d, headers={"Upload-Offset": str(off)})  # noqa: E731
    put(0, data[:4])
    gone = capture("恢复前已删除，也许")["id"]
    phone("DELETE", f"/v1/items/{gone}")
    cur = phone("GET", "/v1/sync/changes")["next_cursor"]
    recover(keep)
    op, b = U(), {"id": U(), "text": "离线队列里的记录，也许", "captured_at": "2026-12-19T01:00:00Z", "timezone": "Asia/Taipei"}
    if not keep:
        for d in (phone, mac):
            assert d("GET", f"/v1/sync/changes?cursor={cur}", expect=401)["error"]["code"] == "device_revoked"
            e = d("POST", "/v1/items", b, op=op, expect=401)["error"]
            assert e["code"] == "device_revoked" and not e["retryable"]
            with db.write() as c:
                code = auth.new_code(c)["code"]
            r = http.post("/v1/pairing/claim", json={"code": code, "device_id": d.device_id, "device_name": "x", "platform": "other", "timezone": "UTC", "account_isolation": True})
            d.token = r.json()["token"]
    for d in (phone, mac):
        assert d("GET", f"/v1/sync/changes?cursor={cur}", expect=410)["error"]["code"] == "cursor_expired"
    phone("POST", "/v1/items", b, op=op, expect=201)  # 401 没有占用操作 ID
    assert phone("GET", f"/v1/attachments/{a['id']}")["uploaded_bytes"] == 4
    assert put(4, data[4:])["state"] == "ready"
    ch = {c["entity_id"]: c["op"] for c in mac("GET", "/v1/sync/changes")["changes"]}
    assert ch[i] == ch[b["id"]] == "upsert" and ch[gone] == "delete"
    phone("PATCH", f"/v1/items/{gone}", {"base_version": 1, "title": "x"}, expect=410)


def test_revoking_one_device_leaves_others_and_its_queue_intact(phone, mac, capture, http):
    i = capture("共同的记录，也许")["id"]
    cur = mac("GET", "/v1/sync/changes")["next_cursor"]
    phone("DELETE", f"/v1/devices/{mac.device_id}")
    queue = [("PATCH", f"/v1/items/{i}", {"base_version": 1, "note": "Mac 离线备注"}, U(), 200),
             ("POST", "/v1/items", {"id": U(), "text": "Mac 离线收录，也许", "captured_at": "2026-12-19T01:00:00Z", "timezone": "Asia/Taipei"}, U(), 201)]
    for m, path, b, op, _ in queue:
        assert mac(m, path, b, op=op, expect=401)["error"]["code"] == "device_revoked"
    capture("手机继续收录，也许")
    assert phone("GET", f"/v1/sync/changes?cursor={cur}")["changes"]
    code = phone("POST", "/v1/pairing/codes", expect=201)["code"]
    r = http.post("/v1/pairing/claim", json={"code": code, "device_id": mac.device_id, "device_name": "x", "platform": "macos", "timezone": "UTC", "account_isolation": True})
    mac.token = r.json()["token"]
    for m, path, b, op, ok in queue:
        mac(m, path, b, op=op, expect=ok)
    assert len([c for c in mac("GET", f"/v1/sync/changes?cursor={cur}")["changes"] if c["entity_type"] == "item"]) == 3
