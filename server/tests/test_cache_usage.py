"""识别结果加密暂存与模型、转写用量记录。零外网、零真实模型。"""
import shutil
import threading
import uuid

import pytest
import stubs
import test_social_multimodal as multimodal
from conftest import MULTI, in_context, set_limits, user_args
from test_social_multimodal import MediaStub, _json_route, _make_png
from test_video_frames import XHS, douyin, frame_calls, make_video, serve, stt_calls, use_stt

from shiye import config, db, reccache, transcribe, usage, worker
from shiye.jobs import JobError, Superseded

media_stub = multimodal.media_stub
needs_ffmpeg = pytest.mark.skipif(not shutil.which("ffmpeg"), reason="未安装 ffmpeg")
OCR = "夜班复查点：温度、压力、交接人签字"


def rows(sql, *args):
    with db.tx() as conn:
        return conn.execute(sql, args).fetchall()


def vision_calls():
    return [c for c in stubs.Llm.calls if "ocr_text" in c["response_format"]["json_schema"]["schema"]["properties"]]


def reprocess(phone, drain, item):
    stubs.Llm.calls.clear()
    phone("POST", f"/v1/items/{item['id']}/reprocess", {"stage": "analyze"}, expect=202)
    drain()
    got = phone("GET", f"/v1/items/{item['id']}")
    assert got["analysis"] and got["processing"]["state"] == "idle"
    return got


@pytest.fixture
def post(phone, capture, drain, media_stub):
    """一条带一张配图的小红书帖文。"""
    base, stub = media_stub
    serve(stub, "/img1.png", _make_png(), "image/png")
    stub.routes[XHS] = _json_route({"code": 200, "data": {"note": {"title": "图文", "desc": "配图说明文字内容。",
                                                                   "image_list": [{"url_default": f"{base}/img1.png"}]}}})
    item = capture("https://www.xiaohongshu.com/explore/65a1b2c3d4e5f600000000aa")
    drain()
    assert len(vision_calls()) == 1
    return item


def test_reprocess_reuses_encrypted_image_result(phone, drain, post, media_stub):
    _, stub = media_stub
    reprocess(phone, drain, post)
    assert not vision_calls() and len([c for c in stub.calls if c[1] == "/img1.png"]) == 1
    [r] = rows("SELECT kind, payload, expires_at - created_at ttl FROM recognition_cache")
    assert r["kind"] == "image" and r["ttl"].total_seconds() == 24 * 3600 and OCR.encode() not in bytes(r["payload"])
    tables = [t["tablename"] for t in rows("SELECT tablename FROM pg_tables WHERE schemaname = current_schema()")]
    for t in tables:  # 库里任何表都查不到识别出的明文
        assert not rows(f'SELECT 1 FROM "{t}" x WHERE position(%s IN x::text) > 0', OCR), t
    key_file = config.get_settings().data_dir / reccache.KEY_FILE
    assert key_file.stat().st_mode & 0o777 == 0o600
    export = phone.http.get("/v1/export", headers={"Authorization": f"Bearer {phone.token}"}).content
    assert b"recognition" not in export and key_file.read_bytes() not in export


def test_cache_expires_and_is_swept(phone, drain, post):
    with db.write() as c:
        c.execute("UPDATE recognition_cache SET expires_at = now() - interval '1 second'")
    reprocess(phone, drain, post)
    assert len(vision_calls()) == 1
    with db.write() as c:
        c.execute("UPDATE recognition_cache SET expires_at = now() - interval '1 second'")
    worker.tick()
    assert not rows("SELECT 1 FROM recognition_cache")


def test_deleting_the_item_clears_cache_at_once(phone, post):
    assert rows("SELECT 1 FROM recognition_cache")
    phone("DELETE", f"/v1/items/{post['id']}")
    assert not rows("SELECT 1 FROM recognition_cache")


@pytest.mark.parametrize("change", ["model", "key", "corrupt", "lost"])
def test_stale_or_unreadable_cache_is_a_miss(phone, drain, post, monkeypatch, change):
    key_file = config.get_settings().data_dir / reccache.KEY_FILE
    if change == "model":
        monkeypatch.setenv("SHIYE_VISION_MODEL", "another-model")
    elif change == "key":
        monkeypatch.setenv("SHIYE_CACHE_KEY", "a different secret")
    elif change == "lost":
        key_file.unlink()
    else:
        with db.write() as c:
            c.execute("UPDATE recognition_cache SET payload = %s", (b"garbage",))
    config.get_settings.cache_clear()
    reprocess(phone, drain, post)
    assert len(vision_calls()) == 1
    reprocess(phone, drain, post)  # 坏行被删除后重新写入，下一次照常命中
    assert not vision_calls()


