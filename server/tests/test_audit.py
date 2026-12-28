"""独立安全审查发现的问题，逐项防止复发。"""
import io
import json
import re
import threading
import time
import tracemalloc
import uuid
import zipfile

import pytest
import stubs
from test_knowledge import confirm, draft, files, get, vault  # noqa: F401

U = lambda: str(uuid.uuid4())  # noqa: E731


def purge(i):
    from shiye import db, items
    with db.write() as c:
        items.purge(c, uuid.UUID(i))


def test_revoked_device_cannot_reuse_codes(http, phone):
    from shiye import auth, db
    with db.write() as c:
        code = auth.new_code(c)["code"]
    body = {"code": code, "device_id": U(), "device_name": "x", "platform": "other", "timezone": "UTC", "account_isolation": True}
    tok = http.post("/v1/pairing/claim", json=body).json()["token"]
    issued = http.post("/v1/pairing/codes", headers={"Authorization": f"Bearer {tok}"}).json()["code"]
    phone("DELETE", f"/v1/devices/{body['device_id']}")
    assert http.post("/v1/pairing/claim", json=body).status_code == 403
    assert http.post("/v1/pairing/claim", json=body | {"code": issued}).status_code == 403


def test_long_poll_ends_on_revoke(http, phone, mac, capture):
    cur = mac("GET", "/v1/sync/changes")["next_cursor"]
    box = {}
    t = threading.Thread(target=lambda: box.update(r=http.get(f"/v1/sync/changes?cursor={cur}&wait_seconds=10",
                                                             headers={"Authorization": f"Bearer {mac.token}"})))
    t.start()
    time.sleep(0.3)
    phone("DELETE", f"/v1/devices/{mac.device_id}")
    capture("撤销之后的内容")
    t.join(12)
    assert box["r"].status_code == 401 and "撤销之后的内容" not in box["r"].text


@pytest.mark.parametrize("path", ["a/b/blob/main/../../../../../user", "../user", "a/b/blob/main/%2e%2e/%2e%2e/user",
                                  "a/b/blob/main/x%2f..%2f..%2fuser", "a%2fb/c", "a/b/blob/../x"])
def test_github_path_cannot_leave_repo(path, monkeypatch):
    from shiye import fetch
    from shiye.jobs import JobError
    monkeypatch.setattr(fetch, "get", lambda *a, **k: pytest.fail("不应发出请求"))
    with pytest.raises(JobError):
        fetch.fetch("https://github.com/" + path)


def test_github_file_path_is_quoted_once(monkeypatch):
    from shiye import fetch
    seen = []
    monkeypatch.setattr(fetch, "get", lambda u, h=None: seen.append(u) or (200, {}, "# 标题\n\n正文".encode(), u))
    fetch.fetch("https://github.com/a/b.c/blob/main/docs/%E8%AF%B4%E6%98%8E%20%231.md")
    assert seen[0].endswith("/repos/a/b.c/contents/docs/%E8%AF%B4%E6%98%8E%20%231.md?ref=main")


def test_token_is_bound_to_origin():
    from shiye.fetch import _origin
    assert _origin("https://api.github.com/x") == _origin("https://API.github.com:443/y")
    assert len({_origin(u) for u in ("https://a.com", "http://a.com", "https://a.com:8443", "https://b.com")}) == 4


def test_gzip_is_bounded(web):
    from shiye import fetch
    from shiye.jobs import JobError
    assert "交接单只留未闭环" in fetch.get(web + "/gzip")[2].decode()
    stubs.bomb()  # 替身与被测代码同进程，先生成数据再计量
    tracemalloc.start()
    try:
        with pytest.raises(JobError, match="unsupported_content"):
            fetch.get(web + "/gzip-bomb")
        assert tracemalloc.get_traced_memory()[1] < 40 << 20
    finally:
        tracemalloc.stop()
    with pytest.raises(JobError, match="network_error"):
        fetch.get(web + "/gzip-cut")


@pytest.mark.parametrize("remove", ["true", "false"])
def test_delete_stops_pending_external_write(phone, capture, drain, vault, remove):  # noqa: F811
    i = capture("删除后不应写出，也许")["id"]
    d = draft(phone, i)
    confirm(phone, d)
    phone("DELETE", f"/v1/items/{i}?remove_external_copies={remove}")
    drain()
    assert files(vault) == [] and get(phone, d)["status"] == "withdrawn"
    phone("POST", f"/v1/knowledge/drafts/{d['id']}/retry", expect=409)


def test_deleted_source_cannot_be_confirmed(phone, capture, drain, vault):  # noqa: F811
    i = capture("写出一次，也许")["id"]
    d = draft(phone, i)
    confirm(phone, d)
    drain()
    phone("DELETE", f"/v1/items/{i}")
    d = get(phone, d)
    d = phone("PATCH", f"/v1/knowledge/drafts/{d['id']}", {"base_version": d["version"], "text": "改后"})
    confirm(phone, d, expect=409)
    purge(i)
    assert get(phone, d)["text"] == ""


