"""提炼与问答的说法必须与系统记录一致。用模型替身给出指定输出，不涉及真实模型。"""
import re
import uuid

import pytest
import stubs

U = lambda: str(uuid.uuid4())  # noqa: E731
SAID = "明天下午提醒我联系模具厂确认交期"
SOON, LATER = "2040-01-01T07:00:00Z", "2040-01-02T07:00:00Z"


@pytest.fixture
def model(monkeypatch):
    """按片段内容生成回答，并留下发给模型的资料。"""
    seen = {}

    def use(make):
        real = stubs.reply

        def reply(props, user):
            if "answerable" not in props and "key_points" not in props:
                return real(props, user)
            seen["user"] = user
            # 长文分段后资料里只有要点，没有段落标记，替身改用固定的一段
            paras = user if re.search(r"^\[p1 section=1 ", user, re.M) else f"[p1 section=1 text] {STEPS[0]}"
            base = real(props, paras) if "key_points" in props else {"answerable": True, "answer": None, "points": [], "quotes": [], "states": [], "gap": None}
            return base | make(user)
        monkeypatch.setattr(stubs, "reply", reply)
        return seen
    return use


def code_of(user, n=1):
    return re.search(rf"^片段 (?:\d+、)*{n}(?:、\d+)*：(\w+)，", user, re.M)[1]


def ask(api, drain, text, **kw):
    q = api("POST", "/v1/questions", {"id": U(), "question": text} | kw, expect=202)["id"]
    drain()
    return api("GET", f"/v1/questions/{q}")


def remind(api, i, at=SOON, base=0):
    return api("PUT", f"/v1/items/{i}/reminder", {"base_version": base, "remind_at": at, "timezone": "Asia/Taipei"})


def report(api, r, state):
    api("POST", f"/v1/reminders/{r['id']}/deliveries", {"plan_version": r["plan_version"], "state": state, "occurred_at": "2026-12-19T02:00:00Z"})


def setup_state(phone, i, state):
    from shiye import db
    if state in ("open", "pending"):
        return
    if state in ("paused", "dropped"):
        phone("POST", f"/v1/items/{i}/task-status", {"status": state})
        return
    r = remind(phone, i)
    if state == "registered":
        report(phone, r, "registered")
    elif state in ("due", "overdue"):
        with db.write() as c:  # overdue：已过时间但后台还没有改成 due
            c.execute("UPDATE reminders SET remind_at = now() - interval '1 hour'")
            if state == "due":
                c.execute("UPDATE reminders SET status = 'due'")
    elif state == "cancelled":
        phone("DELETE", f"/v1/items/{i}/reminder?base_version=1")
    elif state == "completed":
        phone("POST", f"/v1/items/{i}/task-status", {"status": "done"})


@pytest.mark.parametrize("state,code,says,never", [
    ("pending", "pending", "尚未设置提醒，确认前不会提醒。识别到的时间是 2026-12-20 15:00（Asia/Taipei）", "已安排"),
    ("open", "open", "没有设置提醒", "已安排"),
    ("scheduled", "scheduled", "提醒已安排在 2040-01-01 15:00（Asia/Taipei），但还没有设备登记", "尚未设置"),
    ("registered", "scheduled", "提醒已安排在 2040-01-01 15:00（Asia/Taipei），设备已登记", "可能不会弹出"),
    ("due", "due", "已到，待办尚未完成", "已安排"),
    ("overdue", "due", "已到，待办尚未完成", "已安排"),
    ("cancelled", "cancelled", "提醒已取消，目前没有提醒", "已安排"),
    ("completed", "completed", "待办已完成，不会再提醒", "已安排"),
    ("paused", "paused", "待办已搁置，不会提醒", "已安排"),
    ("dropped", "dropped", "待办已放弃，不会再提醒", "已安排"),
])
def test_reminder_state_comes_from_the_system(phone, capture, drain, model, state, code, says, never):
    text = "联系模具厂确认交期" if state == "open" else SAID
    i = capture(text, type="task")["id"]
    setup_state(phone, i, state)
    seen = model(lambda u: {"answer": f"原话是“{text}”。[1]", "quotes": [{"n": 1, "quote": text}], "states": [{"n": 1, "state": code_of(u)}]})
    q = ask(phone, drain, "联系模具厂确认交期的原话是什么？会提醒我吗？")
    assert code_of(seen["user"]) == code
    assert q["grounded"] and q["answer"].startswith(f"原话是“{text}”。[1]\n系统状态：") and says in q["answer"] and never not in q["answer"]
    # 状态不是原文，不会出现在引用里
    assert [c["quote"] for c in q["citations"]] == [text] and q["model"]["prompt_version"] == "question-5"


