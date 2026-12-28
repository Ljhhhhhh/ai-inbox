"""社媒内容解析（Phase 1 + Phase 2）测试：URL/短链、SSRF、免费层、TikHub 兜底、缓存、并发配额与状态机栅栏。

全部测试零外网、零真实模型依赖，使用本地测试夹具与临时 PostgreSQL。
"""
import json
import socket
import threading
from http.server import BaseHTTPRequestHandler
from urllib.parse import parse_qs, urlsplit

import httpx
import pytest
import stubs
from conftest import MULTI, in_context, set_limits

from shiye import config, db, fetch, proc, social, urls, worker
from shiye.jobs import JobError, Superseded


class SocialStub(BaseHTTPRequestHandler):
    """本地假社媒服务端：模拟短链跳转、FxTwitter、TikHub 五平台接口与错误码。"""

    calls: list[tuple[str, str, dict]] = []
    routes: dict[str, tuple[int, dict, bytes]] = {}
    auth_expected: str | None = None

    def log_message(self, *args):
        pass

    def _serve(self, method: str):
        p = urlsplit(self.path)
        body_params = parse_qs(p.query)
        if method == "POST":
            length = int(self.headers.get("Content-Length") or "0")
            raw = self.rfile.read(length) if length > 0 else b""
            if raw:
                try:
                    body_params = json.loads(raw.decode("utf-8"))
                except ValueError:
                    pass
        self.calls.append((method, p.path, body_params))
        if p.path.startswith("/api/v1/") and self.auth_expected:
            if self.headers.get("Authorization") != f"Bearer {self.auth_expected}":
                self._send(401, {"Content-Type": "application/json"}, json.dumps({"code": 401}).encode())
                return
        entry = self.routes.get(f"{method}:{p.path}") or self.routes.get(p.path)
        if not entry:
            self._send(404, {"Content-Type": "application/json"}, json.dumps({"code": 404}).encode())
            return
        code, headers, body = entry
        self._send(code, headers, body)

    def _send(self, code: int, headers: dict, body: bytes):
        self.send_response(code)
        for k, v in headers.items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_GET(self):
        self._serve("GET")

    def do_POST(self):
        self._serve("POST")

    def do_HEAD(self):
        self._serve("HEAD")


@pytest.fixture
def social_stub(monkeypatch):
    srv = stubs.serve(SocialStub)
    SocialStub.calls = []
    SocialStub.routes = {}
    SocialStub.auth_expected = "test-tikhub-key"
    base = f"http://127.0.0.1:{srv.server_port}"
    prev_allow = config.get_settings().fetch_allow_private_hosts
    allow = ",".join(filter(None, [prev_allow, f"127.0.0.1:{srv.server_port}"]))
    monkeypatch.setenv("SHIYE_FETCH_ALLOW_PRIVATE_HOSTS", allow)
    monkeypatch.setenv("SHIYE_SOCIAL_FXTWITTER_BASE_URL", base)
    monkeypatch.setenv("SHIYE_TIKHUB_BASE_URL", base)
    monkeypatch.setenv("SHIYE_SOCIAL_PROVIDER", "tikhub")
    monkeypatch.setenv("SHIYE_TIKHUB_API_KEY", "test-tikhub-key")
    monkeypatch.setenv("SHIYE_SOCIAL_MAX_CALLS_PER_DAY", "100")
    config.get_settings.cache_clear()
    try:
        yield base, SocialStub
    finally:
        srv.shutdown()
        srv.server_close()
        config.get_settings.cache_clear()


def _json_resp(data: dict, code: int = 200, headers: dict | None = None) -> tuple[int, dict, bytes]:
    return code, {"Content-Type": "application/json", **(headers or {})}, json.dumps(data).encode()