def test_stripping_relation_keeps_tombstone(phone, capture, drain, web):
    a = capture("夜班交接能不能用语音，未闭环的事项由谁负责复查")["id"]
    b = capture(url=web + "/article")["id"]
    drain()
    assert phone("GET", f"/v1/items/{b}")["analysis"]["relations"][0]["item_id"] == a
    phone("DELETE", f"/v1/items/{b}")
    phone("DELETE", f"/v1/items/{a}")
    assert {c["entity_id"]: c["op"] for c in phone("GET", "/v1/sync/changes")["changes"]}[b] == "delete"
    purge(b)
    capture("复活", id=b, api=lambda *x, expect, **k: {"item": phone(*x, expect=410, **k)})
    phone("POST", f"/v1/items/{a}/restore")
    assert phone("GET", f"/v1/items/{a}")["id"] == a


def test_question_ignores_item_deleted_while_searching(phone, capture, drain, monkeypatch):
    from shiye import search
    i = capture("夜班交接口令是蓝鲸九号")["id"]
    q = phone("POST", "/v1/questions", {"id": U(), "question": "夜班交接口令是什么？"}, expect=202)
    real, calls = search.search, []

    def hooked(*a, **k):
        out = real(*a, **k)
        if not calls:
            calls.append(1)
            t = threading.Thread(target=lambda: phone("DELETE", f"/v1/items/{i}"))
            t.start()
            t.join()
        return out
    monkeypatch.setattr(search, "search", hooked)
    drain()
    r = phone("GET", f"/v1/questions/{q['id']}")
    assert calls and r["status"] == "succeeded" and r["grounded"] is False and "蓝鲸" not in json.dumps(r, ensure_ascii=False)
    assert not stubs.Llm.calls


def test_invalidated_question_is_not_revived(phone, capture, drain):
    from shiye import db, processing, worker
    from shiye.jobs import Superseded
    q = phone("POST", "/v1/questions", {"id": U(), "question": "交接？"}, expect=202)["id"]
    with db.tx() as c:
        job = worker.claim(c, "test")
    with db.write() as c:
        c.execute("UPDATE questions SET status = 'invalidated' WHERE id = %s", (q,))
    with pytest.raises(Superseded):
        processing.mark_running(job)


def test_purge_leaves_no_content(phone, capture, drain, web):
    from shiye import db
    i = capture("绝密甲 " + web + "/article")["id"]
    capture("", url=web + "/article?utm_source=x", expect=200)  # 合并响应含完整条目
    msg = U()
    phone("POST", f"/v1/items/{i}/messages", {"id": msg, "text": "绝密乙"}, expect=202)
    d = phone("POST", "/v1/knowledge/drafts", {"id": U(), "targets": ["obsidian"], "source": {"message_id": msg}}, expect=201)
    phone("POST", f"/v1/knowledge/drafts/{d['id']}/cancel")
    t = capture("绝密丙", type="task")["id"]
    card = next(c for c in phone("GET", "/v1/review/today")["cards"] if c["items"][0]["item_id"] == t)["id"]
    phone("POST", f"/v1/review/cards/{card}/action", {"action": "dismiss"})
    other = capture("其他记录，也许")["id"]
    qid = U()
    phone("POST", "/v1/questions", {"id": qid, "question": "绝密丁？"}, expect=202)
    phone("DELETE", f"/v1/questions/{qid}")
    op = U()
    gone = phone("DELETE", f"/v1/items/{i}", op=op)
    phone("DELETE", f"/v1/items/{t}")
    phone("POST", f"/v1/review/cards/{card}/action", {"action": "snooze", "until": "2020-01-01T00:00:00Z"}, expect=404)
    z = zipfile.ZipFile(io.BytesIO(phone("GET", "/v1/export").content))
    assert not any("绝密" in z.read(n).decode("utf-8", "ignore") for n in z.namelist())
    purge(i)
    purge(t)
    with db.tx() as c:
        tables = [r["tablename"] for r in c.execute("SELECT tablename FROM pg_tables WHERE schemaname = current_schema()").fetchall()]
        left = [n for n in tables if c.execute(f'SELECT 1 FROM "{n}" x WHERE x::text LIKE %s LIMIT 1', ("%绝密%",)).fetchone()]
        assert left == []
        assert c.execute("SELECT 1 FROM idempotency WHERE item_id = %s", (other,)).fetchone()  # 无关记录不受影响
    assert phone("DELETE", f"/v1/items/{i}", op=op)["deleted_at"] == gone["deleted_at"]  # 删除回执仍可重放


