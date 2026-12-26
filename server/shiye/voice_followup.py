"""第二期语音后续维护：意图识别、跨记录匹配、建议生成与原子事务应用。"""
import re
from datetime import datetime
from uuid import UUID

from . import items as item_ops
from . import models as m
from .db import J
from .errors import ApiError, invalid_state, not_found
from .store import item_json, reindex, touch_item
from .timeparse import QUESTION, VAGUE_DROP, parse_time
from .util import clean, iso, now, plain

# 明确排除：否定维护操作（必须先于改期/完成/暂停/放弃等正向词检查）
RE_NEGATED_ACTION = re.compile(
    r"(?:不要|不用|不必|别|先别|先不|不准备|不打算)\s*(?:再)?(?:改到|改成|改至|推迟到|延到|延期到|挪到|换到|改期|"
    r"标为完成|完成|搁置|暂停|放弃|取消|重开|继续做|附上|补充)")
# 后续动作正则（顺序重要：否定与取消提醒先于完成/暂停/放弃，重开先于其他）
RE_REOPEN = re.compile(r"(?:继续做|重新打开|接着做|恢复(?:这个|这条|刚才)?(?:待办|任务|事))")
RE_CANCEL_REMIND = re.compile(
    r"(?:不用|不需要|不必|别|不要|取消)\s*(?:再)?(?:给我|帮我)?提醒(?:了|啦)?")
RE_RESCHEDULE = re.compile(r"(?:改到|改成|推迟到|延到|延期到|挪到|换到|改至)")
RE_DROP = re.compile(
    r"(?:放弃(?:这个|这条|那件|这件)?(?:待办|任务|事|吧|了)?|取消(?:这个|这条|那件|这件)(?:待办|任务|事)|"
    r"(?:这件事|这个待办|这个任务)不做了|不再做了)")
RE_COMPLETE = re.compile(
    r"(?:已经.{0,16}(?:发完|交完|做完|办完|搞定|弄好|打完|付完|完成)了?"
    r"|(?:发|交|做|办|搞|弄|打|付)完(?:了|啦)|搞定了|完成了)")
RE_PAUSE = re.compile(r"(?:先搁置|先放一放|先暂停|暂停(?:这个|一下)?|缓一缓)")
RE_APPEND = re.compile(r"(?:再附上|补充(?:一下|说明)?|加上|顺便加上|还要附上|备注一下)")

# 仅凭代词指代时禁止跨记录猜测
VAGUE_REF = re.compile(r"^\s*(?:那个|这个|刚才那个|上次那个|那件事|这件事)\s*(?:改|推迟|延|换|取消|完成|搁置|暂停|继续)")

STOP_WORDS = {
    "提醒", "我", "一下", "改到", "改成", "推迟到", "挪到", "换到", "已经", "完成", "发完", "交完", "做完",
    "那个", "这个", "那份", "这份", "把", "给", "的", "了", "吗", "啊", "吧", "再", "附上", "补充", "不用",
    "不需要", "取消", "先", "搁置", "暂停", "继续", "做", "上午", "下午", "晚上", "早上", "明天", "后天",
    "今天", "周一", "周二", "周三", "周四", "周五", "周六", "周日", "星期", "点", "分", "半", "是", "用",
    "都", "还", "要", "去", "在", "和", "跟", "到",
}

PROP_COLS = (
    "id, source_item_id, source_revision, action_index, revision, action, status, target_item_id, candidate_targets, "
    "excerpt, before_state, after_state, target_version, reminder_version, needs_time_input, reason, "
    "applied_operation_id, resolved_at, resolved_by_device_id, created_at, updated_at"
)


