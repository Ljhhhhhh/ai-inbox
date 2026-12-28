"""用模型把录音转写整理成待办字段。模型只给建议，时间由代码核对；不可用时返回 None，沿用规则。"""
import logging
from zoneinfo import ZoneInfo

from pydantic import BaseModel

from . import consent, llm
from .db import tx
from .items import candidate_key
from .jobs import Superseded
from .timeparse import NEGATED_REMIND, POSITIVE_DONT_FORGET, _has_ambiguous_hour, parse_time
from .util import clean, clip, iso

log = logging.getLogger(__name__)

SYSTEM = """把一段语音转写整理成个人待办信息。只根据原话，不补充原话没有的人名、事项或时间。
- is_task：说话人自己要做、要跟进或交代别人去做的事为 true。想法、感想、提问、假设、转述别人的安排、已经做完的事为 false。
- title：动作加对象的简短标题，去掉口头语和时间词。
- item_count：彼此独立的事项数量。同一件事的连续步骤算 1。
- time_quote：打算做这件事或要求提醒的时间，逐字摘录原话里表示时间的那一段。只说了哪一天（如“明天”“后天”）没说钟点，也要摘录。完全没提时间才留空。截止要求不算。
- remind_at：time_quote 按录音时刻换算的 ISO 8601 时间，带时区偏移；time_quote 为空时留空。
- deadline_quote：“周五前交”这类截止要求，逐字摘录；没有就留空。"""


class VoiceOut(BaseModel):
    is_task: bool
    title: str
    item_count: int
    time_quote: str
    remind_at: str
    deadline_quote: str


def parse(it: dict, text: str, job_id, cancelled) -> VoiceOut | None:
    with tx() as conn:
        if consent.held(conn, "analyze", it["id"]):
            return None
    if not llm.status()[0]:
        return None
    local = it["captured_at"].astimezone(ZoneInfo(it["timezone"]))
    user = f"录音时刻：{local.isoformat(timespec='minutes')}，星期{'一二三四五六日'[local.weekday()]}\\n" \
        + llm.wrap("语音转写", text, "voice")
    try:
        out, _ = llm.complete(VoiceOut, SYSTEM, user, purpose="voice_parse", version="voice-parse-1",
                              job_id=job_id, cancelled=cancelled, timeout=30)
    except Superseded:
        raise
    except Exception as e:  # 模型慢、坏或额度用完都不能让转写失败
        log.warning("voice parse fell back to rules type=%s", type(e).__name__)
        return None
    return out


def build(out: VoiceOut, text: str, at, tz: str, *, fallback_title: str, dismissed_key: str | None) -> tuple[str, str, dict | None]:
    """把模型结果核对成 (类型, 标题, task)，形状与 classify_voice 一致。"""
    title = clip(clean(out.title), 60) or fallback_title
    if not out.is_task or out.item_count >= 2:
        return "idea", title, None
    task = {"status": "open", "completed_at": None, "candidate": None, "deadline_note": None,
            "dismissed_candidate_key": dismissed_key, "ambiguous_source": None, "ambiguous_times": [], "multiple_count": 0}
    deadline = out.deadline_quote.strip()
    if deadline and deadline in text:
        task["deadline_note"] = clip(deadline, 60)
    quote = out.time_quote.strip()
    refused = NEGATED_REMIND.search(text) and not POSITIVE_DONT_FORGET.search(text)
    if not quote or quote not in text or refused:  # 原话里找不到的时间一律不要
        return "task", title, task
    source, options = _has_ambiguous_hour(quote)
    if options:  # “三点”分不清上下午，让用户选
        return "task", title, task | {"ambiguous_source": source, "ambiguous_times": options}
    if c := parse_time(quote, at, tz):  # 代码算得出的以代码为准
        when, why = c.at, c.explanation
    else:
        when = _model_time(out.remind_at, tz)
        if not when or when <= at:
            return "task", title, task
        local = when.astimezone(ZoneInfo(tz))
        why = f"“{quote}”按 {local.month} 月 {local.day} 日 {local:%H:%M} 理解，请确认。"
    remind = iso(when)
    # 用户拒绝过同一段话的建议，换个时间也不再提
    if not (dismissed_key or "").startswith(candidate_key(text, None)):
        task["candidate"] = {"remind_at": remind, "timezone": tz, "source_text": quote,
                             "needs_confirmation": True, "explanation": why}
    return "task", title, task


def _model_time(value: str, tz: str):
    from datetime import datetime

    try:
        d = datetime.fromisoformat(value.strip())
    except ValueError:
        return None
    return d if d.tzinfo else d.replace(tzinfo=ZoneInfo(tz))
