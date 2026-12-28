"""多用户备份、整站恢复、单用户恢复与备份到期清理的真实 PostgreSQL 演练。零外网、不依赖真 Docker。"""
import hashlib
import os
import shutil
import subprocess
import sys
import uuid
from pathlib import Path

import psycopg
import pytest
from conftest import free_port

ROOT = Path(__file__).resolve().parent.parent
BACKUP_SCRIPT = ROOT / "scripts/backup.sh"
RESTORE_SCRIPT = ROOT / "scripts/restore.sh"
RESTORE_USER_SCRIPT = ROOT / "scripts/restore-user.sh"
PRUNE_SCRIPT = ROOT / "scripts/prune-backups.sh"

DBS = ("shiye", "shiye_restore", "shiye_before_restore", "shiye_user_restore")
HIGH = 2_000_000_000

SHIM = r'''#!/bin/bash
# 代替 docker compose：数据库命令直连独立临时 PostgreSQL，/data 替换为临时目录
while ! mkdir "$SHIM/lock" 2>/dev/null; do :; done
n=$(($(cat "$SHIM/n") + 1)); echo $n >"$SHIM/n"; rmdir "$SHIM/lock"; all="$*"
shift 3
case "$1 $2" in
  "exec -T")
    svc="$3"; shift 3
    if [[ "$svc" == "api" ]]; then
      args=(); for a in "$@"; do args+=("${a//\/data/$DATA}"); done
      "${args[@]}"
    else
      "$@"
    fi
    ;;
  "run --rm")
    shift 5
    args=(); for a in "$@"; do args+=("${a//\/data/$DATA}"); done
    "${args[@]}"
    ;;
  "up -d")
    [[ " $* " != *" api "* ]] || psql -U shiye -d shiye -qtAc "SELECT 1" >/dev/null
    ;;
  stop*) ;;
  *) echo "未知调用 $*" >&2; exit 99 ;;
esac
rc=$?
[[ -z ${KILL_AFTER:-} || $n != "$KILL_AFTER" && ! ( $KILL_AFTER == *[a-zA-Z]* && $all == *"$KILL_AFTER"* ) ]] || kill -9 0
exit $rc
'''


def _start_pg(pg_dir: Path) -> int:
    port = free_port()
    subprocess.run(
        ["initdb", "-D", pg_dir, "-U", "shiye", "-A", "trust", "-E", "UTF8", "--locale=C"],
        check=True,
        capture_output=True,
    )
    subprocess.run(
        [
            "pg_ctl", "-D", pg_dir, "-w", "-l", pg_dir.with_suffix(".log"),
            "-o",
            f"-p {port} -c listen_addresses=127.0.0.1 -c unix_socket_directories='' "
            "-c fsync=off -c synchronous_commit=off -c full_page_writes=off",
            "start",
        ],
        check=True,
        capture_output=True,
    )
    return port


