"""中文时间表达与待办识别。只给建议，不产生任何调度。"""
import re
from dataclasses import dataclass
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo

NUM = {"零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9}
N = r"(?:\d{1,2}|[零〇一二两三四五六七八九十]{1,3})"
WEEK = {"一": 0, "二": 1, "三": 2, "四": 3, "五": 4, "六": 5, "日": 6, "天": 6, "末": 5}
DAYS = {"今天": 0, "今日": 0, "今晚": 0, "今早": 0, "明天": 1, "明日": 1, "明早": 1, "明晚": 1, "后天": 2, "大后天": 3}
PERIOD = {"凌晨": 6, "早上": 9, "早晨": 9, "上午": 9, "中午": 12, "下午": 15, "傍晚": 18, "晚上": 20, "夜里": 21}

REL = re.compile(rf"(半|{N})\s*个?(半)?\s*(分钟|小时|钟头|天|周|星期)(?:之)?后")
DATE = re.compile(
    rf"(?P<rel>大后天|后天|明天|明日|明早|明晚|今天|今日|今晚|今早)"
    rf"|(?P<week>(?:下下|下|这|本)?(?:个)?(?:周|星期|礼拜))(?P<wd>[一二三四五六日天末])"
    rf"|(?:(?P<year>\d{{4}})\s*[年/-])?\s*(?P<month>{N})\s*[月/-]\s*(?P<day>{N})\s*[日号]?"
    rf"|(?P<dom>{N})\s*[号日](?!常|志|记|用|程)")
CLOCK = re.compile(
    rf"(?P<period>凌晨|早上|早晨|上午|中午|下午|傍晚|晚上|夜里)?\s*"
    rf"(?:(?P<h>{N})\s*(?:点钟?|时(?!候|间|常))\s*(?:(?P<half>半)|(?P<quarter>[一三])刻|(?P<m>{N})\s*分?)?"
    rf"|(?P<hh>\d{{1,2}})[:：](?P<mm>\d{{2}}))"
    rf"|(?P<only>凌晨|早上|早晨|上午|中午|下午|傍晚|晚上|夜里)")


@dataclass
class Candidate:
    at: datetime
    source_text: str
    explanation: str


def num(s: str) -> int:
    if s.isdigit():
        return int(s)
    if "十" in s:
        a, _, b = s.partition("十")
        return (NUM[a] if a else 1) * 10 + (NUM[b] if b else 0)
    return NUM[s] if len(s) == 1 else int("".join(str(NUM[c]) for c in s))


def parse_time(text: str, base: datetime, tz: str) -> Candidate | None:
    """以 base 为“现在”解析首个时间表达。解析不出合理的未来时间时返回 None。"""
    zone = ZoneInfo(tz)
    local = base.astimezone(zone)
    try:
        found = _parse(text, local)
    except (ValueError, KeyError, OverflowError):
        return None
    if not found:
        return None
    at, src, exact = found
    if at <= local:
        return None
    day = f"{at.month} 月 {at.day} 日 {at:%H:%M}"
    if at.year != local.year:
        day = f"{at.year} 年 {day}"
    tail = "请确认。" if exact else "没有写明具体钟点，请确认。"
    return Candidate(at, src, f"“{src}”按 {day} 理解，{tail}")


def _parse(text: str, local: datetime):
    if m := REL.search(text):
        n = 0.5 if m.group(1) == "半" else num(m.group(1))
        n += 0.5 if m.group(2) else 0
        unit = m.group(3)
        delta = {"分钟": timedelta(minutes=n), "小时": timedelta(hours=n), "钟头": timedelta(hours=n),
                 "天": timedelta(days=n), "周": timedelta(weeks=n), "星期": timedelta(weeks=n)}[unit]
        at = (local.astimezone(ZoneInfo("UTC")) + delta).astimezone(local.tzinfo).replace(second=0, microsecond=0)
        if unit in ("天", "周", "星期"):
            at, clock, exact = _clock(text[m.end():], local + delta, None)
            return at, text[m.start():m.end() + clock], exact
        return at, m.group(0), True

    d = DATE.search(text)
    start, day, hint, explicit = None, local, None, False
    if d:
        start, explicit = d.start(), True
        if rel := d.group("rel"):
            day = local + timedelta(days=DAYS[rel])
            hint = "晚上" if "晚" in rel else "早上" if "早" in rel else None
        elif d.group("week"):
            wd, prefix = WEEK[d.group("wd")], d.group("week")
            weeks = 2 if prefix.startswith("下下") else 1 if prefix.startswith("下") else 0
            monday = local - timedelta(days=local.weekday())
            day = monday + timedelta(days=wd, weeks=weeks)
            if weeks == 0 and day.date() < local.date():
                day += timedelta(weeks=1)
        elif d.group("month"):
            y = int(d.group("year") or local.year)
            day = local.replace(year=y, month=num(d.group("month")), day=num(d.group("day")))
            if not d.group("year") and day.date() < local.date():
                day = day.replace(year=y + 1)
        else:
            day = local.replace(day=1)
            dom = num(d.group("dom"))
            if dom < local.day:
                day = (day + timedelta(days=32)).replace(day=1)
            day = day.replace(day=dom)
        rest, offset = text[d.end():], d.end()
    else:
        rest, offset = text, 0
    at, used, exact = _clock(rest, day, hint, anywhere=not explicit)
    if used == 0 and not explicit:
        return None
    if not explicit:
        m = CLOCK.search(text)
        start, offset, used = m.start(), m.start(), m.end() - m.start()
        if at <= local:
            at += timedelta(days=1)
    return at, text[start:offset + used].strip(), exact


def _clock(rest: str, day: datetime, hint: str | None, anywhere: bool = False):
    m = CLOCK.search(rest) if anywhere else re.match(r"[\s的，,]*", rest) and CLOCK.match(
        rest, re.match(r"[\s的，,]*", rest).end())
    hour, minute, used, exact = PERIOD.get(hint, 9), 0, 0, False
    if m:
        used = m.end()
        period = m.group("period") or m.group("only") or hint
        if m.group("only"):
            hour = PERIOD[period]
        else:
            exact = True
            hour = num(m.group("h") or m.group("hh"))
            minute = (30 if m.group("half") else int(m.group("mm")) if m.group("mm")
                      else {"一": 15, "三": 45}[m.group("quarter")] if m.group("quarter")
                      else num(m.group("m")) if m.group("m") else 0)
            if period in ("下午", "傍晚", "晚上", "夜里") and hour < 12:
                hour += 12
            elif period == "中午" and hour < 10:
                hour += 12
            elif period in ("晚上", "夜里") and hour == 12:
                hour = 24
            if hour == 24:
                hour, day = 0, day + timedelta(days=1)
    return day.replace(hour=hour, minute=minute, second=0, microsecond=0), used, exact


REMIND = re.compile(r"提醒|记得|别忘|不要忘|待办|\btodo\b|务必|截止", re.I)
VERBS = re.compile(r"^(?:请|要|得|需要|去|先|把.{1,20}(?:发给|发|交给|交|寄给|寄|还给)|整理|核对|联系|回复|提交|预约|购买|买|准备|"
                   r"检查|确认|跟进|打电话|安排|通知|汇报|参加|开会|付款|缴|报销|修改|更新)")
IDEA = re.compile(r"能不能|可不可以|要不要|是不是|如果|想到|也许|或许|为什么|怎么|[?？]")


def looks_like_task(text: str, has_time: bool) -> bool:
    t = text.strip()
    if REMIND.search(t):
        return True
    if IDEA.search(t):
        return False
    return len(t) <= 120 and (bool(VERBS.search(t)) or (has_time and bool(re.search(VERBS.pattern[1:], t))))


def task_title(text: str, source_text: str | None) -> str:
    t = text.strip().splitlines()[0] if text.strip() else ""
    if source_text:
        t = t.replace(source_text, "", 1)
    t = re.sub(r"^[\s，,。的]*(?:请|帮我)?(?:提醒我?|记得|别忘了?|不要忘了?)[\s，,：:]*", "", t)
    t = re.sub(r"[\s，,]*(?:提醒我|记得提醒我?)[\s，,]*", "", t)
    return t.strip(" ，,。.；;") or text.strip()