def detect_followup_intent(text: str, base: datetime, tz: str) -> dict | None:
    """识别是否为指向已有待办的维护指令。模糊/疑问/算了/否定动作一律返回 None。"""
    raw = text.strip()
    if not raw or VAGUE_DROP.match(raw) or QUESTION.search(raw):
        return None

    # 取消提醒必须在 RE_NEGATED_ACTION 之前（因为“不用提醒了”是明确的取消提醒动作）
    if RE_CANCEL_REMIND.search(raw):
        return {"action": "cancel_reminder", "time_candidate": None, "note_text": None, "excerpt": raw}
    # 否定改期/完成/放弃/暂停等（如“小陈的报价单不要改到明天上午十点”）不产生维护建议
    if RE_NEGATED_ACTION.search(raw):
        return None
    if RE_REOPEN.search(raw):
        return {"action": "reopen", "time_candidate": None, "note_text": None, "excerpt": raw}
    if RE_RESCHEDULE.search(raw):
        # 仅取改期关键词后的时间表达，避免“周一那个改周四”抓错日期
        m_resched = RE_RESCHEDULE.search(raw)
        tail = raw[m_resched.end():]
        cand = parse_time(tail, base, tz) or parse_time(raw, base, tz)
        return {"action": "reschedule", "time_candidate": cand, "note_text": None, "excerpt": raw}
    if RE_DROP.search(raw):
        return {"action": "drop", "time_candidate": None, "note_text": None, "excerpt": raw}
    if RE_PAUSE.search(raw):
        return {"action": "pause", "time_candidate": None, "note_text": None, "excerpt": raw}
    if RE_APPEND.search(raw):
        m_app = RE_APPEND.search(raw)
        note_text = raw[m_app.start():].strip(" ，,。")
        return {"action": "append_note", "time_candidate": None, "note_text": note_text, "excerpt": raw}
    if RE_COMPLETE.search(raw):
        return {"action": "complete", "time_candidate": None, "note_text": None, "excerpt": raw}
    return None


def _keywords(text: str) -> set[str]:
    tokens: set[str] = set()
    # 英文/数字词
    for w in re.findall(r"[A-Za-z0-9]{2,}", text):
        if w.lower() not in STOP_WORDS:
            tokens.add(w.lower())
    # 中文片段提取 2-3 字 gram，跳过常见停用词
    for chunk in re.findall(r"[\u4e00-\u9fa5]{2,}", text):
        cleaned = chunk
        for sw in sorted(STOP_WORDS, key=len, reverse=True):
            cleaned = cleaned.replace(sw, " ")
        for seg in cleaned.split():
            if len(seg) >= 2:
                if len(seg) <= 4:
                    tokens.add(seg)
                for i in range(len(seg) - 1):
                    bg = seg[i:i + 2]
                    if bg not in STOP_WORDS:
                        tokens.add(bg)
    return tokens


def _score_target(utterance_kw: set[str], utterance: str, target: dict) -> float:
    title = target["title"] or ""
    body = target["body_text"] or ""
    title_kw = _keywords(title)
    body_kw = _keywords(body)
    if not utterance_kw:
        return 0.0
    score = 0.0
    for kw in utterance_kw:
        if kw in title:
            score += 3.0 if len(kw) >= 2 else 1.0
        elif kw in body:
            score += 1.0
    # 共同关键词比例加成
    if title_kw:
        overlap = len(utterance_kw & title_kw)
        score += (overlap / len(title_kw)) * 2.0
    if body_kw and score > 0:
        score += min(len(utterance_kw & body_kw) * 0.3, 1.5)
    # 标题中明确人名（如“小陈”）若出现在原话里，显著加分
    for name in re.findall(r"小[\u4e00-\u9fa5]|老[\u4e00-\u9fa5]|阿[\u4e00-\u9fa5]", title):
        if name in utterance:
            score += 2.5
    return score


def _target_summary(row: dict, rem: dict | None, score: float) -> dict:
    return plain({
        "item_id": row["id"],
        "title": row["title"],
        "version": row["version"],
        "reminder_version": rem["version"] if rem else 0,
        "reminder_at": rem["remind_at"] if rem and rem["status"] in ("scheduled", "due") else None,
        "status": (row["task"] or {}).get("status", "open"),
        "reason": f"相关度 {score:.1f}",
    })


