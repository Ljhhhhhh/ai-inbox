"""restore.sh 在任意一步被强杀后的状态与重跑结果。用本机 PostgreSQL 代替容器，逐个中断每次 docker 调用。"""
import hashlib
import os
import subprocess
import sys
import tarfile
from pathlib import Path

import psycopg
import pytest
from conftest import _pg

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = Path(os.environ.get("RESTORE_SCRIPT", ROOT / "scripts/restore.sh"))
DBS = ("shiye", "shiye_restore", "shiye_before_restore")
KEPT, LOST, REPAIRED, LATE, ITEM = (f"00000000-0000-4000-8000-0000000000{n}" for n in (11, 12, 13, 14, 21))
HIGH = 2_000_000_000  # 高于时间基准，丢了版本下限就会退回去
SHIM = r'''#!/bin/bash
# 代替 docker compose：数据库命令直接连本机，/data 换成临时目录。第 $KILL_AFTER 次或内容含 $KILL_AFTER 的调用完成后，强杀整个进程组
while ! mkdir "$SHIM/lock" 2>/dev/null; do :; done
n=$(($(cat "$SHIM/n") + 1)); echo $n >"$SHIM/n"; rmdir "$SHIM/lock"; all="$*"
shift 3
case "$1 $2" in
  "exec -T") shift 3; "$@" ;;
  "run --rm") shift 5; args=(); for a in "$@"; do args+=("${a//\/data/$DATA}"); done
    "${args[@]}" ;;
  "up -d") [[ " $* " != *" api "* ]] || psql -U shiye -d shiye -qtAc "SELECT" ;;
  stop*) ;;
  *) echo "未知调用 $*" >&2; exit 99 ;;
esac
rc=$?
[[ -z ${KILL_AFTER:-} || $n != "$KILL_AFTER" && ! ( $KILL_AFTER == *[a-zA-Z]* && $all == *"$KILL_AFTER"* ) ]] || kill -9 0
exit $rc
'''


def sql(db, query, *args):
    with psycopg.connect(f"postgresql://shiye@127.0.0.1:{_pg}/{db}", autocommit=True) as c:
        cur = c.execute(query, args or None)
        return cur.fetchall() if cur.description else None


def exists(db):
    return bool(sql("postgres", "SELECT 1 FROM pg_database WHERE datname = %s", db))


def drop(*dbs):
    for d in dbs:
        sql("postgres", f"DROP DATABASE IF EXISTS {d} WITH (FORCE)")


def put(root: Path, **files):
    root.mkdir(exist_ok=True)
    for k, v in files.items():
        (root / k).write_text(v)


@pytest.fixture
def env(tmp_path):
    e = dict(os.environ) | {"PGHOST": "127.0.0.1", "PGPORT": str(_pg), "SHIM": str(tmp_path / "shim"), "DATA": str(tmp_path / "data"),
                            "SHIYE_DATABASE_URL": f"postgresql://shiye@127.0.0.1:{_pg}/shiye", "SHIYE_ENV_FILE": "/dev/null",
                            "PATH": f"{tmp_path / 'shim'}:{Path(sys.executable).parent}:{os.environ['PATH']}"}
    put(tmp_path / "shim", docker=SHIM, n="0")
    (tmp_path / "shim/docker").chmod(0o755)
    (tmp_path / "data").mkdir()
    drop(*DBS, "seed")
    yield e
    drop(*DBS, "seed")


