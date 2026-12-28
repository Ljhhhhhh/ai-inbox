from hashlib import sha256
from threading import Event
from uuid import uuid4

import pytest
from conftest import pair

from shiye import db, jobs, worker
from shiye.config import get_settings


def body(text, **fields):
    return {
        "id": str(uuid4()), "type": "article", "text": text,
        "captured_at": "2026-12-26T04:00:00Z", "timezone": "Asia/Taipei",
        "processing_policy": "storage_only_v1", **fields,
    }


def test_ios_expected_server_id_and_multidevice_reminders(http, mac, phone):
    health = phone("GET", "/v1/health")
    assert "ios" in health["supported_platforms"]
    code = phone("POST", "/v1/pairing/codes", expect=201)["code"]
    device_id = str(uuid4())
    claim = {"code": code, "device_id": device_id, "device_name": "iPhone", "platform": "ios",
             "timezone": "Asia/Taipei", "expected_server_id": str(uuid4()), "account_isolation": True}
    assert phone("POST", "/v1/pairing/claim", claim, expect=409)["error"]["code"] == "different_library"
    claim["expected_server_id"] = health["server_id"]
    assert phone("POST", "/v1/pairing/claim", claim, expect=201)["device"]["platform"] == "ios"
    devices = phone("GET", "/v1/devices")["devices"]
    assert {d["platform"] for d in devices if d["is_primary_reminder"]} == {"ios", "macos", "android"}
    mismatch = mac("GET", "/v1/devices", headers={"X-Shiye-Server-ID": str(uuid4())}, expect=409)
    assert mismatch["error"]["code"] == "different_library"


def test_storage_policy_survives_legacy_edits_and_a_changed_provider(http, phone, monkeypatch):
    import stubs

    ios = pair(http, "ios")
    monkeypatch.setattr(get_settings(), "embed_provider", "openai_compatible")
    monkeypatch.setattr(get_settings(), "embed_base_url", "http://127.0.0.1:1/v1")
    assert ios("GET", "/v1/capabilities")["processing_policy"] == "storage_only_v1"
    entry = body("https://example.test/real-looking-link")
    unsafe = dict(entry, processing_policy=None)
    assert ios("POST", "/v1/items", unsafe, expect=403)["error"]["code"] == "processing_blocked"
    op = str(uuid4())
    saved = ios("POST", "/v1/items", entry, op=op, expect=201)["item"]
    assert ios("POST", "/v1/items", entry, op=op, expect=201)["item"]["id"] == saved["id"]
    assert saved["processing_policy"] == "storage_only_v1" and saved["source"]["url"]
    assert saved["processing"]["state"] == "idle"
    assert phone("GET", "/v1/items/" + saved["id"])["processing_policy"] == "storage_only_v1"
    duplicate = ios("POST", "/v1/items", body(entry["text"]), expect=200)
    assert duplicate["result"] == "duplicate" and duplicate["item"]["id"] == saved["id"]
    legacy = phone("POST", "/v1/items", body(entry["text"], processing_policy=None), expect=201)["item"]
    assert legacy["id"] != saved["id"]
    assert ios("PATCH", "/v1/items/" + legacy["id"], {"base_version": 1, "body_text": "新私密内容"}, expect=403)["error"]["code"] == "processing_blocked"
    updated = phone("PATCH", "/v1/items/" + saved["id"], {"base_version": 1, "body_text": "仍受保护的正文"})
    assert updated["processing_policy"] == "storage_only_v1"
    hit = phone("GET", "/v1/search", params={"q": "仍受保护的正文", "mode": "fulltext"})
    assert not hit["hits"]
    private_idea = ios("POST", "/v1/items", body("只存下我的草稿", type="idea"), expect=201)["item"]
    with db.tx() as conn:
        assert not conn.execute("SELECT 1 FROM jobs WHERE item_id = %s", (private_idea["id"],)).fetchone()
        assert not conn.execute("SELECT 1 FROM chunks WHERE item_id = %s", (private_idea["id"],)).fetchone()
    assert phone("POST", "/v1/items/" + saved["id"] + "/reprocess", {"stage": "extract"}, expect=403)["error"]["code"] == "processing_blocked"
    assert phone("POST", "/v1/items/" + saved["id"] + "/messages", {"id": str(uuid4()), "text": "看看"}, expect=403)["error"]["code"] == "processing_blocked"
    with db.write() as conn:
        assert not conn.execute("SELECT 1 FROM chunks WHERE item_id = %s", (saved["id"],)).fetchone()
        assert not conn.execute("SELECT 1 FROM jobs WHERE item_id = %s", (saved["id"],)).fetchone()
        jobs.cancel(conn, item_id=legacy["id"])
        jobs.enqueue(conn, "extract", item_id=saved["id"], entity_id=saved["id"])
        jobs.enqueue(conn, "embed", item_id=saved["id"], entity_id=saved["id"])
    for _ in range(2):
        with db.write() as conn:
            job = jobs.claim(conn, "ios-policy-test")
        worker.execute(job, Event())
    with db.tx() as conn:
        assert {r["state"] for r in conn.execute("SELECT state FROM jobs WHERE item_id = %s", (saved["id"],))} == {"cancelled"}
    assert not stubs.Llm.calls


