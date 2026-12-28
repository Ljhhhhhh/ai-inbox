"""链接抓取。只发出无凭据的 GET，固定到校验过的公网地址，限制跳转、端口、时长与体积。"""
import ipaddress
import json
import os
import re
import socket
import ssl
import threading
import time
import zlib
from dataclasses import dataclass, field
from datetime import UTC, datetime
from pathlib import Path
from typing import Literal
from urllib.parse import quote, unquote, urljoin, urlsplit
from uuid import uuid4

import httpcore
import httpx
from lxml import html as lhtml

from .config import get_settings
from .extract import blocks_from_article, numbered, paragraphs_from_text
from .jobs import JobError, Superseded
from .urls import is_short_link, source_kind

UA = "Mozilla/5.0 (compatible; ShiyeReader/1.0; personal use)"
META_REFRESH_RE = re.compile(
    r"""<meta[^>]+http-equiv\s*=\s*["']?refresh["']?[^>]+content\s*=\s*["'][^"']*?url\s*=\s*([^"'\s>]+)""",
    re.I,
)


@dataclass
class Fetched:
    paragraphs: list[dict]
    title: str | None = None
    author: str | None = None
    site_name: str | None = None
    published_at: str | None = None
    coverage: str = "full"
    note: str | None = None
    extra: dict = field(default_factory=dict)
    final_url: str | None = None
    resolved_kind: str | None = None
    provider: str | None = None
    media_images: list[str] = field(default_factory=list)
    media_audio: str | None = None  # 口播音源
    media_video: str | None = None  # 带画面的视频地址，纯音频时为空
    media_duration_seconds: int | None = None
    media_headers: dict[str, str] = field(default_factory=dict)
    has_subtitles: bool = False
    base_markdown: str | None = None
    base_note: str | None = None


def _allowed_private() -> set[str]:
    return {h.strip().lower() for h in get_settings().fetch_allow_private_hosts.split(",") if h.strip()}


def _public(ip: str) -> bool:
    a = ipaddress.ip_address(ip.split("%")[0])
    if isinstance(a, ipaddress.IPv6Address) and (a.ipv4_mapped or a.sixtofour or a.teredo):
        return False
    return a.is_global and not a.is_multicast and not a.is_reserved


def _blocked() -> JobError:
    return JobError("blocked_address", "这个链接指向内网或不允许访问的地址，未抓取。")


def check_url(url: str) -> None:
    p = urlsplit(url)
    try:
        port = p.port
    except ValueError:
        raise _blocked() from None
    if p.scheme not in ("http", "https") or not p.hostname or p.username or p.password:
        raise _blocked()
    host = p.hostname.lower()
    if f"{host}:{port or (443 if p.scheme == 'https' else 80)}" in _allowed_private():
        return
    if port not in (None, 80, 443) or host == "localhost" or host.endswith((".localhost", ".local", ".internal", ".lan")):
        raise _blocked()
    try:
        if not _public(host):
            raise _blocked()
    except ValueError:
        if "." not in host:
            raise _blocked() from None


class _PinnedBackend(httpcore.NetworkBackend):
    """自行解析域名，所有结果都须为公网地址，并直接连接已校验的 IP，避免 DNS 重绑定。"""

    def __init__(self):
        self.inner = httpcore.SyncBackend()

    def connect_tcp(self, host, port, timeout=None, local_address=None, socket_options=None):
        try:
            ips = list(dict.fromkeys(a[4][0] for a in socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)))
        except socket.gaierror as e:
            raise httpcore.ConnectError(str(e)) from e
        if f"{host}:{port}".lower() not in _allowed_private() and not all(_public(ip) for ip in ips):
            raise _blocked()
        ips = ips[:4]
        deadline = None if timeout is None else time.monotonic() + timeout
        last: Exception | None = None
        for i, ip in enumerate(ips):
            # 连接时限由各地址分摊，前面没用完的留给后面，总耗时不超过一次连接时限
            share = None if deadline is None else (deadline - time.monotonic()) / (len(ips) - i)
            if share is not None and share <= 0:
                break
            try:
                return self.inner.connect_tcp(ip, port, share, local_address, socket_options)
            except (httpcore.ConnectError, httpcore.ConnectTimeout) as e:
                last = e
        raise last or httpcore.ConnectError("no address")


def ensure_public_dns(url: str) -> None:
    """在调用外部子进程前强制校验目标域名解析到的全部 IP 均为公网地址。"""
    p = urlsplit(url)
    host = (p.hostname or "").lower()
    port = p.port or (443 if p.scheme.lower() == "https" else 80)
    if f"{host}:{port}" in _allowed_private():
        return
    try:
        ips = list(dict.fromkeys(a[4][0] for a in socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)))
    except socket.gaierror:
        raise JobError("network_error", "暂时无法解析目标网站地址。", retryable=True) from None
    if not ips or not all(_public(ip) for ip in ips):
        raise _blocked()


def _client(host: str, *, timeout: float | None = None) -> httpx.Client:
    s = get_settings()
    t_sec = s.fetch_timeout_seconds if timeout is None else timeout
    kw = {"timeout": httpx.Timeout(t_sec, connect=min(10.0, t_sec)), "trust_env": False, "follow_redirects": False,
          "headers": {"User-Agent": UA, "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.6",
                                                "Accept-Encoding": "gzip"}}
    if s.fetch_proxy and host in {h.strip().lower() for h in s.fetch_proxy_hosts.split(",")}:
        return httpx.Client(proxy=s.fetch_proxy, **kw)
    t = httpx.HTTPTransport(trust_env=False)
    t._pool = httpcore.ConnectionPool(ssl_context=ssl.create_default_context(), network_backend=_PinnedBackend(),
                                      max_connections=2)
    return httpx.Client(transport=t, **kw)


def _transport_error(code: str, message: str, cause: Exception, first: bool) -> JobError:
    e = JobError(code, message, retryable=True)
    e.unbilled = first and isinstance(cause, (httpx.ConnectError, httpx.ConnectTimeout, httpx.UnsupportedProtocol, httpx.InvalidURL))
    return e


def _origin(url: str) -> tuple:
    p = urlsplit(url)
    return p.scheme.lower(), (p.hostname or "").lower(), p.port or (443 if p.scheme.lower() == "https" else 80)


