"""社媒内容解析：免费直连层（FxTwitter、B站 yt-dlp）与聚合兜底层（TikHub）、短期缓存与原子配额。

所有外发 HTTP 请求经 fetch.get（公网 IP 校验、限体积、限跳转）；子进程调用前执行公网 DNS 预检。
"""
import json
import logging
import re
import tempfile
import threading
import time
from abc import ABC, abstractmethod
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from contextvars import copy_context
from dataclasses import dataclass, field, replace
from datetime import UTC, datetime
from pathlib import Path
from typing import Any
from urllib.parse import urlencode, urlsplit

from lxml import html as lhtml
from pydantic import BaseModel

from . import db, frames, llm, media, proc, quota, reccache, transcribe
from .config import get_settings
from .db import J
from .extract import blocks_from_article, numbered, paragraphs_from_text
from .jobs import JobError, Superseded, operator_only, unbilled_status
from .urls import (
    BILIBILI_HOSTS,
    canonical_key,
    canonicalize,
    extract_bilibili_id,
    extract_douyin_id,
    extract_x_status,
    extract_xhs_note_id,
    extract_xhs_xsec_token,
)

log = logging.getLogger("shiye.social")

SCHEMA_VERSION = 1
BILIBILI_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
BILIBILI_MEDIA_HEADERS = {"Referer": "https://www.bilibili.com/", "User-Agent": BILIBILI_UA}
XHS_MEDIA_HEADERS = {"Referer": "https://www.xiaohongshu.com/", "User-Agent": BILIBILI_UA}
DOUYIN_MEDIA_HEADERS = {"Referer": "https://www.douyin.com/", "User-Agent": BILIBILI_UA}
SITE_NAMES = {
    "xiaohongshu": "小红书",
    "douyin": "抖音",
    "wechat": "公众号",
    "x": "X",
    "bilibili": "B站",
}


@dataclass
class SocialPayload:
    platform: str
    canonical_url: str
    title: str | None = None
    author: str | None = None
    site_name: str | None = None
    published_at: str | None = None
    body_text: str = ""
    subtitles_text: str = ""
    tags: list[str] = field(default_factory=list)
    quoted_text: str | None = None
    image_urls: list[str] = field(default_factory=list)
    audio_url: str | None = None
    video_url: str | None = None
    duration_seconds: int | None = None
    media_headers: dict[str, str] = field(default_factory=dict)
    coverage: str = "full"
    note: str | None = None
    provider: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {
            "platform": self.platform,
            "canonical_url": self.canonical_url,
            "title": self.title,
            "author": self.author,
            "site_name": self.site_name,
            "published_at": self.published_at,
            "body_text": self.body_text,
            "subtitles_text": self.subtitles_text,
            "tags": list(self.tags),
            "quoted_text": self.quoted_text,
            "image_urls": list(self.image_urls),
            "audio_url": self.audio_url,
            "video_url": self.video_url,
            "duration_seconds": self.duration_seconds,
            "media_headers": dict(self.media_headers),
            "coverage": self.coverage,
            "note": self.note,
            "provider": self.provider,
        }

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> "SocialPayload":
        return cls(
            platform=str(data.get("platform") or ""),
            canonical_url=str(data.get("canonical_url") or ""),
            title=data.get("title"),
            author=data.get("author"),
            site_name=data.get("site_name"),
            published_at=data.get("published_at"),
            body_text=str(data.get("body_text") or ""),
            subtitles_text=str(data.get("subtitles_text") or ""),
            tags=[str(t) for t in (data.get("tags") or []) if t],
            quoted_text=data.get("quoted_text"),
            image_urls=[str(u) for u in (data.get("image_urls") or []) if u],
            audio_url=data.get("audio_url"),
            video_url=data.get("video_url"),
            duration_seconds=data.get("duration_seconds"),
            media_headers={str(k): str(v) for k, v in (data.get("media_headers") or {}).items()},
            coverage=str(data.get("coverage") or "full"),
            note=data.get("note"),
            provider=str(data.get("provider") or ""),
        )

    def to_fetched(self, *, final_url: str | None = None):
        from .fetch import Fetched

        sections: list[str] = []
        body = self.body_text.strip()
        subs = self.subtitles_text.strip()
        quote = (self.quoted_text or "").strip()
        is_video = self.platform == "bilibili" or (bool(self.video_url or self.audio_url) and not self.image_urls)

        if self.platform == "wechat":
            if body:
                sections.append(body)
        elif is_video:
            if body:
                sections.append("# 视频简介\n\n" + body)
            if subs:
                sections.append("# 字幕内容\n\n" + _group_subtitle_paragraphs(subs))
        else:
            if body:
                tag_suffix = _format_tags(body, self.tags)
                sections.append("# 帖文正文\n\n" + body + tag_suffix)
            elif self.tags:
                sections.append("# 帖文正文\n\n" + " ".join(f"#{t.lstrip('#')}" for t in self.tags))
            if quote:
                sections.append("# 引用帖文\n\n" + quote)

        coverage = self.coverage
        notes = [self.note] if self.note else []

        if self.platform != "wechat":
            if self.image_urls:
                coverage = "partial"
                notes.append(f"含 {len(self.image_urls)} 张配图，尚未提取图中文字。")
            elif is_video and not subs:
                coverage = "partial"
                if not any("字幕" in n or "转写" in n for n in notes):
                    notes.append("未取得字幕或口播转写，仅保留视频简介。可以补充正文。")

        merged_base = "\n\n".join(sections).strip()
        merged = merged_base
        has_media = bool(self.image_urls or self.video_url or self.audio_url)
        if not merged and self.title and has_media:
            merged = self.title.strip()
            coverage = "partial"
        if not merged and not has_media:
            raise JobError("empty_content", "没有取得可读的社媒正文。可以重试或补充正文。")

        paras = paragraphs_from_text(merged) if merged else []
        if not paras and not has_media:
            raise JobError("empty_content", "没有取得可读的社媒正文。可以重试或补充正文。")

        note_text = " ".join(dict.fromkeys(n.strip() for n in notes if n and n.strip())) or None
        resolved_title = (self.title or "").strip() or _derive_social_title(body, self.author)
        return Fetched(
            paragraphs=paras,
            title=resolved_title,
            author=self.author,
            site_name=self.site_name or SITE_NAMES.get(self.platform),
            published_at=self.published_at,
            coverage=coverage,
            note=note_text,
            final_url=final_url or self.canonical_url,
            resolved_kind=self.platform,
            provider=self.provider or None,
            media_images=list(self.image_urls),
            # 抖音的 audio_url 是配乐（music.play_url），不是口播；有视频时以视频里的声音为准
            media_audio=self.video_url if self.platform == "douyin" and self.video_url else self.audio_url or self.video_url,
            media_video=self.video_url,
            media_duration_seconds=self.duration_seconds,
            media_headers=dict(self.media_headers),
            has_subtitles=bool(subs),
            base_markdown=merged_base,
            base_note=self.note,
        )


def _derive_social_title(body: str, author: str | None = None) -> str | None:
    """无显式标题的社媒帖文（如 X / 抖音）从正文首句推导自然标题，避免退化为“帖文正文”。"""
    if not body:
        return None
    cleaned = re.sub(r"https?://\S+", "", body).replace("\r\n", "\n")
    candidates = [ln.strip() for ln in cleaned.splitlines() if ln.strip()]
    if not candidates:
        return None
    # 优先选第一行非纯标签的正文行
    line = next((ln for ln in candidates if not re.fullmatch(r"(?:#\S+\s*)+", ln)), candidates[0])
    line = re.sub(r"\s+", " ", line).strip()
    if not line:
        return None
    if len(line) <= 60:
        return line
    # 超过 60 字时优先在自然句末截断
    m = re.match(r"^(.{12,58}?[。！？!?])", line)
    if m:
        return m.group(1)
    return line[:59].rstrip() + "…"


def _format_tags(body: str, tags: list[str]) -> str:
    missing = [f"#{t.lstrip('#')}" for t in tags if t.strip() and t.lstrip("#") not in body]
    return ("\n\n" + " ".join(missing)) if missing else ""


def _group_subtitle_paragraphs(text: str, max_chars: int = 240) -> str:
    """将逐行字幕合并为自然可读的段落，避免每句一行或一整坨无换行。"""
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    if not lines:
        return ""
    paras: list[str] = []
    buf: list[str] = []
    cur = 0
    for ln in lines:
        sep = "" if (buf and _is_cjk(buf[-1][-1]) and _is_cjk(ln[0])) else (" " if buf else "")
        if cur and cur + len(sep) + len(ln) > max_chars:
            paras.append("".join(buf))
            buf, cur = [ln], len(ln)
        else:
            if sep:
                buf.append(sep)
                cur += len(sep)
            buf.append(ln)
            cur += len(ln)
    if buf:
        paras.append("".join(buf))
    return "\n\n".join(paras)


def _is_cjk(ch: str) -> bool:
    return "\u3400" <= ch <= "\u9fff"


