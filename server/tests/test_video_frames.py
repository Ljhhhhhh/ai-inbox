"""视频画面识别、配图并行识别与识图思考参数。ffmpeg 在本地合成视频，零外网、零真实模型。"""
import shutil
import tempfile
import threading
import time
from pathlib import Path

import numpy as np
import pytest
import stubs
import test_social_multimodal as multimodal
from conftest import in_context
from test_social_multimodal import _json_route, _make_png, article_input

from shiye import config, db, fetch, frames, llm, proc, social, worker
from shiye.jobs import JobError, Superseded

media_stub = multimodal.media_stub
needs_ffmpeg = pytest.mark.skipif(not shutil.which("ffmpeg"), reason="未安装 ffmpeg")
DOUYIN = "/api/v1/douyin/app/v3/fetch_one_video"
XHS = "/api/v1/xiaohongshu/app_v2/get_note_detail"


def make_video(path: Path, *, audio: bool = True) -> bytes:
    """三段差别很大的画面，每段 1 秒。"""
    args = ["ffmpeg", "-nostdin", "-v", "error", "-y"]
    for src in ("testsrc", "smptebars", "rgbtestsrc"):
        args += ["-f", "lavfi", "-i", f"{src}=size=320x240:rate=10:duration=1"]
    if audio:
        args += ["-f", "lavfi", "-i", "sine=frequency=440:duration=3"]
    args += ["-filter_complex", "[0:v][1:v][2:v]concat=n=3:v=1:a=0[v]", "-map", "[v]"]
    if audio:
        args += ["-map", "3:a", "-c:a", "aac"]
    assert proc.run([*args, "-c:v", "mpeg4", str(path)], timeout=60)[0] == 0
    return path.read_bytes()


@pytest.fixture(scope="module")
def videos(tmp_path_factory):
    d = tmp_path_factory.mktemp("videos")
    return {"sound": make_video(d / "a.mp4"), "silent": make_video(d / "b.mp4", audio=False)}


def use_stt(monkeypatch, base):
    monkeypatch.setenv("SHIYE_STT_PROVIDER", "openai_compatible")
    monkeypatch.setenv("SHIYE_STT_BASE_URL", base)
    monkeypatch.setenv("SHIYE_STT_MODEL", "whisper-stub")
    config.get_settings.cache_clear()


def douyin(stub, base, path="/v.mp4", *, desc="部署步骤演示视频简介", music=None, duration=15000):
    aweme = {"desc": desc, "duration": duration, "video": {"play_addr": {"url_list": [base + path]}}}
    if music:
        aweme["music"] = {"play_url": {"url_list": [base + music]}}
    stub.routes[DOUYIN] = _json_route({"code": 200, "data": {"aweme_detail": aweme}})


def serve(stub, path, data, ctype="video/mp4"):
    stub.routes[path] = (200, {"Content-Type": ctype}, data)


def run(phone, capture, drain, n=1):
    item = capture(f"https://www.douyin.com/video/73508109980239{n:05d}")
    drain()
    return phone("GET", f"/v1/items/{item['id']}")


def stt_calls(stub):
    return [c for c in stub.calls if c[1].endswith("/audio/transcriptions")]


def frame_calls():
    return [c for c in stubs.Llm.calls if "frames" in c["response_format"]["json_schema"]["schema"]["properties"]]


def temp_dirs():
    return set(Path(tempfile.gettempdir()).glob("shiye-social-*"))


@needs_ffmpeg
def test_video_speech_and_frames_give_full_coverage(phone, capture, drain, media_stub, videos, monkeypatch):
    base, stub = media_stub
    use_stt(monkeypatch, base)
    serve(stub, "/v.mp4", videos["sound"])
    douyin(stub, base)
    before = temp_dirs()
    got = run(phone, capture, drain)
    assert (got["extraction"]["state"], got["extraction"]["message"]) == ("succeeded", None)
    text = article_input()
    assert "口播转写" in text and "画面内容" in text and "约 00:00" in text and "shiye migrate" in text
    [call] = frame_calls()  # 多帧放在一次请求里
    images = [p for p in call["messages"][1]["content"] if p["type"] == "image_url"]
    assert 3 <= len(images) <= 6
    assert len([c for c in stub.calls if c[1] == "/v.mp4"]) == 1  # 同一地址只下载一次
    assert temp_dirs() == before


