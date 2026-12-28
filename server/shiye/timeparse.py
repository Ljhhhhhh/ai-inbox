"""中文时间表达与待办识别。只给建议，不产生任何调度。"""
import re
from dataclasses import dataclass, field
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

DEADLINE_PAT = re.compile(
    rf"(?:(?:大后天|后天|明天|明日|今天|今日|(?:下下|下|这|本)?(?:个)?(?:周|星期|礼拜)[一二三四五六日天末]"
    rf"|(?:\d{{4}}\s*[年/-])?{N}\s*[月/-]\s*{N}\s*[日号]?|{N}\s*[号日](?!常|志|记|用|程))"
    rf"(?:早上|早晨|上午|中午|下午|傍晚|晚上|夜里)?(?:\d{{1,2}}|[一二两三四五六七八九十]+)?点?半?(?:之前|以前|前|截止))")
EVENT_UNANCHORED = re.compile(r"提前\s*(?:半|\d{1,2}|[一二两三四五六七八九十]{1,2})\s*个?(?:分钟|小时|钟头)")
PERIOD_WORDS = re.compile(r"(凌晨|早上|早晨|上午|中午|下午|傍晚|晚上|夜里|明早|明晚|今早|今晚)")

# 否定提醒词（必须先于正向提醒词检查）
NEGATED_REMIND = re.compile(
    r"(?:不用|不需要|不必|别|不要|先别|先不|暂停|取消)\s*(?:再)?(?:给我|帮我)?提醒")
# 正向防漏提醒（如“别忘了”“不要忘”）
POSITIVE_DONT_FORGET = re.compile(r"(?:别忘|不要忘|别落下|别漏了|记得)")
# 明确排除：转述 / 假设 / 疑问 / 已完成 / 意图不明
HEARSAY = re.compile(r"(?:他说|她说|他们说|她们说|据说|听说|别人说|同事说|朋友说|小[王李张陈赵周吴郑黄林何]说.{0,6}(?:他|她|去|要|会|已经))")
HYPOTHETICAL = re.compile(r"(?:如果|要是|假如|万一|哪怕)")
QUESTION = re.compile(r"(?:要不要|能不能|可不可以|是不是|有没有|改过.{0,4}吗|什么时候|几点|[?？])")
ALREADY_DONE = re.compile(r"(?:已经.{0,12}(?:完|过|好|交|发|办|打|付|弄)了|昨天.{0,8}(?:完|过|好|交|发|办|打|付)|(?:发|交|做|办|搞|弄|打)完(?:了|啦)|搞定了)")
VAGUE_DROP = re.compile(r"^\s*(?:算了|算了吧|罢了|没啥|没事了)\s*[。！!？?]*\s*$")
SELF_CORRECTION = re.compile(r"(?:[，,、]?\s*(?:不对|哦不是|不是|说错了|重说|改成应该是|应该是)\s*[，,、]?\s*)")

# 承诺/明确本人行动
REMIND = re.compile(r"提醒|记得|别忘|不要忘|待办|\btodo\b|务必|截止", re.I)
SELF_ACTION = re.compile(
    r"(?:回头|待会|稍后|抽空|晚点|明天|后天|下周|这周|本周|周一|周二|周三|周四|周五|周六|周日|今天)?\s*"
    r"(?:我答应|我得|我要|我需要|得给|要给|记得|别忘|不要忘|提醒我|把.{1,24}(?:发给|发|交给|交|寄给|寄|还给|转给|报给|改)|"
    r"整理|核对|联系|回复|提交|预约|购买|买菜|买|准备|检查|确认|跟进|打个?电话|安排|通知|汇报|参加|开会|付款|缴|报销|修改|更新)")
VERBS = re.compile(
    r"^(?:请|要|得|需要|去|先|回头|待会|稍后|抽空|晚点|我得|我要|我需要|我答应|把.{1,24}(?:发给|发|交给|交|寄给|寄|还给|转给|报给)|"
    r"整理|核对|联系|回复|提交|预约|购买|买|准备|检查|确认|跟进|打个?电话|安排|通知|汇报|参加|开会|付款|缴|报销|修改|更新)")