def _ts_to_iso(val: Any) -> str | None:
    if val is None or val == "":
        return None
    if isinstance(val, (int, float)):
        ts = float(val)
        if ts > 1e12:  # 毫秒时间戳
            ts /= 1000.0
        if ts <= 0:
            return None
        return datetime.fromtimestamp(ts, UTC).isoformat()
    if isinstance(val, str):
        s = val.strip()
        if s.isdigit():
            return _ts_to_iso(int(s))
        if re.fullmatch(r"\d{8}", s):
            return datetime.strptime(s, "%Y%m%d").replace(tzinfo=UTC).isoformat()
        try:
            d = datetime.fromisoformat(s.replace("Z", "+00:00"))
            return (d if d.tzinfo else d.replace(tzinfo=UTC)).astimezone(UTC).isoformat()
        except ValueError:
            pass
        for fmt in ("%a %b %d %H:%M:%S %z %Y", "%Y-%m-%d %H:%M:%S"):
            try:
                d = datetime.strptime(s, fmt)
                return (d if d.tzinfo else d.replace(tzinfo=UTC)).astimezone(UTC).isoformat()
            except ValueError:
                continue
    return None


def _html_to_markdown_text(markup: str) -> str:
    if not markup or not markup.strip():
        return ""
    try:
        parser = lhtml.HTMLParser(huge_tree=False, no_network=True)
        root = lhtml.fromstring(markup, parser=parser)
    except Exception:
        return re.sub(r"<[^>]+>", " ", markup).strip()
    paras = numbered(blocks_from_article(root))
    lines = []
    for p in paras:
        if p["kind"] == "heading":
            lines.append(f"## {p['text']}")
        elif p["kind"] == "quote":
            lines.append(f"> {p['text']}")
        elif p["kind"] == "code":
            lines.append(f"```\n{p['text']}\n```")
        else:
            lines.append(p["text"])
    return "\n\n".join(lines)


# 运营者账户或配置的问题，多用户模式下对用户统一这样说
_DOWN = "这个平台的解析暂时不可用，已保存链接，可以稍后重试或补充正文。"


# ---------- 缓存、原子配额与审计 ----------
def provider_status() -> tuple[bool, str | None, str]:
    s = get_settings()
    p = (s.social_provider or "none").strip().lower()
    if p == "none":
        return False, "未配置社媒聚合解析服务。", "none"
    if p == "tikhub":
        if not s.tikhub_api_key or not s.tikhub_api_key.get_secret_value().strip():
            return False, "TikHub 缺少 API 密钥（SHIYE_TIKHUB_API_KEY）。", "tikhub"
        if not s.tikhub_base_url.strip():
            return False, "TikHub 缺少服务地址（SHIYE_TIKHUB_BASE_URL）。", "tikhub"
        return True, None, "tikhub"
    return False, f"社媒解析提供方配置无效（{p}）。", p


def provider_available() -> bool:
    return provider_status()[0]


def cache_get(provider: str, platform: str, key: str) -> SocialPayload | None:
    try:
        with db.tx() as conn:
            row = conn.execute(
                """SELECT payload FROM social_fetch_cache
                   WHERE provider = %s AND platform = %s AND canonical_key = %s AND expires_at > now()""",
                (provider, platform, key),
            ).fetchone()
    except Exception:
        return None
    if not row:
        return None
    try:
        return SocialPayload.from_dict(row["payload"])
    except Exception:
        return None


def cache_put(provider: str, platform: str, key: str, payload: SocialPayload) -> None:
    ttl = max(1, int(get_settings().social_cache_ttl_hours))
    try:
        with db.tx() as conn:
            conn.execute(
                """INSERT INTO social_fetch_cache (provider, platform, canonical_key, payload, schema_version, fetched_at, expires_at)
                   VALUES (%s, %s, %s, %s, %s, now(), now() + make_interval(hours => %s))
                   ON CONFLICT (provider, platform, canonical_key) DO UPDATE SET
                     payload = excluded.payload, schema_version = excluded.schema_version,
                     fetched_at = excluded.fetched_at, expires_at = excluded.expires_at""",
                (provider, platform, key, J(payload.to_dict()), SCHEMA_VERSION, ttl),
            )
    except Exception as e:
        log.warning("social cache write skipped type=%s", type(e).__name__)


def reserve_quota(provider: str, max_calls: int) -> bool:
    """按 UTC 日历日原子预留 1 次付费调用配额，避免多 worker 并发超限。"""
    if max_calls <= 0:
        return False
    with db.tx() as conn:
        row = conn.execute(
            """INSERT INTO external_fetch_quota (provider, quota_date, used_calls)
               VALUES (%s, (now() AT TIME ZONE 'UTC')::date, 1)
               ON CONFLICT (provider, quota_date)
               DO UPDATE SET used_calls = external_fetch_quota.used_calls + 1
               WHERE external_fetch_quota.used_calls < %s
               RETURNING used_calls""",
            (provider, max_calls),
        ).fetchone()
    return row is not None


def record_usage(*, job_id=None, item_id=None, provider: str, platform: str, endpoint: str,
                 cache_hit: bool = False, ok: bool = False, error_code: str | None = None,
                 latency_ms: int | None = None) -> None:
    try:
        with db.tx() as conn:
            conn.execute(
                """INSERT INTO external_fetch_usage
                     (job_id, item_id, provider, platform, endpoint, cache_hit, ok, error_code, latency_ms)
                   VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s)""",
                (job_id, item_id, provider, platform, endpoint, cache_hit, ok, error_code, latency_ms),
            )
    except Exception as e:
        log.warning("social usage audit skipped type=%s", type(e).__name__)


# ---------- Layer 1：免费直连适配器 ----------
def fetch_x_fxtwitter(url: str, *, job_id=None, item_id=None,
                      cancelled: threading.Event | None = None) -> SocialPayload:
    from . import fetch

    st = extract_x_status(url)
    if not st:
        raise JobError("unsupported_content", "只能读取单条公开帖文。可以补充正文。")
    user, tweet_id = st
    s = get_settings()
    endpoint = f"/{user}/status/{tweet_id}"
    req_url = s.social_fxtwitter_base_url.rstrip("/") + endpoint
    t0 = time.monotonic()
    err_code: str | None = None
    try:
        code, headers, body, _ = fetch.get_with_options(
            req_url,
            headers={"Accept": "application/json"},
            timeout=s.social_timeout_seconds,
            cancelled=cancelled,
        )
        if code == 404:
            raise JobError("not_found", "这条帖文不存在或已删除。可以补充正文。")
        if code in (401, 403):
            raise JobError("login_required", "这条帖文受限或需要登录。可以补充正文。")
        if code == 429:
            wait = headers.get("retry-after", "")
            raise JobError("rate_limited", "X 接口访问过于频繁，稍后会重试。", retryable=True,
                           retry_after=min(int(wait), 3600) if wait.isdigit() else None)
        if code >= 500:
            raise JobError("network_error", "X 解析服务暂时出错，稍后会重试。", retryable=True)
        if code >= 400:
            raise JobError("forbidden", "X 拒绝访问该帖文。可以补充正文。")
        try:
            d = json.loads(body)
        except ValueError:
            raise JobError("provider_schema_changed", "FxTwitter 返回内容无法解析。") from None
        if not isinstance(d, dict) or not isinstance(d.get("tweet"), dict):
            raise JobError("provider_schema_changed", "FxTwitter 返回格式不符合预期。")
        tw = d["tweet"]
        author_obj = tw.get("author") if isinstance(tw.get("author"), dict) else {}
        author_name = (author_obj.get("name") or "").strip()
        screen_name = (author_obj.get("screen_name") or "").strip()
        author = f"{author_name} (@{screen_name})" if author_name and screen_name else (author_name or screen_name or None)

        text_parts: list[str] = []
        title: str | None = None
        article = tw.get("article")
        if isinstance(article, dict):
            if article.get("title"):
                title = str(article["title"]).strip()
            blocks = ((article.get("content") or {}).get("blocks")
                      if isinstance(article.get("content"), dict) else None)
            if isinstance(blocks, list):
                art_lines = [str(b.get("text") or "").strip() for b in blocks if isinstance(b, dict) and str(b.get("text") or "").strip()]
                if art_lines:
                    text_parts.append("\n\n".join(art_lines))
            elif article.get("preview_text"):
                text_parts.append(str(article["preview_text"]).strip())
        main_text = str(tw.get("text") or "").strip()
        if main_text and main_text not in "\n".join(text_parts):
            text_parts.insert(0, main_text)

        quoted_text: str | None = None
        if isinstance(tw.get("quote"), dict):
            q = tw["quote"]
            qa = q.get("author") if isinstance(q.get("author"), dict) else {}
            q_who = qa.get("name") or qa.get("screen_name") or ""
            q_body = str(q.get("text") or "").strip()
            if q_body:
                quoted_text = f"{q_who}：{q_body}" if q_who else q_body

        media = tw.get("media") if isinstance(tw.get("media"), dict) else {}
        image_urls = [
            str(p["url"]) for p in (media.get("photos") or [])
            if isinstance(p, dict) and isinstance(p.get("url"), str) and p["url"].startswith(("http://", "https://"))
        ]
        video_url = None
        duration = None
        videos = media.get("videos") or []
        if isinstance(videos, list) and videos and isinstance(videos[0], dict):
            v0 = videos[0]
            if isinstance(v0.get("url"), str) and v0["url"].startswith(("http://", "https://")):
                video_url = v0["url"]
            if isinstance(v0.get("duration"), (int, float)):
                duration = int(v0["duration"])

        body_text = "\n\n".join(p for p in text_parts if p).strip()
        if not body_text and not quoted_text and not image_urls and not video_url:
            raise JobError("empty_content", "帖文没有可读正文。可以补充正文。")

        return SocialPayload(
            platform="x",
            canonical_url=canonicalize(url),
            title=title,
            author=author,
            site_name="X",
            published_at=_ts_to_iso(tw.get("created_timestamp") or tw.get("created_at")),
            body_text=body_text,
            quoted_text=quoted_text,
            image_urls=image_urls,
            video_url=video_url,
            duration_seconds=duration,
            coverage="full",
            provider="fxtwitter",
        )
    except JobError as e:
        err_code = e.code
        raise
    finally:
        record_usage(
            job_id=job_id, item_id=item_id, provider="fxtwitter", platform="x", endpoint=endpoint,
            cache_hit=False, ok=err_code is None, error_code=err_code,
            latency_ms=int((time.monotonic() - t0) * 1000),
        )


