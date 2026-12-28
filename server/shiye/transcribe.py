"""语音转写适配器。音频先经 ffmpeg 归一化，限制协议与时长。"""
import json
import os
import re
import tempfile
import time
from pathlib import Path

from . import llm, proc, quota, usage
from .config import get_settings
from .db import multi
from .jobs import JobError, Superseded, operator_only, unbilled_status

_DOWN = "语音转写暂时不可用，录音已保存，可以稍后重试或手动输入。"


def status() -> tuple[bool, str | None]:
    s = get_settings()
    if s.stt_provider == "none":
        return False, operator_only("服务器未配置语音转写。", _DOWN)
    if s.stt_provider == "whisper_cpp":
        if not s.stt_whisper_model or not s.stt_whisper_model.is_file():
            return False, operator_only("没有找到语音模型文件。", _DOWN)
        return True, None
    if s.stt_provider == "openai_compatible":
        return (True, None) if s.stt_base_url and s.stt_model else (False, operator_only("语音转写缺少地址或模型名称。", _DOWN))
    return False, operator_only("语音转写配置无效。", _DOWN)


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


def probe_streams(path: Path, cancelled=None) -> tuple[bool, bool] | None:
    """返回 (有画面, 有声音)。音频文件的封面图不算画面。探测失败时返回 None。"""
    s = get_settings()
    ffprobe_bin = s.stt_ffmpeg_bin[:-6] + "ffprobe" if s.stt_ffmpeg_bin.endswith("ffmpeg") else "ffprobe"
    try:
        code, out, _ = proc.run(
            [ffprobe_bin, "-v", "error", "-protocol_whitelist", "file,pipe",
             "-show_entries", "stream=codec_type:stream_disposition=attached_pic", "-of", "json", str(path)],
            timeout=15, cancelled=cancelled,
        )
        streams = json.loads(out)["streams"] if code == 0 else None
    except (proc.ProcMissing, proc.ProcTimeout, ValueError, KeyError):
        return None
    except proc.ProcCancelled:
        raise Superseded from None
    if not streams:
        return None
    return (any(x.get("codec_type") == "video" and not (x.get("disposition") or {}).get("attached_pic") for x in streams),
            any(x.get("codec_type") == "audio" for x in streams))


CLOUD_MAX_BYTES = 24 * 1024 * 1024
CLOUD_CHUNK_SECONDS = 1200  # 20 分钟 @ 48k MP3 约 7 MB，远低于 OpenRouter 25 MB 单次上限


def _encode_mp3(ffmpeg_bin: str, wav: Path, mp3: Path, timeout: int, cancelled) -> tuple[Path, str, str]:
    code, _, _ = proc.run([ffmpeg_bin, "-nostdin", "-v", "error", "-protocol_whitelist", "file,pipe",
                           "-i", str(wav), "-c:a", "libmp3lame", "-b:a", "48k", str(mp3)],
                          timeout=timeout, cancelled=cancelled)
    if code == 0 and mp3.is_file() and mp3.stat().st_size > 0:
        return mp3, "audio.mp3", "audio/mpeg"
    return wav, "audio.wav", "audio/wav"


