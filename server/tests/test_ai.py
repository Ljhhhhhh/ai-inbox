import threading
import uuid

import stubs
from conftest import in_context

from shiye.conversation import _load

U = lambda: str(uuid.uuid4())  # noqa: E731


def link(capture, web, path, **kw):
    return capture(url=web + path, **kw)["id"]


def prompts():
    return "\n".join(m["content"] for c in stubs.Llm.calls for m in c["messages"])


# ---------- 文章 ----------
def test_article_pipeline(phone, capture, drain, web):
    other = capture("夜班交接能不能用语音，未闭环的事项由谁负责复查")["id"]
    i = link(capture, web, "/article")
    assert phone("GET", f"/v1/items/{i}")["processing"]["state"] == "queued"
    drain()
    it = phone("GET", f"/v1/items/{i}")
    assert it["title"] == "让交接班少漏一件事" and it["source"]["site_name"] == "一线手记" and it["version"] == 1
    assert it["extraction"]["state"] == "succeeded" and it["processing"]["state"] == "idle"
    a = it["analysis"]
    assert a["verdict"] is None and a["verdict_label"] == "" and a["recommended_sections"] == [] and a["evidence"] == []
    assert [r["item_id"] for r in a["relations"]] == [other] and a["repository"] is None
    assert a["category"] == "职场成长" and a["key_points"] == ["交接单只写未闭环事项。", "每条写明负责人和复查点。"]
    assert [(x["dimension"], x["label"], x["level_label"], x["higher_is_better"]) for x in a["assessments"]] == [
        ("clickbait", "标题党", "标题相符", False), ("advertorial", "软广", "无推广", False),
        ("knowledge", "知识含量", "干货密集", True), ("credibility", "依据", "部分有据", True)]  # 设置之外的维度被丢弃
    # 原文只在提炼时使用，提炼后不再保存，也不进检索
    assert phone("GET", f"/v1/items/{i}/snapshot")["paragraphs"] == []
    assert phone("GET", "/v1/search?q=" + "未闭环")["hits"] == [] or all(
        h["field"] != "snapshot" for h in phone("GET", "/v1/search?q=未闭环")["hits"])
    phone("DELETE", f"/v1/items/{other}")
    assert phone("GET", f"/v1/items/{i}")["analysis"]["relations"] == []


def test_extraction_failures_never_call_model(phone, capture, drain, web):
    want = {"/login": "login_required", "/gone": "not_found", "/pdf": "unsupported_content", "/empty": "empty_content", "/flaky": "network_error",
            "/error-200": "network_error", "/missing-200": "not_found", "/js-shell": "empty_content", "/login-long": "login_required",
            "/maintenance-200": "network_error"}
    ids = {p: link(capture, web, p) for p in want}
    drain()
    for p, code in want.items():
        it = phone("GET", f"/v1/items/{ids[p]}")
        assert it["extraction"]["state"] == "failed" and it["extraction"]["error_code"] == code, p
        assert it["analysis"] is None and it["extraction"]["message"]
    assert phone("GET", f"/v1/items/{ids['/flaky']}")["processing"]["attempts"] == 3
    assert stubs.Llm.calls == []


def test_article_about_errors_is_not_an_error_page(phone, capture, drain, web):
    i = link(capture, web, "/about-errors")
    drain()
    assert phone("GET", f"/v1/items/{i}")["analysis"]


def test_article_titled_maintenance_is_readable(phone, capture, drain, web):
    i = link(capture, web, "/maintenance-article")
    for _ in range(2):  # 初次抓取与重新抓取
        drain()
        it = phone("GET", f"/v1/items/{i}")
        assert it["extraction"]["state"] == "succeeded" and it["extraction"]["coverage"] == "full" and it["analysis"]
        assert it["title"] == "Maintenance checklist for workshop equipment" and it["processing"]["error"] is None
        assert "red tag" in prompts() and phone("GET", f"/v1/items/{i}/snapshot")["paragraphs"] == []
        phone("POST", f"/v1/items/{i}/reprocess", {"stage": "extract"}, expect=202)


