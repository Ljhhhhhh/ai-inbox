from datetime import datetime
from zoneinfo import ZoneInfo

import pytest

from shiye import fetch
from shiye.extract import paragraphs_from_text
from shiye.jobs import JobError
from shiye.processing import ground, one_question
from shiye.timeparse import parse_time
from shiye.urls import canonicalize, find_url, source_kind

TZ = "Asia/Taipei"
NOW = datetime(2026, 12, 19, 10, 36, tzinfo=ZoneInfo(TZ))  # 周六


@pytest.mark.parametrize("text,expect,src", [
    ("明天下午提醒我核对试产清单", "2026-12-20 15:00", "明天下午"), ("明天下午三点半开会", "2026-12-20 15:30", "明天下午三点半"),
    ("今晚八点打电话", "2026-12-19 20:00", "今晚八点"), ("后天提醒我", "2026-12-21 09:00", "后天"),
    ("下周三上午10点交表", "2026-12-23 10:00", "下周三上午10点"), ("周一提醒我", "2026-12-21 09:00", "周一"),
    ("两小时后提醒我", "2026-12-19 12:36", "两小时后"), ("半小时后提醒", "2026-12-19 11:06", "半小时后"),
    ("12月25日14:30 交付", "2026-12-25 14:30", "12月25日14:30"), ("1月3号提醒我", "2027-01-03 09:00", "1月3号"),
    ("下午4点前发", "2026-12-19 16:00", "下午4点"), ("早上9点提醒我", "2026-12-20 09:00", "早上9点"),
    ("三天后下午提醒我", "2026-12-22 15:00", "三天后下午"), ("20号提醒我", "2026-12-20 09:00", "20号"),
    ("明晚提醒我", "2026-12-20 20:00", "明晚"), ("中午12点吃饭", "2026-12-19 12:00", "中午12点"),
])
def test_time(text, expect, src):
    c = parse_time(text, NOW, TZ)
    assert c and c.at.strftime("%Y-%m-%d %H:%M") == expect and c.source_text == src


@pytest.mark.parametrize("text", ["整理供应商打样反馈", "能不能让班长说一段话", "13月40日提醒我", "有三个问题", "今天上午提醒我"])
def test_no_time(text):
    assert parse_time(text, NOW, TZ) is None


def test_urls():
    assert find_url("看这个https://a.com/b。好") == "https://a.com/b"
    assert canonicalize("http://mp.weixin.qq.com/s?__biz=A&mid=1&idx=1&sn=z&scene=2#rd") == "https://mp.weixin.qq.com/s?__biz=A&idx=1&mid=1&sn=z"
    assert canonicalize("https://mobile.twitter.com/u/status/12?s=20") == "https://x.com/u/status/12"
    assert canonicalize("https://github.com/a/b.git") == "https://github.com/a/b"
    assert source_kind("https://evilgithub.com/x") == "web"


@pytest.mark.parametrize("url", [
    "http://127.0.0.1/", "http://localhost/", "http://10.0.0.1/", "http://[::1]/", "http://169.254.169.254/", "http://192.168.0.18/",
    "http://example.com:22/", "http://u:p@example.com/", "http://[::ffff:127.0.0.1]/", "http://router.local/", "http://0.0.0.0/", "http://2130706433/", "http://100.64.0.1/"])
def test_ssrf(url):
    with pytest.raises(JobError) as e:
        fetch.get(url)
    assert e.value.code == "blocked_address"


def test_dns_rebinding_blocked(monkeypatch):
    import socket
    monkeypatch.setattr(socket, "getaddrinfo", lambda *a, **k: [(2, 1, 6, "", ("10.1.2.3", 80))])
    with pytest.raises(JobError) as e:
        fetch.get("http://innocent.example.com/")
    assert e.value.code == "blocked_address"


def test_redirect_to_metadata_blocked(web):
    with pytest.raises(JobError) as e:
        fetch.get(web + "/to-metadata")
    assert e.value.code == "blocked_address"


def test_ground_returns_source_characters():
    ps = {p["id"]: p for p in paragraphs_from_text("# 标题\n\n每条写清 三件事，谁负责。\n\n第二段")}
    assert ground(ps, "p3", "写清三件事") == ("p2", "写清 三件事")
    assert ground(ps, "p2", "编造的句子") is None


def test_one_question():
    assert one_question("谁受益？多久一次？") == "谁受益？"
    assert one_question("谁受益") == "谁受益？" and one_question(" ") is None


