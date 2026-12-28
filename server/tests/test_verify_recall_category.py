"""逐条核对要点与判断、提炼和附件可问可关联、分类说明与迁移。用模型替身给出指定输出。"""
import importlib.util
import json
import re
import shutil
import uuid
from pathlib import Path

import psycopg
import pytest
import stubs
from conftest import MULTI
from test_grounding import STEPS, U, analyse, ask

from shiye import config, db, llm, processing, store
from shiye.jobs import JobError

ROOT = Path(__file__).resolve().parents[1]
GOOD = {"paragraph_id": "p1", "quote": STEPS[0][:20]}


def props_of(call):
    return call["response_format"]["json_schema"]["schema"]["properties"]


def calls(key):
    return [c for c in stubs.Llm.calls if key in props_of(c)]


@pytest.fixture
def answers(monkeypatch):
    """按请求种类覆盖替身输出。make(user) 返回要覆盖的字段。"""
    def use(article=None, verify=None, answer=None, recheck=None):
        real = stubs.reply

        def reply(props, user):
            base = real(props, user)
            make = recheck if props == {"supported", "problem"} else verify if "verdict_points" in props else article if "key_points" in props else (
                answer if "answerable" in props else None)
            return base | make(user) if make else base
        monkeypatch.setattr(stubs, "reply", reply)
    return use


def points(*texts, quote=GOOD):
    return {"key_points": [{"text": t, "quotes": [quote]} for t in texts]}


def item_after(phone, capture, drain, web):
    analyse(phone, capture, drain, web, STEPS)
    return phone("GET", "/v1/items?limit=1")["items"][0]


# ---------- 逐条核对 ----------
def test_point_with_fabricated_quote_is_dropped(phone, capture, drain, web, answers):
    answers(article=lambda u: {"key_points": [
        {"text": "有依据的要点。", "quotes": [GOOD]},
        {"text": "编造引文的要点。", "quotes": [{"paragraph_id": "p1", "quote": "原文里从来没有的一句话"}]},
        {"text": "没有引文的要点。", "quotes": []}]})
    a = analyse(phone, capture, drain, web, STEPS)
    assert a["key_points"] == ["有依据的要点。"] and a["evidence"] == [] and a["model"]["prompt_version"] == "article-8"
    with db.tx() as c:
        stored = json.dumps([r["analysis"] for r in c.execute("SELECT analysis FROM items WHERE analysis IS NOT NULL")],
                            ensure_ascii=False)
    assert "quote" not in stored and STEPS[0][:20] not in stored  # 引文与核对过程不落库


def test_real_quote_with_unsupported_claim_is_dropped(phone, capture, drain, web, answers):
    answers(article=lambda u: points("有依据的要点。", "引文是真的但结论不对。"),
            verify=lambda u: {"verdict_points": [{"index": 1, "supported": True}, {"index": 2, "supported": False}]})
    assert analyse(phone, capture, drain, web, STEPS)["key_points"] == ["有依据的要点。"]
    [call] = calls("verdict_points")
    assert "要点 2：引文是真的但结论不对。" in call["messages"][1]["content"] and STEPS[3] in call["messages"][1]["content"]


def test_absence_reasons_are_kept_and_unsupported_judgments_dropped(phone, capture, drain, web, answers):
    answers(article=lambda u: {"assessments": [{"dimension": "credibility", "level": "low", "reason": "没有给出来源。"},
                                               {"dimension": "clickbait", "level": "high", "reason": "标题承诺月入十万。"}]},
            verify=lambda u: {"verdict_reasons": [{"dimension": "credibility", "supported": True},
                                                  {"dimension": "clickbait", "supported": False}]})
    phone("PATCH", "/v1/settings", {"base_version": 1, "assessment_dimensions": dims()})
    a = analyse(phone, capture, drain, web, STEPS)
    assert [(x["dimension"], x["reason"]) for x in a["assessments"]] == [("credibility", "没有给出来源。")]
    assert "缺少数据" in calls("verdict_points")[0]["messages"][0]["content"]


def dims():
    return [{"id": i, "name": n, "description": "", "higher_is_better": False, "levels": ["低", "中", "高"]}
            for i, n in (("credibility", "依据"), ("clickbait", "标题党"))]


def rechecks():
    return [c for c in stubs.Llm.calls if set(props_of(c)) == {"supported", "problem"}]