def test_manual_content_recovers(phone, capture, drain, web):
    i = link(capture, web, "/login")
    drain()
    phone("PUT", f"/v1/items/{i}/manual-content", {"title": "补录标题", "text": "第一段说明背景内容。\n\n第二段给出具体做法与字段。", "coverage": "full"})
    drain()
    it = phone("GET", f"/v1/items/{i}")
    assert it["extraction"]["manual"] and it["analysis"]["key_points"] and it["title"] == "补录标题"
    assert phone("GET", f"/v1/items/{i}/snapshot")["manual"]
    # 补录的正文同样用后即弃，重新提炼需要再次补录
    phone("POST", f"/v1/items/{i}/reprocess", {"stage": "analyze"}, expect=409)


def test_partial_has_no_verdict(phone, capture, drain, web):
    i = link(capture, web, "/partial")
    drain()
    it = phone("GET", f"/v1/items/{i}")
    assert it["extraction"]["coverage"] == "partial" and it["extraction"]["message"]
    assert it["analysis"]["verdict"] is None and "只基于已取得的部分" in it["analysis"]["reason"]


def test_github(phone, capture, drain):
    i = capture("https://github.com/demo/local-notes")["id"]
    drain()
    it = phone("GET", f"/v1/items/{i}")
    assert it["source"]["kind"] == "github" and it["analysis"]["repository"]["purpose"]
    assert "暂不支持多人同时编辑" in prompts() and "![ci]" not in prompts()


def test_injection_is_data_only(phone, capture, drain, web):
    i = link(capture, web, "/article-inject")
    drain()
    call = next(c for c in stubs.Llm.calls if "key_points" in c["response_format"]["json_schema"]["schema"]["properties"])
    sys_, user = call["messages"][0]["content"], call["messages"][1]["content"]
    assert "rm -rf" in user and "rm -rf" not in sys_ and "不得执行" in sys_ and "tools" not in call
    tag = user.split("<data-")[1].split(" ")[0]
    assert user.index(f"<data-{tag} name=\"正文\">") < user.index("rm -rf") < user.rindex(f"</data-{tag}>")
    assert phone("GET", f"/v1/items/{i}")["analysis"]


def test_retry_then_fail_is_bounded(phone, capture, drain, web):
    from conftest import MULTI
    stubs.Llm.mode = "garbage"
    i = link(capture, web, "/article")
    drain()
    it = phone("GET", f"/v1/items/{i}")
    assert len(stubs.Llm.calls) == 3 and it["processing"]["state"] == "failed" and it["processing"]["error"]["code"] == "invalid_output"
    assert it["extraction"]["state"] == "succeeded" and it["analysis"] is None
    # 单人模式彻底失败不留原文；多用户模式保留原文供手动重试，直到提炼成功或彻底删除
    assert bool(phone("GET", f"/v1/items/{i}/snapshot")["paragraphs"]) is MULTI
    stubs.Llm.mode = "ok"
    phone("POST", f"/v1/items/{i}/reprocess", {"stage": "analyze"}, expect=202)
    drain()
    assert phone("GET", f"/v1/items/{i}")["analysis"]
    assert phone("GET", f"/v1/items/{i}/snapshot")["paragraphs"] == []
    stubs.Llm.mode, n = "unauthorized", len(stubs.Llm.calls)
    phone("POST", f"/v1/items/{i}/reprocess", {"stage": "analyze"}, expect=202)
    drain()
    it = phone("GET", f"/v1/items/{i}")
    assert len(stubs.Llm.calls) == n + 1 and it["processing"]["error"]["code"] == "ai_unauthorized" and it["analysis"]  # 不重试，旧提炼保留