class MultiSite:
    """独立 PostgreSQL 实例 + docker shim，完整演练多用户备份与恢复脚本。"""

    def __init__(self, pg: int, tmp: Path):
        self.pg = pg
        self.tmp = tmp
        self.data = tmp / "data"
        self.backups = tmp / "backups"
        self.shim_dir = tmp / "shim"
        self.shim_dir.mkdir(parents=True, exist_ok=True)
        (self.shim_dir / "docker").write_text(SHIM, "utf-8")
        (self.shim_dir / "docker").chmod(0o755)
        (self.shim_dir / "n").write_text("0", "utf-8")
        self.data.mkdir(parents=True, exist_ok=True)
        self.backups.mkdir(parents=True, exist_ok=True)
        base_env = {k: v for k, v in os.environ.items() if not k.startswith("SHIYE_")}
        self.env = base_env | {
            "PGHOST": "127.0.0.1",
            "PGPORT": str(pg),
            "SHIM": str(self.shim_dir),
            "DATA": str(self.data),
            "SHIYE_MULTI_USER": "true",
            "SHIYE_DATABASE_URL": f"postgresql://shiye@127.0.0.1:{pg}/shiye",
            "SHIYE_DATA_DIR": str(self.data),
            "SHIYE_ENV_FILE": "/dev/null",
            "SHIYE_AI_PROVIDER": "none",
            "SHIYE_STT_PROVIDER": "none",
            "SHIYE_EMBED_PROVIDER": "none",
            "SHIYE_SOCIAL_PROVIDER": "none",
            "SHIYE_FETCH_ALLOW_PRIVATE_HOSTS": "",
            "PATH": f"{self.shim_dir}:{Path(sys.executable).parent}:{os.environ['PATH']}",
        }
        self._admin = psycopg.connect(f"postgresql://shiye@127.0.0.1:{pg}/postgres", autocommit=True)

    def close(self):
        self.drop(*DBS)
        self._admin.close()

    def drop(self, *dbs: str):
        for d in dbs:
            self._admin.execute(f"DROP DATABASE IF EXISTS {d} WITH (FORCE)")

    def sql(self, db_name: str, query: str, *args):
        if db_name == "postgres":
            cur = self._admin.execute(query, args or None)
            return cur.fetchall() if cur.description else None
        with psycopg.connect(f"postgresql://shiye@127.0.0.1:{self.pg}/{db_name}", autocommit=True) as c:
            cur = c.execute(query, args or None)
            return cur.fetchall() if cur.description else None

    def shiye(self, *args: str) -> str:
        r = subprocess.run(["shiye", *args], env=self.env, capture_output=True, text=True)
        assert r.returncode == 0, (args, r.returncode, r.stdout, r.stderr)
        return r.stdout

    def init_fresh(self):
        self.drop(*DBS)
        self.sql("postgres", "CREATE DATABASE shiye")
        if self.data.exists():
            shutil.rmtree(self.data)
        self.data.mkdir(parents=True, exist_ok=True)
        self.shiye("migrate")

    def user_snapshot(self, uid: uuid.UUID) -> dict:
        schema = f"u_{uid.hex}"
        out = {}
        with psycopg.connect(f"postgresql://shiye@127.0.0.1:{self.pg}/shiye", autocommit=True) as c:
            tables = [
                r[0]
                for r in c.execute(
                    "SELECT tablename FROM pg_tables WHERE schemaname = %s ORDER BY 1", (schema,)
                ).fetchall()
            ]
            for t in tables:
                out[t] = [r[0] for r in c.execute(f'SELECT x::text FROM "{schema}"."{t}" x ORDER BY 1').fetchall()]
            out["change_seq"] = c.execute(f'SELECT last_value FROM "{schema}".change_seq').fetchone()[0]
            out["control"] = str(c.execute("SELECT * FROM control.users WHERE id = %s", (uid,)).fetchall())
        root = self.data / "users" / uid.hex
        out["files"] = (
            sorted(
                (str(p.relative_to(root)), hashlib.sha256(p.read_bytes()).hexdigest())
                for p in root.rglob("*")
                if p.is_file()
            )
            if root.exists()
            else []
        )
        return out

    def run_script(self, script: Path, *args, kill_after: str = ""):
        (self.shim_dir / "n").write_text("0", "utf-8")
        return subprocess.run(
            ["bash", str(script), *(str(a) for a in args)],
            env=self.env | {"KILL_AFTER": kill_after},
            capture_output=True,
            text=True,
            start_new_session=True,
            timeout=90,
        )

    def can_connect(self) -> bool:
        try:
            return bool(self.sql("shiye", "SELECT 1"))
        except psycopg.OperationalError:
            return False


@pytest.fixture(scope="module")
def pg_instance(tmp_path_factory):
    root = tmp_path_factory.mktemp("multi-restore-pg")
    pg_dir = root / "pg"
    port = _start_pg(pg_dir)
    try:
        yield port, root
    finally:
        if (pg_dir / "postmaster.pid").exists():
            subprocess.run(["pg_ctl", "-D", pg_dir, "-m", "immediate", "stop"], capture_output=True)


