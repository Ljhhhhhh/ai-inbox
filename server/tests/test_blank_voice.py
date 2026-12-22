"""空正文在转写填入之后才到达：仅由转写推出的内容要一并撤回。"""
import hashlib
import uuid

import pytest
from stubs import Llm

U = lambda: str(uuid.uuid4())  # noqa: E731
SAID = "明天下午三点提醒我核对铜制校验尺"
AT = {"remind_at": "2040-01-01T01:00:00Z", "timezone": "Asia/Taipei"}


@pytest.fixture
def voice(phone, capture, drain, monkeypatch):
    """录一段没有文字的语音，上传后跑完指定数量的任务。"""
    from shiye import transcribe
    from shiye.config import get_settings
    monkeypatch.setattr(get_settings(), "stt_provider", "whisper_cpp")
    monkeypatch.setattr(transcribe, "transcribe", lambda *a, **k: {"text": SAID, "language": "zh", "provider": "t"})

    def go(jobs=60, **kw):
        a = {"id": U(), "kind": "audio", "filename": "v.m4a", "mime_type": "audio/mp4", "byte_size": 3,
             "sha256": hashlib.sha256(b"abc").hexdigest(), "duration_ms": None}
        i = capture("", attachments=[a], **kw)["id"]
        phone("PATCH", f"/v1/attachments/{a['id']}/content", content=b"abc", headers={"Upload-Offset": "0"})
        drain(jobs)
        return i
    return go


def blank(api, i, **kw):
    return api("PATCH", f"/v1/items/{i}", {"base_version": 1, "body_text": ""}, **kw)


def hits(api):
    return api("GET", "/v1/search?q=铜制校验尺")["hits"]


def test_late_blank_body_withdraws_what_the_transcript_produced(phone, mac, voice):
    i = voice()
    x = phone("GET", f"/v1/items/{i}")
    assert x["type"] == "task" and x["task"]["candidate"] and "铜制校验尺" in x["title"] and hits(phone)
    cards = phone("GET", "/v1/review/today")["cards"]
    assert [c["kind"] for c in cards] == ["unconfirmed_task"]
    cursor = mac("GET", "/v1/sync/changes")["next_cursor"]

    op = U()
    x = blank(phone, i, op=op)
    assert (x["title"], x["type"], x["type_source"], x["task"], x["body_text"]) == ("语音记录", "idea", "auto", None, "")
    assert x["version"] == 2 and x["transcription"]["text"] == SAID  # 机器原文按契约保留
    assert hits(phone) == []
    assert phone("GET", "/v1/review/today")["cards"] == []
    seen = [c["data"] for c in mac("GET", f"/v1/sync/changes?cursor={cursor}")["changes"] if c["entity_type"] == "item"]
    assert seen[-1]["title"] == "语音记录" and seen[-1]["task"] is None

    assert blank(phone, i, op=op) == x  # 原操作重放
    again = phone("PATCH", f"/v1/items/{i}", {"base_version": 2, "body_text": ""})
    assert {k: again[k] for k in ("version", "title", "type", "task")} == {k: x[k] for k in ("version", "title", "type", "task")}
    # 清理不占用标题和类型的字段版本，另一台设备基于旧版本的修改照常合并
    assert mac("PATCH", f"/v1/items/{i}", {"base_version": 1, "title": "我起的名字"})["title"] == "我起的名字"
    assert hits(phone) == []


def test_blank_before_transcription_never_exposes_the_transcript(phone, voice):
    i = voice(jobs=0)
    blank(phone, i)
    from shiye import db, worker
    with db.tx() as c:
        job = worker.claim(c, "test")
    worker.execute(job, __import__("threading").Event())
    x = phone("GET", f"/v1/items/{i}")
    assert x["title"] == "语音记录" and x["transcription"]["text"] == SAID and hits(phone) == []
    # 用户自己重新写了别的内容，原始转写恢复可查
    phone("PATCH", f"/v1/items/{i}", {"base_version": x["version"], "body_text": "改成别的话"})
    assert [h["field"] for h in hits(phone)] == ["transcript"]