# ---------- 1. URL 识别、短链与规范化 ----------
@pytest.mark.parametrize("url,expected_kind,expected_short", [
    ("https://www.xiaohongshu.com/explore/65a1b2c3d4e5f60001234567?xsec_token=abc", "xiaohongshu", False),
    ("https://xhslink.com/a/xyz123", "xiaohongshu", True),
    ("https://www.douyin.com/video/7350810998023949599", "douyin", False),
    ("https://v.douyin.com/iRNBho6/", "douyin", True),
    ("https://www.bilibili.com/video/BV1xx411c7mD?spm_id_from=333", "bilibili", False),
    ("https://b23.tv/abc123", "bilibili", True),
    ("https://x.com/alice/status/1234567890", "x", False),
    ("https://t.co/xyz789", "x", True),
    ("https://mp.weixin.qq.com/s/abcdef", "wechat", False),
    ("https://evilxiaohongshu.com/explore/65a1b2c3d4e5f60001234567", "web", False),
    ("https://fakedouyin.com/video/123", "web", False),
    ("https://notbilibili.com/video/BV1xx411c7mD", "web", False),
])
def test_social_url_classification(url, expected_kind, expected_short):
    assert urls.source_kind(url) == expected_kind
    assert urls.is_short_link(url) == expected_short


def test_social_canonicalization_and_keys():
    assert urls.canonicalize(
        "http://www.xiaohongshu.com/discovery/item/65a1b2c3d4e5f60001234567?xsec_token=tok&utm_source=s"
    ) == "https://www.xiaohongshu.com/explore/65a1b2c3d4e5f60001234567"
    assert urls.extract_xhs_xsec_token(
        "https://www.xiaohongshu.com/explore/65a1b2c3d4e5f60001234567?xsec_token=tok123"
    ) == "tok123"
    assert urls.canonical_key(
        "https://www.xiaohongshu.com/user/profile/u1/65a1b2c3d4e5f60001234567"
    ) == ("xiaohongshu", "65a1b2c3d4e5f60001234567")

    assert urls.canonicalize("https://www.iesdouyin.com/share/video/7350810998023949599/?region=CN") == \
        "https://www.douyin.com/video/7350810998023949599"
    assert urls.canonicalize("https://www.douyin.com/jingxuan?modal_id=7350810998023949599") == \
        "https://www.douyin.com/video/7350810998023949599"
    assert urls.canonical_key("https://www.douyin.com/note/7350810998023949599") == ("douyin", "note:7350810998023949599")

    assert urls.canonicalize("https://m.bilibili.com/video/bv1xx411c7mD?spm_id_from=333&vd_source=abc") == \
        "https://www.bilibili.com/video/BV1xx411c7mD"
    assert urls.canonical_key("https://www.bilibili.com/opus/99887766") == ("bilibili", "opus:99887766")
    assert urls.canonical_key("https://x.com/alice/status/999111") == ("x", "999111")


# ---------- 2. 短链展开与 SSRF 拦截 ----------
def test_expand_url_head_and_get_fallback_and_ssrf(social_stub):
    base, stub = social_stub
    stub.routes["HEAD:/short-head"] = (302, {"Location": f"{base}/final-ok"}, b"")
    stub.routes["HEAD:/final-ok"] = (200, {}, b"")
    assert fetch.expand_url(f"{base}/short-head") == f"{base}/final-ok"

    # HEAD 返回 405 时降级 GET 跟随跳转
    stub.routes["HEAD:/short-405"] = (405, {}, b"")
    stub.routes["GET:/short-405"] = (302, {"Location": f"{base}/final-ok"}, b"")
    assert fetch.expand_url(f"{base}/short-405") == f"{base}/final-ok"

    # HEAD 返回 404 但 GET 正常跳转（xhslink.com/o/… 的真实行为）
    stub.routes["HEAD:/short-404"] = (404, {}, b"")
    stub.routes["GET:/short-404"] = (302, {"Location": f"{base}/final-ok"}, b"")
    assert fetch.expand_url(f"{base}/short-404") == f"{base}/final-ok"

    # 到达目标后不再继续跟随（真实目标页会把海外服务器导向登录页）
    stub.routes["HEAD:/short-stop"] = (302, {"Location": f"{base}/target"}, b"")
    stub.routes["HEAD:/target"] = (302, {"Location": f"{base}/login-error"}, b"")
    assert fetch.expand_url(f"{base}/short-stop") == f"{base}/target"

    # 200 meta-refresh 短链展开（如 t.co 风格）
    stub.routes["HEAD:/short-meta"] = (200, {}, b"")
    stub.routes["GET:/short-meta"] = (
        200,
        {"Content-Type": "text/html"},
        f'<html><head><meta http-equiv="refresh" content="0;URL={base}/final-ok"></head></html>'.encode(),
    )
    orig_is_short = fetch.is_short_link
    fetch.is_short_link = lambda u: u.endswith("/short-meta") or orig_is_short(u)
    try:
        assert fetch.expand_url(f"{base}/short-meta") == f"{base}/final-ok"
    finally:
        fetch.is_short_link = orig_is_short

    # 短链重定向到云元数据地址必须被拦截
    stub.routes["HEAD:/to-meta"] = (302, {"Location": "http://169.254.169.254/latest/meta-data/"}, b"")
    with pytest.raises(JobError) as e:
        fetch.expand_url(f"{base}/to-meta")
    assert e.value.code == "blocked_address"

    # cancelled 事件立即中止展开
    ev = threading.Event()
    ev.set()
    with pytest.raises(Superseded):
        fetch.expand_url(f"{base}/short-head", cancelled=ev)