def parse_subtitle_bytes(raw: bytes, ext_hint: str = "") -> str:
    """解析 B站 BCC JSON、json3、SRT、WebVTT 字幕为纯文本行。"""
    text = raw.decode("utf-8", "replace").strip()
    if not text:
        return ""
    hint = ext_hint.lower()
    if hint in ("json", "bcc", "json3") or text.startswith("{"):
        try:
            d = json.loads(text)
            if isinstance(d, dict):
                # B站 BCC 格式：{"body": [{"from": 0.1, "to": 1.2, "content": "..."}]}
                if isinstance(d.get("body"), list):
                    lines = [str(x.get("content") or "").strip() for x in d["body"]
                             if isinstance(x, dict) and str(x.get("content") or "").strip()]
                    return "\n".join(lines)
                # YouTube/yt-dlp json3 格式：{"events": [{"segs": [{"utf8": "..."}]}]}
                if isinstance(d.get("events"), list):
                    lines = []
                    for ev in d["events"]:
                        if isinstance(ev, dict) and isinstance(ev.get("segs"), list):
                            seg = "".join(str(sg.get("utf8") or "") for sg in ev["segs"] if isinstance(sg, dict)).strip()
                            if seg and seg != "\n":
                                lines.append(seg)
                    return "\n".join(lines)
        except ValueError:
            pass
    # SRT / VTT 清洗
    cleaned: list[str] = []
    for ln in text.splitlines():
        s = ln.strip()
        if not s or s.upper().startswith(("WEBVTT", "NOTE", "KIND:", "LANGUAGE:")):
            continue
        if s.isdigit() or "-->" in s:
            continue
        s = re.sub(r"<[^>]+>", "", s).strip()
        if s and (not cleaned or cleaned[-1] != s):
            cleaned.append(s)
    return "\n".join(cleaned)


def _pick_subtitle_track(info: dict) -> tuple[str, str] | None:
    """从 yt-dlp JSON 中挑选最优中文/英文字幕 URL 与格式后缀。"""
    preferred_langs = ("zh-cn", "zh-hans", "zh", "ai-zh", "zh-hant", "zh-tw", "en", "en-us")
    preferred_exts = ("json", "bcc", "json3", "srt", "vtt")
    for source_key in ("subtitles", "automatic_captions"):
        tracks = info.get(source_key)
        if not isinstance(tracks, dict):
            continue
        lower_map = {k.lower(): (k, v) for k, v in tracks.items() if isinstance(v, list)}
        ordered_keys = [k for k in preferred_langs if k in lower_map]
        ordered_keys += [k for k in lower_map if k not in ordered_keys and (k.startswith("zh") or k.startswith("ai-zh"))]
        for lk in ordered_keys:
            _, items = lower_map[lk]
            by_ext = {str(it.get("ext") or "").lower(): it for it in items if isinstance(it, dict) and it.get("url")}
            for ext in preferred_exts:
                if ext in by_ext:
                    url = str(by_ext[ext]["url"])
                    if url.startswith(("http://", "https://")):
                        return url, ext
            for it in items:
                if isinstance(it, dict) and isinstance(it.get("url"), str) and it["url"].startswith(("http://", "https://")):
                    return it["url"], str(it.get("ext") or "")
    return None


def _pick_audio_url(info: dict) -> str | None:
    formats = info.get("formats")
    if not isinstance(formats, list):
        return None
    audios = [
        f for f in formats
        if isinstance(f, dict) and f.get("acodec") not in (None, "none")
        and f.get("vcodec") in (None, "none")
        and isinstance(f.get("url"), str) and f["url"].startswith(("http://", "https://"))
    ]
    if not audios:
        return None
    audios.sort(key=lambda f: float(f.get("abr") or f.get("tbr") or 0))
    return str(audios[0]["url"])


def _pick_video_url(info: dict) -> str | None:
    """抽帧用的视频流：清晰度够认字即可，优先 360p 以上中最小的 H.264。"""
    formats = info.get("formats")
    videos = [
        f for f in formats if isinstance(f, dict) and f.get("vcodec") not in (None, "none")
        and str(f.get("protocol") or "https") in ("http", "https")
        and isinstance(f.get("url"), str) and f["url"].startswith(("http://", "https://"))
    ] if isinstance(formats, list) else []
    if not videos:
        return None
    videos.sort(key=lambda f: (float(f.get("height") or 0) < 360, not str(f.get("vcodec")).startswith("avc"),
                               float(f.get("height") or 0), float(f.get("tbr") or 0)))
    return str(videos[0]["url"])


def fetch_bilibili_ytdlp(url: str, *, job_id=None, item_id=None,
                         cancelled: threading.Event | None = None) -> SocialPayload:
    from . import fetch

    host = (urlsplit(url).hostname or "").lower()
    if host not in BILIBILI_HOSTS or host == "b23.tv":
        raise JobError("unsupported_content", "这个 B站链接无法直接解析。可以补充正文。")
    fetch.check_url(url)
    fetch.ensure_public_dns(url)

    s = get_settings()
    t0 = time.monotonic()
    err_code: str | None = None
    try:
        try:
            code, out, err = proc.run(
                [
                    s.social_ytdlp_bin, "--dump-single-json", "--skip-download",
                    "--no-cache-dir", "--no-warnings", "--no-playlist", "--socket-timeout", "15", url,
                ],
                timeout=s.social_timeout_seconds,
                proxy=True,
                cancelled=cancelled,
            )
        except proc.ProcMissing:
            raise JobError("provider_unavailable", operator_only("服务器未安装 yt-dlp，暂时无法免费解析 B站。", _DOWN)) from None
        except proc.ProcTimeout:
            raise JobError("timeout", "B站页面解析超时。", retryable=True) from None
        except proc.ProcCancelled:
            raise Superseded from None

        if code != 0 or not out.strip():
            low = (err or "").lower()
            if "412" in low or "precondition" in low or "risk" in low:
                raise JobError("forbidden", "B站触发风控限制（412），暂时无法免费读取。")
            if "404" in low or "not found" in low or "does not exist" in low or "removed" in low:
                raise JobError("not_found", "B站视频不存在或已删除。")
            if "login" in low or "cookies" in low or "vip" in low or "sign in" in low:
                raise JobError("subtitle_login_required", "B站该内容或字幕需要登录。")
            raise JobError("network_error", "B站免费解析失败。", retryable=True)

        try:
            info = json.loads(out)
        except ValueError:
            raise JobError("provider_schema_changed", "yt-dlp 返回的元数据无法解析。") from None
        if not isinstance(info, dict):
            raise JobError("provider_schema_changed", "yt-dlp 返回格式不符合预期。")

        title = str(info.get("title") or "").strip() or None
        author = str(info.get("uploader") or info.get("channel") or "").strip() or None
        desc = str(info.get("description") or "").strip()
        duration = int(info["duration"]) if isinstance(info.get("duration"), (int, float)) else None
        published_at = _ts_to_iso(info.get("timestamp") or info.get("upload_date"))

        subtitles_text = ""
        sub_note: str | None = None
        if track := _pick_subtitle_track(info):
            sub_url, ext = track
            try:
                sc, sh, sb, _ = fetch.get_with_options(sub_url, headers=BILIBILI_MEDIA_HEADERS, cancelled=cancelled)
                if sc < 400 and sb:
                    subtitles_text = parse_subtitle_bytes(sb, ext)
                elif sc in (401, 403):
                    sub_note = "B站字幕需要登录，仅保留视频简介。"
            except JobError:
                sub_note = "B站字幕下载失败，仅保留视频简介。"

        if not title and not desc and not subtitles_text:
            raise JobError("empty_content", "未能取得 B站视频标题或内容。可以补充正文。")

        coverage = "full" if subtitles_text else "partial"
        note = None if subtitles_text else (sub_note or "未取得字幕（可能需要登录或视频无字幕），仅保留视频简介。可以补充正文。")
        return SocialPayload(
            platform="bilibili",
            canonical_url=canonicalize(url),
            title=title,
            author=author,
            site_name="B站",
            published_at=published_at,
            body_text=desc,
            subtitles_text=subtitles_text,
            audio_url=_pick_audio_url(info),
            video_url=_pick_video_url(info),
            duration_seconds=duration,
            media_headers=dict(BILIBILI_MEDIA_HEADERS),
            coverage=coverage,
            note=note,
            provider="ytdlp",
        )
    except JobError as e:
        err_code = e.code
        raise
    finally:
        record_usage(
            job_id=job_id, item_id=item_id, provider="ytdlp", platform="bilibili", endpoint="yt-dlp",
            cache_hit=False, ok=err_code is None, error_code=err_code,
            latency_ms=int((time.monotonic() - t0) * 1000),
        )