def test_state_contradicting_the_system_is_discarded(phone, capture, drain, model):
    capture(SAID)
    model(lambda u: {"answer": "提醒已经安排好了。[1]", "quotes": [{"n": 1, "quote": SAID}], "states": [{"n": 1, "state": "scheduled"}]})
    q = ask(phone, drain, "联系模具厂确认交期会提醒吗？")
    assert q["status"] == "failed" and q["error"]["code"] == "ungrounded_output" and q["answer"] is None


def test_state_cannot_be_quoted_as_the_users_words(phone, capture, drain, model):
    capture(SAID)
    model(lambda u: {"answer": "记录写明尚未设置提醒。[1]", "quotes": [{"n": 1, "quote": "尚未设置提醒，确认前不会提醒"}]})
    assert ask(phone, drain, "联系模具厂确认交期会提醒吗？")["status"] == "failed"


def test_state_only_answer_and_gap(phone, capture, drain, model):
    i = capture(SAID)["id"]
    model(lambda u: {"states": [{"n": 1, "state": code_of(u)}, {"n": 99, "state": "scheduled"}]})
    q = ask(phone, drain, "联系模具厂确认交期会提醒吗？")
    assert q["grounded"] and q["answer"].startswith("系统状态：时间待确认，尚未设置提醒")
    assert [(c["item_id"], c["quote"]) for c in q["citations"]] == [(i, SAID)]
    assert "对应记录 [1]" in q["answer"]
    model(lambda u: {"answerable": False, "gap": "没有写模具厂的电话。", "states": [{"n": 1, "state": code_of(u)}]})
    q = ask(phone, drain, "联系模具厂确认交期的电话是多少？会提醒吗？")
    assert not q["grounded"] and q["answer"] is None and q["citations"] == []
    assert "缺少" in q["gap"] and "\n系统状态：时间待确认，尚未设置提醒" in q["gap"]


def test_states_of_several_records_are_named(phone, capture, drain, model):
    a, b = capture(SAID, title="催交期")["id"], capture("联系模具厂确认交期的备用方案，也许", type="idea", title="备用")["id"]
    remind(phone, a)
    model(lambda u: {"answer": "共有两条。[1][2]", "quotes": [], "states": [{"n": int(n), "state": code_of(u, n)} for n in re.findall(r"^\[(\d+)\] 来自", u, re.M)]})
    q = ask(phone, drain, "联系模具厂确认交期")
    assert "《催交期》系统状态：提醒已安排在" in q["answer"] and "《备用》系统状态：这条记录不是待办，没有设置提醒。" in q["answer"]
    assert {c["item_id"] for c in q["citations"]} == {a, b}


def test_title_is_not_offered_as_another_original(phone, capture, drain, model):
    capture(SAID, title="联系模具厂确认交期")
    seen = model(lambda u: {"answer": "见原话。[1]", "quotes": [{"n": 1, "quote": SAID}]})
    q = ask(phone, drain, "联系模具厂确认交期这句原话是什么？")
    assert re.findall(r"^\[\d+\] 来自.*\n(.+)$", seen["user"], re.M) == [SAID]
    assert q["citations"][0]["field"] == "body" and q["read_scope"]["fragments_read"] == 1


