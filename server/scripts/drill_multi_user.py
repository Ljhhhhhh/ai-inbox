"""多用户模式 Docker Compose 只读容器端到端演练。

在独立 compose 项目（shiye-mu-drill）中验证：
1. read_only: true / tmpfs / cap_drop: ALL 容器下 migrate + api + worker 启动与 /v1/health /v1/ready /privacy
2. shiye preflight 自检、多用户建号与配对（含拒绝不声明账号隔离的旧版客户端 426）
3. 双用户写入、附件上传、跨用户越权隔离、shiye site-usage --days 14
4. scripts/backup.sh -> scripts/restore-user.sh 单用户恢复（验证旁观用户零影响）
5. GET /v1/export 导出校验 -> POST /v1/account/delete 彻底注销 -> restore-user.sh 默认拒绝复活
6. scripts/restore.sh 整站多用户恢复 -> scripts/prune-backups.sh --dry-run

用法：uv run python scripts/drill_multi_user.py [--port 18792] [--keep]
"""
import argparse
import hashlib
import io
import json
import os
import secrets
import shutil
import subprocess
import tempfile
import time
import uuid
import zipfile
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parent.parent
p = argparse.ArgumentParser()
p.add_argument("--port", type=int, default=18792)
p.add_argument("--keep", action="store_true")
p.add_argument("--no-build", action="store_true", help="复用已构建的 shiye-server:mu-drill 镜像")
a = p.parse_args()

TAG = "mu-drill"
work = Path(tempfile.mkdtemp(prefix="shiye-mu-drill-"))
env_file = work / "env"
backups_dir = work / "backups"
conf = {
    "SHIYE_ENV_FILE": env_file,
    "SHIYE_DB_PASSWORD": secrets.token_hex(24),
    "SHIYE_HOST_PORT": a.port,
    "SHIYE_PUBLIC_BASE_URL": f"http://127.0.0.1:{a.port}",
    "SHIYE_IMAGE_TARGET": "final",
    "SHIYE_MODELS_PATH": work,
    "SHIYE_MULTI_USER": "true",
    "SHIYE_SMTP_HOST": "smtp.drill.invalid",
    "SHIYE_SMTP_PORT": "465",
    "SHIYE_SMTP_FROM": "login@drill.invalid",
    "SHIYE_SITE_MONTHLY_BUDGET_USD": "20",
}
env_file.touch(0o600)
env_file.write_text("".join(f"{k}={v}\n" for k, v in conf.items()), encoding="utf-8")
ENV = {k: v for k, v in os.environ.items() if not k.startswith("SHIYE_")} | {
    "COMPOSE_PROJECT_NAME": "shiye-mu-drill",
    "SHIYE_ENV_FILE": str(env_file),
    "SHIYE_IMAGE_TAG": TAG,
}
T0 = time.time()


def step(msg: str) -> None:
    print(f"[{time.time() - T0:6.1f}s] {msg}", flush=True)


def sh(*cmd, ok: bool = True, **kw):
    r = subprocess.run([str(c) for c in cmd], cwd=ROOT, env=ENV, capture_output=True, text=True, **kw)
    if ok and r.returncode:
        raise SystemExit(f"失败：{cmd}\nSTDOUT:\n{r.stdout[-2000:]}\nSTDERR:\n{r.stderr[-3000:]}")
    return r


def dc(*cmd, **kw):
    return sh("docker", "compose", "--env-file", env_file, *cmd, **kw)


def cli(*args, ok: bool = True):
    return dc("exec", "-T", "api", "shiye", *args, ok=ok)