# ---------- Layer 2：聚合兜底 Provider 抽象与 TikHub 实现 ----------
class SocialProvider(ABC):
    name: str

    @abstractmethod
    def fetch(self, platform: str, url: str, *, job_id=None, item_id=None,
              cancelled: threading.Event | None = None) -> SocialPayload:
        raise NotImplementedError


def _first_dict(obj: Any, *paths: tuple[str | int, ...]) -> dict | None:
    for path in paths:
        cur = obj
        for step in path:
            if isinstance(step, int):
                cur = cur[step] if isinstance(cur, list) and len(cur) > step else None
            else:
                cur = cur.get(step) if isinstance(cur, dict) else None
            if cur is None:
                break
        if isinstance(cur, dict):
            return cur
    return None


def _first_str(d: dict, *keys: str) -> str | None:
    for k in keys:
        v = d.get(k)
        if isinstance(v, str) and v.strip():
            return v.strip()
    return None


class TikHubProvider(SocialProvider):
    name = "tikhub"

    def fetch(self, platform: str, url: str, *, job_id=None, item_id=None,
              cancelled: threading.Event | None = None) -> SocialPayload:
        ok, why, _ = provider_status()
        if not ok:
            raise JobError("provider_unavailable", operator_only(why or "未配置 TikHub 社媒解析服务。", _DOWN))

        _, key = canonical_key(url)
        method, endpoint, params = self._build_request(platform, url)

        if cached := cache_get(self.name, platform, key):
            record_usage(
                job_id=job_id, item_id=item_id, provider=self.name, platform=platform, endpoint=endpoint,
                cache_hit=True, ok=True, error_code=None, latency_ms=0,
            )
            return cached

        s = get_settings()
        price = quota.price("social_price_per_call") if db.multi() else 0.0
        entry = None  # 当前这次请求的账目
        try:
            if db.multi():  # 按等级次数和全站费用
                entry = quota.charge("social", self.name, price)
            elif not reserve_quota(self.name, s.social_max_calls_per_day):
                raise JobError("provider_budget_exceeded", "今天的社媒解析调用次数已达上限，可以明天重试或补充正文。")
        except JobError as e:
            record_usage(
                job_id=job_id, item_id=item_id, provider=self.name, platform=platform, endpoint=endpoint,
                cache_hit=False, ok=False, error_code=e.code, latency_ms=0,
            )
            raise

        t0 = time.monotonic()
        err_code: str | None = None
        try:
            data = self._request_json(method, endpoint, params, cancelled=cancelled, entry=entry)
            if (
                platform == "xiaohongshu"
                and endpoint == "/api/v1/xiaohongshu/web_v3/fetch_note_detail"
                and (data.get("success") is False or data.get("code") == 300031)
                and params.get("note_id")
            ):
                # xsec_token 过期时自动回退到免 token 的 app_v2/get_note_detail
                endpoint = "/api/v1/xiaohongshu/app_v2/get_note_detail"
                if db.multi():  # 第二次请求同样付费，只记费用不多算次数
                    entry = quota.charge("social_extra", self.name, price)
                data = self._request_json("GET", endpoint, {"note_id": params["note_id"]}, cancelled=cancelled, entry=entry)
            payload = self._parse(platform, url, data, cancelled=cancelled)
            cache_put(self.name, platform, key, payload)
            return payload
        except JobError as e:
            err_code = e.code
            raise
        finally:
            record_usage(
                job_id=job_id, item_id=item_id, provider=self.name, platform=platform, endpoint=endpoint,
                cache_hit=False, ok=err_code is None, error_code=err_code,
                latency_ms=int((time.monotonic() - t0) * 1000),
            )

    def _build_request(self, platform: str, url: str) -> tuple[str, str, dict[str, Any]]:
        if platform == "xiaohongshu":
            nid = extract_xhs_note_id(url)
            if not nid:
                raise JobError("unsupported_content", "未能从小红书链接中识别笔记 ID。可以补充正文。")
            if token := extract_xhs_xsec_token(url):
                return "GET", "/api/v1/xiaohongshu/web_v3/fetch_note_detail", {"note_id": nid, "xsec_token": token}
            return "GET", "/api/v1/xiaohongshu/app_v2/get_note_detail", {"note_id": nid}
        if platform == "douyin":
            dy = extract_douyin_id(url)
            if not dy:
                raise JobError("unsupported_content", "未能从抖音链接中识别作品 ID。可以补充正文。")
            return "GET", "/api/v1/douyin/app/v3/fetch_one_video", {"aweme_id": dy[1]}
        if platform == "wechat":
            return "POST", "/api/v1/wechat_mp/v2/fetch_article_detail", {"url": url, "raw": False}
        if platform == "x":
            st = extract_x_status(url)
            if not st:
                raise JobError("unsupported_content", "只能读取单条公开帖文。可以补充正文。")
            return "GET", "/api/v1/twitter/web/fetch_tweet_detail", {"tweet_id": st[1]}
        if platform == "bilibili":
            bili = extract_bilibili_id(url)
            if not bili or bili[0] != "video":
                raise JobError("unsupported_content", "暂仅支持解析 B站视频链接。可以补充正文。")
            if bili[1].startswith("BV"):
                return "GET", "/api/v1/bilibili/web/fetch_one_video", {"bv_id": bili[1]}
            return "GET", "/api/v1/bilibili/web/fetch_video_detail", {"aid": bili[1][2:]}
        raise JobError("unsupported_content", f"暂不支持通过 TikHub 解析平台：{platform}。")

    def _request_json(self, method: str, endpoint: str, params: dict[str, Any], *,
                      cancelled: threading.Event | None = None, entry: int | None = None) -> dict[str, Any]:
        from . import fetch

        s = get_settings()
        req_url = s.tikhub_base_url.rstrip("/") + endpoint
        headers = {
            "Authorization": f"Bearer {s.tikhub_api_key.get_secret_value()}",
            "Accept": "application/json",
        }
        # TikHub 只对返回 200 的请求计费：没发出去或被 4xx 拒绝记 0；超时、5xx 和 200 里包的错误保留估价
        rejected = False
        try:
            if method == "POST":
                code, resp_headers, body, _ = fetch.post_json(
                    req_url, params, headers=headers, timeout=s.social_timeout_seconds, cancelled=cancelled
                )
            else:
                if params:
                    req_url += "?" + urlencode(params)
                code, resp_headers, body, _ = fetch.get_with_options(
                    req_url, headers=headers, timeout=s.social_timeout_seconds, cancelled=cancelled
                )
            rejected = unbilled_status(code)
            self._check_http_status(code, resp_headers)
        except JobError as e:
            if entry is not None and (rejected or e.unbilled):
                quota.settle(entry, cost=0)
            raise
        try:
            envelope = json.loads(body)
        except ValueError:
            raise JobError("provider_schema_changed", "社媒解析服务返回非 JSON 响应。可以补充正文。") from None
        if not isinstance(envelope, dict):
            raise JobError("provider_schema_changed", "社媒解析服务返回结构无法识别。可以补充正文。")
        api_code = envelope.get("code")
        if isinstance(api_code, int) and api_code >= 400:
            self._check_http_status(api_code, resp_headers)
        data = envelope.get("data")
        if data is None:
            log.warning("tikhub missing data key endpoint=%s keys=%s", endpoint, sorted(envelope.keys())[:10])
            raise JobError("provider_schema_changed", "社媒解析服务返回缺少数据字段。可以补充正文。")
        if isinstance(data, list):
            return {"items": data}
        if not isinstance(data, dict):
            raise JobError("provider_schema_changed", "社媒解析服务返回数据类型异常。可以补充正文。")
        return data

    def _check_http_status(self, code: int, headers) -> None:
        if code < 400:
            return
        if code == 401:
            raise JobError("provider_unauthorized", operator_only("社媒解析服务密钥无效，请检查配置。", _DOWN))
        if code == 402:
            raise JobError("provider_unauthorized",
                           operator_only("社媒解析服务余额不足（该接口不支持免费额度），请前往 TikHub 充值。", _DOWN))
        if code == 404:
            raise JobError("not_found", "社媒内容不存在、已删除或不可公开访问。可以补充正文。")
        if code == 429:
            wait = headers.get("retry-after", "") if headers else ""
            raise JobError("rate_limited", "社媒解析服务请求过于频繁，稍后会重试。", retryable=True,
                           retry_after=min(int(wait), 3600) if str(wait).isdigit() else None)
        if code >= 500:
            raise JobError("network_error", "社媒解析服务暂时出错，稍后会重试。", retryable=True)
        raise JobError("forbidden", "社媒解析服务拒绝了该请求。可以补充正文。")

    def _parse(self, platform: str, url: str, data: dict[str, Any], *,
               cancelled: threading.Event | None = None) -> SocialPayload:
        parser = {
            "xiaohongshu": self._parse_xhs,
            "douyin": self._parse_douyin,
            "wechat": self._parse_wechat,
            "x": self._parse_x,
            "bilibili": self._parse_bilibili,
        }[platform]
        return parser(url, data, cancelled=cancelled)

    def _parse_xhs(self, url: str, data: dict[str, Any], *, cancelled=None) -> SocialPayload:
        if data.get("success") is False and (data.get("code") == 300031 or "无法浏览" in str(data.get("msg") or "")):
            raise JobError("not_found", "这条小红书笔记暂时无法浏览或已删除。可以补充正文。")
        if isinstance(data.get("data"), list) and len(data["data"]) == 0:
            raise JobError("not_found", "这条小红书笔记不存在或已删除。可以补充正文。")
        note = _first_dict(
            data,
            ("data", "items", 0, "note_card"),
            ("data", 0, "note_list", 0),
            ("items", 0, "note_card"),
            ("items", 0, "note_list", 0),
            ("note_list", 0),
            ("note",),
            ("note_card",),
        ) or (data if any(k in data for k in ("title", "desc", "image_list", "images_list", "video")) else None)
        if not note:
            log.warning("tikhub xhs schema keys=%s", sorted(data.keys())[:10])
            raise JobError("provider_schema_changed", "小红书解析返回格式已变化。可以补充正文。")

        title = _first_str(note, "title", "display_title")
        body = re.sub(r"\[话题\]#", "", _first_str(note, "desc", "content") or "").strip()
        user = note.get("user") if isinstance(note.get("user"), dict) else {}
        author = _first_str(user, "nickname", "nick_name", "name")
        published_at = _ts_to_iso(note.get("time") or note.get("last_update_time") or note.get("create_time"))

        tags: list[str] = []
        for t in (note.get("tag_list") or note.get("hash_tag") or []):
            if isinstance(t, dict) and t.get("name"):
                tags.append(str(t["name"]).strip())
            elif isinstance(t, str) and t.strip():
                tags.append(t.strip())

        image_urls: list[str] = []
        for img in (note.get("image_list") or note.get("images_list") or []):
            if not isinstance(img, dict):
                continue
            candidates: list[str] = []
            for key in ("url_default", "url_size_large", "url", "url_pre", "original"):
                cand = _first_str(img, key)
                if cand and cand.startswith(("http://", "https://")):
                    candidates.append(cand)
            if isinstance(img.get("info_list"), list):
                for info in reversed(img["info_list"]):
                    if isinstance(info, dict):
                        cand = _first_str(info, "url")
                        if cand and cand.startswith(("http://", "https://")):
                            candidates.append(cand)
            chosen = next((c for c in candidates if "/format/heif" not in c.lower()), None)
            if not chosen and candidates:
                chosen = candidates[0]
            if chosen:
                image_urls.append(chosen)

        video_url = None
        duration = None
        if isinstance(note.get("video"), dict):
            v = note["video"]
            if isinstance(v.get("capa"), dict) and isinstance(v["capa"].get("duration"), (int, float)):
                duration = int(v["capa"]["duration"])
            elif isinstance(v.get("duration"), (int, float)):
                duration = int(v["duration"])
            stream = _first_dict(v, ("media", "stream"))
            if stream:
                for codec in ("h264", "h265", "av1"):
                    entries = stream.get(codec)
                    if isinstance(entries, list) and entries and isinstance(entries[0], dict):
                        cand = _first_str(entries[0], "master_url", "url")
                        if cand and cand.startswith(("http://", "https://")):
                            video_url = cand
                            break
            if not video_url:
                cand = _first_str(v, "url", "play_url")
                if cand and cand.startswith(("http://", "https://")):
                    video_url = cand
        if video_url:
            # 视频笔记的 image_list 只是封面，按视频处理（口播转写），否则会被当成图文只识别封面
            image_urls = []

        return SocialPayload(
            platform="xiaohongshu",
            canonical_url=canonicalize(url),
            title=title,
            author=author,
            site_name="小红书",
            published_at=published_at,
            body_text=body,
            tags=tags,
            image_urls=image_urls,
            video_url=video_url,
            duration_seconds=duration,
            media_headers=dict(XHS_MEDIA_HEADERS),
            coverage="full",
            provider=self.name,
        )

    def _parse_douyin(self, url: str, data: dict[str, Any], *, cancelled=None) -> SocialPayload:
        aweme = _first_dict(
            data,
            ("aweme_detail",),
            ("aweme_list", 0),
            ("data", "aweme_detail"),
        ) or (data if any(k in data for k in ("desc", "aweme_id", "video", "images")) else None)
        if not aweme:
            log.warning("tikhub douyin schema keys=%s", sorted(data.keys())[:10])
            raise JobError("provider_schema_changed", "抖音解析返回格式已变化。可以补充正文。")

        desc = _first_str(aweme, "desc", "item_title") or ""
        title = _first_str(aweme, "item_title", "preview_title") or (desc.splitlines()[0][:80] if desc else None)
        author_obj = aweme.get("author") if isinstance(aweme.get("author"), dict) else {}
        author = _first_str(author_obj, "nickname", "unique_id")
        published_at = _ts_to_iso(aweme.get("create_time"))

        tags: list[str] = []
        for ex in (aweme.get("text_extra") or []):
            if isinstance(ex, dict) and ex.get("hashtag_name"):
                tags.append(str(ex["hashtag_name"]).strip())

        image_urls: list[str] = []
        for img in (aweme.get("images") or []):
            if not isinstance(img, dict):
                continue
            urls = img.get("url_list")
            if isinstance(urls, list):
                for u in urls:
                    if isinstance(u, str) and u.startswith(("http://", "https://")):
                        image_urls.append(u)
                        break

        video_url = None
        audio_url = None
        duration = None
        if isinstance(aweme.get("duration"), (int, float)):
            d = int(aweme["duration"])
            duration = d // 1000 if d > 10_000 else d
        if isinstance(aweme.get("video"), dict):
            v = aweme["video"]
            if duration is None and isinstance(v.get("duration"), (int, float)):
                d = int(v["duration"])
                duration = d // 1000 if d > 10_000 else d
            for addr_key in ("play_addr", "download_addr"):
                addr = v.get(addr_key)
                if isinstance(addr, dict) and isinstance(addr.get("url_list"), list):
                    for u in addr["url_list"]:
                        if isinstance(u, str) and u.startswith(("http://", "https://")):
                            video_url = u
                            break
                if video_url:
                    break
        if isinstance(aweme.get("music"), dict):
            m = aweme["music"]
            play = m.get("play_url")
            if isinstance(play, dict) and isinstance(play.get("url_list"), list):
                for u in play["url_list"]:
                    if isinstance(u, str) and u.startswith(("http://", "https://")):
                        audio_url = u
                        break

        return SocialPayload(
            platform="douyin",
            canonical_url=canonicalize(url),
            title=title,
            author=author,
            site_name="抖音",
            published_at=published_at,
            body_text=desc,
            tags=tags,
            image_urls=image_urls,
            audio_url=audio_url,
            video_url=video_url,
            duration_seconds=duration,
            media_headers=dict(DOUYIN_MEDIA_HEADERS),
            coverage="full",
            provider=self.name,
        )

    def _parse_wechat(self, url: str, data: dict[str, Any], *, cancelled=None) -> SocialPayload:
        art = _first_dict(data, ("content",), ("article",), ("data",)) or data
        title = _first_str(art, "title", "msg_title")
        author = _first_str(art, "author", "msg_author")
        site = _first_str(art, "account_name", "nick_name", "nickname", "biz_name", "site_name") or "公众号"
        published_at = _ts_to_iso(
            art.get("publish_time")
            or art.get("pub_time")
            or art.get("create_timestamp")
            or art.get("ori_create_time")
            or art.get("ori_send_time")
            or art.get("create_time")
        )

        body = ""
        html_raw = _first_str(art, "content_html", "html", "content_noencode") or ""
        if html_raw:
            body = _html_to_markdown_text(html_raw) if "<" in html_raw else html_raw
        if not body:
            plain = _first_str(art, "content_text", "text", "content") or ""
            body = _html_to_markdown_text(plain) if "<" in plain else plain
        if not body:
            log.warning("tikhub wechat empty/schema keys=%s", sorted(art.keys())[:10])
            raise JobError("provider_schema_changed", "公众号解析返回缺少正文内容。可以补充正文。")

        return SocialPayload(
            platform="wechat",
            canonical_url=canonicalize(url),
            title=title,
            author=author,
            site_name=site,
            published_at=published_at,
            body_text=body,
            coverage="full",
            provider=self.name,
        )

    def _parse_x(self, url: str, data: dict[str, Any], *, cancelled=None) -> SocialPayload:
        tw = _first_dict(
            data,
            ("tweet",),
            ("data", "tweetResult", "result"),
            ("tweetResult", "result"),
        ) or data
        legacy = tw.get("legacy") if isinstance(tw.get("legacy"), dict) else {}

        note_text = None
        nt = _first_dict(tw, ("note_tweet", "note_tweet_results", "result"))
        if nt and isinstance(nt.get("text"), str) and nt["text"].strip():
            note_text = nt["text"].strip()

        body = note_text or _first_str(tw, "display_text", "text", "full_text") or _first_str(legacy, "full_text", "text") or ""
        if not body:
            log.warning("tikhub x schema keys=%s", sorted(tw.keys())[:10])
            raise JobError("provider_schema_changed", "X 解析返回缺少帖文正文。可以补充正文。")

        user = _first_dict(tw, ("author",), ("user",), ("core", "user_results", "result", "legacy")) or {}
        name = _first_str(user, "name")
        screen = _first_str(user, "screen_name", "username")
        author = f"{name} (@{screen})" if name and screen else (name or screen or None)
        published_at = _ts_to_iso(tw.get("created_at") or legacy.get("created_at"))

        quoted_text = None
        q = _first_dict(tw, ("quoted_tweet",), ("quoted_status",), ("quoted_status_result", "result"))
        if q:
            ql = q.get("legacy") if isinstance(q.get("legacy"), dict) else {}
            q_body = _first_str(q, "text", "full_text") or _first_str(ql, "full_text", "text")
            if q_body:
                quoted_text = q_body

        image_urls: list[str] = []
        media_list = []
        if isinstance(tw.get("media"), dict):
            media_list = tw["media"].get("photo") or tw["media"].get("photos") or []
        elif isinstance(tw.get("media"), list):
            media_list = tw["media"]
        elif isinstance(legacy.get("extended_entities"), dict):
            media_list = legacy["extended_entities"].get("media") or []
        for m in media_list:
            if isinstance(m, dict):
                u = _first_str(m, "media_url_https", "url", "media_url")
                if u and u.startswith(("http://", "https://")) and m.get("type", "photo") == "photo":
                    image_urls.append(u)

        return SocialPayload(
            platform="x",
            canonical_url=canonicalize(url),
            title=None,
            author=author,
            site_name="X",
            published_at=published_at,
            body_text=body,
            quoted_text=quoted_text,
            image_urls=image_urls,
            coverage="full",
            provider=self.name,
        )

    def _parse_bilibili(self, url: str, data: dict[str, Any], *, cancelled=None) -> SocialPayload:
        from . import fetch

        v = _first_dict(data, ("data",), ("View",)) or data
        if not any(k in v for k in ("title", "desc", "bvid", "aid")):
            log.warning("tikhub bilibili schema keys=%s", sorted(v.keys())[:10])
            raise JobError("provider_schema_changed", "B站解析返回格式已变化。可以补充正文。")

        title = _first_str(v, "title")
        desc = _first_str(v, "desc") or ""
        owner = v.get("owner") if isinstance(v.get("owner"), dict) else {}
        author = _first_str(owner, "name")
        published_at = _ts_to_iso(v.get("pubdate") or v.get("ctime"))
        duration = int(v["duration"]) if isinstance(v.get("duration"), (int, float)) else None

        subtitles_text = ""
        if isinstance(v.get("subtitle_text"), str) and v["subtitle_text"].strip():
            subtitles_text = v["subtitle_text"].strip()
        elif isinstance(v.get("subtitle"), dict) and isinstance(v["subtitle"].get("list"), list):
            for item in v["subtitle"]["list"]:
                if not isinstance(item, dict):
                    continue
                su = _first_str(item, "subtitle_url")
                if not su:
                    continue
                if su.startswith("//"):
                    su = "https:" + su
                if su.startswith(("http://", "https://")):
                    try:
                        sc, _, sb, _ = fetch.get_with_options(su, headers=BILIBILI_MEDIA_HEADERS, cancelled=cancelled)
                        if sc < 400 and sb:
                            subtitles_text = parse_subtitle_bytes(sb, "json")
                            if subtitles_text:
                                break
                    except JobError:
                        continue

        coverage = "full" if subtitles_text else "partial"
        note = None if subtitles_text else "未取得字幕，仅保留视频简介。可以补充正文。"
        return SocialPayload(
            platform="bilibili",
            canonical_url=canonicalize(url),
            title=title,
            author=author,
            site_name="B站",
            published_at=published_at,
            body_text=desc,
            subtitles_text=subtitles_text,
            duration_seconds=duration,
            media_headers=dict(BILIBILI_MEDIA_HEADERS),
            coverage=coverage,
            note=note,
            provider=self.name,
        )