def test_title_equal_to_text_is_the_original(phone, capture, drain, model):
    said = "模具厂交期表放在二号柜"
    i = capture(said)
    assert i["title"] == i["body_text"] == said
    seen = model(lambda u: {"answer": "见原话。[1]", "quotes": [{"n": 1, "quote": said}]})
    q = ask(phone, drain, "模具厂交期表这句原话是什么？")
    assert "片段 1：正文" in seen["user"] and "：标题" not in seen["user"] and q["citations"][0]["quote"] == said


def test_lone_title_is_labelled_as_title(phone, capture, drain, model, web):
    capture(url=web + "/gone", title="模具厂交期说明")
    drain()
    seen = model(lambda u: {"answerable": False, "gap": "只有标题。"})
    ask(phone, drain, "模具厂交期说明的原文是什么？")
    assert re.findall(r"^\[\d+\] 来自.*\n(.+)$", seen["user"], re.M) == ["模具厂交期说明"] and "\n片段 1：标题\n" in seen["user"]


# ---------- 提炼 ----------
STEPS = [f"第 {n} 步，完成第 {n} 项核对并记下读数，读数不符时回到第 {n - 1} 步重做。" for n in range(2, 12)]


def analyse(phone, capture, drain, web, text, coverage="full"):
    i = capture(url=f"{web}/gone?n={U()}")["id"]
    drain()
    phone("PUT", f"/v1/items/{i}/manual-content", {"title": "核对步骤", "text": "\n\n".join(text), "coverage": coverage})
    drain()
    return phone("GET", f"/v1/items/{i}")["analysis"]


def test_fabricated_evidence_is_rejected(phone, capture, drain, web, model):
    model(lambda u: {"key_points": [{"text": "编造的要点。", "quotes": [{"paragraph_id": "p1", "quote": "这句话原文里根本没有出现过"}]}]})
    capture(url=f"{web}/gone?n={U()}")
    drain()
    i = capture(url=f"{web}/gone?n={U()}")["id"]
    drain()
    phone("PUT", f"/v1/items/{i}/manual-content", {"title": "核对步骤", "text": "\n\n".join(STEPS), "coverage": "full"})
    drain()
    it = phone("GET", f"/v1/items/{i}")
    assert it["analysis"] is None and it["processing"]["error"]["code"] == "ungrounded_output"


def test_custom_dimensions_and_categories(phone, capture, drain, web, model):
    dims = [{"id": "ai_written", "name": "AI 味", "description": "是否像模型批量生成的空话。", "higher_is_better": False,
             "levels": ["像人写的", "有些模板", "AI 味重"]}]
    phone("PATCH", "/v1/settings", {"base_version": 1, "assessment_dimensions": dims, "categories": ["制造现场", "杂项"]})
    seen = model(lambda u: {"category": "不在列表里", "assessments": [
        {"dimension": "ai_written", "level": "medium", "reason": "套话较多。"}, {"dimension": "clickbait", "level": "high", "reason": "x"}]})
    a = analyse(phone, capture, drain, web, STEPS)
    assert "ai_written（AI 味，越高越差）：是否像模型批量生成的空话。" in seen["user"] and "可选分类：制造现场、杂项" in seen["user"]
    assert a["category"] == "杂项"  # 不在设置里的分类归到最后一个
    assert a["assessments"] == [{"dimension": "ai_written", "label": "AI 味", "level": "medium", "level_label": "有些模板",
                                 "reason": "套话较多。", "higher_is_better": False}]
    assert a["model"]["prompt_version"] == "article-8"
    bad = {"base_version": 2, "assessment_dimensions": [dims[0], dims[0]]}
    assert phone("PATCH", "/v1/settings", bad, expect=422)
    assert phone("PATCH", "/v1/settings", {"base_version": 2, "categories": []}, expect=422)


def test_extent_follows_the_source_field(phone, capture, drain, web, model, monkeypatch):
    from shiye.config import get_settings
    seen = model(lambda u: {})
    analyse(phone, capture, drain, web, STEPS)
    assert "\n正文范围：完整\n" in seen["user"]
    analyse(phone, capture, drain, web, STEPS, "partial")
    assert "\n正文范围：仅部分\n" in seen["user"]
    long = [f"{t}{'补充说明。' * 900}" for t in STEPS]
    analyse(phone, capture, drain, web, long)
    assert "\n正文范围：完整，篇幅较长，下面是分段提取的要点\n" in seen["user"]
    monkeypatch.setattr(get_settings(), "ai_max_input_chars", 10000)
    a = analyse(phone, capture, drain, web, long)
    assert "\n正文范围：完整，篇幅较长，下面是前 2 部分的要点\n" in seen["user"] and "只分析了前 2 部分" in a["limitations"]

