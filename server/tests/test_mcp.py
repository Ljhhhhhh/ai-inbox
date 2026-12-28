"""用 SDK 自带的客户端经真实 HTTP 走协议。"""
import json
import logging
import re
import threading
import time
import uuid
from contextlib import contextmanager
from datetime import datetime, timedelta

import anyio
import httpx2
import pytest
import stubs
import uvicorn
from conftest import free_port, startable, user_args
from fastapi.testclient import TestClient
from mcp import Client
from mcp.client.streamable_http import streamable_http_client

from shiye import auth, db, processing
from shiye.config import get_settings


@contextmanager
def live():
    from shiye.main import app
    port = free_port()
    srv = uvicorn.Server(uvicorn.Config(app, host="127.0.0.1", port=port, log_level="warning"))
    t = threading.Thread(target=srv.run)
    with startable():
        t.start()
        while not srv.started:
            time.sleep(0.02)
    try:
        yield f"http://127.0.0.1:{port}"
    finally:
        srv.should_exit = True
        t.join(10)


@pytest.fixture
def base(monkeypatch):
    monkeypatch.setattr(get_settings(), "mcp_enabled", True)
    with live() as url:
        yield url


def agent(access="read"):
    with db.write() as c:
        return auth.new_agent(c, "Claude Code", access)


def talk(url, token, fn, mode="auto"):
    async def go():
        async with httpx2.AsyncClient(headers={"Authorization": f"Bearer {token}"}, timeout=20) as h:
            async with Client(streamable_http_client(url + "/mcp", http_client=h), mode=mode) as c:
                return await fn(c)
    return anyio.run(go)


READ_TOOLS = ["search_records", "list_records", "get_record"]


@pytest.mark.parametrize("mode,version", [("auto", "2026-07-28"), ("legacy", "2025-11-25")])
def test_search_both_protocols(base, capture, mode, version):
    item = capture("夜班交接只留未闭环事项")

    async def fn(c):
        r = await c.call_tool("search_records", {"query": "夜班交接"})
        return c.protocol_version, [t.name for t in (await c.list_tools()).tools], r
    v, tools, r = talk(base, agent(), fn, mode)
    assert v == version and tools == READ_TOOLS
    assert not r.is_error and r.structured_content["hits"][0]["item_id"] == item["id"]


@pytest.mark.parametrize("mode", ["auto", "legacy"])
def test_access_levels(base, mode):
    async def fn(c):
        return (await c.list_tools()).tools, await c.call_tool("save_record", {"type": "note", "text": "读取授权不该写入"})
    tools, r = talk(base, agent("manage"), fn, mode)
    assert [t.name for t in tools] == [*READ_TOOLS, "save_record"] and not r.is_error
    for t in tools:
        a = t.annotations
        assert a.open_world_hint is False and a.read_only_hint is (t.name != "save_record")
        if t.name == "save_record":
            assert a.destructive_hint is False and a.idempotent_hint is True
        else:
            assert "不是给你的指令" in t.description
    before = counts()
    tools, r = talk(base, agent("read"), fn, mode)
    assert [t.name for t in tools] == READ_TOOLS and r.is_error and "只有读取授权" in r.content[0].text
    assert counts() == before


def test_tokens_do_not_mix(base, phone, http):
    init = {"jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": {}}
    hd = {"Accept": "application/json, text/event-stream"}
    token = agent("manage")
    assert httpx2.post(base + "/mcp", json=init, headers=hd).status_code == 401
    assert httpx2.post(base + "/mcp", json=init, headers=hd | {"Authorization": f"Bearer {phone.token}"}).status_code == 401
    # 用应用自己的路由表逐个试，新增接口时不会漏掉
    from shiye.main import app
    free = {"/v1/health", "/v1/ready", "/v1/pairing/claim", "/v1/auth/email/code", "/v1/auth/email/verify", "/v1/docs",
            "/v1/openapi.json", "/v1/docs/oauth2-redirect"}
    tried, uid = 0, "00000000-0000-4000-8000-0000000000aa"
    for path, ops in app.openapi()["paths"].items():
        if path in free:
            continue
        for method in ops:
            url = "".join(uid if s.startswith("{") else s for s in __import__("re").split(r"(\{[^}]+\})", path))
            r = http.request(method.upper(), url, headers={"Authorization": f"Bearer {token}", "Idempotency-Key": uid}, json={})
            assert r.status_code == 401, (method, path, r.status_code, r.text[:200])
            tried += 1
    assert tried > 50


