"""主动回顾。每日一组，规则生成，模型只补充关联说明。"""
from datetime import datetime, timedelta
from difflib import SequenceMatcher
from zoneinfo import ZoneInfo

from . import search
from .db import J, write
from .errors import not_found
from .jobs import enqueue
from .store import reminders_json, settings_row
from .util import clip, now, plain


def _ref(h: dict) -> dict:
    return {"item_id": str(h.get("item_id") or h["id"]), "title": h["title"], "type": h.get("item_type") or h["type"],
            "quote": clip(h.get("text") or h.get("body_text") or h["title"], 200),
            "snapshot_id": str(h["snapshot_id"]) if h.get("snapshot_id") else None, "paragraph_id": h.get("paragraph_id"),
            "section_index": h.get("section_index")}


def _common(a: str, b: str) -> str:
    m = SequenceMatcher(None, a, b, autojunk=False).find_longest_match()
    return a[m.a:m.a + m.size].strip(" ，。、；：！？,.的是了")


def card_json(r: dict) -> dict:
    return plain({k: r[k] for k in ("id", "kind", "reason", "insight", "status", "snoozed_until", "created_at")}) | {"items": r["refs"]}


def _insert(conn, day, kind: str, key: str, refs: list[dict], reason: str):
    return conn.execute(
        """INSERT INTO review_cards (day, kind, dedupe_key, item_ids, reason, refs) VALUES (%s,%s,%s,%s::uuid[],%s,%s)
           ON CONFLICT (dedupe_key) DO NOTHING RETURNING *""",
        (day, kind, key, [r["item_id"] for r in refs], reason, J(refs))).fetchone()


def today(tz: str | None) -> dict:
    with write() as conn:
        s = settings_row(conn)
        zone = tz or s["timezone"]
        day = datetime.now(ZoneInfo(zone)).date()
        due = reminders_json(conn, "r.status = 'due' AND i.deleted_at IS NULL", ())
        base = {"date": day.isoformat(), "timezone": zone, "enabled": s["review_enabled"], "due": due, "cards": []}
        if not s["review_enabled"] or s["review_max_cards"] == 0:
            return base
        conn.execute("UPDATE review_cards SET status = 'open', day = %s, snoozed_until = NULL WHERE status = 'snoozed' "
                     "AND snoozed_until <= now()", (day,))
        _refresh(conn)
        limit = s["review_max_cards"]
        # 今天处理过的也占名额，避免一天内无限补充
        used = conn.execute("SELECT count(*) n FROM review_cards WHERE day = %s AND status <> 'open'", (day,)).fetchone()["n"]
        carry = conn.execute("SELECT id FROM review_cards WHERE status = 'open' ORDER BY day DESC, created_at LIMIT %s",
                             (max(0, limit - used),)).fetchall()
        conn.execute("UPDATE review_cards SET day = %s WHERE id = ANY(%s)", (day, [c["id"] for c in carry]))
        room = limit - used - len(carry)
        if room > 0:
            _generate(conn, day, room, s["relations_enabled"])
        rows = conn.execute("SELECT * FROM review_cards WHERE day = %s AND status = 'open' ORDER BY "
                            "array_position(ARRAY['unconfirmed_task','undated_task','relation','revisit'], kind), created_at "
                            "LIMIT %s", (day, limit)).fetchall()
    return base | {"cards": [card_json(r) for r in rows]}


def _refresh(conn) -> None:
    """关闭已不成立的卡片，例如事项已补时间、已归档。"""
    conn.execute("""UPDATE review_cards c SET status = 'done' WHERE c.status IN ('open','snoozed') AND EXISTS (
        SELECT 1 FROM items i LEFT JOIN reminders r ON r.item_id = i.id AND r.status IN ('scheduled','due')
        WHERE i.id = ANY(c.item_ids) AND (i.archived OR (c.kind IN ('undated_task','unconfirmed_task')
          AND (i.type <> 'task' OR i.task->>'status' <> 'open' OR r.id IS NOT NULL))))""")


