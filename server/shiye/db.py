"""数据库入口。

单人模式直接用 public。多用户模式（SHIYE_MULTI_USER）每个用户一个 schema：当前用户存在 contextvar 里，
tx() / write() 只在本事务内把 search_path 限定到他；连接默认 search_path 为空，漏网的查询直接报错。
新开的线程不会继承 contextvar，要访问数据库时须用 contextvars.copy_context() 带过去。
"""
import logging
import threading
from contextlib import contextmanager
from contextvars import ContextVar
from pathlib import Path
from uuid import UUID, uuid4

import psycopg
from psycopg import sql
from psycopg.rows import dict_row, tuple_row
from psycopg.types.json import Jsonb
from psycopg_pool import ConnectionPool

from .config import get_settings

log = logging.getLogger("shiye.db")
MIGRATIONS = Path(__file__).parent / "migrations"
CONTROL_MIGRATIONS = Path(__file__).parent / "migrations_control"
J = Jsonb
_pool: ConnectionPool | None = None
_pool_lock = threading.Lock()
_user: ContextVar[UUID | None] = ContextVar("shiye_user", default=None)


class NoUser(RuntimeError):
    """多用户模式下没有指定用户就访问用户数据，一定是程序缺陷。"""


def multi() -> bool:
    return get_settings().multi_user


@contextmanager
def use_user(user_id: UUID | None):
    token = _user.set(None if user_id is None else UUID(str(user_id)))
    try:
        yield
    finally:
        _user.reset(token)


def current_user() -> UUID | None:
    return _user.get()


def require_user() -> UUID:
    if (uid := _user.get()) is None:
        raise NoUser("多用户模式下没有指定当前用户。")
    return uid


def schema(user_id: UUID) -> str:
    return "u_" + UUID(str(user_id)).hex


def data_root() -> Path:
    """附件和缩略图的根目录。模型缓存和 cache.key 全站共用，不经过这里。"""
    d = get_settings().data_dir
    return d / "users" / require_user().hex if multi() else d


def pool() -> ConnectionPool:
    global _pool
    if _pool is None:
        with _pool_lock:
            if _pool is None:
                kwargs = {"row_factory": dict_row, "options": "-c timezone=UTC -c lock_timeout=10s"}
                if multi():
                    # 同一连接会先后服务不同的 schema，关掉自动预处理，避免跨 schema 复用计划
                    kwargs["options"] += " -c search_path="
                    kwargs["prepare_threshold"] = None
                _pool = ConnectionPool(
                    get_settings().database_url.get_secret_value(), min_size=1, max_size=20, timeout=10,
                    kwargs=kwargs, check=ConnectionPool.check_connection, open=True,
                )
    return _pool


def close_pool() -> None:
    global _pool
    if _pool is not None:
        _pool.close()
        _pool = None


def enter(conn, user_id: UUID) -> None:
    """把当前事务限定到这个用户的 schema。"""
    conn.execute("SELECT set_config('search_path', %s, true)", (schema(user_id),))


def lock(conn, key: int) -> None:
    """事务级咨询锁，多用户模式下每个用户一把。"""
    if multi():
        conn.execute("SELECT pg_advisory_xact_lock(%s, hashtext(%s))", (key, schema(require_user())))
    else:
        conn.execute("SELECT pg_advisory_xact_lock(%s)", (key,))


@contextmanager
def tx(*, repeatable: bool = False):
    uid = require_user() if multi() else None
    with pool().connection() as conn, conn.transaction():
        if repeatable:  # 必须先于本事务的任何查询
            conn.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
        if uid:
            enter(conn, uid)
        yield conn


@contextmanager
def write():
    """写事务。每个用户串行化写入：变更序号的提交顺序、重复链接判断和版本比对因此没有竞态。
    持锁期间不得访问网络或调用模型。"""
    with tx() as conn:
        lock(conn, 7418002)
        yield conn


@contextmanager
def control_tx():
    """多用户模式的全站信息（control schema）。"""
    with pool().connection() as conn, conn.transaction():
        conn.execute("SELECT set_config('search_path', 'control', true)")
        yield conn


def shared_tx():
    """全站唯一的信息（server_id、后台心跳）在哪个库里取。"""
    return control_tx() if multi() else tx()


def user_active(user_id: UUID) -> bool:
    with control_tx() as conn:
        return conn.execute("SELECT 1 FROM users WHERE id = %s AND status = 'active'", (user_id,)).fetchone() is not None


def active_users() -> list[UUID]:
    with control_tx() as conn:
        return [r["id"] for r in conn.execute("SELECT id FROM users WHERE status = 'active' ORDER BY created_at, id")]


def latest_version() -> int:
    return max(int(p.name[:4]) for p in MIGRATIONS.glob("[0-9]*.sql"))


def _connect(**kw) -> psycopg.Connection:
    return psycopg.connect(get_settings().database_url.get_secret_value(), autocommit=True, **kw)