def _get(url: str, headers: dict | None = None, *, timeout: float | None = None,
         cancelled: threading.Event | None = None) -> tuple[int, httpx.Headers, bytes, str]:
    s = get_settings()
    t_sec = s.fetch_timeout_seconds if timeout is None else timeout
    deadline = time.monotonic() + t_sec * 2
    origin = _origin(url)
    for hop in range(6):  # hop > 0 时前面的请求已经发出去了
        if cancelled is not None and cancelled.is_set():
            raise Superseded
        try:
            check_url(url)
        except JobError as e:
            e.unbilled = hop == 0
            raise
        host = (urlsplit(url).hostname or "").lower()
        # 跳转到其他来源时不带附加请求头（可能含 GitHub 或 TikHub 令牌），换端口或降级到 http 也算
        h = headers if _origin(url) == origin else None
        try:
            with _client(host, timeout=t_sec) as c, c.stream("GET", url, headers=h) as r:
                if r.status_code in (301, 302, 303, 307, 308) and r.headers.get("location"):
                    url = urljoin(url, r.headers["location"])
                    continue
                enc = r.headers.get("content-encoding", "").strip().lower()
                if enc not in ("", "identity", "gzip", "x-gzip"):
                    raise JobError("unsupported_content", "网站返回了不支持的压缩格式。可以补充正文。")
                gz, buf = zlib.decompressobj(31) if enc.endswith("gzip") else None, bytearray()
                for part in r.iter_raw(65536):
                    if cancelled is not None and cancelled.is_set():
                        raise Superseded
                    # 限量解压，压缩炸弹在展开前就会停下
                    buf += gz.decompress(part, s.fetch_max_bytes + 1 - len(buf)) if gz else part
                    if len(buf) > s.fetch_max_bytes:
                        raise JobError("unsupported_content", "页面过大，未抓取。可以补充正文。")
                    if time.monotonic() > deadline:
                        raise JobError("timeout", "页面响应超时。", retryable=True)
                if gz and buf and not gz.eof:
                    raise JobError("network_error", "页面内容传输不完整。", retryable=True)
                return r.status_code, r.headers, bytes(buf), url
        except httpx.TimeoutException as e:
            raise _transport_error("timeout", "页面响应超时。", e, hop == 0) from None
        except (httpx.HTTPError, httpx.InvalidURL, httpcore.NetworkError, zlib.error) as e:
            raise _transport_error("network_error", "暂时连接不上这个网站。", e, hop == 0) from None
    raise JobError("network_error", "页面跳转次数过多。")


def get(url: str, headers: dict | None = None) -> tuple[int, httpx.Headers, bytes, str]:
    return _get(url, headers)


_default_get = get


def get_with_options(url: str, headers: dict | None = None, *, timeout: float | None = None,
                     cancelled: threading.Event | None = None) -> tuple[int, httpx.Headers, bytes, str]:
    if cancelled is not None and cancelled.is_set():
        raise Superseded
    if get is not _default_get:
        return get(url, headers)
    return _get(url, headers, timeout=timeout, cancelled=cancelled)


def post_json(url: str, payload: dict, headers: dict | None = None, *, timeout: float | None = None,
              cancelled: threading.Event | None = None) -> tuple[int, httpx.Headers, bytes, str]:
    """安全发出受限 JSON POST（用于聚合 API 的 POST 端点），同样执行公网 IP 校验、限体积与超时。"""
    if cancelled is not None and cancelled.is_set():
        raise Superseded
    s = get_settings()
    t_sec = s.fetch_timeout_seconds if timeout is None else timeout
    deadline = time.monotonic() + t_sec * 2
    try:
        check_url(url)
    except JobError as e:
        e.unbilled = True
        raise
    host = (urlsplit(url).hostname or "").lower()
    req_headers = {"Content-Type": "application/json", **(headers or {})}
    try:
        with _client(host, timeout=t_sec) as c, c.stream("POST", url, headers=req_headers, json=payload) as r:
            enc = r.headers.get("content-encoding", "").strip().lower()
            if enc not in ("", "identity", "gzip", "x-gzip"):
                raise JobError("unsupported_content", "网站返回了不支持的压缩格式。可以补充正文。")
            gz, buf = zlib.decompressobj(31) if enc.endswith("gzip") else None, bytearray()
            for part in r.iter_raw(65536):
                if cancelled is not None and cancelled.is_set():
                    raise Superseded
                buf += gz.decompress(part, s.fetch_max_bytes + 1 - len(buf)) if gz else part
                if len(buf) > s.fetch_max_bytes:
                    raise JobError("unsupported_content", "页面过大，未抓取。可以补充正文。")
                if time.monotonic() > deadline:
                    raise JobError("timeout", "页面响应超时。", retryable=True)
            if gz and buf and not gz.eof:
                raise JobError("network_error", "页面内容传输不完整。", retryable=True)
            return r.status_code, r.headers, bytes(buf), url
    except httpx.TimeoutException as e:
        raise _transport_error("timeout", "页面响应超时。", e, True) from None
    except (httpx.HTTPError, httpx.InvalidURL, httpcore.NetworkError, zlib.error) as e:
        raise _transport_error("network_error", "暂时连接不上这个网站。", e, True) from None


_SENSITIVE_HEADERS = {"authorization", "cookie", "proxy-authorization", "x-api-key"}
_HLS_MIMES = {"application/vnd.apple.mpegurl", "application/x-mpegurl", "audio/mpegurl", "audio/x-mpegurl", "application/dash+xml"}


def _detect_image_mime(head: bytes) -> str | None:
    if head.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    if head.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png"
    if head.startswith((b"GIF87a", b"GIF89a")):
        return "image/gif"
    if len(head) >= 12 and head[:4] == b"RIFF" and head[8:12] == b"WEBP":
        return "image/webp"
    return None