class Site:
    """备份之后：一台设备被撤销，一台撤销后重新配对，一台新配对，条目和附件都有新内容。"""

    def __init__(self, env, tmp):
        self.env, self.data, self.backup = env, tmp / "data", tmp / "shiye-backup"
        sql("postgres", "CREATE DATABASE shiye")
        subprocess.run(["shiye", "migrate"], env=env, check=True, capture_output=True)
        sql("shiye", "INSERT INTO devices (id, name, platform, timezone, token_hash) VALUES (%s,'a','android','UTC','kept'), "
            "(%s,'b','macos','UTC','lost'), (%s,'c','macos','UTC','repaired-old')", KEPT, LOST, REPAIRED)
        sql("shiye", "INSERT INTO items (id, type, source_kind, note, captured_at, timezone) VALUES (%s,'idea','text','备份',now(),'UTC')", ITEM)
        sql("shiye", "INSERT INTO changes (entity_type, entity_id, seq, op, version) VALUES ('item', %s, nextval('change_seq'), 'upsert', 1)", ITEM)
        put(tmp / "attachments", a="备份")
        self.pack(self.backup, tmp / "attachments")
        sql("shiye", "UPDATE devices SET revoked_at = now() WHERE id = %s", LOST)
        sql("shiye", "UPDATE devices SET token_hash = 'repaired-new' WHERE id = %s", REPAIRED)
        sql("shiye", "INSERT INTO devices (id, name, platform, timezone, token_hash) VALUES (%s,'d','other','UTC','late')", LATE)
        sql("shiye", "UPDATE items SET note = '现有', version = %s", HIGH)
        sql("shiye", "UPDATE changes SET version = %s WHERE entity_type = 'item'", HIGH)
        sql("postgres", "CREATE DATABASE seed TEMPLATE shiye")
        self.reset()

    def pack(self, out, attachments):
        out.mkdir()
        subprocess.run(["pg_dump", "-U", "shiye", "-Fc", "-f", out / "db.dump", "shiye"], env=self.env, check=True)
        with tarfile.open(out / "attachments.tar", "w") as t:
            t.add(attachments, "attachments")
        (out / "SHA256SUMS").write_text("".join(
            f"{hashlib.sha256((out / f).read_bytes()).hexdigest()}  {f}\n" for f in ("db.dump", "attachments.tar")))

    def reset(self):
        drop(*DBS)
        sql("postgres", "CREATE DATABASE shiye TEMPLATE seed")
        subprocess.run(["rm", "-rf", *self.data.iterdir()], check=True)
        put(self.data / "attachments", a="现有", late="现有")

    def run(self, kill_after="", backup=None):
        (Path(self.env["SHIM"]) / "n").write_text("0")
        r = subprocess.run(["bash", SCRIPT, backup or self.backup, "--yes"], env=self.env | {"KILL_AFTER": str(kill_after)},
                           capture_output=True, text=True, start_new_session=True, timeout=60)
        return r, int((Path(self.env["SHIM"]) / "n").read_text())

    def can_start(self):
        try:
            return bool(sql("shiye", "SELECT 1"))
        except psycopg.OperationalError:
            return False

    def safe(self):
        """任何时刻：能启动的库不会放行已撤销的令牌，恢复前的数据库与附件至少有一份完整。"""
        if self.can_start():
            live = {r[0] for r in sql("shiye", "SELECT token_hash FROM devices WHERE revoked_at IS NULL")}
            assert not live & {"lost", "repaired-old"}, live
        assert any(exists(d) and sql("postgres", "SELECT datallowconn FROM pg_database WHERE datname = %s", d)[0][0]
                   and sql(d, "SELECT note FROM items") == [("现有",)] for d in ("shiye", "shiye_before_restore"))
        assert any((self.data / d / "late").is_file() and (self.data / d / "a").read_text() == "现有" for d in ("attachments", "attachments.old"))

    def restored(self):
        devices = {str(i): (h, gone) for i, h, gone in sql("shiye", "SELECT id, token_hash, revoked_at IS NOT NULL FROM devices")}
        assert devices == {KEPT: ("kept", False), LOST: ("lost", True), REPAIRED: ("repaired-new", False)}
        (note, version), = sql("shiye", "SELECT note, version FROM items")
        assert note == "备份" and version > HIGH
        assert sql("shiye", "SELECT version FROM changes WHERE entity_type = 'item'") == [(version,)]
        assert {p.name: p.read_text() for p in (self.data / "attachments").iterdir()} == {"a": "备份"}
        assert sorted(p.name for p in self.data.iterdir()) == ["attachments", "attachments.old"]
        assert not exists("shiye_restore") and self.can_start()
        assert sql("postgres", "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname = 'shiye'") == [(None,)]


@pytest.fixture
def site(env, tmp_path):
    return Site(env, tmp_path)