def transcribe(path: Path, cancelled=None, *, max_seconds: int | None = None, job_id=None) -> dict:
    s = get_settings()
    ok, why = status()
    if not ok:
        raise JobError("transcription_unavailable", why)
    try:
        with tempfile.TemporaryDirectory(prefix="shiye-stt-") as d:
            wav = Path(d) / "a.wav"
            cmd = [s.stt_ffmpeg_bin, "-nostdin", "-v", "error", "-protocol_whitelist", "file,pipe", "-i", str(path)]
            if max_seconds is not None:
                cmd += ["-t", str(max(1, int(max_seconds)))]
            cmd += ["-vn", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", str(wav)]
            code, _, _ = proc.run(cmd, timeout=s.stt_timeout_seconds, cancelled=cancelled)
            if code != 0 or not wav.is_file() or wav.stat().st_size < 2000:
                raise JobError("audio_invalid", "录音无法解码或时长过短。可以回听或手动输入。")
            if s.stt_provider == "whisper_cpp":
                if multi():  # 本地转写不花钱，但同样计入每月时长
                    quota.charge("transcribe", s.stt_whisper_model.stem, 0,
                                 seconds=max(0.0, (wav.stat().st_size - 44) / 32000))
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
                # 云端接口有上传体积上限（OpenRouter 为 25 MB），压成单声道 48k MP3（20 分钟约 7 MB）；超长录音按段切分后顺序转写拼接
                upload, name, mime = _encode_mp3(s.stt_ffmpeg_bin, wav, Path(d) / "a.mp3", s.stt_timeout_seconds, cancelled)
                total_seconds = max(0.0, (wav.stat().st_size - 44) / 32000)
                if upload.stat().st_size <= CLOUD_MAX_BYTES:
                    text = _cloud(upload, name, mime, total_seconds, cancelled, job_id)
                else:
                    parts: list[str] = []
                    offset = 0.0
                    idx = 0
                    while offset < total_seconds:
                        seg_wav = Path(d) / f"seg_{idx}.wav"
                        code, _, _ = proc.run(
                            [s.stt_ffmpeg_bin, "-nostdin", "-v", "error", "-protocol_whitelist", "file,pipe",
                             "-ss", f"{offset:.3f}", "-t", str(CLOUD_CHUNK_SECONDS), "-i", str(wav),
                             "-c:a", "pcm_s16le", str(seg_wav)],
                            timeout=s.stt_timeout_seconds, cancelled=cancelled,
                        )
                        if code != 0 or not seg_wav.is_file() or seg_wav.stat().st_size < 2000:
                            break
                        seg_up, seg_name, seg_mime = _encode_mp3(
                            s.stt_ffmpeg_bin, seg_wav, Path(d) / f"seg_{idx}.mp3", s.stt_timeout_seconds, cancelled)
                        seg_sec = max(0.0, (seg_wav.stat().st_size - 44) / 32000)
                        parts.append(_cloud(seg_up, seg_name, seg_mime, seg_sec, cancelled, job_id).strip())
                        offset += CLOUD_CHUNK_SECONDS
                        idx += 1
                    text = "\n".join(p for p in parts if p)
                model = s.stt_model
    except proc.ProcMissing:
        raise JobError("transcription_unavailable", operator_only("服务器缺少音频处理程序。", _DOWN)) from None
    except proc.ProcTimeout:
        raise JobError("transcription_timeout", "语音转写超时。", retryable=True) from None
    except proc.ProcCancelled:
        raise Superseded from None
    text = re.sub(r"\[(?:BLANK_AUDIO|MUSIC|音乐)\]|\((?:音乐|静音)\)", "", text)
    text = re.sub(r"(?<=[㐀-鿿，。！？、])\s*\n\s*(?=[㐀-鿿])", "", text).strip()
    if not text:
        raise JobError("no_speech", "没有识别到语音内容。可以回听或手动输入。")
    return {"text": text, "language": s.stt_language, "provider": f"{s.stt_provider}/{model}"}


def _cloud(upload: Path, name: str, mime: str, seconds: float, cancelled, job_id) -> str:
    """云端转写计入 ai_usage 与每日上限，成功、失败、取消都留记录。"""
    s = get_settings()
    estimate = seconds / 60 * quota.price("stt_price_per_minute") if multi() else 0.0
    ticket = usage.reserve(job_id, "transcribe", s.stt_provider, s.stt_model, "stt-1", estimate=estimate, seconds=seconds)
    t, code, cost, computed = time.monotonic(), "transcription_failed", None, None
    try:
        h = {"Authorization": f"Bearer {s.stt_api_key.get_secret_value()}"} if s.stt_api_key else {}
        r = llm.post(s.stt_base_url.rstrip("/") + "/audio/transcriptions", cancelled, headers=h,
                     data={"model": s.stt_model, "language": s.stt_language},
                     files={"file": (name, upload.read_bytes(), mime)}, timeout=s.stt_timeout_seconds,
                     timeout_error=("transcription_timeout", "语音转写超时。"),
                     error=("transcription_failed", "暂时连接不上语音转写服务。"))
        try:
            body = r.json()
        except ValueError:
            body = None
        cost = usage.cost_of(body)
        if unbilled_status(r.status_code):
            computed = 0.0
        if r.status_code >= 400:
            raise JobError("transcription_failed", "语音转写服务返回错误。", retryable=r.status_code >= 500 or
                           r.status_code == 429)
        if body is None:
            raise JobError("transcription_failed", "语音转写服务返回错误。", retryable=True)
        if not isinstance(body, dict) or not isinstance(body.get("text"), str):
            # 部分上游把错误（如单次时长超限）包在 200 响应体里，不当作网络问题反复重试
            raise JobError("transcription_failed", "语音转写服务返回错误。")
        code = None
        return body["text"]
    except JobError as e:
        code = e.code
        if e.unbilled:
            computed = 0.0
        raise
    except proc.ProcCancelled:
        code = "cancelled"
        raise
    finally:
        usage.record(ticket, error_code=code, latency_ms=int((time.monotonic() - t) * 1000), model=s.stt_model,
                     audio_seconds=seconds, cost=cost, computed=computed)
