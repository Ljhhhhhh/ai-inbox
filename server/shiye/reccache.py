"""识别结果（配图、画面、语音转写）的 24 小时加密暂存。

只为重新提炼时免去重复识图和转写。不进检索、接口和导出；按条目隔离，删除记录时立即清除。
密钥只来自 SHIYE_CACHE_KEY 或 data_dir 中 0600 的密钥文件，不进数据库和日志。
任何读写问题都按未命中处理，不让任务失败。
"""
import base64
import hashlib
import json
import logging
import os
import re
import tempfile
from urllib.parse import parse_qs, urlsplit

from cryptography.fernet import Fernet, InvalidToken

from .config import get_settings
from .db import tx, write
from .jobs import Superseded, fence

log = logging.getLogger("shiye.reccache")

TTL_HOURS = 24
KEY_FILE = "cache.key"
_ID_PARAMS = ("video_id", "file_id", "item_id", "id")


def _derive(secret: str) -> Fernet:
    return Fernet(base64.urlsafe_b64encode(hashlib.sha256(secret.encode()).digest()))


def _file_key() -> str:
    """首次使用时生成。先写临时文件再 link，api 与 worker 同时启动时只有一个胜出，读到的都是完整密钥。"""
    d = get_settings().data_dir
    path = d / KEY_FILE
    for _ in range(2):
        try:
            if value := path.read_text("ascii").strip():
                return value
            path.unlink(missing_ok=True)  # 空文件等同于没有密钥
        except FileNotFoundError:
            pass
        d.mkdir(parents=True, exist_ok=True, mode=0o700)
        fd, tmp = tempfile.mkstemp(dir=d, prefix=".cache-key-")  # mkstemp 默认 0600
        try:
            with os.fdopen(fd, "w", encoding="ascii") as f:
                f.write(Fernet.generate_key().decode())
            try:
                os.link(tmp, path)
            except FileExistsError:
                pass
        finally:
            os.unlink(tmp)
    return path.read_text("ascii").strip()


def _fernet() -> Fernet:
    env = get_settings().cache_key
    return _derive((env.get_secret_value() if env else "") or _file_key())


def media_id(url: str) -> str:
    """CDN 链接的主机、签名参数和过期路径会变，只取能认出同一媒体的部分。"""
    u = urlsplit(url)
    last = next((s for s in reversed(u.path.split("/")) if s), "")
    q = parse_qs(u.query)
    ids = [f"{k}={q[k][0]}" for k in _ID_PARAMS if q.get(k)]
    return "|".join([re.split(r"[!~]", last)[0], *ids])


def key_for(kind: str, *parts) -> str:
    return hashlib.sha256(json.dumps([kind, *parts], ensure_ascii=False).encode()).hexdigest()


def get(item_id, key: str) -> dict | None:
    if not item_id:
        return None
    try:
        with tx() as conn:
            r = conn.execute("SELECT payload FROM recognition_cache WHERE item_id = %s AND cache_key = %s AND expires_at > now()",
                             (item_id, key)).fetchone()
        if not r:
            return None
        try:
            # 绑定条目与缓存键，密文被挪到别处也无法使用
            d = json.loads(_fernet().decrypt(bytes(r["payload"])))
            if d["item"] != str(item_id) or d["key"] != key:
                raise ValueError
            return d["value"]
        except (InvalidToken, ValueError, KeyError, TypeError):
            with tx() as conn:
                conn.execute("DELETE FROM recognition_cache WHERE item_id = %s AND cache_key = %s", (item_id, key))
            return None
    except Exception as e:
        log.warning("recognition cache read skipped type=%s", type(e).__name__)
        return None


def put(job: dict | None, kind: str, key: str, value: dict) -> None:
    """只缓存成功结果。写入前确认任务仍有效、记录未删除。"""
    if not job or not job.get("item_id"):
        return
    item_id = job["item_id"]
    try:
        token = _fernet().encrypt(json.dumps({"item": str(item_id), "key": key, "value": value}, ensure_ascii=False).encode())
        with write() as conn:
            fence(conn, job)
            conn.execute(
                """INSERT INTO recognition_cache (item_id, cache_key, kind, payload, expires_at)
                   SELECT id, %s, %s, %s, now() + make_interval(hours => %s) FROM items WHERE id = %s AND deleted_at IS NULL
                   ON CONFLICT (item_id, cache_key) DO UPDATE SET payload = excluded.payload, expires_at = excluded.expires_at,
                     created_at = now()""", (key, kind, token, TTL_HOURS, item_id))
    except Superseded:
        raise
    except Exception as e:
        log.warning("recognition cache write skipped type=%s", type(e).__name__)
