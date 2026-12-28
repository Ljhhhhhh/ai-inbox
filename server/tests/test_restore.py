"""restore.sh 在任意一步被强杀后的状态与重跑结果。用本机 PostgreSQL 代替容器，逐个中断每次 docker 调用。"""
import hashlib
import os
import queue
import shutil
import subprocess
import sys
import tarfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import psycopg
import pytest
from conftest import MULTI, _pg, free_port

pytestmark = pytest.mark.skipif(MULTI, reason="restore.sh 只支持单人备份，多用户备份与恢复在第 4 期")
ROOT = Path(__file__).resolve().parent.parent
SCRIPT = Path(os.environ.get("RESTORE_SCRIPT", ROOT / "scripts/restore.sh"))
DBS = ("shiye", "shiye_restore", "shiye_before_restore")
KEPT, LOST, REPAIRED, LATE, ITEM = (f"00000000-0000-4000-8000-0000000000{n}" for n in (11, 12, 13, 14, 21))
HIGH = 2_000_000_000  # 高于时间基准，丢了版本下限就会退回去
WORKERS = min(4, os.cpu_count() or 1)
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


def _sql(pg: int, db: str, query: str, *args):
    with psycopg.connect(f"postgresql://shiye@127.0.0.1:{pg}/{db}", autocommit=True) as c:
        cur = c.execute(query, args or None)
        return cur.fetchall() if cur.description else None


def put(root: Path, **files):
    root.mkdir(parents=True, exist_ok=True)
    for k, v in files.items():
        (root / k).write_text(v)


def _clear_dir(root: Path) -> None:
    for p in root.iterdir():
        if p.is_dir() and not p.is_symlink():
            shutil.rmtree(p)
        else:
            p.unlink(missing_ok=True)


def _start_pg(pg_dir: Path) -> int:
    port = free_port()
    subprocess.run(["initdb", "-D", pg_dir, "-U", "shiye", "-A", "trust", "-E", "UTF8", "--locale=C"],
                   check=True, capture_output=True)
    subprocess.run(["pg_ctl", "-D", pg_dir, "-w", "-l", pg_dir.with_suffix(".log"), "-o",
                    f"-p {port} -c listen_addresses=127.0.0.1 -c unix_socket_directories='' "
                    "-c fsync=off -c synchronous_commit=off -c full_page_writes=off", "start"],
                   check=True, capture_output=True)
    return port