IDEA = re.compile(r"能不能|可不可以|要不要|是不是|如果|想到|也许|或许|为什么|怎么|[?？]")

ACTION_VERB_ANY = re.compile(
    r"(?:买菜|买|打电话|联系|发给|发|交给|交|寄给|寄|核对|整理|提交|回复|预约|准备|检查|确认|跟进|汇报|开会|付款|缴|报销|取|拿|送|写|改|修)")
# 连续步骤连接词（同一件事的不同步骤，不拆成多件事）
SERIAL_STEP = re.compile(r"发给|交给|寄给|然后|顺便|再用|并用|用.+版")

# 口语说法只用于录音：打字的随手记大多是想法，不能按这么宽的规则认
SPOKEN_FILLER = re.compile(r"^(?:嗯|呃|那个|然后|对了|还有|另外)[\s，,、]*")
SPOKEN_WHEN = re.compile(r"^(?:回头|待会儿?|等会儿?|一会儿?|稍后|抽空|有空|晚点|月底前?|周末|下周|这周|本周|之前|以前|前|[\s，,、的])+")
SPOKEN_MUST = re.compile(r"^(?:我们?)?(?:还)?(?:要|得|需要|记得|帮我|麻烦|请)+")
SPOKEN_ACTIONS = (r"(?:同步|部署|上线|发布|升级|备份|迁移|清理|修复|修|改|写|做|弄|搞|处理|办|测|配|装|跑|发(?!现|生|展|明|觉)|"
                  r"交(?!流|通|互|易|际)|取(?!消|得)|拿|送|寄|还(?!是|有|要)|订|续费|关|删|换|填|打个?电话|去(?!年)|"
                  r"给.{1,10}?(?:打个?电话|发|回))")
SPOKEN_NOTE = re.compile(r"(?:帮我记|记一下|记着)(?!.{0,6}(?:想法|灵感|感受))")
SPOKEN_BA = re.compile(rf"^把(?!握).{{1,30}}?{SPOKEN_ACTIONS}")
SPOKEN_MEET = re.compile(r"^(?:和|跟|找|约).{1,12}?(?:对一下|对一对|对齐|对接|过一下|碰一下|聊一下|聊聊|沟通|确认|讨论|开会)")
SPOKEN_ASK = re.compile(r"^让.{1,20}?帮我")


@dataclass
class Candidate:
    at: datetime
    source_text: str
    explanation: str
    exact: bool = True


@dataclass
class VoiceAnalysis:
    is_task: bool
    title: str
    candidate: Candidate | None = None
    deadline_note: str | None = None
    event_note: str | None = None
    multiple_count: int = 0
    ambiguous_times: list[str] = field(default_factory=list)
    ambiguous_source: str | None = None
    negated_reminder: bool = False
    is_followup_hint: bool = False


def num(s: str) -> int:
    if s.isdigit():
        return int(s)
    if "十" in s:
        a, _, b = s.partition("十")
        return (NUM[a] if a else 1) * 10 + (NUM[b] if b else 0)
    return NUM[s] if len(s) == 1 else int("".join(str(NUM[c]) for c in s))


def _apply_self_correction(text: str) -> str:
    """处理口头自纠，如“明天，不对，后天九点提醒我”。"""
    if not SELF_CORRECTION.search(text):
        return text
    parts = SELF_CORRECTION.split(text)
    if len(parts) < 2:
        return text
    right = parts[-1].strip()
    left = parts[0].strip()
    # 如果修正片段本身包含时间或日期，只替换左边最后的时间表达
    if DATE.search(right) or CLOCK.search(right) or REL.search(right):
        # 去掉左边尾部被否定的时间表达，拼上右边
        m_left_date = list(DATE.finditer(left))
        m_left_clock = list(CLOCK.finditer(left))
        cut = len(left)
        if m_left_date and (not m_left_clock or m_left_date[-1].end() >= m_left_clock[-1].start()):
            cut = m_left_date[-1].start()
        elif m_left_clock:
            cut = m_left_clock[-1].start()
        prefix = left[:cut].rstrip(" ，,、")
        return f"{prefix} {right}".strip() if prefix else right
    return right or text