NO = {"supported": False, "problem": "正文没有提到产量翻倍"}


def rejected_first(seen, field):
    def verify(u):
        seen.append(u)
        return {} if len(seen) > 1 else {field: NO}
    return verify


@pytest.mark.parametrize("field", ["verdict_one_line", "verdict_summary"])
def test_single_misjudgment_is_overruled_by_recheck(phone, capture, drain, web, answers, field):
    answers(verify=lambda u: {field: NO}, recheck=lambda u: {"supported": True, "problem": ""})
    assert analyse(phone, capture, drain, web, STEPS)
    assert len(calls("key_points")) == len(calls("verdict_points")) == 1
    [call] = rechecks()
    user = call["messages"][1]["content"]
    name, other = ("结论", "摘要") if field == "verdict_one_line" else ("摘要", "结论")
    assert f"{name}：" in user and f"{other}：" not in user and STEPS[3] in user
    assert NO["problem"] not in user and "要点 1：" not in user  # 独立复核：不带上次判定，也不带别的字段


def test_rejected_twice_regenerates_once(phone, capture, drain, web, answers):
    seen = []
    answers(verify=rejected_first(seen, "verdict_one_line"), recheck=lambda u: NO)
    assert analyse(phone, capture, drain, web, STEPS)
    assert len(calls("key_points")) == 2 and len(seen) == 2 and len(rechecks()) == 1
    assert NO["problem"] in calls("key_points")[1]["messages"][1]["content"]


@pytest.mark.parametrize("field", ["verdict_one_line", "verdict_summary"])
def test_unsupported_in_both_rounds_fails(phone, capture, drain, web, answers, field):
    answers(verify=lambda u: {field: NO}, recheck=lambda u: NO)
    assert analyse(phone, capture, drain, web, STEPS) is None
    it = phone("GET", "/v1/items?limit=1")["items"][0]
    assert it["processing"]["error"]["code"] == "ungrounded_output" and it["processing"]["error"]["retryable"]
    assert len(rechecks()) == len(calls("verdict_points")) >= 1  # 每轮生成后各复核一次（可重试错误，任务会跑多次）


def test_failed_recheck_never_passes(phone, capture, drain, web, answers, monkeypatch):
    answers(verify=lambda u: {"verdict_summary": NO})
    real = llm.complete

    def complete(out, system, user, **kw):
        if system == processing.RECHECK:
            raise JobError("ai_failed", "智能体返回错误。")
        return real(out, system, user, **kw)
    monkeypatch.setattr(llm, "complete", complete)
    assert analyse(phone, capture, drain, web, STEPS) is None
    assert phone("GET", "/v1/items?limit=1")["items"][0]["processing"]["error"]["code"] == "ai_failed"


@pytest.mark.parametrize("dimension", ["A[credibility]", " credibility ", "Ａ［ credibility ］", "理由 credibility：", "[credibility]"])
def test_decorated_ids_in_verdicts_are_accepted(phone, capture, drain, web, answers, dimension):
    answers(article=lambda u: points("甲。") | {"assessments": [{"dimension": "credibility", "level": "low", "reason": "没有给出来源。"}]},
            verify=lambda u: {"verdict_points": [{"index": "P1", "supported": True}],
                              "verdict_reasons": [{"dimension": dimension, "supported": True}]})
    phone("PATCH", "/v1/settings", {"base_version": 1, "assessment_dimensions": dims()})
    a = analyse(phone, capture, drain, web, STEPS)
    assert [x["dimension"] for x in a["assessments"]] == ["credibility"] and a["key_points"] == ["甲。"]
    [call] = calls("verdict_points")
    claims = call["messages"][1]["content"]
    assert "理由 credibility：" in claims and "A[" not in claims


def test_point_index_forms():
    assert [processing.PointSupportOut(index=v, supported=True).index for v in (2, "2", "P2", "要点 2", "1、2", "无")] == [2, 2, 2, 2, 0, 0]


def test_incomplete_verdicts_are_reverified_once(phone, capture, drain, web, answers):
    seen = []

    def verify(u):
        seen.append(u)
        return {"verdict_points": []} if len(seen) == 1 else {}
    answers(verify=verify)
    assert analyse(phone, capture, drain, web, STEPS)
    assert len(calls("key_points")) == 1 and len(seen) == 2 and not rechecks()


