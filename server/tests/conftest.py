import os
import shutil
import socket
import subprocess
import tempfile
import uuid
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


def pytest_sessionstart(session):
    subprocess.run(["initdb", "-D", _tmp / "pg", "-U", "shiye", "-A", "trust", "-E", "UTF8", "--locale=C"], check=True, capture_output=True)
    subprocess.run(["pg_ctl", "-D", _tmp / "pg", "-w", "-l", _tmp / "pg.log", "-o",
                    f"-p {_pg} -c listen_addresses=127.0.0.1 -c unix_socket_directories='' -c fsync=off", "start"], check=True, capture_output=True)
    from shiye import db
    db.migrate()


def pytest_sessionfinish(session):
    from shiye import db
    db.close_pool()
    subprocess.run(["pg_ctl", "-D", _tmp / "pg", "-m", "immediate", "stop"], capture_output=True)
    shutil.rmtree(_tmp, ignore_errors=True)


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
    with db.write() as c:
        c.execute("TRUNCATE items, devices, pairing_codes, questions, review_cards, knowledge_drafts, jobs, ai_usage, worker_heartbeat, social_fetch_cache, external_fetch_quota, external_fetch_usage CASCADE")
        c.execute("DELETE FROM changes WHERE entity_type <> 'settings'")
        c.execute("UPDATE settings SET version = 1, ai_enabled = true, review_enabled = true, review_max_cards = 3, personal_context = ''")
    api._attempts.clear()
    stubs.Llm.mode, stubs.Llm.gate, stubs.Llm.cost = "ok", None, None
    stubs.Llm.calls.clear()


def pair(http, platform="android"):
    from shiye import auth, db
    with db.write() as c:
        code = auth.new_code(c)["code"]
    did = str(uuid.uuid4())
    r = http.post("/v1/pairing/claim", json={"code": code, "device_id": did, "device_name": platform, "platform": platform, "timezone": "Asia/Taipei"})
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