class Site:
    """备份之后：一台设备被撤销，一台撤销后重新配对，一台新配对，条目和附件都有新内容。"""

    def __init__(self, pg: int, tmp: Path, backup: Path | None = None):
        self.pg, self.data, self.backup = pg, tmp / "data", backup or (tmp / "shiye-backup")
        self.env = dict(os.environ) | {
            "PGHOST": "127.0.0.1", "PGPORT": str(pg), "SHIM": str(tmp / "shim"), "DATA": str(self.data),
            "SHIYE_DATABASE_URL": f"postgresql://shiye@127.0.0.1:{pg}/shiye", "SHIYE_ENV_FILE": "/dev/null",
            "PATH": f"{tmp / 'shim'}:{Path(sys.executable).parent}:{os.environ['PATH']}",
        }
        put(tmp / "shim", docker=SHIM, n="0")
        (tmp / "shim/docker").chmod(0o755)
        self.data.mkdir(exist_ok=True)
        self._admin = psycopg.connect(f"postgresql://shiye@127.0.0.1:{pg}/postgres", autocommit=True)
        self.drop(*DBS, "seed")
        self.sql("postgres", "CREATE DATABASE shiye")
        if backup is None:
            subprocess.run(["shiye", "migrate"], env=self.env, check=True, capture_output=True)
            self.sql("shiye", "INSERT INTO devices (id, name, platform, timezone, token_hash) VALUES (%s,'a','android','UTC','kept'), "
                "(%s,'b','macos','UTC','lost'), (%s,'c','macos','UTC','repaired-old')", KEPT, LOST, REPAIRED)
            self.sql("shiye", "INSERT INTO items (id, type, source_kind, note, captured_at, timezone) VALUES (%s,'idea','text','备份',now(),'UTC')", ITEM)
            self.sql("shiye", "INSERT INTO changes (entity_type, entity_id, seq, op, version) VALUES ('item', %s, nextval('change_seq'), 'upsert', 1)", ITEM)
            put(tmp / "attachments", a="备份")
            self.pack(self.backup, tmp / "attachments")
        else:
            subprocess.run(["pg_restore", "-U", "shiye", "-d", "shiye", "--no-owner", str(backup / "db.dump")],
                           env=self.env, check=True, capture_output=True)
        self.sql("shiye", "UPDATE devices SET revoked_at = now() WHERE id = %s", LOST)
        self.sql("shiye", "UPDATE devices SET token_hash = 'repaired-new' WHERE id = %s", REPAIRED)
        self.sql("shiye", "INSERT INTO devices (id, name, platform, timezone, token_hash) VALUES (%s,'d','other','UTC','late')", LATE)
        self.sql("shiye", "UPDATE items SET note = '现有', version = %s", HIGH)
        self.sql("shiye", "UPDATE changes SET version = %s WHERE entity_type = 'item'", HIGH)
        self.sql("postgres", "CREATE DATABASE seed TEMPLATE shiye")
        self.reset()

    def close(self):
        self.drop(*DBS, "seed")
        self._admin.close()

    def sql(self, db: str, query: str, *args):
        if db == "postgres":
            cur = self._admin.execute(query, args or None)
            return cur.fetchall() if cur.description else None
        return _sql(self.pg, db, query, *args)

    def exists(self, db: str) -> bool:
        return bool(self.sql("postgres", "SELECT 1 FROM pg_database WHERE datname = %s", db))

    def drop(self, *dbs: str) -> None:
        for d in dbs:
            self.sql("postgres", f"DROP DATABASE IF EXISTS {d} WITH (FORCE)")

    def pack(self, out, attachments):
        out.mkdir()
        subprocess.run(["pg_dump", "-U", "shiye", "-Fc", "-f", out / "db.dump", "shiye"], env=self.env, check=True)
        with tarfile.open(out / "attachments.tar", "w") as t:
            t.add(attachments, "attachments")
        (out / "SHA256SUMS").write_text("".join(
            f"{hashlib.sha256((out / f).read_bytes()).hexdigest()}  {f}\n" for f in ("db.dump", "attachments.tar")))

    def reset(self):
        self.drop(*DBS)
        self.sql("postgres", "CREATE DATABASE shiye TEMPLATE seed")
        _clear_dir(self.data)
        put(self.data / "attachments", a="现有", late="现有")

    def run(self, kill_after="", backup=None):
        (Path(self.env["SHIM"]) / "n").write_text("0")
        r = subprocess.run(["bash", SCRIPT, backup or self.backup, "--yes"], env=self.env | {"KILL_AFTER": str(kill_after)},
                           capture_output=True, text=True, start_new_session=True, timeout=60)
        return r, int((Path(self.env["SHIM"]) / "n").read_text())

    def can_start(self):
        try:
            return bool(self.sql("shiye", "SELECT 1"))
        except psycopg.OperationalError:
            return False

    def safe(self):
        """任何时刻：能启动的库不会放行已撤销的令牌，恢复前的数据库与附件至少有一份完整。"""
        if self.can_start():
            live = {r[0] for r in self.sql("shiye", "SELECT token_hash FROM devices WHERE revoked_at IS NULL")}
            assert not live & {"lost", "repaired-old"}, live
        assert any(self.exists(d) and self.sql("postgres", "SELECT datallowconn FROM pg_database WHERE datname = %s", d)[0][0]
                   and self.sql(d, "SELECT note FROM items") == [("现有",)] for d in ("shiye", "shiye_before_restore"))
        assert any((self.data / d / "late").is_file() and (self.data / d / "a").read_text() == "现有" for d in ("attachments", "attachments.old"))

    def restored(self):
        devices = {str(i): (h, gone) for i, h, gone in self.sql("shiye", "SELECT id, token_hash, revoked_at IS NOT NULL FROM devices")}
        assert devices == {KEPT: ("kept", False), LOST: ("lost", True), REPAIRED: ("repaired-new", False)}
        (note, version), = self.sql("shiye", "SELECT note, version FROM items")
        assert note == "备份" and version > HIGH
        assert self.sql("shiye", "SELECT version FROM changes WHERE entity_type = 'item'") == [(version,)]
        assert {p.name: p.read_text() for p in (self.data / "attachments").iterdir()} == {"a": "备份"}
        assert sorted(p.name for p in self.data.iterdir()) == ["attachments", "attachments.old"]
        assert not self.exists("shiye_restore") and self.can_start()
        assert self.sql("postgres", "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname = 'shiye'") == [(None,)]


@pytest.fixture(scope="module")
def site_pool(tmp_path_factory):
    """模块级独立 PostgreSQL 实例池：并行跑互不依赖的中断恢复场景，不减覆盖。"""
    root = tmp_path_factory.mktemp("restore-pool")
    extra_dirs = [root / f"pg-{i}" for i in range(1, WORKERS)]
    sites: list[Site] = []
    try:
        with ThreadPoolExecutor(max_workers=WORKERS) as ex:
            extra_futs = [ex.submit(_start_pg, d) for d in extra_dirs]
            primary = Site(_pg, root / "w0")
            sites.append(primary)
            ports = [f.result() for f in extra_futs]
            sites.extend(ex.map(lambda item: Site(item[1], root / f"w{item[0]}", primary.backup), enumerate(ports, 1)))
        yield sites
    finally:
        for s in sites:
            s.close()
        for d in extra_dirs:
            if (d / "postmaster.pid").exists():
                subprocess.run(["pg_ctl", "-D", d, "-m", "immediate", "stop"], capture_output=True)