@needs_ffmpeg
def test_silent_video_is_full_from_frames(phone, capture, drain, media_stub, videos, monkeypatch):
    base, stub = media_stub
    use_stt(monkeypatch, base)
    serve(stub, "/v.mp4", videos["silent"])
    douyin(stub, base)
    got = run(phone, capture, drain)
    assert got["extraction"]["state"] == "succeeded" and got["extraction"]["coverage"] == "full"
    assert got["extraction"]["message"] == "视频无音轨，以下依据画面提炼。"
    assert not stt_calls(stub) and "画面内容" in article_input()
    assert got["analysis"]["coverage"] == "full" and got["analysis"]["reason"] == ""


@needs_ffmpeg
def test_silent_video_without_stt_or_with_base_note(phone, capture, drain, media_stub, videos, monkeypatch):
    base, stub = media_stub
    serve(stub, "/v.mp4", videos["silent"])
    douyin(stub, base)
    # 确定无音轨且画面成功，即使未开启语音转写也按完整处理
    got = run(phone, capture, drain, 1)
    assert got["extraction"]["state"] == "succeeded" and got["extraction"]["coverage"] == "full"
    assert got["extraction"]["message"] == "视频无音轨，以下依据画面提炼。"
    # 若存在其他缺失（base_note），仍保留 partial 与原有说明
    fetched = fetch.Fetched(
        paragraphs=[], resolved_kind="douyin", base_markdown="# 视频简介\n\n简介",
        base_note="帖文附带的其他部分未取得。",
        media_audio=base + "/v.mp4", media_video=base + "/v.mp4",
    )
    res = social.enrich_fetched(fetched)
    assert res.coverage == "partial"
    assert "帖文附带的其他部分未取得。" in (res.note or "")
    assert "视频无音轨，以下依据画面提炼。" in (res.note or "")


@needs_ffmpeg
def test_audio_track_empty_stt_is_partial_and_never_claims_no_audio_track(
    phone, capture, drain, media_stub, videos, monkeypatch
):
    base, stub = media_stub
    use_stt(monkeypatch, base)
    serve(stub, "/v.mp4", videos["sound"])
    douyin(stub, base)
    stub.stt_reply = {"text": "[BLANK_AUDIO]"}
    got = run(phone, capture, drain, 1)
    assert got["extraction"]["state"] == "partial" and got["extraction"]["coverage"] == "partial"
    assert got["extraction"]["message"] == "未识别到有效人声，以下依据画面提炼。"
    assert "无音轨" not in got["extraction"]["message"]
    assert got["analysis"]["coverage"] == "partial" and "未识别到有效人声" in got["analysis"]["reason"]
    assert len(stt_calls(stub)) == 1 and "画面内容" in article_input()
    # ffprobe 无法确认流信息时，转写空结果也必须保守提示，不可断言无音轨
    from shiye import transcribe as tr_mod
    monkeypatch.setattr(tr_mod, "probe_streams", lambda path, cancelled=None: None)
    got2 = run(phone, capture, drain, 2)
    assert got2["extraction"]["state"] == "partial" and got2["extraction"]["coverage"] == "partial"
    assert got2["extraction"]["message"] == "未识别到有效人声，以下依据画面提炼。"
    assert "无音轨" not in got2["extraction"]["message"]