def attachment(kind, name, mime, data):
    return {"id": str(uuid4()), "kind": kind, "filename": name, "mime_type": mime, "byte_size": len(data),
            "sha256": sha256(data).hexdigest()}


def put(device, attachment_id, offset, data, expect=200):
    return device("PATCH", f"/v1/attachments/{attachment_id}/content", content=data, expect=expect,
                  headers={"Upload-Offset": str(offset), "Content-Type": "application/octet-stream"})


def test_storage_only_attachments_are_kept_and_never_processed(http, mac, monkeypatch):
    import stubs

    s = get_settings()
    monkeypatch.setattr(s, "stt_provider", "openai_compatible")
    monkeypatch.setattr(s, "stt_base_url", "http://127.0.0.1:1/v1")
    monkeypatch.setattr(s, "embed_provider", "openai_compatible")
    monkeypatch.setattr(s, "embed_base_url", "http://127.0.0.1:1/v1")
    ios = pair(http, "ios")
    assert ios("GET", "/v1/capabilities")["storage_only_attachments"] is True
    payloads = [("audio", "voice.aac", "audio/aac", b"synthetic-audio"),
                ("image", "private-scan.png", "image/png", b"synthetic-image"),
                ("file", "private-plan.txt", "text/plain", "只存着的文件内容".encode())]
    sent = [(attachment(kind, name, mime, data), data) for kind, name, mime, data in payloads]
    entry = body("", type=None, attachments=[a for a, _ in sent])
    thinking = dict(entry, capture_mode="think")
    assert ios("POST", "/v1/items", thinking, expect=403)["error"]["code"] == "processing_blocked"
    saved = ios("POST", "/v1/items", entry, expect=201)["item"]
    assert saved["processing_policy"] == "storage_only_v1"
    assert saved["transcription"]["state"] == "unavailable"
    assert saved["transcription"]["error"]["code"] == "processing_blocked"
    for a, data in sent:
        partial = put(ios, a["id"], 0, data[:4])
        assert partial["state"] == "pending" and partial["uploaded_bytes"] == 4
        assert put(ios, a["id"], 0, data, expect=409)["error"]["details"]["uploaded_bytes"] == 4
        assert put(ios, a["id"], 4, data[4:])["state"] == "ready"
        assert put(ios, a["id"], 4, data[4:])["state"] == "ready"
    item = mac("GET", "/v1/items/" + saved["id"])
    assert [a["state"] for a in item["attachments"]] == ["ready"] * 3
    for a, data in sent:
        r = http.get(f"/v1/attachments/{a['id']}/content", headers={"Authorization": f"Bearer {mac.token}",
                                                                   "Range": "bytes=2-5"})
        assert r.status_code == 206 and r.content == data[2:6]
    with db.tx() as conn:
        assert not conn.execute("SELECT 1 FROM jobs WHERE item_id = %s", (saved["id"],)).fetchone()
        assert not conn.execute("SELECT 1 FROM chunks WHERE item_id = %s", (saved["id"],)).fetchone()
        states = conn.execute("SELECT extract_state, extracted_text FROM attachments WHERE item_id = %s", (saved["id"],)).fetchall()
    assert {(r["extract_state"], r["extracted_text"]) for r in states} == {("not_applicable", None)}
    for q in ("private-plan", "private-scan", "只存着的文件内容"):
        assert not mac("GET", "/v1/search", params={"q": q, "mode": "fulltext"})["hits"]
    assert mac("POST", "/v1/items/" + saved["id"] + "/reprocess", {"stage": "transcribe"},
               expect=403)["error"]["code"] == "processing_blocked"

    # 即使有任务被误排，执行时也再核一次
    with db.write() as conn:
        jobs.enqueue(conn, "transcribe", item_id=saved["id"], entity_id=saved["id"])
        for a, _ in sent:
            jobs.enqueue(conn, "extract_attachment", item_id=saved["id"], entity_id=a["id"])
    for _ in range(4):
        with db.write() as conn:
            job = jobs.claim(conn, "ios-attachment-test")
        worker.execute(job, Event())
    with db.tx() as conn:
        assert {r["state"] for r in conn.execute("SELECT state FROM jobs WHERE item_id = %s", (saved["id"],))} == {"cancelled"}
    assert not stubs.Llm.calls

    mac("DELETE", "/v1/items/" + saved["id"])
    mac("POST", "/v1/items/" + saved["id"] + "/restore")
    with db.tx() as conn:
        assert not conn.execute("SELECT 1 FROM jobs WHERE item_id = %s AND state = 'queued'", (saved["id"],)).fetchone()


