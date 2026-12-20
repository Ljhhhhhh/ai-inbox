"""持久后台任务队列。状态在 PostgreSQL 中，进程被杀后由租约过期回收。"""
from datetime import timedelta

from .config import get_settings
from .db import J
from .util import iso, now


class JobError(Exception):
    """可预期的处理失败，message 会展示给用户。"""

    def __init__(self, code: str, message: str, *, retryable: bool = False, retry_after: float | None = None):
        super().__init__(code)
        self.code, self.message, self.retryable, self.retry_after = code, message, retryable, retry_after

    def info(self) -> dict:
        return {"code": self.code, "message": self.message, "retryable": self.retryable}


class Superseded(Exception):
    """任务已取消、被替换或条目已删除，结果必须丢弃。"""


def enqueue(conn, kind: str, *, item_id=None, entity_id=None, payload: dict | None = None,
            max_attempts: int = 3) -> None:
    """同一实体的同类任务只保留一个待执行，正在运行的旧任务会被作废。"""
    cancel(conn, kind=kind, entity_id=entity_id)
    conn.execute("INSERT INTO jobs (kind, item_id, entity_id, payload, max_attempts) VALUES (%s,%s,%s,%s,%s)",
                 (kind, item_id, entity_id, J(payload or {}), max_attempts))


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
