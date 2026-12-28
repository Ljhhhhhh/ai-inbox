import shutil
import uuid
from pathlib import Path

import pytest
from conftest import MULTI

U = lambda: str(uuid.uuid4())  # noqa: E731


@pytest.fixture
def vault():
    if MULTI:
        pytest.skip("Obsidian 在多用户模式下关闭，服务拒绝带它启动")
    from shiye.config import get_settings
    v = get_settings().obsidian_vault
    shutil.rmtree(v, ignore_errors=True)
    v.mkdir()
    return v


def draft(api, item, **kw):
    return api("POST", "/v1/knowledge/drafts", {"id": U(), "title": "夜班交接核对项", "targets": ["obsidian"], "source": {"item_id": item}} | kw, expect=201)


def confirm(api, d, expect=202, **kw):
    return api("POST", f"/v1/knowledge/drafts/{d['id']}/confirm", {"base_version": d["version"], "content_hashes": {p["target"]: p["content_hash"] for p in d["previews"]}}, expect=expect, **kw)


def files(v: Path):
    return [p for p in v.rglob("*") if p.is_file()]


def get(api, d):
    return api("GET", f"/v1/knowledge/drafts/{d['id']}")


def test_confirm_once_and_update(phone, capture, drain, vault):
    i = capture("夜班交接只留未闭环事项，也许")["id"]
    d = draft(phone, i)
    assert d["previews"][0]["mode"] == "create" and files(vault) == []
    phone("POST", f"/v1/knowledge/drafts/{draft(phone, i)['id']}/cancel")
    assert files(vault) == []
    op = U()
    a = confirm(phone, d, op=op)
    drain()
    assert confirm(phone, d, op=op) == a  # 重发不再写入
    drain()
    d = get(phone, d)
    assert d["status"] == "synced" and len(files(vault)) == 1 and d["writes"][0]["external_ref"] == "拾页/夜班交接核对项.md"
    text = files(vault)[0].read_text()
    assert i in text and "夜班交接只留未闭环事项" in text
    d = phone("PATCH", f"/v1/knowledge/drafts/{d['id']}", {"base_version": d["version"], "text": "改后的内容"})
    assert d["previews"][0]["mode"] == "update" and "+改后的内容" in d["previews"][0]["diff"]
    confirm(phone, d)
    drain()
    assert len(files(vault)) == 1 and "改后的内容" in files(vault)[0].read_text()


def test_external_change_is_not_overwritten(phone, capture, drain, vault):
    (vault / "拾页").mkdir()
    mine = vault / "拾页" / "夜班交接核对项.md"
    mine.write_text("我自己的笔记")
    i = capture("夜班交接也许")["id"]
    d = draft(phone, i)
    assert d["previews"][0]["path"] != "拾页/夜班交接核对项.md"  # 同名用户笔记不覆盖
    confirm(phone, d)
    drain()
    assert mine.read_text() == "我自己的笔记" and len(files(vault)) == 2
    d = get(phone, d)
    ours = vault / d["writes"][0]["external_ref"]
    d = phone("PATCH", f"/v1/knowledge/drafts/{d['id']}", {"base_version": d["version"], "text": "新版"})
    ours.write_text(ours.read_text() + "\n用户补充")
    assert confirm(phone, d, expect=409)["error"]["code"] == "version_conflict"
    phone("POST", f"/v1/knowledge/drafts/{d['id']}/withdraw", expect=202)
    drain()
    assert "用户补充" in ours.read_text() and get(phone, d)["writes"][0]["status"] == "conflict"


def test_change_between_confirm_and_write(phone, capture, drain, vault):
    i = capture("夜班交接也许")["id"]
    d = draft(phone, i)
    confirm(phone, d)
    (vault / "拾页").mkdir()
    (vault / "拾页" / "夜班交接核对项.md").write_text(f"shiye_id: {d['id']}\n被人抢先写入")
    drain()
    d = get(phone, d)
    assert d["status"] == "draft" and d["writes"][0]["status"] == "conflict" and "抢先" in files(vault)[0].read_text()


