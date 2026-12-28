"""全文与语义检索。"""
import math
import threading
import time
from functools import lru_cache

import httpx
import numpy as np

from . import llm, quota, usage
from .config import get_settings
from .db import multi
from .jobs import JobError, Superseded, operator_only, unbilled_status
from .textindex import query_tokens, term_weight, tokens
from .util import clip, iso

FIELD_WEIGHT = {"title": 1.3, "note": 1.1, "body": 1.1, "snapshot": 1.0, "transcript": 1.0, "attachment": 1.0, "message": 0.9, "analysis": 0.8}
_lock = threading.Lock()
QUERY_COOLDOWN = 60
_down_until = 0.0


# ---------- 向量 ----------
def embed_status() -> tuple[bool, str | None]:
    s = get_settings()
    if s.embed_provider == "none":
        return False, "未配置向量模型，仅使用全文检索。"
    if s.embed_provider == "fastembed":
        try:
            import fastembed  # noqa: F401
        except ImportError:
            return False, operator_only("服务器缺少向量组件，仅使用全文检索。", "语义检索暂时不可用，仅使用全文检索。")
        return True, None
    if s.embed_provider == "openai_compatible" and s.embed_base_url and s.embed_model:
        return True, None
    return False, operator_only("向量模型配置无效，仅使用全文检索。", "语义检索暂时不可用，仅使用全文检索。")


def embed_model() -> str:
    s = get_settings()
    return s.embed_model or ("BAAI/bge-small-zh-v1.5" if s.embed_provider == "fastembed" else "")


@lru_cache(maxsize=1)
def _fast(name: str):
    from fastembed import TextEmbedding
    return TextEmbedding(name, cache_dir=str(get_settings().data_dir / "models"))


def _rejected_cost(e: Exception) -> float | None:
    """明确没有计费时返回应记的费用（通常是 0），否则返回 None 保留估价。"""
    if isinstance(e, llm.NOT_SENT):
        return 0.0
    if isinstance(e, httpx.HTTPStatusError) and unbilled_status(e.response.status_code):
        try:
            return usage.cost_of(e.response.json()) or 0.0
        except ValueError:
            return 0.0
    return None


def embed(texts: list[str]) -> list[np.ndarray]:
    s = get_settings()
    entry = None
    if multi() and s.embed_provider == "openai_compatible":  # 付费接口：先占额度
        price = quota.price("embed_price_input")
        entry = quota.charge("embed", embed_model(), sum(map(len, texts)) * price / 1_000_000)
    try:
        if s.embed_provider == "fastembed":
            with _lock:
                vs = [np.asarray(v, np.float32) for v in _fast(embed_model()).embed(texts)]
        else:
            h = {"Authorization": f"Bearer {s.embed_api_key.get_secret_value()}"} if s.embed_api_key else {}
            r = httpx.post(s.embed_base_url.rstrip("/") + "/embeddings", headers=h, timeout=60,
                           json={"model": embed_model(), "input": texts})
            r.raise_for_status()
            body = r.json()
            if entry is not None:
                n = (body.get("usage") or {}).get("prompt_tokens")
                cost = usage.cost_of(body)
                quota.settle(entry, cost=cost if cost is not None else (n * price / 1_000_000 or None) if isinstance(n, int) else None)
            vs = [np.asarray(d["embedding"], np.float32) for d in sorted(body["data"], key=lambda d: d["index"])]
    except Exception as e:
        if entry is not None and (rejected := _rejected_cost(e)) is not None:
            quota.settle(entry, cost=rejected)
        raise JobError("embedding_failed", "向量模型暂时不可用。", retryable=True) from e
    return [v / (np.linalg.norm(v) or 1) for v in vs]


