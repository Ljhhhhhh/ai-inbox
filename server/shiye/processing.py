"""后台处理：转写、提取、提炼、对话、问答、关联说明。

每个处理器先短事务读取，再在锁外做慢操作，最后在同一写事务内核对任务归属后落库。
"""
import re
import unicodedata
from datetime import UTC, datetime
from typing import Literal
from uuid import UUID, uuid4
from zoneinfo import ZoneInfo

from pydantic import BaseModel, field_validator

from . import consent, fetch, llm, media, quota, search, social, transcribe, voice_parse
from .config import get_settings
from .conversation import skills, start_think
from .db import J, multi, tx, write
from .items import (
    blob_path,
    classify_voice,
    make_snapshot,
    set_processing,
    set_reminder,
    start_stage,
)
from .jobs import JobError, Superseded, fence, finish
from .models import ReminderIn
from .store import agent_refs, messages_json, reindex, reminders_json, settings_row, touch, touch_item
from .timeparse import parse_time
from .urls import canonicalize
from .util import clean, clip, iso, now


def _item(conn, job) -> dict:
    it = conn.execute("SELECT * FROM items WHERE id = %s AND deleted_at IS NULL", (job["item_id"],)).fetchone()
    if not it or it["storage_only"]:
        raise Superseded
    return it


def think_when_ready(conn, item_id) -> None:
    """收录时要求主动思考的，等资料齐了再开始：链接要先提炼成功，图片和文件要先识别完。只自动思考一次。"""
    if conn.execute(
        "SELECT 1 FROM items WHERE id = %s AND deleted_at IS NULL AND capture_mode = 'think' "
        "AND (url IS NULL OR analysis IS NOT NULL) AND NOT EXISTS ("
        "SELECT 1 FROM attachments WHERE item_id = items.id AND message_id IS NULL AND kind IN ('image','file') "
        "AND (state <> 'ready' OR extract_state = 'pending'))", (item_id,)).fetchone() and not consent.held(conn, "reply", item_id):
        start_think(conn, item_id)


def mark_running(job: dict) -> None:
    """让客户端看到处理已开始。"""
    with write() as conn:
        fence(conn, job)
        if job["kind"] in ("transcribe", "extract", "analyze"):
            _item(conn, job)
            set_processing(conn, job["item_id"], job["kind"], "running", job["attempts"])
            touch_item(conn, job["item_id"])
        elif job["kind"] == "reply":
            if not conn.execute("UPDATE messages SET status = 'running', updated_at = now() WHERE id = %s "
                                "AND status IN ('queued','running')", (job["entity_id"],)).rowcount:
                raise Superseded
            touch(conn, "message", job["entity_id"])
        elif job["kind"] == "question":
            if not conn.execute("UPDATE questions SET status = 'running' WHERE id = %s AND status IN ('queued','running')",
                                (job["entity_id"],)).rowcount:
                raise Superseded
            touch(conn, "question", job["entity_id"])


# ---------- 附件提取与多模态识图 ----------
class ImageExtractOut(BaseModel):
    description: str
    ocr_text: str


VISION_PROMPT = """你正在帮用户整理收件箱中的图片，以便后续搜索和讨论。
请准确描述图片的主要内容（1-3 句，具体指出主体、场景、关键数字或结论），并尽可能完整地提取图片中可见的文字（OCR）。
不要猜测图中看不清的内容；如果图中没有文字，ocr_text 输出空字符串。"""


def _advance_message_reply(conn, item_id, message_id, last_err: dict | None = None) -> None:
    """当消息的全部附件都已完成上传与提取后，推进或失败对应的排队回复。"""
    still_pending = conn.execute(
        "SELECT 1 FROM attachments WHERE message_id = %s AND (state <> 'ready' OR extract_state = 'pending')",
        (message_id,),
    ).fetchone()
    if still_pending:
        return
    reply = conn.execute(
        "SELECT id FROM messages WHERE reply_to = %s AND role = 'assistant' AND status = 'queued'",
        (message_id,),
    ).fetchone()
    if not reply:
        return
    msg = conn.execute("SELECT text FROM messages WHERE id = %s", (message_id,)).fetchone()
    atts = conn.execute("SELECT kind, extract_state, extract_error FROM attachments WHERE message_id = %s",
                        (message_id,)).fetchall()
    has_text = bool(msg and (msg["text"] or "").strip())
    has_usable_att = any(a["kind"] != "audio" or a["extract_state"] == "succeeded" for a in atts)
    if not has_text and not has_usable_att:
        err = last_err or next((a["extract_error"] for a in atts if a["extract_error"]), None) or {
            "code": "transcription_failed", "message": "语音转写未完成，无法生成回复。", "retryable": True,
        }
        conn.execute("UPDATE messages SET status = 'failed', error = %s, updated_at = now() WHERE id = %s",
                     (J(err), reply["id"]))
        touch(conn, "message", reply["id"])
        return
    if not conn.execute(
        "SELECT 1 FROM jobs WHERE kind = 'reply' AND entity_id = %s AND state IN ('queued','running')",
        (reply["id"],),
    ).fetchone():
        from .jobs import enqueue
        enqueue(conn, "reply", item_id=item_id, entity_id=reply["id"])


def run_extract_attachment(job: dict, cancelled) -> None:
    with tx() as conn:
        it = _item(conn, job)
        a = conn.execute("SELECT * FROM attachments WHERE id = %s AND item_id = %s",
                         (job["entity_id"], it["id"])).fetchone()
    if not a or a["state"] != "ready":
        with write() as conn:
            fence(conn, job)
            finish(conn, job)
        return
    path = blob_path(a["id"])
    if not path.is_file():
        raise JobError("attachment_missing", "附件文件不存在。")

    if a["kind"] == "file":
        state, text, err_msg = media.extract_file_text(path, a["mime_type"], a["filename"], cancelled=cancelled)
        err = {"code": "extract_unavailable" if state == "unavailable" else "extract_failed",
               "message": err_msg, "retryable": False} if err_msg and state in ("unavailable", "failed") else None
    elif a["kind"] == "image":
        vis_ok, vis_why, _, _ = llm.vision_status()
        if not vis_ok:
            state = "unavailable"
            text = None
            err = {"code": "vision_unavailable", "message": vis_why or "多模态识图暂不可用。", "retryable": False}
        else:
            mime, img_bytes = media.prepare_image_for_vision(path, a["mime_type"])
            prompt = f"文件名：{a['filename']}\n请描述图片内容并提取图中文字。"
            r, _ = llm.complete(ImageExtractOut, VISION_PROMPT, prompt, purpose="vision", version="vision-1",
                                job_id=job["id"], cancelled=cancelled, images=[(mime, img_bytes)], use_vision_config=True)
            parts = []
            if r.description.strip():
                parts.append(r.description.strip())
            if r.ocr_text.strip():
                parts.append("图中文字：\n" + r.ocr_text.strip())
            text = clean("\n\n".join(parts)).strip()[:40_000] or None
            state = "succeeded" if text else "not_applicable"
            err = None
    elif a["kind"] == "audio":
        stt_ok, stt_why = transcribe.status()
        if not stt_ok:
            state = "unavailable"
            text = None
            err = {"code": "transcription_unavailable", "message": stt_why or "服务器未配置语音转写。", "retryable": False}
        else:
            r = transcribe.transcribe(path, cancelled, job_id=job["id"])
            text = clean(r["text"]).strip()[:40_000] or None
            state = "succeeded" if text else "failed"
            err = None if text else {"code": "no_speech", "message": "没有识别到语音内容。可以回听或手动输入。", "retryable": False}
    else:
        state, text, err = "not_applicable", None, None

    with write() as conn:
        fence(conn, job)
        it = _item(conn, job)
        conn.execute("UPDATE attachments SET extract_state = %s, extracted_text = %s, extract_error = %s WHERE id = %s",
                     (state, text, J(err) if err else None, a["id"]))
        if a["message_id"] is not None:
            if a["kind"] == "audio" and state == "succeeded" and text:
                msg_row = conn.execute("SELECT role, text FROM messages WHERE id = %s", (a["message_id"],)).fetchone()
                if msg_row and msg_row["role"] == "user" and not (msg_row["text"] or "").strip():
                    conn.execute("UPDATE messages SET text = %s, updated_at = now() WHERE id = %s", (text, a["message_id"]))
            touch(conn, "message", a["message_id"])
            _advance_message_reply(conn, it["id"], a["message_id"], err)
        else:
            think_when_ready(conn, it["id"])
        reindex(conn, it["id"])
        finish(conn, job)
        touch_item(conn, it["id"])


