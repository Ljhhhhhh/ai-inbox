"""社媒多模态闭环（Phase 3）测试：安全媒体下载、图文 Vision OCR、音视频 STT、优雅降级、信号量与取消清理。

全部测试零外网、零真实模型依赖，使用本地测试夹具、Pillow 合成图片与合成 WAV 音频。
"""
import io
import json
import math
import shutil
import struct
import tempfile
import threading
import time
import wave
from http.server import BaseHTTPRequestHandler
from pathlib import Path
from urllib.parse import urlsplit

import pytest
import stubs
from conftest import in_context
from PIL import Image

from shiye import config, db, fetch, proc, social, transcribe, worker
from shiye.jobs import JobError, Superseded


def article_input() -> str:
    """原文提炼后即丢弃，用最近一次提炼时发给模型的资料核对抓取结果。"""
    call = [c for c in stubs.Llm.calls if "key_points" in c["response_format"]["json_schema"]["schema"]["properties"]][-1]
    return call["messages"][1]["content"]


def _make_png(color=(20, 120, 220), size=(64, 64)) -> bytes:
    buf = io.BytesIO()
    Image.new("RGB", size, color=color).save(buf, format="PNG")
    return buf.getvalue()


def _make_wav(duration_sec: float = 0.6, sample_rate: int = 16000) -> bytes:
    buf = io.BytesIO()
    n_frames = int(duration_sec * sample_rate)
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(sample_rate)
        frames = bytearray()
        for i in range(n_frames):
            val = int(12000 * math.sin(2 * math.pi * 440.0 * i / sample_rate))
            frames += struct.pack("<h", val)
        w.writeframes(bytes(frames))
    return buf.getvalue()


class MediaStub(BaseHTTPRequestHandler):
    """本地媒体 + TikHub + OpenAI STT 兼容测试替身。"""

    routes: dict[str, tuple[int, dict, bytes]] = {}
    calls: list[tuple[str, str, dict]] = []
    stt_reply: dict | None = None
    last_body: bytes = b""
    stt_text: str = "各位班长注意，夜班交接时务必核对二号机温度和冷却水压力，发现异常立刻记录在看板上。"

    def log_message(self, *args):
        pass

    def do_GET(self):
        p = urlsplit(self.path)
        self.calls.append(("GET", p.path, {k.lower(): v for k, v in self.headers.items()}))
        if p.path == "/stream-huge":
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.end_headers()
            chunk = b"\x89PNG\r\n\x1a\n" + b"0" * 4096
            for _ in range(10):
                try:
                    self.wfile.write(chunk)
                    self.wfile.flush()
                except BrokenPipeError:
                    break
            return
        entry = self.routes.get(p.path)
        if not entry:
            self.send_response(404)
            self.end_headers()
            return
        code, headers, body = entry
        self.send_response(code)
        for k, v in headers.items():
            self.send_header(k, v)
        if "Content-Length" not in headers:
            self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        p = urlsplit(self.path)
        n = int(self.headers.get("Content-Length") or 0)
        type(self).last_body = self.rfile.read(n) if n else b""
        self.calls.append(("POST", p.path, {k.lower(): v for k, v in self.headers.items()}))
        if p.path.endswith("/audio/transcriptions"):
            reply = self.stt_reply if self.stt_reply is not None else {"text": self.stt_text}
            data = json.dumps(reply, ensure_ascii=False).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        self.send_response(404)
        self.end_headers()