def _generate(conn, day, room: int, relations: bool) -> None:
    rel_slots = 1 if relations else 0
    made = _relations(conn, day, rel_slots) if rel_slots else 0
    for i in conn.execute(
            """SELECT i.* FROM items i LEFT JOIN reminders r ON r.item_id = i.id AND r.status IN ('scheduled','due')
               WHERE i.deleted_at IS NULL AND NOT i.archived AND i.type = 'task' AND i.task->>'status' = 'open' AND r.id IS NULL
                 AND NOT EXISTS (SELECT 1 FROM review_cards c WHERE c.dedupe_key = 'task:' || i.id)
               ORDER BY i.captured_at LIMIT 10""").fetchall():
        if made >= room:
            return
        cand = i["task"].get("candidate")
        days = (now() - i["captured_at"]).days
        age = f"，已放了 {days} 天" if days > 0 else ""
        reason = (f"时间还没有确认{age}。{cand['explanation']}" if cand else f"这件事还没有日期{age}。")
        made += _insert(conn, day, "unconfirmed_task" if cand else "undated_task", f"task:{i['id']}", [_ref(i)], reason) is not None
    for i in conn.execute(
            """SELECT * FROM items WHERE deleted_at IS NULL AND NOT archived AND type = 'article' AND read_paragraph_id IS NULL
                 AND (bookmarked OR analysis->>'verdict' IN ('deep_read','selective_read')) AND captured_at < now() - interval '7 days'
                 AND NOT EXISTS (SELECT 1 FROM review_cards c WHERE c.dedupe_key = 'revisit:' || items.id)
               ORDER BY bookmarked DESC, captured_at LIMIT 3""").fetchall():
        if made >= room:
            return
        why = i["analysis"]["one_line"] if i["analysis"] else "你标记过这篇内容。"
        made += _insert(conn, day, "revisit", f"revisit:{i['id']}", [_ref(i)], f"收录超过一周还没有回看。{why}") is not None


def _from_analysis(conn, day, limit: int) -> int:
    """提炼文章时已由模型核对过的关联优先使用，两侧都能打开原文。"""
    made = 0
    for i in conn.execute("SELECT * FROM items WHERE deleted_at IS NULL AND NOT archived AND jsonb_array_length(analysis->'relations') > 0 "
                          "ORDER BY captured_at DESC LIMIT 20").fetchall():
        for r in i["analysis"]["relations"]:
            if made >= limit:
                return made
            o = conn.execute("SELECT * FROM items WHERE id = %s AND deleted_at IS NULL AND NOT archived", (r["item_id"],)).fetchone()
            if not o:
                continue
            a = i["analysis"]
            src = next(iter(a["recommended_sections"] or a["evidence"]), None)  # 新提炼不保存原文引文
            here = _ref(i) | ({"quote": src["quote"], "snapshot_id": a["snapshot_id"], "paragraph_id": src["paragraph_id"],
                               "section_index": src.get("section_index")} if src else
                              {"quote": a["one_line"], "snapshot_id": None, "paragraph_id": None, "section_index": None})
            x, y = sorted((str(i["id"]), str(o["id"])))
            card = _insert(conn, day, "relation", f"relation:{x}:{y}", [_ref(o), here], "提炼文章时发现与这条记录有关。")
            if card:
                conn.execute("UPDATE review_cards SET insight = %s WHERE id = %s", (r["reason"], card["id"]))
                made += 1
    return made


def _relations(conn, day, limit: int) -> int:
    made = _from_analysis(conn, day, limit)
    for i in conn.execute("SELECT * FROM items WHERE deleted_at IS NULL AND NOT archived AND type IN ('idea','note','task') "
                          "AND NOT storage_only AND captured_at > now() - interval '60 days' ORDER BY captured_at DESC LIMIT 15").fetchall():
        if made >= limit:
            break
        q = f"{i['title']} {i['body_text'][:200]}"
        for h in search.search(conn, q, mode="fulltext", exclude=[i["id"]], limit=4, user_only=True,
                               fields=["title", "body", "snapshot", "transcript", "note", "analysis", "attachment"]):
            a, b = sorted((str(i["id"]), str(h["item_id"])))
            shared = _common(i["body_text"] or i["title"], h["text"])
            if h["cover"] < 0.22 or len(shared) < 2:
                continue
            card = _insert(conn, day, "relation", f"relation:{a}:{b}", [_ref(i), _ref(h)], f"两条记录都提到“{clip(shared, 20)}”。")
            if card:
                made += 1
                s = settings_row(conn)
                from .config import get_settings
                if s["ai_enabled"] and get_settings().ai_provider != "none":
                    enqueue(conn, "insight", entity_id=card["id"], max_attempts=2)
                break
    return made


def action(conn, card_id, b) -> dict:
    c = conn.execute("SELECT * FROM review_cards WHERE id = %s", (card_id,)).fetchone()
    if not c:
        raise not_found("回顾卡片")
    n = conn.execute("SELECT count(*) n FROM items WHERE id = ANY(%s) AND deleted_at IS NULL", (c["item_ids"],)).fetchone()["n"]
    if n != len(c["item_ids"]):
        raise not_found("回顾卡片")
    until = None
    if b.action == "snooze":
        zone = ZoneInfo(settings_row(conn)["timezone"])
        tomorrow = (datetime.now(zone) + timedelta(days=1)).replace(hour=0, minute=0, second=0, microsecond=0)
        until = b.until or tomorrow
    status = {"snooze": "snoozed", "dismiss": "dismissed", "done": "done"}[b.action]
    return card_json(conn.execute("UPDATE review_cards SET status = %s, snoozed_until = %s WHERE id = %s RETURNING *",
                                  (status, until, card_id)).fetchone())