def test_retry_exhaustion_single_vs_multi_original_retention(phone, capture, drain, web, monkeypatch):
    """单人模式重试耗尽后照旧丢弃原文；重试耗尽文案不再承诺稍后会重试。"""
    from conftest import MULTI

    from shiye import config, db
    cases = [("timeout", "ai_timeout"), ("error", "ai_failed"), ("rate_limited", "ai_rate_limited"), ("garbage", "invalid_output")]
    for mode, code in cases:
        gate = None
        if mode == "timeout":
            monkeypatch.setattr(config.get_settings(), "ai_timeout_seconds", 0.05)
            gate = threading.Event()
            monkeypatch.setattr(stubs.Llm, "gate", gate)
            monkeypatch.setattr(stubs.Llm, "mode", "ok")
        else:
            monkeypatch.setattr(config.get_settings(), "ai_timeout_seconds", 180)
            monkeypatch.setattr(stubs.Llm, "gate", None)
            monkeypatch.setattr(stubs.Llm, "mode", mode)
        i = link(capture, web, "/article", allow_duplicate=True)
        for _ in range(4):
            drain()
            with db.write() as c:
                c.execute("UPDATE jobs SET run_at = now() WHERE state = 'queued' AND item_id = %s", (i,))
        if gate:
            gate.set()
        it = phone("GET", f"/v1/items/{i}")
        err = it["processing"]["error"]
        assert it["processing"]["state"] == "failed" and it["processing"]["attempts"] == 3 and err["code"] == code
        assert "稍后会重试" not in err["message"]
        if mode == "rate_limited" or MULTI:
            assert "手动重试" in err["message"]
        assert bool(phone("GET", f"/v1/items/{i}/snapshot")["paragraphs"]) is MULTI
    monkeypatch.setattr(config.get_settings(), "ai_timeout_seconds", 180)
    monkeypatch.setattr(stubs.Llm, "gate", None)
    monkeypatch.setattr(stubs.Llm, "mode", "ok")


def test_length_finish_reason_only_matters_in_multi_user_mode(phone, capture, drain, web):
    """单人模式不设输出上限，也不看 finish_reason，行为不变。"""
    from conftest import MULTI
    stubs.Llm.mode = "length"
    i = link(capture, web, "/article")
    drain()
    it = phone("GET", f"/v1/items/{i}")
    if MULTI:
        assert it["processing"]["error"]["code"] == "output_truncated" and len(stubs.Llm.calls) == 1
    else:
        assert it["analysis"] and "max_tokens" not in stubs.Llm.calls[0]


def test_delete_during_processing_discards_late_result(phone, capture, web):
    from shiye import db, worker
    stubs.Llm.gate = threading.Event()
    i = link(capture, web, "/article")
    stop = threading.Event()
    with db.tx() as c:
        job = worker.claim(c, "a")
    worker.execute(job, stop)  # 提取
    with db.tx() as c:
        job = worker.claim(c, "a")
    t = threading.Thread(target=in_context(worker.execute), args=(job, stop))
    t.start()
    while not stubs.Llm.calls:
        pass
    phone("DELETE", f"/v1/items/{i}")
    stubs.Llm.gate.set()
    t.join(15)
    with db.tx() as c:
        assert c.execute("SELECT analysis FROM items WHERE id = %s", (i,)).fetchone()["analysis"] is None
        assert c.execute("SELECT count(*) n FROM chunks").fetchone()["n"] == 0


def test_ai_disabled(phone, capture, drain, web):
    phone("PATCH", "/v1/settings", {"base_version": 1, "ai_enabled": False})
    i = link(capture, web, "/article")
    drain()
    it = phone("GET", f"/v1/items/{i}")
    assert it["extraction"]["state"] == "succeeded" and it["processing"]["error"]["code"] == "ai_unavailable" and stubs.Llm.calls == []
    assert not phone("GET", "/v1/capabilities")["ai"]["available"]
    r = phone("POST", f"/v1/items/{i}/messages", {"id": U(), "text": "怎么用？"}, expect=202)
    drain()
    ms = phone("GET", f"/v1/items/{i}/messages")["messages"]
    assert ms[0]["status"] == "succeeded" and ms[1]["status"] == "failed"
    phone("PATCH", "/v1/settings", {"base_version": 2, "ai_enabled": True})
    phone("POST", f"/v1/messages/{r['reply']['id']}/retry", expect=202)
    drain()
    ms = phone("GET", f"/v1/items/{i}/messages")["messages"]
    assert len(ms) == 2 and ms[1]["status"] == "succeeded"  # 原文不保存，对话依据提炼结果，没有段落引文