# ---------- 检索 ----------
def search(conn, q: str, *, mode: str = "hybrid", item_type: str | None = None, archived: str = "all", limit: int = 20,
           item_ids=None, exclude=None, fields: list[str] | None = None, qvec=None, user_only: bool = False, min_cover: float = 0.2,
           min_similarity: float | None = None, for_model: bool = False) -> list[dict]:
    """qvec 由调用方在事务外预先计算，为 None 时只用全文。for_model 为 True 时不取等待重新确认处理范围的记录。"""
    where, args = ["i.deleted_at IS NULL", "NOT i.storage_only"], {}
    if for_model:
        from .consent import scope

        where.append("(i.processing_scope IS NULL OR i.processing_scope = %(scope)s)")
        args["scope"] = scope()
    if item_type:
        where.append("i.type = %(t)s")
        args["t"] = item_type
    if archived != "all":
        where.append("i.archived = %(a)s")
        args["a"] = archived == "true"
    if item_ids is not None:
        where.append("i.id = ANY(%(ids)s)")
        args["ids"] = list(item_ids)
    if exclude is not None:
        where.append("i.id <> ALL(%(ex)s)")
        args["ex"] = list(exclude)
    if fields:
        where.append("c.field = ANY(%(f)s)")
        args["f"] = fields
    if user_only:  # 智能体的旧回复不能当作依据
        where.append("(c.message_id IS NULL OR EXISTS (SELECT 1 FROM messages m WHERE m.id = c.message_id AND m.role = 'user'))")
    base = f"FROM chunks c JOIN items i ON i.id = c.item_id WHERE {' AND '.join(where)}"
    cols = "c.*, i.type item_type, i.title, i.archived, i.captured_at"
    hits: dict[int, dict] = {}
    terms = query_tokens(q)
    if mode != "semantic" and terms:
        tsq = " | ".join("'" + t.replace("'", "''") + "'" for t in terms)
        total = conn.execute("SELECT count(*) n FROM chunks").fetchone()["n"] or 1
        df = {t: conn.execute("SELECT count(*) n FROM chunks WHERE tsv @@ %s::tsquery", ("'" + t.replace("'", "''") + "'",)
                              ).fetchone()["n"] for t in terms[:40]}
        idf = {t: math.log(1 + total / (1 + n)) * term_weight(t) for t, n in df.items()}
        norm = sum(idf.values()) or 1
        rows = conn.execute(f"SELECT {cols} {base} AND c.tsv @@ %(q)s::tsquery ORDER BY ts_rank(c.tsv, %(q)s::tsquery) DESC "
                            "LIMIT 400", args | {"q": tsq}).fetchall()
        for r in rows:
            have = set(tokens(r["text"])) | (set(tokens(r["title"])) if r["field"] != "title" else set())
            own = set(tokens(r["text"]))
            cover = sum(idf[t] * (1 if t in own else 0.3) for t in idf if t in have) / norm
            if q.strip().lower() in r["text"].lower():
                cover = min(1.0, cover + 0.2)
            r["score"], r["cover"], r["matched_by"] = cover * FIELD_WEIGHT[r["field"]], cover, ["fulltext"]
            if cover >= min_cover:
                hits[r["id"]] = r
    if mode != "fulltext" and qvec is not None:
        floor = get_settings().embed_min_similarity if min_similarity is None else min_similarity
        rows = conn.execute(f"SELECT c.id, c.embedding {base} AND c.embedding_model = %(m)s", args | {"m": embed_model()}).fetchall()
        rows = [r for r in rows if len(r["embedding"]) == qvec.nbytes]
        if rows:
            sims = np.frombuffer(b"".join(r["embedding"] for r in rows), np.float32).reshape(len(rows), -1) @ qvec
            top = [(rows[i]["id"], float(sims[i])) for i in np.argsort(-sims)[:100] if sims[i] >= floor]
            full = {r["id"]: r for r in conn.execute(f"SELECT {cols} {base} AND c.id = ANY(%(c)s)",
                                                     args | {"c": [i for i, _ in top]})}
            for cid, sim in top:
                # 把高于阈值的部分映射到 0–1，与词项覆盖率可比
                sem = (sim - floor) / (1 - floor)
                if cid in hits:
                    hits[cid]["matched_by"].append("semantic")
                    hits[cid]["score"] = max(hits[cid]["score"], sem) + 0.2 * min(hits[cid]["score"], sem)
                    hits[cid]["sem"] = sim
                elif cid in full:
                    hits[cid] = full[cid] | {"score": sem, "cover": 0.0, "sem": sim, "matched_by": ["semantic"]}
    ranked = sorted(hits.values(), key=lambda r: (-r["score"], -r["captured_at"].timestamp()))
    out, per = [], {}
    for r in ranked:
        if per.get(r["item_id"], 0) < 3:
            per[r["item_id"]] = per.get(r["item_id"], 0) + 1
            out.append(r)
    return out[:limit]


def query_vector(q: str):
    """查询向量。模型出错后冷却一段时间直接走全文，避免每次搜索都卡住；后台建向量另按任务重试。"""
    global _down_until
    ok, _ = embed_status()
    if not ok or time.monotonic() < _down_until:
        return None
    try:
        return embed([q])[0]
    except (quota.QuotaExceeded, Superseded):  # 只关这个人的语义检索，全文检索照常，也不进入全站冷却
        return None
    except JobError:
        _down_until = time.monotonic() + QUERY_COOLDOWN
        return None


def hit_json(r: dict, q: str) -> dict:
    text, terms = r["text"], query_tokens(q)
    pos = min((p for t in terms if (p := text.lower().find(t)) >= 0), default=0)
    a = max(0, pos - 40)
    return {"item_id": str(r["item_id"]), "item_type": r["item_type"], "title": r["title"], "archived": r["archived"],
            "field": r["field"], "snapshot_id": r["snapshot_id"] and str(r["snapshot_id"]), "paragraph_id": r["paragraph_id"],
            "section_index": r["section_index"], "message_id": r["message_id"] and str(r["message_id"]),
            "snippet": ("…" if a else "") + clip(text[a:], 160), "matched_by": r["matched_by"],
            "score": round(min(1.0, r["score"]), 3), "captured_at": iso(r["captured_at"])}