@pytest.fixture
def media_stub(monkeypatch):
    srv = stubs.serve(MediaStub)
    MediaStub.routes = {}
    MediaStub.calls = []
    MediaStub.stt_reply = None
    base = f"http://127.0.0.1:{srv.server_port}"
    prev_allow = config.get_settings().fetch_allow_private_hosts
    allow = ",".join(filter(None, [prev_allow, f"127.0.0.1:{srv.server_port}"]))
    monkeypatch.setenv("SHIYE_FETCH_ALLOW_PRIVATE_HOSTS", allow)
    monkeypatch.setenv("SHIYE_TIKHUB_BASE_URL", base)
    monkeypatch.setenv("SHIYE_SOCIAL_FXTWITTER_BASE_URL", base)
    monkeypatch.setenv("SHIYE_SOCIAL_PROVIDER", "tikhub")
    monkeypatch.setenv("SHIYE_TIKHUB_API_KEY", "test-key")
    monkeypatch.setenv("SHIYE_SOCIAL_FETCH_MEDIA", "true")
    monkeypatch.setenv("SHIYE_SOCIAL_MAX_IMAGES", "6")
    monkeypatch.setenv("SHIYE_SOCIAL_MAX_IMAGE_BYTES", str(10 * 1024 * 1024))
    monkeypatch.setenv("SHIYE_SOCIAL_MAX_AUDIO_BYTES", str(50 * 1024 * 1024))
    monkeypatch.setenv("SHIYE_SOCIAL_MAX_AUDIO_SECONDS", "1200")
    monkeypatch.setenv("SHIYE_VISION_PROVIDER", "auto")
    monkeypatch.setenv("SHIYE_STT_PROVIDER", "none")
    config.get_settings.cache_clear()
    try:
        yield base, MediaStub
    finally:
        srv.shutdown()
        srv.server_close()
        config.get_settings.cache_clear()


def _json_route(data: dict, code: int = 200) -> tuple[int, dict, bytes]:
    return code, {"Content-Type": "application/json"}, json.dumps(data, ensure_ascii=False).encode()


# ---------- 1. download_to_path 安全、魔数、体积与取消 ----------
def test_download_to_path_magic_limits_ssrf_and_cancel(media_stub, tmp_path):
    base, stub = media_stub
    png = _make_png()
    stub.routes["/ok.png"] = (200, {"Content-Type": "application/octet-stream"}, png)
    stub.routes["/fake.png"] = (200, {"Content-Type": "image/png"}, b"<html><body>forbidden</body></html>")
    stub.routes["/hls.m3u8"] = (200, {"Content-Type": "application/vnd.apple.mpegurl"}, b"#EXTM3U\n#EXT-X-VERSION:3\n")
    stub.routes["/to-meta"] = (302, {"Location": "http://169.254.169.254/latest/meta-data/"}, b"")
    stub.routes["/big.bin"] = (200, {"Content-Type": "image/png", "Content-Length": "99999999"}, b"x")

    # (a) 正常 PNG 魔数识别与原子落盘
    dst = tmp_path / "img.png"
    mime, size = fetch.download_to_path(f"{base}/ok.png", dst, max_bytes=1024 * 1024, kind="image")
    assert mime == "image/png" and size == len(png) and dst.read_bytes() == png
    assert list(tmp_path.glob("*.tmp")) == []

    # (b) 假 HTTP 200 HTML 伪装图片被拒绝且无残留
    dst_fake = tmp_path / "fake.png"
    with pytest.raises(JobError) as e:
        fetch.download_to_path(f"{base}/fake.png", dst_fake, max_bytes=1024 * 1024, kind="image")
    assert e.value.code == "media_download_failed" and not dst_fake.exists() and list(tmp_path.glob("*.tmp")) == []

    # (c) Content-Length 超限与流式无 Content-Length 超限均被拦截
    with pytest.raises(JobError) as e:
        fetch.download_to_path(f"{base}/big.bin", tmp_path / "big", max_bytes=1024, kind="image")
    assert e.value.code == "media_too_large"

    with pytest.raises(JobError) as e:
        fetch.download_to_path(f"{base}/stream-huge", tmp_path / "huge", max_bytes=8192, kind="image")
    assert e.value.code == "media_too_large" and not (tmp_path / "huge").exists() and list(tmp_path.glob("*.tmp")) == []

    # (d) HLS 清单拒绝
    with pytest.raises(JobError) as e:
        fetch.download_to_path(f"{base}/hls.m3u8", tmp_path / "a.bin", max_bytes=1024 * 1024, kind="audio")
    assert e.value.code == "media_download_failed"

    # (e) 重定向到元数据地址拦截为 blocked_address
    with pytest.raises(JobError) as e:
        fetch.download_to_path(f"{base}/to-meta", tmp_path / "m.png", max_bytes=1024 * 1024, kind="image")
    assert e.value.code == "blocked_address"

    # (f) cancelled 事件立即中止
    ev = threading.Event()
    ev.set()
    with pytest.raises(Superseded):
        fetch.download_to_path(f"{base}/ok.png", tmp_path / "c.png", max_bytes=1024 * 1024, kind="image", cancelled=ev)
    assert not (tmp_path / "c.png").exists()