def test_ytdlp_blocked_when_dns_resolves_private(monkeypatch):
    monkeypatch.setattr(socket, "getaddrinfo", lambda *a, **k: [(2, 1, 6, "", ("10.0.0.5", 443))])
    called = []
    monkeypatch.setattr(proc, "run", lambda *a, **k: called.append(a))
    with pytest.raises(JobError) as e:
        social.fetch_bilibili_ytdlp("https://www.bilibili.com/video/BV1xx411c7mD")
    assert e.value.code == "blocked_address"
    assert not called


# ---------- 3. Layer 1 免费层：FxTwitter 与 B站 yt-dlp ----------
def test_fxtwitter_full_quote_and_images(social_stub, monkeypatch):
    _, stub = social_stub
    monkeypatch.setenv("SHIYE_SOCIAL_PROVIDER", "none")
    config.get_settings.cache_clear()

    stub.routes["GET:/alice/status/1001"] = _json_resp({
        "code": 200,
        "tweet": {
            "text": "这是一条很长的 X 帖文，记录了完整的工程实践细节。",
            "created_timestamp": 1766100000,
            "author": {"name": "Alice", "screen_name": "alice"},
            "quote": {"text": "被引用的原帖观点。", "author": {"name": "Bob", "screen_name": "bob"}},
        },
    })
    f = fetch.fetch("https://x.com/alice/status/1001")
    assert f.provider == "fxtwitter"
    assert f.coverage == "full"
    assert f.author == "Alice (@alice)"
    joined = "\n".join(p["text"] for p in f.paragraphs)
    assert "工程实践细节" in joined and "Bob：被引用的原帖观点。" in joined

    # 带配图时标为 partial 并记录图片 URL
    stub.routes["GET:/alice/status/1002"] = _json_resp({
        "code": 200,
        "tweet": {
            "text": "分享一张架构图",
            "author": {"name": "Alice", "screen_name": "alice"},
            "media": {"photos": [{"url": "https://pbs.twimg.com/media/abc.jpg"}]},
        },
    })
    f2 = fetch.fetch("https://x.com/alice/status/1002")
    assert f2.coverage == "partial"
    assert f2.media_images == ["https://pbs.twimg.com/media/abc.jpg"]
    assert "配图" in (f2.note or "")


def test_subtitle_parsers():
    bcc = json.dumps({"body": [{"from": 0, "to": 1, "content": "大家好"}, {"from": 1, "to": 2, "content": "今天讲架构"}]}).encode()
    assert social.parse_subtitle_bytes(bcc, "json") == "大家好\n今天讲架构"

    json3 = json.dumps({"events": [{"segs": [{"utf8": "Hello "}, {"utf8": "world"}]}]}).encode()
    assert social.parse_subtitle_bytes(json3, "json3") == "Hello world"

    vtt = b"WEBVTT\n\n00:00:00.000 --> 00:00:02.000\n<b>First line</b>\n\n00:00:02.000 --> 00:00:04.000\nSecond line\n"
    assert social.parse_subtitle_bytes(vtt, "vtt") == "First line\nSecond line"


