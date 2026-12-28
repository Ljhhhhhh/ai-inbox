import hashlib
import hmac
import re
import secrets
from contextlib import contextmanager
from datetime import timedelta
from urllib.parse import urlencode
from uuid import UUID

from fastapi import Header, Request

from .config import get_settings
from .db import control_tx, current_user, multi, require_user, tx, use_user, user_active
from .errors import ApiError, not_found
from .store import touch
from .util import iso, now, plain

ALPHABET = "23456789ABCDEFGHJKMNPQRSTVWXYZ"


def h(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


def norm(code: str) -> str:
    return "".join(c for c in code.upper() if c.isalnum())


def token_user(token: str) -> UUID | None:
    """多用户模式的令牌带用户编号。解析出来不等于可信，仍要在该用户里核对完整令牌。"""
    m = re.match(r"sh[ya]_([0-9a-f]{32})_", token)
    return UUID(m[1]) if m else None


def _new_token(prefix: str) -> str:
    owner = f"{require_user().hex}_" if multi() else ""
    return f"{prefix}_{owner}{secrets.token_urlsafe(32)}"


def drop_codes(conn, where: str = "true", args: tuple = ()) -> None:
    """删除配对码。多用户模式下 control 里的归属记录一并删除。"""
    hashes = [r["code_hash"] for r in conn.execute(f"DELETE FROM pairing_codes WHERE {where} RETURNING code_hash", args)]
    if multi() and hashes:
        conn.execute("DELETE FROM control.pairing_codes WHERE code_hash = ANY(%s)", (hashes,))


def _bad_code() -> ApiError:
    return ApiError(403, "pairing_code_invalid", "配对码无效或已过期，请重新生成。")


@contextmanager
def code_user(code: str):
    """认领配对码前先找到它属于哪个用户。"""
    if not multi():
        yield
        return
    with control_tx() as conn:
        r = conn.execute("SELECT c.user_id FROM pairing_codes c JOIN users u ON u.id = c.user_id "
                         "WHERE c.code_hash = %s AND c.expires_at > now() AND u.status = 'active'", (h(norm(code)),)).fetchone()
    if not r:
        raise _bad_code()
    with use_user(r["user_id"]):
        yield


def new_code(conn, created_by=None) -> dict:
    s = get_settings()
    code = "".join(secrets.choice(ALPHABET) for _ in range(8))
    exp = now() + timedelta(minutes=s.pairing_ttl_minutes)
    conn.execute("DELETE FROM pairing_codes WHERE expires_at < now()")
    conn.execute("INSERT INTO pairing_codes (code_hash, expires_at, created_by) VALUES (%s, %s, %s)", (h(code), exp, created_by))
    if multi():
        conn.execute("DELETE FROM control.pairing_codes WHERE expires_at < now()")
        conn.execute("INSERT INTO control.pairing_codes (code_hash, user_id, expires_at) VALUES (%s, %s, %s)",
                     (h(code), require_user(), exp))
    shown = f"{code[:4]}-{code[4:]}"
    return {"code": shown, "expires_at": iso(exp),
            "pairing_uri": "shiye://pair?" + urlencode({"base_url": s.public_base_url, "code": shown})}


def device_json(d: dict, current) -> dict:
    d = {k: v for k, v in d.items() if k != "token_hash"}
    return plain(d) | {"is_current": d["id"] == current}


def library_id(conn) -> str:
    meta = "control.meta" if multi() else "meta"  # server_id 全站一个，epoch 仍按用户
    return conn.execute(f"SELECT value FROM {meta} WHERE key = 'server_id'").fetchone()["value"]


def claim(conn, b) -> dict:
    sid = library_id(conn)
    if b.expected_server_id and str(b.expected_server_id) != sid:
        raise ApiError(409, "different_library", "服务器资料库与确认的资料库不同。")
    row = conn.execute("SELECT * FROM pairing_codes WHERE code_hash = %s AND expires_at > now() FOR UPDATE",
                       (h(norm(b.code)),)).fetchone()
    if not row or (row["claimed_by"] and row["claimed_by"] != b.device_id):
        raise _bad_code()
    if conn.execute("SELECT 1 FROM devices WHERE id = %s AND kind = 'agent'", (b.device_id,)).fetchone():
        raise ApiError(422, "validation_error", "这个设备 ID 已被占用。")
    token = _new_token("shy")
    primary = b.platform in ("android", "macos", "ios")  # 配对了就响，各端都登记自己的闹钟
    d = conn.execute(
        """INSERT INTO devices (id, name, platform, app_version, timezone, token_hash, is_primary_reminder)
           VALUES (%s,%s,%s,%s,%s,%s,%s) ON CONFLICT (id) DO UPDATE SET name = excluded.name, platform = excluded.platform,
             app_version = excluded.app_version, timezone = excluded.timezone, token_hash = excluded.token_hash,
             is_primary_reminder = excluded.is_primary_reminder, revoked_at = NULL, paired_at = now(),
             last_seen_at = now(), notification_permission = 'unknown' RETURNING *""",
        (b.device_id, b.device_name, b.platform, b.app_version, b.timezone, h(token), primary)).fetchone()
    conn.execute("UPDATE pairing_codes SET claimed_by = %s WHERE code_hash = %s", (b.device_id, row["code_hash"]))
    touch_active_reminders(conn)
    return {"token": token, "device": device_json(d, b.device_id), "server_id": sid, "account_id": current_user()}


def touch_active_reminders(conn) -> None:
    """提醒设备或通知权限变化会影响 setup_state，需要重新同步。"""
    from .store import touch_item
    for r in conn.execute("SELECT r.id, r.version, r.item_id FROM reminders r JOIN items i ON i.id = r.item_id "
                          "WHERE r.status IN ('scheduled','due') AND i.deleted_at IS NULL").fetchall():
        touch(conn, "reminder", r["id"], r["version"])
        touch_item(conn, r["item_id"])


def _bearer(v: str | None) -> str:
    scheme, _, token = (v or "").partition(" ")
    if scheme.lower() != "bearer" or not token.strip():
        raise ApiError(401, "unauthorized", "缺少设备令牌。")
    return token.strip()


def current_device(request: Request, authorization: str | None = Header(None, description="Bearer 设备令牌")) -> dict:
    return _current(authorization, "client", request.headers.get("X-Shiye-Server-ID"))


def current_agent(authorization: str | None) -> dict:
    return _current(authorization, "agent")


def new_agent(conn, name: str, access: str) -> str:
    token = _new_token("sha")
    conn.execute("INSERT INTO devices (id, name, platform, timezone, token_hash, kind, access) "
                 "VALUES (gen_random_uuid(), %s, 'other', 'UTC', %s, 'agent', %s)", (name, h(token), access))
    return token


def _current(authorization: str | None, kind: str, server_id: str | None = None) -> dict:
    token = _bearer(authorization)
    invalid = ApiError(401, "unauthorized", "设备令牌无效，请重新配对。")
    uid = current_user()
    if multi():
        uid = token_user(token)
        if not uid or not user_active(uid):  # 不存在和已停用的回复相同，不透露用户是否存在
            raise invalid
    with use_user(uid), tx() as conn:
        if server_id and server_id != library_id(conn):
            raise ApiError(409, "different_library", "服务器资料库与确认的资料库不同。")
        d = conn.execute("SELECT * FROM devices WHERE token_hash = %s", (h(token),)).fetchone()
        if not d or d["kind"] != kind:  # 两种令牌不能混用
            raise invalid
        if d["revoked_at"]:
            raise ApiError(401, "device_revoked", "这台设备已被撤销，请重新配对。")
        if now() - d["last_seen_at"] > timedelta(minutes=1):
            conn.execute("UPDATE devices SET last_seen_at = now() WHERE id = %s", (d["id"],))
    return d


def device_or_admin(request: Request, authorization: str | None = Header(None)) -> dict | None:
    admin = get_settings().admin_token
    if admin and not multi() and hmac.compare_digest(_bearer(authorization).encode(), admin.get_secret_value().encode()):
        return None
    return _current(authorization, "client", request.headers.get("X-Shiye-Server-ID"))


def patch_device(conn, device: dict, b) -> dict:
    vals = {k: getattr(b, k) for k in b.model_fields_set if getattr(b, k) is not None}
    if "device_name" in vals:
        vals["name"] = vals.pop("device_name")
    if vals:
        conn.execute(f"UPDATE devices SET {', '.join(f'{k} = %s' for k in vals)} WHERE id = %s",
                     (*vals.values(), device["id"]))
    if vals.keys() & {"is_primary_reminder", "notification_permission"}:
        touch_active_reminders(conn)
    return device_json(conn.execute("SELECT * FROM devices WHERE id = %s", (device["id"],)).fetchone(), device["id"])


def revoke(conn, target_id, device: dict) -> dict:
    d = conn.execute("UPDATE devices SET revoked_at = coalesce(revoked_at, now()), is_primary_reminder = false "
                     "WHERE id = %s RETURNING *", (target_id,)).fetchone()
    if not d:
        raise not_found("设备")
    # 它领取过的配对码不能再次领取，签发过的也不再有效
    drop_codes(conn, "claimed_by = %s OR created_by = %s", (target_id, target_id))
    touch_active_reminders(conn)
    return device_json(d, device["id"])
