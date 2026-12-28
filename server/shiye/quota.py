"""多用户模式的等级额度与全站记账。

记账只存用户编号、时间、用途、模型、费用和音频秒数。调用前按估价占用（charge），返回后换成实际费用（settle）；
调用失败、超时或进程被杀时估价留在账上。检查和写入在同一把全站 advisory lock 内，并发时不会超额，
唯一的误差来自单次实际费用高于估价。天和月按 Asia/Shanghai 的自然日、自然月。
"""
from datetime import datetime, timedelta
from decimal import ROUND_UP, Decimal
from zoneinfo import ZoneInfo

from . import util
from .config import get_settings
from .db import control_tx, current_user
from .errors import ApiError
from .jobs import JobError, Superseded, operator_only

TZ = ZoneInfo("Asia/Shanghai")
_LOCK = 7418005
# 不计入「每天模型调用」的用途
_NOT_MODEL = ("transcribe", "embed", "social", "social_extra", "check")
PAUSED = "本月的智能处理已暂停，下月 1 日恢复。收录、搜索和提醒照常。"
KEPT = "已保存的内容不受影响。"
CODES = ("ai_budget_exceeded", "provider_budget_exceeded", "transcription_budget_exceeded", "service_paused")
# 这些失败在多用户模式下保留原文正文，恢复后手动重试就能接着提炼；条目附件也能一并重跑
KEEP_ORIGINAL = (*CODES, "ai_unauthorized", "ai_unavailable", "output_truncated",
                 "ai_timeout", "ai_failed", "ai_rate_limited", "invalid_output")
RETRY_ATTACHMENT = (*KEEP_ORIGINAL, "vision_unavailable", "transcription_unavailable")


class QuotaExceeded(JobError):
    """超额。不自动重试，until 是恢复时间。"""

    def __init__(self, code: str, message: str, until: datetime):
        super().__init__(code, message)
        self.until = until


def now() -> datetime:
    return util.now()


def periods(t: datetime) -> tuple[datetime, datetime, datetime, datetime]:
    """返回（今天开始，明天开始，本月开始，下月开始）。"""
    day = t.astimezone(TZ).replace(hour=0, minute=0, second=0, microsecond=0)
    month = day.replace(day=1)
    return day, day + timedelta(days=1), month, (month + timedelta(days=32)).replace(day=1)


def money(value: float) -> Decimal:
    """向上取到账本精度，非零费用不会记成 0。"""
    return Decimal(str(value)).quantize(Decimal("0.00000001"), rounding=ROUND_UP)


# ---------- 单价 ----------
def vision_differs() -> bool:
    s = get_settings()
    return bool((s.vision_model and s.vision_model != s.ai_model) or (s.vision_base_url and s.vision_base_url != s.ai_base_url))


def required_prices() -> list[str]:
    """当前启用的付费服务需要哪些单价配置。"""
    s = get_settings()
    need: list[str] = []
    if s.ai_provider == "openai_compatible":
        need += ["ai_price_input", "ai_price_output"]
    vision = s.ai_provider if s.vision_provider == "auto" else s.vision_provider
    if vision == "openai_compatible" and (vision_differs() or s.ai_provider != "openai_compatible"):
        need += ["vision_price_input", "vision_price_output"]
    if s.stt_provider == "openai_compatible":
        need.append("stt_price_per_minute")
    if s.social_provider.strip().lower() == "tikhub":
        need.append("social_price_per_call")
    if s.embed_provider == "openai_compatible":
        need.append("embed_price_input")
    return need


def price(name: str) -> float:
    value = getattr(get_settings(), name)
    if value is None:  # 启动检查之外的入口（check-ai 等）也不能无价调用
        raise JobError("ai_unavailable", operator_only(f"没有配置 SHIYE_{name.upper()}。", "智能处理暂时不可用，内容已保存，可以稍后重试。"))
    return value


def llm_prices(vision: bool) -> tuple[float, float]:
    p = "vision" if vision and (vision_differs() or get_settings().ai_provider != "openai_compatible") else "ai"
    return price(f"{p}_price_input"), price(f"{p}_price_output")


def tokens_cost(prices: tuple[float, float], input_tokens: int, output_tokens: int) -> float:
    return (input_tokens * prices[0] + output_tokens * prices[1]) / 1_000_000


# ---------- 记账 ----------
def _total(conn, expr: str, since: datetime, until: datetime, where: str = "true", args: tuple = ()):
    return conn.execute(f"SELECT {expr} AS v FROM usage WHERE at >= %s AND at < %s AND {where}",
                        (since, until, *args)).fetchone()["v"]