def test_bilibili_ytdlp_with_and_without_subtitles(social_stub, monkeypatch):
    base, stub = social_stub
    monkeypatch.setenv("SHIYE_SOCIAL_PROVIDER", "none")
    config.get_settings.cache_clear()
    monkeypatch.setattr(fetch, "ensure_public_dns", lambda u: None)

    bcc = json.dumps({"body": [{"content": "第一句讲解"}, {"content": "第二句总结"}]}).encode()
    stub.routes["GET:/sub.bcc"] = (200, {"Content-Type": "application/json"}, bcc)

    meta_with_sub = {
        "title": "深入理解分布式事务",
        "uploader": "硬核技术",
        "description": "本视频介绍两阶段提交和补偿事务。",
        "timestamp": 1766100000,
        "duration": 620,
        "subtitles": {"zh-CN": [{"ext": "json", "url": f"{base}/sub.bcc"}]},
    }
    monkeypatch.setattr(proc, "run", lambda argv, **kw: (0, json.dumps(meta_with_sub), ""))
    f = fetch.fetch("https://www.bilibili.com/video/BV1xx411c7mD")
    assert f.provider == "ytdlp" and f.coverage == "full"
    assert f.title == "深入理解分布式事务" and f.author == "硬核技术"
    text = "\n".join(p["text"] for p in f.paragraphs)
    assert "两阶段提交" in text and "第一句讲解" in text and "第二句总结" in text

    # 无字幕时诚实降级为 partial
    meta_no_sub = {k: v for k, v in meta_with_sub.items() if k != "subtitles"}
    monkeypatch.setattr(proc, "run", lambda argv, **kw: (0, json.dumps(meta_no_sub), ""))
    f2 = fetch.fetch("https://www.bilibili.com/video/BV1xx411c7mD")
    assert f2.coverage == "partial" and "字幕" in (f2.note or "")