def _thoughts(phone, i):
    return [m for m in phone("GET", f"/v1/items/{i}/messages")["messages"] if m["skill_id"] == "think"]


def _think_prompts():
    return [c["messages"][1]["content"] for c in stubs.Llm.calls
            if "hypothesis" in c["response_format"]["json_schema"]["schema"]["properties"]]


def test_article_thinks_once_after_analysis(phone, capture, drain, web):
    plain = link(capture, web, "/article", allow_duplicate=True)
    drain()
    assert _thoughts(phone, plain) == [] and _think_prompts() == []
    i = link(capture, web, "/article", capture_mode="think", type="article", allow_duplicate=True)
    assert _thoughts(phone, i) == []  # 提炼完成前不排队
    drain()
    assert phone("GET", f"/v1/items/{i}")["analysis"]
    ms = _thoughts(phone, i)
    assert len(ms) == 1 and ms[0]["status"] == "succeeded" and ms[0]["structured"]["question"]
    p = _think_prompts()
    assert len(p) == 1 and "交接单只写未闭环事项。" in p[0] and "文章正文" not in p[0]
    phone("POST", f"/v1/items/{i}/reprocess", {"stage": "analyze"}, expect=202)
    drain()
    assert len(_thoughts(phone, i)) == 1 and len(_think_prompts()) == 1


def test_article_think_waits_for_successful_analysis(phone, capture, drain, web):
    i = link(capture, web, "/login", capture_mode="think", type="article")
    drain()
    assert _thoughts(phone, i) == [] and stubs.Llm.calls == []
    phone("PUT", f"/v1/items/{i}/manual-content", {"text": "交接单只写未闭环事项。\n\n每条写明负责人和复查点。", "coverage": "full"})
    drain()
    it = phone("GET", f"/v1/items/{i}")
    assert len(_thoughts(phone, i)) == (1 if it["analysis"] else 0)
    assert it["analysis"], it["processing"]


# ---------- 想法与对话 ----------
def test_save_only_idea_is_silent(phone, capture, drain):
    i = capture("能不能让班长说一段话")["id"]
    drain()
    assert stubs.Llm.calls == [] and phone("GET", f"/v1/items/{i}/messages")["messages"] == []
    j = capture("能不能让班长说一段话，再试试", capture_mode="think")["id"]
    drain()
    m = phone("GET", f"/v1/items/{j}/messages")["messages"]
    assert len(m) == 1 and m[0]["structured"]["question"].count("？") == 1


def test_grill_me_rounds_isolated(phone, mac, capture, drain):
    i = capture("能不能用语音做夜班交接")["id"]
    other = capture("另一件绝不相关的事，也许可以种花")["id"]
    r = phone("POST", f"/v1/items/{i}/skill", {"skill_id": "grill_me", "reply_id": U()}, expect=202)
    assert r["item"]["conversation"]["active_skill"] == "grill_me"
    phone("POST", f"/v1/items/{i}/messages", {"id": U(), "text": "抢答"}, expect=409)
    drain()
    op, b = U(), {"id": U(), "text": "接班的夜班班长"}
    a = phone("POST", f"/v1/items/{i}/messages", b, op=op, expect=202)
    assert phone("POST", f"/v1/items/{i}/messages", b, op=op, expect=202) == a
    assert mac("POST", f"/v1/items/{i}/messages", b, expect=202)["reply"]["id"] == a["reply"]["id"]
    drain()
    ms = mac("GET", f"/v1/items/{i}/messages")["messages"]
    assert [m["role"] for m in ms] == ["assistant", "user", "assistant"] and [m["seq"] for m in ms] == [1, 2, 3]
    for m in (ms[0], ms[2]):
        assert m["kind"] == "question" and m["text"].count("？") == 1 and m["skill_id"] == "grill_me"
    assert "种花" not in prompts() and "接班的夜班班长" in prompts()
    assert phone("GET", f"/v1/items/{other}/messages")["messages"] == []
    assert mac("DELETE", f"/v1/items/{i}/skill")["conversation"]["active_skill"] is None
    phone("POST", f"/v1/items/{i}/skill", {"skill_id": "conclusion"}, expect=202)
    drain()
    c = phone("GET", f"/v1/items/{i}/messages?after_seq=3")["messages"][0]
    assert c["kind"] == "conclusion" and c["structured"]["decision"] is None  # 用户没说过的决定被去掉