def download_to_path(url: str, dst: Path, *, headers: dict[str, str] | None = None, max_bytes: int,
                     timeout: float | None = None, kind: Literal["image", "audio"] = "image",
                     cancelled: threading.Event | None = None) -> tuple[str, int]:
    """安全流式下载社媒媒体到本地临时路径。每跳校验公网 IP、限体积、校验格式，fsync 后原子重命名。"""
    s = get_settings()
    t_sec = s.social_timeout_seconds if timeout is None else timeout
    deadline = time.monotonic() + max(t_sec * 2, 60.0)
    origin = _origin(url)
    cur = url
    for _ in range(6):
        if cancelled is not None and cancelled.is_set():
            raise Superseded
        check_url(cur)
        host = (urlsplit(cur).hostname or "").lower()
        if headers:
            if _origin(cur) == origin:
                req_headers = dict(headers)
            else:
                req_headers = {k: v for k, v in headers.items() if k.lower() not in _SENSITIVE_HEADERS}
        else:
            req_headers = None

        tmp = dst.parent / f".{dst.name}.{uuid4().hex}.tmp"
        try:
            with _client(host, timeout=t_sec) as c, c.stream("GET", cur, headers=req_headers) as r:
                if r.status_code in (301, 302, 303, 307, 308) and r.headers.get("location"):
                    cur = urljoin(cur, r.headers["location"])
                    continue
                if r.status_code >= 400:
                    raise JobError("media_download_failed", "社媒媒体下载失败。", retryable=r.status_code >= 500 or r.status_code == 429)
                cl = r.headers.get("content-length", "").strip()
                if cl.isdigit() and int(cl) > max_bytes:
                    raise JobError("media_too_large", "社媒媒体超过大小上限，已跳过。")
                raw_ctype = r.headers.get("content-type", "").split(";", 1)[0].strip().lower()
                if kind == "audio" and (raw_ctype in _HLS_MIMES or raw_ctype.startswith("text/")):
                    raise JobError("media_download_failed", "暂不支持直接转写流媒体清单或非音视频链接。")

                dst.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
                total = 0
                head = bytearray()
                with open(tmp, "wb") as fh:
                    for part in r.iter_bytes(65536):
                        if cancelled is not None and cancelled.is_set():
                            raise Superseded
                        if not part:
                            continue
                        total += len(part)
                        if total > max_bytes:
                            raise JobError("media_too_large", "社媒媒体超过大小上限，已跳过。")
                        if time.monotonic() > deadline:
                            raise JobError("media_download_failed", "社媒媒体下载超时。", retryable=True)
                        if len(head) < 64:
                            head += part[:64 - len(head)]
                        fh.write(part)
                    fh.flush()
                    os.fsync(fh.fileno())

                if kind == "image":
                    detected = _detect_image_mime(bytes(head))
                    if not detected:
                        raise JobError("media_download_failed", "图片内容格式不受支持或无效。")
                    mime = detected
                else:
                    h_low = bytes(head).lstrip().lower()
                    if total < 256 or h_low.startswith((b"#extm3u", b"<!doctype", b"<html", b"<?xml")):
                        raise JobError("media_download_failed", "音视频内容无效或为流媒体清单。")
                    mime = raw_ctype or "application/octet-stream"

                os.replace(tmp, dst)
                return mime, total
        except (JobError, Superseded):
            tmp.unlink(missing_ok=True)
            raise
        except httpx.TimeoutException:
            tmp.unlink(missing_ok=True)
            raise JobError("media_download_failed", "社媒媒体下载超时。", retryable=True) from None
        except (httpx.HTTPError, httpx.InvalidURL, httpcore.NetworkError, OSError):
            tmp.unlink(missing_ok=True)
            raise JobError("media_download_failed", "社媒媒体下载失败。", retryable=True) from None
    raise JobError("media_download_failed", "社媒媒体跳转次数过多。")


def expand_url(url: str, *, max_hops: int = 8, cancelled: threading.Event | None = None) -> str:
    """安全展开社媒短链。每跳校验公网 IP，仅追踪重定向或在短链页读取极小范围 meta refresh。"""
    s = get_settings()
    cur = url
    for _ in range(max_hops):
        if cancelled is not None and cancelled.is_set():
            raise Superseded
        check_url(cur)
        if cur != url and not is_short_link(cur):
            # 已离开短链域名即停止：继续跟随会被平台导向登录/风控页（如 xiaohongshu → rednote 登录错误页）
            return cur
        host = (urlsplit(cur).hostname or "").lower()
        try:
            with _client(host, timeout=min(s.fetch_timeout_seconds, 15.0)) as c:
                r = c.head(cur)
                if r.status_code in (301, 302, 303, 307, 308) and r.headers.get("location"):
                    cur = urljoin(cur, r.headers["location"])
                    continue
                # 部分短链（如 xhslink.com/o/…）对 HEAD 返回 404，但 GET 会正常 302，故任何 HEAD 错误都改用 GET 再试
                if r.status_code >= 400 or (r.status_code == 200 and is_short_link(cur)):
                    with c.stream("GET", cur) as gr:
                        if gr.status_code in (301, 302, 303, 307, 308) and gr.headers.get("location"):
                            cur = urljoin(cur, gr.headers["location"])
                            continue
                        if gr.status_code == 200 and is_short_link(cur):
                            buf = bytearray()
                            for part in gr.iter_bytes(8192):
                                buf += part
                                if len(buf) >= 32768:
                                    break
                            m = META_REFRESH_RE.search(buf.decode("utf-8", "replace"))
                            if m:
                                target = urljoin(cur, m.group(1).strip().strip("'\""))
                                if target != cur:
                                    cur = target
                                    continue
                return cur
        except httpx.TimeoutException:
            raise JobError("timeout", "短链展开超时。", retryable=True) from None
        except (httpx.HTTPError, httpx.InvalidURL, httpcore.NetworkError):
            raise JobError("network_error", "暂时无法展开这个短链。", retryable=True) from None
    raise JobError("network_error", "短链跳转次数过多。")


def _status(code: int, headers: httpx.Headers) -> None:
    if code < 400:
        return
    if code in (404, 410):
        raise JobError("not_found", "页面不存在或已删除。链接已保留，可以补充正文。")
    if code == 401:
        raise JobError("login_required", "页面需要登录，暂时读不到正文。可以补充正文。")
    if code == 429:
        wait = headers.get("retry-after", "")
        raise JobError("rate_limited", "来源限制了访问频率，稍后会重试。", retryable=True,
                       retry_after=min(int(wait), 3600) if wait.isdigit() else None)
    if code >= 500:
        raise JobError("network_error", "来源网站暂时出错，稍后会重试。", retryable=True)
    raise JobError("forbidden", "来源拒绝访问，暂时读不到正文。可以补充正文。")


def _wechat_with_fallback(url: str, *, job_id=None, item_id=None, cancelled=None) -> Fetched:
    from . import social

    try:
        return _wechat(url)
    except JobError as e:
        if e.code in ("verification_required", "empty_content", "forbidden", "rate_limited") and social.provider_available():
            return social.fetch_via_provider("wechat", url, job_id=job_id, item_id=item_id, cancelled=cancelled)
        raise


def _x_with_fallback(url: str, *, job_id=None, item_id=None, cancelled=None) -> Fetched:
    from . import social

    s = get_settings()
    if s.social_fxtwitter_enabled:
        try:
            return social.fetch_x_fxtwitter(url, job_id=job_id, item_id=item_id, cancelled=cancelled).to_fetched(final_url=url)
        except JobError as e:
            if e.code == "unsupported_content":
                raise
            # FxTwitter 不可用、格式异常、受限时先退回 oEmbed，再按需降级 TikHub
            fx_err = e
    else:
        fx_err = None

    oembed_res: Fetched | None = None
    oembed_err: JobError | None = None
    try:
        oembed_res = _x(url)
        if oembed_res.coverage == "full":
            return oembed_res
    except JobError as e:
        oembed_err = e

    if social.provider_available():
        try:
            return social.fetch_via_provider("x", url, job_id=job_id, item_id=item_id, cancelled=cancelled)
        except JobError:
            if oembed_res is not None:
                return oembed_res
            raise

    if oembed_res is not None:
        return oembed_res
    raise oembed_err or fx_err or JobError("empty_content", "没有取得帖文正文。可以补充正文。")


