"""真实 API 与后台进程：强杀、重启、备份恢复。"""
import os
import signal
import subprocess
import sys
import time
import uuid

import httpx
import stubs
from conftest import MULTI, free_port, pair

U = lambda: str(uuid.uuid4())  # noqa: E731


def spawn(cmd, **env):
    base = {k: v for k, v in os.environ.items() if not (MULTI and k == "SHIYE_FETCH_ALLOW_PRIVATE_HOSTS")}
    return subprocess.Popen([sys.executable, "-m", "shiye.cli", cmd], env={**base, **env}, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def until(fn, timeout=20):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        try:
            if v := fn():
                return v
        except httpx.HTTPError:
            pass
        time.sleep(0.1)
    raise AssertionError("超时")


def test_kill_worker_and_api(http, web):
    import threading
    token = pair(http).token
    port = str(free_port())
    base = f"http://127.0.0.1:{port}"
    h = lambda: {"Authorization": f"Bearer {token}", "Idempotency-Key": U()}  # noqa: E731
    stubs.Llm.gate = threading.Event()
    api, w = spawn("api", SHIYE_PORT=port), spawn("worker", SHIYE_JOB_LEASE_SECONDS="3")
    try:
        until(lambda: httpx.get(base + "/v1/ready", trust_env=False).status_code == 200)
        i = U()
        # 多用户模式启动时不允许访问内网测试网页，改用补充正文触发同样的提炼
        source = {"text": "交接记录"} if MULTI else {"url": web + "/article"}
        body = {"id": i, **source, "captured_at": "2026-12-19T01:00:00Z", "timezone": "Asia/Taipei"}
        assert httpx.post(base + "/v1/items", json=body, headers=h(), trust_env=False).status_code == 201
        if MULTI:
            manual = {"base_version": 1, "text": "夜班交接要核对温度和压力，记录异常并签字确认。" * 20}
            assert httpx.put(f"{base}/v1/items/{i}/manual-content", json=manual, headers=h(), trust_env=False).status_code < 300
        until(lambda: stubs.Llm.calls)
        w.send_signal(signal.SIGKILL)
        w.wait()
        api.send_signal(signal.SIGKILL)
        api.wait()
        stubs.Llm.gate.set()
        api, w = spawn("api", SHIYE_PORT=port), spawn("worker", SHIYE_JOB_LEASE_SECONDS="3")
        get = lambda: httpx.get(f"{base}/v1/items/{i}", headers=h(), trust_env=False).json()  # noqa: E731
        it = until(lambda: (x := get()).get("analysis") and x)
        assert it["processing"]["state"] == "idle" and len(stubs.Llm.calls) == 3  # 被杀前的提炼调用，重跑的提炼与核对
        w.send_signal(signal.SIGTERM)
        assert w.wait(25) == 0
    finally:
        for p in (api, w):
            p.kill()


def test_migrate_is_repeatable():
    from shiye import db
    assert db.migrate() == []