def test_all_points_rejected_fails(phone, capture, drain, web, answers):
    answers(article=lambda u: points("甲。"), verify=lambda u: {"verdict_points": [{"index": 1, "supported": False}]})
    assert item_after(phone, capture, drain, web)["processing"]["error"]["code"] == "ungrounded_output"


@pytest.mark.parametrize("failure", ["incomplete", "call"])
def test_failed_verification_never_passes(phone, capture, drain, web, answers, monkeypatch, failure):
    if failure == "incomplete":
        answers(verify=lambda u: {"verdict_points": []})
    else:
        real = llm.complete

        def complete(out, system, user, **kw):
            if kw["purpose"] == "article_verify":
                raise JobError("ai_failed", "智能体返回错误。")
            return real(out, system, user, **kw)
        monkeypatch.setattr(llm, "complete", complete)
    assert analyse(phone, capture, drain, web, STEPS) is None
    code = phone("GET", "/v1/items?limit=1")["items"][0]["processing"]["error"]["code"]
    assert code == ("invalid_output" if failure == "incomplete" else "ai_failed")
    if failure == "incomplete":  # 每次任务只生成一次、核对两次
        assert len(calls("verdict_points")) == 2 * len(calls("key_points"))


# ---------- 提炼与附件可问、可关联 ----------
def analysed_link(phone, capture, drain, web, answers, one_line):
    answers(article=lambda u: {"one_line": one_line})
    analyse(phone, capture, drain, web, STEPS)
    return phone("GET", "/v1/items?limit=1")["items"][0]


def pick(keyword):
    def answer(user):
        frags = re.findall(r"^\[(\d+)\] 来自《.*》\n(.*?)\n</data-", user, re.M | re.S)
        n, line = next((int(k), x) for k, v in frags for x in v.splitlines() if keyword in x)
        return {"answerable": True, "answer": f"见记录。[{n}]", "quotes": [{"n": n, "quote": line[:20]}], "points": [], "gap": None}
    return answer


def test_question_answers_from_analysis_only(phone, capture, drain, web, answers):
    it = analysed_link(phone, capture, drain, web, answers, "番茄工作法每轮二十五分钟")
    answers(answer=pick("番茄工作法"))
    q = ask(phone, drain, "番茄工作法每轮多久")
    assert q["grounded"] and [(c["field"], c["item_id"]) for c in q["citations"]] == [("analysis", it["id"])]
    user = calls("answerable")[-1]["messages"][1]["content"]
    assert "内容提炼" in user and "不能把它当原文引用" in calls("answerable")[-1]["messages"][0]["content"]
    assert q["model"]["prompt_version"] == "question-6"


def test_analysis_is_never_quoted_as_original_wording(phone, capture, drain, web, answers):
    analysed_link(phone, capture, drain, web, answers, "番茄工作法每轮二十五分钟")
    answers(answer=pick("番茄工作法"))
    q = ask(phone, drain, "番茄工作法那篇的原话是怎么写的")
    assert q["status"] == "succeeded" and not q["grounded"] and q["citations"] == [] and "只有系统整理的提炼" in q["gap"]


@pytest.mark.parametrize("raw, shown", [
    ("片段 1 是内容提炼，不含作者原话。", "收藏的记录是内容提炼，不含作者原话。"),
    ("片段只提到了每轮时长。", "收藏的记录只提到了每轮时长。"),
    ("片段 1、2 和片段 3 都没有写价格", "收藏的记录都没有写价格"),
    ("第 2 个片段没有写日期", "收藏的记录没有写日期"),
    ("这些片段 1-3 没有写日期", "收藏的记录没有写日期"),
    ("见片段 [1]。另见片段2。", "见收藏的记录 [1]。另见收藏的记录。"),
    ("片段 1 和 3 个步骤都有写", "收藏的记录和 3 个步骤都有写"),
    ("代码片段 2 用来读配置 [1]，视频片段只有十秒。", "代码片段 2 用来读配置 [1]，视频片段只有十秒。"),
    (None, None)])
def test_hide_fragments(raw, shown):
    assert processing.hide_fragments(raw) == shown