def test_first_use_key_race_yields_one_key(tmp_path, monkeypatch):
    monkeypatch.setattr(config.get_settings(), "data_dir", tmp_path)
    got, gate = [], threading.Barrier(8)

    def go():
        gate.wait()
        got.append(reccache._file_key())
    threads = [threading.Thread(target=in_context(go)) for _ in range(8)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert len(got) == 8 and len(set(got)) == 1 and [p.name for p in tmp_path.iterdir()] == [reccache.KEY_FILE]


def test_media_id_ignores_signatures():
    same = [("https://a.cdn/202401/abc/1040g!nd_dft?sign=1", "http://b.cdn/202402/def/1040g!nd_prv?sign=2"),
            ("https://p3.pic/tos/obj123~tplv:q75.webp?x-expires=1", "https://p9.pic/tos/obj123~noop.webp?x-expires=2"),
            ("https://www.douyin.com/aweme/v1/play/?video_id=v1&sign=a", "https://www.douyin.com/aweme/v1/play/?video_id=v1&sign=b")]
    assert all(reccache.media_id(a) == reccache.media_id(b) for a, b in same)
    assert reccache.media_id("https://x/play/?video_id=v1") != reccache.media_id("https://x/play/?video_id=v2")


@needs_ffmpeg
def test_video_reprocess_skips_download_stt_and_vision(phone, capture, drain, media_stub, monkeypatch, tmp_path):
    base, stub = media_stub
    use_stt(monkeypatch, base)
    stub.stt_reply = {"text": "先备份数据库，再执行迁移命令。", "usage": {"cost": 0.0021}}
    serve(stub, "/v.mp4", make_video(tmp_path / "v.mp4"))
    douyin(stub, base)
    item = capture("https://www.douyin.com/video/7350810998023900001")
    drain()
    assert len(stt_calls(stub)) == 1 and len(frame_calls()) == 1
    [u] = rows("SELECT * FROM ai_usage WHERE purpose = 'transcribe'")
    assert u["ok"] and u["cost"] == 0.0021 and 2.9 < u["audio_seconds"] < 3.1 and u["model"] == "whisper-stub"
    reprocess(phone, drain, item)
    assert len(stt_calls(stub)) == 1 and not frame_calls() and len([c for c in stub.calls if c[1] == "/v.mp4"]) == 1
    assert len(rows("SELECT 1 FROM ai_usage WHERE purpose IN ('transcribe','social_frames')")) == 2  # 命中不计调用
    monkeypatch.setenv("SHIYE_STT_LANGUAGE", "en")
    config.get_settings.cache_clear()
    reprocess(phone, drain, item)
    assert len(stt_calls(stub)) == 2 and not frame_calls()


@needs_ffmpeg
def test_silent_video_reprocess_reuses_cache_and_stays_full(phone, capture, drain, media_stub, monkeypatch, tmp_path):
    base, stub = media_stub
    use_stt(monkeypatch, base)
    serve(stub, "/silent.mp4", make_video(tmp_path / "silent.mp4", audio=False))
    douyin(stub, base, "/silent.mp4")
    item = capture("https://www.douyin.com/video/7350810998023900099")
    drain()
    first = phone("GET", f"/v1/items/{item['id']}")
    assert first["extraction"]["state"] == "succeeded" and first["extraction"]["coverage"] == "full"
    assert first["extraction"]["message"] == "视频无音轨，以下依据画面提炼。"
    assert not stt_calls(stub) and len(frame_calls()) == 1
    assert len([c for c in stub.calls if c[1] == "/silent.mp4"]) == 1
    again = reprocess(phone, drain, item)
    assert again["extraction"]["state"] == "succeeded" and again["extraction"]["coverage"] == "full"
    assert again["extraction"]["message"] == "视频无音轨，以下依据画面提炼。"
    assert not stt_calls(stub) and not frame_calls()
    assert len([c for c in stub.calls if c[1] == "/silent.mp4"]) == 1


# ---------- 用量 ----------
@needs_ffmpeg
def test_cloud_transcription_is_recorded_and_capped(media_stub, monkeypatch, tmp_path):
    base, stub = media_stub
    use_stt(monkeypatch, base)
    src = tmp_path / "v.mp4"
    make_video(src)
    stub.stt_reply = {"error": {"message": "boom"}}
    with pytest.raises(JobError):
        transcribe.transcribe(src)
    [u] = rows("SELECT * FROM ai_usage")
    assert (u["ok"], u["error_code"], u["cost"]) == (False, "transcription_failed", None) and u["audio_seconds"] > 0
    ev = threading.Event()
    release = threading.Event()

    def slow(self):
        release.wait(10)
    monkeypatch.setattr(MediaStub, "do_POST", slow)
    threading.Timer(1.0, ev.set).start()
    try:
        with pytest.raises(Superseded):
            transcribe.transcribe(src, cancelled=ev)
    finally:
        release.set()
    assert [r["error_code"] for r in rows("SELECT error_code FROM ai_usage ORDER BY id")] == ["transcription_failed", "cancelled"]
    if MULTI:  # 多用户模式按每月转写时长
        set_limits(monthly_transcribe_minutes=0)
    else:
        monkeypatch.setenv("SHIYE_AI_MAX_CALLS_PER_DAY", "2")
        config.get_settings.cache_clear()
    try:
        with pytest.raises(JobError) as e:
            transcribe.transcribe(src)
    finally:
        if MULTI:
            set_limits(monthly_transcribe_minutes=1_000_000)
    assert e.value.code == ("transcription_budget_exceeded" if MULTI else "ai_budget_exceeded")
    assert len(rows("SELECT 1 FROM ai_usage")) == 2


@needs_ffmpeg
def test_local_whisper_is_not_counted(monkeypatch, tmp_path):
    src = tmp_path / "v.mp4"
    make_video(src)
    model = tmp_path / "ggml.bin"
    model.write_bytes(b"x")
    fake = tmp_path / "whisper"
    fake.write_text('#!/bin/sh\nwhile [ "$1" != "-of" ]; do shift; done\necho 本地转写结果 > "$2.txt"\n')
    fake.chmod(0o755)
    for k, v in {"stt_provider": "whisper_cpp", "stt_whisper_model": model, "stt_whisper_bin": str(fake),
                 "ai_max_calls_per_day": 0}.items():
        monkeypatch.setattr(config.get_settings(), k, v)
    assert transcribe.transcribe(src)["text"] == "本地转写结果" and not rows("SELECT 1 FROM ai_usage")


def test_daily_limit_holds_under_concurrency(daily_model_limit):
    daily_model_limit(5)
    ok, no, gate = [], [], threading.Barrier(16)

    def go():
        gate.wait()
        try:
            ok.append(usage.reserve(None, "vision", "p", "m", "v"))
        except JobError as e:
            no.append(e.code)
    threads = [threading.Thread(target=in_context(go)) for _ in range(16)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert len(ok) == 5 and no == ["ai_budget_exceeded"] * 11 and len(rows("SELECT 1 FROM ai_usage")) == 5


def test_usage_report_shows_missing_cost_as_not_provided(phone, drain, web, capture):
    capture(url=web + "/article")
    drain()
    with db.tx() as c:
        text = usage.format_report(usage.report(c, 7), 7)
    assert "article\tsynthetic-stub\t1\t0\t10\t5\t未提供\t未提供" in text and "article_verify" in text and "$0" not in text
    stubs.Llm.cost = 0.0005
    capture(url=web + "/article?v=" + uuid.uuid4().hex)
    drain()
    with db.tx() as c:
        text = usage.format_report(usage.report(c, 7), 7)
    assert "article\tsynthetic-stub\t2\t0\t20\t10\t未提供\t$0.000500（1 次未提供）" in text


def test_usage_command(monkeypatch, capsys):
    from shiye import cli

    rid = usage.reserve(None, "transcribe", "openai_compatible", "asr", "stt-1")
    usage.record(rid, error_code="transcription_failed", latency_ms=1, model="asr", audio_seconds=61.4)
    monkeypatch.setattr("sys.argv", ["shiye", "usage", *user_args()])
    with pytest.raises(SystemExit) as e:
        cli.main()
    out = capsys.readouterr().out
    assert e.value.code == 0 and "近 7 天" in out and "transcribe\tasr\t1\t1\t未提供\t未提供\t61 秒\t未提供" in out