def get_provider() -> SocialProvider | None:
    ok, _, name = provider_status()
    if not ok:
        return None
    if name == "tikhub":
        return TikHubProvider()
    return None


def fetch_via_provider(platform: str, url: str, *, job_id=None, item_id=None,
                       cancelled: threading.Event | None = None):
    provider = get_provider()
    if provider is None:
        _, why, _ = provider_status()
        raise JobError("provider_unavailable", operator_only(f"{why or '未配置社媒解析服务。'}可以补充正文。", _DOWN))
    payload = provider.fetch(platform, url, job_id=job_id, item_id=item_id, cancelled=cancelled)
    return payload.to_fetched(final_url=url)


def fetch_bilibili(url: str, *, job_id=None, item_id=None,
                   cancelled: threading.Event | None = None):
    s = get_settings()
    free_payload: SocialPayload | None = None
    free_err: JobError | None = None

    if s.social_ytdlp_enabled:
        try:
            free_payload = fetch_bilibili_ytdlp(url, job_id=job_id, item_id=item_id, cancelled=cancelled)
            if free_payload.subtitles_text:
                return free_payload.to_fetched(final_url=url)
        except JobError as e:
            free_err = e

    # 免费层失败或无字幕时，若配置了 TikHub 则尝试兜底
    if provider_available():
        try:
            return fetch_via_provider("bilibili", url, job_id=job_id, item_id=item_id, cancelled=cancelled)
        except JobError:
            if free_payload is not None:
                return free_payload.to_fetched(final_url=url)
            raise

    if free_payload is not None:
        return free_payload.to_fetched(final_url=url)
    if free_err is not None:
        raise free_err
    raise JobError("provider_unavailable", operator_only("未启用 B站解析或聚合服务。可以补充正文。", _DOWN))