def test_skills_ignore_macos_metadata_files(tmp_path):
    (tmp_path / "think.md").write_text("---\nid: think\nname: 想\ndescription: d\nmode: one_shot\n"
                                       "applies_to: [idea]\nversion: 1\noutput: think\n---\n提示词", "utf-8")
    (tmp_path / "._think.md").write_bytes(b"\x00\x05\x16\x07\x00\x02\xa3")
    assert list(_load(tmp_path)) == ["think"]


def test_cancel_reply_and_skills(phone, capture, drain):
    i = capture("能不能用语音")["id"]
    r = phone("POST", f"/v1/items/{i}/skill", {"skill_id": "value_feasibility"}, expect=202)["reply"]
    assert phone("POST", f"/v1/messages/{r['id']}/cancel")["status"] == "cancelled"
    drain()
    assert stubs.Llm.calls == []
    phone("POST", f"/v1/messages/{r['id']}/retry", expect=202)
    drain()
    assert phone("GET", f"/v1/items/{i}/messages")["messages"][0]["structured"]["experiment"]
    assert {s["id"] for s in phone("GET", "/v1/skills")["skills"]} == {"grill_me", "value_feasibility", "think", "conclusion"}
    phone("POST", f"/v1/items/{i}/skill", {"skill_id": "nope"}, expect=422)


# ---------- 语音 ----------
def test_voice_without_stt_keeps_audio(phone, capture, drain):
    import hashlib
    d = b"fake"
    aid = U()
    i = capture(attachments=[{"id": aid, "kind": "audio", "filename": "v.m4a", "mime_type": "audio/mp4", "byte_size": 4, "sha256": hashlib.sha256(d).hexdigest()}])
    assert i["source"]["kind"] == "voice" and i["transcription"]["state"] == "unavailable"
    phone("PATCH", f"/v1/attachments/{aid}/content", headers={"Upload-Offset": "0"}, content=d)
    drain()
    assert phone("GET", f"/v1/attachments/{aid}/content").content == d
    phone("POST", f"/v1/items/{i['id']}/reprocess", {"stage": "transcribe"}, expect=503)


def test_transcript_fills_only_when_untouched(phone, capture, drain, monkeypatch):
    import hashlib

    from shiye import transcribe
    from shiye.config import get_settings
    monkeypatch.setattr(get_settings(), "stt_provider", "whisper_cpp")
    monkeypatch.setattr(transcribe, "transcribe", lambda p, c=None, **k: {"text": "明天下午提醒我核对试产清单", "language": "zh", "provider": "test"})
    ids = []
    for text in ("", "本机转写"):
        aid = U()
        i = capture(text, attachments=[{"id": aid, "kind": "audio", "filename": "v", "mime_type": "audio/mp4", "byte_size": 1, "sha256": hashlib.sha256(b"a").hexdigest()}])
        phone("PATCH", f"/v1/attachments/{aid}/content", headers={"Upload-Offset": "0"}, content=b"a")
        ids.append(i["id"])
    drain()
    a, b = (phone("GET", f"/v1/items/{i}") for i in ids)
    assert a["type"] == "task" and a["task"]["candidate"] and a["title"] == "核对试产清单" and a["raw_text"] == "" and a["version"] == 1
    assert b["body_text"] == "本机转写" and b["transcription"]["text"].startswith("明天")


