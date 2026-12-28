"""语音待办第一期与第二期测试（零外网、零模型）。"""
import hashlib
import uuid
from datetime import UTC, datetime, timedelta
from zoneinfo import ZoneInfo

import pytest

from shiye.timeparse import analyze_voice
from shiye.voice_followup import detect_followup_intent

U = lambda: str(uuid.uuid4())  # noqa: E731
TZ = "Asia/Taipei"
TUE = datetime(2026, 12, 29, 10, 24, tzinfo=ZoneInfo(TZ))  # 周二


# ---------- 第一期：确定性语音分析 ----------
def test_voice_quote_example_extracts_title_deadline_and_candidate():
    va = analyze_voice("我答应小陈周五前把报价单发给他，周四下午三点提醒我，用含税版", TUE, TZ)
    assert va.is_task
    assert va.title == "把含税版报价单发给小陈"
    assert va.deadline_note == "周五前"
    assert va.candidate is not None
    assert va.candidate.at.strftime("%Y-%m-%d %H:%M") == "2026-12-31 15:00"


def test_voice_undated_commitment():
    va = analyze_voice("回头我得给物业打个电话", TUE, TZ)
    assert va.is_task and va.candidate is None


@pytest.mark.parametrize("text", [
    "如果周五有空，要不要联系物业？",
    "小王说明天他去交费",
    "不用提醒我了",
    "昨天已经交过了",
    "算了",
])
def test_voice_negatives_do_not_create_task(text):
    va = analyze_voice(text, TUE, TZ)
    assert not va.is_task and va.candidate is None


@pytest.mark.parametrize("text", [
    "明天把一起健身的服务器给它同步好。",
    "明天要交报告",
    "帮我记一下明天去取快递",
    "下周一上午十点和客户对一下方案",
    "让 Austria 帮我审查一下过去一个月的工作记录",
])
def test_voice_spoken_phrases_without_reminder_word(text):
    va = analyze_voice(text, TUE, TZ)
    assert va.is_task and va.multiple_count == 0
    assert va.candidate is None  # 没说要提醒，不猜时间


@pytest.mark.parametrize("text", [
    "明天天气要下雨",
    "把握好这次机会很重要",
    "把服务器同步好了",
    "昨天把服务器同步好了",
    "同步时间需要改为几分钟前",
    "首页的背景图，海面上加一个会动的浮标",
    "帮我记一下这个想法，首页可以放一座灯塔",
    "要是明天把服务器同步好就好了",
])
def test_voice_spoken_rules_leave_notes_alone(text):
    assert not analyze_voice(text, TUE, TZ).is_task


def test_voice_text_submitted_with_audio_uses_spoken_rules(phone, capture):
    """Mac 本机转写后，文字和录音一起提交。"""
    audio = b"fake-audio"
    att = {"id": U(), "kind": "audio", "filename": "voice.m4a", "mime_type": "audio/mp4",
           "byte_size": len(audio), "sha256": hashlib.sha256(audio).hexdigest()}
    spoken = capture(text="明天把一起健身的服务器给它同步好。", attachments=[att])
    assert spoken["type"] == "task" and spoken["task"]["status"] == "open"
    assert capture(text="明天把一起健身的服务器给它同步好。")["type"] == "idea"  # 打字规则不变


def test_voice_dont_forget_is_positive():
    va = analyze_voice("别忘了给妈妈打电话", TUE, TZ)
    assert va.is_task


def test_voice_deadline_vs_reminder_role():
    va = analyze_voice("周五前交报告，周四上午九点提醒我", TUE, TZ)
    assert va.is_task
    assert va.deadline_note == "周五前"
    assert va.candidate and va.candidate.at.strftime("%Y-%m-%d %H:%M") == "2026-12-31 09:00"


def test_voice_midnight_upload_uses_capture_time():
    late_tue = datetime(2026, 12, 29, 23, 58, tzinfo=ZoneInfo(TZ))
    va = analyze_voice("明早九点提醒我交报告", late_tue, TZ)
    assert va.candidate and va.candidate.at.strftime("%Y-%m-%d %H:%M") == "2026-12-30 09:00"


