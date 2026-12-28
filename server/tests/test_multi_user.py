"""多用户模式：两个用户之间任何接口、后台任务、文件和 MCP 都碰不到对方的数据。

本文件自建数据库，单人模式的常规测试里也会运行。零外网、零真实模型。
"""
import hashlib
import io
import json
import os
import random
import shutil
import subprocess
import sys
import threading
import time
import uuid
import zipfile
from pathlib import Path

import psycopg
import pytest
import stubs
import test_social_multimodal as multimodal
from conftest import _pg, free_port, pair, snapshot
from fastapi.routing import APIRoute
from fastapi.testclient import TestClient
from psycopg import sql
from pydantic import SecretStr
from starlette.routing import Route
from test_mcp import live, talk
from test_social_multimodal import _json_route, _make_png
from test_video_frames import XHS, serve

from shiye import api, auth, cli, config, consent, db, fetch, jobs, processing, worker

media_stub = multimodal.media_stub
DB = "multi_test"
ADMIN_DB = f"postgresql://shiye@127.0.0.1:{_pg}/postgres"
URL = f"postgresql://shiye@127.0.0.1:{_pg}/{DB}"
SECRET = "乙密"  # 乙的所有内容都带这个标记
U = lambda: str(uuid.uuid4())  # noqa: E731
WHEN = {"captured_at": "2026-12-19T01:15:00Z", "timezone": "Asia/Taipei"}


def reload() -> None:
    db.close_pool()
    config.get_settings.cache_clear()


@pytest.fixture(scope="module")
def database(tmp_path_factory):
    with psycopg.connect(ADMIN_DB, autocommit=True) as c:
        c.execute(f"DROP DATABASE IF EXISTS {DB} WITH (FORCE)")
        c.execute(f"CREATE DATABASE {DB}")
    mp = pytest.MonkeyPatch()
    mp.setenv("SHIYE_DATABASE_URL", URL)
    mp.setenv("SHIYE_MULTI_USER", "true")
    mp.setenv("SHIYE_DATA_DIR", str(tmp_path_factory.mktemp("multi-data")))
    mp.delenv("SHIYE_OBSIDIAN_VAULT", raising=False)
    for name in ("AI_PRICE_INPUT", "AI_PRICE_OUTPUT", "VISION_PRICE_INPUT", "VISION_PRICE_OUTPUT", "STT_PRICE_PER_MINUTE",
                 "SOCIAL_PRICE_PER_CALL", "EMBED_PRICE_INPUT"):
        mp.setenv(f"SHIYE_{name}", "0.001")
    reload()
    db.migrate()
    yield
    db.close_pool()
    mp.undo()
    config.get_settings.cache_clear()
    with psycopg.connect(ADMIN_DB, autocommit=True) as c:
        c.execute(f"DROP DATABASE {DB} WITH (FORCE)")


@pytest.fixture(autouse=True)
def clean(database):
    """覆盖 conftest 里的同名清理：每个测试从没有任何用户开始。"""
    with psycopg.connect(URL, autocommit=True) as c:
        for (name,) in c.execute("SELECT nspname FROM pg_namespace WHERE nspname ~ '^u_[0-9a-f]{32}$'").fetchall():
            c.execute(sql.SQL("DROP SCHEMA {} CASCADE").format(sql.Identifier(name)))
        c.execute("TRUNCATE control.users, control.pairing_codes, control.worker_heartbeat, control.invites, "
                  "control.email_codes, control.auth_events, control.usage CASCADE")
    api._attempts.clear()
    worker._served.clear()
    stubs.Llm.mode, stubs.Llm.gate, stubs.Llm.cost = "ok", None, None
    stubs.Llm.calls.clear()


class User:
    def __init__(self, http):
        self.id = db.add_user()
        with db.use_user(self.id):
            self.phone = pair(http)

    def __enter__(self):
        self._ctx = db.use_user(self.id)
        self._ctx.__enter__()
        return self

    def __exit__(self, *exc):
        self._ctx.__exit__(*exc)

    def rows(self, query, *args):
        with self, db.tx() as c:
            return c.execute(query, args).fetchall()

    def run(self, query, *args):
        with self, db.write() as c:
            c.execute(query, args)

    def capture(self, text, **kw):
        return self.phone("POST", "/v1/items", {"id": U(), "text": text, **WHEN} | kw, expect=201)["item"]

    def upload(self, item_id, att_id, data: bytes, name="a.png", kind="image", mime="image/png"):
        meta = {"id": att_id, "kind": kind, "filename": name, "mime_type": mime, "byte_size": len(data),
                "sha256": hashlib.sha256(data).hexdigest()}
        self.phone("POST", "/v1/items", {"id": item_id, "text": "带附件", "attachments": [meta], **WHEN}, expect=201)
        r = self.phone.http.patch(f"/v1/attachments/{att_id}/content", content=data,
                                  headers={"Authorization": f"Bearer {self.phone.token}", "Upload-Offset": "0"})
        assert r.status_code == 200, r.text

    def drain(self):
        """跑完这个用户所有到期任务。"""
        with self:
            for _ in range(80):
                with db.tx() as c:
                    job = jobs.claim(c, "test")
                if not job:
                    return
                worker.execute(job, threading.Event())


@pytest.fixture
def two(http):
    return User(http), User(http)


def headers(token, **extra):
    return {"Authorization": f"Bearer {token}"} | extra