def _snapshot_states(target: dict, rem: dict | None, action: str, time_cand, note_text: str | None) -> tuple[dict, dict, bool]:
    task = target["task"] or {"status": "open", "candidate": None}
    active_rem = rem if rem and rem["status"] in ("scheduled", "due") else None
    cand = task.get("candidate")
    before = {
        "status": task.get("status", "open"),
        "remind_at": iso(active_rem["remind_at"]) if active_rem else (cand["remind_at"] if cand else None),
        "timezone": active_rem["timezone"] if active_rem else (cand["timezone"] if cand else target["timezone"]),
        "reminder_state": "scheduled" if active_rem else ("proposed" if cand else "unscheduled"),
        "reminder_version": rem["version"] if rem else 0,
        "item_version": target["version"],
        "deadline_note": task.get("deadline_note"),
    }
    needs_time = False
    after: dict = {
        "status": before["status"],
        "remind_at": before["remind_at"],
        "timezone": before["timezone"],
        "note_text": None,
        "is_new_reminder": False,
    }
    if action in ("reschedule", "confirm_reminder"):
        if time_cand:
            after["remind_at"] = iso(time_cand.at)
            after["timezone"] = target["timezone"]
            after["is_new_reminder"] = active_rem is None
            if time_cand.at <= now():
                needs_time = True
        else:
            needs_time = True
            after["remind_at"] = None
    elif action == "cancel_reminder":
        after["remind_at"] = None
    elif action == "complete":
        after["status"] = "done"
        after["remind_at"] = None
    elif action == "pause":
        after["status"] = "paused"
        after["remind_at"] = None
    elif action == "drop":
        after["status"] = "dropped"
        after["remind_at"] = None
    elif action == "reopen":
        after["status"] = "open"
        after["remind_at"] = None  # 重开不恢复旧提醒
    elif action == "append_note":
        after["note_text"] = note_text
    return before, after, needs_time


def _effective_action(raw_action: str, rem: dict | None) -> str:
    if raw_action == "reschedule" and (not rem or rem["status"] not in ("scheduled", "due")):
        return "confirm_reminder"
    return raw_action


def proposals_json(conn, where: str, args: tuple) -> list[dict]:
    rows = conn.execute(f"SELECT {PROP_COLS} FROM voice_proposals WHERE {where} ORDER BY created_at DESC", args).fetchall()
    return [plain(r) for r in rows]


def proposal_json(conn, proposal_id) -> dict:
    rows = proposals_json(conn, "id = %s", (proposal_id,))
    if not rows:
        raise not_found("语音变更建议")
    return rows[0]