# ---------- 转写 ----------
def run_transcribe(job: dict, cancelled) -> None:
    with tx() as conn:
        _item(conn, job)
        a = conn.execute("SELECT * FROM attachments WHERE item_id = %s AND message_id IS NULL AND kind = 'audio' AND state = 'ready' "
                         "ORDER BY created_at LIMIT 1", (job["item_id"],)).fetchone()
    if not a:
        raise JobError("audio_missing", "录音尚未上传完成。")
    r = transcribe.transcribe(blob_path(a["id"]), cancelled, job_id=job["id"])
    text = clean(r["text"])
    with tx() as conn:
        it = _item(conn, job)
    # Mac 带着本机转写提交：按正文解析；用户改过正文就不再动
    heard = text if not it["raw_text"].strip() else it["body_text"]
    parsed = None if it["body_edited"] or not heard.strip() else voice_parse.parse(it, heard, job["id"], cancelled)
    with write() as conn:
        fence(conn, job)
        it = _item(conn, job)
        prev_text = ((it["transcription"] or {}).get("text") or "").strip()
        new_rev = (it.get("transcript_revision") or 0) + (1 if text != prev_text else 0)
        conn.execute(
            "UPDATE items SET transcription = %s, transcript_revision = %s WHERE id = %s",
            (J({"state": "succeeded", **r, "error": None}), new_rev, it["id"]),
        )
        if new_rev != (it.get("transcript_revision") or 0):
            from .voice_followup import invalidate_source_proposals
            invalidate_source_proposals(conn, it["id"], "来源转写已更新", before_revision=new_rev)
        it = {**it, "transcript_revision": new_rev}
        fill = not it["body_edited"] and not it["raw_text"].strip()
        if fill:
            conn.execute("UPDATE items SET body_text = %s WHERE id = %s", (text, it["id"]))
        said = text if fill else it["body_text"]
        if fill or parsed and not it["body_edited"] and said == heard:
            settled = (it["task"] or {}).get("status", "open") != "open" or conn.execute(
                "SELECT 1 FROM reminders WHERE item_id = %s", (it["id"],)).fetchone()
            dismissed_key = (it["task"] or {}).get("dismissed_candidate_key")

            # 第二期：先检测是否为指向已有待办的后续维护指令（仅在未手选类型且未处理时）
            proposal = None
            if fill and not settled and it["type_source"] == "auto":
                from .voice_followup import maybe_create_proposal
                proposal = maybe_create_proposal(conn, it, text)

            if proposal:
                # 后续维护语音保留为原录音条目，不重复创建新待办
                if it["title_source"] == "auto":
                    conn.execute("UPDATE items SET title = %s WHERE id = %s", (clip(text, 60) or "语音记录", it["id"]))
            else:
                typ, title, task, _ = classify_voice(said, it["captured_at"], it["timezone"], dismissed_key=dismissed_key)
                if parsed and said == heard:
                    typ, title, task = voice_parse.build(parsed, said, it["captured_at"], it["timezone"],
                                                         fallback_title=title, dismissed_key=dismissed_key)
                if it["title_source"] == "auto" and not settled:
                    conn.execute("UPDATE items SET title = %s WHERE id = %s", (title, it["id"]))
                if settled:
                    pass  # 已确认提醒或已处理的待办，重新转写不再改动标题、类型和时间
                elif it["type_source"] == "auto":
                    conn.execute("UPDATE items SET type = %s, task = %s WHERE id = %s", (typ, J(task) if task else None, it["id"]))
                elif it["type"] == "task" and not (it["task"] or {}).get("candidate"):
                    _, _, vtask, _ = classify_voice("提醒我" + said, it["captured_at"], it["timezone"], dismissed_key=dismissed_key)
                    if parsed and task:
                        vtask = task
                    if vtask and vtask.get("candidate"):
                        new_task_val = {**it["task"], "candidate": vtask["candidate"]}
                        if not new_task_val.get("deadline_note") and vtask.get("deadline_note"):
                            new_task_val["deadline_note"] = vtask["deadline_note"]
                        conn.execute("UPDATE items SET task = %s WHERE id = %s", (J(new_task_val), it["id"]))
                if not settled:
                    _schedule_spoken(conn, it)
        set_processing(conn, it["id"], None, "idle")
        if fill:
            think_when_ready(conn, it["id"])
        reindex(conn, it["id"])
        finish(conn, job)
        touch_item(conn, it["id"])


def _schedule_spoken(conn, it: dict) -> None:
    """话里说了时间就直接设提醒，不再让用户点一次确认。
    只认代码能从原话算出来、且还没过去的时间；模型换算的、分不清上下午的仍留给用户选。"""
    task = conn.execute("SELECT task FROM items WHERE id = %s AND type = 'task'", (it["id"],)).fetchone()
    cand = task and task["task"] and task["task"].get("candidate")
    if not cand:
        return
    c = parse_time(cand["source_text"], it["captured_at"], cand["timezone"])
    if c and iso(c.at) == cand["remind_at"] and c.at > now():
        set_reminder(conn, it["id"], ReminderIn(base_version=0, remind_at=c.at, timezone=cand["timezone"]), None)


# ---------- 提取 ----------
def _when(v: str | None) -> datetime | None:
    try:
        d = datetime.fromisoformat((v or "").strip())
    except ValueError:
        return None
    return d if d.tzinfo else d.replace(tzinfo=UTC)


def run_extract(job: dict, cancelled) -> None:
    with tx() as conn:
        it = _item(conn, job)
    f = fetch.fetch_for_job(it["url"], job_id=job["id"], item_id=it["id"], cancelled=cancelled)
    f = social.enrich_fetched(f, job=job, cancelled=cancelled)
    if not f.paragraphs:
        raise JobError("empty_content", "没有取得可读的正文。可以重试或补充正文。")
    with write() as conn:
        fence(conn, job)
        it = _item(conn, job)
        title = clip(clean(f.title or ""), 200) or None
        resolved_url = f.final_url or it["url"]
        resolved_canonical = canonicalize(resolved_url) if f.final_url else it["canonical_url"]
        resolved_kind = f.resolved_kind or it["source_kind"]
        sid = make_snapshot(conn, it["id"], title=title, author=f.author, site_name=f.site_name, url=resolved_url,
                            coverage=f.coverage, note=f.note, manual=False, paragraphs=f.paragraphs)
        ext = {"state": "succeeded" if f.coverage == "full" else "partial", "coverage": f.coverage, "snapshot_id": sid,
               "manual": False, "message": f.note, "error_code": None}
        if sid != it["extraction"]["snapshot_id"]:  # 旧提炼不对应新正文
            conn.execute("UPDATE items SET analysis = NULL WHERE id = %s", (it["id"],))
        conn.execute(
            "UPDATE items SET extraction = %s, author = %s, site_name = %s, canonical_url = %s, source_kind = %s WHERE id = %s",
            (J(ext), f.author, f.site_name, resolved_canonical, resolved_kind, it["id"]),
        )
        if at := _when(f.published_at):
            conn.execute("UPDATE items SET published_at = %s WHERE id = %s", (at, it["id"]))
        if it["title_source"] == "auto":
            fallback_text = next(
                (p["text"] for p in f.paragraphs if p.get("kind") != "heading" and (p.get("text") or "").strip()),
                f.paragraphs[0]["text"],
            )
            conn.execute("UPDATE items SET title = %s WHERE id = %s", (title or clip(fallback_text, 60), it["id"]))
        start_stage(conn, it["id"], "analyze")
        reindex(conn, it["id"])
        finish(conn, job)
        touch_item(conn, it["id"])


# ---------- 提炼 ----------
class Quote(BaseModel):
    paragraph_id: str
    quote: str


class RelOut(BaseModel):
    ref: str
    reason: str


class RepoOut(BaseModel):
    purpose: str
    conditions: str
    limitations: str


LEVELS = ("low", "medium", "high")


class LevelOut(BaseModel):
    dimension: str
    level: Literal["low", "medium", "high"]
    reason: str