# ---------- 跨用户访问 ----------
def seed(b: User) -> dict:
    """乙的每一种资源各造一个。"""
    ids = {k: U() for k in ("att", "card", "draft", "proposal", "message", "reply", "question")}
    article = b.capture(f"{SECRET} 夜班交接要核对温度和压力")
    ids["item"] = article["id"]
    b.phone("PUT", f"/v1/items/{ids['item']}/manual-content", {"base_version": 1, "title": f"{SECRET} 原文", "text": f"{SECRET} 原文段落"})
    task = b.capture(f"{SECRET} 待办", type="task")
    ids["task"] = task["id"]
    ids["reminder"] = b.phone("PUT", f"/v1/items/{ids['task']}/reminder",
                              {"base_version": 0, "remind_at": "2099-01-01T01:00:00Z", "timezone": "Asia/Taipei"})["id"]
    ids["att_item"] = U()
    b.upload(ids["att_item"], ids["att"], _make_png())
    b.phone("POST", f"/v1/items/{ids['item']}/messages", {"id": ids["message"], "reply_id": ids["reply"], "text": f"{SECRET} 问"},
            expect=202)
    b.phone("POST", "/v1/questions", {"id": ids["question"], "question": f"{SECRET} 温度怎么核对", "timezone": "Asia/Taipei"},
            expect=202)
    version = b.phone("GET", f"/v1/items/{ids['task']}")["version"]
    b.phone("PATCH", f"/v1/items/{ids['task']}", {"base_version": version, "note": f"{SECRET} 备注"})
    b.phone("PATCH", f"/v1/items/{ids['task']}", {"base_version": version, "note": f"{SECRET} 冲突"}, expect=409)
    ids["conflict"] = str(b.rows("SELECT id FROM item_conflicts")[0]["id"])
    ids["snapshot"] = str(b.rows("SELECT id FROM snapshots")[0]["id"])
    refs = json.dumps([{"item_id": ids["item"], "title": SECRET, "type": "article", "quote": SECRET, "snapshot_id": None,
                        "paragraph_id": None, "section_index": None}])
    b.run("INSERT INTO review_cards (id, day, kind, dedupe_key, item_ids, reason, refs) "
          "VALUES (%s, current_date, 'revisit', %s, %s::uuid[], %s, %s)", ids["card"], ids["card"], [ids["item"]], SECRET, refs)
    b.run("INSERT INTO knowledge_drafts (id, title, text, targets, sources, source_item_ids, writes) "
          "VALUES (%s, %s, %s, '{obsidian}', '[]', %s::uuid[], '[]')", ids["draft"], SECRET, SECRET, [ids["item"]])
    b.run("INSERT INTO voice_proposals (id, source_item_id, action, target_item_id, excerpt) VALUES (%s,%s,'complete',%s,%s)",
          ids["proposal"], ids["item"], ids["task"], SECRET)
    ids["device"] = b.phone.device_id
    return ids


