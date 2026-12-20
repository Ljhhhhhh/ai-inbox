import hashlib
import json
from datetime import UTC, datetime
from typing import Any
from uuid import UUID


def now() -> datetime:
    return datetime.now(UTC)


def iso(v: datetime | None) -> str | None:
    """统一为秒级 UTC，避免客户端在有无小数秒之间解析失败。"""
    return None if v is None else v.astimezone(UTC).replace(microsecond=0).strftime("%Y-%m-%dT%H:%M:%SZ")


def plain(v: Any) -> Any:
    """把数据库值转成可直接 JSON 化的结构。"""
    if isinstance(v, datetime):
        return iso(v)
    if isinstance(v, UUID):
        return str(v)
    if isinstance(v, dict):
        return {k: plain(x) for k, x in v.items()}
    if isinstance(v, (list, tuple)):
        return [plain(x) for x in v]
    return v


def digest(v: Any) -> str:
    raw = v if isinstance(v, bytes) else (
        v if isinstance(v, str) else json.dumps(plain(v), sort_keys=True, ensure_ascii=False)).encode("utf-8", "surrogatepass")
    return hashlib.sha256(raw).hexdigest()


def clip(text: str, n: int) -> str:
    text = " ".join(text.split())
    return text if len(text) <= n else text[: n - 1] + "…"


def clean(text: str) -> str:
    """PostgreSQL text 不接受 NUL。"""
    return text.replace("\x00", "")