def parse_time(text: str, base: datetime, tz: str) -> Candidate | None:
    """以 base 为“现在”解析首个时间表达。解析不出合理的未来时间时返回 None。"""
    zone = ZoneInfo(tz)
    local = base.astimezone(zone)
    if NEGATED_REMIND.search(text) and not re.search(r"(?:提醒我|提醒一下).*(?:[^不]提醒)", text):
        return None
    try:
        found = _parse(_apply_self_correction(text), local)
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
    return Candidate(at, src, f"“{src}”按 {day} 理解，{tail}", exact=exact)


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


def _has_ambiguous_hour(text: str) -> tuple[str | None, list[str]]:
    """检查是否有不带上下午/早晚的模糊钟点，如“三点”“3点提醒我”。"""
    # 先跳过前面的日期表达式，避免“周四三点”被误识别为“四三点”
    d = DATE.search(text)
    rest = text[d.end():] if d else text
    m = CLOCK.search(rest)
    if not m or m.group("only") or m.group("period"):
        return None, []
    h_raw = m.group("h") or m.group("hh")
    if not h_raw:
        return None, []
    # 如果前面紧跟“明早/明晚/今早/今晚”等已含时段词，不视为歧义
    prefix_check = (d.group(0) if d else "") + rest[:m.start()]
    if PERIOD_WORDS.search(prefix_check[-4:]):
        return None, []
    hour = num(h_raw)
    if 1 <= hour <= 11:
        minute = 30 if m.group("half") else (int(m.group("mm")) if m.group("mm") else (num(m.group("m")) if m.group("m") else 0))
        return m.group(0).strip(), [f"{hour:02d}:{minute:02d}", f"{hour + 12:02d}:{minute:02d}"]
    return None, []


def _count_independent_actions(text: str) -> int:
    """识别是否包含 2 个及以上互相独立的行动分句（如“明早买菜，晚上给妈妈打电话”）。"""
    clauses = [c.strip() for c in re.split(r"[，,；;。\n]+", text) if c.strip()]
    if len(clauses) < 2:
        return 1
    action_clauses = []
    for c in clauses:
        # 跳过纯提醒指令、纯限定词补充、纯截止修饰
        if re.fullmatch(r"(?:用|带|按|附|含).{1,12}", c):
            continue
        if re.search(r"^(?:周|星期|礼拜|明|今|后|下)?[^\n]{0,12}(?:提醒我?|记得提醒|别忘)$", c):
            continue
        if re.search(r"提醒我?", c) and not re.sub(r"提醒我?", "", c).strip():
            continue
        has_time = bool(DATE.search(c) or CLOCK.search(c) or REL.search(c))
        has_verb = bool(ACTION_VERB_ANY.search(c))
        if has_verb and (has_time or len(action_clauses) >= 1):
            action_clauses.append(c)
    if len(action_clauses) >= 2:
        # 如果每句都有各自的时间词，几乎肯定是两件独立的事
        timed = sum(1 for c in action_clauses if DATE.search(c) or CLOCK.search(c) or REL.search(c))
        if timed >= 2:
            return len(action_clauses)
        # 检查是否是连续步骤（如“整理报价单发给小陈”）
        if not SERIAL_STEP.search(" ".join(action_clauses)):
            return len(action_clauses)
    return 1


def _spoken_task(t: str) -> bool:
    """“明天把服务器同步好”这类不带“提醒”的口语交代。"""
    if SPOKEN_NOTE.search(t):
        return True
    rest, timed, must = SPOKEN_FILLER.sub("", t), False, False
    while True:  # 剥掉开头的时间和“要/得”，看剩下的是不是一个动作
        if m := DATE.match(rest) or CLOCK.match(rest) or SPOKEN_WHEN.match(rest):
            timed = True
        elif m := SPOKEN_MUST.match(rest):
            must = True
        if not m:
            break
        rest = rest[m.end():]
    if SPOKEN_BA.match(rest):
        return not rest.rstrip(" 。.！!").endswith("了")
    if SPOKEN_ASK.match(rest):
        return True
    return (timed or must) and bool(SPOKEN_MEET.match(rest) or re.match(SPOKEN_ACTIONS, rest))


