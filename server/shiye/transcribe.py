"""语音转写适配器。音频先经 ffmpeg 归一化，限制协议与时长。"""
import os
import re
import tempfile
from pathlib import Path

import httpx

from . import proc
from .config import get_settings
from .jobs import JobError, Superseded


def status() -> tuple[bool, str | None]:
    s = get_settings()
    if s.stt_provider == "none":
        return False, "服务器未配置语音转写。"
    if s.stt_provider == "whisper_cpp":
        if not s.stt_whisper_model or not s.stt_whisper_model.is_file():
            return False, "没有找到语音模型文件。"
        return True, None
    if s.stt_provider == "openai_compatible":
        return (True, None) if s.stt_base_url and s.stt_model else (False, "语音转写缺少地址或模型名称。")
    return False, "语音转写配置无效。"


def probe_duration(path: Path, cancelled=None) -> float | None:
    """用 ffprobe 本地探测音视频时长（秒），仅允许 file/pipe 协议。探测失败时返回 None。"""
    s = get_settings()
    ffprobe_bin = s.stt_ffmpeg_bin[:-6] + "ffprobe" if s.stt_ffmpeg_bin.endswith("ffmpeg") else "ffprobe"
    try:
        code, out, _ = proc.run(
            [ffprobe_bin, "-v", "error", "-protocol_whitelist", "file,pipe",
             "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", str(path)],
            timeout=15, cancelled=cancelled,
        )
    except (proc.ProcMissing, proc.ProcTimeout):
        return None
    except proc.ProcCancelled:
        raise Superseded from None
    if code != 0:
        return None
    try:
        dur = float(out.strip())
        return dur if dur > 0 else None
    except ValueError:
        return None


def transcribe(path: Path, cancelled=None, *, max_seconds: int = 7200) -> dict:
    s = get_settings()
    ok, why = status()
    if not ok:
        raise JobError("transcription_unavailable", why)
    limit_sec = str(max(1, int(max_seconds)))
    try:
        with tempfile.TemporaryDirectory(prefix="shiye-stt-") as d:
            wav = Path(d) / "a.wav"
            code, _, _ = proc.run([s.stt_ffmpeg_bin, "-nostdin", "-v", "error", "-protocol_whitelist", "file,pipe",
                                   "-i", str(path), "-t", limit_sec, "-vn", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le",
                                   str(wav)], timeout=s.stt_timeout_seconds, cancelled=cancelled)
            if code != 0 or not wav.is_file() or wav.stat().st_size < 2000:
                raise JobError("audio_invalid", "录音无法解码或时长过短。可以回听或手动输入。")
            if s.stt_provider == "whisper_cpp":
                # 简体提示词可稳定输出字形和标点
                code, _, _ = proc.run(
                    [s.stt_whisper_bin, "-m", str(s.stt_whisper_model), "-l", s.stt_language, "-t",
                     str(min(8, os.cpu_count() or 4)), "-nt", "-np", "-sns", "-otxt", "-of", f"{d}/out",
                     "--prompt", "以下是普通话的句子，使用简体中文和标点。", str(wav)],
                    timeout=s.stt_timeout_seconds, cancelled=cancelled)
                out = Path(d) / "out.txt"
                if code != 0 or not out.is_file():
                    raise JobError("transcription_failed", "语音转写失败。可以重试或手动输入。", retryable=True)
                text, model = out.read_text("utf-8", "replace"), s.stt_whisper_model.stem
            else:
                h = {"Authorization": f"Bearer {s.stt_api_key.get_secret_value()}"} if s.stt_api_key else {}
                with wav.open("rb") as f:
                    r = httpx.post(s.stt_base_url.rstrip("/") + "/audio/transcriptions", headers=h,
                                   data={"model": s.stt_model, "language": s.stt_language},
                                   files={"file": ("audio.wav", f, "audio/wav")}, timeout=s.stt_timeout_seconds)
                if r.status_code >= 400:
                    raise JobError("transcription_failed", "语音转写服务返回错误。", retryable=r.status_code >= 500 or
                                   r.status_code == 429)
                text, model = r.json()["text"], s.stt_model
    except proc.ProcMissing:
        raise JobError("transcription_unavailable", "服务器缺少音频处理程序。") from None
    except proc.ProcTimeout:
        raise JobError("transcription_timeout", "语音转写超时。", retryable=True) from None
    except proc.ProcCancelled:
        raise Superseded from None
    except (httpx.HTTPError, KeyError, ValueError):
        raise JobError("transcription_failed", "暂时连接不上语音转写服务。", retryable=True) from None
    text = re.sub(r"\[(?:BLANK_AUDIO|MUSIC|音乐)\]|\((?:音乐|静音)\)", "", text)
    text = re.sub(r"(?<=[㐀-鿿，。！？、])\s*\n\s*(?=[㐀-鿿])", "", text).strip()
    if not text:
        raise JobError("no_speech", "没有识别到语音内容。可以回听或手动输入。")
    return {"text": text, "language": s.stt_language, "provider": f"{s.stt_provider}/{model}"}
