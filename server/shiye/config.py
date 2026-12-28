"""运行配置。全部来自 SHIYE_ 前缀的环境变量，密钥不写日志。"""
import ipaddress
from functools import lru_cache
from pathlib import Path
from typing import Literal

from pydantic import Field, SecretStr, field_validator, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

ROOT = Path(__file__).resolve().parent.parent
REASONING_EFFORTS = ("", "none", "minimal", "low", "medium", "high", "xhigh", "max")


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="SHIYE_", env_file=None, extra="ignore")

    database_url: SecretStr = SecretStr("postgresql://127.0.0.1:18742/shiye")
    data_dir: Path = ROOT / ".run" / "data"
    public_base_url: str = "http://127.0.0.1:18741"
    host: str = "127.0.0.1"
    port: int = 18741
    admin_token: SecretStr | None = None
    multi_user: bool = False  # 每个用户一个 schema，见 README
    mcp_enabled: bool = False
    # 只信这些直连地址传来的 X-Forwarded-For，逗号分隔的 IP 或网段；默认不信任
    trusted_proxies: str = ""

    # 邮箱登录（多用户模式）。强制 TLS：tls 连上即加密，starttls 升级失败就放弃
    smtp_host: str = ""
    smtp_port: int = 465
    smtp_security: Literal["tls", "starttls"] = "tls"
    smtp_username: str = ""
    smtp_password: SecretStr | None = None
    smtp_from: str = ""
    smtp_ca_file: Path | None = None  # 自签证书的邮件中继才需要
    login_email_format: Literal["plain", "html"] = "plain"
    login_email_interval_seconds: int = 60
    login_email_hourly: int = 5
    login_email_daily: int = 10  # 自然日；也限住了持续猜码的次数
    login_ip_hourly: int = 20
    login_daily: int = 200

    # 多用户模式的费用上限与单价（美元）。启用了付费服务就必须配对应单价
    site_monthly_budget_usd: float = Field(20, ge=0)
    ai_price_input: float | None = Field(None, ge=0)  # 每百万 token
    ai_price_output: float | None = Field(None, ge=0)
    vision_price_input: float | None = Field(None, ge=0)  # 识图模型与 AI 模型不同时必填
    vision_price_output: float | None = Field(None, ge=0)
    stt_price_per_minute: float | None = Field(None, ge=0)
    social_price_per_call: float | None = Field(None, ge=0)
    embed_price_input: float | None = Field(None, ge=0)  # 每百万 token
    ai_max_output_tokens: int = Field(16000, ge=256)  # 多用户模式随请求发送，限住单次费用
    pairing_ttl_minutes: int = 10
    trash_hours: float = 24
    max_attachment_bytes: int = 200 * 1024 * 1024
    log_level: str = "INFO"

    # 智能体：none / grok_cli / pi_cli / openai_compatible
    ai_provider: str = "none"
    ai_model: str = ""
    ai_base_url: str = ""
    ai_api_key: SecretStr | None = None
    ai_inference_location: str = ""
    ai_timeout_seconds: int = 180
    ai_reasoning_effort: str = "low"  # 仅 CLI 适配器使用，空值沿用模型默认
    ai_max_input_chars: int = 60000
    ai_max_calls_per_day: int = 300
    grok_bin: str = "grok"
    grok_home: Path | None = None  # 只含登录凭据的独立 GROK_HOME，避免加载个人钩子与记忆
    pi_bin: str = "pi"
    pi_agent_dir: Path | None = None
    skills_dir: Path = ROOT / "skills"

    # 多模态识图：auto（默认复用支持图片的 ai_provider）/ none / openai_compatible / pi_cli
    vision_provider: str = "auto"
    vision_model: str = ""
    vision_base_url: str = ""
    vision_api_key: SecretStr | None = None
    # 仅识图请求使用，且只对 openai_compatible 生效；空值不发送任何参数。none 表示关闭思考（OpenRouter 写法）
    vision_reasoning_effort: str = ""

    # 转写：none / whisper_cpp / openai_compatible
    stt_provider: str = "none"
    stt_whisper_bin: str = "whisper-cli"
    stt_whisper_model: Path | None = None
    stt_ffmpeg_bin: str = "ffmpeg"
    stt_base_url: str = ""
    stt_api_key: SecretStr | None = None
    stt_model: str = ""
    stt_language: str = "zh"
    stt_timeout_seconds: int = 600

    # 向量：none / fastembed / openai_compatible
    embed_provider: str = "none"
    embed_model: str = ""
    embed_base_url: str = ""
    embed_api_key: SecretStr | None = None
    # 余弦相似度阈值，按场景分开：搜索宁可少点杂讯，问答放宽后由模型判断能否回答，关联要避免牵强
    embed_min_similarity: float = 0.45
    embed_ask_min_similarity: float = 0.40
    embed_relation_min_similarity: float = 0.50

    # 抓取
    fetch_timeout_seconds: float = 20
    fetch_max_bytes: int = 8 * 1024 * 1024
    fetch_proxy: str = ""  # 只对 fetch_proxy_hosts 中的主机使用，其余仍直连并校验 IP
    fetch_proxy_hosts: str = "publish.x.com,publish.twitter.com,api.github.com,api.fxtwitter.com"
    fetch_allow_private_hosts: str = ""  # 逗号分隔的 host:port，仅用于本地测试夹具
    github_api_base: str = "https://api.github.com"
    github_token: SecretStr | None = None

    # 社媒解析（免费直连优先 + TikHub 统一兜底）
    social_fxtwitter_enabled: bool = True
    social_fxtwitter_base_url: str = "https://api.fxtwitter.com"
    social_ytdlp_enabled: bool = True
    social_ytdlp_bin: str = "yt-dlp"
    social_provider: str = "none"  # none / tikhub
    tikhub_api_key: SecretStr | None = None
    tikhub_base_url: str = "https://api.tikhub.io"
    social_timeout_seconds: float = 25
    social_max_calls_per_day: int = 100
    social_cache_ttl_hours: int = 24
    social_fetch_media: bool = True
    social_max_images: int = 20
    social_image_concurrency: int = 3
    social_max_image_bytes: int = 10 * 1024 * 1024
    social_max_audio_bytes: int = 100 * 1024 * 1024
    social_max_audio_seconds: int = 1200
    social_media_concurrency: int = 2
    # 识别结果 24 小时加密暂存的密钥；不设置时在 data_dir 生成 cache.key
    cache_key: SecretStr | None = None

    # 知识库
    obsidian_vault: Path | None = None
    obsidian_folder: str = "拾页"
    basic_memory_bin: str = "basic-memory"
    basic_memory_project: str = ""
    basic_memory_config_dir: Path | None = None
    basic_memory_folder: str = "shiye"

    worker_concurrency: int = 3
    worker_poll_seconds: float = 0.5
    job_lease_seconds: int = 60
    retry_base_seconds: float = 15
    reminder_grace_seconds: int = 300

    @field_validator("vision_reasoning_effort")
    @classmethod
    def _effort(cls, v: str) -> str:
        v = v.strip().lower()
        if v not in REASONING_EFFORTS:
            raise ValueError("SHIYE_VISION_REASONING_EFFORT 只能是空值或 " + " / ".join(REASONING_EFFORTS[1:]))
        return v

    @field_validator("trusted_proxies")
    @classmethod
    def _proxies(cls, v: str) -> str:
        for part in v.split(","):
            if part.strip():
                ipaddress.ip_network(part.strip(), strict=False)
        return v

    def trusted_networks(self) -> list:
        return [ipaddress.ip_network(p.strip(), strict=False) for p in self.trusted_proxies.split(",") if p.strip()]

    @model_validator(mode="after")
    def _multi(self):
        if not self.multi_user:
            return self
        bad = [f"SHIYE_{k.upper()}（会写入服务器本机目录）" for k in ("obsidian_vault", "basic_memory_project") if getattr(self, k)]
        bad += [f"SHIYE_{k.upper()}={v}（使用运营者个人登录）" for k in ("ai_provider", "vision_provider", "stt_provider", "embed_provider")
                if (v := getattr(self, k)) in ("grok_cli", "pi_cli")]
        if bad:
            raise ValueError("多用户模式不能使用：" + "、".join(bad))
        return self


@lru_cache
def get_settings() -> Settings:
    return Settings()