def looks_like_task(text: str, has_time: bool, *, spoken: bool = False) -> bool:
    t = text.strip()
    if not t or VAGUE_DROP.match(t):
        return False
    # 否定提醒词（如“不用提醒我了”）不是新建待办
    if NEGATED_REMIND.search(t) and not POSITIVE_DONT_FORGET.search(t):
        return False
    # 已完成表达（如“昨天已经交过了”“已经发完了”）不是新建待办
    if ALREADY_DONE.search(t) and not POSITIVE_DONT_FORGET.search(t) and not re.search(r"提醒我", t):
        return False
    # 转述/假设/疑问（如“如果周五有空，要不要联系物业？”、“小王说明天他去交费”）
    if HEARSAY.search(t) or HYPOTHETICAL.search(t) or IDEA.search(t) or QUESTION.search(t):
        return False
    if POSITIVE_DONT_FORGET.search(t):
        return True
    if REMIND.search(t):
        return True
    if spoken and len(t) <= 120 and _spoken_task(t):
        return True
    return len(t) <= 120 and (bool(VERBS.search(t)) or bool(SELF_ACTION.search(t)) or (has_time and bool(re.search(VERBS.pattern[1:], t))))


def _extract_voice_title(text: str, reminder_src: str | None, deadline_src: str | None) -> str:
    """从口语原话抽取简洁的行动+对象+关键限定词标题，不虚构信息。"""
    t = text.strip()
    # 捕获尾部限定词如“，用含税版”
    qualifier = ""
    qm = re.search(r"[，,]\s*(?:用|带|按|附)([^，,。；;]{1,12})[。；;]?$", t)
    if qm:
        qualifier = qm.group(1).strip()
        t = t[:qm.start()].strip()

    # 去掉时间表达与提醒指令
    for pat in (reminder_src, deadline_src):
        if pat:
            t = t.replace(pat, "")
    t = re.sub(r"[，,；;。]*\s*(?:给我|帮我)?提醒我?(?:一下)?\s*[，,；;。]*", "，", t)
    # 去掉口语开头引导词（“我答应小陈……”只去掉到人名，不吞掉后续动词“把……”）
    t = re.sub(r"^我答应[\u4e00-\u9fa5A-Za-z0-9]{1,4}?(?=周|星期|礼拜|明|今|后|下|把|去|给|在|，|,|、|\s)", "", t)
    t = re.sub(r"^(?:回头|待会|稍后|抽空|晚点|麻烦|请|帮我记(?:一下|着)?|帮我|记一下|记得|别忘了?|不要忘了?)[\s，,：:]*", "", t)
    # 如果包含“我答应小陈……发给他”，将“发给他”还原为“发给小陈”
    person_m = re.search(r"我答应([\u4e00-\u9fa5A-Za-z0-9]{1,4}?)(?=周|星期|礼拜|明|今|后|下|把|去|给|在|，|,|、|\s)", text)
    if person_m:
        person = person_m.group(1)
        t = re.sub(r"(发给|交给|寄给|转给|还给|报给)(?:他|她)", rf"\1{person}", t)
    t = re.sub(r"^[\s，,；;。的]*", "", t)
    t = re.sub(r"[\s，,；;。]+", " ", t).strip(" ，,。.；;")

    # 如果有“用含税版”限定词，合进“把…报价单”里
    if qualifier:
        bm = re.search(r"^(把)(.{1,12}?)((?:发给|交给|寄给|转给|还给|报给).+)$", t)
        if bm and qualifier not in t:
            t = f"{bm.group(1)}{qualifier}{bm.group(2)}{bm.group(3)}"
        elif qualifier not in t:
            t = f"{t}（{qualifier}）"
    return t or text.strip().splitlines()[0]