def test_voice_oral_self_correction():
    va = analyze_voice("明天，不对，后天上午十点提醒我交表", TUE, TZ)
    assert va.is_task and va.candidate
    assert va.candidate.at.strftime("%Y-%m-%d %H:%M") == "2026-12-31 10:00"


def test_voice_ambiguous_hour_asks_instead_of_guessing():
    va = analyze_voice("周四三点提醒我核对清单", TUE, TZ)
    assert va.is_task
    assert va.candidate is None
    assert va.ambiguous_times == ["03:00", "15:00"]


def test_voice_multi_action_not_merged():
    va = analyze_voice("明早买菜，晚上给妈妈打电话", TUE, TZ)
    assert not va.is_task
    assert va.multiple_count == 2
    assert va.candidate is None


def test_voice_serial_steps_stay_single_task():
    va = analyze_voice("整理报价单发给小陈", TUE, TZ)
    assert va.is_task and va.multiple_count == 0


def test_voice_unanchored_relative_time():
    va = analyze_voice("提前半小时提醒我开会", TUE, TZ)
    assert va.is_task and va.candidate is None


def test_followup_ignores_vague_and_questions():
    assert detect_followup_intent("算了", TUE, TZ) is None
    assert detect_followup_intent("我改过时间吗", TUE, TZ) is None
    assert detect_followup_intent("小陈的报价单不要改到明天上午十点", TUE, TZ) is None
    assert detect_followup_intent("别完成这个待办", TUE, TZ) is None


def test_followup_explicit_drop_detected():
    assert detect_followup_intent("放弃这个待办", TUE, TZ)["action"] == "drop"
    assert detect_followup_intent("这件事不做了", TUE, TZ)["action"] == "drop"
    assert detect_followup_intent("小陈那份报价单取消这个待办", TUE, TZ)["action"] == "drop"


# ---------- 端到端集成（隔离 DB + 桩转写） ----------
def _make_voice(phone, capture, drain, monkeypatch, text, *, captured_at=None, type_override=None, context_item_id=None):
    from shiye import transcribe
    from shiye.config import get_settings
    monkeypatch.setattr(get_settings(), "stt_provider", "whisper_cpp")
    monkeypatch.setattr(transcribe, "transcribe", lambda *a, **k: {"text": text, "language": "zh", "provider": "stub"})
    a = {
        "id": U(), "kind": "audio", "filename": "v.m4a", "mime_type": "audio/mp4",
        "byte_size": 3, "sha256": hashlib.sha256(b"abc").hexdigest(), "duration_ms": 6000,
    }
    extra = {}
    if captured_at:
        extra["captured_at"] = captured_at
    if type_override is not None:
        extra["type"] = type_override
    if context_item_id is not None:
        extra["capture_context_item_id"] = context_item_id
    item = capture("", attachments=[a], **extra)
    phone("PATCH", f"/v1/attachments/{a['id']}/content", content=b"abc", headers={"Upload-Offset": "0"})
    drain(60)
    return phone("GET", f"/v1/items/{item['id']}")


def test_phase1_dismiss_candidate_persists_across_retry(phone, capture, drain, monkeypatch):
    said = "周五前交报告，周四上午九点提醒我"
    # 录音时刻在过去，算出的时间已过，才会停在“建议”上
    it = _make_voice(phone, capture, drain, monkeypatch, said, captured_at=(TUE - timedelta(weeks=4)).isoformat())
    assert it["type"] == "task" and it["type_source"] == "auto"
    assert it["task"]["candidate"] is not None
    assert it["task"]["deadline_note"] == "周五前"

    dismissed = phone("POST", f"/v1/items/{it['id']}/task-candidate/dismiss", {})
    assert dismissed["task"]["candidate"] is None
    assert dismissed["task"]["dismissed_candidate_key"]

    # 重新转写同一句话，不再弹出相同建议
    phone("POST", f"/v1/items/{it['id']}/reprocess", {"stage": "transcribe"}, expect=202)
    drain(60)
    after = phone("GET", f"/v1/items/{it['id']}")
    assert after["task"]["candidate"] is None