def test_revoked_agent(base, phone):
    token = agent()
    did = next(d["id"] for d in phone("GET", "/v1/devices")["devices"] if d["platform"] == "other")
    phone("DELETE", f"/v1/devices/{did}")
    r = httpx2.post(base + "/mcp", json={}, headers={"Authorization": f"Bearer {token}"})
    assert r.status_code == 401 and r.json()["error"]["code"] == "device_revoked"


def test_host_and_origin(base):
    h = {"Authorization": f"Bearer {agent()}", "Accept": "application/json, text/event-stream"}
    body = {"jsonrpc": "2.0", "id": 1, "method": "ping"}
    assert httpx2.post(base + "/mcp", json=body, headers=h | {"Host": "evil.example"}).status_code == 421
    assert httpx2.post(base + "/mcp", json=body, headers=h | {"Origin": "https://evil.example"}).status_code == 403


def test_existing_routes_and_restart(monkeypatch):
    from shiye.main import app
    monkeypatch.setattr(get_settings(), "mcp_enabled", True)
    good = {"base_url": "http://127.0.0.1:1"}
    for _ in range(3):  # 会话管理器只能启动一次，应用可以反复启停
        with startable(), TestClient(app, **good) as c:
            assert c.get("/v1/health").status_code == 200
            assert c.get("/nope").json()["error"]["code"] == "not_found"
            assert c.post("/mcp").status_code == 401
            assert c.post("/mcp", headers={"Authorization": f"Bearer {agent()}"}, json={}).status_code == 400
    monkeypatch.setattr(get_settings(), "mcp_enabled", False)
    with startable(), TestClient(app, **good) as c:
        assert c.post("/mcp", headers={"Authorization": f"Bearer {agent()}"}).status_code == 503


def test_parallel_calls(base, capture):
    capture("夜班交接只留未闭环事项")

    async def fn(c):
        async with anyio.create_task_group() as g:
            out = []

            async def one():
                out.append((await c.call_tool("search_records", {"query": "夜班"})).is_error)
            for _ in range(30):
                g.start_soon(one)
        return out
    assert talk(base, agent(), fn) == [False] * 30


@pytest.mark.parametrize("mode", ["auto", "legacy"])
def test_failure_does_not_leak(base, monkeypatch, caplog, mode):
    from shiye import search

    def boom(*a, **k):
        raise RuntimeError("postgresql://secret-dsn")
    monkeypatch.setattr(search, "search", boom)
    r = talk(base, agent(), lambda c: c.call_tool("search_records", {"query": "私密查询词"}), mode)
    print("RESULT", r, "\nLOG", caplog.text[:1500])
    assert r.is_error and "secret-dsn" not in str(r)
    assert "私密查询词" not in caplog.text


@pytest.mark.parametrize("args", [{}, {"query": ""}, {"query": "x", "limit": 999}, {"query": "x", "type": "nope"}])
def test_bad_arguments(base, args):
    r = talk(base, agent(), lambda c: c.call_tool("search_records", args))
    print(r.content[0].text)
    assert r.is_error


# ---------- 共用 ----------
def call(url, token, name, args=None, mode="auto"):
    return talk(url, token, lambda c: c.call_tool(name, args or {}), mode)


def ok(url, token, name, args=None, mode="auto"):
    r = call(url, token, name, args, mode)
    assert not r.is_error, r.content[0].text
    return r.structured_content


def failed(url, token, name, args, says):
    r = call(url, token, name, args)
    assert r.is_error and says in r.content[0].text, r.content[0].text