def test_failure_then_retry_and_withdraw_on_delete(phone, capture, drain, vault):
    i = capture("夜班交接也许")["id"]
    d = draft(phone, i)
    confirm(phone, d)
    vault.rename(vault.with_suffix(".off"))
    drain()
    d2 = get(phone, d)
    assert d2["status"] == "failed" and d2["writes"][0]["error"]["code"] == "target_unavailable" and d2["text"]
    vault.with_suffix(".off").rename(vault)
    phone("POST", f"/v1/knowledge/drafts/{d['id']}/retry", expect=202)
    drain()
    assert len(files(vault)) == 1
    r = phone("DELETE", f"/v1/items/{i}?remove_external_copies=true")
    assert r["external_copies"][0]["removal"] == "queued"
    drain()
    assert files(vault) == [] and get(phone, d)["status"] == "withdrawn"


def test_lost_receipt_does_not_duplicate(phone, capture, drain, vault):
    """文件已写入但结果没来得及记录时，重试认出同一文件。"""
    from shiye import db
    i = capture("夜班交接也许")["id"]
    d = draft(phone, i)
    confirm(phone, d)
    drain()
    with db.write() as c:
        c.execute("UPDATE knowledge_drafts SET status = 'failed', writes = jsonb_set(jsonb_set(writes, '{0,status}', '\"failed\"'), '{0,external_ref}', 'null')")
    phone("POST", f"/v1/knowledge/drafts/{d['id']}/retry", expect=202)
    drain()
    assert len(files(vault)) == 1 and get(phone, d)["status"] == "synced"


def test_path_escape_and_lookup(phone, capture, drain, vault):
    i = capture("夜班交接也许")["id"]
    d = draft(phone, i, title="../../../etc/逃逸")
    confirm(phone, d)
    drain()
    assert all(p.resolve().is_relative_to(vault.resolve()) for p in files(vault)) and len(files(vault)) == 1
    (vault / "方法.md").write_text("设备点检先看油位\n其他")
    r = phone("GET", "/v1/knowledge/lookup?q=设备点检")
    assert r["results"][0]["title"] == "方法" and r["unavailable"][0]["target"] == "basic_memory"


@pytest.mark.skipif(not shutil.which("basic-memory"), reason="未安装 basic-memory")
def test_basic_memory_real_cli(phone, capture, drain, tmp_path, monkeypatch):
    """使用真实 CLI 与隔离的配置目录，不接触个人知识库。"""
    import json
    import os

    from shiye import proc
    from shiye.config import get_settings
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    (tmp_path / "home").mkdir()
    env = {"HOME": os.environ["HOME"], "BASIC_MEMORY_CONFIG_DIR": str(tmp_path / "cfg"), "BASIC_MEMORY_SEMANTIC_SEARCH_ENABLED": "false"}
    proc.run(["basic-memory", "project", "add", "shiye-test", str(tmp_path / "kb"), "--local"], timeout=180, env=env)
    cfg = tmp_path / "cfg" / "config.json"  # 隔离环境没有向量模型缓存，避免联网下载与更新检查
    data = json.loads(cfg.read_text()) | {"semantic_search_enabled": False}
    if "semantic_embedding_provider" in data:  # basic-memory 1.0+ 移除了 semantic_search_enabled，默认会拉取 fastembed 模型
        data |= {"semantic_embedding_provider": "openai", "semantic_embedding_api_key": None,
                 "auto_update": False, "cloud_promo_opt_out": True, "skip_initialization_sync": True}
    cfg.write_text(json.dumps(data))
    monkeypatch.setattr(get_settings(), "basic_memory_project", "shiye-test")
    monkeypatch.setattr(get_settings(), "basic_memory_config_dir", tmp_path / "cfg")
    i = capture("夜班交接也许")["id"]
    d = draft(phone, i, targets=["basic_memory"])
    assert d["previews"][0]["mode"] == "create", d["previews"]
    confirm(phone, d)
    drain()
    d = get(phone, d)
    assert d["status"] == "synced" and d["previews"][0]["mode"] == "unchanged", d
    assert phone("GET", "/v1/knowledge/lookup?q=夜班交接")["results"]
    d = phone("PATCH", f"/v1/knowledge/drafts/{d['id']}", {"base_version": d["version"], "text": "更新后的内容"})
    confirm(phone, d)
    drain()
    assert len(list((tmp_path / "kb").rglob("*.md"))) == 1
    phone("POST", f"/v1/knowledge/drafts/{d['id']}/withdraw", expect=202)
    drain()
    assert get(phone, d)["status"] == "withdrawn" and list((tmp_path / "kb").rglob("*.md")) == []