@needs_ffmpeg
def test_silent_video_without_frames_stays_partial_or_fails(phone, capture, drain, media_stub, videos, monkeypatch):
    base, stub = media_stub
    use_stt(monkeypatch, base)
    monkeypatch.setenv("SHIYE_VISION_PROVIDER", "none")
    config.get_settings.cache_clear()
    serve(stub, "/v.mp4", videos["silent"])
    douyin(stub, base)
    got = run(phone, capture, drain, 1)
    assert got["extraction"]["state"] == "partial" and got["extraction"]["coverage"] == "partial"
    assert "视频无音轨" in got["extraction"]["message"] and "未开启识图" in got["extraction"]["message"]
    fetched_no_text = fetch.Fetched(
        paragraphs=[], resolved_kind="douyin", base_markdown="",
        media_audio=base + "/v.mp4", media_video=base + "/v.mp4",
    )
    with pytest.raises(JobError) as exc:
        social.enrich_fetched(fetched_no_text)
    assert exc.value.code == "unsupported_content" and "视频无音轨" in exc.value.message


@needs_ffmpeg
def test_stt_disabled_or_failing_still_reads_frames(phone, capture, drain, media_stub, videos, monkeypatch):
    base, stub = media_stub
    serve(stub, "/v.mp4", videos["sound"])
    douyin(stub, base)
    got = run(phone, capture, drain, 1)
    assert got["extraction"]["state"] == "partial" and "未开启语音转写" in got["extraction"]["message"]
    assert "依据画面提炼" in got["extraction"]["message"] and "画面内容" in article_input()
    use_stt(monkeypatch, base)
    stub.stt_reply = {"error": {"message": "boom"}}
    got = run(phone, capture, drain, 2)
    assert got["extraction"]["state"] == "partial" and "语音转写服务返回错误" in got["extraction"]["message"]
    assert "画面内容" in article_input() and "口播转写" not in article_input()


@needs_ffmpeg
def test_frames_failure_keeps_speech_as_partial(phone, capture, drain, media_stub, videos, monkeypatch):
    base, stub = media_stub
    use_stt(monkeypatch, base)
    serve(stub, "/v.mp4", videos["sound"])
    douyin(stub, base)
    real = stubs.reply
    monkeypatch.setattr(stubs, "reply", lambda props, user: {"frames": []} if "frames" in props else real(props, user))
    got = run(phone, capture, drain)
    assert got["extraction"]["state"] == "partial" and "画面识别未完成" in got["extraction"]["message"]
    assert "口播转写" in article_input() and "画面内容" not in article_input()


@needs_ffmpeg
def test_vision_disabled_transcribes_only_and_says_so(phone, capture, drain, media_stub, videos, monkeypatch):
    base, stub = media_stub
    monkeypatch.setenv("SHIYE_VISION_PROVIDER", "none")
    use_stt(monkeypatch, base)
    serve(stub, "/v.mp4", videos["sound"])
    douyin(stub, base)
    got = run(phone, capture, drain)
    assert got["extraction"]["state"] == "succeeded" and "未开启识图" in got["extraction"]["message"]
    assert not frame_calls() and "口播转写" in article_input()


@needs_ffmpeg
def test_douyin_transcribes_the_video_not_the_music(phone, capture, drain, media_stub, videos, monkeypatch):
    base, stub = media_stub
    use_stt(monkeypatch, base)
    serve(stub, "/v.mp4", videos["sound"])
    douyin(stub, base, music="/bgm.mp3")
    run(phone, capture, drain)
    assert stt_calls(stub) and not [c for c in stub.calls if c[1] == "/bgm.mp3"]


@needs_ffmpeg
def test_pure_audio_has_no_picture_and_is_not_a_failure(phone, capture, drain, media_stub, monkeypatch, tmp_path):
    base, stub = media_stub
    use_stt(monkeypatch, base)
    wav = tmp_path / "a.wav"
    assert proc.run(["ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=duration=1", str(wav)], timeout=30)[0] == 0
    serve(stub, "/a.wav", wav.read_bytes(), "audio/wav")
    douyin(stub, base, "/a.wav")
    got = run(phone, capture, drain)
    assert (got["extraction"]["state"], got["extraction"]["message"]) == ("succeeded", None) and not frame_calls()