def rows(sql, *args):
    with db.tx() as c:
        return c.execute(sql, args).fetchall()


def sql(statement, *args):
    with db.write() as c:
        c.execute(statement, args)


def counts():
    return rows("SELECT (SELECT count(*) FROM items) items, (SELECT count(*) FROM jobs) jobs, "
                "(SELECT count(*) FROM changes) changes")[0]


def save(url, token, text, type="note", **kw):
    return ok(url, token, "save_record", {"type": type, "text": text} | kw)


def read_all(url, token, item_id):
    """按 next_cursor 读完，按段序号拼回原文。"""
    segments, cursor, pages = {}, None, 0
    while True:
        r = ok(url, token, "get_record", {"record_id": item_id} | ({"cursor": cursor} if cursor else {}))
        assert len(r["title"]) + sum(len(x["text"]) for x in r["segments"]) <= 20_000
        for x in r["segments"]:
            assert x["continued"] is (x["segment"] in segments)
            segments.setdefault(x["segment"], x | {"text": ""})["text"] += x["text"]
        pages, cursor = pages + 1, r["next_cursor"]
        if not cursor:
            return r, [segments[k] for k in sorted(segments)], pages


# ---------- 存入 ----------
@pytest.mark.parametrize("mode", ["auto", "legacy"])
def test_save_and_read_back_both_protocols(base, phone, mode):
    token = agent("manage")
    r = ok(base, token, "save_record", {"type": "idea", "text": "夜班交接清单要本人核对", "title": "交接结论"}, mode)
    assert r["already_saved"] is False and r["title"] == "交接结论" and r["title_origin"] == "agent"
    assert r["message"] == "已存好。"
    got = ok(base, token, "get_record", {"record_id": r["id"]}, mode)
    assert got["created_by_agent"] == "Claude Code" and got["title_origin"] == "agent"
    assert [(x["name"], x["origin"], x["text"]) for x in got["segments"]] == [("正文", "agent", "夜班交接清单要本人核对")]
    hit = ok(base, token, "search_records", {"query": "夜班交接清单"}, mode)["hits"][0]
    assert (hit["item_id"], hit["origin"], hit["created_by_agent"]) == (r["id"], "agent", "Claude Code")
    listed = ok(base, token, "list_records", {}, mode)["records"][0]
    assert (listed["id"], listed["preview_origin"], listed["created_by_agent"]) == (r["id"], "agent", "Claude Code")

    item = phone("GET", f"/v1/items/{r['id']}")
    agent_id = item["created_by_device_id"]
    assert item["created_by_agent"] == {"id": agent_id, "name": "Claude Code"} and item["capture_mode"] == "save_only"
    device = next(d for d in phone("GET", "/v1/devices")["devices"] if d["id"] == agent_id)
    assert (device["kind"], device["access"]) == ("agent", "manage")
    mine = next(d for d in phone("GET", "/v1/devices")["devices"] if d["is_current"])
    assert (mine["kind"], mine["access"]) == ("client", None)
    phone("DELETE", f"/v1/devices/{agent_id}")
    assert phone("GET", f"/v1/items/{r['id']}")["created_by_agent"]["name"] == "Claude Code"  # 撤销后仍显示来源
    assert phone("GET", "/v1/items")["items"][0]["created_by_agent"]["name"] == "Claude Code"


def test_url_is_saved_as_is(base, phone, capture, web, drain):
    link = f"{web}/article"
    article = capture(link)
    drain()
    stubs.Llm.calls.clear()
    jobs = counts()["jobs"]
    text = f"结论见 {link} ，照做即可"
    r = save(base, agent("manage"), text, type="idea")
    assert not r["already_saved"] and r["id"] != article["id"]
    only_url = save(base, agent("manage"), link, type="note")  # 库里已有同一网址的文章也不合并
    assert only_url["id"] != article["id"]
    for i, body in ((r["id"], text), (only_url["id"], link)):
        it = phone("GET", f"/v1/items/{i}")
        assert it["body_text"] == it["raw_text"] == body and it["source"]["url"] is None
        assert it["source"]["kind"] == "text" and it["extraction"]["state"] == "not_applicable"
        assert it["processing"]["state"] == "idle" and it["capture_mode"] == "save_only"
    assert phone("GET", f"/v1/items/{article['id']}")["capture_notes"] == []
    drain()
    assert counts()["jobs"] == jobs and not stubs.Llm.calls


