"""分场景阈值、查询冷却和评测命令。向量是假的，不加载模型。"""
import threading
from pathlib import Path

import numpy as np
import pytest

from shiye import evalsearch, processing, search
from shiye.config import get_settings
from shiye.db import tx, write
from shiye.jobs import JobError, enqueue


@pytest.fixture
def vectors(monkeypatch):
    """打开语义检索，记录每次送去算向量的文本。"""
    seen: list[str] = []

    def fake(texts):
        seen.extend(texts)
        return [np.array([1, 0], np.float32) for _ in texts]

    monkeypatch.setattr(get_settings(), "embed_provider", "openai_compatible")
    monkeypatch.setattr(get_settings(), "embed_base_url", "http://unused")
    monkeypatch.setattr(get_settings(), "embed_model", "t")
    monkeypatch.setattr(search, "embed", fake)
    monkeypatch.setattr(search, "_down_until", 0.0)
    return seen


def _embed(item_id):
    with write() as c:
        c.execute("DELETE FROM jobs WHERE kind = 'embed'")
        enqueue(c, "embed", item_id=item_id, entity_id=item_id)
        job = c.execute("UPDATE jobs SET state = 'running', worker_id = 'w', lease_until = now() + interval '1 min' "
                        "WHERE kind = 'embed' RETURNING *").fetchone()
    processing.run_embed(job, threading.Event())


def _chunks(item_id):
    with tx() as c:
        return c.execute("SELECT id FROM chunks WHERE item_id = %s", (item_id,)).fetchall()


def test_threshold_is_per_call(phone, capture, vectors):
    it = capture(text="出差单据五天内交", title="标题")
    _embed(it["id"])
    q = np.array([0.43, (1 - 0.43**2) ** 0.5], np.float32)
    with tx() as c:
        assert not search.search(c, "无关", mode="semantic", qvec=q)
        assert search.search(c, "无关", mode="semantic", qvec=q, min_similarity=get_settings().embed_ask_min_similarity)


def test_deleted_record_leaves_no_vectors(phone, capture, vectors):
    it = capture(text="出差单据五天内交", title="标题")
    _embed(it["id"])
    phone("DELETE", f"/v1/items/{it['id']}?base_version={it['version']}")
    assert _chunks(it["id"]) == []


def test_query_cools_down_after_failure(phone, capture, vectors, monkeypatch):
    capture(text="出差单据五天内交")
    calls = []

    def boom(texts):
        calls.append(1)
        raise JobError("embedding_failed", "x", retryable=True)

    monkeypatch.setattr(search, "embed", boom)
    for _ in range(3):
        out = phone("GET", "/v1/search?q=出差单据")
        assert out["mode_used"] == "fulltext" and out["hits"]
    assert len(calls) == 1
    monkeypatch.setattr(search, "_down_until", 0.0)
    assert search.query_vector("x") is None and len(calls) == 2


def test_eval_search_leaves_real_data_untouched(phone, capture):
    capture(text="冲咖啡的真实记录")

    def counts():
        with tx() as c:
            return [c.execute(f"SELECT count(*) n FROM {t}").fetchone()["n"] for t in ("items", "chunks", "jobs")]

    before = counts()
    r = evalsearch.evaluate(Path(__file__).parents[1] / "scripts/eval_search.json", "fulltext")
    assert r["related"] == 17 and r["unrelated"] == 6 and r["hit"] >= 4 and counts() == before