def fetch_xiaohongshu(url: str, *, job_id=None, item_id=None,
                      cancelled: threading.Event | None = None):
    return fetch_via_provider("xiaohongshu", url, job_id=job_id, item_id=item_id, cancelled=cancelled)


def fetch_douyin(url: str, *, job_id=None, item_id=None,
                 cancelled: threading.Event | None = None):
    return fetch_via_provider("douyin", url, job_id=job_id, item_id=item_id, cancelled=cancelled)


# ---------- Phase 3：单 Job 多模态闭环（图文 Vision OCR + 音视频 STT） ----------
class SocialImageOut(BaseModel):
    description: str
    ocr_text: str


class FrameOut(BaseModel):
    index: int
    description: str
    ocr_text: str


class FramesOut(BaseModel):
    frames: list[FrameOut]


SOCIAL_VISION_VERSION = "social-vision-1"
FRAMES_VERSION = "social-frames-1"
STT_VERSION = "stt-1"
FRAMES_PROMPT = """你正在帮用户提取视频画面中的信息，以便后续阅读、检索和总结。图片是同一视频按时间顺序抽取的画面。
对每一帧给出 index（从 1 开始）、description（1 句，突出步骤、界面、对比或关键数据）和 ocr_text（画面中有效的可见文字，字幕、代码和命令尽量逐字完整）。
忽略手机状态栏、平台水印和点赞评论等界面元素。与前一帧相同的文字不必重复。看不清的不要猜，没有文字时 ocr_text 输出空字符串。"""
_decode_lock = threading.Lock()  # 大图解码占内存，同一时间只解一张

