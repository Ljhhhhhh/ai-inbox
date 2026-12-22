"""从本地视频文件抽取关键画面：时间上均匀分布，优先场景变化处，去掉几乎相同的帧。

ffmpeg 只读已落地的本地文件，协议限定 file,pipe。
"""
import math
import time
from pathlib import Path

import numpy as np
from PIL import Image

from . import proc
from .config import get_settings
from .jobs import JobError, Superseded

MAX_FRAMES = 6
_CANDIDATES = 36
_SCALE = "scale=w='min(1280,iw)':h='min(1280,ih)':force_original_aspect_ratio=decrease"


def _ffmpeg(args: list[str], *, deadline: float, cancelled) -> int:
    if cancelled is not None and cancelled.is_set():
        raise Superseded
    left = deadline - time.monotonic()
    if left <= 0:
        raise JobError("timeout", "读取视频画面超时。", retryable=True)
    try:
        code, _, _ = proc.run([get_settings().stt_ffmpeg_bin, "-nostdin", "-v", "error", "-protocol_whitelist", "file,pipe", *args],
                              timeout=left, cancelled=cancelled)
    except proc.ProcMissing:
        raise JobError("unsupported_content", "服务器缺少视频处理程序。") from None
    except proc.ProcTimeout:
        raise JobError("timeout", "读取视频画面超时。", retryable=True) from None
    except proc.ProcCancelled:
        raise Superseded from None
    return code


def _signature(path: Path) -> np.ndarray:
    with Image.open(path) as im:
        return np.asarray(im.convert("L").resize((96, 96)), np.int16)


def _changed(a: np.ndarray, b: np.ndarray) -> float:
    """明显变化的像素占比。压缩噪声很少超过 24 级，字幕和代码行的变化会超过。"""
    return float((np.abs(a - b) > 24).mean())


def select(signatures: list[np.ndarray], limit: int = MAX_FRAMES, same: float = 0.004) -> list[int]:
    """返回选中的下标（按时间顺序）。先在每个时间段里取变化最大的一帧，有余量再补差异最大的。"""
    n = len(signatures)
    if not n:
        return []
    motion = [1.0] + [_changed(signatures[i - 1], signatures[i]) for i in range(1, n)]
    chosen: list[int] = []

    def distance(i: int) -> float:
        return min((_changed(signatures[i], signatures[j]) for j in chosen), default=1.0)

    for part in np.array_split(np.arange(n), min(limit, n)):
        best = max(part, key=lambda i: motion[i])
        i = int(best if motion[best] > same else part[len(part) // 2])
        if distance(i) > same:
            chosen.append(i)
    while len(chosen) < limit:
        rest = [(distance(i), i) for i in range(n) if i not in chosen]
        if not rest or max(rest)[0] <= same:
            break
        chosen.append(max(rest)[1])
    return sorted(chosen)


def extract(video: Path, out: Path, duration: float | None, *, cancelled=None) -> list[tuple[float, Path]]:
    """返回 [(大致秒数, 帧图片路径)]，最多 MAX_FRAMES 张。"""
    deadline = time.monotonic() + get_settings().stt_timeout_seconds
    shots: list[tuple[float, Path]] = []
    if duration:
        n = min(_CANDIDATES, max(1, math.ceil(duration * 2)))
        for k in range(n):
            t = k * duration / n  # 从 0 开始，极短视频也能取到首帧
            p = out / f"frame_{k:02d}.jpg"
            _ffmpeg(["-ss", f"{t:.3f}", "-i", str(video), "-frames:v", "1", "-an", "-vf", _SCALE, "-q:v", "3", str(p)],
                    deadline=deadline, cancelled=cancelled)
            if p.is_file() and p.stat().st_size:
                shots.append((t, p))
    else:
        _ffmpeg(["-i", str(video), "-an", "-vf", f"fps=1/2,{_SCALE}", "-frames:v", str(_CANDIDATES), "-q:v", "3",
                 str(out / "frame_%02d.jpg")], deadline=deadline, cancelled=cancelled)
        shots = [(k * 2.0, p) for k, p in enumerate(sorted(out.glob("frame_*.jpg")))]
    if not shots:
        raise JobError("unsupported_content", "无法从视频中读取画面。")
    return [shots[i] for i in select([_signature(p) for _, p in shots])]
