"""备份恢复与升级回退演练。在独立的 compose 项目中运行，只用合成内容，结束后删除该项目的容器与数据卷。

用法：python scripts/drill.py [--audio 录音文件 --models 模型目录 --model-file ggml-base.bin] [--port 18791] [--keep]
"""
import argparse
import hashlib
import os
import secrets
import shutil
import subprocess
import tempfile
import time
import uuid
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parent.parent
p = argparse.ArgumentParser()
p.add_argument("--audio", type=Path)
p.add_argument("--models", type=Path)
p.add_argument("--model-file", default="ggml-base.bin")
p.add_argument("--port", type=int, default=18791)
p.add_argument("--keep", action="store_true")
a = p.parse_args()
OLD, NEW = "drill-old", "drill-new"
work = Path(tempfile.mkdtemp(prefix="shiye-drill-"))
env_file = work / "env"
conf = {"SHIYE_ENV_FILE": env_file, "SHIYE_DB_PASSWORD": secrets.token_hex(24), "SHIYE_HOST_PORT": a.port,
        "SHIYE_PUBLIC_BASE_URL": f"http://127.0.0.1:{a.port}", "SHIYE_IMAGE_TARGET": "with-whisper" if a.audio else "final",
        "SHIYE_MODELS_PATH": a.models or work}
if a.audio:
    conf |= {"SHIYE_STT_PROVIDER": "whisper_cpp", "SHIYE_STT_WHISPER_MODEL": f"/models/{a.model_file}"}
env_file.touch(0o600)
env_file.write_text("".join(f"{k}={v}\n" for k, v in conf.items()))
ENV = {k: v for k, v in os.environ.items() if not k.startswith("SHIYE_")} | {
    "COMPOSE_PROJECT_NAME": "shiye-drill", "SHIYE_ENV_FILE": str(env_file)}


def sh(*cmd, tag=OLD, ok=True, **kw):
    r = subprocess.run([str(c) for c in cmd], cwd=ROOT, env=ENV | {"SHIYE_IMAGE_TAG": tag}, capture_output=True, text=True, **kw)
    if ok and r.returncode:
        raise SystemExit(f"失败：{cmd}\n{r.stdout[-2000:]}\n{r.stderr[-3000:]}")
    return r


def dc(*cmd, **kw):
    return sh("docker", "compose", "--env-file", env_file, *cmd, **kw)


def killed_restore(backup, after):
    """运行恢复脚本，匹配 after 的那次 docker 调用完成后立即强杀整个进程组。"""
    fake = work / "bin/docker"
    fake.parent.mkdir(exist_ok=True)
    fake.write_text(f'#!/bin/bash\n"{shutil.which("docker")}" "$@"\nrc=$?\n[[ "$*" != *"$DRILL_KILL"* ]] || kill -9 0\nexit $rc\n')
    fake.chmod(0o755)
    r = subprocess.run([ROOT / "scripts/restore.sh", backup, "--yes"], cwd=ROOT, capture_output=True, text=True, start_new_session=True,
                       env=ENV | {"SHIYE_IMAGE_TAG": OLD, "DRILL_KILL": after, "PATH": f"{fake.parent}:{ENV['PATH']}"})
    assert r.returncode == -9, (after, r.returncode, r.stderr[-1500:])


def step(text):
    print(f"[{time.time() - T0:6.1f}s] {text}", flush=True)


class Device:
    def __init__(self, name, code, keep=None):
        self.http = httpx.Client(base_url=f"http://127.0.0.1:{a.port}", trust_env=False, timeout=30)
        self.id = keep or str(uuid.uuid4())
        out = self("POST", "/v1/pairing/claim", {"code": code, "device_id": self.id, "device_name": name, "platform": "other",
                                                 "app_version": "1", "timezone": "Asia/Taipei"})
        self.http.headers["Authorization"] = "Bearer " + out["token"]

    def __call__(self, m, path, body=None, expect=None, op=None, **kw):
        h = {"Idempotency-Key": op or str(uuid.uuid4())} if m in ("POST", "PUT", "DELETE") or body else {}
        r = self.http.request(m, path, json=body, headers=h | kw.pop("headers", {}), **kw)
        assert r.status_code == expect if expect else r.status_code < 300, (m, path, r.status_code, r.text[:400])
        return r if "content-disposition" in r.headers else r.json()

    def sync(self, cursor=""):
        state = {}
        while True:
            o = self("GET", f"/v1/sync/changes?cursor={cursor}&limit=100")
            for c in o["changes"]:
                state[c["entity_type"], c["entity_id"]] = c
            cursor = o["next_cursor"]
            if not o["has_more"]:
                return state, cursor


def code():
    return dc("exec", "-T", "api", "shiye", "pair-code").stdout.splitlines()[0]