def task_title(text: str, source_text: str | None) -> str:
    t = text.strip().splitlines()[0] if text.strip() else ""
    if source_text:
        t = t.replace(source_text, "", 1)
    t = re.sub(r"^[\s，,。的]*(?:请|帮我)?(?:提醒我?|记得|别忘了?|不要忘了?)[\s，,：:]*", "", t)
    t = re.sub(r"[\s，,]*(?:提醒我|记得提醒我?)[\s，,]*", "", t)
    return t.strip(" ，,。.；;") or text.strip()


def analyze_voice(text: str, base: datetime, tz: str) -> VoiceAnalysis:
    """语音转写专用单事项分析：区分时间角色、多事项、歧义钟点、否定与自纠。"""
    raw = text.strip()
    if not raw or VAGUE_DROP.match(raw):
        return VoiceAnalysis(is_task=False, title=raw)

    # 1. 否定提醒词（如“不用提醒我了”）
    if NEGATED_REMIND.search(raw) and not POSITIVE_DONT_FORGET.search(raw):
        return VoiceAnalysis(is_task=False, title=raw, negated_reminder=True)

    # 2. 已完成、转述、假设、疑问
    if ALREADY_DONE.search(raw) and not POSITIVE_DONT_FORGET.search(raw) and not re.search(r"提醒我", raw):
        return VoiceAnalysis(is_task=False, title=raw, is_followup_hint=True)
    if HEARSAY.search(raw) or HYPOTHETICAL.search(raw) or QUESTION.search(raw) or IDEA.search(raw):
        return VoiceAnalysis(is_task=False, title=raw)

    corrected = _apply_self_correction(raw)

    # 3. 检查是否有多件独立事项（如“明早买菜，晚上给妈妈打电话”）
    multi_count = _count_independent_actions(corrected)
    if multi_count >= 2:
        return VoiceAnalysis(
            is_task=False,
            title=raw[:60],
            candidate=None,
            multiple_count=multi_count,
        )

    # 4. 分离时间角色：deadline（截止要求）、reminder（提醒意图）、event（发生时间）
    deadline_note = None
    event_note = None
    rem_clause = None
    if dm := DEADLINE_PAT.search(corrected):
        deadline_note = dm.group(0).strip(" ，,。")

    clauses = [c.strip() for c in re.split(r"[，,；;。\n]+", corrected) if c.strip()]
    for c in clauses:
        if re.search(r"提醒|记得|别忘|不要忘", c):
            rem_clause = c
            break

    # 5. 检查无法定位基准的相对时间（如“提前半小时”）
    unanchored = bool(EVENT_UNANCHORED.search(corrected)) and not (DATE.search(corrected) or CLOCK.search(corrected))

    candidate: Candidate | None = None
    ambiguous_src: str | None = None
    ambiguous_times: list[str] = []

    if rem_clause and not unanchored:
        amb_src, amb_opts = _has_ambiguous_hour(rem_clause)
        if amb_opts:
            ambiguous_src = amb_src
            ambiguous_times = amb_opts
        else:
            candidate = parse_time(rem_clause, base, tz)
    elif not rem_clause and not deadline_note and not unanchored:
        # 没有明确提醒意图时：检查是否是单纯日程（如“周五开会”）
        if re.search(r"开会|会议|拜访|出差|面试|检查|聚餐", corrected):
            if DATE.search(corrected) or CLOCK.search(corrected):
                event_note = corrected
        # 其他情况下，如果原话没有提醒意图，只生成无时间待办，不自动猜测提醒

    # 6. 判断是否明确行动
    is_task = looks_like_task(corrected, candidate is not None, spoken=True)
    if not is_task:
        return VoiceAnalysis(is_task=False, title=raw[:60], deadline_note=deadline_note, event_note=event_note)

    title = _extract_voice_title(corrected, candidate.source_text if candidate else None, deadline_note)
    return VoiceAnalysis(
        is_task=True,
        title=title[:60],
        candidate=candidate,
        deadline_note=deadline_note,
        event_note=event_note,
        ambiguous_times=ambiguous_times,
        ambiguous_source=ambiguous_src,
    )