# ---------- 4. Layer 2 TikHub 五平台兜底、错误处理、缓存与并发配额 ----------
def test_tikhub_five_platforms_and_fallbacks(social_stub, monkeypatch):
    base, stub = social_stub

    # (1) 小红书：带 xsec_token 走 web_v3，不带走 app_v2
    stub.routes["GET:/api/v1/xiaohongshu/web_v3/fetch_note_detail"] = _json_resp({
        "code": 200,
        "data": {
            "items": [{
                "note_card": {
                    "title": "极简效率工作流",
                    "desc": "第一步把收集和整理彻底分开。\n第二步每天固定回顾一次。",
                    "user": {"nickname": "产品手记"},
                    "time": 1766100000000,
                    "tag_list": [{"name": "效率工具"}],
                    "image_list": [{"url_default": "https://sns-webpic.xhscdn.com/img1.jpg"}],
                }
            }]
        },
    })
    fxhs = fetch.fetch("https://www.xiaohongshu.com/explore/65a1b2c3d4e5f60001234567?xsec_token=sec1")
    assert fxhs.provider == "tikhub" and fxhs.resolved_kind == "xiaohongshu"
    assert fxhs.title == "极简效率工作流" and fxhs.author == "产品手记"
    assert fxhs.coverage == "partial" and len(fxhs.media_images) == 1
    assert "#效率工具" in "\n".join(p["text"] for p in fxhs.paragraphs)

    # 小红书视频笔记：image_list 只是封面，应按视频处理（不识别封面，媒体指向视频流）
    stub.routes["GET:/api/v1/xiaohongshu/app_v2/get_note_detail"] = _json_resp({
        "code": 200,
        "data": {"note_list": [{
            "title": "视频笔记", "desc": "简介一句话。", "type": "video",
            "image_list": [{"url_default": "https://sns-webpic.xhscdn.com/cover.jpg"}],
            "video": {"capa": {"duration": 232},
                      "media": {"stream": {"h264": [{"master_url": "https://sns-video.xhscdn.com/v.mp4"}]}}},
        }]},
    })
    fv = fetch.fetch("https://www.xiaohongshu.com/explore/65a1b2c3d4e5f60009999999")
    assert fv.media_images == [] and fv.media_audio == "https://sns-video.xhscdn.com/v.mp4"
    assert fv.coverage == "partial" and "视频简介" in "\n".join(p["text"] for p in fv.paragraphs)

    # (2) 抖音：视频模式
    stub.routes["GET:/api/v1/douyin/app/v3/fetch_one_video"] = _json_resp({
        "code": 200,
        "data": {
            "aweme_detail": {
                "desc": "三分钟看懂制造业交接班看板怎么搭 #精益生产",
                "author": {"nickname": "车间观察"},
                "create_time": 1766100000,
                "duration": 185000,
                "video": {"play_addr": {"url_list": ["https://v26.douyinvod.com/demo.mp4"]}},
            }
        },
    })
    fdy = fetch.fetch("https://www.douyin.com/video/7350810998023949599")
    assert fdy.provider == "tikhub" and fdy.resolved_kind == "douyin"
    assert fdy.author == "车间观察" and fdy.media_duration_seconds == 185
    assert fdy.coverage == "partial"

    # (3) 公众号：直连命中环境验证 → 自动降级 TikHub
    orig_get = fetch.get
    H = httpx.Headers({"content-type": "text/html; charset=utf-8"})

    def wechat_blocked_get(u, h=None):
        if urlsplit(u).hostname == "mp.weixin.qq.com":
            return 200, H, "<html>环境异常 完成验证后即可继续访问</html>".encode(), u
        return orig_get(u, h)

    stub.routes["POST:/api/v1/wechat_mp/v2/fetch_article_detail"] = _json_resp({
        "code": 200,
        "data": {
            "url": "https://mp.weixin.qq.com/s/verify123",
            "content": {
                "title": "夜班交接如何避免漏项",
                "author": "林工",
                "nick_name": "一线手记",
                "create_timestamp": 1766100000,
                "content_noencode": "<article><h2>关键做法</h2><p>每条待办只写未闭环事项、负责人和复查点。</p></article>",
            },
        },
    })
    monkeypatch.setattr(fetch, "get", wechat_blocked_get)
    fwx = fetch.fetch("https://mp.weixin.qq.com/s/verify123")
    assert fwx.provider == "tikhub" and fwx.coverage == "full" and fwx.title == "夜班交接如何避免漏项"
    assert fwx.site_name == "一线手记"
    assert "未闭环事项" in "\n".join(p["text"] for p in fwx.paragraphs)
    monkeypatch.setattr(fetch, "get", orig_get)

    # (4) X：FxTwitter 与 oEmbed 均 403 → 自动降级 TikHub
    stub.routes["GET:/bob/status/2001"] = _json_resp({"code": 403}, code=403)
    stub.routes["GET:/api/v1/twitter/web/fetch_tweet_detail"] = _json_resp({
        "code": 200,
        "data": {
            "note_tweet": {"note_tweet_results": {"result": {"text": "这是被 X 限制后的长帖全文内容。"}}},
            "author": {"name": "Bob", "screen_name": "bob"},
            "created_at": "Sat Dec 19 08:00:00 +0000 2026",
        },
    })
    monkeypatch.setattr(fetch, "_x", lambda u: (_ for _ in ()).throw(JobError("login_required", "need login")))
    fx = fetch.fetch("https://x.com/bob/status/2001")
    assert fx.provider == "tikhub" and fx.coverage == "full"
    assert "长帖全文内容" in "\n".join(p["text"] for p in fx.paragraphs)

    # (5) B站：yt-dlp 遇 412 风控 → 自动降级 TikHub 并安全拉取字幕
    monkeypatch.setattr(fetch, "ensure_public_dns", lambda u: None)
    monkeypatch.setattr(proc, "run", lambda argv, **kw: (1, "", "HTTP Error 412: Precondition Failed"))
    stub.routes["GET:/bili-sub.json"] = (200, {"Content-Type": "application/json"},
                                         json.dumps({"body": [{"content": "兜底字幕正文。"}]}).encode())
    stub.routes["GET:/api/v1/bilibili/web/fetch_one_video"] = _json_resp({
        "code": 200,
        "data": {
            "data": {
                "title": "风控测试视频",
                "desc": "视频简介内容",
                "owner": {"name": "测试UP"},
                "pubdate": 1766100000,
                "duration": 300,
                "subtitle": {"list": [{"subtitle_url": f"{base}/bili-sub.json"}]},
            }
        },
    })
    fbili = fetch.fetch("https://www.bilibili.com/video/BV1zz411c7mD")
    assert fbili.provider == "tikhub" and fbili.coverage == "full"
    assert "兜底字幕正文" in "\n".join(p["text"] for p in fbili.paragraphs)

    # (6) 公众号公开文章直连成功时不触发 TikHub（0 付费调用）
    before_wx = len([c for c in stub.calls if c[1].startswith("/api/v1/")])
    ok_page = ("<html><h1 id=activity-name>公开文章标题</h1><a id=js_name>公开号</a>"
               "<div id=js_content><p>" + "这是一段公开可读的公众号正文内容。" * 6 + "</p></div></html>")
    monkeypatch.setattr(fetch, "get", lambda u, h=None: (200, H, ok_page.encode(), u) if urlsplit(u).hostname == "mp.weixin.qq.com" else orig_get(u, h))
    fwx_free = fetch.fetch("https://mp.weixin.qq.com/s/publicok")
    assert fwx_free.title == "公开文章标题" and fwx_free.provider is None
    assert len([c for c in stub.calls if c[1].startswith("/api/v1/")]) == before_wx
    monkeypatch.setattr(fetch, "get", orig_get)