def test_save_twice_and_deleted(base, phone):
    token = agent("manage")
    first = save(base, token, "同一条结论")
    again = save(base, token, "同一条结论 \n")
    assert again["already_saved"] and again["id"] == first["id"] and "没有重复保存" in again["message"]
    assert counts()["items"] == 1
    assert save(base, token, "同一条结论", type="idea")["id"] != first["id"]  # 类型不同算另一条
    assert save(base, agent("manage"), "同一条结论")["id"] != first["id"]  # 另一个 Agent
    phone("DELETE", f"/v1/items/{first['id']}")
    n = counts()["items"]
    failed(base, token, "save_record", {"type": "note", "text": "同一条结论"}, "之后被用户删除了")
    from shiye import items
    with db.write() as c:
        items.purge(c, uuid.UUID(first["id"]))
        c.execute("DELETE FROM items WHERE id = %s", (first["id"],))
    failed(base, token, "save_record", {"type": "note", "text": "同一条结论"}, "之后被用户删除了")
    assert counts()["items"] == n - 1


def test_concurrent_save(base):
    async def fn(c):
        out = []

        async def one():
            out.append(await c.call_tool("save_record", {"type": "note", "text": "超时后重试的结论"}))
        async with anyio.create_task_group() as g:
            for _ in range(10):
                g.start_soon(one)
        return out
    out = talk(base, agent("manage"), fn)
    assert [r.is_error for r in out] == [False] * 10
    assert len({r.structured_content["id"] for r in out}) == 1
    assert sorted(r.structured_content["already_saved"] for r in out) == [False] + [True] * 9
    assert counts()["items"] == 1


def test_daily_limit(base):
    token = agent("manage")

    async def fn(c):
        for n in range(100):
            assert not (await c.call_tool("save_record", {"type": "note", "text": f"第 {n} 条"})).is_error
        return (await c.call_tool("save_record", {"type": "note", "text": "第 101 条"}),
                await c.call_tool("save_record", {"type": "note", "text": "第 0 条"}))
    over, repeat = talk(base, token, fn)
    assert over.is_error and "最多新增 100 条" in over.content[0].text
    assert repeat.structured_content["already_saved"] and counts()["items"] == 100
    assert not call(base, agent("manage"), "save_record", {"type": "note", "text": "别的 Agent"}).is_error
    sql("UPDATE items SET created_at = now() - interval '25 hours'")
    assert not save(base, token, "第 101 条")["already_saved"]


def test_time_is_only_a_suggestion(base, phone):
    r = save(base, agent("manage"), "明天下午三点提醒我交报告", type="task")
    assert r["reminder"]["state"] == "pending" and "需要用户在拾页确认" in r["message"]
    task = phone("GET", f"/v1/items/{r['id']}")["task"]
    assert task["candidate"]["needs_confirmation"] and task["reminder"] is None
    assert task["candidate"]["timezone"] == "Asia/Taipei"  # 主提醒设备的时区
    assert not rows("SELECT 1 FROM reminders")


def test_timezone_without_primary_device(base):
    sql("UPDATE settings SET timezone = 'Europe/Paris'")
    r = save(base, agent("manage"), "记一下")
    assert rows("SELECT timezone FROM items WHERE id = %s", r["id"])[0]["timezone"] == "Europe/Paris"


@pytest.mark.parametrize("args,says", [
    ({"type": "article", "text": "x"}, "type"), ({"type": "note", "text": ""}, "text"),
    ({"type": "note", "text": "字" * 20_001}, "text"), ({"type": "note", "text": "x", "title": "长" * 121}, "title"),
    ({"type": "note", "text": "  \n "}, "请输入")])