def test_interrupted_anywhere_then_rerun(site):
    r, calls = site.run()
    assert r.returncode == 0, r.stderr
    site.safe()
    site.restored()
    locked, again = [], 0
    for k in range(1, calls):  # 最后一次调用完成即恢复完成
        site.reset()
        r, _ = site.run(kill_after=k)
        assert r.returncode == -9, (k, r.returncode, r.stderr)
        site.safe()
        if not site.can_start():
            locked.append(k)
        r, again = site.run()
        assert r.returncode == 0, (k, r.stderr)
        site.safe()
        site.restored()
    assert locked  # 切换后到附件就位前，服务确实启动不了
    for j in range(1, again):  # 接着完成的过程再次中断
        site.reset()
        site.run(kill_after=locked[0])
        site.run(kill_after=j)
        site.safe()
        assert site.run()[0].returncode == 0
        site.safe()
        site.restored()


SWITCH = "RENAME TO shiye_before_restore"


def test_interrupted_between_attachment_moves(site):
    site.run(kill_after=SWITCH)
    (site.data / "attachments").rename(site.data / "attachments.old")
    assert site.run()[0].returncode == 0
    site.safe()
    site.restored()


def test_other_backup_is_refused_until_finished(site, tmp_path):
    site.run(kill_after=SWITCH)
    other = tmp_path / "shiye-other"
    subprocess.run(["cp", "-R", site.backup, other], check=True)
    (other / "extra").write_text("x")
    with (other / "SHA256SUMS").open("a") as f:
        f.write(f"{hashlib.sha256(b'x').hexdigest()}  extra\n")
    r, _ = site.run(backup=other)
    assert r.returncode == 1 and "shiye-backup" in r.stderr and not site.can_start()
    site.safe()
    assert site.run()[0].returncode == 0
    site.restored()
    assert site.run(backup=other)[0].returncode == 0  # 完成之后可以换别的备份


def test_unknown_states_are_refused(site):
    def refused(text):
        before = sql("postgres", "SELECT datname, oid FROM pg_database ORDER BY 1")
        r, _ = site.run()
        assert r.returncode == 1 and text in r.stderr and "没有改动" not in r.stderr, r.stderr
        assert sql("postgres", "SELECT datname, oid FROM pg_database ORDER BY 1") == before
    # 旧版脚本停在两次改名之间
    sql("postgres", "ALTER DATABASE shiye RENAME TO shiye_before_restore")
    refused("不存在")
    # 旧版脚本停在切换之后、补回撤销记录之前
    subprocess.run(["createdb", "-U", "shiye", "shiye"], env=site.env, check=True)
    subprocess.run(["pg_restore", "-U", "shiye", "-d", "shiye", site.backup / "db.dump"], env=site.env, check=True)
    refused("缺少设备撤销记录")
    drop("shiye")
    sql("postgres", "ALTER DATABASE shiye_before_restore RENAME TO shiye")
    sql("postgres", "ALTER DATABASE shiye ALLOW_CONNECTIONS false")
    refused("禁止连接")
    sql("postgres", "ALTER DATABASE shiye ALLOW_CONNECTIONS true")
    assert site.run()[0].returncode == 0
    site.restored()


def test_failure_before_switch_keeps_current_data(site):
    sql("postgres", "CREATE DATABASE shiye_before_restore TEMPLATE template0")
    with psycopg.connect(f"postgresql://shiye@127.0.0.1:{_pg}/shiye"):  # 还有连接时不能改名
        r, _ = site.run()
    assert r.returncode == 1 and "没有改动" in r.stderr and site.can_start()
    site.safe()
    assert site.run()[0].returncode == 0
    site.restored()


def test_new_machine_revokes_everyone(site):
    drop("shiye")
    sql("postgres", "CREATE DATABASE shiye")
    subprocess.run(["rm", "-rf", site.data / "attachments"], check=True)
    for k in ("", "shiye_restore --no-owner", "new-epoch", SWITCH, "attachments.new attachments;", "ALLOW_CONNECTIONS true"):
        drop(*DBS)
        sql("postgres", "CREATE DATABASE shiye")
        subprocess.run(["rm", "-rf", *site.data.iterdir()], check=True)
        assert site.run(kill_after=k)[0].returncode == (-9 if k else 0), k
        if site.can_start() and sql("shiye", "SELECT to_regclass('public.devices')") != [(None,)]:
            assert sql("shiye", "SELECT count(*) FROM devices WHERE revoked_at IS NULL") == [(0,)], k
        assert site.run()[0].returncode == 0, k
        assert sql("shiye", "SELECT count(*), count(revoked_at) FROM devices") == [(3, 3)] and (site.data / "attachments/a").read_text() == "备份"