def maybe_create_proposal(conn, source_item: dict, text: str) -> dict | None:
    """在转写完成后检测后续意图并创建唯一的变更建议（如适用）。"""
    intent = detect_followup_intent(text, source_item["captured_at"], source_item["timezone"])
    if not intent:
        return None
    raw_action = intent["action"]
    context_id = source_item.get("capture_context_item_id")

    # 已有同源同修订同序号记录则幂等返回，不覆写已拒绝/已应用记录
    rev = source_item.get("transcript_revision", 0)
    existing = conn.execute(
        f"SELECT {PROP_COLS} FROM voice_proposals WHERE source_item_id = %s AND source_revision = %s AND action_index = 0",
        (source_item["id"], rev),
    ).fetchone()
    if existing:
        return plain(existing)

    # 加载候选目标待办（不含来源录音自身；已完成仅在重开时参与匹配）
    statuses = ("open", "paused", "done") if raw_action == "reopen" else ("open", "paused")
    rows = conn.execute(
        "SELECT * FROM items WHERE type = 'task' AND deleted_at IS NULL AND id <> %s",
        (source_item["id"],),
    ).fetchall()
    eligible = [r for r in rows if (r["task"] or {}).get("status", "open") in statuses]
    rem_by_item = {}
    if eligible:
        for rm in conn.execute("SELECT * FROM reminders WHERE item_id = ANY(%s)", ([r["id"] for r in eligible],)):
            rem_by_item[rm["item_id"]] = rm

    # 1. 明确上下文优先（从待办详情发起），但若原话明显指向别的待办则不硬绑
    chosen_target = None
    candidates: list[dict] = []
    kw = _keywords(text)
    scored = []
    for r in eligible:
        s = _score_target(kw, text, r)
        if s >= 2.0:
            scored.append((s, r))
    scored.sort(key=lambda x: (-x[0], -x[1]["updated_at"].timestamp()))

    if context_id:
        ctx = next((r for r in eligible if r["id"] == context_id), None)
        if ctx:
            ctx_score = _score_target(kw, text, ctx)
            best_other = next(((s, r) for s, r in scored if r["id"] != context_id), None)
            if not best_other or ctx_score >= 2.0 or best_other[0] < 3.5:
                chosen_target = ctx
    # 2. 如果没有上下文（或原话明确指向别的事项），按匹配度处理；禁止对“那个改明天”跨记录猜测
    if not chosen_target:
        if not VAGUE_REF.match(text):
            if len(scored) == 1:
                chosen_target = scored[0][1]
            elif len(scored) > 1:
                top_score = scored[0][0]
                second_score = scored[1][0]
                if top_score >= second_score * 1.6 and top_score >= 4.0:
                    chosen_target = scored[0][1]
                else:
                    candidates = [_target_summary(r, rem_by_item.get(r["id"]), s) for s, r in scored[:5]]

    if chosen_target:
        rem = rem_by_item.get(chosen_target["id"])
        action = _effective_action(raw_action, rem)
        before, after, needs_time = _snapshot_states(
            chosen_target, rem, action, intent["time_candidate"], intent["note_text"]
        )
        row = conn.execute(
            f"""INSERT INTO voice_proposals (
                  source_item_id, source_revision, action_index, revision, action, status, target_item_id,
                  candidate_targets, excerpt, before_state, after_state, target_version, reminder_version,
                  needs_time_input, reason
                ) VALUES (%s,%s,0,1,%s,'pending',%s,%s,%s,%s,%s,%s,%s,%s,%s)
                ON CONFLICT (source_item_id, source_revision, action_index) DO NOTHING
                RETURNING {PROP_COLS}""",
            (
                source_item["id"], rev, action, chosen_target["id"], J([]), clean(intent["excerpt"]),
                J(before), J(after), chosen_target["version"], rem["version"] if rem else 0,
                needs_time, None,
            ),
        ).fetchone()
    else:
        reason = (
            f"找到 {len(candidates)} 件相关待办，请先选择目标。"
            if candidates
            else "没有找到匹配待办，可手动选择。"
        )
        row = conn.execute(
            f"""INSERT INTO voice_proposals (
                  source_item_id, source_revision, action_index, revision, action, status, target_item_id,
                  candidate_targets, excerpt, before_state, after_state, target_version, reminder_version,
                  needs_time_input, reason
                ) VALUES (%s,%s,0,1,%s,'pending',NULL,%s,%s,NULL,%s,NULL,NULL,%s,%s)
                ON CONFLICT (source_item_id, source_revision, action_index) DO NOTHING
                RETURNING {PROP_COLS}""",
            (
                source_item["id"], rev, raw_action, J(candidates), clean(intent["excerpt"]),
                J({
                    "remind_at": iso(intent["time_candidate"].at) if intent["time_candidate"] else None,
                    "note_text": intent["note_text"],
                    "status": "done" if raw_action == "complete" else "paused" if raw_action == "pause" else "dropped" if raw_action == "drop" else "open" if raw_action == "reopen" else None,
                }),
                raw_action == "reschedule" and intent["time_candidate"] is None,
                reason,
            ),
        ).fetchone()
    return plain(row) if row else None