def test_retry_after_failed_withdraw_continues_withdraw(phone, capture, drain, vault):  # noqa: F811
    from shiye import db
    d = draft(phone, capture("先写后撤，也许")["id"])
    confirm(phone, d)
    drain()
    files(vault)[0].unlink()
    err = {"code": "target_error", "message": "x", "retryable": True}
    with db.write() as c:
        w = c.execute("SELECT writes FROM knowledge_drafts WHERE id = %s", (d["id"],)).fetchone()["writes"][0]
        c.execute("UPDATE knowledge_drafts SET status = 'partial', targets = '{obsidian,basic_memory}', writes = %s WHERE id = %s",
                  (db.J([{**w, "status": "withdrawn"}, {**w, "target": "basic_memory", "external_ref": None, "status": "pending", "error": err}]), d["id"]))
    r = phone("POST", f"/v1/knowledge/drafts/{d['id']}/retry", expect=202)
    assert r["status"] == "withdrawing"
    drain()
    assert files(vault) == []


def test_symlinks_in_vault(phone, capture, vault):  # noqa: F811
    from shiye.knowledge import ObsidianTarget, TargetError
    diary = vault / "私密日记.md"
    diary.write_text("日记 交接")
    (vault / "拾页").mkdir()
    (vault / "拾页" / "联动.md").symlink_to("../私密日记.md")
    (vault / "断链.md").symlink_to("没有.md")
    t = ObsidianTarget()
    for f in (lambda: t.read("拾页/联动.md"), lambda: t.delete("拾页/联动.md", "日记 交接"), lambda: t.write("拾页/联动.md", "x", "日记 交接"),
              lambda: t.read("../x.md"), lambda: t.read("拾页/../私密日记.md")):
        with pytest.raises(TargetError):
            f()
    assert diary.read_text() == "日记 交接"
    r = phone("GET", "/v1/knowledge/lookup?q=交接")
    assert [x["path"] for x in r["results"]] == ["私密日记.md"]


def test_basic_memory_arguments_are_not_options(monkeypatch):
    from shiye import proc
    from shiye.knowledge import BasicMemoryTarget
    seen = []
    monkeypatch.setattr(proc, "run", lambda argv, **k: seen.append(argv) or (0, '{"results": []}', ""))
    t = BasicMemoryTarget()
    t.search("--project=other", 5)
    t._read("-x.md")
    assert [a[-2:] for a in seen] == [["--", "--project=other"], ["--", "-x.md"]]


@pytest.mark.parametrize("quotes,points", [([{"n": 1, "quote": "夜班"}], []), ([{"n": 1, "quote": "夜班"}], [{"text": "x", "kind": "source", "citations": [2]}])])
def test_answer_must_cite_verified_quote(phone, capture, drain, monkeypatch, quotes, points):
    capture("夜班交接只留未闭环事项，写明负责人")
    monkeypatch.setattr(stubs, "reply", lambda p, u: {"answerable": True, "answer": "编造的回答。[2]", "points": points, "quotes": quotes, "gap": None})
    q = phone("POST", "/v1/questions", {"id": U(), "question": "夜班交接要核对什么？"}, expect=202)["id"]
    for _ in range(40):
        drain()
        if (r := phone("GET", f"/v1/questions/{q}"))["status"] == "failed":
            break
        time.sleep(0.05)
    assert r["error"]["code"] == "ungrounded_output" and r["answer"] is None


@pytest.mark.parametrize("quote", ["“ ”", "。", "好", "  "])
def test_blank_decision_is_not_a_decision(phone, capture, drain, monkeypatch, quote):
    i = capture("好。能不能用语音交接？")["id"]
    monkeypatch.setattr(stubs, "reply", lambda p, u: {"assumptions": [], "risks": [], "experiment": "试一周", "decision_quote": quote})
    phone("POST", f"/v1/items/{i}/skill", {"skill_id": "conclusion", "reply_id": U()}, expect=202)
    drain()
    assert phone("GET", f"/v1/items/{i}/messages")["messages"][-1]["structured"]["decision"] is None


def test_relations_can_be_turned_off(phone, capture, drain, web):
    capture("夜班交接能不能用语音，未闭环的事项由谁负责复查")
    phone("PATCH", "/v1/settings", {"base_version": phone("GET", "/v1/settings")["version"], "relations_enabled": False})
    try:
        i = capture(url=web + "/article")["id"]
        drain()
        assert phone("GET", f"/v1/items/{i}")["analysis"]["relations"] == []
        assert not any(re.search("能不能用语音", m["content"]) for c in stubs.Llm.calls for m in c["messages"])
    finally:
        phone("PATCH", "/v1/settings", {"base_version": phone("GET", "/v1/settings")["version"], "relations_enabled": True})