# ---------- 2. 端到端小红书图文 -> Vision OCR -> Snapshot -> Analyze & Search ----------
def test_e2e_xiaohongshu_images_vision_ocr_and_search(phone, capture, drain, media_stub):
    base, stub = media_stub
    stub.routes["/img1.png"] = (200, {"Content-Type": "image/png"}, _make_png((10, 20, 30)))
    stub.routes["/img2.png"] = (200, {"Content-Type": "image/png"}, _make_png((40, 50, 60)))
    stub.routes["/api/v1/xiaohongshu/app_v2/get_note_detail"] = _json_route({
        "code": 200,
        "data": {
            "note": {
                "title": "夜班交接图文指南",
                "desc": "整理了车间交接的核心做法，具体清单看下面两张图。",
                "user": {"nickname": "一线班长"},
                "time": 1766100000,
                "image_list": [
                    {"url_default": f"{base}/img1.png"},
                    {"url_default": f"{base}/img2.png"},
                ],
            }
        },
    })

    before_tmp = set(Path(tempfile.gettempdir()).glob("shiye-social-*"))
    item = capture("https://www.xiaohongshu.com/explore/65a1b2c3d4e5f60001234567")
    drain()

    got = phone("GET", f"/v1/items/{item['id']}")
    assert got["extraction"]["state"] == "succeeded"
    assert got["extraction"]["coverage"] == "full"
    assert got["analysis"] is not None and got["analysis"]["key_points"]
    assert got["attachments"] == []  # 严禁污染用户 attachments 表

    assert phone("GET", f"/v1/items/{item['id']}/snapshot")["paragraphs"] == []  # 原文用后即弃
    joined = article_input()
    assert "配图内容（共 2 张）" in joined
    assert "图 1" in joined and "图 2" in joined
    assert "夜班复查点：温度、压力、交接人签字" in joined

    # 原文（含图中 OCR）不进检索，只有提炼结果可检索
    hits = phone("GET", "/v1/search?q=交接人签字")["hits"]
    assert all(h["field"] != "snapshot" for h in hits)

    # 临时目录已彻底清理
    after_tmp = set(Path(tempfile.gettempdir()).glob("shiye-social-*"))
    assert after_tmp - before_tmp == set()


# ---------- 3. 图文优雅降级：超张数、无 Vision、部分失败/SSRF、纯图帖 ----------
def test_image_truncation_partial_failures_and_no_vision(phone, capture, drain, media_stub, monkeypatch):
    base, stub = media_stub
    png = _make_png()
    for i in range(1, 9):
        stub.routes[f"/p{i}.png"] = (200, {"Content-Type": "image/png"}, png)

    # (a) 超过最大图数（设上限 2，共 4 张）→ 识别前 2 张，标 partial 且仍可 analyze
    monkeypatch.setenv("SHIYE_SOCIAL_MAX_IMAGES", "2")
    config.get_settings.cache_clear()
    stub.routes["/api/v1/xiaohongshu/app_v2/get_note_detail"] = _json_route({
        "code": 200,
        "data": {
            "note": {
                "title": "四图笔记",
                "desc": "文字简介在这里，确保有足够内容。",
                "image_list": [{"url_default": f"{base}/p{i}.png"} for i in range(1, 5)],
            }
        },
    })
    item1 = capture("https://www.xiaohongshu.com/explore/65a1b2c3d4e5f60000000001")
    drain()
    got1 = phone("GET", f"/v1/items/{item1['id']}")
    assert got1["extraction"]["state"] == "partial"
    assert "前 2 张" in (got1["extraction"]["message"] or "")
    assert got1["analysis"] is not None
    joined1 = article_input()
    assert "图 1" in joined1 and "图 2" in joined1 and "图 3" not in joined1

    # (b) Vision 关闭时跳过下载，保留文案标 partial
    monkeypatch.setenv("SHIYE_VISION_PROVIDER", "none")
    config.get_settings.cache_clear()
    before_calls = len(stub.calls)
    item2 = capture("https://www.xiaohongshu.com/explore/65a1b2c3d4e5f60000000002")
    drain()
    got2 = phone("GET", f"/v1/items/{item2['id']}")
    assert got2["extraction"]["state"] == "partial"
    assert "未开启多模态识图" in (got2["extraction"]["message"] or "")
    assert got2["analysis"] is not None
    img_reqs = [c for c in stub.calls[before_calls:] if c[1].startswith("/p")]
    assert img_reqs == []

    # (c) 混合失败：1 正常 + 1 404 + 1 SSRF 内网地址 → 保留成功图，标 partial，绝不访问内网
    monkeypatch.setenv("SHIYE_VISION_PROVIDER", "auto")
    monkeypatch.setenv("SHIYE_SOCIAL_MAX_IMAGES", "6")
    config.get_settings.cache_clear()
    stub.routes["/api/v1/xiaohongshu/app_v2/get_note_detail"] = _json_route({
        "code": 200,
        "data": {
            "note": {
                "title": "混合图测试",
                "desc": "主文案内容。",
                "image_list": [
                    {"url_default": f"{base}/p1.png"},
                    {"url_default": f"{base}/missing.png"},
                    {"url_default": "http://169.254.169.254/latest/meta-data/"},
                ],
            }
        },
    })
    item3 = capture("https://www.xiaohongshu.com/explore/65a1b2c3d4e5f60000000003")
    drain()
    got3 = phone("GET", f"/v1/items/{item3['id']}")
    assert got3["extraction"]["state"] == "partial"
    msg3 = got3["extraction"]["message"] or ""
    assert "不允许访问" in msg3 and "下载或格式校验失败" in msg3

    # (d) X 多图遵循全局 SHIYE_SOCIAL_MAX_IMAGES（不再硬截断为 4 张）
    stub.routes["/alice/status/9001"] = _json_route({
        "code": 200,
        "tweet": {
            "text": "X 多图帖文正文",
            "author": {"name": "Alice", "screen_name": "alice"},
            "media": {"photos": [{"url": f"{base}/p{i}.png"} for i in range(1, 6)]},
        },
    })
    item4 = capture("https://x.com/alice/status/9001")
    drain()
    got4 = phone("GET", f"/v1/items/{item4['id']}")
    assert got4["extraction"]["state"] == "succeeded" and got4["extraction"]["coverage"] == "full"


