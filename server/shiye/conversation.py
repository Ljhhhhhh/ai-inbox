"""单条对话与 Skill。每条记录只有自己的对话，上下文不跨条目。"""
from dataclasses import dataclass
from functools import lru_cache
from pathlib import Path
from uuid import uuid4

import yaml

from . import models as m
from .config import get_settings
from .errors import ApiError, invalid_state, not_found, validation
from .items import get_item, require_processing
from .jobs import cancel, enqueue
from .store import item_json, message_json, messages_json, reindex, touch, touch_item
from .util import clean


@dataclass(frozen=True)
class SkillDef:
    id: str
    name: str
    description: str
    mode: str
    applies_to: list[str]
    version: int
    output: str  # question / value / think / conclusion / text
    prompt: str

    def public(self) -> dict:
        return {k: getattr(self, k) for k in ("id", "name", "description", "mode", "applies_to", "version")}


@lru_cache
def _load(path: Path) -> dict[str, SkillDef]:
    """Skill 是带 YAML 头的 Markdown，只含提示词，没有执行能力。只从服务端目录加载。"""
    out = {}
    for f in sorted(path.glob("*.md")):
        if f.name.startswith("."):  # macOS 打包带来的 ._*.md 不是文本
            continue
        _, front, body = f.read_text("utf-8").split("---", 2)
        d = SkillDef(**yaml.safe_load(front), prompt=body.strip())
        if d.mode not in ("interactive", "one_shot") or d.output not in ("question", "value", "think", "conclusion", "text"):
            raise ValueError(f"{f.name}: mode 或 output 无效")
        out[d.id] = d
    return out


def skills() -> dict[str, SkillDef]:
    return _load(get_settings().skills_dir)


def get_skill(sid: str, item_type: str | None = None) -> SkillDef:
    s = skills().get(sid)
    if not s:
        raise validation("skill_id", "没有这个 Skill。")
    if item_type and item_type not in s.applies_to:
        raise validation("skill_id", "这个 Skill 不适用于当前类型。")
    return s


def _next_seq(conn, item_id) -> int:
    return conn.execute("SELECT coalesce(max(seq), 0) + 1 n FROM messages WHERE item_id = %s", (item_id,)).fetchone()["n"]


def _busy(conn, item_id) -> None:
    if conn.execute("SELECT 1 FROM messages WHERE item_id = %s AND status IN ('queued','running')",
                    (item_id,)).fetchone():
        raise invalid_state("上一条回复还在生成，请稍候或先取消。")


def _reply(conn, item_id, reply_id, skill_id, reply_to=None, *, defer: bool = False, agreed: str | None = None):
    rid = reply_id or uuid4()
    if conn.execute("SELECT 1 FROM messages WHERE id = %s", (rid,)).fetchone():
        raise validation("reply_id", "消息 ID 已被使用。")
    conn.execute("INSERT INTO messages (id, item_id, seq, role, skill_id, status, reply_to, processing_scope) "
                 "VALUES (%s,%s,%s,'assistant',%s,'queued',%s,%s)",
                 (rid, item_id, _next_seq(conn, item_id), skill_id, reply_to, agreed))
    if not defer:
        enqueue(conn, "reply", item_id=item_id, entity_id=rid)
    touch(conn, "message", rid)
    return rid


def post(conn, item_id, b: m.MessageIn) -> tuple[int, dict]:
    item = get_item(conn, item_id)
    require_processing(item)
    old = conn.execute("SELECT * FROM messages WHERE id = %s", (b.id,)).fetchone()
    if old:
        if old["item_id"] != item_id:
            raise validation("id", "消息 ID 已被使用。")
        r = messages_json(conn, "reply_to = %s", (b.id,))
        if not r:
            raise invalid_state("这条消息没有对应的回复。")
        return 202, {"message": message_json(conn, b.id), "reply": r[0]}
    _busy(conn, item_id)
    if not (b.text.strip() or b.attachments):
        raise validation("text", "请输入内容或添加附件。")
    for a in b.attachments:
        if a.byte_size > get_settings().max_attachment_bytes:
            raise ApiError(413, "payload_too_large", "附件超过大小上限。")
        if conn.execute("SELECT 1 FROM attachments WHERE id = %s", (a.id,)).fetchone():
            raise validation("attachments", "附件 ID 已被使用。")
    if len({a.id for a in b.attachments}) != len(b.attachments):
        raise validation("attachments", "附件 ID 重复。")
    skill = get_skill(b.skill_id, item["type"]) if b.skill_id else None
    sid = b.skill_id or item["active_skill"]
    sel = None
    if b.selection:
        snap = conn.execute("SELECT paragraphs FROM snapshots WHERE id = %s AND item_id = %s",
                            (b.selection.snapshot_id, item_id)).fetchone()
        if not snap or not set(b.selection.paragraph_ids) <= {p["id"] for p in snap["paragraphs"]}:
            raise validation("selection", "所选段落不属于这条记录。")
        from .db import J
        sel = J({"snapshot_id": str(b.selection.snapshot_id), "paragraph_ids": b.selection.paragraph_ids})
    conn.execute("INSERT INTO messages (id, item_id, seq, role, skill_id, text, status, selection) "
                 "VALUES (%s,%s,%s,'user',%s,%s,'succeeded',%s)",
                 (b.id, item_id, _next_seq(conn, item_id), sid, clean(b.text), sel))
    for a in b.attachments:
        ext_state = "pending" if a.kind in ("image", "file", "audio") else "not_applicable"
        conn.execute("INSERT INTO attachments (id, item_id, message_id, kind, filename, mime_type, byte_size, sha256, duration_ms, extract_state) "
                     "VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)",
                     (a.id, item_id, b.id, a.kind, clean(a.filename), a.mime_type, a.byte_size, a.sha256.lower(),
                      a.duration_ms, ext_state))
    if skill and skill.mode == "interactive":
        conn.execute("UPDATE items SET active_skill = %s WHERE id = %s", (skill.id, item_id))
    rid = _reply(conn, item_id, b.reply_id, sid, b.id, defer=bool(b.attachments), agreed=b.processing_scope)
    touch(conn, "message", b.id)
    reindex(conn, item_id)
    touch_item(conn, item_id)
    return 202, {"message": message_json(conn, b.id), "reply": message_json(conn, rid)}