class Device:
    def __init__(self, name: str, code: str, *, isolate: bool = True):
        self.http = httpx.Client(base_url=f"http://127.0.0.1:{a.port}", trust_env=False, timeout=30)
        self.id = str(uuid.uuid4())
        body = {
            "code": code,
            "device_id": self.id,
            "device_name": name,
            "platform": "other",
            "app_version": "1.11.1",
            "timezone": "Asia/Shanghai",
            "account_isolation": isolate,
        }
        r = self.http.post("/v1/pairing/claim", json=body, headers={"Idempotency-Key": str(uuid.uuid4())})
        self.claim_response = r
        if isolate:
            assert r.status_code == 201, (r.status_code, r.text)
            self.token = r.json()["token"]
            self.http.headers["Authorization"] = f"Bearer {self.token}"

    def __call__(self, method: str, path: str, body=None, expect=None, **kw):
        headers = kw.pop("headers", {})
        if method in ("POST", "PUT", "DELETE") and path != "/v1/account/delete" and "Idempotency-Key" not in headers:
            headers = {"Idempotency-Key": str(uuid.uuid4())} | headers
        r = self.http.request(method, path, json=body, headers=headers, **kw)
        if expect is not None:
            assert r.status_code == expect, (method, path, r.status_code, r.text[:400])
        else:
            assert r.status_code < 300, (method, path, r.status_code, r.text[:400])
        return r


def capture_with_attachment(dev: Device, text: str, payload: bytes, filename: str) -> tuple[str, str]:
    item_id = str(uuid.uuid4())
    att_id = str(uuid.uuid4())
    dev("POST", "/v1/items", {
        "id": item_id,
        "text": text,
        "captured_at": "2026-12-26T12:00:00Z",
        "timezone": "Asia/Shanghai",
        "attachments": [{
            "id": att_id,
            "kind": "file",
            "filename": filename,
            "mime_type": "text/plain",
            "byte_size": len(payload),
            "sha256": hashlib.sha256(payload).hexdigest(),
            "duration_ms": None,
        }],
    }, expect=201)
    dev("PATCH", f"/v1/attachments/{att_id}/content", content=payload,
        headers={"Content-Type": "application/octet-stream", "Upload-Offset": "0"}, expect=200)
    return item_id, att_id


def wait_ready(client: httpx.Client) -> None:
    for _ in range(45):
        r = client.get("/v1/ready")
        if r.status_code == 200:
            return
        time.sleep(1)
    raise SystemExit(f"/v1/ready 未就绪：{r.status_code} {r.text}")


