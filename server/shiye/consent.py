"""处理授权范围。指纹随任一外部处理的提供方、模型或地址变化；带范围的记录只在指纹一致时外发。"""
import hashlib
import json
from urllib.parse import urlsplit

from .config import get_settings
from .jobs import JobError

CLOUD = {"grok_cli": "xAI 云端", "pi_cli": "由 Pi 配置的模型提供方"}
CHANGED = "processing_scope_changed"


class ScopeChanged(JobError):
    def __init__(self):
        super().__init__(CHANGED, "服务器的处理方式已变化，确认后可继续处理。")

    def info(self) -> dict:
        return super().info() | {"retryable": True}


def _address(url: str) -> str:
    """去掉账号和查询串，密钥不进指纹，也不展示。"""
    p = urlsplit(url.strip())
    return f"{p.scheme}://{p.hostname or ''}{':' + str(p.port) if p.port else ''}{p.path.rstrip('/')}" if p.scheme else url.strip()


def _place(provider: str, url: str, stated: str = "") -> str:
    if stated:
        return stated
    if provider == "openai_compatible":
        return f"由服务器配置的地址 {urlsplit(url).hostname or ''}".strip()
    return CLOUD.get(provider, "本服务器")


def _configured() -> list[tuple[dict, list]]:
    """(给用户看的说明, 只进指纹的配置)。"""
    s = get_settings()
    out = []

    def add(purpose, provider, model, location, data_sent, *extra):
        out.append(({"purpose": purpose, "provider": provider, "model": model or None, "location": location,
                     "data_sent": data_sent}, list(extra)))

    remote = "openai_compatible"
    if s.ai_provider != "none":
        add("analysis", s.ai_provider, s.ai_model, _place(s.ai_provider, s.ai_base_url, s.ai_inference_location),
            "这条记录的正文与对话，个人背景设置，以及按任务选取的少量相关片段",
            _address(s.ai_base_url) if s.ai_provider == remote else str(s.pi_agent_dir or ""))
    vision = s.vision_provider
    if vision == "auto":
        vision = s.ai_provider if s.ai_provider in (remote, "pi_cli") else "none"
    if vision != "none":
        url = s.vision_base_url or s.ai_base_url
        add("vision", vision, s.vision_model or s.ai_model, _place(vision, url, s.ai_inference_location),
            "图片附件、帖文配图和视频画面", _address(url) if vision == remote else str(s.pi_agent_dir or ""))
    if s.stt_provider != "none":
        local = s.stt_whisper_model.stem if s.stt_whisper_model else ""
        add("transcription", s.stt_provider, s.stt_model or local, _place(s.stt_provider, s.stt_base_url),
            "录音" if s.stt_provider == remote else None, _address(s.stt_base_url) if s.stt_provider == remote else "")
    if s.embed_provider != "none":
        add("embedding", s.embed_provider, s.embed_model, _place(s.embed_provider, s.embed_base_url),
            "记录片段和检索词" if s.embed_provider == remote else None,
            _address(s.embed_base_url) if s.embed_provider == remote else "")
    add("link_fetch", s.social_provider if s.social_provider != "none" else "direct", None, "链接所在网站及解析服务", "链接地址",
        _address(s.tikhub_base_url) if s.social_provider == "tikhub" else "",
        _address(s.social_fxtwitter_base_url) if s.social_fxtwitter_enabled else "", s.social_ytdlp_enabled,
        s.social_fetch_media, _address(s.fetch_proxy), _address(s.github_api_base))
    return out


def scope() -> str:
    raw = json.dumps([[d["purpose"], d["provider"], d["model"], extra] for d, extra in _configured()], ensure_ascii=False)
    return hashlib.sha256(raw.encode()).hexdigest()[:16]


def providers() -> list[dict]:
    return [d for d, _ in _configured()]


def held(conn, kind: str, item_id=None, entity_id=None) -> bool:
    """记录、消息或提问的同意范围与当前配置不一致。"""
    agreed = []
    if item_id:
        agreed += conn.execute("SELECT processing_scope FROM items WHERE id = %s", (item_id,)).fetchall()
    if kind == "reply":
        agreed += conn.execute("SELECT processing_scope FROM messages WHERE id = %s", (entity_id,)).fetchall()
    if kind == "question":
        agreed += conn.execute("SELECT processing_scope FROM questions WHERE id = %s", (entity_id,)).fetchall()
    return any(r["processing_scope"] and r["processing_scope"] != scope() for r in agreed)


def require_current(value: str | None, required: bool) -> None:
    """对话与提问的请求：ios 设备必须带当前范围。"""
    from .errors import ApiError

    if (required or value) and value != scope():
        raise ApiError(409, CHANGED, "服务器的处理方式已变化，请重新确认后再发送。")