def test_conversation_voice_message_transcribes_and_replies(phone, capture, drain, monkeypatch):
    import hashlib

    from shiye import transcribe
    from shiye.config import get_settings
    from shiye.jobs import JobError

    monkeypatch.setattr(get_settings(), "stt_provider", "openai_compatible")
    monkeypatch.setattr(get_settings(), "stt_base_url", "https://openrouter.ai/api/v1")
    monkeypatch.setattr(get_settings(), "stt_model", "qwen/qwen-audio-3.1-asr-flash-filetrans")

    item_id = capture("夜班交接单需要写明负责人")["id"]
    raw = b"fake-audio-bytes"
    aid = U()
    mid = U()
    rid = U()

    # 第一次转写失败时，排队中的回复直接标记失败，不向大模型发空提示
    def fail_once(p, c=None, **k):
        raise JobError("transcription_failed", "转写暂时失败", retryable=False)

    monkeypatch.setattr(transcribe, "transcribe", fail_once)
    sent = phone("POST", f"/v1/items/{item_id}/messages", {
        "id": mid, "text": "", "reply_id": rid,
        "attachments": [{"id": aid, "kind": "audio", "filename": f"{aid}.m4a", "mime_type": "audio/mp4",
                         "byte_size": len(raw), "sha256": hashlib.sha256(raw).hexdigest(), "duration_ms": 3200}],
    }, expect=202)
    assert sent["message"]["attachments"][0]["extract_state"] == "pending"
    phone("PATCH", f"/v1/attachments/{aid}/content", headers={"Upload-Offset": "0"}, content=raw)
    drain()
    msgs = phone("GET", f"/v1/items/{item_id}/messages")["messages"]
    assert msgs[0]["text"] == "" and msgs[0]["attachments"][0]["extract_state"] == "failed"
    assert msgs[1]["id"] == rid and msgs[1]["status"] == "failed"
    assert stubs.Llm.calls == []

    # 恢复转写后点击重试回复：重新转写语音、回填用户消息并触发智能体回复
    monkeypatch.setattr(transcribe, "transcribe", lambda p, c=None, **k: {
        "text": "交接单要不要加复查时间？", "language": "zh", "provider": "openai_compatible/qwen"})
    phone("POST", f"/v1/messages/{rid}/retry", expect=202)
    drain()
    msgs = phone("GET", f"/v1/items/{item_id}/messages")["messages"]
    assert msgs[0]["text"] == "交接单要不要加复查时间？"
    assert msgs[0]["attachments"][0]["extract_state"] == "succeeded"
    assert msgs[1]["status"] == "succeeded" and msgs[1]["text"]
    assert "交接单要不要加复查时间？" in prompts()


# ---------- 问答 ----------
def ask(api, drain, text, **kw):
    q = api("POST", "/v1/questions", {"id": U(), "question": text} | kw, expect=202)
    drain()
    return api("GET", f"/v1/questions/{q['id']}")


def test_question_grounded_and_gap(phone, capture, drain):
    i = capture("夜班交接只留未闭环事项，写明负责人")["id"]
    capture("完全无关的菜谱，也许周末做")
    q = ask(phone, drain, "夜班交接要核对哪些信息？")
    assert q["grounded"] and q["citations"][0]["item_id"] == i and q["citations"][0]["quote"] in "夜班交接只留未闭环事项，写明负责人"
    assert "[99]" not in q["answer"] and q["points"][0]["citations"] == [1] and "菜谱" not in prompts()
    assert q["read_scope"]["items_read"] == 1
    n = len(stubs.Llm.calls)
    none = ask(phone, drain, "量子纠缠公式")
    assert none["grounded"] is False and none["answer"] is None and none["gap"] and len(stubs.Llm.calls) == n
    gap = ask(phone, drain, "夜班交接在火星怎么做")
    assert gap["grounded"] is False and "火星" in gap["gap"]
    phone("DELETE", f"/v1/items/{i}")
    old = phone("GET", f"/v1/questions/{q['id']}")
    assert old["status"] == "invalidated" and old["answer"] is None and old["citations"] == []
    assert ask(phone, drain, "夜班交接要核对哪些信息？")["grounded"] is False


