"""实体序列化、变更记录和检索索引。所有响应与同步数据都从这里产生，保证两处一致。"""
import base64
import binascii
import json
import re
from collections import defaultdict
from datetime import datetime
from uuid import UUID

from .errors import validation
from .textindex import tsv_input
from .util import plain

SETTINGS_ID = "00000000-0000-4000-8000-000000000001"


def touch(conn, entity_type: str, entity_id, version: int = 0, op: str = "upsert", merged_into=None) -> None:
    conn.execute(
        """INSERT INTO changes (entity_type, entity_id, seq, op, version, merged_into, changed_at)
           VALUES (%s, %s, nextval('change_seq'), %s, %s, %s, now())
           ON CONFLICT (entity_type, entity_id) DO UPDATE SET seq = excluded.seq, op = excluded.op,
             version = excluded.version, merged_into = excluded.merged_into, changed_at = excluded.changed_at""",
        (entity_type, entity_id, op, version, merged_into))


def touch_item(conn, item_id) -> None:
    v = conn.execute("UPDATE items SET updated_at = now() WHERE id = %s AND deleted_at IS NULL RETURNING version", (item_id,)).fetchone()
    if v:
        touch(conn, "item", item_id, v["version"])


# ---------- 提醒 ----------
def _setup_state(r: dict, deliveries: list[dict], devices: list[dict]) -> str:
    if r["status"] in ("completed", "cancelled"):
        return "inactive"
    active = {d["id"]: d for d in devices if d["revoked_at"] is None}
    ringing = [d for d in active.values() if d["is_primary_reminder"]]  # 可以有多台，手机和 Mac 都响
    able = [d["id"] for d in ringing if d["notification_permission"] != "denied"]
    scope = set(able) if ringing else set(active)
    states = {d["state"] for d in deliveries if d["plan_version"] == r["plan_version"] and d["device_id"] in scope}
    if "delivered" in states:
        return "delivered"
    if r["missed"]:
        return "missed"
    if ringing and not able:
        return "permission_denied"
    for s in ("registered", "permission_denied", "failed"):
        if s in states:
            return s
    return "awaiting_device"


def reminders_json(conn, where: str, args: tuple) -> list[dict]:
    rows = conn.execute(
        f"SELECT r.*, i.title FROM reminders r JOIN items i ON i.id = r.item_id WHERE {where} ORDER BY r.remind_at",
        args).fetchall()
    if not rows:
        return []
    ds = defaultdict(list)
    for d in conn.execute("SELECT * FROM reminder_deliveries WHERE reminder_id = ANY(%s) ORDER BY occurred_at",
                          ([r["id"] for r in rows],)):
        ds[d.pop("reminder_id")].append(d)
    devices = [d for d in conn.execute("SELECT * FROM devices") if d.get("kind") != "agent"]  # Agent 不参与提醒登记
    return [plain({
        **{k: r[k] for k in ("id", "item_id", "title", "version", "plan_version", "status", "remind_at", "timezone",
                             "confirmed_at", "history", "updated_at")},
        "setup_state": _setup_state(r, ds[r["id"]], devices), "deliveries": ds[r["id"]],
    }) for r in rows]


def reminder_json(conn, reminder_id) -> dict:
    return reminders_json(conn, "r.id = %s", (reminder_id,))[0]


# ---------- 条目 ----------
def agent_refs(conn, device_ids: list) -> dict:
    """设备 ID → Agent 的 ID 和名称。撤销后仍能查到，记录的来源不会消失。"""
    # 在代码里判断 kind：升级前的旧结构没有这一列
    return {r["id"]: {"id": str(r["id"]), "name": r["name"]} for r in conn.execute(
        "SELECT * FROM devices WHERE id = ANY(%s)", ([i for i in device_ids if i],)) if r.get("kind") == "agent"}


