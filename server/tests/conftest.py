import hashlib
import os
import shutil
import socket
import subprocess
import tempfile
import uuid
from contextlib import contextmanager
from contextvars import copy_context
from pathlib import Path

import pytest
import stubs


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


_tmp = Path(tempfile.mkdtemp(prefix="shiye-test-"))
_pg = free_port()
WEB, LLM = stubs.serve(stubs.Web), stubs.serve(stubs.Llm)
WEB_URL = f"http://127.0.0.1:{WEB.server_port}"
# SHIYE_TEST_MULTI=1：整套测试以多用户模式运行。测试都以 USER 的身份进行，OTHER 有自己的数据，任何测试都不该动到
MULTI = os.environ.get("SHIYE_TEST_MULTI") == "1"
USER = OTHER = None
_baseline: dict = {}
for k in [k for k in os.environ if k.startswith("SHIYE_")]:
    del os.environ[k]
os.environ.update({
    "SHIYE_DATABASE_URL": f"postgresql://shiye@127.0.0.1:{_pg}/postgres", "SHIYE_DATA_DIR": str(_tmp / "data"),
    "SHIYE_AI_PROVIDER": "openai_compatible", "SHIYE_AI_BASE_URL": f"http://127.0.0.1:{LLM.server_port}/v1",
    "SHIYE_AI_MODEL": "synthetic-stub", "SHIYE_AI_MAX_CALLS_PER_DAY": "100000",
    "SHIYE_FETCH_ALLOW_PRIVATE_HOSTS": f"127.0.0.1:{WEB.server_port}", "SHIYE_GITHUB_API_BASE": WEB_URL,
    "SHIYE_OBSIDIAN_VAULT": str(_tmp / "vault"), "SHIYE_RETRY_BASE_SECONDS": "0.01", "SHIYE_ADMIN_TOKEN": "test-admin-token",
})
(_tmp / "vault").mkdir()
if MULTI:
    os.environ["SHIYE_MULTI_USER"] = "true"
    del os.environ["SHIYE_OBSIDIAN_VAULT"]  # 多用户模式拒绝启动
    for name in ("AI_PRICE_INPUT", "AI_PRICE_OUTPUT", "VISION_PRICE_INPUT", "VISION_PRICE_OUTPUT", "STT_PRICE_PER_MINUTE",
                 "SOCIAL_PRICE_PER_CALL", "EMBED_PRICE_INPUT"):
        os.environ[f"SHIYE_{name}"] = "0.001"


def pytest_sessionstart(session):
    subprocess.run(["initdb", "-D", _tmp / "pg", "-U", "shiye", "-A", "trust", "-E", "UTF8", "--locale=C"], check=True, capture_output=True)
    subprocess.run(["pg_ctl", "-D", _tmp / "pg", "-w", "-l", _tmp / "pg.log", "-o",
                    f"-p {_pg} -c listen_addresses=127.0.0.1 -c unix_socket_directories='' -c fsync=off", "start"], check=True, capture_output=True)
    from shiye import db
    db.migrate()
    if MULTI:
        global USER, OTHER
        USER, OTHER = db.add_user(), db.add_user()
        set_limits(daily_model_calls=1_000_000, daily_social_calls=1_000_000, monthly_transcribe_minutes=1_000_000,
                   monthly_cost_usd=1_000_000)
        _seed_other()
        _baseline.update(snapshot(OTHER))


def pytest_report_header(config):
    return "拾页：多用户模式" if MULTI else "拾页：单人模式"


def set_limits(**limits) -> None:
    """改所有用户默认所在的体验等级（只用于多用户模式）。"""
    from shiye import db
    with db.control_tx() as c:
        c.execute(f"UPDATE plans SET {', '.join(f'{k} = %s' for k in limits)} WHERE name = 'trial'", (*limits.values(),))


@contextmanager
def startable():
    """真正启动服务（走 lifespan 的启动检查）时用。多用户模式拒绝访问内网的测试开关，启动那一刻先拿掉。"""
    from shiye import config
    s = config.get_settings()
    saved = s.fetch_allow_private_hosts
    if s.multi_user:
        s.fetch_allow_private_hosts = ""
    try:
        yield
    finally:
        s.fetch_allow_private_hosts = saved


@pytest.fixture
def daily_model_limit(monkeypatch):
    """两种模式下把每天模型调用上限改成指定值。"""
    from shiye import config

    def go(n: int):
        if MULTI:
            set_limits(daily_model_calls=n)
        else:
            monkeypatch.setattr(config.get_settings(), "ai_max_calls_per_day", n)
    yield go
    if MULTI:
        set_limits(daily_model_calls=1_000_000)


def _seed_other() -> None:
    from fastapi.testclient import TestClient

    from shiye import auth, db
    from shiye.main import app
    with db.use_user(OTHER):
        http = TestClient(app)
        phone = pair(http)
        item = str(uuid.uuid4())
        data = "另一个用户的附件".encode()
        att = {"id": str(uuid.uuid4()), "kind": "file", "filename": "other.txt", "mime_type": "text/plain",
               "byte_size": len(data), "sha256": hashlib.sha256(data).hexdigest()}
        phone("POST", "/v1/items", {"id": item, "text": "另一个用户的记录，绝密事项也许", "captured_at": "2026-12-19T01:15:00Z",
                                    "timezone": "Asia/Taipei", "attachments": [att]}, expect=201)
        r = http.patch(f"/v1/attachments/{att['id']}/content", content=data,
                       headers={"Authorization": f"Bearer {phone.token}", "Upload-Offset": "0"})
        assert r.status_code == 200, r.text
        phone("PUT", f"/v1/items/{item}/reminder", {"base_version": 0, "remind_at": "2099-01-01T01:00:00Z",
                                                    "timezone": "Asia/Taipei"})
        with db.write() as c:
            auth.new_agent(c, "另一个用户的 Agent", "manage")
            c.execute("UPDATE jobs SET run_at = now() + interval '50 years' WHERE state = 'queued'")