def item(text):
    return {"id": str(uuid.uuid4()), "text": text, "captured_at": "2026-12-19T01:00:00Z", "timezone": "Asia/Taipei"}


def stable(d):
    """恢复会抬高版本号并要求重新登记提醒，重新配对会刷新更新时间，其余内容必须不变。"""
    if isinstance(d, dict):
        return {k: stable(v) for k, v in d.items() if k not in ("version", "plan_version", "setup_state", "deliveries", "updated_at")}
    return d


seen = {"version": 5, "plan": 5}
T0 = time.time()
try:
    dc("down", "-v", "--remove-orphans")
    dc("up", "-d", "--build", "--wait", "--wait-timeout", "300")
    step("旧版本已启动")
    phone, mac, tablet = Device("手机", code()), Device("Mac", code()), Device("平板", code())
    idea, task = item("夜班交接只留未闭环事项"), item("提醒我核对试产清单")
    op_idea = str(uuid.uuid4())
    phone("POST", "/v1/items", idea, op=op_idea)
    phone("POST", "/v1/items", task)
    plan = {"base_version": 0, "remind_at": "2040-01-01T01:00:00Z", "timezone": "Asia/Taipei"}
    rid = phone("PUT", f"/v1/items/{task['id']}/reminder", plan)["id"]
    data = a.audio.read_bytes() if a.audio else "合成附件".encode() * 1000
    aid = str(uuid.uuid4())
    voice = item("") | {"attachments": [{"id": aid, "kind": "audio" if a.audio else "file",
                                          "filename": a.audio.name if a.audio else "a.txt",
                                          "mime_type": "audio/mp4" if a.audio else "text/plain", "byte_size": len(data),
                                          "sha256": hashlib.sha256(data).hexdigest(), "duration_ms": None}]}
    phone("POST", "/v1/items", voice)
    phone("PATCH", f"/v1/attachments/{aid}/content", content=data, headers={"Upload-Offset": "0"})
    if a.audio:
        end = time.time() + 180
        while (v := phone("GET", f"/v1/items/{voice['id']}"))["processing"]["state"] not in ("idle", "failed"):
            assert time.time() < end, v["processing"]
            time.sleep(0.5)
        assert v["transcription"]["text"], v
        step(f"容器内真实转写：{v['transcription']['text']}")
    before, cursor = phone.sync()

    backup = Path(sh("scripts/backup.sh", work / "backups").stdout.strip())
    step(f"已备份 {sorted(f.name for f in backup.iterdir())}")

    # 备份之后的变化，恢复后应全部消失
    phone("DELETE", f"/v1/items/{idea['id']}")
    phone("PUT", f"/v1/items/{task['id']}/reminder", plan | {"base_version": 1, "remind_at": "2041-01-01T01:00:00Z"})
    late = item("备份之后才收录")
    op_late = str(uuid.uuid4())
    phone("POST", "/v1/items", late, op=op_late)
    phone("DELETE", f"/v1/devices/{mac.id}")
    mac("GET", "/v1/items", expect=401)
    phone("DELETE", f"/v1/devices/{tablet.id}")
    lost_tablet, tablet = tablet, Device("平板", code(), keep=tablet.id)  # 撤销后重新配对，旧令牌不得因恢复而复活

    def access():
        mac("GET", "/v1/items", expect=401)
        lost_tablet("GET", "/v1/items", expect=401)
        tablet("GET", "/v1/items")

    access()

    # 损坏的备份必须在改动之前被拒绝
    bad = work / "bad"
    sh("cp", "-R", backup, bad)
    with (bad / "db.dump").open("ab") as f:
        f.write(b"x")
    r = sh("scripts/restore.sh", bad, "--yes", ok=False)
    assert r.returncode and "未做任何改动" in r.stderr and phone("GET", f"/v1/items/{late['id']}")
    step("损坏的备份被拒绝，现有数据未变")

    def check(label):
        phone("GET", f"/v1/sync/changes?cursor={cursor}", expect=410)
        after, _ = phone.sync()
        keys = {k for k, c in before.items() if c["op"] == "upsert"}
        assert keys == {k for k, c in after.items() if c["op"] == "upsert"}, keys ^ set(after)
        assert all(stable(after[k]["data"]) == stable(before[k]["data"]) for k in keys if k[0] in ("item", "reminder")), label
        assert all(after[k]["data"]["version"] > seen["version"] for k in keys if k[0] == "item")
        assert after["reminder", rid]["data"]["plan_version"] > seen["plan"] and not after["reminder", rid]["data"]["deliveries"]
        seen.update(version=max(c["version"] for c in after.values()), plan=after["reminder", rid]["data"]["plan_version"])
        assert [k for k in after if k[0] == "reminder"] == [("reminder", rid)]
        got = phone("GET", f"/v1/attachments/{aid}/content")
        assert hashlib.sha256(got.content).hexdigest() == hashlib.sha256(data).hexdigest()
        assert phone("POST", "/v1/items", idea, op=op_idea)["item"]["id"] == idea["id"]  # 旧操作重放不产生第二条
        step(label)

    killed_restore(backup, "new-epoch")
    dc("up", "-d", "--no-build", "--wait")
    assert phone("GET", f"/v1/items/{late['id']}")["raw_text"] == late["text"]
    access()
    step("切换前中断：直接启动仍是恢复前的数据，已撤销的设备不能访问")
    other = work / "other"
    sh("cp", "-R", backup, other)
    (other / "note").write_text("x")
    with (other / "SHA256SUMS").open("a") as f:
        f.write(f"{hashlib.sha256(b'x').hexdigest()}  note\n")
    killed_restore(backup, "RENAME TO shiye_before_restore")
    assert dc("up", "-d", "--no-build", "--wait", "api", "worker", ok=False).returncode
    r = sh("scripts/restore.sh", other, "--yes", ok=False)
    assert r.returncode and backup.name in r.stderr, r.stderr
    step("切换后中断：附件就位前服务不能启动，换用其他备份会被拒绝")
    sh("scripts/restore.sh", backup, "--yes")
    check("重跑后恢复完成：条目、提醒、附件与备份一致，旧游标返回 410，提醒只有一份")
    access()
    kept = dc("exec", "-T", "db", "psql", "-U", "shiye", "-d", "shiye_before_restore", "-tAc", f"select count(*) from items where id = '{late['id']}'")
    assert kept.stdout.strip() == "1"
    step("备份后撤销的设备和重新配对前的旧令牌仍被拒绝，恢复前的数据库完整保留")
    phone("POST", "/v1/items", late, op=op_late)  # 客户端离线队列仍可补回备份之后的收录
    phone("DELETE", f"/v1/items/{late['id']}")

    # 恢复后短时间内多次修改，版本会跑到时间基准前面，再恢复同一备份仍须更高
    for n in range(40):
        now = phone("GET", f"/v1/items/{task['id']}")
        phone("PATCH", f"/v1/items/{task['id']}", {"base_version": now["version"], "note": f"第 {n} 次"})
        phone("PUT", f"/v1/items/{task['id']}/reminder", plan | {"base_version": now["task"]["reminder"]["version"]})
    now = phone("GET", f"/v1/items/{task['id']}")
    seen.update(version=now["version"], plan=now["task"]["reminder"]["plan_version"])
    killed_restore(backup, "attachments.new attachments;")
    killed_restore(backup, "ALLOW_CONNECTIONS true")
    killed_restore(backup, "up -d --wait api worker")
    access()
    sh("scripts/restore.sh", backup, "--yes")
    access()
    check(f"再次恢复同一备份，其间在附件就位、解锁、启动后各中断一次，版本仍高于恢复前的 {seen['version']}")

    # 升级：新镜像多一个迁移
    sh("docker", "build", "-t", f"shiye-server:{NEW}", "-", input=(
        f"FROM shiye-server:{OLD}\nUSER root\nRUN cd /tmp && python -c \"import shiye.db as d; "
        "(d.MIGRATIONS / '0099_drill.sql').write_text('CREATE TABLE drill_marker (id int)')\"\nUSER shiye\n"))
    backup2 = Path(sh("scripts/backup.sh", work / "backups").stdout.strip())
    before, cursor = phone.sync()
    dc("up", "-d", "--no-build", "--wait", tag=NEW)
    now, _ = phone.sync()
    assert now == before
    assert "99" in dc("exec", "-T", "db", "psql", "-U", "shiye", "-tAc", "select max(version) from schema_migrations").stdout
    step("已升级，新迁移生效，数据与游标不变")

    r = dc("up", "-d", "--no-build", "--wait", ok=False)
    assert r.returncode and "比当前程序新" in dc("logs", "migrate").stdout
    step("直接换回旧镜像被拒绝启动，不会在新结构上写数据")
    sh("scripts/restore.sh", backup2, "--yes")
    check("用升级前备份回退到旧版本，数据一致")

    dc("down", "-v")
    sh("scripts/restore.sh", backup2, "--yes")
    phone("GET", "/v1/items", expect=401)
    keep, phone = phone.id, Device("手机", code(), keep=phone.id)
    assert phone.id == keep
    check("在空机器上恢复，设备重新配对后数据一致")
    print("演练通过")
finally:
    if not a.keep:
        dc("down", "-v", "--remove-orphans", ok=False)
        for t in (OLD, NEW):
            sh("docker", "rmi", f"shiye-server:{t}", ok=False)
        subprocess.run(["rm", "-rf", str(work)])