def test_blank_keeps_user_title_and_type(phone, voice):
    i = voice()
    phone("PATCH", f"/v1/items/{i}", {"base_version": 1, "title": "我的标题", "type": "note"})
    x = blank(phone, i)
    assert (x["title"], x["type"], x["type_source"]) == ("我的标题", "note", "user")

    j = voice(type="task")  # 用户选定待办：类型保留，转写推出的时间撤回
    assert phone("GET", f"/v1/items/{j}")["task"]["candidate"]
    x = blank(phone, j)
    assert x["type"] == "task" and x["type_source"] == "user" and x["title"] == "语音记录"
    assert x["task"] == {"status": "open", "completed_at": None, "candidate": None, "reminder": None}


@pytest.mark.parametrize("state", ["confirmed", "cancelled", "done", "paused"])
def test_blank_keeps_handled_tasks(phone, voice, state):
    i = voice()
    if state in ("confirmed", "cancelled"):
        phone("PUT", f"/v1/items/{i}/reminder", AT | {"base_version": 0})
        if state == "cancelled":
            phone("DELETE", f"/v1/items/{i}/reminder?base_version=1")
    else:
        phone("POST", f"/v1/items/{i}/task-status", {"status": state})
    before = phone("GET", f"/v1/items/{i}")
    x = phone("PATCH", f"/v1/items/{i}", {"base_version": before["version"], "body_text": ""})
    assert {k: x[k] for k in ("title", "type", "task")} == {k: before[k] for k in ("title", "type", "task")}


def test_blank_removes_untouched_automatic_thinking(phone, voice):
    for jobs in (1, 60):  # 回复还在排队，以及已经生成
        Llm.calls.clear()
        i = voice(jobs=jobs, capture_mode="think")
        [m] = phone("GET", f"/v1/items/{i}/messages")["messages"]
        cursor = phone("GET", "/v1/sync/changes")["next_cursor"]
        x = blank(phone, i)
        assert x["conversation"]["message_count"] == 0 and phone("GET", f"/v1/items/{i}/messages")["messages"] == []
        gone = [c for c in phone("GET", f"/v1/sync/changes?cursor={cursor}")["changes"] if c["entity_type"] == "message"]
        assert [(c["entity_id"], c["op"]) for c in gone] == [(m["id"], "delete")]
        assert hits(phone) == []


def test_blank_keeps_a_conversation_the_user_joined(phone, voice, drain):
    i = voice(capture_mode="think")
    phone("POST", f"/v1/items/{i}/messages", {"id": U(), "text": "接着聊"}, expect=202)
    drain()
    before = phone("GET", f"/v1/items/{i}/messages")["messages"]
    blank(phone, i)
    assert phone("GET", f"/v1/items/{i}/messages")["messages"] == before


def test_blank_restores_link_and_keeps_supplemented_titles(phone, voice):
    i = voice(url="https://example.com/a")  # 录音附带链接：转写曾盖掉链接标题和类型
    x = blank(phone, i)
    assert (x["title"], x["type"], x["task"]) == ("example.com/a", "article", None)

    for title, kept in (("补录时起的标题", "补录时起的标题"), (None, "语音记录")):  # 没起标题时快照抄的是转写原句
        j = voice()
        phone("PUT", f"/v1/items/{j}/manual-content", {"title": title, "text": "补录的正文。", "coverage": "full"})
        x = blank(phone, j)
        assert x["title"] == kept and x["type"] == "idea"


def test_blank_through_conflict_resolution_withdraws_too(phone, mac, voice):
    i = voice()
    phone("PATCH", f"/v1/items/{i}", {"base_version": 1, "body_text": "手机改过"})
    c = mac("PATCH", f"/v1/items/{i}", {"base_version": 1, "body_text": ""}, expect=409)["error"]["details"]
    assert c["current"]["type"] == "task"  # 落败的修改整条不生效
    x = phone("POST", f"/v1/items/{i}/conflicts/{c['conflict_ids'][0]}/resolve", {"choice": "use_copy", "base_version": 2})
    assert (x["title"], x["type"], x["task"], x["body_text"]) == ("语音记录", "idea", None, "")