def select_target(conn, proposal_id: UUID, target_item_id: UUID, expected_proposal_revision: int | None = None) -> dict:
    p = conn.execute("SELECT * FROM voice_proposals WHERE id = %s FOR UPDATE", (proposal_id,)).fetchone()
    if not p:
        raise not_found("语音变更建议")
    if p["status"] != "pending":
        raise invalid_state("这条变更建议已处理。")
    if expected_proposal_revision is not None and p["revision"] != expected_proposal_revision:
        raise ApiError(
            409, "version_conflict", "另一台设备刚修改了这条建议，请重新核对。",
            {"fields": ["proposal"], "conflict_ids": [], "proposal": proposal_json(conn, proposal_id)},
        )
    source = item_ops.get_item(conn, p["source_item_id"])
    target = item_ops.get_item(conn, target_item_id)
    if target["type"] != "task":
        raise invalid_state("目标记录不是待办事项。")
    rem = conn.execute("SELECT * FROM reminders WHERE item_id = %s", (target_item_id,)).fetchone()
    intent = detect_followup_intent(p["excerpt"] or source["body_text"], source["captured_at"], source["timezone"])
    raw_action = p["action"] if p["action"] != "select_target" else (intent["action"] if intent else "append_note")
    action = _effective_action(raw_action, rem)
    time_cand = intent["time_candidate"] if intent else None
    note_text = intent["note_text"] if intent else (p["after_state"] or {}).get("note_text")
    before, after, needs_time = _snapshot_states(target, rem, action, time_cand, note_text)
    conn.execute(
        """UPDATE voice_proposals SET action = %s, target_item_id = %s, before_state = %s, after_state = %s,
             target_version = %s, reminder_version = %s, needs_time_input = %s, revision = revision + 1,
             reason = NULL, updated_at = now()
           WHERE id = %s""",
        (action, target_item_id, J(before), J(after), target["version"], rem["version"] if rem else 0,
         needs_time, proposal_id),
    )
    touch_item(conn, p["source_item_id"])
    return proposal_json(conn, proposal_id)