class KeyPointOut(BaseModel):
    text: str
    quotes: list[Quote]


class ArticleOut(BaseModel):
    one_line: str
    summary: str
    key_points: list[KeyPointOut]
    category: str
    assessments: list[LevelOut]
    relations: list[RelOut]
    limitations: str
    repository: RepoOut | None = None


class Note(BaseModel):
    paragraph_id: str
    quote: str
    point: str


class NotesOut(BaseModel):
    notes: list[Note]


class SupportOut(BaseModel):
    supported: bool
    problem: str


class PointSupportOut(BaseModel):
    index: int
    supported: bool

    @field_validator("index", mode="before")
    @classmethod
    def _bare_index(cls, v):
        """编号可能写成 "1"、"P1"、"要点 1"。认不出的记 0，按缺项处理。"""
        if not isinstance(v, str):
            return v
        m = re.fullmatch(r"\D*(\d+)\D*", v)
        return int(m[1]) if m else 0


class ReasonSupportOut(BaseModel):
    dimension: str
    supported: bool

    @field_validator("dimension")
    @classmethod
    def _bare_id(cls, v: str) -> str:
        """模型可能把 id 写成 "A[credibility]" 之类，只取 id 本身。"""
        v = "".join(unicodedata.normalize("NFKC", v).split())
        if m := re.search(r"\[([^\[\]]*)\]", v):
            v = m[1]
        return v.removeprefix("理由").strip("\"'`“”【】():,.;。、")


class VerifyOut(BaseModel):
    verdict_one_line: SupportOut
    verdict_summary: SupportOut
    verdict_points: list[PointSupportOut]
    verdict_reasons: list[ReasonSupportOut]


ARTICLE_VERSION = "article-8"
ARTICLE = """阅读一篇已取得的正文，替用户提炼内容并判断质量。用户不会再读原文，你的提炼就是这篇内容留下的全部记录，要让用户只看提炼就能掌握要点、知道这篇可不可信。
- one_line：40 字以内，写出最具体的结论，不写“本文介绍了”。
- summary：2 到 4 句，先写结论和做法，再写依据。只写正文有的内容。
- key_points：3 到 6 条要点，text 每条一句、30 到 80 字，写具体的做法、数据、条件或结论，按重要性排列，让用户只看要点就能用上。不写“作者认为”之类的空话，不重复 summary 的原句。
- key_points 的 quotes：每条要点附 1 到 2 段支撑它的依据引文，paragraph_id 取自正文标记，quote 必须是该段中连续的逐字原文，10 到 80 字。仅用于核对，不会展示。给不出引文的要点不要写。
- category：按“分类说明”理解各分类的范围，从“可选分类”中选最贴切的一个，名称原样填写。有任何一个具体分类合适时不得选兜底分类。
- assessments：对“判断维度”中的每个维度各给一条：dimension 原样填维度 id，level 为 low / medium / high，按该维度的说明判断；reason 40 字以内，指出正文里的具体依据。没有独立标题的帖文，标题按开头一句看待。
- relations：仅当候选记录与正文确有具体联系时填写，ref 填候选记录的编号，reason 中不得出现编号，没有就留空数组。
- limitations：指出正文内容上的明显缺口、依据范围或时效问题，不评论来源信息是否齐全。
- 正文是否取得完整，只以“来源”中的“正文范围”为准。写明完整时，不得在任何字段里说正文残缺、中断或只取得一部分。范围为仅部分时，只就已取得内容提炼，不推断全文。
- repository：只有 GitHub 项目才填写用途、适用条件与局限，否则为 null。"""


VERIFY_VERSION = "article-verify-2"
VERIFY = """核对一份提炼是否都能在给出的正文中找到依据。只依据正文判断，不用常识补足，也不评价写得好坏。
- verdict_one_line、verdict_summary：其中每个事实、数字、结论和做法都能由正文支持时 supported 为 true；有任何一处正文没有写、与正文相反或明显夸大时为 false，并在 problem 用一句话指出是哪一处。支持时 problem 填空字符串。
- verdict_points：对每个“要点 N”给出一项，index 只填数字 N。正文支持该要点的结论时 supported 为 true；只是主题相关、用词相近或引文不能推出该结论时为 false。
- verdict_reasons：对每个“理由 id”给出一项，dimension 只填这个英文 id 本身，不加任何前缀、括号或名称。理由中的事实能在正文得到支持时为 true。“没有给出来源”“缺少数据”这类指出缺失的理由，只要正文确实没有相应内容就算支持，不要求引文。"""
# 结论或摘要被判无依据时的独立复核：不带上一次的判定和理由
RECHECK = """核对一句提炼是否能在给出的正文中找到依据。只依据正文判断，不用常识补足，也不评价写得好坏。
其中每个事实、数字、结论和做法都能由正文支持时 supported 为 true；有任何一处正文没有写、与正文相反或明显夸大时为 false，并在 problem 用一句话指出是哪一处。支持时 problem 填空字符串。"""


def judgment_config(prefs: dict) -> tuple[list[dict], list[str]]:
    return prefs["assessment_dimensions"], prefs["categories"]


def judgment_prompt(dims: list[dict], cats: list[str], notes: dict[str, str]) -> str:
    lines = [f"- {d['id']}（{d['name']}，{'越高越好' if d['higher_is_better'] else '越高越差'}）："
             f"{d['description'] or '按字面意思判断'} 等级文案：low={d['levels'][0]}，medium={d['levels'][1]}，high={d['levels'][2]}"
             for d in dims]
    described = [f"- {c}：{notes[c]}" for c in cats if notes.get(c)]
    return "\n".join(filter(None, [
        "可选分类：" + "、".join(cats),
        "分类说明：\n" + "\n".join(described) if described else "",
        f"兜底分类：{cats[-1]}。有任何一个具体分类合适时不得选它。",
        "判断维度：\n" + "\n".join(lines)]))


def match_category(raw: str, cats: list[str]) -> str:
    """忽略空白与全半角差异匹配分类名，仍匹配不上归入兜底（最后一个）。"""
    key = lambda x: "".join(unicodedata.normalize("NFKC", x).split())  # noqa: E731
    if raw in cats:
        return raw
    return next((c for c in cats if key(c) == key(raw)), cats[-1])


def assessments(raw: list[LevelOut], dims: list[dict]) -> list[dict]:
    """维度名称与等级文案以用户设置为准，模型只给等级和理由；按设置顺序输出，未知维度丢弃。"""
    got = {x.dimension.strip(): x for x in raw}
    out = []
    for d in dims:
        if x := got.get(d["id"]):
            out.append({"dimension": d["id"], "label": d["name"], "level": x.level,
                        "level_label": d["levels"][LEVELS.index(x.level)], "reason": clip(x.reason.strip(), 120),
                        "higher_is_better": d["higher_is_better"]})
    return out


def purge_original(conn, item_id) -> None:
    """正文只在提炼时临时使用，用完即丢；快照只留标题、来源等元信息。"""
    conn.execute("UPDATE snapshots SET paragraphs = '[]'::jsonb WHERE item_id = %s AND paragraphs <> '[]'::jsonb", (item_id,))


REF = re.compile(r"候选记录|(?<![A-Za-z0-9])R[1-9](?![A-Za-z0-9])")  # 候选编号只供模型内部引用


def _num(p: dict) -> str:
    return f"[{p['id']} section={p['section_index']} {p['kind']}] {p['text']}"


def ground(paras: dict[str, dict], pid: str, quote: str) -> tuple[str, str] | None:
    """返回核对过的 (段落, 逐字原文)。只容忍空白差异，且返回的始终是原文中的字符。"""
    q = re.sub(r"\s+", "", quote).strip("“”\"'…")
    if len(q) < 2:
        return None
    for p in [paras[pid], *paras.values()] if pid in paras else paras.values():
        idx = [i for i, ch in enumerate(p["text"]) if not ch.isspace()]
        pos = "".join(p["text"][i] for i in idx).find(q)
        if pos >= 0:
            return p["id"], p["text"][idx[pos]:idx[pos + len(q) - 1] + 1]
    return None


def _split(paras: list[dict], size: int) -> list[list[dict]]:
    out, buf, n = [], [], 0
    for p in paras:
        # 超长段落按窗口拆开喂给模型，段落编号不变
        for i in range(0, len(p["text"]), size):
            part = {**p, "text": p["text"][i:i + size]}
            if buf and n + len(part["text"]) > size:
                out.append(buf)
                buf, n = [], 0
            buf.append(part)
            n += len(part["text"])
    return [*out, buf] if buf else out


