"""多用户模式的邮箱验证码登录。

日志不写邮箱、验证码和邀请码。验证码和频率计数只存带服务端密钥的 HMAC。
"""
import hashlib
import hmac
import ipaddress
import logging
import re
import secrets
import smtplib
import ssl
from concurrent.futures import ThreadPoolExecutor
from datetime import timedelta
from email.message import EmailMessage

from . import auth, db, mail_templates, quota, reccache
from .config import get_settings
from .db import control_tx, use_user, write
from .errors import ApiError, unavailable, validation

log = logging.getLogger("shiye.login")
CODE_TTL = timedelta(minutes=10)
MAX_ATTEMPTS = 5
_LOCK = 7418006
_EMAIL = re.compile(r"[a-z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+")
_mail = ThreadPoolExecutor(max_workers=2, thread_name_prefix="shiye-mail")


# ---------- 来源地址 ----------
def _ip(text: str):
    try:
        ip = ipaddress.ip_address(text.strip())
    except ValueError:
        return None
    return getattr(ip, "ipv4_mapped", None) or ip


def client_ip(request) -> str:
    """限流用的来源。只有直连方是配置过的可信代理时才看 X-Forwarded-For，从右往左取第一个不可信的地址。
    IPv6 按 /64 归并。"""
    peer = request.client.host if request.client else "-"
    ip = _ip(peer)
    if ip is None:
        return peer
    trusted = get_settings().trusted_networks()
    if any(ip in n for n in trusted):
        for part in reversed(",".join(request.headers.getlist("x-forwarded-for")).split(",")):
            if (hop := _ip(part)) is None:
                break
            ip = hop
            if not any(ip in n for n in trusted):
                break
    return str(ipaddress.ip_network(f"{ip}/64", strict=False)) if ip.version == 6 else str(ip)


# ---------- 基础 ----------
def normalize_email(text: str) -> str:
    email = text.strip().lower()
    if len(email) > 254 or not _EMAIL.fullmatch(email):
        raise validation("email", "邮箱格式不对。")
    return email


def _mac(*parts: str) -> str:
    env = get_settings().cache_key
    secret = (env.get_secret_value() if env else "") or reccache._file_key()
    key = hashlib.sha256(("shiye-login:" + secret).encode()).digest()
    return hmac.new(key, "\n".join(parts).encode(), hashlib.sha256).hexdigest()


def invite_hash(code: str) -> str:
    return auth.h(auth.norm(code))


def new_invite_code() -> str:
    raw = "".join(secrets.choice(auth.ALPHABET) for _ in range(20))
    return "-".join(raw[i:i + 5] for i in range(0, 20, 5))


def _invite(conn, code: str | None, email: str, *, lock: bool = False) -> dict | None:
    if not code:
        return None
    return conn.execute("SELECT * FROM invites WHERE code_hash = %s AND used_by IS NULL AND used_at IS NULL AND revoked_at IS NULL "
                        "AND (expires_at IS NULL OR expires_at > %s) AND (email IS NULL OR email = %s)"
                        + (" FOR UPDATE" if lock else ""), (invite_hash(code), quota.now(), email)).fetchone()


def require() -> None:
    s = get_settings()
    if not db.multi():
        raise unavailable("login", "这个服务器用配对码连接，没有邮箱登录。")
    if not (s.smtp_host and s.smtp_from):
        raise unavailable("login", "邮箱登录暂不可用。")


def failed() -> ApiError:
    return ApiError(403, "login_failed", "验证码无效或已过期，请重新获取。")


# ---------- 发送验证码 ----------
def _limited(seconds: int) -> ApiError:
    return ApiError(429, "rate_limited", "请求过于频繁，请稍后再试。", retryable=True, headers={"Retry-After": str(seconds)})