def cases(x: dict, own: str) -> dict:
    """每个接口一条：(路径, 请求体, 期望状态)。甲带着乙的各种 ID 调用。新接口不在这里归类，测试就失败。"""
    i, t = x["item"], x["task"]
    when = {"remind_at": "2099-02-01T01:00:00Z", "timezone": "Asia/Taipei"}
    missing = (404,)
    return {
        # 公开接口和不按用户区分的内容
        ("GET", "/v1/health"): ("/v1/health", None, (200,)),
        ("GET", "/v1/ready"): ("/v1/ready", None, (200, 503)),
        ("GET", "/privacy"): ("/privacy", None, (200,)),
        ("GET", "/v1/openapi.json"): ("/v1/openapi.json", None, (200,)),
        ("GET", "/v1/docs"): ("/v1/docs", None, (200,)),
        ("GET", "/docs/oauth2-redirect"): ("/docs/oauth2-redirect", None, (200,)),
        ("GET", "/v1/capabilities"): ("/v1/capabilities", None, (200,)),
        ("GET", "/v1/skills"): ("/v1/skills", None, (200,)),
        ("POST", "/v1/pairing/claim"): ("/v1/pairing/claim", {"code": "AAAA-AAAA", "device_id": U(), "device_name": "x",
                                                              "platform": "other", "timezone": "UTC", "account_isolation": True},
                                      (403,)),
        ("POST", "/v1/pairing/codes"): ("/v1/pairing/codes", None, (201,)),
        # 邮箱登录在这个模块里没有配 SMTP；账号只返回自己的
        ("POST", "/v1/auth/email/code"): ("/v1/auth/email/code", {"email": "a@example.com"}, (503,)),
        ("POST", "/v1/auth/email/verify"): ("/v1/auth/email/verify", {"email": "a@example.com", "code": "000000"}, (503,)),
        ("GET", "/v1/account"): ("/v1/account", None, (200,)),
        ("POST", "/v1/account/delete"): ("/v1/account/delete", {"confirm": "wrong"}, (400,)),
        ("POST", "/mcp"): ("/mcp", {}, (401, 503)),  # 只认 Agent 令牌，跨用户另有测试
        # 只作用于自己
        ("PATCH", "/v1/devices/me"): ("/v1/devices/me", {"device_name": "改名"}, (200,)),
        ("GET", "/v1/settings"): ("/v1/settings", None, (200,)),
        ("PATCH", "/v1/settings"): ("/v1/settings", {"base_version": 1, "personal_context": "甲的背景"}, (200,)),
        # 列表、搜索、同步、回顾、导出、关联
        ("GET", "/v1/items"): ("/v1/items?archived=all&limit=200", None, (200,)),
        ("GET", "/v1/devices"): ("/v1/devices", None, (200,)),
        ("GET", "/v1/reminders"): ("/v1/reminders?status=scheduled,due,completed,cancelled", None, (200,)),
        ("GET", "/v1/voice-proposals"): (f"/v1/voice-proposals?source_item_id={i}&target_item_id={t}", None, (200,)),
        ("GET", "/v1/questions"): ("/v1/questions", None, (200,)),
        ("GET", "/v1/search"): (f"/v1/search?q={SECRET}", None, (200,)),
        ("GET", "/v1/knowledge/lookup"): (f"/v1/knowledge/lookup?q={SECRET}", None, (200,)),
        ("GET", "/v1/knowledge/drafts"): (f"/v1/knowledge/drafts?item_id={i}", None, (200,)),
        ("GET", "/v1/sync/changes"): ("/v1/sync/changes?limit=500", None, (200,)),
        ("GET", "/v1/review/today"): ("/v1/review/today?timezone=Asia/Taipei", None, (200,)),
        ("GET", "/v1/export"): ("/v1/export", None, (200,)),
        # 新建：用甲自己的 ID，引用乙的记录
        ("POST", "/v1/items"): ("/v1/items", {"id": own, "text": "甲的记录 夜班交接要核对温度和压力",
                                              "capture_context_item_id": t, **WHEN}, (201,)),
        ("POST", "/v1/questions"): ("/v1/questions", {"id": U(), "question": "夜班交接核对什么", "item_ids": [i],
                                                      "timezone": "Asia/Taipei"}, (202,)),
        ("POST", "/v1/knowledge/drafts"): ("/v1/knowledge/drafts", {"id": U(), "targets": ["obsidian"], "source": {"item_id": i}}, missing),
        # 按 ID 访问乙的资源
        ("GET", "/v1/items/{item_id}"): (f"/v1/items/{i}", None, missing),
        ("PATCH", "/v1/items/{item_id}"): (f"/v1/items/{i}", {"base_version": 1, "title": "甲改"}, missing),
        ("DELETE", "/v1/items/{item_id}"): (f"/v1/items/{i}", None, missing),
        ("POST", "/v1/items/{item_id}/restore"): (f"/v1/items/{i}/restore", None, missing),
        ("PUT", "/v1/items/{item_id}/manual-content"): (f"/v1/items/{i}/manual-content", {"base_version": 1, "text": "甲改"}, missing),
        ("POST", "/v1/items/{item_id}/reprocess"): (f"/v1/items/{i}/reprocess", {"stage": "analyze"}, missing),
        ("POST", "/v1/items/{item_id}/processing-consent"): (
            f"/v1/items/{i}/processing-consent", {"processing_scope": consent.scope()}, missing),
        ("POST", "/v1/items/{item_id}/processing/cancel"): (f"/v1/items/{i}/processing/cancel", None, missing),
        ("POST", "/v1/items/{item_id}/conflicts/{conflict_id}/resolve"): (
            f"/v1/items/{t}/conflicts/{x['conflict']}/resolve", {"choice": "keep_current", "base_version": 1}, missing),
        ("GET", "/v1/items/{item_id}/snapshot"): (f"/v1/items/{i}/snapshot?snapshot_id={x['snapshot']}", None, missing),
        ("PUT", "/v1/items/{item_id}/reminder"): (f"/v1/items/{t}/reminder", {"base_version": 0, **when}, missing),
        ("DELETE", "/v1/items/{item_id}/reminder"): (f"/v1/items/{t}/reminder?base_version=1", None, missing),
        ("POST", "/v1/items/{item_id}/task-status"): (f"/v1/items/{t}/task-status", {"status": "done"}, missing),
        ("POST", "/v1/items/{item_id}/task-candidate/dismiss"): (
            f"/v1/items/{t}/task-candidate/dismiss", {"base_version": 1, "candidate_key": "x"}, missing),
        ("GET", "/v1/items/{item_id}/messages"): (f"/v1/items/{i}/messages", None, missing),
        ("POST", "/v1/items/{item_id}/messages"): (f"/v1/items/{i}/messages", {"id": U(), "reply_id": U(), "text": "甲问"}, missing),
        ("POST", "/v1/items/{item_id}/skill"): (f"/v1/items/{i}/skill", {"skill_id": "think", "reply_id": U()}, missing),
        ("DELETE", "/v1/items/{item_id}/skill"): (f"/v1/items/{i}/skill", None, missing),
        ("POST", "/v1/messages/{message_id}/retry"): (f"/v1/messages/{x['reply']}/retry", None, missing),
        ("POST", "/v1/messages/{message_id}/cancel"): (f"/v1/messages/{x['reply']}/cancel", None, missing),
        ("GET", "/v1/attachments/{attachment_id}"): (f"/v1/attachments/{x['att']}", None, missing),
        ("GET", "/v1/attachments/{attachment_id}/content"): (f"/v1/attachments/{x['att']}/content", None, missing),
        ("GET", "/v1/attachments/{attachment_id}/thumbnail"): (f"/v1/attachments/{x['att']}/thumbnail", None, missing),
        ("PATCH", "/v1/attachments/{attachment_id}/content"): (f"/v1/attachments/{x['att']}/content", b"x", missing),
        ("GET", "/v1/questions/{question_id}"): (f"/v1/questions/{x['question']}", None, missing),
        ("POST", "/v1/questions/{question_id}/retry"): (f"/v1/questions/{x['question']}/retry", None, missing),
        ("DELETE", "/v1/questions/{question_id}"): (f"/v1/questions/{x['question']}", None, missing),
        ("POST", "/v1/review/cards/{card_id}/action"): (f"/v1/review/cards/{x['card']}/action", {"action": "dismiss"}, missing),
        ("DELETE", "/v1/devices/{device_id}"): (f"/v1/devices/{x['device']}", None, missing),
        ("POST", "/v1/reminders/{reminder_id}/deliveries"): (
            f"/v1/reminders/{x['reminder']}/deliveries",
            {"plan_version": 1, "state": "registered", "occurred_at": "2026-12-19T01:00:00Z"}, missing),
        ("POST", "/v1/voice-proposals/{proposal_id}/select-target"): (
            f"/v1/voice-proposals/{x['proposal']}/select-target", {"target_item_id": t, "expected_proposal_revision": 1}, missing),
        ("POST", "/v1/voice-proposals/{proposal_id}/apply"): (
            f"/v1/voice-proposals/{x['proposal']}/apply",
            {"base_target_version": 1, "base_reminder_version": 0, "target_item_id": t, "proposal_revision": 1, "source_revision": 0},
            missing),
        ("POST", "/v1/voice-proposals/{proposal_id}/reject"): (f"/v1/voice-proposals/{x['proposal']}/reject", {}, missing),
        ("GET", "/v1/knowledge/drafts/{draft_id}"): (f"/v1/knowledge/drafts/{x['draft']}", None, missing),
        ("PATCH", "/v1/knowledge/drafts/{draft_id}"): (f"/v1/knowledge/drafts/{x['draft']}", {"base_version": 1, "title": "甲改"}, missing),
        ("POST", "/v1/knowledge/drafts/{draft_id}/confirm"): (
            f"/v1/knowledge/drafts/{x['draft']}/confirm", {"base_version": 1, "content_hashes": {}}, missing),
        ("POST", "/v1/knowledge/drafts/{draft_id}/cancel"): (f"/v1/knowledge/drafts/{x['draft']}/cancel", None, missing),
        ("POST", "/v1/knowledge/drafts/{draft_id}/retry"): (f"/v1/knowledge/drafts/{x['draft']}/retry", None, missing),
        ("POST", "/v1/knowledge/drafts/{draft_id}/withdraw"): (f"/v1/knowledge/drafts/{x['draft']}/withdraw", None, missing),
    }


def text_of(response) -> str:
    if response.headers.get("content-type") == "application/zip":
        z = zipfile.ZipFile(io.BytesIO(response.content))
        return "".join(n + z.read(n).decode("utf-8", "ignore") for n in z.namelist())
    return response.content.decode("utf-8", "ignore")