def fetch(url: str, *, job_id=None, item_id=None, cancelled: threading.Event | None = None) -> Fetched:
    from . import social

    if cancelled is not None and cancelled.is_set():
        raise Superseded
    final_url = expand_url(url, cancelled=cancelled) if is_short_link(url) else url
    kind = source_kind(final_url)
    if kind == "wechat":
        res = _wechat_with_fallback(final_url, job_id=job_id, item_id=item_id, cancelled=cancelled)
    elif kind == "x":
        res = _x_with_fallback(final_url, job_id=job_id, item_id=item_id, cancelled=cancelled)
    elif kind == "github":
        res = _github(final_url)
    elif kind == "bilibili":
        res = social.fetch_bilibili(final_url, job_id=job_id, item_id=item_id, cancelled=cancelled)
    elif kind == "xiaohongshu":
        res = social.fetch_xiaohongshu(final_url, job_id=job_id, item_id=item_id, cancelled=cancelled)
    elif kind == "douyin":
        res = social.fetch_douyin(final_url, job_id=job_id, item_id=item_id, cancelled=cancelled)
    else:
        res = _web(final_url)
    if res.final_url is None:
        res.final_url = final_url
    if res.resolved_kind is None:
        res.resolved_kind = kind
    return res


_default_fetch = fetch


def fetch_for_job(url: str, *, job_id=None, item_id=None, cancelled: threading.Event | None = None) -> Fetched:
    if fetch is not _default_fetch:
        try:
            return fetch(url, job_id=job_id, item_id=item_id, cancelled=cancelled)
        except TypeError:
            return fetch(url)
    return _default_fetch(url, job_id=job_id, item_id=item_id, cancelled=cancelled)


# ---------- 来源 ----------
def _tree(body: bytes, headers: httpx.Headers):
    m = re.search(r"charset=([\w-]+)", headers.get("content-type", ""), re.I)
    parser = lhtml.HTMLParser(encoding=m.group(1) if m else None, huge_tree=False, no_network=True)
    try:
        return lhtml.document_fromstring(body, parser=parser)
    except (ValueError, LookupError, TypeError):
        return lhtml.document_fromstring(body)


def _meta(tree, *names: str) -> str | None:
    for n in names:
        v = tree.xpath("//meta[@property=$n or @name=$n]/@content", n=n)
        if v and v[0].strip():
            return " ".join(v[0].split())
    return None


def _wechat(url: str) -> Fetched:
    code, headers, body, _ = get(url)
    _status(code, headers)
    t = _tree(body, headers)
    text = " ".join(t.text_content().split())
    content = t.xpath("//*[@id='js_content']")
    if not content:
        if re.search(r"环境异常|完成验证后即可继续访问|去验证", text):
            raise JobError("verification_required", "公众号要求人工验证，服务器读不到正文。可以在微信中复制后补充。")
        if re.search(r"已被发布者删除|内容已删除|因违规无法查看|此帐号已被屏蔽|链接已过期|参数错误", text):
            raise JobError("not_found", "文章已删除、失效或无法查看。链接已保留，可以补充正文。")
        if t.xpath("//*[contains(@class,'video') or contains(@id,'video') or contains(@class,'wx-root')]"):
            raise JobError("unsupported_content", "这可能是视频或小程序页面，没有可读的文字正文。可以补充正文。")
        raise JobError("empty_content", "没有取得公众号正文。可以重试或补充正文。")
    paras = numbered(blocks_from_article(content[0]))
    if sum(len(p["text"]) for p in paras) < 30:
        raise JobError("empty_content", "文章以图片或视频为主，没有可核对的文字。可以补充正文。")
    ts = re.search(rb"(?:ori_create_time|create_timestamp|\bct)\s*[:=]\s*['\"](\d{10})['\"]", body)
    one = lambda x: next((" ".join(e.text_content().split()) for e in t.xpath(x)), None) or None  # noqa: E731
    return Fetched(paras, title=one("//*[@id='activity-name']") or _meta(t, "og:title"),
                   author=_meta(t, "author") or one("//*[@id='js_author_name']"),
                   site_name=one("//*[@id='js_name']") or "公众号",
                   published_at=datetime.fromtimestamp(int(ts[1]), UTC).isoformat() if ts else None)


def _x(url: str) -> Fetched:
    if not re.match(r"^/[^/]+/status/\d+", urlsplit(url).path):
        raise JobError("unsupported_content", "只能读取单条公开帖文。可以补充正文。")
    try:
        code, headers, body, _ = get("https://publish.x.com/oembed?omit_script=1&hide_thread=1&url=" + quote(url, safe=""))
    except JobError as e:
        if e.code == "blocked_address":  # 目标是固定的官方接口，解析到非公网地址说明本地 DNS 不可信
            raise JobError("network_error", "服务器当前网络不能访问 X。可以补充正文，或由管理者配置抓取代理。") from None
        raise
    if code in (401, 403, 404):
        raise JobError("login_required" if code != 404 else "not_found",
                       "这条帖文受限、已删除或需要登录。可以补充正文。")
    _status(code, headers)
    try:
        d = json.loads(body)
        ps = lhtml.fromstring(d["html"]).xpath("//blockquote/p")
        text = "\n".join(_lines(ps[0]))
    except (ValueError, KeyError, IndexError):
        raise JobError("empty_content", "没有取得帖文正文。可以补充正文。") from None
    if not re.sub(r"https?://\S+|pic\.\S+", "", text).strip():
        raise JobError("empty_content", "帖文只有图片、视频或链接。可以补充正文。")
    cut = text.rstrip().endswith(("…", "...")) or bool(re.search(r"…\s*(https?://\S+\s*)*$", text))
    return Fetched(paragraphs_from_text(text), title=None, author=d.get("author_name"), site_name="X",
                   coverage="partial" if cut else "full",
                   note="长帖文只取得开头部分，不含回复。" if cut else "仅此条帖文，不含图片文字、回复和后续帖文。")


def _lines(el) -> list[str]:
    for br in el.xpath(".//br"):
        br.tail = "\n" + (br.tail or "")
    return [ln for ln in el.text_content().splitlines() if ln.strip()]