def charge(purpose: str, model: str, estimate: float, *, seconds: float | None = None) -> int:
    """占用额度并返回账目编号。超额时抛 QuotaExceeded，用户已停用时抛 Superseded。"""
    uid, cost = current_user(), money(estimate)
    with control_tx() as conn:
        conn.execute("SELECT pg_advisory_xact_lock(%s)", (_LOCK,))
        t = now()
        day, tomorrow, month, next_month = periods(t)
        reset = f"{next_month.month} 月 1 日恢复"
        if uid is None and purpose != "check":
            raise RuntimeError("记账时没有当前用户。")
        if uid is not None:
            p = conn.execute("SELECT u.status, p.* FROM users u JOIN plans p ON p.name = u.plan WHERE u.id = %s", (uid,)).fetchone()
            if not p or p["status"] != "active":
                raise Superseded
            if cost and _total(conn, "coalesce(sum(cost), 0)", month, next_month) + cost > money(get_settings().site_monthly_budget_usd):
                raise QuotaExceeded("service_paused", PAUSED, next_month)
            mine = "user_id = %s"
            if purpose == "social":
                if _total(conn, "count(*)", day, tomorrow, mine + " AND purpose = 'social'", (uid,)) >= p["daily_social_calls"]:
                    raise QuotaExceeded("provider_budget_exceeded",
                                        f"今天的链接解析次数已用完，明天 0 点恢复。{KEPT}可以到时重试或补充正文。", tomorrow)
            elif purpose == "transcribe":
                used = _total(conn, "coalesce(sum(seconds), 0)", month, next_month, mine + " AND purpose = 'transcribe'", (uid,))
                if used + (seconds or 0) > p["monthly_transcribe_minutes"] * 60:
                    raise QuotaExceeded("transcription_budget_exceeded",
                                        f"本月的语音转写时长已用完，{reset}。{KEPT}可以到时重试或手动输入。", next_month)
            elif purpose not in _NOT_MODEL:
                if _total(conn, "count(*)", day, tomorrow, mine + " AND purpose <> ALL(%s)",
                          (uid, list(_NOT_MODEL))) >= p["daily_model_calls"]:
                    raise QuotaExceeded("ai_budget_exceeded", f"今天的智能处理次数已用完，明天 0 点恢复，可以到时重试。{KEPT}", tomorrow)
            if cost and _total(conn, "coalesce(sum(cost), 0)", month, next_month, mine, (uid,)) + cost > p["monthly_cost_usd"]:
                raise QuotaExceeded("ai_budget_exceeded", f"本月的智能处理额度已用完，{reset}。收录、搜索和提醒照常，{KEPT}", next_month)
        return conn.execute("INSERT INTO usage (user_id, at, purpose, model, cost, seconds) VALUES (%s,%s,%s,%s,%s,%s) "
                            "RETURNING id", (uid, t, purpose, model, cost, seconds)).fetchone()["id"]


def settle(entry: int, *, cost: float | None, model: str | None = None) -> None:
    """换成实际费用。cost 为 None 表示算不出来，保留估价。"""
    with control_tx() as conn:
        conn.execute("UPDATE usage SET cost = coalesce(%s, cost), model = coalesce(%s, model) WHERE id = %s",
                     (None if cost is None else money(cost), model, entry))


# ---------- 附件空间 ----------
def check_storage(conn, attachment: dict) -> None:
    """在上传第一块时检查，调用方持有本用户的写锁，所以并发上传不会一起越过上限。
    已经开始上传的附件按登记大小占位；回收站里的也算，彻底清除后释放。"""
    limit = conn.execute("SELECT p.storage_bytes FROM control.users u JOIN control.plans p ON p.name = u.plan WHERE u.id = %s",
                         (current_user(),)).fetchone()["storage_bytes"]
    used = conn.execute("SELECT coalesce(sum(byte_size), 0) AS v FROM attachments WHERE uploaded_bytes > 0 AND id <> %s",
                        (attachment["id"],)).fetchone()["v"]
    if used + attachment["byte_size"] > limit:
        raise ApiError(413, "storage_full", "附件空间已用完，原件还在本机。清空回收站或删除不需要的附件后可以继续上传。")


# ---------- 查询 ----------
def account(user_id) -> dict:
    """给用户看的额度。不含费用金额。"""
    s = get_settings()
    day, tomorrow, month, next_month = periods(now())
    with control_tx() as conn:
        u = conn.execute("SELECT u.email, p.* FROM users u JOIN plans p ON p.name = u.plan WHERE u.id = %s", (user_id,)).fetchone()
        mine = "user_id = %s"
        calls = _total(conn, "count(*)", day, tomorrow, mine + " AND purpose <> ALL(%s)", (user_id, list(_NOT_MODEL)))
        social = _total(conn, "count(*)", day, tomorrow, mine + " AND purpose = 'social'", (user_id,))
        seconds = _total(conn, "coalesce(sum(seconds), 0)", month, next_month, mine + " AND purpose = 'transcribe'", (user_id,))
        cost = _total(conn, "coalesce(sum(cost), 0)", month, next_month, mine, (user_id,))
        site = _total(conn, "coalesce(sum(cost), 0)", month, next_month)
    from .db import tx
    with tx() as conn:
        stored = conn.execute("SELECT coalesce(sum(byte_size), 0) AS v FROM attachments WHERE uploaded_bytes > 0").fetchone()["v"]
    return {"account_id": user_id, "email": u["email"], "plan": u["label"],
            "limits": {"daily_model_calls": u["daily_model_calls"], "daily_social_calls": u["daily_social_calls"],
                       "monthly_transcribe_minutes": u["monthly_transcribe_minutes"], "storage_bytes": u["storage_bytes"]},
            "used": {"daily_model_calls": calls, "daily_social_calls": social,
                     "monthly_transcribe_minutes": int(-(-seconds // 60)), "storage_bytes": int(stored)},
            "daily_resets_at": util.iso(tomorrow), "monthly_resets_at": util.iso(next_month),
            "monthly_allowance_used_up": cost >= u["monthly_cost_usd"],
            "service_paused": site >= money(s.site_monthly_budget_usd)}


def site_usage(conn, *, days: int | None = None) -> tuple[Decimal, list[dict]]:
    """全站与各用户费用（运营命令用）。默认统计本月；传入 days 时统计近 N 个自然日。"""
    day, tomorrow, month, next_month = periods(now())
    if days is not None:
        since, until = day - timedelta(days=max(1, days) - 1), tomorrow
    else:
        since, until = month, next_month
    rows = conn.execute(
        """SELECT user_id, count(*) calls, coalesce(sum(seconds), 0) seconds, sum(cost) cost FROM usage
           WHERE at >= %s AND at < %s GROUP BY user_id ORDER BY cost DESC, user_id""", (since, until)).fetchall()
    return sum((r["cost"] for r in rows), Decimal(0)), rows