@needs_ffmpeg
def test_cancel_during_frame_recognition_cleans_up(phone, capture, media_stub, videos):
    base, stub = media_stub
    serve(stub, "/v.mp4", videos["silent"])
    douyin(stub, base)
    before = temp_dirs()
    item = capture("https://www.douyin.com/video/7350810998023999999")
    stubs.Llm.gate = threading.Event()
    with db.tx() as conn:
        job = worker.claim(conn, "test-worker")
    t = threading.Thread(target=in_context(worker.execute), args=(job, threading.Event()))
    t.start()
    try:
        for _ in range(200):
            if frame_calls():
                break
            time.sleep(0.05)
        assert frame_calls()
        phone("POST", f"/v1/items/{item['id']}/processing/cancel")
        t.join(10)
        assert not t.is_alive()
    finally:
        stubs.Llm.gate.set()
    assert phone("GET", f"/v1/items/{item['id']}")["extraction"]["snapshot_id"] is None and temp_dirs() == before
    with db.tx() as conn:
        assert conn.execute("SELECT count(*) n FROM recognition_cache").fetchone()["n"] == 0


@needs_ffmpeg
def test_extract_respects_cancel_and_bad_input(tmp_path, videos):
    src = tmp_path / "v.mp4"
    src.write_bytes(videos["silent"])
    ev = threading.Event()
    ev.set()
    with pytest.raises(Superseded):
        frames.extract(src, tmp_path, 3.0, cancelled=ev)
    bad = tmp_path / "bad.mp4"
    bad.write_bytes(b"0" * 1000)
    with pytest.raises(JobError):
        frames.extract(bad, tmp_path / "x", 3.0)