def _github(url: str) -> Fetched:
    s = get_settings()
    parts = [p for p in urlsplit(url).path.split("/") if p]
    if len(parts) < 2:
        return _web(url)
    # 路径会拼进带令牌的接口地址，点段或编码后的分隔符可能指向其他接口
    if any(unquote(p) in (".", "..") or re.search(r"[/\\]", unquote(p)) for p in parts) or \
            not all(re.fullmatch(r"[\w.-]+", p, re.A) for p in parts[:2]):
        raise JobError("unsupported_content", "这个 GitHub 链接无效。")
    parts = [unquote(p) for p in parts]
    owner, repo = parts[0], parts[1]
    base = f"{s.github_api_base}/repos/{quote(owner)}/{quote(repo)}"
    h = {"Accept": "application/vnd.github+json"}
    if s.github_token:
        h["Authorization"] = f"Bearer {s.github_token.get_secret_value()}"

    def api(path: str, accept: str | None = None) -> bytes:
        code, hd, body, _ = get(base + path, {**h, **({"Accept": accept} if accept else {})})
        if code in (403, 429) and hd.get("x-ratelimit-remaining") == "0":
            reset = hd.get("x-ratelimit-reset", "")
            wait = max(30.0, float(reset) - time.time()) if reset.isdigit() else 900.0
            raise JobError("rate_limited", "GitHub 访问次数已用完，稍后会重试。", retryable=True, retry_after=min(wait, 3700))
        if code == 404:
            raise JobError("not_found", "仓库不存在或不公开。可以补充正文。")
        _status(code, hd)
        return body

    issue = len(parts) >= 4 and parts[2] in ("issues", "pull") and parts[3].isdigit()
    blob = len(parts) >= 5 and parts[2] == "blob"
    if not (issue or blob) and len(parts) > 2 and parts[2] != "tree":
        return _web(url)
    # 多用户模式下全站令牌可能读得到运营者的私有仓库：先确认公开，再取内容
    info, guarded = None, s.multi_user and s.github_token
    if guarded:
        info = json.loads(api(""))
        if info.get("private") is not False:
            raise JobError("not_found", "仓库不存在或不公开。可以补充正文。")
    if issue:
        d = json.loads(api(f"/issues/{parts[3]}"))
        # 转移过的 issue 会重定向到别的仓库（可能是私有的），只认仍在刚确认过的仓库里的
        if guarded and d.get("repository_url") != info.get("url"):
            raise JobError("not_found", "仓库不存在或不公开。可以补充正文。")
        paras = paragraphs_from_text(f"# {d['title']}\n\n{d.get('body') or ''}")
        return Fetched(paras, title=d["title"], author=(d.get("user") or {}).get("login"), site_name=f"GitHub · {owner}/{repo}",
                       note="仅含主贴，不含评论。")
    if blob:
        path = "/".join(parts[4:])
        raw = api(f"/contents/{quote(path)}?ref={quote(parts[3], safe='')}", "application/vnd.github.raw+json")
        if b"\x00" in raw[:4096]:
            raise JobError("unsupported_content", "这是二进制文件，没有可读文字。")
        text = raw.decode("utf-8", "replace")
        if not path.lower().endswith((".md", ".markdown", ".txt", ".rst")):
            text = f"```\n{text}\n```"
        return Fetched(paragraphs_from_text(text), title=f"{repo}/{path}", author=owner, site_name=f"GitHub · {owner}/{repo}")
    d = info or json.loads(api(""))
    facts = [d.get("description") or "没有填写简介。"]
    facts.append("；".join(x for x in (
        d.get("language") and f"主要语言 {d['language']}",
        f"许可证 {(d.get('license') or {}).get('spdx_id') or '未声明'}", f"星标 {d.get('stargazers_count', 0)}",
        d.get("pushed_at") and f"最近提交 {d['pushed_at'][:10]}", d.get("archived") and "仓库已归档") if x) + "。")
    note, readme = None, ""
    try:
        readme = api("/readme", "application/vnd.github.raw+json").decode("utf-8", "replace")
    except JobError as e:
        if e.code != "not_found":
            raise
        note = "仓库没有 README，仅依据简介。"
    paras = paragraphs_from_text("# 仓库信息\n\n" + "\n\n".join(facts) + "\n\n" + _strip_md(readme))
    return Fetched(paras, title=d["full_name"], author=owner, site_name="GitHub", published_at=d.get("created_at"),
                   coverage="partial" if note else "full", note=note)


def _strip_md(t: str) -> str:
    """README 常混有徽章与 HTML，只保留可读文字。代码块原样保留。"""
    def clean(x: str) -> str:
        x = re.sub(r"<!--[\s\S]*?-->", "", x)
        x = re.sub(r"<(script|style)[\s\S]*?</\1>", "", x, flags=re.I)
        x = re.sub(r"\[!\[[^\]]*\]\([^)]*\)\]\([^)]*\)|!\[[^\]]*\]\([^)]*\)", "", x)
        x = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", x)
        return re.sub(r"</?[a-zA-Z][^>\n]*>", "", x)
    return "".join(b if b.startswith("```") else clean(b) for b in re.split(r"(```[\s\S]*?```)", t))


ERROR_PAGE = re.compile(
    r"^\W*(?:http\s+)?(?:error\s*)?(?:(?P<gone>404|410|page not found|not found|页面不存在|页面未找到|内容不存在|找不到(?:该|此)?页面)"
    r"|(?P<busy>50[0-4]|service (?:temporarily )?unavailable|bad gateway|gateway time-?out|internal server error|"
    r"something went wrong|(?:an )?(?:unexpected )?error(?: occurred)?|"
    r"(?:(?:scheduled|planned|emergency) )?(?:(?:web)?site |down for |under )maintenance(?: mode| in progress)?|maintenance (?:mode|in progress)|"
    r"(?P<weak>(?:(?:scheduled|planned|system|server|emergency) )*maintenance)|"
    r"(?:系统|网站)(?:正在)?维护(?:中|公告|通知)?|服务不可用|服务器(?:错误|繁忙)|请求失败|页面出错|发生错误|出错了)"
    r"|(?P<limit>429|too many requests|(?:请求|访问)过于频繁)"
    r"|(?P<deny>403|forbidden|access denied|拒绝访问|没有权限))(?!\w)", re.I)