SOCIAL_VISION_PROMPT = """你正在帮用户提取社交媒体配图中的信息，以便后续阅读、检索和总结。
请简明描述图片的主要内容（1-3 句，突出主题、步骤、对比或关键数据），并尽可能完整、准确地提取图片主体中的有效可见文字（OCR）。
提取文字时，忽略手机顶部状态栏（时间、信号、电量）、阅读器/App 导航栏文件名，以及纯装饰性的分页角标（如 2/26、2 of 2）。
不要猜测图中看不清的内容；如果图中没有文字，ocr_text 输出空字符串。"""

_media_sem_lock = threading.Lock()
_media_sem_limit: int = 0
_media_sem: threading.BoundedSemaphore | None = None


def _get_media_semaphore() -> threading.BoundedSemaphore:
    global _media_sem, _media_sem_limit
    limit = max(1, int(get_settings().social_media_concurrency))
    with _media_sem_lock:
        if _media_sem is None or _media_sem_limit != limit:
            _media_sem = threading.BoundedSemaphore(limit)
            _media_sem_limit = limit
        return _media_sem


@contextmanager
def _acquire_media_slot(cancelled: threading.Event | None = None):
    sem = _get_media_semaphore()
    while True:
        if cancelled is not None and cancelled.is_set():
            raise Superseded
        if sem.acquire(timeout=0.2):
            break
    try:
        yield
    finally:
        sem.release()


def _format_duration_minutes(seconds: float) -> str:
    mins = max(1, int(round(seconds / 60.0)))
    return f"{mins} 分钟"


def _rebuild_fetched(fetched, markdown: str, *, coverage: str, note: str | None):
    paras = paragraphs_from_text(markdown) if markdown.strip() else []
    return replace(fetched, paragraphs=paras, coverage=coverage, note=note)


def _section(title: str, description: str, ocr_text: str) -> str:
    lines = [title]
    if d := description.strip():
        lines.append(f"画面描述：{d}")
    if o := ocr_text.strip():
        lines.append("图中文字：\n" + o)
    return "\n\n".join(lines) if len(lines) > 1 else ""


def _enrich_images(fetched, *, job=None, cancelled: threading.Event | None = None):
    from . import fetch

    s = get_settings()
    job_id, item_id = (job["id"], job.get("item_id")) if job else (None, None)
    total_images = len(fetched.media_images)
    max_images = max(1, int(s.social_max_images))
    base_md = (fetched.base_markdown or "").strip()
    has_base_text = bool(base_md or fetched.paragraphs)

    vis_ok, vis_why, vis_provider, vis_model = llm.vision_status()
    if not vis_ok:
        note = f"含 {total_images} 张配图，服务器未开启多模态识图，未提取图中文字。可以补充正文。"
        if not has_base_text:
            raise JobError("vision_unavailable", vis_why or note)
        return _rebuild_fetched(fetched, base_md or "\n\n".join(p["text"] for p in fetched.paragraphs),
                                coverage="partial", note=note)

    targets = fetched.media_images[:max_images]
    truncated = total_images - len(targets)
    stop = threading.Event()  # 识图服务不可用后不再派发新请求

    def recognise(tmp: Path, idx: int, img_url: str) -> tuple[str, str | JobError | None]:
        """返回 (结果类型, 段落或错误)。"""
        key = reccache.key_for("image", idx, reccache.media_id(img_url), vis_provider, vis_model, SOCIAL_VISION_VERSION)
        if hit := reccache.get(item_id, key):
            return "ok", _section(f"## 图 {idx}", hit["description"], hit["ocr_text"])
        if cancelled is not None and cancelled.is_set():
            raise Superseded
        if stop.is_set():
            return "skipped", None
        img_path = tmp / f"img_{idx}"
        try:
            for attempt in range(2):
                try:
                    mime, _ = fetch.download_to_path(
                        img_url, img_path,
                        headers=fetched.media_headers or None,
                        max_bytes=s.social_max_image_bytes,
                        timeout=s.social_timeout_seconds,
                        kind="image",
                        cancelled=cancelled,
                    )
                    break
                except JobError as e:
                    if attempt == 0 and e.retryable and (cancelled is None or not cancelled.is_set()):
                        continue
                    raise
        except JobError as e:
            return "download", e

        try:
            with _decode_lock:
                norm_mime, img_bytes = media.prepare_image_for_vision(img_path, mime)
        finally:
            img_path.unlink(missing_ok=True)

        if cancelled is not None and cancelled.is_set():
            raise Superseded
        if stop.is_set():
            return "skipped", None
        try:
            r, _ = llm.complete(
                SocialImageOut, SOCIAL_VISION_PROMPT,
                f"这是社媒帖文的第 {idx} 张配图（共 {total_images} 张）。请描述画面并提取图中文字。",
                purpose="social_vision", version=SOCIAL_VISION_VERSION,
                job_id=job_id, cancelled=cancelled,
                images=[(norm_mime, img_bytes)], use_vision_config=True,
            )
        except JobError as e:
            stop.set()
            return "vision", e
        section = _section(f"## 图 {idx}", r.description, r.ocr_text)
        if section:
            reccache.put(job, "image", key, {"description": r.description, "ocr_text": r.ocr_text})
        return "ok", section

    def one(*args):
        try:
            return recognise(*args)
        except BaseException:
            stop.set()
            raise

    with _acquire_media_slot(cancelled), tempfile.TemporaryDirectory(prefix="shiye-social-") as tmp_dir:
        tmp = Path(tmp_dir)
        with ThreadPoolExecutor(max_workers=max(1, int(s.social_image_concurrency))) as pool:
            # 线程池不继承 contextvar：逐个带上当前用户，否则识别缓存和用量记不到人
            futures = [pool.submit(copy_context().run, one, tmp, idx, url) for idx, url in enumerate(targets, 1)]
            results = [f.result() for f in futures]  # 按原图顺序收取

    image_sections = [v for k, v in results if k == "ok" and v]
    errors = [v for k, v in results if k in ("download", "vision")]
    download_errors = [v for k, v in results if k == "download"]
    blocked = sum(e.code == "blocked_address" for e in download_errors)
    too_large = sum(e.code == "media_too_large" for e in download_errors)
    failed_download = len(download_errors) - blocked - too_large
    vision_stopped = next((v.message for k, v in results if k == "vision"), None)

    if not image_sections and not has_base_text:
        raise (errors[-1] if errors else JobError("media_download_failed", "未能下载或识别任何配图内容。可以补充正文。"))

    parts = [p for p in (base_md,) if p]
    if image_sections:
        parts.append(f"# 配图内容（共 {total_images} 张）\n\n" + "\n\n".join(image_sections))
    merged = "\n\n".join(parts).strip()
    if not merged and fetched.paragraphs:
        merged = "\n\n".join(p["text"] for p in fetched.paragraphs)

    reasons: list[str] = []
    if fetched.base_note:
        reasons.append(fetched.base_note)
    if truncated > 0:
        reasons.append(f"仅识别了前 {len(targets)} 张配图，其余 {truncated} 张超出上限未处理。")
    if blocked > 0:
        reasons.append(f"有 {blocked} 张配图指向不允许访问的地址，已跳过。")
    if too_large > 0:
        reasons.append(f"有 {too_large} 张配图超过大小上限，已跳过。")
    if failed_download > 0:
        reasons.append(f"有 {failed_download} 张配图下载或格式校验失败，已跳过。")
    if vision_stopped:
        reasons.append(f"配图识图未全部完成（{vision_stopped}）。")

    if reasons:
        return _rebuild_fetched(fetched, merged, coverage="partial", note=" ".join(reasons))
    return _rebuild_fetched(fetched, merged, coverage="full", note=None)


def _clock(seconds: float) -> str:
    return f"{int(seconds) // 60:02d}:{int(seconds) % 60:02d}"


def _recognise_frames(video: Path, tmp: Path, duration: float | None, *, job_id, cancelled) -> str:
    out = tmp / "frames"
    out.mkdir()
    shots = frames.extract(video, out, duration, cancelled=cancelled)
    images = []
    for _, p in shots:
        with _decode_lock:
            images.append(media.prepare_image_for_vision(p, "image/jpeg"))
    listing = "；".join(f"第 {i} 张约在 {_clock(t)}" for i, (t, _) in enumerate(shots, 1))
    r, _ = llm.complete(FramesOut, FRAMES_PROMPT, f"共 {len(shots)} 帧。{listing}。请逐帧提取。", purpose="social_frames",
                        version=FRAMES_VERSION, job_id=job_id, cancelled=cancelled, images=images, use_vision_config=True)
    got = {f.index: f for f in r.frames}
    sections = [_section(f"## 约 {_clock(t)}", got[i].description, got[i].ocr_text)
                for i, (t, _) in enumerate(shots, 1) if i in got]
    text = "\n\n".join(x for x in sections if x)
    if not text:
        raise JobError("unsupported_content", "画面中没有识别到内容。")
    return text