def _guard(conn) -> None:
    """防误开：两种模式的数据库不能混用。"""
    if multi():
        if conn.execute("SELECT to_regclass('public.items') IS NOT NULL OR to_regclass('public.devices') IS NOT NULL").fetchone()[0]:
            raise SystemExit("这个数据库的 public 里已有单人模式的拾页数据，多用户模式拒绝使用。"
                             "请换一个空数据库，或去掉 SHIYE_MULTI_USER。")
    elif conn.execute("SELECT 1 FROM pg_namespace WHERE nspname = 'control'").fetchone():
        raise SystemExit("这个数据库里有多用户模式的 control schema，单人模式拒绝使用。"
                         "请设置 SHIYE_MULTI_USER=true，或换一个数据库。")


def check_mode() -> None:
    """启动时检查配置和模式。数据库暂时连不上时照常启动，迁移时还会再查一次。"""
    if multi():
        _check_multi_config()
    try:
        with _connect(connect_timeout=5) as conn:
            _guard(conn)
    except psycopg.OperationalError as e:
        log.warning("mode check skipped type=%s", type(e).__name__)


def _check_multi_config() -> None:
    """放在启动检查而不是 Settings 校验里：只有真正对外服务的进程受限。"""
    from .quota import required_prices
    s = get_settings()
    if s.fetch_allow_private_hosts.strip():
        raise SystemExit("多用户模式不能设置 SHIYE_FETCH_ALLOW_PRIVATE_HOSTS，用户可以借它访问内网。")
    if missing := [f"SHIYE_{n.upper()}" for n in required_prices() if getattr(s, n) is None]:
        raise SystemExit("多用户模式启用了付费服务，但缺少单价配置：" + "、".join(missing))


def _apply(conn, directory: Path) -> list[str]:
    """在当前 search_path 里按编号顺序执行迁移，每个文件一个事务。"""
    done = []
    conn.execute("CREATE TABLE IF NOT EXISTS schema_migrations "
                 "(version int PRIMARY KEY, name text NOT NULL, applied_at timestamptz NOT NULL DEFAULT now())")
    applied = {r[0] for r in conn.execute("SELECT version FROM schema_migrations")}
    files = sorted(directory.glob("[0-9]*.sql"))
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


def _search_path(conn, name: str, *, local: bool = False) -> None:
    conn.execute(sql.SQL("SET {} search_path TO {}").format(sql.SQL("LOCAL" if local else "SESSION"), sql.Identifier(name)))


def migrate() -> list[str]:
    """按编号顺序执行迁移，可重复运行。多用户模式先迁移 control，再逐个用户执行。"""
    with _connect() as conn:
        conn.execute("SELECT pg_advisory_lock(7418001)")
        _guard(conn)
        if not multi():
            return _apply(conn, MIGRATIONS)
        conn.execute("CREATE SCHEMA IF NOT EXISTS control")
        _search_path(conn, "control")
        done = [f"control/{n}" for n in _apply(conn, CONTROL_MIGRATIONS)]
        for (uid,) in conn.execute("SELECT id FROM users ORDER BY created_at, id").fetchall():
            _search_path(conn, schema(uid))
            try:
                done += [f"{uid.hex}/{n}" for n in _apply(conn, MIGRATIONS)]
            except (psycopg.Error, SystemExit) as e:
                # 只带数据库的主要错误信息，明细里可能有记录内容
                why = e.diag.message_primary if isinstance(e, psycopg.Error) else str(e)
                raise SystemExit(f"用户 {uid.hex} 的迁移失败，已停止。修好后重新运行即可。原因：{why}") from None
        return done


@contextmanager
def provision():
    """全站事务，里面可以建用户（create_user），与其他写入一起提交或回滚。
    走连接池：登录接口免鉴权，不能让请求量决定数据库连接数。"""
    with control_tx() as conn:
        yield conn


def create_user(conn, *, email: str | None = None, plan: str = "trial") -> UUID:
    """在 provision() 的事务里建 schema、执行全部迁移、登记用户，失败不留残余。"""
    uid = uuid4()
    conn.execute("SELECT pg_advisory_xact_lock(7418001)")
    conn.execute(sql.SQL("CREATE SCHEMA {}").format(sql.Identifier(schema(uid))))
    _search_path(conn, schema(uid), local=True)
    factory, conn.row_factory = conn.row_factory, tuple_row
    try:
        _apply(conn, MIGRATIONS)
    finally:
        conn.row_factory = factory
    _search_path(conn, "control", local=True)
    conn.execute("INSERT INTO control.users (id, email, plan) VALUES (%s, %s, %s)", (uid, email, plan))
    return uid


def add_user(*, email: str | None = None, plan: str = "trial") -> UUID:
    with _connect() as conn:
        _guard(conn)
        if not conn.execute("SELECT to_regclass('control.plans') IS NOT NULL").fetchone()[0]:
            raise SystemExit("请先执行 shiye migrate。")
    with provision() as conn:
        return create_user(conn, email=email, plan=plan)