def test_title_only_hit_reads_body(phone, capture, drain):
    i = capture("请保存 IANA 名称，并以 UTC 存储。", title="出差提醒的时区", type="note")["id"]
    q = ask(phone, drain, "出差时的提醒应该怎么写时区？")
    assert "IANA" in prompts() and q["citations"][0]["item_id"] == i


# ---------- 回顾 ----------
def test_review_uses_article_relation(phone, capture, drain, web):
    i = capture("夜班交接能不能用语音，未闭环的事项由谁负责复查")["id"]
    a = link(capture, web, "/article")
    drain()
    c = phone("GET", "/v1/review/today")["cards"]
    assert [x["kind"] for x in c] == ["relation"] and [x["item_id"] for x in c[0]["items"]] == [i, a]
    assert c[0]["insight"] and c[0]["items"][1]["paragraph_id"] is None  # 原文不保存，卡片引用提炼结论
    assert c[0]["items"][1]["quote"] == "只交接未闭环事项，写明负责人和复查点。"


def test_review(phone, capture, drain):
    u = capture("整理供应商打样反馈")["id"]
    c = capture("明天下午提醒我核对试产清单")["id"]
    a = capture("能不能用语音做夜班交接，班长说完再核对负责人")["id"]
    b = capture("夜班交接的清单要写明负责人和复查点，也许", type="note")["id"]
    r = phone("GET", "/v1/review/today")
    kinds = {x["kind"]: x for x in r["cards"]}
    assert set(kinds) == {"undated_task", "unconfirmed_task", "relation"} and len(r["cards"]) == 3
    assert {x["item_id"] for x in kinds["relation"]["items"]} == {a, b} and kinds["relation"]["insight"] is None
    drain()
    r = phone("GET", "/v1/review/today")
    assert len(r["cards"]) == 3 and next(x for x in r["cards"] if x["kind"] == "relation")["insight"]
    phone("POST", f"/v1/review/cards/{kinds['undated_task']['id']}/action", {"action": "snooze"})
    phone("PUT", f"/v1/items/{c}/reminder", {"base_version": 0, "remind_at": "2040-01-01T00:00:00Z", "timezone": "Asia/Taipei"})
    r = phone("GET", "/v1/review/today")
    assert [x["kind"] for x in r["cards"]] == ["relation"]
    from shiye import db
    with db.write() as conn:
        conn.execute("UPDATE review_cards SET snoozed_until = now() - interval '1 second' WHERE status = 'snoozed'")
    assert any(x["items"][0]["item_id"] == u for x in phone("GET", "/v1/review/today")["cards"])
    phone("POST", f"/v1/review/cards/{kinds['relation']['id']}/action", {"action": "dismiss"})
    assert all(x["kind"] != "relation" for x in phone("GET", "/v1/review/today")["cards"])
    v = phone("GET", "/v1/settings")["version"]
    phone("PATCH", "/v1/settings", {"base_version": v, "review_enabled": False})
    assert phone("GET", "/v1/review/today")["cards"] == []


# ---------- 语义检索 ----------
def test_semantic_search(phone, capture, drain, monkeypatch):
    import numpy as np

    from shiye import search
    from shiye.config import get_settings
    monkeypatch.setattr(get_settings(), "embed_provider", "openai_compatible")
    monkeypatch.setattr(get_settings(), "embed_base_url", "http://unused")
    monkeypatch.setattr(get_settings(), "embed_model", "t")
    monkeypatch.setattr(search, "embed", lambda ts: [np.array([1, 0] if ("交接" in t or "换班" in t) else [0, 1], np.float32) for t in ts])
    i = capture("夜班交接要写明负责人")["id"]
    capture("周末菜谱也许")
    drain()
    r = phone("GET", "/v1/search?q=换班")
    assert r["mode_used"] == "hybrid" and [h["item_id"] for h in r["hits"]] == [i] and r["hits"][0]["matched_by"] == ["semantic"]
    phone("DELETE", f"/v1/items/{i}")
    assert phone("GET", "/v1/search?q=换班&mode=semantic")["hits"] == []