def test_phase1_manual_idea_stays_idea(phone, capture, drain, monkeypatch):
    it = _make_voice(phone, capture, drain, monkeypatch, "周五前交报告，周四上午九点提醒我", type_override="idea")
    assert it["type"] == "idea" and it["type_source"] == "user" and it["task"] is None


def test_phase2_reschedule_conflict_and_idempotency(phone, mac, capture, drain, monkeypatch):
    future_base = datetime.now(UTC) + timedelta(days=5)
    t1 = _make_voice(phone, capture, drain, monkeypatch, "我答应小陈周五前把报价单发给他，用含税版")
    r_at = (future_base.replace(hour=7, minute=0, second=0, microsecond=0)).isoformat()
    rem = phone("PUT", f"/v1/items/{t1['id']}/reminder", {"base_version": 0, "remind_at": r_at, "timezone": TZ})
    assert rem["plan_version"] == 1

    # 第二天语音改期
    src = _make_voice(phone, capture, drain, monkeypatch, "给小陈的报价单，改成明天上午十点提醒")
    assert len(src["voice_proposals"]) == 1
    p = src["voice_proposals"][0]
    assert p["action"] == "reschedule" and p["target_item_id"] == t1["id"]

    # 另一台设备先改了时间，造成冲突
    r_other = (future_base.replace(hour=3, minute=0, second=0, microsecond=0)).isoformat()
    mac("PUT", f"/v1/items/{t1['id']}/reminder", {"base_version": 1, "remind_at": r_other, "timezone": TZ})

    # 旧预览应用 -> 409 version_conflict 并返回刷新后的 proposal
    err = phone(
        "POST", f"/v1/voice-proposals/{p['id']}/apply",
        {
            "base_target_version": p["target_version"],
            "base_reminder_version": p["reminder_version"],
            "target_item_id": p["target_item_id"],
            "proposal_revision": p["revision"],
            "source_revision": p["source_revision"],
        },
        expect=409,
    )["error"]
    assert err["code"] == "version_conflict"
    refreshed = err["details"]["proposal"]

    # 使用刷新后的快照和未来时间成功应用 + 幂等重放
    new_at = (future_base.replace(hour=2, minute=0, second=0, microsecond=0)).isoformat()
    op = U()
    applied = phone(
        "POST", f"/v1/voice-proposals/{p['id']}/apply",
        {
            "base_target_version": refreshed["target_version"],
            "base_reminder_version": refreshed["reminder_version"],
            "target_item_id": refreshed["target_item_id"],
            "proposal_revision": refreshed["revision"],
            "source_revision": refreshed["source_revision"],
            "remind_at": new_at, "timezone": TZ,
        },
        op=op,
    )
    assert applied["proposal"]["status"] == "applied"
    assert applied["target"]["task"]["reminder"]["id"] == rem["id"]
    assert applied["target"]["task"]["reminder"]["plan_version"] == 3

    replayed = phone(
        "POST", f"/v1/voice-proposals/{p['id']}/apply",
        {
            "base_target_version": refreshed["target_version"],
            "base_reminder_version": refreshed["reminder_version"],
            "target_item_id": refreshed["target_item_id"],
            "proposal_revision": refreshed["revision"],
            "source_revision": refreshed["source_revision"],
            "remind_at": new_at, "timezone": TZ,
        },
        op=op,
    )
    assert replayed["proposal"]["id"] == applied["proposal"]["id"]
    assert replayed["target"]["task"]["reminder"]["plan_version"] == 3


def test_phase2_multiple_targets_select_and_reject(phone, capture, drain, monkeypatch):
    t1 = _make_voice(phone, capture, drain, monkeypatch, "把含税版报价单发给小陈")
    t2 = _make_voice(phone, capture, drain, monkeypatch, "和小陈核对采购报价单")

    src = _make_voice(phone, capture, drain, monkeypatch, "给小陈的报价单，改成明天上午十点提醒")
    p = src["voice_proposals"][0]
    assert p["target_item_id"] is None
    assert {c["item_id"] for c in p["candidate_targets"]} >= {t1["id"], t2["id"]}

    selected = phone(
        "POST", f"/v1/voice-proposals/{p['id']}/select-target",
        {"target_item_id": t1["id"], "expected_proposal_revision": p["revision"]},
    )
    assert selected["target_item_id"] == t1["id"]

    rejected = phone("POST", f"/v1/voice-proposals/{p['id']}/reject", {"reason": "保持原样"})
    assert rejected["status"] == "rejected"

    # 重试转写不会让已拒绝的建议复活
    phone("POST", f"/v1/items/{src['id']}/reprocess", {"stage": "transcribe"}, expect=202)
    drain(60)
    src_after = phone("GET", f"/v1/items/{src['id']}")
    assert src_after["voice_proposals"][0]["status"] == "rejected"