def request_code(email: str, invite_code: str | None, ip: str) -> None:
    """邮箱是否注册、邀请码是否有效都走同样的数据库操作，只有是否投递邮件不同，而投递在响应之外进行。"""
    require()
    s = get_settings()
    email = normalize_email(email)
    email_key, ip_key = _mac("email", email), _mac("ip", ip)
    code = f"{secrets.randbelow(1_000_000):06d}"
    with control_tx() as conn:
        conn.execute("SELECT pg_advisory_xact_lock(%s)", (_LOCK,))
        t = quota.now()
        count = lambda kind, key, since: conn.execute(  # noqa: E731
            "SELECT count(*) n FROM auth_events WHERE kind = %s AND key = %s AND at > %s", (kind, key, since)).fetchone()["n"]
        hour = t - timedelta(hours=1)
        if count("email", email_key, t - timedelta(seconds=s.login_email_interval_seconds)):
            raise _limited(s.login_email_interval_seconds)
        if count("email", email_key, hour) >= s.login_email_hourly or count("ip", ip_key, hour) >= s.login_ip_hourly:
            raise _limited(3600)
        today, tomorrow = quota.periods(t)[:2]
        if count("email", email_key, today - timedelta(microseconds=1)) >= s.login_email_daily:
            raise _limited(int((tomorrow - t).total_seconds()) + 1)
        # 全站上限按实际投递数计，无效请求耗不掉它
        if count("send", "", today - timedelta(microseconds=1)) >= s.login_daily:
            raise _limited(3600)
        user = conn.execute("SELECT status FROM users WHERE email = %s", (email,)).fetchone()
        invite = _invite(conn, invite_code, email)
        send = user["status"] == "active" if user else invite is not None
        events = [("email", email_key, t), ("ip", ip_key, t), ("send" if send else "skip", "", t)]
        with conn.cursor() as cur:
            cur.executemany("INSERT INTO auth_events VALUES (%s, %s, %s)", events)
        # 不投递时写到一个用不上的键上：工作量相同，也不会顶掉仍然有效的验证码
        conn.execute("""INSERT INTO email_codes (email_key, code_mac, expires_at) VALUES (%s, %s, %s)
                        ON CONFLICT (email_key) DO UPDATE SET code_mac = excluded.code_mac, attempts = 0,
                          expires_at = excluded.expires_at""",
                     (email_key if send else _mac("void", email), _mac("code", email, code), t + CODE_TTL))
    if send:
        _mail.submit(_send, email, code)


def _deliver(msg: EmailMessage) -> None:
    s = get_settings()
    domain = s.smtp_from.rpartition("@")[2] or "localhost"  # 不让 smtplib 反查本机名，有的环境要等十秒
    context = ssl.create_default_context(cafile=str(s.smtp_ca_file) if s.smtp_ca_file else None)
    if s.smtp_security == "starttls":
        client = smtplib.SMTP(s.smtp_host, s.smtp_port, local_hostname=domain, timeout=20)
    else:
        client = smtplib.SMTP_SSL(s.smtp_host, s.smtp_port, local_hostname=domain, timeout=20, context=context)
    with client:
        if s.smtp_security == "starttls":
            client.starttls(context=context)  # 对方不支持就抛错，不会退回明文
        if s.smtp_username and s.smtp_password:
            client.login(s.smtp_username, s.smtp_password.get_secret_value())
        client.send_message(msg)


def send_test_mail(email: str) -> None:
    """发一封真实测试邮件用于上线前 SMTP 自检；失败直接抛异常，不吞错。"""
    require()
    _deliver(mail_templates.smtp_check_message(get_settings().smtp_from, normalize_email(email)))


def _send(email: str, code: str) -> None:
    try:
        settings = get_settings()
        _deliver(mail_templates.login_message(
            settings.smtp_from, email, code, valid_minutes=CODE_TTL // timedelta(minutes=1),
            plain_text=settings.login_email_format == "plain",
        ))
    except Exception as e:  # 异常文字可能带收件人，只记类型
        log.warning("login mail failed type=%s", type(e).__name__)


# ---------- 核对 ----------
def verify(email: str, code: str, invite_code: str | None) -> dict:
    """核对验证码并返回一次性配对码。建用户、占用邀请码、作废验证码在同一事务里。"""
    require()
    email = normalize_email(email)
    email_key, mac = _mac("email", email), _mac("code", email, code.strip())
    uid = None
    with db.provision() as conn:  # 行锁让并发猜测排队，猜错次数不会突破上限
        row = conn.execute("SELECT * FROM email_codes WHERE email_key = %s FOR UPDATE", (email_key,)).fetchone()
        if row and row["expires_at"] > quota.now() and row["attempts"] < MAX_ATTEMPTS:
            if not hmac.compare_digest(row["code_mac"], mac):
                conn.execute("UPDATE email_codes SET attempts = attempts + 1 WHERE email_key = %s", (email_key,))
            elif user := conn.execute("SELECT id, status FROM users WHERE email = %s", (email,)).fetchone():
                uid = user["id"] if user["status"] == "active" else None
            elif invite := _invite(conn, invite_code, email, lock=True):
                uid = db.create_user(conn, email=email, plan=invite["plan"])
                conn.execute("UPDATE invites SET used_by = %s, used_at = %s WHERE id = %s", (uid, quota.now(), invite["id"]))
            if uid:
                conn.execute("DELETE FROM email_codes WHERE email_key = %s", (email_key,))
        else:  # 不投递的邮箱在这里也写一次，猜码的耗时和能收到邮件的邮箱一样
            conn.execute("UPDATE email_codes SET attempts = attempts + 1 WHERE email_key = %s AND attempts < %s",
                         (_mac("void", email), MAX_ATTEMPTS))
    if not uid:
        raise failed()
    with use_user(uid), write() as conn:
        return auth.new_code(conn) | {"account_id": uid}


def cleanup(conn) -> None:
    conn.execute("DELETE FROM email_codes WHERE expires_at < %s", (quota.now(),))
    conn.execute("DELETE FROM auth_events WHERE at < %s", (quota.now() - timedelta(days=2),))