def main() -> None:
    anon = httpx.Client(base_url=f"http://127.0.0.1:{a.port}", trust_env=False, timeout=20)
    try:
        step("1. 构建镜像并启动多用户只读容器栈（db + migrate + api + worker）")
        dc("up", "-d", *([] if a.no_build else ["--build"]), "--wait")
        wait_ready(anon)
        health = anon.get("/v1/health").json()
        assert health["login_method"] == "email", health
        priv = anon.get("/privacy")
        assert priv.status_code == 200 and "浮标隐私政策" in priv.text, (priv.status_code, priv.text[:200])

        step("2. 容器内执行 shiye preflight 自检（验证只读容器 /data 与 cache.key 可写）")
        pf = cli("preflight")
        assert "自检通过：FAIL=0" in pf.stdout, pf.stdout

        step("3. 创建用户甲、乙并验证旧版客户端（未声明隔离）被 409 client_upgrade_required 拒绝")
        alice_id = cli("user-add", "--email", "alice@drill.test", "--plan", "trial").stdout.strip()
        bob_id = cli("user-add", "--email", "bob@drill.test", "--plan", "standard").stdout.strip()
        old_code = cli("pair-code", "--user", alice_id).stdout.splitlines()[0]
        old_dev = Device("old-client", old_code, isolate=False)
        assert old_dev.claim_response.status_code == 409 and old_dev.claim_response.json()["error"]["code"] == "client_upgrade_required", (
            old_dev.claim_response.status_code, old_dev.claim_response.text)

        alice_code = cli("pair-code", "--user", alice_id).stdout.splitlines()[0]
        bob_code = cli("pair-code", "--user", bob_id).stdout.splitlines()[0]
        alice = Device("alice-phone", alice_code)
        bob = Device("bob-phone", bob_code)

        step("4. 双用户写入条目与二进制附件，并验证跨用户越权访问被拒绝")
        a_bytes = b"alice-docker-attachment-payload-001"
        b_bytes = b"bob-docker-attachment-payload-002"
        a_item, a_att = capture_with_attachment(alice, "甲的容器内测试笔记", a_bytes, "alice.txt")
        b_item, b_att = capture_with_attachment(bob, "乙的容器内测试笔记", b_bytes, "bob.txt")

        # 互不可见
        alice("GET", f"/v1/items/{b_item}", expect=404)
        bob("GET", f"/v1/items/{a_item}", expect=404)
        alice("GET", f"/v1/attachments/{b_att}/content", expect=404)
        bob("GET", f"/v1/attachments/{a_att}/content", expect=404)
        assert alice("GET", f"/v1/attachments/{a_att}/content").content == a_bytes
        assert bob("GET", f"/v1/attachments/{b_att}/content").content == b_bytes

        su = cli("site-usage", "--days", "14").stdout
        assert "近 14 天全站费用" in su and "统计口径：14 天" in su, su

        step("5. 运行 scripts/backup.sh 备份运行中的多用户容器")
        backup_path = Path(sh(ROOT / "scripts/backup.sh", backups_dir).stdout.strip().splitlines()[-1])
        sv = (backup_path / "schema_version").read_text(encoding="utf-8").strip()
        assert sv.startswith("multi:"), sv

        step("6. 备份后篡改甲并给乙新增记录，再执行 scripts/restore-user.sh 只恢复甲")
        alice("DELETE", f"/v1/items/{a_item}", expect=200)
        b_item2 = str(uuid.uuid4())
        bob("POST", "/v1/items", {"id": b_item2, "text": "乙备份后新增记录必须保留", "captured_at": "2026-12-26T12:05:00Z", "timezone": "Asia/Shanghai"}, expect=201)
        sh(ROOT / "scripts/restore-user.sh", backup_path, alice_id, "--yes")
        wait_ready(anon)

        assert alice("GET", f"/v1/items/{a_item}").json()["raw_text"] == "甲的容器内测试笔记"
        assert alice("GET", f"/v1/attachments/{a_att}/content").content == a_bytes
        bob_items = {it["id"] for it in bob("GET", "/v1/items").json()["items"]}
        assert {b_item, b_item2} <= bob_items, bob_items

        step("7. 甲导出便携 ZIP -> 自助注销 -> 验证 restore-user.sh 默认拒绝复活已注销用户")
        exp = alice("GET", "/v1/export")
        with zipfile.ZipFile(io.BytesIO(exp.content)) as zf:
            assert zf.testzip() is None
            portable = json.loads(zf.read("portable.json"))
            assert portable["format_version"] == 2 and len(portable["items"]) == 1
        del_r = alice("POST", "/v1/account/delete", {"confirm": "注销账号", "email": "alice@drill.test"}, expect=200)
        assert del_r.json()["status"] == "deleted"

        refused = sh(ROOT / "scripts/restore-user.sh", backup_path, alice_id, "--yes", ok=False)
        assert refused.returncode != 0 and "默认拒绝复活" in refused.stderr, (refused.returncode, refused.stderr)
        # 乙仍完好无损
        assert bob("GET", f"/v1/items/{b_item2}").json()["raw_text"] == "乙备份后新增记录必须保留"
        assert bob("GET", f"/v1/attachments/{b_att}/content").content == b_bytes

        step("8. 运行 scripts/restore.sh 整站多用户恢复并校验 scripts/prune-backups.sh --dry-run")
        sh(ROOT / "scripts/restore.sh", backup_path, "--yes")
        wait_ready(anon)
        users_out = cli("user-list").stdout
        assert alice_id in users_out and bob_id in users_out, users_out
        # 整站恢复后用新配对码验证甲乙附件均完好
        alice2 = Device("alice-after-restore", cli("pair-code", "--user", alice_id).stdout.splitlines()[0])
        bob2 = Device("bob-after-restore", cli("pair-code", "--user", bob_id).stdout.splitlines()[0])
        assert alice2("GET", f"/v1/attachments/{a_att}/content").content == a_bytes
        assert bob2("GET", f"/v1/attachments/{b_att}/content").content == b_bytes

        prune = sh(ROOT / "scripts/prune-backups.sh", backups_dir, "--days", "0", "--dry-run").stdout
        assert backup_path.name in prune, prune
        step("全部 8 项多用户 Docker 只读容器演练通过！")
    finally:
        if not a.keep:
            step("清理独立 compose 容器、数据卷和临时目录")
            dc("down", "-v", "--remove-orphans", ok=False)
            shutil.rmtree(work, ignore_errors=True)
        else:
            print("已保留演练环境：", work)


if __name__ == "__main__":
    main()