def _seed_user(site: MultiSite, uid: uuid.UUID, label: str, dev_kept: str, dev_revoked: str, item_id: str, att_text: str):
    s = f"u_{uid.hex}"
    site.sql(
        "shiye",
        f"INSERT INTO {s}.devices (id, name, platform, timezone, token_hash) VALUES "
        "(%s, '手机', 'android', 'UTC', %s), (%s, '旧电脑', 'macos', 'UTC', %s)",
        dev_kept, f"tok-{label}-kept", dev_revoked, f"tok-{label}-revoked",
    )
    site.sql(
        "shiye",
        f"INSERT INTO {s}.items (id, type, source_kind, title, body_text, note, captured_at, timezone) "
        "VALUES (%s, 'idea', 'text', %s, %s, %s, now(), 'UTC')",
        item_id, f"{label}标题-备份", f"{label}正文-备份", f"{label}备注-备份",
    )
    site.sql(
        "shiye",
        f"INSERT INTO {s}.changes (entity_type, entity_id, seq, op, version) "
        f"VALUES ('item', %s, nextval('{s}.change_seq'), 'upsert', 1)",
        item_id,
    )
    att_file = site.data / "users" / uid.hex / "attachments" / "aa" / f"{label}-file"
    att_file.parent.mkdir(parents=True, exist_ok=True)
    att_file.write_text(att_text, "utf-8")


