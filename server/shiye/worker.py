"""后台进程：执行任务、推进到期提醒、清理。可单独重启，同一数据库可运行多个。"""
import logging
import os
import signal
import socket
import threading
import time
from uuid import uuid4

from . import knowledge, processing
from .config import get_settings
from .db import J, close_pool, tx, write
from .items import event, purge
from .jobs import JobError, Superseded, backoff, claim, extend, finish, reschedule
from .store import touch, touch_item

log = logging.getLogger("shiye.worker")
HANDLERS = {
    "transcribe": processing.run_transcribe, "extract": processing.run_extract, "analyze": processing.run_analyze,
    "extract_attachment": processing.run_extract_attachment,
    "reply": processing.run_reply, "question": processing.run_question, "insight": processing.run_insight,
    "embed": processing.run_embed, "knowledge_write": lambda j, _: knowledge.run_write(j),
    "knowledge_withdraw": lambda j, _: knowledge.run_withdraw(j),
}


def fail(job: dict, err: JobError) -> None:
    from .jobs import fence
    try:
        with write() as conn:
            fence(conn, job)
            again = err.retryable and job["attempts"] < job["max_attempts"]
            at = backoff(job, err) if again else None
            processing.record_failure(conn, job, err.info(), at)
            if again:
                reschedule(conn, job, at, err.info())
            else:
                finish(conn, job, "failed", err.info())
    except Superseded:
        pass


def execute(job: dict, stop: threading.Event) -> None:
    cancelled, done = threading.Event(), threading.Event()

    def keep():
        while not done.wait(2):
            try:
                with tx() as conn:
                    ok = extend(conn, job)
            except Exception:
                continue
            if not ok or stop.is_set():
                cancelled.set()
                return
    threading.Thread(target=keep, daemon=True).start()
    t = time.monotonic()
    try:
        if job["attempts"] > job["max_attempts"]:
            raise JobError("worker_lost", "处理多次中断，已停止自动重试。可以手动重试。")
        processing.mark_running(job)
        HANDLERS[job["kind"]](job, cancelled)
        result = "done"
    except Superseded:
        result = "superseded"
        if stop.is_set():  # 进程退出：退回队列，不计次数
            with tx() as conn:
                conn.execute("UPDATE jobs SET state = 'queued', attempts = attempts - 1, lease_until = NULL WHERE id = %s "
                             "AND state = 'running' AND worker_id = %s", (job["id"], job["worker_id"]))
        else:
            with tx() as conn:
                conn.execute("UPDATE jobs SET state = 'cancelled', finished_at = now() WHERE id = %s AND state = 'running' "
                             "AND worker_id = %s AND attempts = %s", (job["id"], job["worker_id"], job["attempts"]))
    except JobError as e:
        result = e.code
        fail(job, e)
    except Exception as e:
        # 异常信息可能含正文，只记录类型和位置
        tb = e.__traceback__
        while tb and tb.tb_next:
            tb = tb.tb_next
        log.error("job error kind=%s id=%s type=%s at=%s:%s", job["kind"], job["id"], type(e).__name__,
                  tb and os.path.basename(tb.tb_frame.f_code.co_filename), tb and tb.tb_lineno)
        result = "internal_error"
        fail(job, JobError("internal_error", "处理时出错，稍后会重试。", retryable=True))
    finally:
        done.set()
    log.info("job kind=%s id=%s attempt=%s result=%s %dms", job["kind"], job["id"], job["attempts"], result,
             (time.monotonic() - t) * 1000)


def loop(worker_id: str, stop: threading.Event) -> None:
    while not stop.is_set():
        try:
            with tx() as conn:
                job = claim(conn, worker_id)
            if job:
                execute(job, stop)
                continue
        except Exception as e:
            log.error("worker loop %s", type(e).__name__)
            stop.wait(2)
        stop.wait(get_settings().worker_poll_seconds)


def tick() -> None:
    """到期推进与清理，可重复执行。"""
    s = get_settings()
    with write() as conn:
        for r in conn.execute("""UPDATE reminders r SET status = 'due', version = r.version + 1, due_at = now(), updated_at = now()
                                 FROM items i WHERE i.id = r.item_id AND i.deleted_at IS NULL AND r.status = 'scheduled'
                                   AND r.remind_at <= now() RETURNING r.*""").fetchall():
            conn.execute("UPDATE reminders SET history = history || %s WHERE id = %s",
                         (J([event("due", r["remind_at"], None)]), r["id"]))
            touch(conn, "reminder", r["id"], r["version"])
            touch_item(conn, r["item_id"])
        for r in conn.execute("""UPDATE reminders r SET missed = true FROM items i WHERE i.id = r.item_id AND i.deleted_at IS NULL
                                 AND r.status = 'due' AND NOT r.missed AND r.remind_at < now() - make_interval(secs => %s)
                                 RETURNING r.id, r.version, r.item_id""", (s.reminder_grace_seconds,)).fetchall():
            touch(conn, "reminder", r["id"], r["version"])
            touch_item(conn, r["item_id"])
        for i in conn.execute("SELECT id FROM items WHERE purge_at <= now() LIMIT 20").fetchall():
            purge(conn, i["id"])
        conn.execute("DELETE FROM idempotency WHERE created_at < now() - interval '90 days'")
        conn.execute("DELETE FROM jobs WHERE state NOT IN ('queued','running') AND finished_at < now() - interval '30 days'")
        conn.execute("DELETE FROM worker_heartbeat WHERE seen_at < now() - interval '1 day'")
        conn.execute("DELETE FROM social_fetch_cache WHERE expires_at < now()")
        conn.execute("DELETE FROM recognition_cache WHERE expires_at <= now()")
        conn.execute("DELETE FROM external_fetch_usage WHERE at < now() - interval '90 days'")


def main() -> None:
    s = get_settings()
    stop = threading.Event()
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda *_: stop.set())
    wid = f"{socket.gethostname()}-{os.getpid()}-{uuid4().hex[:6]}"
    threads = [threading.Thread(target=loop, args=(f"{wid}-{i}", stop)) for i in range(s.worker_concurrency)]
    for t in threads:
        t.start()
    log.info("worker started id=%s concurrency=%s ai=%s stt=%s embed=%s", wid, s.worker_concurrency, s.ai_provider,
             s.stt_provider, s.embed_provider)
    while not stop.is_set():
        try:
            with tx() as conn:
                conn.execute("INSERT INTO worker_heartbeat VALUES (%s, now()) ON CONFLICT (worker_id) DO UPDATE SET seen_at = now()",
                             (wid,))
            tick()
        except Exception as e:
            log.error("tick %s", type(e).__name__)
        stop.wait(2)
    for t in threads:
        t.join(20)
    with tx() as conn:
        conn.execute("DELETE FROM worker_heartbeat WHERE worker_id = %s", (wid,))
    close_pool()
    log.info("worker stopped")