def test_answers_never_show_fragment_numbers(phone, capture, drain, web, answers):
    analysed_link(phone, capture, drain, web, answers, "番茄工作法每轮二十五分钟")
    base = pick("番茄工作法")
    answers(answer=lambda u: base(u) | {
        "answer": "片段 1 写明每轮二十五分钟。" + base(u)["answer"], "gap": "片段 1 没有写休息时长。",
        "points": [{"text": "片段 1 提到每轮时长", "kind": "source", "citations": [base(u)["quotes"][0]["n"]]}]})
    q = ask(phone, drain, "番茄工作法每轮多久")
    assert q["grounded"] and q["answer"].startswith("收藏的记录写明每轮二十五分钟。") and "[1]" in q["answer"]
    assert q["gap"] == "收藏的记录没有写休息时长。" and q["points"][0]["text"] == "收藏的记录提到每轮时长"
    system = calls("answerable")[-1]["messages"][0]["content"]
    assert "不要出现“片段”及其编号" in system and "没有缺少就为 null" in system


def test_question_answers_from_attachment_text(phone, capture, drain, answers):
    it = capture("一张照片")
    with db.write() as c:
        c.execute("INSERT INTO attachments (id, item_id, kind, filename, mime_type, byte_size, sha256, state, extract_state, "
                  "extracted_text) VALUES (%s,%s,'image','w.jpg','image/jpeg',1,%s,'ready','succeeded',%s)",
                  (uuid.uuid4(), it["id"], "0" * 64, "图中文字：冷却水压力上限零点六兆帕"))
        store.reindex(c, it["id"])
    answers(answer=pick("冷却水压力"))
    q = ask(phone, drain, "冷却水压力上限是多少")
    assert q["grounded"] and q["citations"][0]["field"] == "attachment" and q["citations"][0]["item_id"] == it["id"]


def test_relations_recall_topics_only_in_analysis(phone, capture, drain, web, answers):
    old = analysed_link(phone, capture, drain, web, answers, "液冷机柜漏液检测要点")
    answers(article=lambda u: {"relations": [{"ref": "R1", "reason": "同一主题"}]})
    phone("PATCH", "/v1/items/" + old["id"], {"base_version": old["version"], "title": "无关标题"})
    stubs.Llm.calls.clear()
    i = capture(url=f"{web}/gone?n={U()}")["id"]
    drain()
    phone("PUT", f"/v1/items/{i}/manual-content", {"title": "液冷机柜漏液检测", "text": "\n\n".join(STEPS), "coverage": "full"})
    drain()
    assert "液冷机柜漏液检测要点" in calls("key_points")[-1]["messages"][1]["content"]
    assert [r["item_id"] for r in phone("GET", f"/v1/items/{i}")["analysis"]["relations"]] == [old["id"]]


# ---------- 分类 ----------
@pytest.fixture
def default_categories():
    def reset():
        with db.write() as c:
            c.execute("UPDATE settings SET categories = DEFAULT, assessment_dimensions = DEFAULT, category_notes = DEFAULT")
            sql = (ROOT / "shiye/migrations/0008_category_notes_usage_cache.sql").read_text("utf-8")
            c.execute(sql[sql.index("UPDATE settings s SET"):sql.index("-- 模型与转写用量")])
    reset()
    yield
    reset()


def test_category_notes_defaults_pruning_and_validation(phone, default_categories):
    s = phone("GET", "/v1/settings")
    assert len(s["categories"]) == 12 and list(sorted(s["category_notes"])) == sorted(s["categories"])
    assert "智能体" in s["category_notes"]["AI 与大模型"] and "编程助手" in s["category_notes"]["AI 与大模型"]
    assert all(len(v) <= 100 for v in s["category_notes"].values())
    v = s["version"]
    # 旧客户端只改分类列表
    s = phone("PATCH", "/v1/settings", {"base_version": v, "categories": ["健康", "新分类", "其他"]})
    assert set(s["category_notes"]) == {"健康", "其他"}
    bad = {"base_version": v + 1, "category_notes": {"不存在": "x"}}
    assert phone("PATCH", "/v1/settings", bad, expect=422)["error"]["details"]["fields"][0]["field"] == "category_notes"
    phone("PATCH", "/v1/settings", {"base_version": v + 1, "category_notes": {"健康": "长" * 101}}, expect=422)
    s = phone("PATCH", "/v1/settings", {"base_version": v + 1, "category_notes": {"新分类": "说明", "健康": "  "}})
    assert s["category_notes"] == {"新分类": "说明"}