def test_agents_cannot_read_storage_only_records(http, mac):
    from shiye import mcp_tools
    from shiye.errors import ApiError

    ios = pair(http, "ios")
    private = ios("POST", "/v1/items", body("只给自己的话", type="idea"), expect=201)["item"]
    plain = mac("POST", "/v1/items", body("普通记录", type="idea", processing_policy=None), expect=201)["item"]
    listed = {r["id"] for r in mcp_tools.list_records()["records"]}
    assert plain["id"] in listed and private["id"] not in listed
    with pytest.raises(ApiError) as blocked:
        mcp_tools.get_record(private["id"])
    assert blocked.value.code == "processing_blocked"


def consented(text, scope, **fields):
    return body(text, processing_policy=None, processing_scope=scope, **fields)


def states(item_id):
    with db.tx() as conn:
        return {(r["kind"], r["state"]) for r in conn.execute("SELECT kind, state FROM jobs WHERE item_id = %s", (item_id,))}


def test_processing_scope_tracks_providers_without_secrets(http, monkeypatch):
    ios = pair(http, "ios")
    s = get_settings()
    first = ios("GET", "/v1/capabilities")
    assert first["processing_scope"] and {p["purpose"] for p in first["processing_providers"]} >= {"analysis", "link_fetch"}
    monkeypatch.setattr(s, "ai_base_url", s.ai_base_url.replace("://", "://user:secret@") + "?key=secret")
    assert ios("GET", "/v1/capabilities")["processing_scope"] == first["processing_scope"]
    assert "secret" not in str(ios("GET", "/v1/capabilities"))
    for name, value in (("ai_model", "another"), ("stt_provider", "openai_compatible"), ("embed_provider", "fastembed"),
                        ("social_provider", "tikhub")):
        monkeypatch.setattr(s, name, value)
        changed = ios("GET", "/v1/capabilities")["processing_scope"]
        assert changed != first["processing_scope"]
        monkeypatch.undo()
        assert ios("GET", "/v1/capabilities")["processing_scope"] == first["processing_scope"]


def test_consented_records_are_held_when_providers_change(http, monkeypatch, drain):
    import stubs

    ios = pair(http, "ios")
    s = get_settings()
    scope = ios("GET", "/v1/capabilities")["processing_scope"]
    both = body("x", processing_scope=scope)
    assert ios("POST", "/v1/items", both, expect=422)
    neither = body("x", processing_policy=None)
    assert ios("POST", "/v1/items", neither, expect=403)["error"]["code"] == "processing_blocked"

    # 同意之后、执行之前提供方变了：排过队的任务在执行处拦下
    queued = ios("POST", "/v1/items", consented("想一想这件事", scope, type="idea", capture_mode="think"), expect=201)["item"]
    assert queued["processing_scope"] == scope and queued["processing_policy"] is None
    monkeypatch.setattr(s, "ai_model", "another-model")
    stubs.Llm.calls.clear()
    drain()
    assert not stubs.Llm.calls
    reply = ios("GET", f"/v1/items/{queued['id']}/messages")["messages"][-1]
    assert reply["status"] == "failed" and reply["error"]["code"] == "processing_scope_changed" and reply["error"]["retryable"]

    # 变化之后到达的旧同意：收下内容，但不排队
    late = ios("POST", "/v1/items", consented("https://example.test/held", scope), expect=201)["item"]
    assert late["extraction"]["state"] == "failed"
    assert late["processing"]["error"]["code"] == "processing_scope_changed"
    assert not states(late["id"])
    with db.tx() as conn:
        from shiye import search
        assert not search.search(conn, "想一想这件事", for_model=True)
        assert search.search(conn, "想一想这件事")
    stale = {"id": str(uuid4()), "question": "我记过什么", "processing_scope": scope}
    assert ios("POST", "/v1/questions", stale, expect=409)["error"]["code"] == "processing_scope_changed"
    assert ios("POST", "/v1/questions", dict(stale, processing_scope=None), expect=409)
    message = {"id": str(uuid4()), "text": "接着聊"}
    assert ios("POST", f"/v1/items/{queued['id']}/messages", message, expect=409)

    current = ios("GET", "/v1/capabilities")["processing_scope"]
    path = f"/v1/items/{late['id']}/processing-consent"
    assert ios("POST", path, {"processing_scope": scope}, expect=409)["error"]["code"] == "processing_scope_changed"
    again = ios("POST", path, {"processing_scope": current})
    assert again["processing_scope"] == current and again["extraction"]["state"] == "pending"
    assert ("extract", "queued") in states(late["id"])