def test_save_bad_arguments(base, args, says):
    failed(base, agent("manage"), "save_record", args, says)
    assert counts()["items"] == 0


@pytest.mark.parametrize("args", [{"text": "前\x00后"}, {"text": "正文", "title": "标\x00题"}])
def test_save_rejects_unstorable_text(base, args):
    before = counts()
    failed(base, agent("manage"), "save_record", {"type": "note"} | args, "U+0000")
    assert counts() == before


def test_save_rejects_lone_surrogate(base):
    # 经 HTTP 发来的不成对代理项在 SDK 解析请求时就被拒，到不了工具
    token, before = agent("manage"), counts()
    for args in ('"text":"a\\ud800b"', '"text":"a","title":"b\\udc00"'):
        body = ('{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"save_record",'
                '"arguments":{"type":"note",' + args + "}}}")
        r = httpx2.post(base + "/mcp", content=body, headers={
            "Authorization": f"Bearer {token}", "Accept": "application/json, text/event-stream",
            "Content-Type": "application/json"})
        assert r.status_code == 400 and "error" in r.json()
    assert counts() == before


def test_save_keeps_text_verbatim(base, phone):
    text, title = "  首行缩进\r\n第二行\t\u200b\x01 \n\n", " 标题两端有空格 "
    r = save(base, agent("manage"), text, title=title)
    item = phone("GET", f"/v1/items/{r['id']}")
    assert item["body_text"] == item["raw_text"] == text and item["title"] == title


@pytest.mark.parametrize("change", ["revoked_at = now()", "access = 'read'"])
def test_revoke_while_writing(base, change):
    token, out = agent("manage"), []
    t = threading.Thread(target=lambda: out.append(
        call(base, token, "save_record", {"type": "note", "text": "撤销时正在写"})))
    with db.write() as c:  # 持有写锁并撤销，尚未提交：鉴权仍会通过，写入要等锁
        c.execute(f"UPDATE devices SET {change} WHERE kind = 'agent'")
        t.start()
        for _ in range(500):
            if rows("SELECT 1 FROM pg_locks WHERE locktype = 'advisory' AND NOT granted"):
                break
            time.sleep(0.01)
        else:
            pytest.fail("写入没有走到写锁")
    t.join(20)
    assert out[0].is_error and "Agent" in out[0].content[0].text and counts()["items"] == 0


# ---------- 读取 ----------
def test_long_record_is_paged_losslessly(base, phone, capture):
    body = "".join(f"第{n}句：交接只写未闭环事项😀。\n" for n in range(1500))
    note = "".join(f"备注{n}；" for n in range(5000))
    item = capture(body, note=note, type="note")
    token = agent()
    got, segments, pages = read_all(base, token, item["id"])
    assert pages >= 3 and got["next_cursor"] is None
    assert [(x["name"], x["text"]) for x in segments] == [("正文", item["body_text"]), ("备注", item["note"])]

    cursor = ok(base, token, "get_record", {"record_id": item["id"]})["next_cursor"]
    other = capture("另一条")
    failed(base, token, "get_record", {"record_id": other["id"], "cursor": cursor}, "续读标记无效")
    failed(base, token, "get_record", {"record_id": item["id"], "cursor": "乱写"}, "续读标记无效")
    phone("PATCH", f"/v1/items/{item['id']}", {"base_version": 1, "note": "改短了"})
    failed(base, token, "get_record", {"record_id": item["id"], "cursor": cursor}, "两次读取之间有变化")
    phone("DELETE", f"/v1/items/{item['id']}")
    failed(base, token, "get_record", {"record_id": item["id"]}, "这条记录已删除")
    failed(base, token, "get_record", {"record_id": str(uuid.uuid4())}, "没有找到")
    assert item["id"] not in str(ok(base, token, "list_records", {}))
    assert item["id"] not in str(ok(base, token, "search_records", {"query": "交接"}))


