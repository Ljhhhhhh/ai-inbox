"""链接识别、短链判定与规范化（纯本地无外网请求）。"""
import re
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit

URL_RE = re.compile(r"https?://[^\s<>\"'，。！？；、（）【】《》「」“”]+", re.I)

X_HOSTS = {"x.com", "www.x.com", "mobile.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com", "t.co"}
GITHUB_HOSTS = {"github.com", "www.github.com"}
XIAOHONGSHU_HOSTS = {"xiaohongshu.com", "www.xiaohongshu.com", "xhslink.com"}
DOUYIN_HOSTS = {"douyin.com", "www.douyin.com", "iesdouyin.com", "www.iesdouyin.com", "v.douyin.com"}
BILIBILI_HOSTS = {"bilibili.com", "www.bilibili.com", "m.bilibili.com", "b23.tv"}
SHORT_LINK_HOSTS = {"xhslink.com", "v.douyin.com", "b23.tv", "t.co"}

XHS_NOTE_RE = re.compile(r"^/(?:explore|discovery/item|user/profile/[^/]+)/([0-9a-zA-Z]{12,64})(?:/|$)")
DOUYIN_ID_RE = re.compile(r"^/(?:share/)?(video|note)/(\d+)(?:/|$)")
BILIBILI_VIDEO_RE = re.compile(r"^/video/((?:BV[0-9A-Za-z]+)|(?:av\d+))(?:/|$)", re.I)
BILIBILI_OPUS_RE = re.compile(r"^/opus/(\d+)(?:/|$)")
X_STATUS_RE = re.compile(r"^/([^/]+)/status(?:es)?/(\d+)(?:/|$)")


def find_url(text: str) -> str | None:
    m = URL_RE.search(text)
    return m.group(0).rstrip(".,;:!?)]}'") if m else None


def is_short_link(url: str) -> bool:
    host = (urlsplit(url).hostname or "").lower()
    return host in SHORT_LINK_HOSTS


def source_kind(url: str) -> str:
    host = (urlsplit(url).hostname or "").lower()
    if host == "mp.weixin.qq.com":
        return "wechat"
    if host in X_HOSTS:
        return "x"
    if host in GITHUB_HOSTS:
        return "github"
    if host in XIAOHONGSHU_HOSTS:
        return "xiaohongshu"
    if host in DOUYIN_HOSTS:
        return "douyin"
    if host in BILIBILI_HOSTS:
        return "bilibili"
    return "web"


def extract_xhs_note_id(url: str) -> str | None:
    p = urlsplit(url)
    if (p.hostname or "").lower() not in XIAOHONGSHU_HOSTS:
        return None
    m = XHS_NOTE_RE.match(p.path or "")
    return m.group(1) if m else None


def extract_xhs_xsec_token(url: str) -> str | None:
    for k, v in parse_qsl(urlsplit(url).query, keep_blank_values=False):
        if k == "xsec_token" and v:
            return v
    return None


def extract_douyin_id(url: str) -> tuple[str, str] | None:
    p = urlsplit(url)
    if (p.hostname or "").lower() not in DOUYIN_HOSTS:
        return None
    m = DOUYIN_ID_RE.match(p.path or "")
    if m:
        return m.group(1).lower(), m.group(2)
    for k, v in parse_qsl(p.query, keep_blank_values=False):
        if k == "modal_id" and v.isdigit():
            return "video", v
    return None


def extract_bilibili_id(url: str) -> tuple[str, str] | None:
    p = urlsplit(url)
    if (p.hostname or "").lower() not in BILIBILI_HOSTS:
        return None
    if m := BILIBILI_VIDEO_RE.match(p.path or ""):
        vid = m.group(1)
        if vid.lower().startswith("bv"):
            vid = "BV" + vid[2:]
        else:
            vid = "av" + vid[2:]
        return "video", vid
    if m := BILIBILI_OPUS_RE.match(p.path or ""):
        return "opus", m.group(1)
    return None


def extract_x_status(url: str) -> tuple[str, str] | None:
    p = urlsplit(url)
    if (p.hostname or "").lower() not in X_HOSTS or (p.hostname or "").lower() == "t.co":
        return None
    m = X_STATUS_RE.match(p.path or "")
    return (m.group(1), m.group(2)) if m else None


def canonicalize(url: str) -> str:
    p = urlsplit(url)
    host = (p.hostname or "").lower()
    port = f":{p.port}" if p.port and (p.scheme.lower(), p.port) not in {("http", 80), ("https", 443)} else ""
    path, query = p.path or "/", parse_qsl(p.query, keep_blank_values=True)
    kind = source_kind(url)
    scheme = p.scheme.lower()
    if kind == "wechat":
        scheme = "https"
        query = [(k, v) for k, v in query if k in {"__biz", "mid", "idx", "sn"}]
    elif kind == "x":
        if host == "t.co":
            scheme, query = "https", []
            if len(path) > 1:
                path = path.rstrip("/")
        else:
            scheme, host, query = "https", "x.com", []
            m = X_STATUS_RE.match(path)
            path = f"/{m.group(1)}/status/{m.group(2)}" if m else path.rstrip("/") or "/"
    elif kind == "github":
        scheme, host, query = "https", "github.com", []
        path = path.removesuffix("/").removesuffix(".git") or "/"
    elif kind == "xiaohongshu":
        scheme = "https"
        if note_id := extract_xhs_note_id(url):
            host, path, query = "www.xiaohongshu.com", f"/explore/{note_id}", []
        else:
            query = [(k, v) for k, v in query if re.match(r"^(utm_.*|spm|share_.*)$", k, re.I) is None]
            if len(path) > 1:
                path = path.rstrip("/")
    elif kind == "douyin":
        scheme = "https"
        if dy := extract_douyin_id(url):
            host, path, query = "www.douyin.com", f"/{dy[0]}/{dy[1]}", []
        else:
            query = [(k, v) for k, v in query if re.match(r"^(utm_.*|spm|share_.*)$", k, re.I) is None]
            if len(path) > 1:
                path = path.rstrip("/")
    elif kind == "bilibili":
        scheme = "https"
        if bili := extract_bilibili_id(url):
            host, path, query = "www.bilibili.com", f"/{bili[0]}/{bili[1]}", []
        else:
            query = [(k, v) for k, v in query if re.match(r"^(utm_.*|spm.*|share_.*|vd_source|buvid.*)$", k, re.I) is None]
            if len(path) > 1:
                path = path.rstrip("/")
    else:
        # 普通网页只去掉公认的跟踪参数。s、t、ref、version 等可能有业务含义，保留。
        query = [(k, v) for k, v in query if re.match(r"^(utm_.*|spm|fbclid|gclid|share_.*)$", k, re.I) is None]
        if len(path) > 1:
            path = path.rstrip("/")
    return urlunsplit((scheme, host + port, path, urlencode(sorted(query)), ""))


def canonical_key(url: str) -> tuple[str, str]:
    """返回供缓存使用的稳定 (platform, key)。"""
    kind = source_kind(url)
    if kind == "xiaohongshu" and (nid := extract_xhs_note_id(url)):
        return kind, nid
    if kind == "douyin" and (dy := extract_douyin_id(url)):
        return kind, f"{dy[0]}:{dy[1]}"
    if kind == "bilibili" and (bili := extract_bilibili_id(url)):
        return kind, f"{bili[0]}:{bili[1]}"
    if kind == "x" and (st := extract_x_status(url)):
        return kind, st[1]
    return kind, canonicalize(url)