def test_protected_record_is_processed_only_when_asked_for_it(http, monkeypatch, drain):
    ios = pair(http, "ios")
    s = get_settings()
    monkeypatch.setattr(s, "stt_provider", "openai_compatible")
    monkeypatch.setattr(s, "stt_base_url", "http://127.0.0.1:1/v1")
    monkeypatch.setattr(s, "stt_model", "synthetic")
    voice = b"synthetic-audio"
    note = b"synthetic file content"
    sent = [attachment("audio", "voice.m4a", "audio/mp4", voice), attachment("file", "note.txt", "text/plain", note)]
    saved = ios("POST", "/v1/items", body("", type=None, attachments=sent), expect=201)["item"]
    for a, data in zip(sent, (voice, note), strict=True):
        put(ios, a["id"], 0, data)
    scope = ios("GET", "/v1/capabilities")["processing_scope"]
    other = ios("POST", "/v1/items", consented("随手一条", scope), expect=201)["item"]
    assert other["id"] != saved["id"]
    assert ios("GET", "/v1/items/" + saved["id"])["processing_policy"] == "storage_only_v1"
    assert not states(saved["id"])

    path = f"/v1/items/{saved['id']}/processing-consent"
    lifted = ios("POST", path, {"processing_scope": scope})
    assert lifted["processing_policy"] is None and lifted["processing_scope"] == scope
    assert lifted["transcription"]["state"] == "pending"
    assert {kind for kind, _ in states(saved["id"])} >= {"transcribe", "extract_attachment"}
    assert ios("POST", path, {"processing_scope": scope})["version"] == lifted["version"]


def test_ios_edits_unprotected_records_only_within_the_current_agreement(http, mac):
    ios = pair(http, "ios")
    scope = ios("GET", "/v1/capabilities")["processing_scope"]
    theirs = mac("POST", "/v1/items", body("电脑上记的", processing_policy=None), expect=201)["item"]
    path = f"/v1/items/{theirs['id']}"
    edit = {"base_version": theirs["version"], "body_text": "手机改过", "note": "备注"}
    agreed = {"X-Shiye-Processing-Scope": scope}

    assert ios("PATCH", path, edit, expect=403)["error"]["code"] == "processing_blocked"
    again = {"stage": "analyze"}
    assert ios("POST", path + "/reprocess", again, expect=403)["error"]["code"] == "processing_blocked"
    assert ios("POST", path + "/reprocess", again, headers={"X-Shiye-Processing-Scope": "stale"}, expect=409)
    stale = ios("PATCH", path, edit, headers={"X-Shiye-Processing-Scope": "stale"}, expect=409)
    assert stale["error"]["code"] == "processing_scope_changed"
    storage_only = agreed | {"X-Shiye-Processing-Policy": "storage_only_v1"}
    assert ios("PATCH", path, edit, headers=storage_only, expect=403)
    changed = ios("PATCH", path, edit, headers=agreed)
    assert changed["body_text"] == "手机改过" and changed["processing_scope"] is None

    # 合并文字同样需要授权
    conflict = mac("PATCH", path, {"base_version": theirs["version"], "body_text": "电脑旧版本的改动"}, expect=409)
    merge = f"{path}/conflicts/{conflict['error']['details']['conflict_ids'][0]}/resolve"
    merged = {"choice": "merged", "text": "合并后", "base_version": changed["version"]}
    assert ios("POST", merge, merged, expect=403)
    assert ios("POST", merge, merged, headers=agreed)["body_text"] == "合并后"


def test_attachment_content_is_served_in_ranges(http, mac):
    data = b"0123456789"
    sent = attachment("file", "a.bin", "application/octet-stream", data)
    mac("POST", "/v1/items", body("", type=None, processing_policy=None, attachments=[sent]), expect=201)
    put(mac, sent["id"], 0, data)
    path = f"/v1/attachments/{sent['id']}/content"
    part = http.get(path, headers={"Authorization": "Bearer " + mac.token, "Range": "bytes=4-7"})
    assert part.status_code == 206 and part.content == b"4567"
    assert part.headers["content-range"] == "bytes 4-7/10"