def test_category_prompt_and_matching(phone, capture, drain, web, answers, default_categories):
    answers(article=lambda u: {"category": " AI与大模型 "})
    assert analyse(phone, capture, drain, web, STEPS)["category"] == "AI 与大模型"
    user = calls("key_points")[0]["messages"][1]["content"]
    assert "- AI 与大模型：大模型、智能体" in user and "兜底分类：其他。有任何一个具体分类合适时不得选它。" in user
    cats = ["AI 与大模型", "C++", "其他"]
    assert processing.match_category("AI　与 大模型", cats) == "AI 与大模型" and processing.match_category("Ｃ＋＋", cats) == "C++"
    assert processing.match_category("大模型", cats) == "其他"


@pytest.mark.skipif(MULTI, reason="验证单人模式 public 的升级路径，多用户迁移见 test_multi_user")
@pytest.mark.parametrize("custom", [False, True])
def test_migration_from_empty_and_from_0007(tmp_path, monkeypatch, custom):
    base = config.get_settings().database_url.get_secret_value()
    name = f"mig_{uuid.uuid4().hex}"
    with psycopg.connect(base, autocommit=True) as c:
        c.execute(f"CREATE DATABASE {name}")
    url = base.rsplit("/", 1)[0] + "/" + name
    monkeypatch.setenv("SHIYE_DATABASE_URL", url)
    config.get_settings.cache_clear()
    try:
        if custom:  # 先停在 0007 并改过分类
            old = tmp_path / "m"
            old.mkdir()
            for p in db.MIGRATIONS.glob("000[1-7]_*.sql"):
                shutil.copy(p, old)
            with monkeypatch.context() as m:
                m.setattr(db, "MIGRATIONS", old)
                assert len(db.migrate()) == 7
            with psycopg.connect(url, autocommit=True) as c:
                c.execute("""UPDATE settings SET categories = '["健康", "我的项目", "其他"]'::jsonb""")
            assert db.migrate() == ["0008_category_notes_usage_cache.sql", "0009_item_read.sql",
                                    "0010_cleared_body_index.sql", "0011_voice_tasks.sql",
                                    "0012_agents.sql", "0013_storage_only.sql", "0014_processing_scope.sql"]
        else:
            assert len(db.migrate()) == 14
        assert db.migrate() == []
        with psycopg.connect(url) as c:
            cats, notes = c.execute("SELECT categories, category_notes FROM settings").fetchone()
            assert c.execute("SELECT to_regclass('voice_proposals')").fetchone()[0] == "voice_proposals"
            cols = {r[0] for r in c.execute(
                "SELECT column_name FROM information_schema.columns WHERE table_name = 'items'"
            ).fetchall()}
            assert {"transcript_revision", "supplements", "capture_context_item_id", "storage_only"} <= cols
        assert (cats == ["健康", "我的项目", "其他"] and set(notes) == {"健康", "其他"}) if custom else (
            len(cats) == 12 and set(notes) == set(cats))
    finally:
        config.get_settings.cache_clear()
        with psycopg.connect(base, autocommit=True) as c:
            c.execute(f"DROP DATABASE {name} WITH (FORCE)")


# ---------- 分类实测脚本（离线部分） ----------
def script():
    spec = importlib.util.spec_from_file_location("category_check", ROOT / "scripts/category_check.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def test_category_check_samples_and_scoring(tmp_path, default_categories):
    mod = script()
    samples = mod.load_samples()
    with db.tx() as c:
        prefs = store.settings_row(c)
    assert len(samples) >= 12 and {s["expected"] for s in samples} <= set(prefs["categories"])
    assert sum("智能体" in s["text"] or "Agent" in s["text"] for s in samples) >= 2
    lines, right, total = mod.score([{"id": "a", "expected": "健康", "got": "健康"}, {"id": "b", "expected": "健康", "got": "其他"},
                                     {"id": "c", "expected": "健康", "got": None, "error": "ai_timeout"},
                                     {"id": "d", "expected": "无此类", "got": None, "skipped": True}])
    assert (right, total) == (1, 3) and lines[-1] == "准确率：1/3（33%）" and "调用失败（ai_timeout）" in lines[2]
    bad = tmp_path / "s.json"
    bad.write_text('[{"id": "a", "title": "t", "text": "x"}]', "utf-8")
    with pytest.raises(ValueError):
        mod.load_samples(bad)
    assert mod.classify(samples[0], prefs) == "职场成长"  # 替身固定返回值，验证脚本能走通同一套提示词