def test_pure_image_post_without_text_succeeds_via_ocr(phone, capture, drain, media_stub):
    base, stub = media_stub
    stub.routes["/only.png"] = (200, {"Content-Type": "image/png"}, _make_png())
    stub.routes["/api/v1/xiaohongshu/app_v2/get_note_detail"] = _json_route({
        "code": 200,
        "data": {"note": {"title": "", "desc": "", "image_list": [{"url_default": f"{base}/only.png"}]}},
    })
    item = capture("https://www.xiaohongshu.com/explore/65a1b2c3d4e5f60000000009")
    drain()
    got = phone("GET", f"/v1/items/{item['id']}")
    assert got["extraction"]["state"] == "succeeded" and got["extraction"]["coverage"] == "full"
    assert "夜班复查点：温度、压力、交接人签字" in article_input()


# ---------- 4. 端到端抖音/B站无字幕视频 -> 本地 ffmpeg + STT -> Snapshot -> Analyze ----------
@pytest.mark.skipif(not shutil.which("ffmpeg"), reason="未安装 ffmpeg")
def test_e2e_douyin_video_stt_and_bilibili_subtitle_skips_stt(phone, capture, drain, media_stub, monkeypatch):
    base, stub = media_stub
    wav = _make_wav(0.6)
    stub.routes["/demo.wav"] = (200, {"Content-Type": "audio/wav"}, wav)
    stub.routes["/api/v1/douyin/app/v3/fetch_one_video"] = _json_route({
        "code": 200,
        "data": {
            "aweme_detail": {
                "desc": "车间交接短视频简介",
                "author": {"nickname": "制造观察"},
                "create_time": 1766100000,
                "duration": 15000,
                "video": {"play_addr": {"url_list": [f"{base}/demo.wav"]}},
            }
        },
    })
    monkeypatch.setenv("SHIYE_STT_PROVIDER", "openai_compatible")
    monkeypatch.setenv("SHIYE_STT_BASE_URL", base)
    monkeypatch.setenv("SHIYE_STT_MODEL", "whisper-stub")
    config.get_settings.cache_clear()

    item = capture("https://www.douyin.com/video/7350810998023949001")
    drain()

    got = phone("GET", f"/v1/items/{item['id']}")
    assert got["extraction"]["state"] == "succeeded" and got["extraction"]["coverage"] == "full"
    assert got["analysis"] is not None
    assert got["attachments"] == []
    assert got["body_text"] == "https://www.douyin.com/video/7350810998023949001"  # 不覆写用户 body_text

    joined = article_input()
    assert "视频简介" in joined and "口播转写" in joined
    assert "冷却水压力" in joined

    # B站已有字幕时绝对不下载音频、不调 STT
    monkeypatch.setattr(fetch, "ensure_public_dns", lambda u: None)
    stub.routes["/bili.bcc"] = (200, {"Content-Type": "application/json"},
                                json.dumps({"body": [{"content": "已有官方字幕内容，不需转写。"}]}).encode())
    meta_with_sub = {
        "title": "有字幕的视频",
        "uploader": "测试UP",
        "description": "简介",
        "duration": 120,
        "subtitles": {"zh-CN": [{"ext": "json", "url": f"{base}/bili.bcc"}]},
        "formats": [{"acodec": "aac", "vcodec": "none", "abr": 64, "url": f"{base}/demo.wav"}],
    }
    monkeypatch.setattr(proc, "run", lambda argv, **kw: (0, json.dumps(meta_with_sub), ""))
    before_stt = len([c for c in stub.calls if c[1].endswith("/audio/transcriptions")])
    before_wav = len([c for c in stub.calls if c[1] == "/demo.wav"])
    item_b = capture("https://www.bilibili.com/video/BV1xx411c7mD")
    drain()
    got_b = phone("GET", f"/v1/items/{item_b['id']}")
    assert got_b["extraction"]["state"] == "succeeded" and got_b["extraction"]["coverage"] == "full"
    assert len([c for c in stub.calls if c[1].endswith("/audio/transcriptions")]) == before_stt
    assert len([c for c in stub.calls if c[1] == "/demo.wav"]) == before_wav


