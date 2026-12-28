"""后台进程：执行任务、推进到期提醒、清理。可单独重启，同一数据库可运行多个。"""
import logging
import os
import signal
import socket
import threading
import time
from contextvars import copy_context
from uuid import UUID, uuid4

from psycopg import sql

from . import consent, db, knowledge, login, processing, quota
from .config import get_settings
from .db import J, close_pool, tx, write
from .items import event, purge
from .jobs import JobError, Superseded, backoff, claim, extend, finish, reschedule
from .store import touch, touch_item
from .util import iso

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
            if isinstance(err, quota.QuotaExceeded) and job["kind"] == "embed":
                # 向量任务没有手动重试入口：到恢复时间再跑一次，不占重试次数
                reschedule(conn, job, iso(err.until), err.info())
                conn.execute("UPDATE jobs SET attempts = 0 WHERE id = %s", (job["id"],))
                return
            again = err.retryable and job["attempts"] < job["max_attempts"]
            at = backoff(job, err) if again else None
            info = err.info()
            if not again and "稍后会重试" in info["message"]:
                info["message"] = info["message"].replace("稍后会重试", "可以手动重试")
            elif not again and err.retryable and db.multi() and job["kind"] == "analyze" and err.code in quota.KEEP_ORIGINAL and "重试" not in info["message"]:
                info["message"] = info["message"].rstrip("。") + "，可以手动重试。"
            processing.record_failure(conn, job, info, at)
            if again:
                reschedule(conn, job, at, info)
            else:
                finish(conn, job, "failed", info)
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
            if not ok or stop.is_set() or disabled():
                cancelled.set()
                return
    def disabled() -> bool:
        try:
            return db.multi() and not db.user_active(db.current_user())
        except Exception:
            return False
    threading.Thread(target=copy_context().run, args=(keep,), daemon=True).start()
    t = time.monotonic()
    try:
        if job["attempts"] > job["max_attempts"]:
            raise JobError("worker_lost", "处理多次中断，已停止自动重试。可以手动重试。")
        with tx() as conn:  # 排队之后配置可能变过，执行前再核一次
            held = consent.held(conn, job["kind"], job["item_id"], job["entity_id"])
        if held:
            raise consent.ScopeChanged
        processing.mark_running(job)
        HANDLERS[job["kind"]](job, cancelled)
        result = "done"
    except Superseded:
        result = "superseded"
        if stop.is_set() or disabled():  # 进程退出或用户停用：退回队列，不计次数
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


_CLAIM_LOCK = 7418004
_served: dict[UUID, float] = {}  # 多用户：本进程上次服务各用户的时间，只有编号和时间


def claim_next(worker_id: str) -> tuple[UUID | None, dict | None]:
    """领取一个任务，返回（所属用户，任务）。单人模式用户为 None。

    多用户模式用一条查询找出有到期任务的用户，运行中任务最少、最久没被服务的优先；
    并发数大于 1 时单个用户最多占 concurrency - 1 个。挑选和领取在同一把锁里，多个线程不会一起超过上限。"""
    if not db.multi():
        with tx() as conn:
            return None, claim(conn, worker_id)
    limit = get_settings().worker_concurrency
    with db.control_tx() as conn:
        conn.execute("SELECT pg_advisory_xact_lock(%s)", (_CLAIM_LOCK,))
        users = [r["id"] for r in conn.execute("SELECT id FROM users WHERE status = 'active'")]
        if not users:
            return None, None
        per_user = sql.SQL(
            "SELECT {} AS uid, count(*) FILTER (WHERE (state = 'queued' AND run_at <= now()) "
            "OR (state = 'running' AND lease_until < now())) AS due, "
            "count(*) FILTER (WHERE state = 'running' AND lease_until >= now()) AS running "
            "FROM {}.jobs WHERE state IN ('queued','running')")
        union = sql.SQL(" UNION ALL ").join(per_user.format(sql.Literal(u), sql.Identifier(db.schema(u))) for u in users)
        rows = conn.execute(sql.SQL("SELECT * FROM ({}) q WHERE due > 0").format(union)).fetchall()
        ready = [r for r in rows if limit <= 1 or r["running"] < limit - 1]
        if not ready:
            return None, None
        uid = min(ready, key=lambda r: (r["running"], _served.get(r["uid"], 0)))["uid"]
        db.enter(conn, uid)
        job = claim(conn, worker_id)
    if job:
        _served[uid] = time.monotonic()
    return uid, job


def loop(worker_id: str, stop: threading.Event) -> None:
    while not stop.is_set():
        try:
            uid, job = claim_next(worker_id)
            if job:
                with db.use_user(uid):
                    execute(job, stop)
                continue
        except Exception as e:
            log.error("worker loop %s", type(e).__name__)
            stop.wait(2)
        stop.wait(get_settings().worker_poll_seconds)


def tick() -> None:
    """到期推进与清理，可重复执行。多用户模式逐个用户做，一人出错不影响其他人。"""
    if not db.multi():
        return _tick()
    for uid in db.active_users():
        try:
            with db.use_user(uid):
                _tick()
        except Exception as e:
            log.error("tick user=%s %s", uid.hex, type(e).__name__)
    with db.control_tx() as conn:
        conn.execute("DELETE FROM worker_heartbeat WHERE seen_at < now() - interval '1 day'")
        conn.execute("DELETE FROM pairing_codes WHERE expires_at < now()")
        login.cleanup(conn)


def _tick() -> None:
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
    db.check_mode()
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
            with db.shared_tx() as conn:
                conn.execute("INSERT INTO worker_heartbeat VALUES (%s, now()) ON CONFLICT (worker_id) DO UPDATE SET seen_at = now()",
                             (wid,))
            tick()
        except Exception as e:
            log.error("tick %s", type(e).__name__)
        stop.wait(2)
    for t in threads:
        t.join(20)
    with db.shared_tx() as conn:
        conn.execute("DELETE FROM worker_heartbeat WHERE worker_id = %s", (wid,))
    close_pool()
    log.info("worker stopped")