def test_no_route_reaches_another_user(http, two):
    from shiye.main import app
    a, b = two
    ids = seed(b)
    own = U()
    table = cases(ids, own)
    routes = set()
    for r in app.routes:
        if isinstance(r, APIRoute):
            routes |= {(m, r.path) for m in r.methods}
        elif isinstance(r, Route) and r.path == "/mcp":
            routes.add(("POST", r.path))
        else:
            assert r.path in ("/v1/openapi.json", "/v1/docs", "/docs/oauth2-redirect"), f"没有归类的路由 {r.path}"
            routes.add(("GET", r.path))
    assert routes == set(table), (routes - set(table), set(table) - routes)

    data_dir = config.get_settings().data_dir
    before = snapshot(b.id, data_dir)
    a_secrets = [SECRET, ids["att"], ids["device"], ids["reminder"]]
    # 读取类先做，新建类引用乙的记录放在最后，免得回显的请求参数混进检查
    for (method, template), (url, body, expect) in sorted(table.items(), key=lambda kv: kv[0][0] != "GET"):
        h = headers(a.phone.token, **{"Idempotency-Key": U(), "Upload-Offset": "0"})
        kw = {"content": body} if isinstance(body, bytes) else {} if body is None else {"json": body}
        r = http.request(method, url, headers=h, **kw)
        assert r.status_code in expect, (method, template, r.status_code, r.text[:500])
        if template not in ("/v1/search", "/v1/knowledge/lookup"):  # 这两个接口回显查询词
            assert not any(s in text_of(r) for s in a_secrets), (method, template)
    assert http.get(f"/v1/search?q={SECRET}", headers=headers(a.phone.token)).json()["hits"] == []

    # 甲的提炼、问答、关联和回顾跑完后，发给模型的内容和结果里都没有乙的东西
    stubs.Llm.calls.clear()
    version = a.phone("GET", f"/v1/items/{own}")["version"]
    a.phone("PUT", f"/v1/items/{own}/manual-content", {"base_version": version, "text": "甲的正文：夜班交接要核对温度和压力"})
    a.drain()
    assert stubs.Llm.calls and SECRET not in json.dumps(stubs.Llm.calls, ensure_ascii=False)
    for path in ("/v1/items", "/v1/questions", "/v1/review/today", "/v1/sync/changes", f"/v1/items/{own}"):
        assert SECRET not in json.dumps(a.phone("GET", path), ensure_ascii=False), path
    assert snapshot(b.id, data_dir) == before


# ---------- 相同的 ID ----------
def test_same_ids_do_not_collide(http, two):
    a, b = two
    item, att, op, device = U(), U(), U(), U()
    images = {}
    for n, u in enumerate((a, b)):
        images[u.id] = _make_png((40 + n * 180, 40, 40))
        u.upload(item, att, images[u.id])
    for u in (a, b):
        h = headers(u.phone.token)
        assert http.get(f"/v1/attachments/{att}/content", headers=h).content == images[u.id]
    thumbs = [http.get(f"/v1/attachments/{att}/thumbnail?max_px=64", headers=headers(u.phone.token)).content for u in (a, b)]
    assert thumbs[0] != thumbs[1]
    for u in (a, b):
        url = {"id": U(), "text": "https://example.com/same-link", **WHEN}
        assert u.phone("POST", "/v1/items", url, op=op, expect=201)["result"] == "created"
        with u, db.write() as c:
            code = auth.new_code(c)["code"]
        r = http.post("/v1/pairing/claim", json={"code": code, "device_id": device, "device_name": "同一台", "platform": "other",
                                                 "timezone": "UTC", "account_isolation": True})
        assert r.status_code == 201 and r.json()["token"].split("_")[1] == u.id.hex
    # 甲彻底删除自己的那份，乙的记录和文件都在
    a.phone("DELETE", f"/v1/items/{item}")
    a.run("UPDATE items SET purge_at = now()")
    worker.tick()
    a.phone("GET", f"/v1/items/{item}", expect=410)
    assert http.get(f"/v1/attachments/{att}/content", headers=headers(b.phone.token)).content == images[b.id]
    root = config.get_settings().data_dir
    assert not list((root / "users" / a.id.hex).rglob(f"{att}*"))
    assert len(list((root / "users" / b.id.hex).rglob(f"{att}*"))) == 2  # 原件和缩略图
    assert not (root / "attachments").exists()


# ---------- 全站 GitHub 令牌 ----------
def github_stub(monkeypatch, private, issue_repo="demo/repo"):
    """代替 GitHub 接口，记录请求过的路径。"""
    calls = []
    api_base = config.get_settings().github_api_base
    repo = {"full_name": "demo/repo", "url": f"{api_base}/repos/demo/repo", "description": "运营者的仓库内容"}
    if private is not None:
        repo["private"] = private

    def get(url, headers=None):
        assert headers["Authorization"] == "Bearer operator-token"
        path = url.removeprefix(f"{api_base}/repos/demo/repo")
        calls.append(path)
        if path == "":
            body = repo
        elif path.startswith("/issues/"):
            body = {"title": "议题", "body": "议题正文内容", "repository_url": f"{api_base}/repos/{issue_repo}"}
        else:
            return 200, {}, "文件里的正文内容".encode(), url
        return 200, {}, json.dumps(body).encode(), url
    monkeypatch.setattr(fetch, "get", get)
    monkeypatch.setattr(config.get_settings(), "github_token", SecretStr("operator-token"))
    return calls


GITHUB_LINKS = {"": ["", "/readme"], "/issues/1": ["/issues/1"], "/pull/2": ["/issues/2"],
                "/blob/main/a.md": ["/contents/a.md?ref=main"]}


def github(link):
    return fetch.fetch("https://github.com/demo/repo" + link)


@pytest.mark.parametrize("private", [True, None])  # 没有明确回答不是私有的，也按私有处理
def test_github_private_repo_is_hidden(monkeypatch, private):
    for link in GITHUB_LINKS:
        calls = github_stub(monkeypatch, private)
        with pytest.raises(jobs.JobError) as e:
            github(link)
        assert (e.value.code, e.value.message) == ("not_found", "仓库不存在或不公开。可以补充正文。")
        assert calls == [""], link  # 没有请求过任何内容接口


def test_github_public_repo_and_single_mode(monkeypatch):
    for link, content in GITHUB_LINKS.items():
        calls = github_stub(monkeypatch, False)
        assert github(link).paragraphs
        assert calls == ([""] + content if link else content), link  # 首页复用检查结果，不多发请求
    monkeypatch.setattr(config.get_settings(), "multi_user", False)
    for link, content in GITHUB_LINKS.items():
        calls = github_stub(monkeypatch, True)
        assert github(link).paragraphs
        assert calls == content, link


def test_github_transferred_issue_is_hidden(monkeypatch):
    github_stub(monkeypatch, False, issue_repo="demo/secret")
    for link in ("/issues/1", "/pull/2"):
        with pytest.raises(jobs.JobError, match="not_found"):
            github(link)