def apply_proposal(conn, proposal_id: UUID, body: m.VoiceProposalApplyIn, device_id, op_id) -> dict:
    p = conn.execute("SELECT * FROM voice_proposals WHERE id = %s FOR UPDATE", (proposal_id,)).fetchone()
    if not p:
        raise not_found("语音变更建议")
    # 幂等重放：已应用直接返回当前结果
    if p["status"] == "applied":
        target = item_json(conn, p["target_item_id"]) if p["target_item_id"] else None
        return {"proposal": proposal_json(conn, proposal_id), "target": target}
    if p["status"] in ("rejected", "invalidated"):
        raise invalid_state("这条变更建议已拒绝或已失效。")
    if not p["target_item_id"]:
        raise invalid_state("请先选择要修改的目标待办。")

    # 校验来源未删除、未被手改/清空、且转写修订未漂移
    try:
        source = item_ops.get_item(conn, p["source_item_id"])
    except ApiError as e:
        if e.status == 410:
            conn.execute("UPDATE voice_proposals SET status = 'invalidated', revision = revision + 1, reason = '来源录音已删除', updated_at = now() WHERE id = %s",
                         (proposal_id,))
            raise invalid_state("来源录音已删除，建议已失效。") from None
        raise
    if source.get("body_edited") or not (source.get("body_text") or "").strip():
        conn.execute("UPDATE voice_proposals SET status = 'invalidated', revision = revision + 1, reason = '来源正文已修改或清空，请重新确认。', updated_at = now() WHERE id = %s",
                     (proposal_id,))
        touch_item(conn, p["source_item_id"])
        raise ApiError(
            409, "version_conflict", "来源正文已修改或清空，旧建议已失效。",
            {"fields": ["source"], "conflict_ids": [], "proposal": proposal_json(conn, proposal_id)},
            commit=True,
        )
    if source.get("transcript_revision", 0) != p["source_revision"] or (
        body.source_revision is not None and body.source_revision != p["source_revision"]
    ):
        conn.execute("UPDATE voice_proposals SET status = 'invalidated', revision = revision + 1, reason = '来源转写已更新，旧建议已失效。', updated_at = now() WHERE id = %s",
                     (proposal_id,))
        touch_item(conn, p["source_item_id"])
        raise ApiError(
            409, "version_conflict", "来源转写已更新，旧建议已失效。",
            {"fields": ["source"], "conflict_ids": [], "proposal": proposal_json(conn, proposal_id)},
            commit=True,
        )

    # 绑定预览时的目标 ID 与建议修订，防止跨设备同版本错改
    target_mismatch = body.target_item_id is not None and body.target_item_id != p["target_item_id"]
    rev_mismatch = body.proposal_revision is not None and body.proposal_revision != p["revision"]
    if target_mismatch or rev_mismatch:
        raise ApiError(
            409, "version_conflict", "另一台设备刚修改了这条建议或目标待办，请重新核对。",
            {
                "fields": ["proposal"],
                "conflict_ids": [],
                "proposal": proposal_json(conn, proposal_id),
                "current": item_json(conn, p["target_item_id"]),
            },
        )

    # 校验目标存在且状态/版本未漂移
    try:
        target = item_ops.get_item(conn, p["target_item_id"])
    except ApiError as e:
        if e.status == 410:
            conn.execute("UPDATE voice_proposals SET status = 'invalidated', reason = '目标待办已删除', updated_at = now() WHERE id = %s",
                         (proposal_id,))
            touch_item(conn, p["source_item_id"])
            raise invalid_state("目标待办已删除，建议已失效。") from None
        raise

    if target["type"] != "task":
        raise invalid_state("目标记录已不再是待办事项。")

    rem = conn.execute("SELECT * FROM reminders WHERE item_id = %s", (target["id"],)).fetchone()
    cur_rem_ver = rem["version"] if rem else 0
    expected_rem_ver = body.base_reminder_version if body.base_reminder_version is not None else (p["reminder_version"] or 0)
    target_status = (target["task"] or {}).get("status", "open")

    # 并发冲突检查：目标版本、提醒版本、或非重开时目标已完成
    version_stale = target["version"] != body.base_target_version
    rem_stale = cur_rem_ver != expected_rem_ver
    done_conflict = p["action"] not in ("reopen", "append_note") and target_status in ("done", "dropped") and p["action"] != "complete"
    if version_stale or rem_stale or done_conflict:
        before, after, _ = _snapshot_states(
            target, rem, p["action"], None, (p["after_state"] or {}).get("note_text")
        )
        # 保留建议的原目标时间，便于冲突卡片对比
        if (p["after_state"] or {}).get("remind_at") and p["action"] in ("reschedule", "confirm_reminder"):
            after["remind_at"] = p["after_state"]["remind_at"]
        reason = "目标待办已完成或放弃。" if done_conflict else "另一台设备刚改过这条待办。"
        conn.execute(
            """UPDATE voice_proposals SET before_state = %s, after_state = %s, target_version = %s,
                 reminder_version = %s, revision = revision + 1, reason = %s, updated_at = now() WHERE id = %s""",
            (J(before), J(after), target["version"], cur_rem_ver, reason, proposal_id),
        )
        touch_item(conn, p["source_item_id"])
        raise ApiError(
            409, "version_conflict", reason,
            {
                "fields": ["reminder" if rem_stale else "task"],
                "conflict_ids": [],
                "proposal": proposal_json(conn, proposal_id),
                "current": item_json(conn, target["id"]),
            },
            commit=True,
        )

    action = p["action"]
    if action in ("reschedule", "confirm_reminder"):
        raw_at = body.remind_at or ((p["after_state"] or {}).get("remind_at") and datetime.fromisoformat(p["after_state"]["remind_at"]))
        if not raw_at:
            raise ApiError(409, "invalid_state", "请先选择提醒时间。", {"needs_time_input": True})
        if raw_at <= now():
            conn.execute("UPDATE voice_proposals SET needs_time_input = true, reason = '这个时间已过，换个时间。', updated_at = now() WHERE id = %s",
                         (proposal_id,))
            touch_item(conn, p["source_item_id"])
            raise ApiError(409, "time_passed", "这个时间已过，换个时间。", {"needs_time_input": True}, commit=True)
        tz = body.timezone or (p["after_state"] or {}).get("timezone") or target["timezone"]
        item_ops.set_reminder(conn, target["id"], m.ReminderIn(base_version=cur_rem_ver, remind_at=raw_at, timezone=tz), device_id)
    elif action == "cancel_reminder":
        if rem and rem["status"] in ("scheduled", "due"):
            item_ops.cancel_reminder(conn, target["id"], cur_rem_ver, device_id)
    elif action == "complete":
        item_ops.set_task_status(conn, target["id"], "done", device_id)
    elif action == "pause":
        item_ops.set_task_status(conn, target["id"], "paused", device_id)
    elif action == "drop":
        item_ops.set_task_status(conn, target["id"], "dropped", device_id)
    elif action == "reopen":
        item_ops.set_task_status(conn, target["id"], "open", device_id)
    elif action == "append_note":
        note_text = clean((p["after_state"] or {}).get("note_text") or p["excerpt"])
        supp = {
            "id": str(op_id),
            "source_item_id": str(p["source_item_id"]),
            "text": note_text,
            "created_at": iso(now()),
            "device_id": str(device_id) if device_id else None,
        }
        conn.execute("UPDATE items SET supplements = supplements || %s WHERE id = %s", (J([supp]), target["id"]))
        item_ops.bump(conn, target, ["supplements"])
        reindex(conn, target["id"])

    conn.execute(
        """UPDATE voice_proposals SET status = 'applied', applied_operation_id = %s,
             resolved_at = now(), resolved_by_device_id = %s, reason = NULL, updated_at = now()
           WHERE id = %s""",
        (op_id, device_id, proposal_id),
    )
    touch_item(conn, target["id"])
    touch_item(conn, p["source_item_id"])
    return {"proposal": proposal_json(conn, proposal_id), "target": item_json(conn, target["id"])}