def _enrich_video(fetched, *, job=None, cancelled: threading.Event | None = None):
    """口播与画面分别处理，任一成功即可提炼；两者都在同一个 extract 任务内完成。"""
    from . import fetch

    s = get_settings()
    job_id, item_id = (job["id"], job.get("item_id")) if job else (None, None)
    base_md = (fetched.base_markdown or "").strip()
    has_base_text = bool(base_md or fetched.paragraphs)
    fallback_md = base_md or "\n\n".join(p["text"] for p in fetched.paragraphs)
    max_sec = max(1, int(s.social_max_audio_seconds))

    def too_long(kind: str, seconds: float):
        msg = (f"{kind}时长约 {_format_duration_minutes(seconds)}，"
               f"超过自动转写上限（{_format_duration_minutes(max_sec)}），仅保留视频简介。可以补充正文。")
        if not has_base_text:
            raise JobError("duration_exceeded", msg)
        return _rebuild_fetched(fetched, fallback_md, coverage="partial", note=msg)

    if fetched.media_duration_seconds is not None and fetched.media_duration_seconds > max_sec:
        return too_long("视频", fetched.media_duration_seconds)

    speech_url, video_url = fetched.media_audio, fetched.media_video
    same_media = bool(video_url) and (not speech_url or speech_url == video_url)
    stt_ok, stt_why = transcribe.status()
    if db.multi() and stt_why:  # 这里处理的是链接里的音视频，不是用户录音
        stt_why = _DOWN
    vis_ok, _, vis_provider, vis_model = llm.vision_status() if video_url else (False, None, None, None)
    tr_key = fr_key = None
    transcript: str | None = None
    no_audio_track = False  # 仅在 ffprobe 确认音源不含音轨（或命中对应缓存）时为 True
    shown = None  # shown：{"video": 是否有画面, "text": 画面段落, "audio"?: 同文件是否含音轨}
    if speech_url and stt_ok:
        tr_key = reccache.key_for("transcript", reccache.media_id(speech_url), s.stt_provider,
                                  s.stt_model or str(s.stt_whisper_model), s.stt_language, STT_VERSION)
        if hit := reccache.get(item_id, tr_key):
            if hit.get("audio") is False:
                no_audio_track = True
            else:
                transcript = (hit.get("text") or "").strip() or None
    if vis_ok:
        fr_key = reccache.key_for("frames", reccache.media_id(video_url), vis_provider, vis_model, FRAMES_VERSION)
        shown = reccache.get(item_id, fr_key)
        if not no_audio_track and same_media and shown and shown.get("audio") is False:
            no_audio_track = True
    need_speech = bool(tr_key) and transcript is None and not no_audio_track
    need_frames = bool(fr_key) and shown is None
    speech_err: JobError | None = None
    frames_err: JobError | None = None

    if need_speech or need_frames:
        with _acquire_media_slot(cancelled), tempfile.TemporaryDirectory(prefix="shiye-social-") as tmp_dir:
            tmp = Path(tmp_dir)
            files: dict[str, tuple[Path, float | None, tuple[bool, bool] | None] | JobError] = {}

            def load(url: str):
                """同一地址只下载一次。"""
                if url not in files:
                    path = tmp / f"media_{len(files)}.bin"
                    try:
                        fetch.download_to_path(url, path, headers=fetched.media_headers or None,
                                               max_bytes=s.social_max_audio_bytes, timeout=s.social_timeout_seconds,
                                               kind="audio", cancelled=cancelled)
                        files[url] = (path, transcribe.probe_duration(path, cancelled=cancelled),
                                      transcribe.probe_streams(path, cancelled=cancelled))
                    except JobError as e:
                        files[url] = e
                if isinstance(files[url], JobError):
                    raise files[url]
                return files[url]

            if need_speech:
                try:
                    path, dur, streams = load(speech_url)
                    if dur is not None and dur > max_sec:
                        return too_long("音视频", dur)
                    if streams is not None and not streams[1]:
                        no_audio_track = True
                        reccache.put(job, "transcript", tr_key, {"audio": False, "text": ""})
                    else:
                        tr = transcribe.transcribe(path, cancelled=cancelled, max_seconds=max_sec, job_id=job_id)
                        transcript = _group_subtitle_paragraphs(tr["text"].strip()) or None
                        if transcript:
                            reccache.put(job, "transcript", tr_key, {"audio": True, "text": transcript})
                        else:
                            raise JobError("no_speech", "未识别到有效人声。")
                except JobError as e:
                    if db.multi() and e.code == "transcription_unavailable":
                        e.message = _DOWN
                    speech_err = e
            if need_frames:
                try:
                    path, dur, streams = load(video_url)
                    if dur is not None and dur > max_sec:
                        return too_long("音视频", dur)
                    if same_media and streams is not None and not streams[1]:
                        no_audio_track = True
                    if streams and not streams[0]:  # 纯音频没有画面可取，不算失败
                        shown = {"video": False, "text": ""}
                    else:
                        shown = {"video": True, "text": _recognise_frames(path, tmp, dur, job_id=job_id, cancelled=cancelled)}
                    if same_media and streams is not None:
                        shown["audio"] = streams[1]
                    reccache.put(job, "frames", fr_key, shown)
                except JobError as e:
                    frames_err = e

    screen = (shown or {}).get("text")
    has_picture = bool(video_url) and (shown is None or shown["video"])
    notes: list[str] = [fetched.base_note] if fetched.base_note else []
    partial = bool(fetched.base_note)

    if not transcript and not screen:
        e = speech_err
        if no_audio_track:
            if not has_picture:
                note = "音视频没有音轨也没有画面，仅保留视频简介。可以补充正文。"
            elif not vis_ok:
                note = "视频无音轨，且服务器未开启识图，仅保留视频简介。可以补充正文。"
            else:
                note = "视频无音轨，仅保留视频简介。可以补充正文。"
        elif not speech_url or not stt_ok:
            note = "服务器未开启语音转写，仅保留视频简介。可以补充正文。"
        elif e and e.code == "blocked_address":
            note = "媒体地址指向内网或不允许访问的地址，未下载；仅保留视频简介。可以补充正文。"
        elif e and e.code == "media_too_large":
            note = "音视频文件超过大小上限，未自动转写；仅保留视频简介。可以补充正文。"
        elif e and e.code == "no_speech":
            note = "音视频中未识别到有效人声，仅保留视频简介。可以补充正文。"
        else:
            note = f"音视频下载或转写未完成（{e.message if e else '未知原因'}），仅保留视频简介。可以补充正文。"
        if frames_err and has_picture:
            note += f"画面识别也未完成（{frames_err.message}）。"
        if fetched.base_note:
            note = f"{fetched.base_note} {note}"
        if not has_base_text:
            if speech_err:
                raise speech_err
            if frames_err:
                raise frames_err
            if no_audio_track:
                raise JobError("unsupported_content",
                               "视频无音轨，且服务器未开启识图，无法提取内容。可以补充正文。" if not vis_ok and has_picture
                               else "视频无音轨，且没有取得可读画面。可以补充正文。")
            raise JobError("transcription_unavailable", stt_why or note)
        return _rebuild_fetched(fetched, fallback_md, coverage="partial", note=note)

    parts = [base_md] if base_md else []
    if transcript:
        parts.append("# 口播转写\n\n" + transcript)
    if screen:
        parts.append("# 画面内容\n\n" + screen)

    if not transcript:
        if no_audio_track:
            notes.append("视频无音轨，以下依据画面提炼。")
        else:
            why = ("服务器未开启语音转写" if not stt_ok else
                   "未识别到有效人声" if not speech_err or speech_err.code == "no_speech"
                   else speech_err.message.rstrip("。"))
            notes.append(f"{why}，以下依据画面提炼。")
            partial = True
    elif not screen and has_picture:
        if not vis_ok:
            notes.append("服务器未开启识图，未读取画面内容。")
        else:
            why = frames_err.message.rstrip("。") if frames_err else "未知原因"
            notes.append(f"画面识别未完成（{why}），只依据口播转写。")
            partial = True
    return _rebuild_fetched(fetched, "\n\n".join(parts), coverage="partial" if partial else "full",
                            note=" ".join(notes) or None)


def enrich_fetched(fetched, *, job=None, cancelled: threading.Event | None = None):
    """在单次 extract 任务内，按需通过临时目录完成图文识图，或视频的口播转写与画面识别。"""
    if cancelled is not None and cancelled.is_set():
        raise Superseded
    if fetched.resolved_kind not in ("xiaohongshu", "douyin", "x", "bilibili"):
        return fetched
    s = get_settings()
    if not s.social_fetch_media:
        return fetched
    if fetched.media_images:
        return _enrich_images(fetched, job=job, cancelled=cancelled)
    if (fetched.media_audio or fetched.media_video) and not fetched.has_subtitles:
        return _enrich_video(fetched, job=job, cancelled=cancelled)
    return fetched