# ---------- 5. 视频优雅降级：超长、超字节、无 STT、SSRF ----------
def test_audio_degradation_duration_size_no_stt_and_ssrf(phone, capture, drain, media_stub, monkeypatch):
    base, stub = media_stub

    # (a) 元数据时长超过上限（30 分钟 > 20 分钟）：零媒体下载，直接标 partial
    monkeypatch.setenv("SHIYE_STT_PROVIDER", "openai_compatible")
    monkeypatch.setenv("SHIYE_STT_BASE_URL", base)
    monkeypatch.setenv("SHIYE_STT_MODEL", "whisper-stub")
    monkeypatch.setenv("SHIYE_SOCIAL_MAX_AUDIO_SECONDS", "600")
    config.get_settings.cache_clear()

    stub.routes["/api/v1/douyin/app/v3/fetch_one_video"] = _json_route({
        "code": 200,
        "data": {
            "aweme_detail": {
                "desc": "一小时访谈视频简介，讨论生产调度系统设计。",
                "duration": 3600000,
                "video": {"play_addr": {"url_list": [f"{base}/never-downloaded.mp4"]}},
            }
        },
    })
    item1 = capture("https://www.douyin.com/video/7350810998023949002")
    drain()
    got1 = phone("GET", f"/v1/items/{item1['id']}")
    assert got1["extraction"]["state"] == "partial"
    assert "超过自动转写上限" in (got1["extraction"]["message"] or "")
    assert got1["analysis"] is not None
    assert not any(c[1] == "/never-downloaded.mp4" for c in stub.calls)

    # (b) 无元数据时长但 ffprobe 探测超限 → 跳过 STT 标 partial
    stub.routes["/probe-long.wav"] = (200, {"Content-Type": "audio/wav"}, _make_wav(0.3))
    stub.routes["/api/v1/douyin/app/v3/fetch_one_video"] = _json_route({
        "code": 200,
        "data": {
            "aweme_detail": {
                "desc": "未标明时长的长视频简介，需 ffprobe 探测。",
                "video": {"play_addr": {"url_list": [f"{base}/probe-long.wav"]}},
            }
        },
    })
    monkeypatch.setattr(transcribe, "probe_duration", lambda p, cancelled=None: 1800.0)
    stt_called = []
    monkeypatch.setattr(transcribe, "transcribe", lambda *a, **k: stt_called.append(a))
    item2 = capture("https://www.douyin.com/video/7350810998023949003")
    drain()
    got2 = phone("GET", f"/v1/items/{item2['id']}")
    assert got2["extraction"]["state"] == "partial"
    assert "超过自动转写上限" in (got2["extraction"]["message"] or "")
    assert not stt_called

    # (c) 音频文件超字节上限 → 标 partial
    monkeypatch.setenv("SHIYE_SOCIAL_MAX_AUDIO_BYTES", "1024")
    config.get_settings.cache_clear()
    stub.routes["/api/v1/douyin/app/v3/fetch_one_video"] = _json_route({
        "code": 200,
        "data": {
            "aweme_detail": {
                "desc": "超大音频文件简介。",
                "video": {"play_addr": {"url_list": [f"{base}/probe-long.wav"]}},
            }
        },
    })
    item3 = capture("https://www.douyin.com/video/7350810998023949004")
    drain()
    got3 = phone("GET", f"/v1/items/{item3['id']}")
    assert got3["extraction"]["state"] == "partial"
    assert "超过大小上限" in (got3["extraction"]["message"] or "")

    # (d) STT 与识图都未配置 → 跳过下载，标 partial（只关 STT 时仍会为画面下载，见 test_video_frames.py）
    monkeypatch.setenv("SHIYE_STT_PROVIDER", "none")
    monkeypatch.setenv("SHIYE_VISION_PROVIDER", "none")
    config.get_settings.cache_clear()
    stub.routes["/api/v1/douyin/app/v3/fetch_one_video"] = _json_route({
        "code": 200,
        "data": {
            "aweme_detail": {
                "desc": "未开转写时的视频简介。",
                "video": {"play_addr": {"url_list": [f"{base}/skip-no-stt.mp4"]}},
            }
        },
    })
    item4 = capture("https://www.douyin.com/video/7350810998023949005")
    drain()
    got4 = phone("GET", f"/v1/items/{item4['id']}")
    assert got4["extraction"]["state"] == "partial"
    assert "未开启语音转写" in (got4["extraction"]["message"] or "")
    assert not any(c[1] == "/skip-no-stt.mp4" for c in stub.calls)

    # (e) 音频 URL 指向云元数据内网地址 → 拒绝访问并降级 partial
    monkeypatch.setenv("SHIYE_STT_PROVIDER", "openai_compatible")
    monkeypatch.setenv("SHIYE_SOCIAL_MAX_AUDIO_BYTES", str(50 * 1024 * 1024))
    monkeypatch.setenv("SHIYE_VISION_PROVIDER", "auto")
    config.get_settings.cache_clear()
    stub.routes["/api/v1/douyin/app/v3/fetch_one_video"] = _json_route({
        "code": 200,
        "data": {
            "aweme_detail": {
                "desc": "内网媒体地址拦截测试简介。",
                "video": {"play_addr": {"url_list": ["http://169.254.169.254/latest/meta-data/"]}},
            }
        },
    })
    item5 = capture("https://www.douyin.com/video/7350810998023949006")
    drain()
    got5 = phone("GET", f"/v1/items/{item5['id']}")
    assert got5["extraction"]["state"] == "partial"
    assert "不允许访问" in (got5["extraction"]["message"] or "")