def snapshot(user, data_dir: Path = _tmp / "data") -> dict:
    """一个用户的全部表内容和文件，用来断言一字未变。"""
    from shiye import db
    out = {}
    with db.use_user(user), db.tx() as c:
        for r in c.execute("SELECT tablename FROM pg_tables WHERE schemaname = current_schema() ORDER BY 1").fetchall():
            t = r["tablename"]
            out[t] = [x["v"] for x in c.execute(f'SELECT x::text AS v FROM "{t}" x ORDER BY 1')]
        out["change_seq"] = c.execute("SELECT last_value FROM change_seq").fetchone()["last_value"]
    with db.control_tx() as c:
        out["control"] = str(c.execute("SELECT * FROM users WHERE id = %s", (user,)).fetchall())
    root = data_dir / "users" / user.hex
    out["files"] = sorted((str(p.relative_to(root)), hashlib.sha256(p.read_bytes()).hexdigest())
                          for p in root.rglob("*") if p.is_file())
    return out


def pytest_sessionfinish(session):
    from shiye import db
    db.close_pool()
    subprocess.run(["pg_ctl", "-D", _tmp / "pg", "-m", "immediate", "stop"], capture_output=True)
    shutil.rmtree(_tmp, ignore_errors=True)


def in_context(fn):
    """测试自己开的线程不会继承 contextvar，这里带上当前用户。生产代码里的线程自己传递，不经过这里。"""
    ctx = copy_context()
    return lambda *a, **kw: ctx.copy().run(fn, *a, **kw)


def user_args() -> list[str]:
    """按用户执行的 CLI 命令在多用户模式下要带 --user。"""
    return ["--user", USER.hex] if MULTI else []


class Api:
    """带设备令牌和操作 ID 的客户端，并按 OpenAPI 校验每个响应。"""

    def __init__(self, http, token=None, device_id=None):
        self.http, self.token, self.device_id = http, token, device_id

    def __call__(self, method, path, body=None, op=None, expect=200, headers=None, **kw):
        h = {"Authorization": f"Bearer {self.token}"} if self.token else {}
        if method != "GET":
            h["Idempotency-Key"] = op or str(uuid.uuid4())
        r = self.http.request(method, path, json=body, headers=h | (headers or {}), **kw)
        assert r.status_code == expect, (method, path, r.status_code, r.text[:800])
        from contract import check
        if "json" in r.headers.get("content-type", ""):
            check(method, path, r)
            return r.json()
        return r


@pytest.fixture(scope="session")
def http():
    from fastapi.testclient import TestClient

    from shiye.main import app
    return TestClient(app, raise_server_exceptions=False)


@pytest.fixture(autouse=True)
def clean(http):
    from shiye import api, db
    with db.use_user(USER):
        with db.write() as c:
            c.execute("TRUNCATE items, devices, pairing_codes, questions, review_cards, knowledge_drafts, jobs, ai_usage, worker_heartbeat, social_fetch_cache, external_fetch_quota, external_fetch_usage CASCADE")
            c.execute("DELETE FROM changes WHERE entity_type <> 'settings'")
            c.execute("UPDATE settings SET version = 1, ai_enabled = true, review_enabled = true, review_max_cards = 3, personal_context = ''")
        if MULTI:
            with db.control_tx() as c:
                c.execute("DELETE FROM pairing_codes")
                c.execute("DELETE FROM worker_heartbeat")
                c.execute("DELETE FROM usage WHERE user_id = %s OR user_id IS NULL", (USER,))
        api._attempts.clear()
        stubs.Llm.mode, stubs.Llm.gate, stubs.Llm.cost = "ok", None, None
        stubs.Llm.calls.clear()
        yield
        if MULTI:
            assert snapshot(OTHER) == _baseline, "另一个用户的数据被改动了"


def pair(http, platform="android"):
    from shiye import auth, db
    with db.write() as c:
        code = auth.new_code(c)["code"]
    did = str(uuid.uuid4())
    r = http.post("/v1/pairing/claim", json={"code": code, "device_id": did, "device_name": platform, "platform": platform, "timezone": "Asia/Taipei",
                                              "account_isolation": True})
    assert r.status_code == 201, r.text
    return Api(http, r.json()["token"], did)


@pytest.fixture
def phone(http):
    return pair(http)


@pytest.fixture
def mac(http):
    return pair(http, "macos")


@pytest.fixture
def web():
    return WEB_URL


@pytest.fixture
def capture(phone):
    def go(text="", api=None, expect=201, **kw):
        b = {"id": str(uuid.uuid4()), "text": text, "captured_at": "2026-12-19T01:15:00Z", "timezone": "Asia/Taipei"} | kw
        return (api or phone)("POST", "/v1/items", b, expect=expect)["item"]
    return go


@pytest.fixture
def drain():
    """在当前进程里跑完所有已到期任务。"""
    import threading
    import time

    from shiye import db, worker

    def go(limit=60):
        stop, n = threading.Event(), 0
        idle = 0
        while n < limit and idle < 3:
            with db.tx() as c:
                job = worker.claim(c, "test")
            if job:
                worker.execute(job, stop)
                n, idle = n + 1, 0
            else:
                with db.tx() as c:
                    soon = c.execute("SELECT 1 FROM jobs WHERE state = 'queued' AND run_at < now() + interval '2 seconds'").fetchone()
                idle += 0 if soon else 3
                time.sleep(0.05)
        return n
    return go