def reject_proposal(conn, proposal_id: UUID, reason: str | None, device_id) -> dict:
    p = conn.execute("SELECT * FROM voice_proposals WHERE id = %s FOR UPDATE", (proposal_id,)).fetchone()
    if not p:
        raise not_found("语音变更建议")
    if p["status"] == "applied":
        raise invalid_state("这条变更建议已应用，无法再拒绝。")
    if p["status"] == "pending":
        conn.execute(
            """UPDATE voice_proposals SET status = 'rejected', reason = %s, resolved_at = now(),
                 resolved_by_device_id = %s, updated_at = now() WHERE id = %s""",
            (clean(reason) if reason else None, device_id, proposal_id),
        )
        touch_item(conn, p["source_item_id"])
    return proposal_json(conn, proposal_id)


def invalidate_source_proposals(conn, source_item_id: UUID, reason: str, *, before_revision: int | None = None) -> None:
    """来源录音转写更新、手改或清空时，将旧待确认建议标记失效。"""
    if conn.execute("SELECT to_regclass('voice_proposals') AS t").fetchone()["t"] is None:
        return
    if before_revision is not None:
        conn.execute(
            """UPDATE voice_proposals SET status = 'invalidated', revision = revision + 1, reason = %s, updated_at = now()
               WHERE source_item_id = %s AND status = 'pending' AND source_revision < %s""",
            (reason, source_item_id, before_revision),
        )
    else:
        conn.execute(
            """UPDATE voice_proposals SET status = 'invalidated', revision = revision + 1, reason = %s, updated_at = now()
               WHERE source_item_id = %s AND status = 'pending'""",
            (reason, source_item_id),
        )


def cleanup_source_deletion(conn, source_item_id: UUID) -> None:
    """删除来源录音时：待确认建议标记失效，并清理目标待办里的引用与摘录（保留已确认时间或状态）。"""
    conn.execute(
        """UPDATE voice_proposals SET status = 'invalidated', reason = '来源录音已删除', updated_at = now()
           WHERE source_item_id = %s AND status = 'pending'""",
        (source_item_id,),
    )
    # 从所有目标待办的 supplements 中移除来源录音引用与摘录
    affected = conn.execute(
        """SELECT id, supplements FROM items
           WHERE supplements @> %s::jsonb AND deleted_at IS NULL""",
        (J([{"source_item_id": str(source_item_id)}]),),
    ).fetchall()
    for row in affected:
        kept = [s for s in (row["supplements"] or []) if s.get("source_item_id") != str(source_item_id)]
        conn.execute("UPDATE items SET supplements = %s WHERE id = %s", (J(kept), row["id"]))
        reindex(conn, row["id"])
        touch_item(conn, row["id"])