def test_phase2_append_note_and_source_delete_cleanup(phone, capture, drain, monkeypatch):
    t1 = _make_voice(phone, capture, drain, monkeypatch, "把含税版报价单发给小陈")
    future_at = (datetime.now(UTC) + timedelta(days=3)).replace(second=0, microsecond=0).isoformat()
    phone("PUT", f"/v1/items/{t1['id']}/reminder", {"base_version": 0, "remind_at": future_at, "timezone": TZ})
    t1_before = phone("GET", f"/v1/items/{t1['id']}")

    src = _make_voice(
        phone, capture, drain, monkeypatch, "再附上产品说明书", context_item_id=t1["id"]
    )
    p = src["voice_proposals"][0]
    assert p["action"] == "append_note" and p["target_item_id"] == t1["id"]
    res = phone(
        "POST", f"/v1/voice-proposals/{p['id']}/apply",
        {
            "base_target_version": p["target_version"],
            "base_reminder_version": p["reminder_version"],
            "target_item_id": p["target_item_id"],
            "proposal_revision": p["revision"],
            "source_revision": p["source_revision"],
        },
    )
    assert res["target"]["body_text"] == t1_before["body_text"]
    assert len(res["target"]["supplements"]) == 1
    assert "产品说明书" in res["target"]["supplements"][0]["text"]

    # 删除来源录音后清理补充引用与摘录，保留已确认提醒
    phone("DELETE", f"/v1/items/{src['id']}")
    t1_after = phone("GET", f"/v1/items/{t1['id']}")
    assert t1_after["supplements"] == []
    assert t1_after["task"]["reminder"]["status"] == "scheduled"


def test_phase2_cancel_reminder_complete_pause_reopen(phone, capture, drain, monkeypatch):
    t1 = _make_voice(phone, capture, drain, monkeypatch, "给客户发合同草稿")
    future_at = (datetime.now(UTC) + timedelta(days=3)).replace(second=0, microsecond=0).isoformat()
    phone("PUT", f"/v1/items/{t1['id']}/reminder", {"base_version": 0, "remind_at": future_at, "timezone": TZ})

    # 取消提醒，待办保留 open
    s_cancel = _make_voice(phone, capture, drain, monkeypatch, "合同草稿不用提醒了", context_item_id=t1["id"])
    pc = s_cancel["voice_proposals"][0]
    assert pc["action"] == "cancel_reminder"
    rc = phone("POST", f"/v1/voice-proposals/{pc['id']}/apply",
               {
                   "base_target_version": pc["target_version"],
                   "base_reminder_version": pc["reminder_version"],
                   "target_item_id": pc["target_item_id"],
                   "proposal_revision": pc["revision"],
                   "source_revision": pc["source_revision"],
               })
    assert rc["target"]["task"]["status"] == "open"
    assert rc["target"]["task"]["reminder"]["status"] == "cancelled"

    # 标为完成
    s_done = _make_voice(phone, capture, drain, monkeypatch, "合同草稿已经发完了", context_item_id=t1["id"])
    pd = s_done["voice_proposals"][0]
    assert pd["action"] == "complete"
    rd = phone("POST", f"/v1/voice-proposals/{pd['id']}/apply",
               {
                   "base_target_version": pd["target_version"],
                   "base_reminder_version": pd["reminder_version"],
                   "target_item_id": pd["target_item_id"],
                   "proposal_revision": pd["revision"],
                   "source_revision": pd["source_revision"],
               })
    assert rd["target"]["task"]["status"] == "done"

    # 重新打开，不恢复旧提醒
    s_reopen = _make_voice(phone, capture, drain, monkeypatch, "合同草稿继续做", context_item_id=t1["id"])
    pr = s_reopen["voice_proposals"][0]
    assert pr["action"] == "reopen"
    rr = phone("POST", f"/v1/voice-proposals/{pr['id']}/apply",
               {
                   "base_target_version": pr["target_version"],
                   "base_reminder_version": pr["reminder_version"],
                   "target_item_id": pr["target_item_id"],
                   "proposal_revision": pr["revision"],
                   "source_revision": pr["source_revision"],
               })
    assert rr["target"]["task"]["status"] == "open"
    assert rr["target"]["task"]["reminder"]["status"] == "cancelled"