# ---------- 令牌与配对 ----------
def test_bad_tokens_are_plain_401(http, two, monkeypatch):
    monkeypatch.setattr(config.get_settings(), "mcp_enabled", True)
    a, b = two
    with a, db.write() as c:
        agent = auth.new_agent(c, "Agent", "read")
    secret = a.phone.token.split("_", 2)[2]
    forged = [f"shy_{uuid.uuid4().hex}_{secret}", f"shy_{b.id.hex}_{secret}", f"shy_{'z' * 32}_{secret}", f"shy_{secret}",
              agent.replace(a.id.hex, b.id.hex), "test-admin-token"]

    def rejected(token):
        r = http.get("/v1/items", headers=headers(token))
        assert r.status_code == 401, (token, r.status_code, r.text)
        assert r.json()["error"]["code"] == "unauthorized" and r.json()["error"]["message"] == "设备令牌无效，请重新配对。"
    with live() as base:
        def mcp_status(token):
            return http.post(f"{base}/mcp", headers=headers(token), json={}).status_code
        for t in forged:
            rejected(t)
            assert mcp_status(t) == 401
        assert http.get("/v1/items", headers=headers(a.phone.token)).status_code == 200
        with a, db.write() as c:
            code = auth.new_code(c)["code"]
        with db.control_tx() as c:
            c.execute("UPDATE users SET status = 'disabled' WHERE id = %s", (a.id,))
        rejected(a.phone.token)
        with live() as again:
            assert httpx_post(f"{again}/mcp", agent) == 401
    claim = {"code": code, "device_id": U(), "device_name": "x", "platform": "other", "timezone": "UTC", "account_isolation": True}
    for body in (claim, claim | {"code": "ZZZZ-ZZZZ"}):
        r = http.post("/v1/pairing/claim", json=body)
        assert r.status_code == 403 and r.json()["error"]["code"] == "pairing_code_invalid"
    assert http.post("/v1/pairing/codes", headers=headers("test-admin-token")).status_code == 401
    assert http.get("/v1/items", headers=headers(b.phone.token)).status_code == 200


def httpx_post(url, token) -> int:
    import httpx
    return httpx.post(url, headers=headers(token), json={}, trust_env=False).status_code


def test_disable_ends_long_poll(two):
    a, _ = two
    cursor = a.phone("GET", "/v1/sync/changes")["next_cursor"]

    def disable():
        with db.control_tx() as c:
            c.execute("UPDATE users SET status = 'disabled' WHERE id = %s", (a.id,))
    timer = threading.Timer(0.5, disable)
    timer.start()
    a.phone("GET", f"/v1/sync/changes?cursor={cursor}&wait_seconds=10", expect=401)
    timer.join()


def test_server_id_epoch_and_codes(http, two):
    a, b = two
    sid = http.get("/v1/health").json()["server_id"]
    epochs = set()
    for u in (a, b):
        code = u.phone("POST", "/v1/pairing/codes", expect=201)["code"]
        r = http.post("/v1/pairing/claim", json={"code": code, "device_id": U(), "device_name": "x", "platform": "other",
                                                 "timezone": "UTC", "account_isolation": True})
        assert r.json()["server_id"] == sid and r.json()["token"].split("_")[1] == u.id.hex
        epochs.add(u.phone("GET", "/v1/sync/changes")["next_cursor"].split(".")[0])
    assert len(epochs) == 2

    def owned():
        with db.control_tx() as c:
            return [r["user_id"] for r in c.execute("SELECT user_id FROM pairing_codes")]
    a.phone("POST", "/v1/pairing/codes", expect=201)
    before = len(owned())
    a.phone("DELETE", f"/v1/devices/{a.phone.device_id}")  # 它签发过和领取过的配对码两处都删
    assert len(owned()) < before and owned().count(a.id) == len(a.rows("SELECT 1 FROM pairing_codes"))
    assert owned().count(b.id) == len(b.rows("SELECT 1 FROM pairing_codes"))


def test_writes_check_the_shared_library_id(http, two):
    a, _ = two
    sid = http.get("/v1/health").json()["server_id"]
    entry = {"id": U(), "text": "核对资料库后再写", "captured_at": "2026-12-26T01:00:00Z", "timezone": "Asia/Shanghai"}
    wrong = a.phone("POST", "/v1/items", entry, headers={"X-Shiye-Server-ID": U()}, expect=409)
    assert wrong["error"]["code"] == "different_library"
    a.phone("POST", "/v1/items", entry, headers={"X-Shiye-Server-ID": sid}, expect=201)


def test_retry_never_touches_storage_only_attachments(two):
    a, _ = two
    item, att = a.capture("只存着", processing_policy="storage_only_v1")["id"], U()
    with a, db.write() as c:
        c.execute("INSERT INTO attachments (id, item_id, kind, filename, mime_type, byte_size, sha256, state, extract_state, extract_error) "
                  "VALUES (%s, %s, 'image', 'x.png', 'image/png', 1, 'x', 'ready', 'failed', %s)",
                  (att, item, db.J({"code": "service_paused"})))
    denied = a.phone("POST", f"/v1/items/{item}/reprocess", {"stage": "analyze"}, expect=403)
    assert denied["error"]["code"] == "processing_blocked"
    assert a.rows("SELECT extract_state FROM attachments")[0]["extract_state"] == "failed"
    assert not a.rows("SELECT 1 FROM jobs WHERE item_id = %s", item)


def test_ready_uses_control_heartbeat(http, two):
    assert http.get("/v1/ready").status_code == 503
    with db.shared_tx() as c:
        c.execute("INSERT INTO worker_heartbeat VALUES ('w', now())")
    assert http.get("/v1/ready").status_code == 200