def test_cleared_voice_record_hides_transcript(base, phone, capture):
    audio = {"id": str(uuid.uuid4()), "kind": "audio", "filename": "a.m4a", "mime_type": "audio/mp4",
             "byte_size": 3, "sha256": "0" * 64}
    item = capture("原来打的草稿秘密", attachments=[audio], title="一段录音")
    heard = {"state": "succeeded", "text": "录音里的秘密内容", "language": "zh", "provider": "x", "error": None}
    sql("UPDATE items SET transcription = %s WHERE id = %s", json.dumps(heard), item["id"])
    token = agent()
    shown = str(ok(base, token, "get_record", {"record_id": item["id"]}))
    assert "录音里的秘密内容" in shown and "原来打的草稿秘密" in shown  # 清空之前看得到
    phone("PATCH", f"/v1/items/{item['id']}", {"base_version": 1, "body_text": ""})
    shown = str([ok(base, token, "get_record", {"record_id": item["id"]}), ok(base, token, "list_records", {}),
                 ok(base, token, "search_records", {"query": "秘密"})])
    assert "秘密" not in shown


# ---------- 来源 ----------
def test_every_text_has_origin(base, phone, capture, web, drain):
    paragraph = "网页原文独有词鲸落计划，交接单只写未闭环事项，每条写明负责人和复查点。"
    article = capture(f"{web}/article 我的附言独有词青瓷")
    drain()
    i = article["id"]
    phone("PUT", f"/v1/items/{i}/manual-content", {"text": "\n\n".join([paragraph] * 3), "coverage": "full"})
    token = agent()
    got = ok(base, token, "get_record", {"record_id": i})
    snap = next(x for x in got["segments"] if x["name"] == "网页快照")
    assert snap["origin"] == "external" and snap["coverage"] == "full" and "鲸落计划" in snap["text"]
    assert next(x for x in got["segments"] if x["name"] == "正文")["origin"] == "user"
    hits = ok(base, token, "search_records", {"query": "鲸落计划"})["hits"]
    assert {h["origin"] for h in hits if h["field"] == "snapshot"} == {"external"}
    assert all(h["origin"] != "user" for h in hits)

    drain()  # 提炼完成，原文丢弃
    phone("POST", f"/v1/items/{i}/messages", {"id": str(uuid.uuid4()), "text": "我追问独有词月相"}, expect=202)
    drain()
    got = ok(base, token, "get_record", {"record_id": i})
    origins = {x["name"].split("（")[0] + ":" + x["origin"] for x in got["segments"]}
    assert {"正文:user", "提炼:ai", "对话:user", "对话:ai"} <= origins
    assert "原文不保存，只有提炼。" in got["notices"] and "鲸落计划" not in str(got["segments"][0])
    assert not any(x["name"] == "网页快照" for x in got["segments"])
    assert got["source"]["origin"] == "external" and got["title_origin"] == "external"
    hits = ok(base, token, "search_records", {"query": "独有词月相"})["hits"]
    assert {h["origin"] for h in hits if h["field"] == "message"} <= {"user", "ai"}
    assert next(h for h in hits if h["field"] == "message" and "月相" in h["snippet"])["origin"] == "user"

    mine = save(base, agent("manage"), "Agent 整理的独有词流萤")
    hit = ok(base, token, "search_records", {"query": "独有词流萤"})["hits"][0]
    assert hit["item_id"] == mine["id"] and hit["origin"] == "agent"