def list_page(conn, *, item_type: str | None = None, source_kind: str | None = None, archived: str = "false",
              trashed: bool = False, q: str | None = None, todo_status: str | None = None,
              since: datetime | None = None, until: datetime | None = None, limit: int = 50,
              page_token: str | None = None, unprotected: bool = False) -> tuple[list, str | None]:
    """按收录时间倒序取一页条目 ID，返回 (ID 列表, 下一页标记)。"""
    where, args = ["deleted_at IS " + ("NOT NULL" if trashed else "NULL")], []
    if unprotected:
        where.append("NOT storage_only")
    if item_type:
        where.append("type = %s"), args.append(item_type)
    if source_kind:
        where.append("source_kind = %s"), args.append(source_kind)
    if archived != "all" and not trashed:
        where.append("archived = %s"), args.append(archived == "true")
    if q:
        where.append("(title ILIKE %s OR body_text ILIKE %s OR note ILIKE %s)")
        args += ["%" + q.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"] * 3
    if todo_status:
        where.append("type = 'task' AND task->>'status' = %s"), args.append(todo_status)
    if since:
        where.append("captured_at >= %s"), args.append(since)
    if until:
        where.append("captured_at < %s"), args.append(until)
    if page_token:
        try:
            at, iid = json.loads(base64.urlsafe_b64decode(page_token))
            args += [datetime.fromisoformat(at), UUID(iid)]
        except (ValueError, binascii.Error, TypeError, AttributeError):
            raise validation("page_token", "翻页标记无效。") from None
        where.append("(captured_at, id) < (%s, %s)")
    rows = conn.execute(f"SELECT id, captured_at FROM items WHERE {' AND '.join(where)} "
                        "ORDER BY captured_at DESC, id DESC LIMIT %s", (*args, limit + 1)).fetchall()
    more, rows = len(rows) > limit, rows[:limit]
    token = base64.urlsafe_b64encode(json.dumps([rows[-1]["captured_at"].isoformat(), str(rows[-1]["id"])]).encode()
                                     ).decode() if more else None
    return [r["id"] for r in rows], token


def items_json(conn, ids: list) -> dict[str, dict]:
    if not ids:
        return {}
    by = {k: defaultdict(list) for k in ("att", "con")}
    for a in conn.execute("SELECT * FROM attachments WHERE item_id = ANY(%s) AND message_id IS NULL ORDER BY created_at, id", (ids,)):
        by["att"][a["item_id"]].append(a)
    for c in conn.execute("SELECT id, item_id, field, text, base_version, device_id, created_at FROM item_conflicts "
                          "WHERE item_id = ANY(%s) ORDER BY created_at", (ids,)):
        by["con"][c.pop("item_id")].append(c)
    msgs = {r["item_id"]: r for r in conn.execute(
        "SELECT item_id, count(*) n, max(created_at) last FROM messages WHERE item_id = ANY(%s) GROUP BY 1", (ids,))}
    rem = {r["item_id"]: r for r in reminders_json(conn, "r.item_id = ANY(%s)", (ids,))}
    props = defaultdict(list)
    if conn.execute("SELECT to_regclass('voice_proposals') AS t").fetchone()["t"] is not None:
        for p in conn.execute(
            """SELECT id, source_item_id, source_revision, action_index, revision, action, status, target_item_id,
                      candidate_targets, excerpt, before_state, after_state, target_version, reminder_version,
                      needs_time_input, reason, applied_operation_id, resolved_at, resolved_by_device_id,
                      created_at, updated_at
               FROM voice_proposals WHERE source_item_id = ANY(%s) ORDER BY created_at DESC""",
            (ids,),
        ):
            props[p["source_item_id"]].append(p)
    out = {}
    rows = conn.execute("SELECT * FROM items WHERE id = ANY(%s)", (ids,)).fetchall()
    agents = agent_refs(conn, [r["created_by_device_id"] for r in rows])
    for r in rows:
        m = msgs.get(r["id"])
        task = None
        if r["type"] == "task" and r["task"]:
            task = {**r["task"], "reminder": rem.get(str(r["id"]))}
        out[str(r["id"])] = plain({
            **{k: r[k] for k in (
                "id", "version", "type", "type_source", "title", "raw_text", "body_text", "note", "capture_notes",
                "capture_mode", "archived", "archived_at", "bookmarked", "read", "read_paragraph_id", "processing", "extraction",
                "analysis", "transcription", "captured_at", "timezone", "created_by_device_id", "created_at",
                "updated_at", "deleted_at", "purge_at")},
            "processing_policy": "storage_only_v1" if r.get("storage_only") else None,
            "processing_scope": r.get("processing_scope"),
            "transcript_revision": r.get("transcript_revision", 0),
            "supplements": r.get("supplements") or [],
            "source": {"kind": r["source_kind"], **{k: r[k] for k in (
                "url", "canonical_url", "site_name", "author", "published_at")}},
            "task": task,
            "voice_proposals": props[r["id"]],
            "created_by_agent": agents.get(r["created_by_device_id"]),
            "conversation": {"message_count": m["n"] if m else 0, "last_message_at": m["last"] if m else None,
                             "active_skill": r["active_skill"]},
            "attachments": by["att"][r["id"]], "conflicts": by["con"][r["id"]],
        })
    return out


def item_json(conn, item_id) -> dict:
    return items_json(conn, [item_id])[str(item_id)]


MESSAGE_COLS = ("id, item_id, seq, role, kind, skill_id, text, status, error, reply_to, selection, citations, "
                "structured, model, created_at, updated_at")


def messages_json(conn, where: str, args: tuple) -> list[dict]:
    rows = conn.execute(f"SELECT {MESSAGE_COLS} FROM messages WHERE {where} ORDER BY seq", args).fetchall()
    if not rows:
        return []
    mids = [r["id"] for r in rows]
    atts: dict = defaultdict(list)
    for a in conn.execute("SELECT * FROM attachments WHERE message_id = ANY(%s) ORDER BY created_at, id", (mids,)):
        atts[a["message_id"]].append(a)
    return [plain(r | {"attachments": atts[r["id"]]}) for r in rows]


def message_json(conn, message_id) -> dict:
    return messages_json(conn, "id = %s", (message_id,))[0]


def snapshot_json(row: dict) -> dict:
    return plain(row)


QUESTION_COLS = ("id, question, status, grounded, answer, points, gap, citations, read_scope, error, model, created_at")


def questions_json(conn, where: str, args: tuple) -> list[dict]:
    return [plain(r) for r in conn.execute(
        f"SELECT {QUESTION_COLS} FROM questions WHERE {where} ORDER BY created_at DESC", args)]


def settings_row(conn) -> dict:
    return conn.execute("SELECT * FROM settings WHERE id = 1").fetchone()


def settings_json(conn) -> dict:
    r = settings_row(conn)
    r.pop("id"), r.pop("entity_id")
    return plain(r)


def drafts_json(conn, where: str, args: tuple, previews: dict | None = None) -> list[dict]:
    """预览需要读取外部文件，只在单条接口里生成，列表和同步流中为空。"""
    out = []
    for r in conn.execute(f"SELECT * FROM knowledge_drafts WHERE {where} ORDER BY created_at DESC", args):
        r.pop("source_item_ids"), r.pop("confirmed_hashes"), r.pop("file_hashes")
        d = plain(r)
        d["previews"] = (previews or {}).get(d["id"], [])
        out.append(d)
    return out


def load_entities(conn, entity_type: str, ids: list[UUID]) -> dict[str, dict]:
    if entity_type == "item":
        return items_json(conn, ids)
    if entity_type == "settings":
        return {SETTINGS_ID: settings_json(conn)}
    rows = {
        "message": lambda: messages_json(conn, "id = ANY(%s)", (ids,)),
        "reminder": lambda: reminders_json(conn, "r.id = ANY(%s)", (ids,)),
        "question": lambda: questions_json(conn, "id = ANY(%s) AND deleted_at IS NULL", (ids,)),
        "knowledge_draft": lambda: drafts_json(conn, "id = ANY(%s)", (ids,)),
    }[entity_type]()
    return {r["id"]: r for r in rows}


# ---------- 索引 ----------
def _windows(text: str, size: int = 600) -> list[str]:
    parts, buf = [], ""
    for s in re.split(r"(?<=[。！？!?\n])", text):
        while len(s) > size:
            if buf:
                parts.append(buf)
                buf = ""
            parts.append(s[:size])
            s = s[size:]
        if len(buf) + len(s) > size and buf:
            parts.append(buf)
            buf = ""
        buf += s
    if buf.strip():
        parts.append(buf)
    return [p.strip() for p in parts if p.strip()]


def reindex(conn, item_id) -> None:
    """重建一个条目的检索片段。已删除的条目只清理不重建。向量由后台任务补齐，复用未变化片段的向量。"""
    old = {(r["text"], r["embedding_model"]): r["embedding"] for r in conn.execute(
        "SELECT text, embedding, embedding_model FROM chunks WHERE item_id = %s AND embedding IS NOT NULL", (item_id,))}
    conn.execute("DELETE FROM chunks WHERE item_id = %s", (item_id,))
    it = conn.execute("SELECT * FROM items WHERE id = %s AND deleted_at IS NULL", (item_id,)).fetchone()
    if not it or it["storage_only"]:
        return
    rows: list[tuple] = []

    def add(field, text, snapshot_id=None, paragraph_id=None, section=None, message_id=None):
        for w in _windows(text or ""):
            rows.append((field, snapshot_id, paragraph_id, section, message_id, w))

    add("title", it["title"])
    if it["body_text"].strip() != it["title"].strip():
        add("body", it["body_text"])
    cleared = it["body_edited"] and not it["body_text"].strip()  # 用户主动留空，原文和转写只保留在字段里，不供检索
    if it["raw_text"].strip() and not cleared and it["raw_text"].strip() != it["body_text"].strip():
        add("body", it["raw_text"])
    add("note", "\n".join([it["note"], *(n["text"] for n in it["capture_notes"]),
                           *(s["text"] for s in (it.get("supplements") or []))]))
    tr = (it["transcription"] or {}).get("text")
    if tr and not cleared and tr.strip() != it["body_text"].strip():
        add("transcript", tr)
    if it["analysis"]:
        add("analysis", "\n".join([it["analysis"]["one_line"], it["analysis"]["summary"], *it["analysis"].get("key_points", [])]))
    if sid := it["extraction"].get("snapshot_id"):
        snap = conn.execute("SELECT paragraphs FROM snapshots WHERE id = %s", (sid,)).fetchone()
        for p in snap["paragraphs"] if snap else []:
            add("snapshot", p["text"], sid, p["id"], p["section_index"])
    msg_texts: dict = {}
    for m in conn.execute("SELECT id, text FROM messages WHERE item_id = %s AND status = 'succeeded' AND text <> ''",
                          (item_id,)):
        msg_texts[m["id"]] = (m["text"] or "").strip()
        add("message", m["text"], message_id=m["id"])
    for a in conn.execute("SELECT kind, filename, extracted_text, message_id FROM attachments WHERE item_id = %s ORDER BY created_at, id",
                          (item_id,)):
        if a["kind"] == "audio" and a["message_id"] is not None and (a["extracted_text"] or "").strip() == msg_texts.get(a["message_id"], ""):
            continue
        parts = [p for p in (a["filename"], a["extracted_text"]) if (p or "").strip()]
        if parts:
            add("attachment", "\n".join(parts), message_id=a["message_id"])
    model_by_text = {t: (m, e) for (t, m), e in old.items()}
    with conn.cursor() as cur:
        cur.executemany(
            """INSERT INTO chunks (item_id, field, snapshot_id, paragraph_id, section_index, message_id, text, tsv,
                 embedding, embedding_model) VALUES (%s,%s,%s,%s,%s,%s,%s,to_tsvector('simple', %s),%s,%s)""",
            [(item_id, *r, tsv_input(r[5]), model_by_text.get(r[5], (None, None))[1],
              model_by_text.get(r[5], (None, None))[0]) for r in rows])
    from .config import get_settings
    if get_settings().embed_provider != "none":
        from .jobs import enqueue
        enqueue(conn, "embed", item_id=item_id, entity_id=item_id, max_attempts=5)