# 页面判断不靠单个词：结合标题结构、对访客说明故障的句子、正文段落量和表单位置。拿不准的标为部分内容。
TITLE_SEP = re.compile(r"\s*[|·•»_–—]+\s*|\s+-\s+")
NOTICE = {
    "gone": re.compile(r"(?:the|this|that)\s+(?:requested\s+)?(?:page|url|link|article|content|file|resource|address)\b.{0,60}?(?:\bnot\b|n['’]t\b|\bno longer\b)"
                       r".{0,20}?(?:found|exist|available)|^(?:page|file|url) not found|^(?:页面|内容|文章|链接|网页)已?(?:不存在|未找到|删除|被删除|找不到|失效)|(?:can(?:not|['’]t)|could(?:n['’]t| not)) find (?:the|that|this) page"
                       r"|(?:您|你|该|此|本|抱歉|对不起|很遗憾)[^。]{0,16}?(?:页面|内容|文章|链接|网页)[^。，]{0,8}?(?:不存在|未找到|已删除|被删除|找不到|失效)"
                       r"|(?:页面|网页)已?(?:不见了?|走丢了?)|(?:从未|从来没有?)存在过", re.I),
    "busy": re.compile(r"(?:try(?:\s+\w+){0,2}\s+again|(?:come|check|be)\s+back)\s+(?:later|soon|shortly|online|in a\b)"
                       r"|back online|please return|for (?:the|any) inconvenience|your request (?:cannot|can['’]t|could not|couldn['’]t) be"
                       r"|(?:an )?(?:unexpected )?error (?:has )?occurred (?:while|when|loading|processing)|(?:please )?refresh (?:the page )?(?:in a|after a|later|shortly)"
                       r"|(?:this|our|the) (?:web ?site|web ?page|site|page|portal|server|service) (?:is|are|will be)\b.{0,40}(?:unavailable|offline|\bdown\b|maintenance)"
                       r"|(?:article|page|content)(?: you (?:requested|are looking for))? (?:cannot|can['’]t|could not|couldn['’]t) be (?:displayed|loaded|shown|served)"
                       r"|\bwe(?:['’]re| are) (?:currently )?(?:down|offline|performing|undergoing|upgrading|updating)\b"
                       r"|稍[后候](?:再|重)|(?:系统|网站|服务|平台|本站|页面)(?:正在|目前|暂时|现在|暂)?(?:进行)?(?:停机)?(?:维护|升级){1,2}(?:中|期间|[，。！]|$)"
                       r"|(?:系统|网站|服务|平台|本站|页面|内容)(?:目前)?暂?时?(?:不可用|无法(?:访问|使用|显示))|(?:暂停|恢复)(?:访问|服务)|(?:敬请|请您?)(?:谅解|见谅)", re.I),
    "limit": re.compile(r"(?:you(?: have|['’]ve)?|your (?:ip|client|account))\b.{0,30}(?:too many requests|rate limit|exceeded)"
                        r"|(?:exceeded|hit) (?:the |your )?rate limit|wait .{0,30}before (?:you )?(?:try|trying) again"
                        r"|(?:请求|访问)(?:次数)?(?:过多|过于频繁)|暂时限制访问", re.I),
    "deny": re.compile(r"(?:not|n['’]t) have (?:permission|access)|permission to (?:access|view) (?:this|the)"
                       r"|access (?:to this \w+ )?(?:is|was|has been) (?:denied|forbidden|blocked)"
                       r"|无权(?:访问|查看)|没有.{0,6}权限|拒绝.{0,6}访问", re.I),
}
LOGIN_TITLE = re.compile(r"^(?:(?:please\s+)?(?:sign|log)[\s-]?in(?:\s+to\b.*)?|login|用户登录|账号登录|请?先?登录)\s*(?:$|[-|–—·_:：])", re.I)
LOGIN_EXACT = re.compile(r"\W*(?:(?:please\s+)?(?:sign|log)[\s-]?in(?:\s+(?:to|with)\b[^:：?？]{0,30})?|login|(?:用户|账号|账户|帐号|会员)?登录|请?先?登录(?:后(?:查看|阅读|继续|访问)|以继续)?)\W*", re.I)
ACCOUNT_WORDS = re.compile(r"\baccounts?\b|password|passkey|sign(?:ing)?[\s-]?(?:in|up)\b|log(?:ging)?[\s-]?in\b|e-?mail|regist"
                           r"|账户|账号|帐号|密码|登录|邮箱|注册|验证码", re.I)
NEEDS_JS = re.compile(r"(?:enable|requires?|without|turn on|activate)\s+javascript|javascript\s+(?:is\s+)?(?:disabled|required|enabled)"
                      r"|(?:启用|开启|打开)\s*javascript", re.I)
NEEDS_COOKIES = re.compile(r"(?:please\s+)?(?:enable|turn on|allow|accept)\s+cookies?\b|cookies?\s+(?:are|is)\s+(?:disabled|required|blocked)"
                           r"|(?:set to )?block\s+cookies?|(?:启用|开启|允许)\s*cookies?", re.I)
VERIFY_TITLE = re.compile(r"^\W*(?:just a moment|checking your browser(?:\b.*)?|attention required|human verification|"
                          r"security (?:check|verification)|bot (?:check|verification)|captcha|安全验证|人机验证|行为验证|访问验证)\W*$", re.I)
VERIFY_NOTICE = re.compile(r"(?:checking|verifying) your browser|verify (?:that )?you(?:['’]re| are) (?:a human|human|not a (?:robot|bot))"
                           r"|your browser will redirect|complete (?:the )?(?:security |captcha )?(?:check|verification) to (?:continue|access|proceed)"
                           r"|(?:完成|通过).{0,6}验证.{0,6}(?:继续|访问)|(?:拖动|滑动|点击).{0,8}(?:完成)?验证|无法通过验证", re.I)


def _width(s: str) -> int:
    """按阅读量估长度，一个汉字算两个字符。"""
    return len(s) + len(re.findall(r"[\u3400-\u9fff]", s))


def _segments(title: str, site: str | None) -> tuple[list[str], list[str]]:
    """按分隔符切开标题，同时返回看起来不像站点名的那些段。"""
    segs = [x for x in TITLE_SEP.split(title.strip()) if x]
    long = [x for x in segs if x.casefold() != (site or "").casefold() and (len(x.split()) > 4 or _width(x) > 30)]
    return segs, long


def _prose(paras: list[dict]) -> list[str]:
    return [p["text"] for p in paras if p.get("kind") != "heading" and _width(p["text"]) >= 70]


def _title_error(title: str, site: str | None) -> tuple[str, bool, bool, bool] | None:
    """返回（类别，整段就是故障词且其余只是站点名，是否单独的 maintenance，是否在标题开头）。"""
    segs, long = _segments(title, site)
    hit, others = None, []
    for i, seg in enumerate(segs):
        if not (m := ERROR_PAGE.match(seg)):
            others.append(seg)
            continue
        kind = next(k for k in NOTICE if m[k])
        rest, last = seg[m.end():], m
        while more := ERROR_PAGE.match(rest):  # “404 Not Found”
            rest, last = rest[more.end():], more
        found = (kind, not re.search(r"\w", rest), bool(last["weak"]), i == 0)
        # 有整段匹配时以它为准
        if not hit or (found[1] and not hit[1]):
            hit = found
    if not hit:
        return None
    return hit[0], hit[1] and not any(x in long for x in others), hit[2], hit[3]