def test_backup_single_user_restore_delete_guard_and_whole_site_restore(pg_instance, tmp_path):
    port, _ = pg_instance
    site = MultiSite(port, tmp_path)
    try:
        site.init_fresh()
        uid_a = uuid.UUID(site.shiye("user-add", "--email", "alice@example.com").strip())
        uid_b = uuid.UUID(site.shiye("user-add", "--email", "bob@example.com").strip())
        sa, sb = f"u_{uid_a.hex}", f"u_{uid_b.hex}"

        a_kept, a_lost, a_item = str(uuid.uuid4()), str(uuid.uuid4()), str(uuid.uuid4())
        b_kept, b_lost, b_item = str(uuid.uuid4()), str(uuid.uuid4()), str(uuid.uuid4())
        _seed_user(site, uid_a, "甲", a_kept, a_lost, a_item, "甲附件-备份态")
        _seed_user(site, uid_b, "乙", b_kept, b_lost, b_item, "乙附件-备份态")

        # 1. 多用户 backup.sh 备份
        r = site.run_script(BACKUP_SCRIPT, site.backups)
        assert r.returncode == 0, (r.stdout, r.stderr)
        backup_dir = Path(r.stdout.strip().splitlines()[-1])
        assert backup_dir.is_dir()
        sv = (backup_dir / "schema_version").read_text("utf-8").strip()
        assert sv.startswith("multi:") and len(sv.split(":")) == 3
        chk = subprocess.run(["shasum", "-a", "256", "-c", "SHA256SUMS"], cwd=backup_dir, capture_output=True, text=True)
        assert chk.returncode == 0, chk.stderr

        # 2. 备份之后：甲修改/删除并撤销一台设备；乙新增记录与附件
        a_epoch_before = site.sql("shiye", f"SELECT value FROM {sa}.meta WHERE key = 'epoch'")[0][0]
        site.sql("shiye", f"UPDATE {sa}.devices SET revoked_at = now() WHERE id = %s", a_lost)
        site.sql("shiye", f"UPDATE {sa}.items SET note = '甲备注-备份后被改', deleted_at = now(), version = %s WHERE id = %s", HIGH, a_item)
        site.sql("shiye", f"UPDATE {sa}.changes SET version = %s WHERE entity_type = 'item'", HIGH)
        (site.data / "users" / uid_a.hex / "attachments" / "aa" / "甲-file").write_text("甲附件-备份后被改", "utf-8")
        (site.data / "users" / uid_a.hex / "attachments" / "aa" / "甲-extra").write_text("多余文件", "utf-8")

        b_item2 = str(uuid.uuid4())
        site.sql(
            "shiye",
            f"INSERT INTO {sb}.items (id, type, source_kind, title, body_text, note, captured_at, timezone) "
            "VALUES (%s, 'note', 'text', '乙新增', '乙备份后新增内容', '', now(), 'UTC')",
            b_item2,
        )
        site.sql(
            "shiye",
            f"INSERT INTO {sb}.changes (entity_type, entity_id, seq, op, version) "
            f"VALUES ('item', %s, nextval('{sb}.change_seq'), 'upsert', 1)",
            b_item2,
        )
        b_new_att = site.data / "users" / uid_b.hex / "attachments" / "bb" / "乙-new"
        b_new_att.parent.mkdir(parents=True, exist_ok=True)
        b_new_att.write_text("乙备份后新附件", "utf-8")
        bob_before = site.user_snapshot(uid_b)

        # 3. restore-user.sh 只恢复甲（使用 32 位 hex 验证兼容性）
        r = site.run_script(RESTORE_USER_SCRIPT, backup_dir, uid_a.hex, "--yes")
        assert r.returncode == 0, (r.stdout, r.stderr)

        # 甲的数据与附件回到备份态，撤销设备保持撤销，epoch 和 version 抬高
        (note, deleted_at, version), = site.sql("shiye", f"SELECT note, deleted_at, version FROM {sa}.items WHERE id = %s", a_item)
        assert note == "甲备注-备份" and deleted_at is None and version > HIGH
        assert site.sql("shiye", f"SELECT value FROM {sa}.meta WHERE key = 'epoch'")[0][0] != a_epoch_before
        devs_a = {
            str(i): revoked is not None
            for i, revoked in site.sql("shiye", f"SELECT id, revoked_at FROM {sa}.devices")
        }
        assert devs_a == {a_kept: False, a_lost: True}
        assert (site.data / "users" / uid_a.hex / "attachments" / "aa" / "甲-file").read_text("utf-8") == "甲附件-备份态"
        assert not (site.data / "users" / uid_a.hex / "attachments" / "aa" / "甲-extra").exists()
        assert (site.data / "users" / f"{uid_a.hex}.old").is_dir()

        # 乙的全库表、change_seq、设备和附件目录逐字节不变！
        assert site.user_snapshot(uid_b) == bob_before

        # 4. 注销甲后，默认 restore-user.sh 拒绝复活；传 --recreate 才重建且全部旧设备撤销
        site.shiye("user-delete", uid_a.hex, "--yes")
        assert site.sql("shiye", "SELECT count(*) FROM control.users WHERE id = %s", uid_a) == [(0,)]

        r_refuse = site.run_script(RESTORE_USER_SCRIPT, backup_dir, str(uid_a), "--yes")
        assert r_refuse.returncode == 1 and "拒绝复活" in r_refuse.stderr, r_refuse.stderr
        assert site.sql("shiye", "SELECT count(*) FROM control.users WHERE id = %s", uid_a) == [(0,)]
        assert site.user_snapshot(uid_b) == bob_before

        r_recreate = site.run_script(RESTORE_USER_SCRIPT, backup_dir, str(uid_a), "--yes", "--recreate")
        assert r_recreate.returncode == 0, (r_recreate.stdout, r_recreate.stderr)
        assert site.sql("shiye", "SELECT email, status FROM control.users WHERE id = %s", uid_a) == [("alice@example.com", "active")]
        assert site.sql("shiye", f"SELECT count(*), count(revoked_at) FROM {sa}.devices") == [(2, 2)]  # 旧设备全部撤销
        assert (site.data / "users" / uid_a.hex / "attachments" / "aa" / "甲-file").read_text("utf-8") == "甲附件-备份态"
        assert site.user_snapshot(uid_b) == bob_before

        # 5. 多用户整站 restore.sh 演练：覆盖中途强杀后重跑恢复
        # 先记录当前乙撤销一台设备，验证整站恢复后乙的撤销态也保留
        site.sql("shiye", f"UPDATE {sb}.devices SET revoked_at = now() WHERE id = %s", b_lost)
        r_cut = site.run_script(RESTORE_SCRIPT, backup_dir, "--yes", kill_after="RENAME TO shiye_before_restore")
        assert r_cut.returncode == -9, (r_cut.returncode, r_cut.stderr)
        assert not site.can_connect()  # 切换后、附件就位前，数据库禁止连接

        r_resume = site.run_script(RESTORE_SCRIPT, backup_dir, "--yes")
        assert r_resume.returncode == 0, (r_resume.stdout, r_resume.stderr)
        assert "接着完成" in r_resume.stdout
        assert site.can_connect()
        assert site.sql("postgres", "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname = 'shiye'") == [(None,)]
        # 整站恢复回到备份态：乙的新增记录消失、备份态附件恢复、撤销态保留
        assert site.sql("shiye", f"SELECT count(*) FROM {sb}.items") == [(1,)]
        devs_b = {
            str(i): revoked is not None
            for i, revoked in site.sql("shiye", f"SELECT id, revoked_at FROM {sb}.devices")
        }
        assert devs_b == {b_kept: False, b_lost: True}
        assert (site.data / "users" / uid_b.hex / "attachments" / "aa" / "乙-file").read_text("utf-8") == "乙附件-备份态"
        assert not (site.data / "users" / uid_b.hex / "attachments" / "bb" / "乙-new").exists()
        assert (site.data / "users.old").is_dir()

        # 6. 新机器空库恢复多用户备份：所有用户的旧设备全部撤销
        site.drop(*DBS)
        site.sql("postgres", "CREATE DATABASE shiye")
        shutil.rmtree(site.data)
        site.data.mkdir(parents=True, exist_ok=True)
        r_new = site.run_script(RESTORE_SCRIPT, backup_dir, "--yes")
        assert r_new.returncode == 0, (r_new.stdout, r_new.stderr)
        assert site.sql("shiye", f"SELECT count(*), count(revoked_at) FROM {sa}.devices") == [(2, 2)]
        assert site.sql("shiye", f"SELECT count(*), count(revoked_at) FROM {sb}.devices") == [(2, 2)]
    finally:
        site.close()