@pytest.mark.parametrize("status_code,body,expected_code,expected_retryable", [
    (401, {"code": 401}, "provider_unauthorized", False),
    (402, {"code": 402}, "provider_unauthorized", False),
    (404, {"code": 404}, "not_found", False),
    (429, {"code": 429}, "rate_limited", True),
    (502, {"code": 502}, "network_error", True),
    (200, {"code": 200, "unexpected": True}, "provider_schema_changed", False),
])
def test_tikhub_error_mapping(social_stub, status_code, body, expected_code, expected_retryable):
    _, stub = social_stub
    stub.routes["GET:/api/v1/douyin/app/v3/fetch_one_video"] = _json_resp(body, code=status_code)
    with pytest.raises(JobError) as e:
        fetch.fetch("https://www.douyin.com/video/7350810998023949599")
    assert e.value.code == expected_code
    assert e.value.retryable is expected_retryable


def test_provider_unavailable_when_disabled(monkeypatch):
    monkeypatch.setenv("SHIYE_SOCIAL_PROVIDER", "none")
    config.get_settings.cache_clear()
    try:
        for u in ("https://www.xiaohongshu.com/explore/65a1b2c3d4e5f60001234567",
                  "https://www.douyin.com/video/7350810998023949599"):
            with pytest.raises(JobError) as e:
                fetch.fetch(u)
            assert e.value.code == "provider_unavailable" and not e.value.retryable
    finally:
        config.get_settings.cache_clear()


def test_cache_prevents_double_billing_and_tick_cleans_expired(social_stub):
    _, stub = social_stub
    stub.routes["GET:/api/v1/douyin/app/v3/fetch_one_video"] = _json_resp({
        "code": 200,
        "data": {"aweme_detail": {"desc": "缓存验证文案", "author": {"nickname": "作者"}}},
    })
    u = "https://www.douyin.com/video/7350810998023949599"
    fetch.fetch(u)
    fetch.fetch(u)  # 应命中缓存

    tikhub_calls = [c for c in stub.calls if c[1].startswith("/api/v1/")]
    assert len(tikhub_calls) == 1
    with db.tx() as conn:
        quota = conn.execute("SELECT used_calls FROM external_fetch_quota WHERE provider = 'tikhub'").fetchone()
        assert MULTI or quota["used_calls"] == 1  # 多用户模式记在全站账上
        hits = conn.execute("SELECT cache_hit FROM external_fetch_usage WHERE provider = 'tikhub' ORDER BY id").fetchall()
        assert [r["cache_hit"] for r in hits] == [False, True]
        # 让缓存过期，验证 worker.tick() 会清理
        conn.execute("UPDATE social_fetch_cache SET expires_at = now() - interval '1 minute'")
    worker.tick()
    with db.tx() as conn:
        assert conn.execute("SELECT count(*) n FROM social_fetch_cache").fetchone()["n"] == 0