def _error_verdict(titles: list[str], paras: list[dict], site: str | None) -> tuple[str | None, bool]:
    """返回（应拒绝的类别，是否拿不准）。"""
    body = "\n".join(p["text"] for p in paras)
    body_paras = [p["text"] for p in paras if p.get("kind") != "heading"]
    size, prose = sum(len(p["text"]) for p in paras), len(_prose(paras))
    body_w = sum(_width(x) for x in body_paras)
    clean_paras = [x for x in body_paras if not any(r.search(x) for r in NOTICE.values())]
    clean_w = sum(_width(x) for x in clean_paras)
    sentences = {x.strip() for x in re.split(r"(?<=[.!?])\s+|(?<=[。！？])\s*|\n", "\n".join([*titles[1:], body])) if x.strip()}
    said = {k: sum(bool(r.search(x)) for x in sentences) for k, r in NOTICE.items()}
    doubt, signalled = False, False
    for title in titles:
        if not (found := _title_error(title, site)):
            continue
        signalled = True
        kind, exact, weak, leading = found
        if exact and weak:  # 单独的 maintenance 也是常见的文档小标题
            reject = said[kind] or len(body) < 200
            doubt |= prose < 2
        elif exact:
            reject = leading or said[kind] or not prose
            doubt = True
        else:  # 标题只是带着这些词，要有对访客说的故障语句才算错误页
            reject = said[kind] and prose < 3
            doubt |= bool(said[kind]) or (prose < 2 and size < 300)
        if reject:
            return kind, False
    if signalled or size >= 600:
        return None, doubt
    # 标题看不出问题时，要有两句不同的故障语句，且没有独立于故障提示的正文段落
    total = sum(said.values())
    headline = any(r.search(t) for t in titles for r in NOTICE.values())
    if total >= 2 and (headline or body_w < 300) and (not clean_paras or clean_w < 60):
        return max(said, key=said.get), False
    return None, total > 0


def _reject_shell(titles: list[str | None], paras: list[dict], site: str | None = None) -> bool:
    """有些站点用 200 返回错误页、验证页或脚本占位页，篇幅很短时识别出来，不当作正文。返回是否拿不准。"""
    clean_titles = [t.strip() for t in titles if t and t.strip()]
    body_paras = [p["text"] for p in paras if p.get("kind") != "heading"]
    size, body_w = sum(len(p["text"]) for p in paras), sum(_width(x) for x in body_paras)
    doubt = False
    if size < 1500:
        kind, doubt = _error_verdict(clean_titles, paras, site)
        if kind == "gone":
            raise JobError("not_found", "页面不存在或已删除。链接已保留，可以补充正文。")
        if kind == "busy":
            raise JobError("network_error", "来源返回的是出错或维护页面，稍后会重试。", retryable=True)
        if kind == "limit":
            raise JobError("rate_limited", "来源限制了访问频率，稍后会重试。", retryable=True)
        if kind:
            raise JobError("forbidden", "来源拒绝访问，暂时读不到正文。可以补充正文。")
    if size < 600 and any(NEEDS_JS.search(p["text"]) for p in paras[:3]):
        raise JobError("empty_content", "页面依赖脚本显示内容，服务器读不到正文。可以补充正文。")
    if body_w < 400:
        # 浏览器验证/人机挑战中间页，无独立正文时拒绝
        v_title = any(VERIFY_TITLE.match(seg) for t in clean_titles for seg in _segments(t, site)[0])
        v_sents = {x.strip() for x in re.split(r"(?<=[.!?])\s+|(?<=[。！？])\s*|\n",
                                               "\n".join([*clean_titles[1:], *(p["text"] for p in paras)])) if x.strip()}
        v_hits = sum(bool(VERIFY_NOTICE.search(x)) for x in v_sents)
        v_clean_w = sum(_width(x) for x in body_paras if not VERIFY_NOTICE.search(x))
        if v_clean_w < 60 and ((v_title and v_hits >= 1) or v_hits >= 2):
            raise JobError("verification_required", "网站要求验证，服务器读不到正文。可以补充正文。")
        doubt |= v_hits >= 1
        # 浏览器 Cookie 门槛页，与脚本依赖页同属客户端环境限制
        c_title = any(NEEDS_COOKIES.search(t) and _width(t) <= 50 and not re.search(r"\bhow to\b|如何|怎么", t, re.I)
                      for t in clean_titles)
        c_hits = sum(bool(NEEDS_COOKIES.search(x)) for x in body_paras)
        c_clean_w = sum(_width(x) for x in body_paras if not NEEDS_COOKIES.search(x))
        if c_clean_w < 60 and ((c_title and c_hits >= 1) or c_hits >= 2):
            raise JobError("empty_content", "页面需要浏览器启用 Cookie，服务器读不到正文。可以补充正文。")
        doubt |= c_title and c_hits >= 1
    return doubt


CHROME_TAGS = frozenset({"header", "nav", "aside", "footer", "dialog", "template"})
CHROME_ROLES = frozenset({"dialog", "alertdialog", "banner", "navigation", "complementary", "contentinfo"})
CHROME_TOKENS = re.compile(
    r"(?:^|[_-])(?:modal|dialog|pop-?up|popover|drawer|overlay|lightbox|side-?bar|side-?nav|top-?bar|nav-?bar|"
    r"masthead|site-?header|page-?header|site-?footer|page-?footer)(?:$|[_-])", re.I)
WRAPPER_PREFIX = re.compile(r"^(?:has|with|no|without|show|hide|fixed|sticky)[_-]", re.I)
HIDDEN_STYLE = re.compile(r"(?:display\s*:\s*none|visibility\s*:\s*hidden)", re.I)
SKIP_TEXT_TAGS = frozenset({"script", "style", "noscript", "template", "svg"})


def _is_chrome_node(el) -> bool:
    """判断节点是否属于页头、侧栏、页脚、弹窗或隐藏容器，而非主正文区。"""
    tag = el.tag.lower() if isinstance(el.tag, str) else ""
    if tag in CHROME_TAGS or el.get("hidden") is not None or el.get("popover") is not None:
        return True
    if (el.get("aria-hidden") or "").strip().lower() == "true":
        return True
    if (el.get("role") or "").strip().lower() in CHROME_ROLES:
        return True
    if HIDDEN_STYLE.search(el.get("style") or ""):
        return True
    raw = f"{el.get('id') or ''} {el.get('class') or ''}".split()
    if any(not WRAPPER_PREFIX.match(n) and CHROME_TOKENS.search(n)
           for n in (re.sub(r"([a-z])([A-Z])", r"\1-\2", tok) for tok in raw)):
        return not el.xpath(".//main|.//article")
    return False


def _in_chrome(el) -> bool:
    cur = el
    while cur is not None and isinstance(cur.tag, str) and cur.tag.lower() not in ("body", "html"):
        if _is_chrome_node(cur):
            return True
        cur = cur.getparent()
    return False


