"""检索评测。题目文件是 JSON：

{"records": [{"key": "a", "title": "…", "text": "…"}],
 "queries": [{"q": "…", "expect": "a"}, {"q": "无关问题", "expect": null}]}

有 records 时记录只放进临时表，不掺入也不读取真实数据。没有 records 时查现有记录，expect 写记录 ID 或完整标题。
两种情况都在事务内完成并整体回滚。
"""
import json
import uuid
from pathlib import Path

from . import search
from .config import get_settings
from .db import tx
from .store import reindex

TOP = 8


class _Rollback(Exception):
    pass


def _load(conn, records: list[dict]) -> dict[str, str]:
    """临时表同名遮住正式表，词频统计也只算评测记录。"""
    for t in ("items", "chunks"):
        conn.execute(f"CREATE TEMP TABLE {t} (LIKE public.{t} INCLUDING ALL) ON COMMIT DROP")
    ids = {}
    for r in records:
        ids[r["key"]] = i = str(uuid.uuid4())
        conn.execute("INSERT INTO items (id, type, title, body_text, source_kind, captured_at, timezone) "
                     "VALUES (%s, 'note', %s, %s, 'text', now(), 'UTC')", (i, r.get("title", ""), r["text"]))
        reindex(conn, i)
    if search.embed_status()[0]:
        rows = conn.execute("SELECT id, text FROM chunks").fetchall()
        vs = search.embed([r["text"] for r in rows])
        for r, v in zip(rows, vs, strict=True):
            conn.execute("UPDATE chunks SET embedding = %s, embedding_model = %s WHERE id = %s",
                         (v.tobytes(), search.embed_model(), r["id"]))
    return ids


def evaluate(path: Path, mode: str = "hybrid") -> dict:
    data = json.loads(path.read_text("utf-8"))
    semantic = mode == "hybrid" and search.embed_status()[0]
    out = {"semantic": semantic, "related": 0, "hit": 0, "first": 0, "unrelated": 0, "false": 0, "missed": [], "noisy": []}
    try:
        with tx() as conn:
            ids = _load(conn, data["records"]) if data.get("records") else None
            for case in data["queries"]:
                q, want = case["q"], case.get("expect")
                vec = search.embed([q])[0] if semantic else None
                hits = search.search(conn, q, mode=mode, qvec=vec, limit=TOP)
                if want is None:
                    out["unrelated"] += 1
                    if hits:
                        out["false"] += 1
                        out["noisy"].append(q)
                    continue
                want = ids[want] if ids else want
                out["related"] += 1
                found = [n for n, h in enumerate(hits) if want in (str(h["item_id"]), h["title"])]
                out["hit"] += bool(found)
                out["first"] += bool(found) and found[0] == 0
                if not found:
                    out["missed"].append(q)
            raise _Rollback
    except _Rollback:
        pass
    return out


def run(path: Path, mode: str = "hybrid") -> str:
    r, s = evaluate(path, mode), get_settings()
    head = f"语义检索：{search.embed_model()}，阈值 {s.embed_min_similarity}" if r["semantic"] else "仅全文检索"
    lines = [head, f"前 {TOP} 段内找到：{r['hit']} / {r['related']}", f"排第一：{r['first']} / {r['related']}",
             f"无关问题仍返回内容：{r['false']} / {r['unrelated']}"]
    lines += [f"  没找到：{q}" for q in r["missed"]] + [f"  误返回：{q}" for q in r["noisy"]]
    return "\n".join(lines)