def _parallel_on(sites: list[Site], items, fn):
    pool: queue.Queue[Site] = queue.Queue()
    for s in sites:
        pool.put(s)

    def run_one(item):
        s = pool.get()
        try:
            return fn(s, item)
        finally:
            pool.put(s)

    with ThreadPoolExecutor(max_workers=len(sites)) as ex:
        return list(ex.map(run_one, items))


@pytest.fixture
def site(site_pool):
    s = site_pool[0]
    s.reset()
    return s


def test_interrupted_anywhere_then_rerun(site, site_pool):
    r, calls = site.run()
    assert r.returncode == 0, r.stderr
    site.safe()
    site.restored()

    def check_cut(s: Site, k: int):
        s.reset()
        r, _ = s.run(kill_after=k)
        assert r.returncode == -9, (k, r.returncode, r.stderr)
        s.safe()
        is_locked = not s.can_start()
        r, again = s.run()
        assert r.returncode == 0, (k, r.stderr)
        s.safe()
        s.restored()
        return k, is_locked, again

    results = _parallel_on(site_pool, range(1, calls), check_cut)  # 最后一次调用完成即恢复完成
    locked = [k for k, is_locked, _ in results if is_locked]
    again = results[-1][2]
    assert locked  # 切换后到附件就位前，服务确实启动不了

    def check_resume_cut(s: Site, j: int):
        s.reset()
        s.run(kill_after=locked[0])
        s.run(kill_after=j)
        s.safe()
        assert s.run()[0].returncode == 0
        s.safe()
        s.restored()

    _parallel_on(site_pool, range(1, again), check_resume_cut)  # 接着完成的过程再次中断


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
    shutil.copytree(site.backup, other)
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
        before = site.sql("postgres", "SELECT datname, oid FROM pg_database ORDER BY 1")
        r, _ = site.run()
        assert r.returncode == 1 and text in r.stderr and "没有改动" not in r.stderr, r.stderr
        assert site.sql("postgres", "SELECT datname, oid FROM pg_database ORDER BY 1") == before
    # 旧版脚本停在两次改名之间
    site.sql("postgres", "ALTER DATABASE shiye RENAME TO shiye_before_restore")
    refused("不存在")
    # 旧版脚本停在切换之后、补回撤销记录之前
    subprocess.run(["createdb", "-U", "shiye", "shiye"], env=site.env, check=True)
    subprocess.run(["pg_restore", "-U", "shiye", "-d", "shiye", site.backup / "db.dump"], env=site.env, check=True)
    refused("缺少设备撤销记录")
    site.drop("shiye")
    site.sql("postgres", "ALTER DATABASE shiye_before_restore RENAME TO shiye")
    site.sql("postgres", "ALTER DATABASE shiye ALLOW_CONNECTIONS false")
    refused("禁止连接")
    site.sql("postgres", "ALTER DATABASE shiye ALLOW_CONNECTIONS true")
    assert site.run()[0].returncode == 0
    site.restored()


def test_failure_before_switch_keeps_current_data(site):
    site.sql("postgres", "CREATE DATABASE shiye_before_restore TEMPLATE template0")
    with psycopg.connect(f"postgresql://shiye@127.0.0.1:{site.pg}/shiye"):  # 还有连接时不能改名
        r, _ = site.run()
    assert r.returncode == 1 and "没有改动" in r.stderr and site.can_start()
    site.safe()
    assert site.run()[0].returncode == 0
    site.restored()


def test_new_machine_revokes_everyone(site_pool):
    cases = ("", "shiye_restore --no-owner", "new-epoch", SWITCH, "attachments.new attachments;", "ALLOW_CONNECTIONS true")

    def check_case(s: Site, k: str):
        s.drop(*DBS)
        s.sql("postgres", "CREATE DATABASE shiye")
        _clear_dir(s.data)
        assert s.run(kill_after=k)[0].returncode == (-9 if k else 0), k
        if s.can_start() and s.sql("shiye", "SELECT to_regclass('public.devices')") != [(None,)]:
            assert s.sql("shiye", "SELECT count(*) FROM devices WHERE revoked_at IS NULL") == [(0,)], k
        assert s.run()[0].returncode == 0, k
        assert s.sql("shiye", "SELECT count(*), count(revoked_at) FROM devices") == [(3, 3)] and (s.data / "attachments/a").read_text() == "备份"

    _parallel_on(site_pool, cases, check_case)