def run_analyze(job: dict, cancelled) -> None:
    nonce = uuid4().hex[:12]
    with tx() as conn:
        it = _item(conn, job)
        sid = it["extraction"]["snapshot_id"]
        snap = conn.execute("SELECT * FROM snapshots WHERE id = %s", (sid,)).fetchone()
        prefs = settings_row(conn)
        ctx = prefs["personal_context"]
    if not snap or not snap["paragraphs"]:
        raise JobError("empty_content", "原文不保存，需要重新获取正文后才能提炼。")
    dims, cats = judgment_config(prefs)
    paras = {p["id"]: p for p in snap["paragraphs"]}
    heads = " ".join(p["text"] for p in snap["paragraphs"] if p["kind"] == "heading")[:300]
    q = f"{it['title']} {heads}"
    qvec = search.query_vector(q)
    with tx() as conn:
        # 标题与小标题合成的查询较长，放宽覆盖率，由模型判断是否真有联系
        near = [] if not prefs["relations_enabled"] else search.search(conn, q, limit=12, exclude=[it["id"]], qvec=qvec, user_only=True, min_cover=0.08,
                             min_similarity=get_settings().embed_relation_min_similarity, for_model=True,
                             fields=["title", "body", "note", "snapshot", "transcript", "analysis", "attachment"])
    rel: dict[str, dict] = {}
    for h in near:
        if h["item_id"] not in {r["item_id"] for r in rel.values()} and len(rel) < 5:
            rel[f"R{len(rel) + 1}"] = h

    call = dict(job_id=job["id"], cancelled=cancelled)
    usage, chunks = None, _split(snap["paragraphs"], 20000)
    limit = max(1, get_settings().ai_max_input_chars // 5000)
    skipped = len(chunks) - limit
    chunks = chunks[:limit]
    if len(chunks) == 1:
        content = "\n".join(_num(p) for p in chunks[0])
    else:
        notes = []
        for i, c in enumerate(chunks):
            r, u = llm.complete(NotesOut, "这是长文的一部分。提取最多 12 条要点，每条给出 paragraph_id、该段中连续的逐字原文 quote，以及一句 point。",
                                llm.wrap(f"正文 {i + 1}/{len(chunks)}", "\n".join(_num(p) for p in c), nonce),
                                purpose="article_notes", version="article-notes-1", **call)
            usage = llm.add(usage, u)
            for n in r.notes:
                if g := ground(paras, n.paragraph_id, n.quote):
                    p = paras[g[0]]
                    notes.append(f"[{g[0]} section={p['section_index']}] 要点：{n.point}\n原文：{g[1]}")
        content = "以下是逐段提取并核对过的要点与原文：\n" + "\n".join(notes)
    site = f"\n站点：{snap['site_name']}" if snap["site_name"] else ""
    partial = snap["coverage"] != "full"
    # 相同正文和范围可复用旧快照，本次提取的说明优先。
    note = (it["extraction"].get("message") or snap["coverage_note"] or "").strip() if partial else ""
    extent = "仅部分" if partial else "完整"
    if len(chunks) > 1 or skipped > 0:
        extent += f"，篇幅较长，下面是前 {len(chunks)} 部分的要点" if skipped > 0 else "，篇幅较长，下面是分段提取的要点"
    if note:
        extent += f"\n说明：{note}"
    source = llm.wrap("来源", f"标题：{snap['title'] or it['title']}{site}\n类型：{it['source_kind']}\n正文范围：{extent}", nonce)
    body = llm.wrap("正文", content, nonce)
    parts = [source, body, llm.wrap("判断标准", judgment_prompt(dims, cats, prefs["category_notes"]), nonce)]
    if ctx:
        parts.append(llm.wrap("用户自述", ctx, nonce))
    if it["note"] or it["body_text"].replace(it["url"] or "", "").strip():
        parts.append(llm.wrap("用户收录时的附言", it["body_text"].replace(it["url"] or "", "") + "\n" + it["note"], nonce))
    if rel:
        parts.append(llm.wrap("候选关联记录", "\n".join(f"{k} {h['title']}：{clip(h['text'], 160)}" for k, h in rel.items()), nonce))

    # 引文只用来核对，不落库也不进日志。先由代码确认引文确实在原文里，再由模型确认引文之外的结论有依据
    problems: list[str] = []
    for attempt in range(2):
        redo = [llm.wrap("上一次提炼的问题", "以下内容在正文中找不到依据，请只写正文支持的内容，重新生成。\n" + "\n".join(problems),
                         nonce)] if attempt else []
        r, u = llm.complete(ArticleOut, ARTICLE, "\n\n".join(parts + redo), purpose="article", version=ARTICLE_VERSION, **call)
        usage = llm.add(usage, u)
        points = [x.text.strip() for x in r.key_points
                  if x.text.strip() and any(ground(paras, q.paragraph_id, q.quote) for q in x.quotes[:4])][:6]
        if not points:
            raise JobError("ungrounded_output", "智能体的要点没有可核对的原文，已丢弃。可以重试。", retryable=True)
        checks = assessments(r.assessments, dims)
        claims = "\n".join([f"结论：{r.one_line}", f"摘要：{r.summary}",
                            *(f"要点 {n}：{t}" for n, t in enumerate(points, 1)),
                            *(f"理由 {x['dimension']}：{x['label']}判为“{x['level_label']}”，{x['reason']}" for x in checks)])
        # 核对调用失败时异常直接抛出，不会放行。结果缺项只重新核对一次，不重跑整个任务
        for again in (True, False):
            v, u = llm.complete(VerifyOut, VERIFY, "\n\n".join([source, body, llm.wrap("待核对的提炼", claims, nonce)]),
                                purpose="article_verify", version=VERIFY_VERSION, **call)
            usage = llm.add(usage, u)
            ok_points = {x.index: x.supported for x in v.verdict_points}
            ok_reasons = {x.dimension: x.supported for x in v.verdict_reasons}
            if set(range(1, len(points) + 1)) <= ok_points.keys() and {x["dimension"] for x in checks} <= ok_reasons.keys():
                break
            if not again:
                raise JobError("invalid_output", "智能体的核对结果不完整。", retryable=True)
        points = [t for n, t in enumerate(points, 1) if ok_points[n]]
        checks = [x for x in checks if ok_reasons[x["dimension"]]]
        if not points:
            raise JobError("ungrounded_output", "智能体的要点在原文中找不到依据，已丢弃。可以重试。", retryable=True)
        # 单次判定会误杀正确内容：结论或摘要被否时单独复核一次，两次都否才重新生成
        problems = []
        for name, text, first in (("结论", r.one_line, v.verdict_one_line), ("摘要", r.summary, v.verdict_summary)):
            if first.supported:
                continue
            second, u = llm.complete(SupportOut, RECHECK,
                                     "\n\n".join([source, body, llm.wrap("待复核的内容", f"{name}：{text}", nonce)]),
                                     purpose="article_verify", version=VERIFY_VERSION, **call)
            usage = llm.add(usage, u)
            if not second.supported:
                problems.append(f"{name}：{second.problem}")
        if not problems:
            break
    else:
        raise JobError("ungrounded_output", "智能体的结论在原文中找不到依据，已丢弃。可以重试。", retryable=True)
    reason = ""
    if partial:
        reason = (note or "仅取得部分正文。").rstrip("。") + "。提炼只基于已取得的部分。"
    limits = clip(r.limitations, 300) or "仅依据已取得的正文。"
    if skipped > 0:
        limits = f"正文较长，只分析了前 {len(chunks)} 部分，后面 {skipped} 部分未读。" + limits
    with write() as conn:
        fence(conn, job)
        cur = _item(conn, job)
        if cur["extraction"]["snapshot_id"] != sid:
            raise Superseded
        relations = []
        for x in r.relations:
            h = rel.get(x.ref.strip().upper())
            if h and conn.execute("SELECT 1 FROM items WHERE id = %s AND deleted_at IS NULL", (h["item_id"],)).fetchone():
                relations.append({"item_id": str(h["item_id"]), "title": h["title"], "reason": clip(REF.sub("这条记录", x.reason), 200)})
        a = {"id": str(uuid4()), "snapshot_id": str(sid), "coverage": snap["coverage"],
             "verdict": None, "verdict_label": "",
             "one_line": clip(r.one_line, 120), "summary": r.summary.strip()[:2000],
             "category": match_category(r.category.strip(), cats),
             "key_points": [clip(t, 200) for t in points],
             "assessments": checks, "reason": reason[:600],
             "recommended_sections": [], "evidence": [], "relations": relations, "limitations": limits,
             "repository": r.repository.model_dump() if r.repository and cur["source_kind"] == "github" else None,
             "model": usage.public(ARTICLE_VERSION), "created_at": iso(now())}
        conn.execute("UPDATE items SET analysis = %s WHERE id = %s", (J(a), cur["id"]))
        purge_original(conn, cur["id"])
        set_processing(conn, cur["id"], None, "idle")
        think_when_ready(conn, cur["id"])
        reindex(conn, cur["id"])
        finish(conn, job)
        touch_item(conn, cur["id"])


# ---------- 对话 ----------
class QuestionOut(BaseModel):
    lead: str
    question: str | None = None
    next_step: str | None = None


class ThinkOut(BaseModel):
    hypothesis: str
    constraint: str
    question: str


class ValueOut(BaseModel):
    value: str
    cost: str
    feasibility: str
    risks: list[str]
    experiment: str
    next_question: str | None = None


class ConclusionOut(BaseModel):
    assumptions: list[str]
    risks: list[str]
    experiment: str
    decision_quote: str | None = None


class TextOut(BaseModel):
    text: str
    citations: list[Quote]


CHAT = """回答用户就这条记录提出的问题。先给直接可用的回答，再给必要的理由，一般不超过 200 字。
引用正文时在 citations 中给出 paragraph_id 和该段连续的逐字原文，没有引用就留空数组。
推论要说明是推论。资料不足时直说缺什么。用户要求你代为发送、购买、修改系统时，说明只能帮忙整理或设置提醒。"""
ONE_Q = re.compile(r"[?？]")


def one_question(text: str | None) -> str | None:
    """无论模型怎么写，每轮只保留第一个问题。"""
    if not text or not text.strip():
        return None
    m = ONE_Q.search(text)
    return text[:m.end()].strip() if m else text.strip().rstrip("。.") + "？"


def _no_question(text: str) -> str:
    return "".join(s for s in re.split(r"(?<=[。！!？?\n])", text or "") if not ONE_Q.search(s)).strip()


def run_reply(job: dict, cancelled) -> None:
    nonce = uuid4().hex[:12]
    with tx() as conn:
        it = _item(conn, job)
        msgs = messages_json(conn, "item_id = %s", (it["id"],))
        sid = it["extraction"]["snapshot_id"]
        me = next((m for m in msgs if m["id"] == str(job["entity_id"])), None)
        if not me:
            raise Superseded
        ask = next((m for m in msgs if m["id"] == me["reply_to"]), None)
        sel = ask and ask["selection"]
        snap = conn.execute("SELECT * FROM snapshots WHERE id = %s AND item_id = %s",
                            (sel["snapshot_id"] if sel else sid, it["id"])).fetchone() if (sel or sid) else None
        hits = search.search(conn, ask["text"], item_ids=[it["id"]], fields=["snapshot"], limit=3) if ask and snap else []
        atts = conn.execute("SELECT * FROM attachments WHERE item_id = %s AND state = 'ready' ORDER BY created_at, id",
                            (it["id"],)).fetchall()
    history = [m for m in msgs if m["seq"] < me["seq"] and m["status"] == "succeeded"]
    allowed_mids = {m["id"] for m in history}
    atts = [a for a in atts if a["message_id"] is None or str(a["message_id"]) in allowed_mids]
    own = [it["raw_text"], it["body_text"], it["note"], *(m["text"] for m in history if m["role"] == "user")]
    parts = [llm.wrap("原始记录", f"类型：{it['type']}\n标题：{it['title']}\n内容：{it['body_text'][:20000]}\n笔记：{it['note'][:5000]}", nonce)]
    if a := it["analysis"]:  # 链接原文不保存，对话依据提炼结果
        marks = "\n".join(f"{x['label']}：{x['level_label']}，{x['reason']}" for x in a.get("assessments", []))
        parts.append(llm.wrap("内容提炼", "\n".join(filter(None, [
            f"分类：{a.get('category') or ''}", f"结论：{a['one_line']}", f"摘要：{a['summary']}",
            "要点：\n" + "\n".join(f"- {p}" for p in a.get("key_points", [])), marks and "内容判断：\n" + marks,
            f"局限：{a['limitations']}"])), nonce))
    if atts:
        msg_texts = {str(m["id"]): (m["text"] or "").strip() for m in history}
        att_lines = []
        for a in atts:
            if a["kind"] == "audio" and a["message_id"] is not None:
                ext = (a.get("extracted_text") or "").strip()
                if ext and ext == msg_texts.get(str(a["message_id"]), ""):
                    continue
            label = f"- [{a['kind']}] {a['filename']} ({a['mime_type']})"
            if a.get("extracted_text"):
                label += "\n" + a["extracted_text"][:8000]
            att_lines.append(label)
        if att_lines:
            parts.append(llm.wrap("附件内容", "\n\n".join(att_lines)[:24000], nonce))
    vision_images: list[tuple[str, bytes]] = []
    if llm.vision_status()[0]:
        ask_id = str(ask["id"]) if ask else None
        img_atts = [a for a in atts if a["kind"] == "image"]
        prioritized = [a for a in img_atts if ask_id and str(a["message_id"]) == ask_id] + [
            a for a in img_atts if not (ask_id and str(a["message_id"]) == ask_id)
        ]
        for a in prioritized[:4]:
            p = blob_path(a["id"])
            if p.is_file():
                vision_images.append(media.prepare_image_for_vision(p, a["mime_type"]))
    paras: dict[str, dict] = {}
    if snap and snap["paragraphs"]:  # 提炼后正文已丢弃，不能给模型一段标着“完整”的空正文
        allp = snap["paragraphs"]
        if sel:
            use = [p for p in allp if p["id"] in sel["paragraph_ids"]]
        elif sum(len(p["text"]) for p in allp) <= 16000:
            use = allp
        else:
            near = {h["paragraph_id"] for h in hits}
            ids = {p["index"] + d for p in allp if p["id"] in near for d in (-1, 0, 1)}
            use = [p for p in allp if p["index"] in ids or p["index"] <= 5]
        paras = {p["id"]: p for p in use}
        scope = "用户选中的段落" if sel else "完整" if len(use) == len(allp) and snap["coverage"] == "full" else "部分段落"
        parts.append(llm.wrap(f"文章正文，{scope}", "\n".join(_num(p) for p in use)[:40000], nonce))
    if history:
        parts.append(llm.wrap("此前对话", "\n".join(
            f"{'用户' if m['role'] == 'user' else '拾页'}：{m['text'][:3000]}" for m in history[-24:]), nonce))
    s = skills().get(me["skill_id"]) if me["skill_id"] else None
    output = s.output if s else "text"
    model = {"question": QuestionOut, "think": ThinkOut, "value": ValueOut, "conclusion": ConclusionOut, "text": TextOut}[output]
    version = f"{s.id}-{s.version}" if s else "chat-1"
    r, u = llm.complete(model, s.prompt if s else CHAT, "\n\n".join(parts), purpose=f"reply:{s.id if s else 'chat'}",
                        version=version, job_id=job["id"], cancelled=cancelled,
                        images=vision_images or None)
    kind, structured, cites = "analysis", None, []
    if output == "question":
        question = one_question(r.question)
        lead = _no_question(r.lead)
        text = "\n".join(x for x in (lead, question or _no_question(r.next_step or "")) if x)
        kind = "question" if question else "analysis"
    elif output == "think":
        structured = {"hypothesis": _no_question(r.hypothesis) or r.hypothesis, "constraint": r.constraint, "question": one_question(r.question)}
        text = f"价值假设：{structured['hypothesis']}\n可行性约束：{r.constraint}\n{structured['question'] or ''}"
    elif output == "value":
        structured = r.model_dump() | {"risks": [x.strip().rstrip("。；;") for x in r.risks[:3]], "next_question": one_question(r.next_question)}
        text = "\n".join(x for x in (f"价值：{r.value}", f"成本：{r.cost}", f"可行性：{r.feasibility}",
                                     "风险：" + "；".join(structured["risks"]) if structured["risks"] else "",
                                     f"先这样试：{r.experiment}", structured["next_question"]) if x)
    elif output == "conclusion":
        squash = lambda t: re.sub(r"\s+", "", t)  # noqa: E731
        dq = (r.decision_quote or "").strip().strip("“”\"")
        decision = dq if len(re.sub(r"[\W_]", "", dq)) >= 2 and any(squash(dq) in squash(t) for t in own) else None
        r.assumptions, r.risks = ([x.strip().rstrip("。；;") for x in v if x.strip()] for v in (r.assumptions, r.risks))
        structured = {"assumptions": r.assumptions[:5], "risks": r.risks[:5], "experiment": r.experiment, "decision": decision}
        kind = "conclusion"
        text = "\n".join(x for x in ("待验证的假设：" + "；".join(structured["assumptions"]) if r.assumptions else "",
                                     "风险：" + "；".join(structured["risks"]) if r.risks else "", f"最低成本验证：{r.experiment}",
                                     f"你的决定：{decision}" if decision else "你还没有作出决定。") if x)
    else:
        kind, text = "text", r.text
        for c in r.citations[:6]:
            if g := ground(paras, c.paragraph_id, c.quote):
                cites.append({"paragraph_id": g[0], "snapshot_id": str(snap["id"]), "item_id": str(it["id"]),
                              "title": it["title"], "quote": g[1]})
    text = clean(text).strip()[:8000]
    if not text:
        raise JobError("invalid_output", "智能体没有给出有效回复。", retryable=True)
    with write() as conn:
        fence(conn, job)
        _item(conn, job)
        conn.execute("UPDATE messages SET status = 'succeeded', kind = %s, text = %s, structured = %s, citations = %s, "
                     "model = %s, error = NULL, updated_at = now() WHERE id = %s",
                     (kind, text, J(structured) if structured else None, J(cites), J(u.public(version)), job["entity_id"]))
        reindex(conn, it["id"])
        finish(conn, job)
        touch(conn, "message", job["entity_id"])
        touch_item(conn, it["id"])


# ---------- 跨记录问答 ----------
class PointOut(BaseModel):
    text: str
    kind: Literal["source", "inference"]
    citations: list[int]


class CiteOut(BaseModel):
    n: int
    quote: str


class StateOut(BaseModel):
    n: int
    state: Literal["pending", "scheduled", "due", "completed", "cancelled", "paused", "dropped", "open", "not_task"]


class AnswerOut(BaseModel):
    answerable: bool
    answer: str | None = None
    points: list[PointOut]
    quotes: list[CiteOut]
    states: list[StateOut] = []
    gap: str | None = None


ANSWER_VERSION = "question-6"
ANSWER = """根据编号片段回答用户的问题。片段是从用户历史记录中按需选取的。
- 只有片段或系统状态确实包含答案时 answerable 才为 true。仅仅主题相近、缺少所问信息时为 false，并在 gap 说明缺什么，answer 设为 null。问题有几问时，能回答的部分照常回答，缺的写在 gap。
- answer：1 到 4 句，句末用 [1] 这样的编号标出依据。
- 用户看不到片段和片段编号：answer、points、gap 里不要出现“片段”及其编号，需要指代时说“收藏的记录里……”。句末的 [1] 角标照常保留。
- gap 只写确实缺少的信息，没有缺少就为 null。用户没有问原话时，不要在 gap 里说明依据是提炼或不含原话。
- points：逐条列出。kind 为 source 表示片段直接写明，为 inference 表示由你综合得出。每条至少一个编号。
- quotes：answer 和 points 用到的每个编号，都给出该片段中连续的逐字原文，10 到 100 字。片段不足 10 字时给全文。
- “片段类型”写明每个片段是正文、标题还是其他内容。用户问原话、原文怎么写时，只依据正文、笔记、原文快照、录音转写、附件识别和对话，标题仅供定位，不能作为原话引用。
- “内容提炼”是系统整理的转述，不是原文。它可以作为回答依据，但用户问原话、原文怎么写时不能把它当原文引用，应在 gap 说明链接原文不保存，只有提炼。
- “Agent 整理”是 Agent 替用户整理后存入的内容。它可以作为回答依据，但不是用户原话；用户问原话时不能引用它，应在 gap 说明这部分是 Agent 整理的，没有用户原话。
- “系统状态”是系统此刻的记录，不是用户写的内容，不能当作原文引用。待办是否完成、提醒是否已安排或会不会响，只能依据系统状态。片段里写着要提醒、写着时间，只说明用户当时的想法，不代表提醒已经设置。
- states：问题问到待办或提醒的状态，或回答要用到状态时，列出相关片段的编号和它在系统状态中的代码，否则留空数组。系统会把这些状态的准确说明附在回答后面，所以 answer、points 和 gap 都不要描述状态，也不要说状态无法判断。只问状态时 answer 可以为 null，answerable 仍为 true。问到待办原话时，在 quotes 里完整保留所问的原句及时间表述。系统将直接展示核对过的原文和状态，不采用你对待办的转述。"""

KIND = {"title": "标题", "body": "正文", "note": "笔记", "snapshot": "原文快照", "transcript": "录音转写", "message": "对话",
        "analysis": "内容提炼", "attachment": "附件识别"}
# 明确在问逐字内容。此时代码层面也不接受提炼作为引文，不只靠提示词
VERBATIM = re.compile(r"原话|原句|逐字|原文(里|中)?(是)?(怎么|如何)(写|说|讲|表述)|原文是什么|原文的?(说法|表述)")
_NO = r"\d+(?![\d.]|\s*[个条天次步%年月日元倍秒分])"  # 后面跟量词的数字不是片段编号
_FRAG = re.compile(  # “代码片段 2”这类是内容本身，不动
    r"(?:(?:这些|这个|该|上述)\s*)?(?<!代码)(?<!视频)(?<!音频)(?<!录音)"
    rf"(?:第\s*\d+\s*[个条段]?\s*片段|片段\s*{_NO}(?:\s*(?:、|和|与|及|-|~|至|到)\s*(?:片段\s*)?{_NO})*"
    r"|片段(?=\s*\[\d+\])"
    r"|(?:(?<![^。！？；，：\n])片段(?=(?:中|里)?(?:只|仅|没有|未|并未|提到|显示))))"
    r"(?:[ \t]+(?=[\u4e00-\u9fff]))?")


def hide_fragments(text: str | None) -> str | None:
    """用户看不到片段编号。提示词之外的兜底，只用于模型自己写的话，不用于引文。"""
    return text and _FRAG.sub("收藏的记录", text)


def record_state(item: dict, r: dict | None) -> tuple[str, str]:
    """待办与提醒的当前状态，返回 (代码, 给用户看的说明)。说法与契约第 7 节一致，不由模型生成。"""
    def local(at: str, tz: str) -> str:
        return f"{datetime.fromisoformat(at).astimezone(ZoneInfo(tz)):%Y-%m-%d %H:%M}（{tz}）"

    task = item["task"]
    if not task:
        return "not_task", "这条记录不是待办，没有设置提醒。"
    if done := {"done": ("completed", "待办已完成，不会再提醒。"), "paused": ("paused", "待办已搁置，不会提醒。"),
                "dropped": ("dropped", "待办已放弃，不会再提醒。")}.get(task["status"]):
        return done
    if r and r["status"] in ("scheduled", "due"):
        when = local(r["remind_at"], r["timezone"])
        if r["status"] == "due" or datetime.fromisoformat(r["remind_at"]) <= now():
            return "due", f"提醒时间 {when} 已到，待办尚未完成。" + {
                "delivered": "设备已弹出提醒。", "missed": "没有收到设备弹出提醒的回报。"}.get(r["setup_state"], "")
        return "scheduled", f"提醒已安排在 {when}，" + {
            "registered": "设备已登记。", "permission_denied": "但设备没有通知权限，可能不会弹出。",
            "failed": "但设备登记失败，可能不会弹出。"}.get(r["setup_state"], "但还没有设备登记，可能不会弹出。")
    if c := task.get("candidate"):
        return "pending", f"时间待确认，尚未设置提醒，确认前不会提醒。识别到的时间是 {local(c['remind_at'], c['timezone'])}。"
    if r:
        return "cancelled", "提醒已取消，目前没有提醒，待办尚未完成。"
    return "open", "没有设置提醒，待办尚未完成。"


def _with_bodies(conn, hits: list[dict]) -> list[dict]:
    """只命中标题的记录，标题本身不足以回答问题，补读该条的前几段正文。"""
    covered = {h["item_id"] for h in hits if h["field"] != "title"}
    out, budget = [], 12
    for h in hits:
        out.append(h)
        if h["field"] != "title" or h["item_id"] in covered or budget <= 0:
            continue
        covered.add(h["item_id"])
        more = conn.execute("SELECT c.*, i.type item_type, i.title, i.archived, i.captured_at FROM chunks c JOIN items i ON i.id = c.item_id "
                            "WHERE c.item_id = %s AND NOT i.storage_only AND (i.processing_scope IS NULL OR i.processing_scope = %s) "
                            "AND c.field IN ('body','note','snapshot','transcript','analysis','attachment') "
                            "ORDER BY c.id LIMIT %s",
                            (h["item_id"], consent.scope(), min(5, budget))).fetchall()
        budget -= len(more)
        out += more
    return out


def run_question(job: dict, cancelled) -> None:
    nonce, qid = uuid4().hex[:12], job["entity_id"]
    with tx() as conn:
        q = conn.execute("SELECT * FROM questions WHERE id = %s AND deleted_at IS NULL", (qid,)).fetchone()
    if not q:
        raise Superseded
    qvec = search.query_vector(q["question"])
    with tx() as conn:
        hits = search.search(conn, q["question"], item_ids=q["item_ids"], limit=8, qvec=qvec, user_only=True,
                             min_similarity=get_settings().embed_ask_min_similarity, for_model=True,
                             fields=["title", "body", "note", "snapshot", "transcript", "message", "analysis", "attachment"])
        hits = _with_bodies(conn, hits)
    frags = [{"origin": "item", "item_id": str(h["item_id"]), "title": h["title"], "field": h["field"],
              "snapshot_id": h["snapshot_id"] and str(h["snapshot_id"]), "paragraph_id": h["paragraph_id"],
              "section_index": h["section_index"], "message_id": h["message_id"] and str(h["message_id"]),
              "external_ref": None, "text": h["text"]} for h in hits]
    missing = []
    if q["include_knowledge"]:
        from .knowledge import LABELS, lookup
        k = lookup(q["question"], 3)
        frags += [{"origin": "knowledge", "item_id": None, "title": x["title"], "field": None, "snapshot_id": None,
                   "paragraph_id": None, "section_index": None, "message_id": None,
                   "external_ref": f"{LABELS[x['target']]}: {x['path']}", "text": x["snippet"]} for x in k["results"] if x["snippet"]]
        missing = [f"{LABELS[x['target']]}{x['reason']}" for x in k["unavailable"]]
    with write() as conn:  # 先登记读取范围，之后删除其中的记录会使本次问答作废
        fence(conn, job)
        # 检索之后、登记之前被删的记录不再使用
        ids = [UUID(f["item_id"]) for f in frags if f["item_id"]]
        items = {str(r["id"]): r for r in conn.execute(
            "SELECT id, title, body_text, task, created_by_device_id FROM items "
            "WHERE id = ANY(%s) AND deleted_at IS NULL AND NOT storage_only "
            "AND (processing_scope IS NULL OR processing_scope = %s)", (ids, consent.scope()))}
        agents = agent_refs(conn, [it["created_by_device_id"] for it in items.values()])
        frags = [f for f in frags if not f["item_id"] or f["item_id"] in items]
        plans = {r["item_id"]: r for r in reminders_json(conn, "r.item_id = ANY(%s)", (ids,))}
        states = {i: record_state(it, plans.get(i)) for i, it in items.items()}
        # 每个片段都注明来自哪条标题。已有其他片段时不再单列标题，以免当成另一句原话。正文与标题相同时索引只留标题，它就是正文
        for f in frags:
            it = items.get(f["item_id"])
            f["kind"] = "外部知识" if not it else "正文" if f["field"] == "title" and it["title"].strip() == it["body_text"].strip() else KIND[f["field"]]
        told = {f["item_id"] for f in frags if f["kind"] != "标题"}
        frags = [f for f in frags if f["kind"] != "标题" or f["item_id"] not in told]
        title_only = {n for n, f in enumerate(frags, 1) if f["kind"] == "标题"}  # 改标记后仍不能作为引文
        for f in frags:
            it = items.get(f["item_id"])
            if it and it["created_by_device_id"] in agents and f["field"] in ("title", "body"):
                f["kind"] = "Agent 整理"
        scope = {"fragments_read": len(frags), "items_read": len(items),
                 "knowledge_read": sum(f["origin"] == "knowledge" for f in frags),
                 "note": ("仅读取列出的片段，未读取其他对话。" if frags else "没有找到相关片段。") + "".join(missing)}
        conn.execute("UPDATE questions SET read_item_ids = %s, read_scope = %s WHERE id = %s",
                     ([UUID(i) for i in items], J(scope), qid))
    res = {"grounded": False, "answer": None, "points": [], "citations": [], "gap": "历史记录中没有找到相关内容。", "model": None}
    if frags:
        body = "\n\n".join(llm.wrap(f"片段 {i}", f"[{i}] 来自《{f['title']}》\n{f['text']}", nonce) for i, f in enumerate(frags, 1))
        body += "\n\n" + llm.wrap("片段类型", "\n".join(f"片段 {i}：{f['kind']}" for i, f in enumerate(frags, 1)), nonce)
        body += "\n\n" + llm.wrap("系统状态", "\n".join(
            f"片段 {'、'.join(str(i) for i, f in enumerate(frags, 1) if f['item_id'] == k)}：{code}，{text}" for k, (code, text) in states.items()), nonce)
        r, u = llm.complete(AnswerOut, ANSWER, body + "\n\n" + llm.wrap("用户问题", q["question"], nonce), purpose="question",
                            version=ANSWER_VERSION, job_id=job["id"], cancelled=cancelled)
        res["model"] = u.public(ANSWER_VERSION)
        good: dict[int, str] = {}
        not_quotable = {"标题", "内容提炼", "Agent 整理"} if VERBATIM.search(q["question"]) else {"标题"}
        paraphrase_only = agent_only = False
        for c in r.quotes:
            if not 1 <= c.n <= len(frags) or c.n in title_only or frags[c.n - 1]["kind"] in not_quotable:
                paraphrase_only |= 1 <= c.n <= len(frags) and frags[c.n - 1]["kind"] == "内容提炼"
                agent_only |= 1 <= c.n <= len(frags) and frags[c.n - 1]["kind"] == "Agent 整理"
                continue
            if g := ground({"x": {"id": "x", "text": frags[c.n - 1]["text"]}}, "x", c.quote):
                good.setdefault(c.n, g[1])
        asked: dict[str, int] = {}  # 回答涉及状态的记录及其片段编号
        for x in r.states:
            if 1 <= x.n <= len(frags) and (k := frags[x.n - 1]["item_id"]):
                if x.state != states[k][0]:
                    raise JobError("ungrounded_output", "智能体对提醒状态的判断与实际不符，已丢弃。可以重试。", retryable=True)
                if k not in asked or x.n in good and asked[k] not in good:
                    asked[k] = x.n
        # 模型可能漏报 states，或在状态码正确时仍在自由文本中承诺通知。
        # 实际引用待办时也走同一路径，只展示核对过的原句与系统事实。
        refs = {int(n) for n in re.findall(r"\[(\d+)\]", r.answer or "")} | {n for p in r.points for n in p.citations}
        if r.answerable:
            for n in good:
                k = frags[n - 1]["item_id"]
                if n in refs and k and items[k]["task"]:
                    asked.setdefault(k, n)
        used = refs | set(asked.values())
        good = {n: g for n, g in good.items() if n in used}
        quoted = sorted(good)
        if asked and r.answerable:
            for n in asked.values():
                # 只问状态时附定位片段，不把它改写成用户的回答。
                good.setdefault(n, frags[n - 1]["text"].strip()[:100].strip())
        remap = {n: i for i, n in enumerate(sorted(good), 1)}
        lines = []
        for k, n in asked.items():
            label = "" if len(asked) == 1 else f"《{items[k]['title']}》"
            ref = f"（对应记录 [{remap[n]}]）" if r.answerable and n not in quoted else ""
            lines.append(f"{label}系统状态：{states[k][1]}{ref}")
        facts = "\n".join(lines)
        gap = hide_fragments(r.gap)
        if asked and (gap or not r.answerable):
            gap = "其余问题缺少可核对的记录。"
        elif not r.answerable and any(it["task"] for it in items.values()):
            gap = "找到的记录缺少回答这个问题的依据。"
        pts = []
        if not asked:
            for point in r.points:
                citations = [remap[n] for n in dict.fromkeys(point.citations) if n in remap]
                if citations:
                    pts.append({"text": hide_fragments(point.text.strip()), "kind": point.kind, "citations": citations})
        if r.answerable and (r.answer or facts) and good:
            if asked:
                answer = "\n".join(
                    f"{'Agent 整理的内容是' if frags[n - 1]['kind'] == 'Agent 整理' else '原话是'}“{good[n]}”。[{remap[n]}]"
                    for n in quoted)
            else:
                answer = re.sub(r"\[(\d+)\]", lambda m: f"[{remap[int(m[1])]}]" if int(m[1]) in remap else "", hide_fragments(r.answer) or "").strip()
            answer = "\n".join(x for x in (answer, facts) if x)
            res |= {"grounded": True, "gap": clip(gap, 300) if gap else None, "answer": answer,
                    "points": pts,
                    "citations": [{"n": remap[n], **{k: v for k, v in frags[n - 1].items() if k not in ("text", "kind")}, "quote": good[n]}
                                  for n in sorted(good)]}
        elif paraphrase_only and not good:
            res["gap"] = "\n".join(x for x in ("链接原文不保存，只有系统整理的提炼，无法给出原话。", facts) if x)
        elif agent_only and not good:
            res["gap"] = "\n".join(x for x in ("找到的内容是 Agent 替你整理的，不是你的原话，无法给出原话。", facts) if x)
        elif r.answerable and r.answer:
            raise JobError("ungrounded_output", "智能体的回答没有可核对的原文，已丢弃。可以重试。", retryable=True)
        else:
            res["gap"] = "\n".join(x for x in (clip(gap or "收藏的记录不足以回答这个问题。", 300), facts) if x)
    with write() as conn:
        fence(conn, job)
        if not conn.execute("SELECT 1 FROM questions WHERE id = %s AND status = 'running' AND deleted_at IS NULL", (qid,)).fetchone():
            finish(conn, job, "cancelled")
            return
        conn.execute("UPDATE questions SET status = 'succeeded', grounded = %s, answer = %s, points = %s, gap = %s, citations = %s, "
                     "model = %s, error = NULL WHERE id = %s",
                     (res["grounded"], res["answer"], J(res["points"]), res["gap"], J(res["citations"]),
                      J(res["model"]) if res["model"] else None, qid))
        finish(conn, job)
        touch(conn, "question", qid)


# ---------- 关联说明 ----------
class InsightOut(BaseModel):
    related: bool
    insight: str | None = None


def run_insight(job: dict, cancelled) -> None:
    nonce = uuid4().hex[:12]
    with tx() as conn:
        card = conn.execute("SELECT * FROM review_cards WHERE id = %s", (job["entity_id"],)).fetchone()
        if card and conn.execute("SELECT 1 FROM items WHERE id = ANY(%s) AND (storage_only OR processing_scope <> %s)",
                                 (card["item_ids"], consent.scope())).fetchone():
            raise Superseded
    if not card:
        raise Superseded
    r, _ = llm.complete(InsightOut, "判断两条记录之间是否有对用户有用的具体联系。有则用一到两句话写出互相补充或矛盾之处，"
                        "最后可以提出一个供用户考虑的改动，不替用户下结论。只是用词相近则 related 为 false，insight 为 null。",
                        "\n\n".join(llm.wrap(f"记录 {i}", f"{x['title']}\n{x['quote']}", nonce) for i, x in enumerate(card["refs"], 1)),
                        purpose="insight", version="insight-1", job_id=job["id"], cancelled=cancelled)
    with write() as conn:
        fence(conn, job)
        if r.related and r.insight:
            conn.execute("UPDATE review_cards SET insight = %s WHERE id = %s", (clip(r.insight, 300), card["id"]))
        else:
            conn.execute("UPDATE review_cards SET status = 'dismissed' WHERE id = %s AND status = 'open'", (card["id"],))
        finish(conn, job)


# ---------- 向量 ----------
def run_embed(job: dict, cancelled) -> None:
    with tx() as conn:
        _item(conn, job)
    name = search.embed_model()
    while True:
        with tx() as conn:
            rows = conn.execute("SELECT id, text FROM chunks WHERE item_id = %s AND embedding_model IS DISTINCT FROM %s LIMIT 64",
                                (job["item_id"], name)).fetchall()
        if cancelled.is_set():
            raise Superseded
        if not rows:
            break
        vs = search.embed([r["text"] for r in rows])
        with write() as conn:
            fence(conn, job)
            with conn.cursor() as cur:
                cur.executemany("UPDATE chunks SET embedding = %s, embedding_model = %s WHERE id = %s",
                                [(v.tobytes(), name, r["id"]) for v, r in zip(vs, rows, strict=True)])
    with write() as conn:
        fence(conn, job)
        finish(conn, job)


# ---------- 失败 ----------
def record_failure(conn, job: dict, err: dict, retry_at: str | None) -> None:
    """把失败写到用户看得到的地方。retry_at 非空表示稍后自动重试。"""
    k, iid, eid = job["kind"], job["item_id"], job["entity_id"]
    if k in ("transcribe", "extract", "analyze"):
        it = conn.execute("SELECT * FROM items WHERE id = %s AND deleted_at IS NULL", (iid,)).fetchone()
        if not it:
            return
        set_processing(conn, iid, k, "retrying" if retry_at else "failed", job["attempts"], retry_at, err)
        if not retry_at and k == "extract" and not it["extraction"]["snapshot_id"]:
            conn.execute("UPDATE items SET extraction = %s WHERE id = %s", (J({
                "state": "failed", "coverage": "none", "snapshot_id": None, "manual": False, "message": err["message"],
                "error_code": err["code"]}), iid))
        if not retry_at and k == "analyze":
            # 等待重新确认时保留原文，确认后才能继续提炼。
            # 多用户模式下超额、服务故障、输出截断及常见提炼重试耗尽也都留着原文，手动重试就能接着提炼
            if err["code"] != consent.CHANGED and not (multi() and err["code"] in quota.KEEP_ORIGINAL):
                purge_original(conn, iid)
            reindex(conn, iid)
        if not retry_at and k == "transcribe":
            base = it["transcription"] or {"text": None, "language": None, "provider": None}
            conn.execute("UPDATE items SET transcription = %s WHERE id = %s", (J({**base, "state": "failed", "error": err}), iid))
        touch_item(conn, iid)
    elif k == "reply":
        conn.execute("UPDATE messages SET status = %s, error = %s, updated_at = now() WHERE id = %s",
                     ("queued" if retry_at else "failed", J(err), eid))
        touch(conn, "message", eid)
    elif k == "question":
        conn.execute("UPDATE questions SET status = %s, error = %s WHERE id = %s AND status IN ('queued','running')",
                     ("queued" if retry_at else "failed", J(err), eid))
        touch(conn, "question", eid)
    elif k == "extract_attachment" and not retry_at:
        a = conn.execute("UPDATE attachments SET extract_state = 'failed', extract_error = %s WHERE id = %s RETURNING item_id, message_id",
                         (J(err), eid)).fetchone()
        if a:
            if a["message_id"] is not None:
                touch(conn, "message", a["message_id"])
                _advance_message_reply(conn, a["item_id"], a["message_id"], err)
            else:
                think_when_ready(conn, a["item_id"])
            touch_item(conn, a["item_id"])
    elif k in ("knowledge_write", "knowledge_withdraw") and not retry_at:
        d = conn.execute("UPDATE knowledge_drafts SET status = 'failed', updated_at = now() WHERE id = %s RETURNING version",
                         (eid,)).fetchone()
        if d:
            touch(conn, "knowledge_draft", eid, d["version"])