def _main_text_widths(tree, login_forms: set) -> tuple[int, int]:
    """返回主内容区（排除页头、侧栏、页脚、弹窗与隐藏容器）总文本宽度，以及其中在登录表单外的文本宽度。"""
    root = tree.find("body")
    if root is None:
        root = tree

    def walk(el, in_form: bool) -> tuple[int, int]:
        total = outside = 0
        if el.text and el.text.strip():
            w = _width(" ".join(el.text.split()))
            total += w
            if not in_form:
                outside += w
        for child in el:
            tag = child.tag.lower() if isinstance(child.tag, str) else ""
            if tag and tag not in SKIP_TEXT_TAGS and not _is_chrome_node(child):
                ct, co = walk(child, in_form or child in login_forms)
                total += ct
                outside += co
            if child.tail and child.tail.strip():
                w = _width(" ".join(child.tail.split()))
                total += w
                if not in_form:
                    outside += w
        return total, outside

    return walk(root, False)


def _login_doubt(tree, titles: list[str], paras: list[dict], site: str | None) -> bool:
    """登录页直接拒绝；带登录表单但无法断定时返回 True。"""
    inputs = [(e, (e.get("type") or "text").lower()) for e in tree.iter("input")]
    password = [e for e, t in inputs if t == "password"]
    # 只填邮箱或手机号的第一步登录。带多行输入框的是留言或联系表单
    identity = password + [
        e for e, t in inputs
        if (t == "email" or (e.get("autocomplete") or "").lower() == "username"
            or (t in ("text", "tel") and re.fullmatch(r"user(?:name)?|e-?mail|account|login|phone|mobile", e.get("name") or "", re.I)))
        and not e.xpath("ancestor::form//textarea")]
    main_pw = [e for e in password if not _in_chrome(e)]
    main = [e for e in identity if not _in_chrome(e)]
    login_forms = {f for e in identity for f in e.xpath("ancestor::form")}
    text = [p["text"] for p in paras if p.get("kind") != "heading"]
    body_w = sum(_width(x) for x in text)
    non_acc_w = sum(_width(x) for x in text if not ACCOUNT_WORDS.search(x))
    account = (body_w - non_acc_w) * 2 > body_w
    size = sum(len(p["text"]) for p in paras)
    article = sum(not ACCOUNT_WORDS.search(x) for x in _prose(paras)) >= 2
    main_area_w, outside_w = _main_text_widths(tree, login_forms)
    independent_w = min(non_acc_w, outside_w)
    body_share = independent_w / main_area_w if main_area_w else 0.0
    independent_body = independent_w >= 100 and body_share >= 0.35
    outer_body_w = min(body_w, outside_w)
    has_body = outer_body_w >= 100 and (outer_body_w / main_area_w >= 0.35 if main_area_w else False)
    exact = prefix = False
    for title in titles:
        segs, long = _segments(title, site)
        exact |= any(LOGIN_EXACT.fullmatch(x) for x in segs) and all(LOGIN_EXACT.fullmatch(x) for x in long)
        prefix |= any(LOGIN_TITLE.match(x) for x in segs)
    reject, doubt = False, False
    if exact and identity and (main or account or not (article or independent_body)):
        reject = True
    elif password and not main_pw and outside_w < 60:
        reject = True
    elif main_pw and body_w < 600:
        reject, doubt = account or not article, True
    elif password and not main_pw and body_w < 600:
        # 密码框只在页头、弹窗或侧栏时，有独立正文且占比足够即可收录；正文也在谈账号密码时保守标为部分
        if independent_body and not prefix:
            pass
        elif independent_body or (has_body and not exact and not prefix):
            doubt = True
        else:
            reject = True
    elif main and account:
        reject, doubt = bool(main_pw) and prefix, bool(main_pw) or size < 1500
    elif exact and account and size < 600:
        doubt = True
    if reject:
        raise JobError("login_required", "页面需要登录，暂时读不到正文。可以补充正文。")
    return doubt


def _web(url: str) -> Fetched:
    import trafilatura
    code, headers, body, final = get(url)
    _status(code, headers)
    ctype = headers.get("content-type", "").split(";")[0].strip().lower()
    if ctype in ("text/plain", "text/markdown"):
        paras = paragraphs_from_text(body.decode("utf-8", "replace"))
        return Fetched(paras, site_name=urlsplit(final).hostname) if paras else _empty()
    if ctype not in ("text/html", "application/xhtml+xml", ""):
        raise JobError("unsupported_content", f"暂不支持这种内容（{ctype or '未知类型'}）。可以补充正文。")
    tree = _tree(body, headers)
    text = " ".join(tree.text_content().split())
    doc = trafilatura.extract(body, url=final, output_format="xml", include_comments=False, include_tables=True,
                              favor_recall=True)
    paras: list[dict] = []
    if doc:
        from lxml import etree
        root = etree.fromstring(doc.encode(), etree.XMLParser(resolve_entities=False, no_network=True, recover=True))
        main = root.find("main") if root is not None else None
        paras = numbered(blocks_from_article(main)) if main is not None else []
    size = sum(len(p["text"]) for p in paras)
    site = _meta(tree, "og:site_name")
    heads = [" ".join(h.split()) for h in
             (tree.findtext(".//title") or "", *(h.text_content() for h in tree.xpath("//h1")[:2])) if h.strip()]
    locked = _login_doubt(tree, heads, paras, site)
    # 正文首段够短时也可能是错误页的大标题
    unsure = _reject_shell([*heads, *(p["text"] for p in paras[:1] if _width(p["text"]) <= 80)], paras, site)
    if size < 60:
        if re.search(r"验证|captcha|are you (a )?human|cloudflare|enable javascript", text[:3000], re.I):
            raise JobError("verification_required", "网站要求验证或脚本渲染，服务器读不到正文。可以补充正文。")
        _empty()
    body_text = "\n".join(p["text"] for p in paras)
    cut = re.search(r"登录后(?:查看|阅读)|阅读全文|展开全文|剩余\s*\d+\s*%|付费(?:阅读|内容)|开通会员|subscribe to (?:continue|read)"
                    r"|sign in to (?:continue|read)", body_text, re.I) and size < 3000
    note = ("页面提示还有未显示的内容，仅取得公开部分。" if cut else
            "页面带有登录框，取得的内容可能不完整，请对照原链接。" if locked else
            "页面很短且像是提示页，取得的内容可能不是正文，请对照原链接。" if unsure else None)
    return Fetched(paras, title=_meta(tree, "og:title") or (tree.findtext(".//title") or "").strip() or None,
                   author=_meta(tree, "author", "article:author"), published_at=_meta(tree, "article:published_time"),
                   site_name=site or urlsplit(final).hostname,
                   coverage="partial" if note else "full", note=note)


def _empty():
    raise JobError("empty_content", "没有取得可读的正文。可以重试或补充正文。")