def test_select_spreads_over_time_and_drops_duplicates():
    def flat(v):
        return np.full((96, 96), v, np.int16)
    assert len(frames.select([flat(10)] * 30)) == 1
    scenes = [flat((i // 3) * 40) for i in range(18)]  # 6 个画面，每个持续 3 帧
    assert [i // 3 for i in frames.select(scenes)] == [0, 1, 2, 3, 4, 5]
    busy = [flat((i * 47) % 250) for i in range(36)]
    got = frames.select(busy)
    assert len(got) == 6 and got == sorted(got) and got[-1] - got[0] >= 25


def test_speech_and_video_sources_are_separate():
    def payload(platform, **kw):
        return social.SocialPayload(platform=platform, canonical_url="https://example.com/v", body_text="简介", **kw).to_fetched()
    d = payload("douyin", audio_url="https://c/bgm.mp3", video_url="https://c/v.mp4")
    assert (d.media_audio, d.media_video) == ("https://c/v.mp4", "https://c/v.mp4")
    b = payload("bilibili", audio_url="https://c/a.m4s", video_url="https://c/v.m4s")
    assert (b.media_audio, b.media_video) == ("https://c/a.m4s", "https://c/v.m4s")
    info = {"formats": [{"vcodec": "avc1", "height": 1080, "url": "https://c/1080"}, {"vcodec": "hev1", "height": 360, "url": "https://c/h"},
                        {"vcodec": "avc1", "height": 360, "url": "https://c/360"}, {"vcodec": "none", "url": "https://c/a"}]}
    assert social._pick_video_url(info) == "https://c/360"


# ---------- 配图并行 ----------
def images_fetched(n):
    return fetch.Fetched(paragraphs=[], resolved_kind="xiaohongshu", base_markdown="# 帖文正文\n\n正文",
                         media_images=[f"https://cdn.example.com/i{i}.png" for i in range(1, n + 1)])


@pytest.fixture
def fake_media(media_stub, monkeypatch):
    png = _make_png()

    def dl(url, dst, **kw):
        if "i3.png" in url and fail_third[0]:
            raise JobError("media_download_failed", "社媒媒体下载失败。")
        dst.write_bytes(png)
        return "image/png", len(png)
    fail_third = [False]
    monkeypatch.setattr(fetch, "download_to_path", dl)
    return fail_third


def vision(monkeypatch, fn):
    def complete(out, system, user, **kw):
        idx = int(user.split("第 ")[1].split(" ")[0])
        return fn(idx, out, kw), None
    monkeypatch.setattr(llm, "complete", complete)


def test_images_run_in_parallel_bounded_and_in_order(fake_media, monkeypatch):
    lock, active, peak = threading.Lock(), [0], [0]

    def one(idx, out, kw):
        with lock:
            active[0] += 1
            peak[0] = max(peak[0], active[0])
        time.sleep(0.02 * (7 - idx % 7))  # 完成顺序与原图顺序不同
        with lock:
            active[0] -= 1
        return out(description=f"描述{idx}", ocr_text="")
    vision(monkeypatch, one)
    res = social.enrich_fetched(images_fetched(6))
    titles = [p["text"] for p in res.paragraphs if p["text"].startswith("图 ")]
    assert titles == [f"图 {i}" for i in range(1, 7)] and 1 < peak[0] <= 3
    fake_media[0] = True
    res = social.enrich_fetched(images_fetched(5))
    assert [p["text"] for p in res.paragraphs if p["text"].startswith("图 ")] == ["图 1", "图 2", "图 4", "图 5"]
    assert res.coverage == "partial" and "有 1 张配图下载或格式校验失败" in res.note


def test_vision_outage_stops_dispatch(fake_media, monkeypatch):
    seen = []

    def one(idx, out, kw):
        seen.append(idx)
        raise JobError("ai_unauthorized", "智能体密钥无效或没有权限。")
    vision(monkeypatch, one)
    res = social.enrich_fetched(images_fetched(15))
    assert 1 <= len(seen) <= 3 and res.coverage == "partial" and "识图未全部完成" in res.note


def test_cancel_stops_parallel_recognition_and_cleans_up(fake_media, monkeypatch):
    cancelled, seen = threading.Event(), []

    def one(idx, out, kw):
        seen.append(idx)
        cancelled.set()
        raise Superseded
    vision(monkeypatch, one)
    before = temp_dirs()
    with pytest.raises(Superseded):
        social.enrich_fetched(images_fetched(15), cancelled=cancelled)
    assert len(seen) <= 3 and temp_dirs() == before


def test_default_image_limits():
    assert config.Settings.model_fields["social_max_images"].default == 20
    assert config.Settings.model_fields["social_image_concurrency"].default == 3


# ---------- 识图思考参数 ----------
def test_reasoning_effort_only_on_vision_requests(phone, capture, drain, media_stub, monkeypatch):
    base, stub = media_stub
    serve(stub, "/i.png", _make_png(), "image/png")
    stub.routes[XHS] = _json_route({"code": 200, "data": {"note": {"title": "图", "desc": "配图说明文字内容。",
                                                                   "image_list": [{"url_default": f"{base}/i.png"}]}}})

    def go(n):
        stubs.Llm.calls.clear()
        capture(f"https://www.xiaohongshu.com/explore/65a1b2c3d4e5f600000000{n:02d}")
        drain()
        q = phone("POST", "/v1/questions", {"id": f"00000000-0000-4000-8000-0000000000{n:02d}", "question": "交接单要写什么"}, expect=202)
        drain()
        assert q
        props = lambda c: c["response_format"]["json_schema"]["schema"]["properties"]  # noqa: E731
        return [("ocr_text" in props(c), c) for c in stubs.Llm.calls]

    assert all("reasoning" not in c for _, c in go(1))
    monkeypatch.setenv("SHIYE_VISION_REASONING_EFFORT", "none")
    config.get_settings.cache_clear()
    calls = go(2)
    assert any(v for v, _ in calls) and any(not v for v, _ in calls)
    for is_vision, body in calls:
        assert body.get("reasoning") == ({"effort": "none"} if is_vision else None)


def test_reasoning_effort_is_validated(monkeypatch):
    monkeypatch.setenv("SHIYE_VISION_REASONING_EFFORT", "off")
    with pytest.raises(ValueError):
        config.Settings()

