"""持久后台任务队列。状态在 PostgreSQL 中，进程被杀后由租约过期回收。"""
import logging
from datetime import timedelta

from .config import get_settings
from .db import J, multi
from .util import iso, now

_log = logging.getLogger("shiye.jobs")


class JobError(Exception):
    """可预期的处理失败，message 会展示给用户。"""

    unbilled = False  # 明确没有产生费用：请求没有发出，或被对方拒绝

    def __init__(self, code: str, message: str, *, retryable: bool = False, retry_after: float | None = None):
        super().__init__(code)
        self.code, self.message, self.retryable, self.retry_after = code, message, retryable, retry_after

    def info(self) -> dict:
        return {"code": self.code, "message": self.message, "retryable": self.retryable}


def unbilled_status(code: int) -> bool:
    """明确拒绝、不计费的 HTTP 状态。408、499 是超时或中断，可能已经在处理，不算。"""
    return 400 <= code < 500 and code not in (408, 499)


def operator_only(detail: str, generic: str) -> str:
    """配置、密钥、余额这类只有运营者能处理的原因。多用户模式下只记日志，对用户给统一说法。"""
    if not multi():
        return detail
    _log.warning("operator action needed: %s", detail)
    return generic


class Superseded(Exception):
    """任务已取消、被替换或条目已删除，结果必须丢弃。"""


def enqueue(conn, kind: str, *, item_id=None, entity_id=None, payload: dict | None = None,
            max_attempts: int = 3) -> bool:
    """同一实体的同类任务只保留一个待执行，正在运行的旧任务会被作废。

    处理范围与同意的不一致时不排队，直接记下可恢复的失败状态并返回 False。"""
    from . import consent

    cancel(conn, kind=kind, entity_id=entity_id)
    if consent.held(conn, kind, item_id, entity_id):
        from .processing import record_failure

        record_failure(conn, {"kind": kind, "item_id": item_id, "entity_id": entity_id, "attempts": 0},
                       consent.ScopeChanged().info(), None)
        return False
    conn.execute("INSERT INTO jobs (kind, item_id, entity_id, payload, max_attempts) VALUES (%s,%s,%s,%s,%s)",
                 (kind, item_id, entity_id, J(payload or {}), max_attempts))
    return True


def cancel(conn, *, kind: str | None = None, entity_id=None, item_id=None) -> int:
    return conn.execute(
        """UPDATE jobs SET state = 'cancelled', finished_at = now() WHERE state IN ('queued','running')
           AND (%(k)s::text IS NULL OR kind = %(k)s) AND (%(e)s::uuid IS NULL OR entity_id = %(e)s)
           AND (%(i)s::uuid IS NULL OR item_id = %(i)s)""",
        {"k": kind, "e": entity_id, "i": item_id}).rowcount


def claim(conn, worker_id: str) -> dict | None:
    lease = timedelta(seconds=get_settings().job_lease_seconds)
    return conn.execute(
        """UPDATE jobs SET state = 'running', attempts = attempts + 1, worker_id = %s, lease_until = now() + %s
           WHERE id = (SELECT id FROM jobs WHERE (state = 'queued' AND run_at <= now())
                         OR (state = 'running' AND lease_until < now())
                       ORDER BY run_at, created_at LIMIT 1 FOR UPDATE SKIP LOCKED) RETURNING *""",
        (worker_id, lease)).fetchone()


def extend(conn, job: dict) -> bool:
    lease = timedelta(seconds=get_settings().job_lease_seconds)
    return conn.execute("UPDATE jobs SET lease_until = now() + %s WHERE id = %s AND state = 'running' AND worker_id = %s "
                        "AND attempts = %s", (lease, job["id"], job["worker_id"], job["attempts"])).rowcount == 1


def fence(conn, job: dict) -> None:
    """写结果前在同一事务内确认任务仍归本进程所有，迟到的结果不会写入。"""
    if conn.execute("SELECT 1 FROM jobs WHERE id = %s AND state = 'running' AND worker_id = %s AND attempts = %s "
                    "FOR UPDATE", (job["id"], job["worker_id"], job["attempts"])).fetchone() is None:
        raise Superseded


def finish(conn, job: dict, state: str = "done", error: dict | None = None) -> None:
    conn.execute("UPDATE jobs SET state = %s, error = %s, finished_at = now(), lease_until = NULL WHERE id = %s",
                 (state, J(error) if error else None, job["id"]))


def backoff(job: dict, err: JobError) -> str:
    s = err.retry_after or get_settings().retry_base_seconds * (4 ** (job["attempts"] - 1))
    return iso(now() + timedelta(seconds=s))


def reschedule(conn, job: dict, at: str, error: dict) -> None:
    conn.execute("UPDATE jobs SET state = 'queued', run_at = %s, error = %s, lease_until = NULL WHERE id = %s",
                 (at, J(error), job["id"]))