@pytest.mark.parametrize("declared", [True, False])
@pytest.mark.parametrize("answerable", [True, False])
def test_model_prose_cannot_promise_a_reminder(phone, capture, drain, model, declared, answerable):
    capture(SAID)
    promise = "到时会有通知，已经替你安排妥当。"
    model(lambda u: {"answerable": answerable, "answer": promise + "[1]" if answerable else None,
                     "points": [{"text": promise, "kind": "inference", "citations": [1]}],
                     "quotes": [{"n": 1, "quote": SAID}] if answerable else [],
                     "states": [{"n": 1, "state": "pending"}] if declared else [], "gap": promise})
    q = ask(phone, drain, "联系模具厂确认交期的原话是什么？会提醒我吗？")
    assert q["status"] == "succeeded" and promise not in str(q)
    if answerable:
        assert SAID in q["answer"] and "尚未设置提醒" in q["answer"]
    elif declared:
        assert "尚未设置提醒" in q["gap"]


def test_title_alone_cannot_supply_original(phone, capture, drain, model, web):
    title = "模具厂交期说明"
    capture(url=web + "/gone", title=title)
    drain()
    model(lambda u: {"answer": f"原话是“{title}”。[1]", "quotes": [{"n": 1, "quote": title}]})
    q = ask(phone, drain, "模具厂交期说明的原话是什么？")
    assert not q["grounded"] and not q["citations"] and not q["answer"]


def test_partial_reason_from_fetch(phone, capture, drain, model, web):
    seen = model(lambda u: {})
    i = capture(url=web + "/partial")["id"]
    drain()
    item = phone("GET", f"/v1/items/{i}")
    note = item["extraction"]["message"]
    a = item["analysis"]
    assert note and a["verdict"] is None and a["reason"].startswith(note.rstrip("。")) and "只基于已取得的部分" in a["reason"]
    assert f"正文范围：仅部分\n说明：{note}\n" in seen["user"]


def test_manual_reason_follows_coverage(phone, capture, drain, model, web):
    seen = model(lambda u: {})
    assert analyse(phone, capture, drain, web, STEPS)["reason"] == ""
    a = analyse(phone, capture, drain, web, STEPS, "partial")
    assert a["verdict"] is None and a["reason"] == "由你补充的部分正文。提炼只基于已取得的部分。"
    assert "正文范围：仅部分\n说明：由你补充的部分正文。\n" in seen["user"]


def test_task_quote_keeps_literal_brackets(phone, capture, drain, model):
    text = SAID + "，参考编号[58]"
    capture(text, type="task")
    model(lambda u: {"answer": "安排妥当。[1]", "quotes": [{"n": 1, "quote": text}]})
    q = ask(phone, drain, "联系模具厂确认交期的原话是什么？")
    assert text in q["answer"] and "安排妥当" not in q["answer"] and "尚未设置提醒" in q["answer"]


def test_unrelated_task_does_not_replace_note_answer(phone, capture, drain, model):
    capture(SAID, type="task")
    text = "联系模具厂确认交期时要写明批次号"
    capture(text, type="note")
    def reply(u):
        n = int(re.search(rf"^\[(\d+)\] 来自.*\n{text}$", u, re.M)[1])
        return {"answer": f"要写批次号。[{n}]", "quotes": [{"n": n, "quote": text}],
                "points": [{"text": "写批次号", "kind": "source", "citations": [n]}]}
    model(reply)
    q = ask(phone, drain, "联系模具厂确认交期时要写什么？")
    assert q["read_scope"]["items_read"] == 2
    assert q["answer"] == "要写批次号。[1]" and q["points"][0]["text"] == "写批次号"
