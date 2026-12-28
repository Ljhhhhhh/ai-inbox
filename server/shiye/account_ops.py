"""多用户账号彻底注销与清除（API 与运营 CLI 共用）。"""
import logging
import shutil
from uuid import UUID

from psycopg import sql

from . import db, login
from .config import get_settings
from .errors import not_found

log = logging.getLogger("shiye.account")
DELETED_USER_ID = UUID("00000000-0000-0000-0000-000000000000")
_USER_WRITE_LOCK = 7418002


def delete_user(user_id: UUID) -> UUID:
    """彻底注销并清除一个用户的全部数据库数据、控制面记录与磁盘附件目录。

    步骤：
    1. 立即把状态置为 disabled 并清除 control.pairing_codes，第一时间阻断新请求与后台任务；
    2. 持有该用户写咨询锁等待在途写入结束；
    3. 清理 control 中与该用户相关的邀请码绑定、邮箱验证码、频控事件，匿名化 usage 保留全站费用核算；
    4. 同一事务内 DROP SCHEMA u_<hex> CASCADE 并删除 control.users 行；
    5. 删除磁盘目录 <data_dir>/users/<hex>。
    """
    uid = UUID(str(user_id))
    user_schema = db.schema(uid)

    # 第一步：单独提交 disabled 状态与清理配对码，立刻拦截新请求与后台任务
    with db.control_tx() as conn:
        row = conn.execute("SELECT id FROM users WHERE id = %s FOR UPDATE", (uid,)).fetchone()
        if not row:
            raise not_found("账号")
        conn.execute("UPDATE users SET status = 'disabled' WHERE id = %s", (uid,))
        conn.execute("DELETE FROM pairing_codes WHERE user_id = %s", (uid,))

    # 第二至四步：等待该用户在途写事务结束，在同一事务内清空控制面并删库删人
    with db.control_tx() as conn:
        conn.execute("SELECT pg_advisory_xact_lock(%s, hashtext(%s))", (_USER_WRITE_LOCK, user_schema))
        row = conn.execute("SELECT id, email FROM users WHERE id = %s FOR UPDATE", (uid,)).fetchone()
        if not row:
            raise not_found("账号")
        email = row["email"]

        # 邀请码解除外键并确保作废（配合 login._invite 的 used_at IS NULL 绝不复活）
        conn.execute(
            "UPDATE invites SET used_by = NULL, revoked_at = coalesce(revoked_at, now()) WHERE used_by = %s",
            (uid,),
        )
        if email:
            email_key, void_key = login._mac("email", email), login._mac("void", email)
            conn.execute("DELETE FROM email_codes WHERE email_key = ANY(%s)", ([email_key, void_key],))
            conn.execute("DELETE FROM auth_events WHERE kind = 'email' AND key = %s", (email_key,))

        # 保留全站本月费用统计准确性，同时抹除用户标识
        conn.execute("UPDATE usage SET user_id = %s WHERE user_id = %s", (DELETED_USER_ID, uid))

        conn.execute(sql.SQL("DROP SCHEMA IF EXISTS {} CASCADE").format(sql.Identifier(user_schema)))
        conn.execute("DELETE FROM users WHERE id = %s", (uid,))

    # 第五步：彻底删除该用户的磁盘附件与缩略图目录
    user_dir = get_settings().data_dir / "users" / uid.hex
    if user_dir.exists():
        shutil.rmtree(user_dir)

    log.info("account deleted user=%s", uid.hex)
    return uid
