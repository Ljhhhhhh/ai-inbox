"""模型与云端转写的调用记录、每日上限。"""
from .config import get_settings
from .db import tx
from .jobs import JobError

_LOCK = 7418003


def reserve(job_id, purpose: str, provider: str, model: str, version: str) -> int:
    """占用一次每日额度并返回记录 ID。计数与写入在同一把 advisory lock 内，并发时不会超额。"""
    with tx() as conn:
        conn.execute("SELECT pg_advisory_xact_lock(%s)", (_LOCK,))
        used = conn.execute("SELECT count(*) n FROM ai_usage WHERE at > now() - interval '24 hours'").fetchone()["n"]
        if used >= get_settings().ai_max_calls_per_day:
            raise JobError("ai_budget_exceeded", "今天的智能体调用次数已达上限，可以明天重试。")
        return conn.execute("INSERT INTO ai_usage (job_id, purpose, provider, model, prompt_version) VALUES (%s,%s,%s,%s,%s) "
                            "RETURNING id", (job_id, purpose, provider, model, version)).fetchone()["id"]


def record(rid: int, *, error_code: str | None, latency_ms: int, model: str, input_tokens: int | None = None,
           output_tokens: int | None = None, audio_seconds: float | None = None, cost: float | None = None) -> None:
    with tx() as conn:
        conn.execute("UPDATE ai_usage SET ok = %s, error_code = %s, latency_ms = %s, input_tokens = %s, output_tokens = %s, "
                     "model = %s, audio_seconds = %s, cost = %s WHERE id = %s",
                     (error_code is None, error_code, latency_ms, input_tokens, output_tokens, model, audio_seconds, cost, rid))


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
