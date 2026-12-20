"""链接识别与规范化。"""
import re
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit

URL_RE = re.compile(r"https?://[^\s<>\"'，。！？；、（）【】《》「」“”]+", re.I)


def find_url(text: str) -> str | None:
    m = URL_RE.search(text)
    return m.group(0).rstrip(".,;:!?)]}'") if m else None


def source_kind(url: str) -> str:
    host = (urlsplit(url).hostname or "").lower()
    if host == "mp.weixin.qq.com":
        return "wechat"
    if host in {"x.com", "www.x.com", "mobile.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com"}:
        return "x"
    if host in {"github.com", "www.github.com"}:
        return "github"
    return "web"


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
        scheme, host, query = "https", "x.com", []
        m = re.match(r"^/([^/]+)/status(?:es)?/(\d+)", path)
        path = f"/{m.group(1)}/status/{m.group(2)}" if m else path.rstrip("/") or "/"
    elif kind == "github":
        scheme, host, query = "https", "github.com", []
        path = path.removesuffix("/").removesuffix(".git") or "/"
    else:
        # 普通网页只去掉公认的跟踪参数。s、t、ref、version 等可能有业务含义，保留。
        query = [(k, v) for k, v in query if re.match(r"^(utm_.*|spm|fbclid|gclid|share_.*)$", k, re.I) is None]
        if len(path) > 1:
            path = path.rstrip("/")
    return urlunsplit((scheme, host + port, path, urlencode(sorted(query)), ""))