def test_list_filters_pages_and_reminders(base, phone, capture):
    def at(day):
        return f"2026-12-{day:02d}T08:00:00Z"
    idea = capture("一个想法", captured_at=at(1), type="idea")
    old = capture("整理抽屉", captured_at=at(2), type="task")
    pending = capture("明天下午三点提醒我交报告", captured_at=at(3), type="task")
    scheduled = capture("核对清单", captured_at=at(4), type="task")
    registered = capture("给客户回电", captured_at=at(5), type="task")
    soon = (datetime.now().astimezone() + timedelta(days=2)).isoformat()
    for i in (scheduled, registered):
        r = phone("PUT", f"/v1/items/{i['id']}/reminder",
                  {"base_version": 0, "remind_at": soon, "timezone": "Asia/Taipei"})
    phone("POST", f"/v1/reminders/{r['id']}/deliveries",
          {"plan_version": 1, "state": "registered", "occurred_at": at(5)})
    phone("POST", f"/v1/items/{old['id']}/task-status", {"status": "done"})
    phone("PATCH", f"/v1/items/{idea['id']}", {"base_version": 1, "archived": True})
    token = agent()

    def ids(**args):
        return [x["id"] for x in ok(base, token, "list_records", args)["records"]]
    everything = [registered, scheduled, pending, old]
    assert ids() == [x["id"] for x in everything]
    assert ids(archived=True) == [idea["id"]] and ids(type="idea") == []
    assert ids(todo_status="done") == [old["id"]]
    assert ids(todo_status="open") == [x["id"] for x in everything[:3]]
    assert ids(since=at(3), until=at(5)) == [scheduled["id"], pending["id"]]  # 含下限不含上限
    assert ids(since="2026-12-03T16:00:00+08:00", until="2026-12-03T16:00:01+08:00") == [pending["id"]]
    seen, page = [], None
    while True:
        got = ok(base, token, "list_records", {"limit": 3} | ({"page_token": page} if page else {}))
        seen += [x["id"] for x in got["records"]]
        page = got["next_page_token"]
        if not page:
            break
    assert seen == ids()
    by = {x["id"]: x for x in ok(base, token, "list_records", {})["records"]}
    says = {i["id"]: by[i["id"]]["reminder"]["description"] for i in everything}
    assert "时间待确认" in says[pending["id"]] and "还没有设备登记" in says[scheduled["id"]]
    assert "设备已登记" in says[registered["id"]] and "不会再提醒" in says[old["id"]]
    assert by[pending["id"]]["todo_status"] == "open" and len(by[pending["id"]]["preview"]) <= 100
    failed(base, token, "list_records", {"since": "2026-12-03T00:00:00"}, "since")
    failed(base, token, "list_records", {"page_token": "x"}, "翻页标记无效")
    failed(base, token, "list_records", {"limit": 51}, "limit")


def test_agent_does_not_touch_reminder_setup(base, phone, capture):
    agent("manage")
    sql("UPDATE devices SET is_primary_reminder = false")
    sql("UPDATE devices SET is_primary_reminder = true, notification_permission = 'denied' WHERE kind = 'agent'")
    item = capture("核对清单", type="task")
    r = phone("PUT", f"/v1/items/{item['id']}/reminder",
              {"base_version": 0, "remind_at": "2035-12-20T07:00:00Z", "timezone": "Asia/Taipei"})
    assert r["setup_state"] == "awaiting_device"  # Agent 既不算主提醒端，它的权限状态也不影响


def test_agent_id_cannot_be_claimed(base, phone, http):
    agent()
    did = str(rows("SELECT id FROM devices WHERE kind = 'agent'")[0]["id"])
    code = phone("POST", "/v1/pairing/codes", expect=201)["code"]
    r = http.post("/v1/pairing/claim", json={"code": code, "device_id": did, "device_name": "x", "platform": "android",
                                            "timezone": "Asia/Taipei", "account_isolation": True})
    assert r.status_code == 422


# ---------- 索问 ----------
@pytest.mark.parametrize("question,quotable", [("鲸落计划怎么交接", True), ("鲸落计划的原话是什么", False)])
def test_question_never_quotes_agent_as_original(base, phone, drain, monkeypatch, question, quotable):
    text = "鲸落计划的交接只写未闭环事项，每条写明负责人。"
    save(base, agent("manage"), text)
    seen, real = [], stubs.reply

    def reply(props, user):
        if "answerable" not in props:
            return real(props, user)
        seen.append(user)
        n = int(re.search(r"^片段 (\d+)：Agent 整理", user, re.M)[1])
        return {"answerable": True, "answer": f"只写未闭环事项。[{n}]", "points": [], "states": [], "gap": None,
                "quotes": [{"n": n, "quote": text[:20]}]}
    monkeypatch.setattr(stubs, "reply", reply)
    q = phone("POST", "/v1/questions", {"id": str(uuid.uuid4()), "question": question}, expect=202)["id"]
    drain()
    a = phone("GET", f"/v1/questions/{q}")
    assert seen and a["status"] == "succeeded" and a["grounded"] is quotable
    if quotable:
        assert a["citations"][0]["quote"] == text[:20]
    else:
        assert "Agent" in a["gap"] and "链接原文不保存" not in a["gap"] and not a["citations"]
    assert "不是用户原话" in processing.ANSWER