def test_phase2_cross_device_same_version_reselect_and_revision_binding(phone, mac, capture, drain, monkeypatch):
    a = _make_voice(phone, capture, drain, monkeypatch, "把含税版报价单发给小陈")
    b = _make_voice(phone, capture, drain, monkeypatch, "和小陈核对采购报价单")
    src = _make_voice(phone, capture, drain, monkeypatch, "小陈报价单已经完成了")
    p = src["voice_proposals"][0]
    path = f"/v1/voice-proposals/{p['id']}"

    old = phone("POST", path + "/select-target", {"target_item_id": a["id"], "expected_proposal_revision": p["revision"]})
    assert old["target_item_id"] == a["id"]
    assert old["revision"] == p["revision"] + 1

    # 缺失必填绑定字段 -> 422 拒绝且不写库
    phone(
        "POST", path + "/apply",
        {"base_target_version": old["target_version"], "base_reminder_version": old["reminder_version"]},
        expect=422,
    )
    phone("POST", path + "/select-target", {"target_item_id": b["id"]}, expect=422)

    # 并发用旧 revision 重选 -> 409
    mac("POST", path + "/select-target", {"target_item_id": b["id"], "expected_proposal_revision": p["revision"]}, expect=409)

    # 正常用新 revision 改选同版本目标 B
    latest = mac("POST", path + "/select-target", {"target_item_id": b["id"], "expected_proposal_revision": old["revision"]})
    assert latest["target_item_id"] == b["id"]
    assert latest["revision"] == old["revision"] + 1

    # 手机拿旧预览确认 -> 必须 409，且 A 与 B 都未被修改
    phone(
        "POST", path + "/apply",
        {
            "base_target_version": old["target_version"],
            "base_reminder_version": old["reminder_version"],
            "target_item_id": old["target_item_id"],
            "proposal_revision": old["revision"],
            "source_revision": old["source_revision"],
        },
        expect=409,
    )
    assert phone("GET", f"/v1/items/{a['id']}")["task"]["status"] == "open"
    assert phone("GET", f"/v1/items/{b['id']}")["task"]["status"] == "open"


def test_phase2_source_edit_or_clear_invalidates_pending_proposal(phone, capture, drain, monkeypatch):
    t1 = _make_voice(phone, capture, drain, monkeypatch, "把含税版报价单发给小陈")
    src = _make_voice(phone, capture, drain, monkeypatch, "小陈的报价单已经发完了")
    p = src["voice_proposals"][0]
    assert p["status"] == "pending" and p["target_item_id"] == t1["id"]

    # 用户修改来源正文 -> 旧建议失效，禁止再应用
    phone("PATCH", f"/v1/items/{src['id']}", {"base_version": src["version"], "body_text": "只是记个笔记"})
    phone(
        "POST", f"/v1/voice-proposals/{p['id']}/apply",
        {
            "base_target_version": p["target_version"],
            "base_reminder_version": p["reminder_version"],
            "target_item_id": p["target_item_id"],
            "proposal_revision": p["revision"],
            "source_revision": p["source_revision"],
        },
        expect=409,
    )
    assert phone("GET", f"/v1/items/{t1['id']}")["task"]["status"] == "open"


def test_phase2_unmatched_followup_stays_idea_with_manual_proposal(phone, capture, drain, monkeypatch):
    src = _make_voice(phone, capture, drain, monkeypatch, "给王总的项目改成明天下午提醒")
    assert src["type"] == "idea"
    assert len(src["voice_proposals"]) == 1
    p = src["voice_proposals"][0]
    assert p["target_item_id"] is None and p["status"] == "pending"


