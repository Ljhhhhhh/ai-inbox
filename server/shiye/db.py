import threading
from contextlib import contextmanager
from pathlib import Path

import psycopg
from psycopg.rows import dict_row
from psycopg.types.json import Jsonb
from psycopg_pool import ConnectionPool

from .config import get_settings

MIGRATIONS = Path(__file__).parent / "migrations"
J = Jsonb
_pool: ConnectionPool | None = None
_pool_lock = threading.Lock()


def pool() -> ConnectionPool:
    global _pool
    if _pool is None:
        with _pool_lock:
            if _pool is None:
                _pool = ConnectionPool(
                    get_settings().database_url.get_secret_value(), min_size=1, max_size=20, timeout=10,
                    kwargs={"row_factory": dict_row, "options": "-c timezone=UTC -c lock_timeout=10s"},
                    check=ConnectionPool.check_connection, open=True,
                )
    return _pool


def close_pool() -> None:
    global _pool
    if _pool is not None:
        _pool.close()
        _pool = None


@contextmanager
def tx():
    with pool().connection() as conn, conn.transaction():
        yield conn


def latest_version() -> int:
    return max(int(p.name[:4]) for p in MIGRATIONS.glob("[0-9]*.sql"))


def migrate() -> list[str]:
    """按编号顺序执行迁移，每个文件一个事务，可重复运行。"""
    done = []
    with psycopg.connect(get_settings().database_url.get_secret_value(), autocommit=True) as conn:
        conn.execute("SELECT pg_advisory_lock(7418001)")
        conn.execute("CREATE TABLE IF NOT EXISTS schema_migrations "
                     "(version int PRIMARY KEY, name text NOT NULL, applied_at timestamptz NOT NULL DEFAULT now())")
        applied = {r[0] for r in conn.execute("SELECT version FROM schema_migrations")}
        files = sorted(MIGRATIONS.glob("[0-9]*.sql"))
        if newer := applied - {int(p.name[:4]) for p in files}:
            raise SystemExit(f"数据库结构（{max(newer):04d}）比当前程序新，已停止。请换回新版本，或用升级前的备份恢复。")
        for path in files:
            version = int(path.name[:4])
            if version in applied:
                continue
            with conn.transaction():
                conn.execute(path.read_text("utf-8"))
                conn.execute("INSERT INTO schema_migrations (version, name) VALUES (%s, %s)", (version, path.name))
            done.append(path.name)
    return done


@contextmanager
def write():
    """写事务。单人服务，全局串行化写入：变更序号的提交顺序、重复链接判断和版本比对因此没有竞态。
    持锁期间不得访问网络或调用模型。"""
    with pool().connection() as conn, conn.transaction():
        conn.execute("SELECT pg_advisory_xact_lock(7418002)")
        yield conn