def start_skill(conn, item_id, b: m.SkillIn) -> tuple[int, dict]:
    item = get_item(conn, item_id)
    require_processing(item)
    s = get_skill(b.skill_id, item["type"])
    _busy(conn, item_id)
    if s.mode == "interactive":
        conn.execute("UPDATE items SET active_skill = %s WHERE id = %s", (s.id, item_id))
    rid = _reply(conn, item_id, b.reply_id, s.id, agreed=b.processing_scope)
    touch_item(conn, item_id)
    return 202, {"item": item_json(conn, item_id), "reply": message_json(conn, rid)}


def start_think(conn, item_id) -> None:
    if not conn.execute("SELECT 1 FROM messages WHERE item_id = %s AND skill_id = 'think'", (item_id,)).fetchone():
        _reply(conn, item_id, None, "think")


def stop_skill(conn, item_id) -> dict:
    get_item(conn, item_id)
    conn.execute("UPDATE items SET active_skill = NULL WHERE id = %s", (item_id,))
    touch_item(conn, item_id)
    return item_json(conn, item_id)


def _assistant(conn, message_id) -> dict:
    r = conn.execute("SELECT * FROM messages WHERE id = %s", (message_id,)).fetchone()
    if not r:
        raise not_found("消息")
    get_item(conn, r["item_id"])
    if r["role"] != "assistant":
        raise ApiError(409, "invalid_state", "只能操作智能体的回复。")
    return r


def retry(conn, message_id) -> tuple[int, dict]:
    r = _assistant(conn, message_id)
    if r["status"] in ("queued", "running"):
        return 202, message_json(conn, message_id)
    if r["status"] == "succeeded":
        raise invalid_state("这条回复已完成。")
    if conn.execute("SELECT 1 FROM messages WHERE item_id = %s AND seq > %s", (r["item_id"], r["seq"])).fetchone():
        raise invalid_state("对话已经继续，请直接发送新消息。")
    conn.execute("UPDATE messages SET status = 'queued', error = NULL, updated_at = now() WHERE id = %s", (message_id,))
    requeued_audio = False
    if r["reply_to"] is not None:
        failed_audios = conn.execute(
            "SELECT id FROM attachments WHERE message_id = %s AND kind = 'audio' AND state = 'ready' "
            "AND extract_state IN ('failed', 'unavailable')",
            (r["reply_to"],),
        ).fetchall()
        for a in failed_audios:
            conn.execute("UPDATE attachments SET extract_state = 'pending', extract_error = NULL WHERE id = %s", (a["id"],))
            enqueue(conn, "extract_attachment", item_id=r["item_id"], entity_id=a["id"])
            requeued_audio = True
        if requeued_audio:
            touch(conn, "message", r["reply_to"])
    if not requeued_audio:
        enqueue(conn, "reply", item_id=r["item_id"], entity_id=message_id)
    touch(conn, "message", message_id)
    return 202, message_json(conn, message_id)


def cancel_reply(conn, message_id) -> dict:
    r = _assistant(conn, message_id)
    if r["status"] in ("queued", "running"):
        cancel(conn, kind="reply", entity_id=message_id)
        conn.execute("UPDATE messages SET status = 'cancelled', updated_at = now() WHERE id = %s", (message_id,))
        touch(conn, "message", message_id)
    return message_json(conn, message_id)