# ---------- 6. 并发信号量限制与取消中断清理 ----------
def test_media_concurrency_semaphore_bounds_parallel_downloads(media_stub, monkeypatch):
    monkeypatch.setenv("SHIYE_SOCIAL_MEDIA_CONCURRENCY", "2")
    config.get_settings.cache_clear()

    active = 0
    peak = 0
    lock = threading.Lock()
    png = _make_png()

    def slow_dl(url, dst, **kw):
        nonlocal active, peak
        with lock:
            active += 1
            peak = max(peak, active)
        try:
            time.sleep(0.15)
            dst.write_bytes(png)
            return "image/png", len(png)
        finally:
            with lock:
                active -= 1

    monkeypatch.setattr(fetch, "download_to_path", slow_dl)

    def run_one(idx: int):
        f = fetch.Fetched(
            paragraphs=[], title=f"t{idx}", resolved_kind="xiaohongshu",
            media_images=[f"https://example.com/i{idx}.png"], base_markdown=f"# 帖文正文\n\n正文 {idx}",
        )
        out = social.enrich_fetched(f)
        assert out.coverage == "full"

    threads = [threading.Thread(target=in_context(run_one), args=(i,)) for i in range(5)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(10)
    assert peak <= 2


def test_cancel_during_multimodal_enrichment_leaves_no_temp_files(phone, capture, media_stub, monkeypatch):
    base, stub = media_stub
    stub.routes["/api/v1/xiaohongshu/app_v2/get_note_detail"] = _json_route({
        "code": 200,
        "data": {"note": {"title": "取消测试", "desc": "文案", "image_list": [{"url_default": f"{base}/slow.png"}]}},
    })
    entered, saw_cancel = threading.Event(), threading.Event()

    def blocking_dl(url, dst, *, cancelled=None, **kw):
        entered.set()
        for _ in range(80):
            if cancelled is not None and cancelled.is_set():
                saw_cancel.set()
                raise Superseded
            time.sleep(0.05)
        raise AssertionError("expected cancellation")

    monkeypatch.setattr(fetch, "download_to_path", blocking_dl)
    before_tmp = set(Path(tempfile.gettempdir()).glob("shiye-social-*"))

    item = capture("https://www.xiaohongshu.com/explore/65a1b2c3d4e5f60000000099")
    with db.tx() as conn:
        job = worker.claim(conn, "test-worker")
    stop = threading.Event()
    t = threading.Thread(target=in_context(worker.execute), args=(job, stop))
    t.start()
    assert entered.wait(5)

    phone("POST", f"/v1/items/{item['id']}/processing/cancel")
    t.join(5)
    assert saw_cancel.is_set()

    got = phone("GET", f"/v1/items/{item['id']}")
    assert got["processing"]["state"] == "cancelled"
    assert got["extraction"]["snapshot_id"] is None
    assert set(Path(tempfile.gettempdir()).glob("shiye-social-*")) - before_tmp == set()


# ---------- 7. /v1/capabilities 动态反映多模态能力 ----------
def test_capabilities_multimodal_notes(phone, media_stub, monkeypatch):
    base, _ = media_stub
    caps1 = phone("GET", "/v1/capabilities")
    by1 = {s["kind"]: s for s in caps1["sources"]}
    assert "自动识别配图文字" in (by1["xiaohongshu"]["note"] or "")
    assert "未开启语音转写" in (by1["douyin"]["note"] or "")

    monkeypatch.setenv("SHIYE_STT_PROVIDER", "openai_compatible")
    monkeypatch.setenv("SHIYE_STT_BASE_URL", base)
    monkeypatch.setenv("SHIYE_STT_MODEL", "whisper-stub")
    monkeypatch.setenv("SHIYE_VISION_PROVIDER", "none")
    config.get_settings.cache_clear()

    caps2 = phone("GET", "/v1/capabilities")
    by2 = {s["kind"]: s for s in caps2["sources"]}
    assert "未开启多模态识图" in (by2["xiaohongshu"]["note"] or "")
    assert "自动转写短视频口播" in (by2["douyin"]["note"] or "")
    assert "无字幕短视频可自动转写" in (by2["bilibili"]["note"] or "")


@pytest.mark.skipif(not shutil.which("ffmpeg"), reason="未安装 ffmpeg")
def test_cloud_stt_uploads_mp3_and_rejects_error_in_200(media_stub, monkeypatch, tmp_path):
    from shiye import transcribe

    base, stub = media_stub
    monkeypatch.setenv("SHIYE_STT_PROVIDER", "openai_compatible")
    monkeypatch.setenv("SHIYE_STT_BASE_URL", base)
    monkeypatch.setenv("SHIYE_STT_MODEL", "test-asr")
    config.get_settings.cache_clear()
    src = tmp_path / "in.wav"
    src.write_bytes(_make_wav(1.0))

    # 上传压缩后的 MP3，而不是体积大得多的 WAV（云端有 25 MB 上限）
    out = transcribe.transcribe(src)
    assert out["text"] == stub.stt_text
    assert b"audio/mpeg" in stub.last_body and b'filename="audio.mp3"' in stub.last_body

    # 上游把错误包在 200 里（如单次时长超限）时，按转写失败处理且不重试
    stub.stt_reply = {"error": {"message": "audio duration over service process (300s)", "code": 400}}
    with pytest.raises(JobError) as e:
        transcribe.transcribe(src)
    assert e.value.code == "transcription_failed" and not e.value.retryable