def test_wechat_and_x(monkeypatch):
    import json

    import httpx
    page = "<html><h1 id=activity-name> 标题 </h1><a id=js_name>号</a><div id=js_content><p>" + "正文内容很长。" * 8 + "</p><section><p>第二段<br>换行</p></section><script>x</script></div><script>var d={ori_create_time: '1794917376' * 1}</script></html>"
    H = httpx.Headers({"content-type": "text/html; charset=utf-8"})
    monkeypatch.setattr(fetch, "get", lambda u, h=None: (200, H, page.encode(), u))
    f = fetch.fetch("https://mp.weixin.qq.com/s/abc")
    assert f.published_at.startswith("2026-11-17T12:09")
    assert f.title == "标题" and f.site_name == "号" and [p["text"] for p in f.paragraphs][1:] == ["第二段", "换行"]
    monkeypatch.setattr(fetch, "get", lambda u, h=None: (200, H, "<html>环境异常 完成验证后即可继续访问</html>".encode(), u))
    with pytest.raises(JobError) as e:
        fetch.fetch("https://mp.weixin.qq.com/s/abc")
    assert e.value.code == "verification_required"
    html = '<blockquote><p>第一行<br>第二行 很长…</p>&mdash; A</blockquote>'
    monkeypatch.setattr(fetch, "get", lambda u, h=None: (200, H, json.dumps({"html": html, "author_name": "A"}).encode(), u))
    f = fetch.fetch("https://x.com/a/status/1")
    assert f.coverage == "partial" and f.author == "A"


def test_subprocess_isolation(monkeypatch):
    from shiye import proc
    monkeypatch.setenv("SHIYE_AI_API_KEY", "leak")
    code, out, _ = proc.run(["/usr/bin/env"], timeout=5)
    assert code == 0 and "leak" not in out and "SHIYE" not in out
    import time
    t = time.monotonic()
    with pytest.raises(proc.ProcTimeout):
        proc.run(["/bin/sh", "-c", "sleep 30 & sleep 30"], timeout=0.5)
    assert time.monotonic() - t < 3


PROSE = "Operators measure each part with a calibrated instrument and record the reading on the traveler. " * 4
ZH = "操作员用校准过的量具逐件测量，并把读数写在随料单上，超差的零件移到待处理架。" * 6


@pytest.mark.parametrize("title,first,body,code", [
    # 正常文章，标题恰好以故障词开头
    ("Maintenance checklist for workshop equipment", None, PROSE + "Tag machines that are down for maintenance.", None),
    ("Maintenance: what every shop needs", None, PROSE, None),
    ("Maintenance - Lathe X200 manual", "Maintenance", PROSE, None),
    ("Planned maintenance", None, PROSE, None),
    ("Forbidden City visitor guide", None, PROSE, None),
    ("404 ways to lose a customer", None, PROSE, None),
    ("500 words on inspection", None, PROSE, None),
    ("Not found in most shops: a good hold rack", None, PROSE, None),
    ("请求失败的常见原因", None, ZH + "可以稍后重试。", None),
    ("系统维护工程师的一天", None, ZH, None),
    # 真正的故障页
    ("Maintenance", None, "Acme is getting an upgrade.", "network_error"),
    ("Maintenance", None, PROSE + "We'll be back soon.", "network_error"),
    ("Scheduled Maintenance", None, "Our website is down for a few hours. " * 8, "network_error"),
    ("Acme", "Down for maintenance", PROSE, "network_error"),
    ("Site maintenance | Acme", None, PROSE, "network_error"),
    ("Maintenance in progress", None, PROSE, "network_error"),
    ("503 Service Temporarily Unavailable", None, "nginx", "network_error"),
    ("Error 502 - Bad Gateway | Acme", None, PROSE, "network_error"),
    ("Service unavailable while we upgrade", None, PROSE + "Please try again later.", "network_error"),
    ("系统维护中", None, ZH, "network_error"),
    ("网站维护公告", None, ZH, "network_error"),
    ("404 - 页面不存在", None, ZH, "not_found"),
    ("404: This page could not be found", None, PROSE, "not_found"),
    ("Page not found · Acme", None, PROSE, "not_found"),
    ("403 Forbidden", None, PROSE, "forbidden"),
    ("Access denied on this server", None, PROSE + "You don't have permission to access this page.", "forbidden"),
])
def test_error_page_needs_more_than_a_title_word(title, first, body, code):
    from shiye.fetch import _reject_shell
    from shiye.jobs import JobError
    got = None
    try:
        _reject_shell([title, first or title], [{"text": first or title}, {"text": body}])
    except JobError as e:
        got = e.code
    assert got == code