def test_phase2_context_does_not_force_bind_when_naming_other_task(phone, capture, drain, monkeypatch):
    a = _make_voice(phone, capture, drain, monkeypatch, "给物业打电话修水表")
    b = _make_voice(phone, capture, drain, monkeypatch, "把含税版报价单发给小陈")
    src = _make_voice(phone, capture, drain, monkeypatch, "小陈的报价单已经发完了", context_item_id=a["id"])
    p = src["voice_proposals"][0]
    assert p["target_item_id"] == b["id"]


# ---------- 模型解析 ----------
def _parsed(**kw):
    from shiye.voice_parse import VoiceOut
    return VoiceOut(**{"is_task": True, "title": "同步健身项目服务器", "item_count": 1, "time_quote": "",
                       "remind_at": "", "deadline_quote": ""} | kw)


def _build(out, text):
    from shiye.voice_parse import build
    return build(out, text, TUE, TZ, fallback_title="原句", dismissed_key=None)


def test_parse_time_is_checked_by_code():
    typ, title, task = _build(_parsed(time_quote="明天下午三点", remind_at="2030-01-01T00:00:00+08:00"), "明天下午三点同步服务器")
    assert (typ, title) == ("task", "同步健身项目服务器")
    assert task["candidate"]["remind_at"].startswith("2026-12-30T07:00")  # 以代码换算为准
    assert task["candidate"]["needs_confirmation"]


@pytest.mark.parametrize("quote,text", [("后天九点", "同步服务器"), ("明天下午三点", "不用提醒，明天下午三点同步服务器")])
def test_parse_drops_invented_or_refused_time(quote, text):
    assert _build(_parsed(time_quote=quote, remind_at="2026-12-31T09:00:00+08:00"), text)[2]["candidate"] is None


def test_parse_ambiguous_hour_multiple_items_and_non_task():
    assert _build(_parsed(time_quote="周四三点"), "周四三点核对清单")[2]["ambiguous_times"] == ["03:00", "15:00"]
    assert _build(_parsed(item_count=2), "买菜，打电话")[0] == "idea"
    assert _build(_parsed(is_task=False), "随便想想")[2] is None


@pytest.mark.parametrize("broken", [False, True])
def test_transcribed_voice_uses_model_and_falls_back(phone, capture, drain, monkeypatch, broken):
    from shiye import llm

    def fake(*a, **k):
        if broken:
            raise RuntimeError("down")
        return _parsed(time_quote="明天下午三点"), None

    monkeypatch.setattr(llm, "status", lambda: (True, None))
    monkeypatch.setattr(llm, "complete", fake)
    item = _make_voice(phone, capture, drain, monkeypatch, "明天下午三点把一起健身的服务器给它同步好")
    assert item["type"] == "task" and item["transcription"]["state"] == "succeeded"
    assert (item["title"] == "同步健身项目服务器") is not broken


@pytest.mark.parametrize("text,scheduled", [
    ("明天下午三点提醒我拿快递", True), ("明天提醒我拿快递", True), ("明天三点提醒我拿快递", False), ("提醒我拿快递", False),
])
def test_spoken_time_schedules_reminder_without_confirmation(phone, capture, drain, monkeypatch, text, scheduled):
    said_at = datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")
    item = _make_voice(phone, capture, drain, monkeypatch, text, captured_at=said_at)
    task = item["task"]
    assert item["type"] == "task" and (task["reminder"] is not None) is scheduled
    if scheduled:
        assert task["reminder"]["status"] == "scheduled" and task["candidate"] is None
        # 取消以后重新转写不能又设回来
        phone("DELETE", f"/v1/items/{item['id']}/reminder?base_version={task['reminder']['version']}")
        phone("POST", f"/v1/items/{item['id']}/reprocess", {"stage": "transcribe"}, expect=202)
        drain(60)
        assert phone("GET", f"/v1/items/{item['id']}")["task"]["reminder"]["status"] == "cancelled"