def test_prune_backups_script(tmp_path):
    root = tmp_path / "backups"
    root.mkdir()
    old_dir = root / "shiye-20200101T000000Z"
    new_dir = root / "shiye-20990101T000000Z"
    unrelated = root / "other-20200101T000000Z"
    malformed = root / "shiye-not-a-date"
    sym_target = tmp_path / "outside"
    sym_target.mkdir()
    sym_link = root / "shiye-20200102T000000Z"
    for d in (old_dir, new_dir, unrelated, malformed):
        d.mkdir()
        (d / "marker").write_text("x", "utf-8")
    sym_link.symlink_to(sym_target)

    # --dry-run 不删除任何目录
    dry = subprocess.run(["bash", str(PRUNE_SCRIPT), str(root), "--days", "30", "--dry-run"], capture_output=True, text=True)
    assert dry.returncode == 0, dry.stderr
    assert "将删除" in dry.stdout and old_dir.name in dry.stdout and "到期=1 保留=1" in dry.stdout
    assert old_dir.exists()

    # 真实执行：只删除过期的标准 shiye-* 目录
    real = subprocess.run(["bash", str(PRUNE_SCRIPT), str(root), "--days", "30"], capture_output=True, text=True)
    assert real.returncode == 0, real.stderr
    assert "已删除" in real.stdout and "到期=1 保留=1" in real.stdout
    assert not old_dir.exists()
    assert new_dir.exists() and unrelated.exists() and malformed.exists()
    assert sym_link.is_symlink() and sym_target.exists()