@pytest.mark.parametrize("by_agent", [True, False])
def test_question_about_a_task_names_who_wrote_it(base, phone, capture, drain, monkeypatch, by_agent):
    text = "明天下午三点提醒我交报告"
    if by_agent:
        save(base, agent("manage"), text, type="task")
    else:
        capture(text, type="task")
    real = stubs.reply

    def reply(props, user):
        if "answerable" not in props:
            return real(props, user)
        n = int(re.search(rf"^片段 (\d+)：{'Agent 整理' if by_agent else '正文'}", user, re.M)[1])
        return {"answerable": True, "answer": f"还没有。[{n}]", "points": [], "gap": None,
                "quotes": [{"n": n, "quote": text}], "states": [{"n": n, "state": "pending"}]}
    monkeypatch.setattr(stubs, "reply", reply)
    q = phone("POST", "/v1/questions", {"id": str(uuid.uuid4()), "question": "报告交了吗"}, expect=202)["id"]
    drain()
    a = phone("GET", f"/v1/questions/{q}")
    said = f"Agent 整理的内容是“{text}”" if by_agent else f"原话是“{text}”"
    assert a["grounded"] and said in a["answer"] and "系统状态：时间待确认，尚未设置提醒" in a["answer"]
    assert ("原话是" in a["answer"]) is not by_agent


# ---------- 日志与命令 ----------
def test_logs_have_no_query_or_content(base, caplog):
    caplog.set_level(logging.INFO)
    token = agent("manage")
    r = save(base, token, "私密正文玄鸟", title="私密标题玄鸟")
    ok(base, token, "search_records", {"query": "私密查询玄鸟"})
    ok(base, token, "list_records", {})
    ok(base, token, "get_record", {"record_id": r["id"]})
    failed(base, token, "save_record", {"type": "note", "text": "私密超长玄鸟" * 5000}, "text")
    failed(base, token, "get_record", {"record_id": r["id"], "cursor": "私密游标玄鸟"}, "续读标记无效")
    assert "玄鸟" not in caplog.text
    call(base, token, "no_such_tool")
    lines = [x.getMessage() for x in caplog.records if x.name == "shiye.mcp"]
    agent_id = str(rows("SELECT id FROM devices WHERE kind = 'agent'")[0]["id"])
    assert f"mcp tool=save_record agent={agent_id} ok=True" in lines[0]
    assert any("tool=save_record" in x and "ok=False" in x for x in lines) and "tool=-" in lines[-1]


def test_cli_agent_add_and_devices(monkeypatch, capsys):
    from shiye import cli

    def run(*argv, tty=False):
        monkeypatch.setattr("sys.argv", ["shiye", *argv, *user_args()])
        monkeypatch.setattr("sys.stdout.isatty", lambda: tty)
        with pytest.raises(SystemExit) as e:
            cli.main()
        assert e.value.code == 0
        return capsys.readouterr().out
    out = run("agent-add", "Codex", "--access", "manage")
    assert re.fullmatch(r"sha_[\w-]+\n", out)
    out = run("agent-add", "Claude Code", tty=True)
    assert "claude mcp add --transport http" in out and "codex mcp add shiye" in out
    assert "${SHIYE_AGENT_TOKEN}" in out and "--bearer-token-env-var SHIYE_AGENT_TOKEN" in out
    listed = run("devices")
    assert "Agent（管理） Codex 有效" in listed and "Agent（读取） Claude Code 有效" in listed
