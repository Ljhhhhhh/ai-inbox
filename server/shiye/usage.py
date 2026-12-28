"""模型与云端转写的调用记录、每日上限。"""
from dataclasses import dataclass

from . import quota
from .config import get_settings
from .db import current_user, lock, multi, tx
from .jobs import JobError

_LOCK = 7418003


@dataclass
class Ticket:
    """一次调用的两处记录：用户自己的 ai_usage，以及多用户模式的全站账目。"""

    row: int
    entry: int = 0


def reserve(job_id, purpose: str, provider: str, model: str, version: str, *, estimate: float = 0.0,
            seconds: float | None = None) -> Ticket:
    """占用一次额度。单人模式按滚动 24 小时计次；多用户模式按等级和全站费用上限（见 quota）。"""
    entry = 0
    if multi():
        entry = quota.charge(purpose, model, estimate, seconds=seconds)
        if current_user() is None:
            return Ticket(0, entry)  # 运营者的连通性检查不记在任何用户名下
    with tx() as conn:
        if not multi():
            lock(conn, _LOCK)
            used = conn.execute("SELECT count(*) n FROM ai_usage WHERE at > now() - interval '24 hours'").fetchone()["n"]
            if used >= get_settings().ai_max_calls_per_day:
                raise JobError("ai_budget_exceeded", "今天的智能体调用次数已达上限，可以明天重试。")
        row = conn.execute("INSERT INTO ai_usage (job_id, purpose, provider, model, prompt_version) VALUES (%s,%s,%s,%s,%s) "
                           "RETURNING id", (job_id, purpose, provider, model, version)).fetchone()["id"]
    return Ticket(row, entry)


def record(ticket: Ticket, *, error_code: str | None, latency_ms: int, model: str, input_tokens: int | None = None,
           output_tokens: int | None = None, audio_seconds: float | None = None, cost: float | None = None,
           computed: float | None = None) -> None:
    """cost 是接口返回的费用；computed 是按单价和实际用量算出的费用，只用于全站账目。"""
    if ticket.entry:
        quota.settle(ticket.entry, cost=computed if cost is None else cost, model=model)
    if not ticket.row:
        return
    with tx() as conn:
        conn.execute("UPDATE ai_usage SET ok = %s, error_code = %s, latency_ms = %s, input_tokens = %s, output_tokens = %s, "
                     "model = %s, audio_seconds = %s, cost = %s WHERE id = %s",
                     (error_code is None, error_code, latency_ms, input_tokens, output_tokens, model, audio_seconds, cost,
                      ticket.row))


def cost_of(body) -> float | None:
    """OpenRouter 等接口在 usage.cost 中返回费用；没有就记空，不当作 0。"""
    u = body.get("usage") if isinstance(body, dict) else None
    v = u.get("cost") if isinstance(u, dict) else None
    return float(v) if isinstance(v, (int, float)) and not isinstance(v, bool) and v >= 0 else None


def report(conn, days: int) -> list[dict]:
    return conn.execute(
        """SELECT purpose, model, count(*) calls, count(*) FILTER (WHERE ok IS FALSE) failures,
                  sum(input_tokens) input_tokens, sum(output_tokens) output_tokens,
                  sum(audio_seconds) audio_seconds, sum(cost) cost, count(cost) costed
           FROM ai_usage WHERE at > now() - make_interval(days => %s)
           GROUP BY purpose, model ORDER BY purpose, model""", (days,)).fetchall()


def format_report(rows: list[dict], days: int) -> str:
    if not rows:
        return f"近 {days} 天没有调用记录。"
    none = lambda v, f=str: "未提供" if v is None else f(v)  # noqa: E731
    lines = [f"近 {days} 天的调用：", "用途\t模型\t次数\t失败\t输入 token\t输出 token\t音频时长\t费用"]
    for r in rows:
        cost = none(r["cost"], lambda v: f"${v:.6f}")
        if r["cost"] is not None and r["costed"] < r["calls"]:
            cost += f"（{r['calls'] - r['costed']} 次未提供）"
        lines.append("\t".join([r["purpose"], r["model"], str(r["calls"]), str(r["failures"]), none(r["input_tokens"]),
                                none(r["output_tokens"]), none(r["audio_seconds"], lambda v: f"{v:.0f} 秒"), cost]))
    return "\n".join(lines)