# ---------- 并发 ----------
def test_concurrent_http_longpoll_and_mcp(http, monkeypatch):
    import httpx
    monkeypatch.setattr(config.get_settings(), "mcp_enabled", True)
    users = {"甲料": User(http), "乙料": User(http)}
    agents = {}
    for mark, u in users.items():
        u.capture(f"{mark} 起始记录 交接")
        with u, db.write() as c:
            agents[mark] = auth.new_agent(c, mark, "manage")
    errors = []

    def check(mark, payload):
        other = next(m for m in users if m != mark)
        text = json.dumps(payload, ensure_ascii=False)
        assert other not in text and mark in text, (mark, text[:300])

    def guard(fn):
        def run(*args):
            try:
                fn(*args)
            except BaseException as e:
                errors.append(repr(e)[:500])
        return run

    with live() as base:
        def writer(mark, u):
            with httpx.Client(base_url=base, headers=headers(u.phone.token), trust_env=False, timeout=30) as c:
                for n in range(12):
                    body = {"id": U(), "text": f"{mark} 第 {n} 条 交接", **WHEN}
                    r = c.post("/v1/items", json=body, headers={"Idempotency-Key": U()})
                    assert r.status_code == 201, r.text
                    check(mark, r.json())
                    check(mark, c.get("/v1/items?limit=200").json())
                    hits = c.get("/v1/search?q=交接").json()
                    check(mark, hits)

        def poller(mark, u):
            with httpx.Client(base_url=base, headers=headers(u.phone.token), trust_env=False, timeout=30) as c:
                cursor, end = c.get("/v1/sync/changes?limit=500").json()["next_cursor"], time.monotonic() + 3
                while time.monotonic() < end:
                    r = c.get(f"/v1/sync/changes?cursor={cursor}&wait_seconds=2")
                    assert r.status_code == 200, r.text
                    out = r.json()
                    cursor = out["next_cursor"]
                    if any(x["entity_type"] == "item" for x in out["changes"]):
                        check(mark, out["changes"])

        def agent(mark):
            async def session(c):
                for n in range(5):
                    saved = await c.call_tool("save_record", {"type": "note", "text": f"{mark} Agent 笔记 {n} 交接"})
                    assert not saved.is_error, saved
                    for tool, args in (("list_records", {"limit": 50}), ("search_records", {"query": "交接"})):
                        r = await c.call_tool(tool, args)
                        assert not r.is_error, r
                        check(mark, r.structured_content)
            talk(base, agents[mark], session)

        threads = []
        for mark, u in users.items():
            threads += [threading.Thread(target=guard(f), args=(mark, u)) for f in (writer, writer, poller)]
            threads += [threading.Thread(target=guard(agent), args=(mark,)) for _ in range(2)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(90)
        assert not any(t.is_alive() for t in threads)
    assert not errors, errors[:3]
    for mark, u in users.items():
        texts = [r["body_text"] for r in u.rows("SELECT body_text FROM items")]
        assert len(texts) == 1 + 24 + 5 and all(t.startswith(mark) for t in texts)


def test_one_connection_serves_both_users(two):
    a, b = two
    for u, text in ((a, "甲的"), (b, "乙的")):
        u.capture(text)
    pids: dict = {}
    for _ in range(100):  # 远超 psycopg 默认的自动预处理阈值；随机顺序让每条连接都被两人用过
        for u, text in [random.choice(((a, "甲的"), (b, "乙的")))]:
            with u, db.tx() as c:
                pid = c.execute("SELECT pg_backend_pid() AS p").fetchone()["p"]
                assert [r["body_text"] for r in c.execute("SELECT body_text FROM items")] == [text]
                pids.setdefault(pid, set()).add(u.id)
    assert any(len(users) == 2 for users in pids.values())
    with db.pool().connection() as c:
        assert c.prepare_threshold is None
        with pytest.raises(psycopg.errors.UndefinedTable), c.transaction():
            c.execute("SELECT * FROM items")


def test_no_user_no_access(two):
    for enter in (db.tx, db.write):
        with pytest.raises(db.NoUser), enter():
            pass
    with pytest.raises(db.NoUser):
        db.data_root()


# ---------- 后台 ----------
def enqueue_many(u: User, n: int):
    with u, db.write() as c:
        for _ in range(n):
            jobs.enqueue(c, "embed", entity_id=uuid.uuid4())


def test_claim_is_fair_and_capped(two, monkeypatch):
    a, b = two
    monkeypatch.setattr(config.get_settings(), "worker_concurrency", 3)
    enqueue_many(a, 10)
    assert [worker.claim_next("w")[0] for _ in range(3)] == [a.id, a.id, None]  # 一个人最多占 2 个
    enqueue_many(b, 2)
    uid, job = worker.claim_next("w")
    assert uid == b.id and b.rows("SELECT state FROM jobs WHERE id = %s", job["id"])[0]["state"] == "running"
    monkeypatch.setattr(config.get_settings(), "worker_concurrency", 1)
    assert worker.claim_next("w")[0] == b.id  # 运行中最少的优先
    with db.control_tx() as c:
        c.execute("UPDATE users SET status = 'disabled'")
    assert worker.claim_next("w") == (None, None)


def test_worker_threads_keep_the_right_user(two, monkeypatch):
    """甲堆积任务时乙照常完成；执行、续租和失败记录都落在任务所属用户。"""
    a, b = two
    monkeypatch.setattr(config.get_settings(), "worker_concurrency", 3)
    monkeypatch.setattr(config.get_settings(), "worker_poll_seconds", 0.05)
    seen, renewed = [], []

    def handler(job, cancelled):
        with db.tx() as c:
            mine = c.execute("SELECT 1 FROM jobs WHERE id = %s", (job["id"],)).fetchone()
        seen.append((db.current_user(), bool(mine), time.monotonic()))
        if job["payload"].get("slow"):
            with db.tx() as c:
                first = c.execute("SELECT lease_until FROM jobs WHERE id = %s", (job["id"],)).fetchone()["lease_until"]
            time.sleep(2.5)
            with db.tx() as c:
                renewed.append(c.execute("SELECT lease_until FROM jobs WHERE id = %s", (job["id"],)).fetchone()["lease_until"] > first)
        elif job["payload"].get("fail"):
            raise jobs.JobError("boom", "故意失败。")
        else:
            time.sleep(0.1)
        with db.write() as c:
            jobs.fence(c, job)
            jobs.finish(c, job)
    monkeypatch.setitem(worker.HANDLERS, "embed", handler)
    monkeypatch.setattr(processing, "record_failure", lambda *args: None)
    monkeypatch.setattr(processing, "mark_running", lambda job: None)
    enqueue_many(a, 30)
    with b, db.write() as c:
        for payload in ({"slow": True}, {"fail": True}):
            jobs.enqueue(c, "embed", entity_id=uuid.uuid4(), payload=payload)
    stop = threading.Event()
    threads = [threading.Thread(target=worker.loop, args=(f"w{i}", stop)) for i in range(3)]
    for t in threads:
        t.start()
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and (len(seen) < 32 or not renewed):
        time.sleep(0.05)
    time.sleep(0.3)
    stop.set()
    for t in threads:
        t.join(10)
    assert len(seen) == 32 and all(mine for _, mine, _ in seen) and renewed == [True]
    b_started = [n for n, (u, _, _) in enumerate(seen) if u == b.id]
    assert len(b_started) == 2 and max(b_started) < 8, b_started
    assert sorted(r["state"] for r in b.rows("SELECT state FROM jobs")) == ["done", "failed"]
    assert [r["state"] for r in a.rows("SELECT DISTINCT state FROM jobs")] == ["done"]


def test_tick_isolates_failures_and_skips_disabled(two, caplog):
    b, a = two  # 出错的乙排在前面
    reminders = {}
    for u in (a, b):
        task = u.capture("待办 也许", type="task")
        u.phone("PUT", f"/v1/items/{task['id']}/reminder",
                {"base_version": 0, "remind_at": "2099-01-01T01:00:00Z", "timezone": "Asia/Taipei"})
        u.run("UPDATE reminders SET remind_at = now() - interval '1 second'")
        reminders[u.id] = lambda u=u: u.rows("SELECT status FROM reminders")[0]["status"]
    b.run("DROP TABLE recognition_cache")
    worker.tick()
    assert reminders[a.id]() == "due" and reminders[b.id]() == "scheduled"
    assert f"tick user={b.id.hex}" in caplog.text
    a.run("UPDATE reminders SET status = 'scheduled'")
    with db.control_tx() as c:
        c.execute("UPDATE users SET status = 'disabled' WHERE id = %s", (a.id,))
    worker.tick()
    assert reminders[a.id]() == "scheduled"


def test_social_thread_pool_keeps_user(two, media_stub, monkeypatch):
    base, stub = media_stub
    a, b = two
    images = []
    for n in range(3):
        serve(stub, f"/img{n}.png", _make_png((30 + n * 90, 30, 30)), "image/png")
        images.append({"url_default": f"{base}/img{n}.png"})
    stub.routes[XHS] = _json_route({"code": 200, "data": {"note": {"title": "图文", "desc": "配图说明文字内容。",
                                                                   "image_list": images}}})
    reload()  # media_stub 改了环境变量
    before = b.rows("SELECT count(*) AS n FROM ai_usage")[0]["n"]
    a.capture("https://www.xiaohongshu.com/explore/65a1b2c3d4e5f600000000aa")
    a.drain()
    assert a.rows("SELECT count(*) AS n FROM recognition_cache WHERE kind = 'image'")[0]["n"] == 3
    assert a.rows("SELECT count(*) AS n FROM ai_usage WHERE purpose = 'social_vision' AND ok")[0]["n"] == 3
    assert b.rows("SELECT count(*) AS n FROM recognition_cache")[0]["n"] == 0
    assert b.rows("SELECT count(*) AS n FROM ai_usage")[0]["n"] == before


# ---------- 建用户与迁移 ----------
def schemas() -> set:
    with psycopg.connect(URL) as c:
        return {r[0] for r in c.execute("SELECT nspname FROM pg_namespace WHERE nspname LIKE 'u\\_%'")}


def broken_migrations(tmp_path, monkeypatch, body: str) -> Path:
    d = tmp_path / "migrations"
    shutil.copytree(db.MIGRATIONS, d)
    (d / "0099_test.sql").write_text(body)
    monkeypatch.setattr(db, "MIGRATIONS", d)
    return d


def test_add_user_leaves_nothing_on_failure(two, tmp_path, monkeypatch):
    before = schemas(), db.active_users()
    broken_migrations(tmp_path, monkeypatch, "SELECT 1/0;")
    with pytest.raises(psycopg.errors.DivisionByZero):
        db.add_user()
    assert (schemas(), db.active_users()) == before


def test_failed_migration_names_user_and_reruns(two, tmp_path, monkeypatch):
    a, b = two
    b.run("CREATE TABLE extra (x int)")
    broken_migrations(tmp_path, monkeypatch, "CREATE TABLE extra (x int);")
    with pytest.raises(SystemExit, match=b.id.hex):
        db.migrate()
    assert a.rows("SELECT 1 FROM schema_migrations WHERE version = 99")
    assert not b.rows("SELECT 1 FROM schema_migrations WHERE version = 99")
    b.run("DROP TABLE extra")
    assert db.migrate() == [f"{b.id.hex}/0099_test.sql"]
    assert db.migrate() == []


# ---------- 防误开与配置 ----------
def test_refuses_the_other_modes_database(monkeypatch):
    # 单人模式遇到多用户的库
    monkeypatch.setenv("SHIYE_MULTI_USER", "false")
    reload()
    for act in (db.migrate, db.check_mode):
        with pytest.raises(SystemExit, match="control schema"):
            act()
    from shiye.main import app
    with pytest.raises(RuntimeError, match="control schema"), TestClient(app):
        pass
    for command in ("api", "worker"):  # 真实启动也要退出并说明原因
        r = subprocess.run([sys.executable, "-m", "shiye.cli", command], capture_output=True, text=True, timeout=60,
                           env=os.environ | {"SHIYE_PORT": str(free_port())})
        assert r.returncode != 0 and "control schema" in r.stderr, (command, r.returncode, r.stderr[-2000:])
    # 多用户模式遇到单人的库
    monkeypatch.setenv("SHIYE_MULTI_USER", "true")
    monkeypatch.delenv("SHIYE_FETCH_ALLOW_PRIVATE_HOSTS")
    monkeypatch.setenv("SHIYE_DATABASE_URL", ADMIN_DB.rsplit("/", 1)[0] + "/multi_guard")
    reload()
    with psycopg.connect(ADMIN_DB, autocommit=True) as c:
        c.execute("CREATE DATABASE multi_guard")
    try:
        with psycopg.connect(ADMIN_DB.rsplit("/", 1)[0] + "/multi_guard", autocommit=True) as c:
            c.execute("CREATE TABLE items (id int)")
        for act in (db.migrate, db.check_mode, db.add_user):
            with pytest.raises(SystemExit, match="单人模式的拾页数据"):
                act()
        with psycopg.connect(ADMIN_DB.rsplit("/", 1)[0] + "/multi_guard") as c:
            assert not c.execute("SELECT 1 FROM pg_namespace WHERE nspname = 'control'").fetchone()
    finally:
        with psycopg.connect(ADMIN_DB, autocommit=True) as c:
            c.execute("DROP DATABASE multi_guard WITH (FORCE)")
        monkeypatch.undo()
        reload()


def test_check_mode_tolerates_unreachable_database(monkeypatch):
    monkeypatch.delenv("SHIYE_FETCH_ALLOW_PRIVATE_HOSTS")
    monkeypatch.setenv("SHIYE_DATABASE_URL", "postgresql://shiye@127.0.0.1:1/none")
    reload()
    db.check_mode()
    monkeypatch.undo()
    reload()


@pytest.mark.parametrize("field,value", [
    ("obsidian_vault", "/tmp/vault"), ("basic_memory_project", "p"), ("ai_provider", "grok_cli"),
    ("ai_provider", "pi_cli"), ("vision_provider", "pi_cli")])
def test_config_rejects_personal_features(field, value):
    with pytest.raises(ValueError, match=field.upper()):
        config.Settings(multi_user=True, **{field: value})
    config.Settings(multi_user=False, **{field: value})


# ---------- 命令行 ----------
def shiye(monkeypatch, capsys, *argv, code=0):
    monkeypatch.setattr("sys.argv", ["shiye", *argv])
    monkeypatch.setattr("sys.stdout.isatty", lambda: False)
    with pytest.raises(SystemExit) as e:
        cli.main()
    assert e.value.code == code, (argv, e.value.code, capsys.readouterr())
    out = capsys.readouterr()
    return out.out if code == 0 else out.err


PER_USER = [["pair-code"], ["devices"], ["revoke", U()], ["agent-add", "x"], ["new-epoch"], ["reindex"], ["purge-originals"],
            ["usage"], ["eval-search", "x.json"], ["import", "x.zip"]]


def test_cli(http, two, monkeypatch, capsys, tmp_path):
    a, b = two
    run = lambda *argv, **kw: shiye(monkeypatch, capsys, *argv, **kw)  # noqa: E731
    new = run("user-add").strip()
    assert uuid.UUID(new).hex == new
    listed = run("user-list").splitlines()
    assert [x.split()[0] for x in listed] == [a.id.hex, b.id.hex, new] and all("有效" in x for x in listed)
    assert [argv[0] for argv in PER_USER] == list(cli.PER_USER)
    for argv in PER_USER:
        assert "--user" in run(*argv, code=2)
    assert "没有这个用户" in run("devices", "--user", U(), code=2)
    assert "格式" in run("devices", "--user", "abc", code=2)
    b.capture("乙的记录")
    b_before = snapshot(b.id, config.get_settings().data_dir)
    user = ["--user", a.id.hex]
    code = run("pair-code", *user).split("\n")[0]
    with db.use_user(None), auth.code_user(code):
        assert db.current_user() == a.id
    token = run("agent-add", "Codex", *user).strip()
    assert token.startswith(f"sha_{a.id.hex}_")
    assert "Codex" in run("devices", *user)
    run("revoke", a.phone.device_id, *user)
    assert "1 条" not in run("purge-originals", *user)
    run("reindex", *user)
    run("usage", *user)
    questions = tmp_path / "q.json"
    questions.write_text(json.dumps({"records": [{"key": "a", "text": "夜班交接核对温度"}],
                                     "queries": [{"q": "夜班交接", "expect": "a"}]}, ensure_ascii=False))
    assert "找到：1 / 1" in run("eval-search", str(questions), "--mode", "fulltext", *user)
    run("new-epoch", *user)
    with db.control_tx() as c:
        assert not c.execute("SELECT 1 FROM pairing_codes WHERE user_id = %s", (a.id,)).fetchone()
    stubs.Llm.calls.clear()
    run("check-ai")  # 不属于任何用户，也能跑到模型
    assert stubs.Llm.calls
    assert snapshot(b.id, config.get_settings().data_dir) == b_before

    monkeypatch.setenv("SHIYE_MULTI_USER", "false")
    reload()
    assert "不接受 --user" in run("devices", "--user", a.id.hex, code=2)
    assert "只用于多用户模式" in run("user-add", code=2)
    monkeypatch.undo()
    reload()


def test_restore_script_refuses_mode_mismatch(two, tmp_path):
    """多用户备份不能覆盖单人库，未做任何改动。"""
    out = tmp_path / "backup"
    out.mkdir()
    subprocess.run(["pg_dump", "-Fc", "-d", URL, "-f", out / "db.dump"], check=True)
    (out / "SHA256SUMS").write_text(f"{hashlib.sha256((out / 'db.dump').read_bytes()).hexdigest()}  db.dump\n")
    single_db = "single_mismatch_test"
    with psycopg.connect(ADMIN_DB, autocommit=True) as c:
        c.execute(f"DROP DATABASE IF EXISTS {single_db} WITH (FORCE)")
        c.execute(f"CREATE DATABASE {single_db}")
    try:
        with psycopg.connect(ADMIN_DB.rsplit("/", 1)[0] + f"/{single_db}", autocommit=True) as c:
            c.execute("CREATE TABLE public.items (id int)")
        shim = tmp_path / "docker"
        log = tmp_path / "calls"
        shim.write_text(
            "#!/bin/bash\n"
            f'echo "$*" >>{log}\n'
            "shift 3\n"
            'if [[ "$1 $2" == "exec -T" ]]; then\n'
            "  shift 3\n"
            '  args=(); prev=""\n'
            '  for a in "$@"; do\n'
            '    if [[ "$prev" == "-d" && "$a" == "shiye" ]]; then\n'
            f'      args+=("{single_db}")\n'
            '    elif [[ "$prev" == "-qtAc" ]]; then\n'
            f'      args+=("${{a//shiye/{single_db}}}")\n'
            "    else\n"
            '      args+=("$a")\n'
            "    fi\n"
            '    prev="$a"\n'
            "  done\n"
            '  "${args[@]}"\n'
            "fi\n"
        )
        shim.chmod(0o755)
        script = Path(__file__).resolve().parent.parent / "scripts/restore.sh"
        r = subprocess.run(
            ["bash", script, out, "--yes"],
            capture_output=True,
            text=True,
            env=os.environ | {
                "PATH": f"{tmp_path}:{os.environ['PATH']}",
                "PGHOST": "127.0.0.1",
                "PGPORT": str(_pg),
                "SHIYE_ENV_FILE": "/dev/null",
            },
        )
        assert r.returncode == 1 and "单人模式" in r.stderr, r.stderr
        calls = log.read_text()
        assert "stop" not in calls and "DROP" not in calls
    finally:
        with psycopg.connect(ADMIN_DB, autocommit=True) as c:
            c.execute(f"DROP DATABASE IF EXISTS {single_db} WITH (FORCE)")