def test_concurrent_atomic_quota_reservation(social_stub):
    results: list[bool] = []
    lock = threading.Lock()
    barrier = threading.Barrier(12)

    def attempt():
        barrier.wait()
        ok = social.reserve_quota("tikhub", 5)
        with lock:
            results.append(ok)

    threads = [threading.Thread(target=in_context(attempt)) for _ in range(12)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()

    assert results.count(True) == 5
    assert results.count(False) == 7
    with db.tx() as conn:
        assert conn.execute("SELECT used_calls FROM external_fetch_quota WHERE provider = 'tikhub'").fetchone()["used_calls"] == 5

    # 配额耗尽后不应发出任何 HTTP 请求
    _, stub = social_stub
    assert config.get_settings().social_max_calls_per_day == 100
    if MULTI:
        set_limits(daily_social_calls=0)
    else:
        with db.tx() as conn:
            conn.execute("UPDATE external_fetch_quota SET used_calls = 100 WHERE provider = 'tikhub'")
    before = len(stub.calls)
    try:
        with pytest.raises(JobError) as e:
            fetch.fetch("https://www.douyin.com/video/7350810998023949599")
    finally:
        if MULTI:
            set_limits(daily_social_calls=1_000_000)
    assert e.value.code == "provider_budget_exceeded" and not e.value.retryable
    assert len(stub.calls) == before


# ---------- 5. 端到端链路、短链去重边界、manual_content / cancel 栅栏、capabilities ----------
def test_e2e_capture_reprocess_cache_and_shortlink_duplicate_safe(phone, capture, drain, social_stub, monkeypatch):
    _, stub = social_stub
    stub.routes["GET:/api/v1/xiaohongshu/app_v2/get_note_detail"] = _json_resp({
        "code": 200,
        "data": {
            "code": 0,
            "success": True,
            "data": [{
                "model_type": "note",
                "note_list": [{
                    "title": "生产排班记录表",
                    "desc": "每条排班记录都要写清负责人、班次和交接风险点，避免夜班漏项。#排班[话题]#",
                    "user": {"nickname": "班组长"},
                    "time": 1766100000,
                }],
            }],
        },
    })

    # 1. 收录纯本地入库，不触发外网请求
    url = "https://www.xiaohongshu.com/explore/65a1b2c3d4e5f60001234567"
    item = capture(f"看看这个 {url}")
    assert item["source"]["kind"] == "xiaohongshu"
    assert len(stub.calls) == 0

    # 2. 后台执行 extract + analyze，且不污染用户 attachments 表
    drain()
    got = phone("GET", f"/v1/items/{item['id']}")
    assert got["extraction"]["state"] == "succeeded"
    assert got["analysis"] is not None
    assert got["attachments"] == []
    assert len(stub.calls) == 1

    # 3. reprocess(extract) 命中缓存，不重复扣费
    phone("POST", f"/v1/items/{item['id']}/reprocess", {"stage": "extract"}, expect=202)
    drain()
    assert len(stub.calls) == 1

    # 4. 另收一条短链展开到同一 canonical_url：保留原 url，更新 canonical_url/source_kind，且不删除当前条目
    monkeypatch.setattr(fetch, "expand_url", lambda u, **kw: url)
    short_item = capture("朋友转的 https://xhslink.com/a/dup123")
    assert short_item["id"] != item["id"]
    drain()
    short_got = phone("GET", f"/v1/items/{short_item['id']}")
    assert short_got["deleted_at"] is None
    assert short_got["source"]["url"] == "https://xhslink.com/a/dup123"
    assert short_got["source"]["canonical_url"] == url
    assert short_got["source"]["kind"] == "xiaohongshu"
    assert short_got["extraction"]["state"] == "succeeded"
    assert len(stub.calls) == 1  # 复用同一 canonical_key 缓存


def test_manual_content_fences_inflight_extract(phone, capture, monkeypatch):
    entered, release = threading.Event(), threading.Event()

    def slow_fetch(url, **kw):
        entered.set()
        release.wait(5)
        return fetch.Fetched(
            paragraphs=[{"id": "p1", "index": 1, "section_index": 1, "kind": "text", "text": "旧抓取结果不应覆盖手动补录。"}],
            title="旧抓取标题",
            site_name="小红书",
            final_url=url,
            resolved_kind="xiaohongshu",
        )

    monkeypatch.setattr(fetch, "fetch", slow_fetch)
    item = capture("https://www.xiaohongshu.com/explore/65a1b2c3d4e5f60001234567")

    with db.tx() as conn:
        job = worker.claim(conn, "test-worker")
    assert job and job["kind"] == "extract"

    stop = threading.Event()
    t = threading.Thread(target=in_context(worker.execute), args=(job, stop))
    t.start()
    assert entered.wait(3)

    # 在 extract 进行中，用户提交 manual-content
    phone("PUT", f"/v1/items/{item['id']}/manual-content", {
        "title": "手动补录标题",
        "text": "这是用户手动补录的正文内容，必须保留。",
        "coverage": "full",
    })
    release.set()
    t.join(5)

    got = phone("GET", f"/v1/items/{item['id']}")
    assert got["extraction"]["manual"] is True
    snap = phone("GET", f"/v1/items/{item['id']}/snapshot")
    assert snap["title"] == "手动补录标题"
    assert "手动补录的正文内容" in snap["paragraphs"][0]["text"]


def test_cancel_processing_stops_inflight_extract(phone, capture, monkeypatch):
    entered, saw_cancel = threading.Event(), threading.Event()

    def cancellable_fetch(url, *, cancelled=None, **kw):
        entered.set()
        for _ in range(50):
            if cancelled is not None and cancelled.is_set():
                saw_cancel.set()
                raise Superseded
            threading.Event().wait(0.05)
        return fetch.Fetched(
            paragraphs=[{"id": "p1", "index": 1, "section_index": 1, "kind": "text", "text": "不应写入"}],
            final_url=url,
            resolved_kind="xiaohongshu",
        )

    monkeypatch.setattr(fetch, "fetch", cancellable_fetch)
    item = capture("https://www.xiaohongshu.com/explore/65a1b2c3d4e5f60001234567")
    with db.tx() as conn:
        job = worker.claim(conn, "test-worker")
    stop = threading.Event()
    t = threading.Thread(target=in_context(worker.execute), args=(job, stop))
    t.start()
    assert entered.wait(3)

    phone("POST", f"/v1/items/{item['id']}/processing/cancel")
    t.join(5)
    assert saw_cancel.is_set()

    got = phone("GET", f"/v1/items/{item['id']}")
    assert got["processing"]["state"] == "cancelled"
    assert got["extraction"]["snapshot_id"] is None


def test_capabilities_reflects_social_sources(phone, monkeypatch):
    monkeypatch.setenv("SHIYE_SOCIAL_PROVIDER", "none")
    config.get_settings.cache_clear()
    caps = phone("GET", "/v1/capabilities")
    by_kind = {s["kind"]: s for s in caps["sources"]}
    assert set(by_kind) >= {"wechat", "web", "x", "github", "xiaohongshu", "douyin", "bilibili"}
    assert by_kind["xiaohongshu"]["status"] == "unavailable"
    assert by_kind["douyin"]["status"] == "unavailable"
    assert by_kind["bilibili"]["status"] == "best_effort"

    monkeypatch.setenv("SHIYE_SOCIAL_PROVIDER", "tikhub")
    monkeypatch.setenv("SHIYE_TIKHUB_API_KEY", "k-test")
    config.get_settings.cache_clear()
    try:
        caps2 = phone("GET", "/v1/capabilities")
        by_kind2 = {s["kind"]: s for s in caps2["sources"]}
        assert by_kind2["xiaohongshu"]["status"] == "supported"
        assert by_kind2["douyin"]["status"] == "supported"
        assert by_kind2["bilibili"]["status"] == "supported"
        assert by_kind2["wechat"]["status"] == "supported"
        assert by_kind2["x"]["status"] == "supported"
    finally:
        config.get_settings.cache_clear()


def test_social_check_script_offline(social_stub):
    import importlib.util
    from pathlib import Path

    _, stub = social_stub
    stub.routes["GET:/api/v1/douyin/app/v3/fetch_one_video"] = _json_resp({
        "code": 200,
        "data": {"aweme_detail": {"desc": "校准脚本文案示例", "author": {"nickname": "作者"}}},
    })
    script_path = Path(__file__).resolve().parents[1] / "scripts" / "social_check.py"
    spec = importlib.util.spec_from_file_location("social_check", script_path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    report = mod.inspect_url("https://www.douyin.com/video/7350810998023949599")
    assert report["ok"] is True and report["provider"] == "tikhub" and report["resolved_kind"] == "douyin"


def test_x_derives_natural_title_instead_of_wrapper_heading():
    payload = social.SocialPayload(
        platform="x",
        canonical_url="https://x.com/demo/status/999",
        title=None,
        author="Alice (@alice)",
        site_name="X",
        body_text="今天给团队做了一场培训，用的是 Melissa Perri 的《Escaping the Build Trap》。这是今年我读过最有用的书。\n\n几个让我反复回味的观点：",
        coverage="full",
        provider="fxtwitter",
    )
    fetched = payload.to_fetched()
    assert fetched.title == "今天给团队做了一场培训，用的是 Melissa Perri 的《Escaping the Build Trap》。"
    assert fetched.title != "帖文正文"
