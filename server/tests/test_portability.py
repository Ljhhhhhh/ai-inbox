"""导出与自托管版无损导入：GET /v1/export、shiye user-export、shiye import。零外网、零真实模型。"""
import io
import json
import os
import stat
import uuid
import zipfile
from pathlib import Path

import psycopg
import pytest
from conftest import _pg, pair
from fastapi.testclient import TestClient
from test_multi_user import ADMIN_DB, User, clean, database, reload, shiye  # noqa: F401
from test_social_multimodal import _make_png

from shiye import config, db, portability
from shiye.main import app

U = lambda: str(uuid.uuid4())  # noqa: E731
WHEN = {"captured_at": "2026-12-19T01:15:00Z", "timezone": "Asia/Taipei"}
SINGLE_DB = "portability_single_test"
SINGLE_URL = f"postgresql://shiye@127.0.0.1:{_pg}/{SINGLE_DB}"


def _make_single_env(monkeypatch, tmp_path: Path):
    """切到一个全新的单人自托管库与数据目录。"""
    with psycopg.connect(ADMIN_DB, autocommit=True) as c:
        c.execute(f"DROP DATABASE IF EXISTS {SINGLE_DB} WITH (FORCE)")
        c.execute(f"CREATE DATABASE {SINGLE_DB}")
    single_data = tmp_path / "single-data"
    single_data.mkdir()
    monkeypatch.setenv("SHIYE_MULTI_USER", "false")
    monkeypatch.setenv("SHIYE_DATABASE_URL", SINGLE_URL)
    monkeypatch.setenv("SHIYE_DATA_DIR", str(single_data))
    reload()
    db.migrate()
    return single_data


def _drop_single_db():
    db.close_pool()
    with psycopg.connect(ADMIN_DB, autocommit=True) as c:
        c.execute(f"DROP DATABASE IF EXISTS {SINGLE_DB} WITH (FORCE)")


def test_multi_user_export_to_self_hosted_import_end_to_end(http, monkeypatch, capsys, tmp_path):
    a, b = User(http), User(http)
    b.capture("用户乙的绝密内容")

    # 1. 给用户甲准备文章（快照、提炼、对话、附件）、想法、带提醒待办、笔记、自定义设置、已删条目
    att_bytes = _make_png((20, 120, 200))
    att_id = U()
    article_id = U()
    a.upload(article_id, att_id, att_bytes, name="diagram.png", kind="image", mime="image/png")
    art = a.phone("GET", f"/v1/items/{article_id}")
    a.phone("PATCH", f"/v1/items/{article_id}", {"base_version": art["version"], "type": "article", "title": "甲的长文标题", "note": "甲的阅读笔记"})
    art = a.phone("GET", f"/v1/items/{article_id}")
    a.phone("PUT", f"/v1/items/{article_id}/manual-content", {
        "title": "甲的长文标题",
        "text": "夜班交接需要核对温度、压力和阀门状态。\n每班结束前签字确认。",
        "coverage": "full",
    })
    a.drain()
    a.phone("POST", f"/v1/items/{article_id}/messages", {"id": U(), "reply_id": U(), "text": "这段里最容易漏哪一步？"}, expect=202)
    a.drain()

    idea = a.capture("甲的灵光一现：做离线优先的便携导出", type="idea")
    task = a.capture("甲的待办：下周核对备份演练报告", type="task")
    a.phone("PUT", f"/v1/items/{task['id']}/reminder", {
        "base_version": 0, "remind_at": "2099-03-01T08:00:00Z", "timezone": "Asia/Shanghai",
    })
    note = a.capture("甲的笔记：迁移后搜索索引需要重建", type="note")
    kept = a.capture("甲只想存着的私密内容", processing_policy="storage_only_v1")

    deleted = a.capture("已删除的隐私草稿不应出现在导出里")
    a.phone("DELETE", f"/v1/items/{deleted['id']}")

    st = a.phone("GET", "/v1/settings")
    a.phone("PATCH", "/v1/settings", {
        "base_version": st["version"],
        "personal_context": "我在维护个人知识库与夜班值班清单",
        "review_max_cards": 5,
        "categories": ["技术开发", "运维实践", "其他"],
    })

    # 2. 通过 GET /v1/export 与 shiye user-export 分别导出
    api_zip_bytes = a.phone("GET", "/v1/export").content
    api_zip_path = tmp_path / "api-export.zip"
    api_zip_path.write_bytes(api_zip_bytes)

    cli_zip_path = tmp_path / "cli-export.zip"
    out = shiye(monkeypatch, capsys, "user-export", a.id.hex, str(cli_zip_path))
    assert str(cli_zip_path) in out and "条目=5" in out
    # 运营命令绝不打印任何收录正文
    for secret in ("甲的长文标题", "甲的灵光一现", "夜班交接", "用户乙", "已删除的隐私草稿"):
        assert secret not in out
    assert stat.S_IMODE(os.stat(cli_zip_path).st_mode) == 0o600

    # 检查两个 ZIP 的结构、向后兼容与数据隔离
    for zp in (api_zip_path, cli_zip_path):
        with zipfile.ZipFile(zp, "r") as z:
            names = set(z.namelist())
            for legacy in ("items.json", "snapshots.json", "messages.json", "reminders.json",
                           "questions.json", "knowledge_drafts.json", "settings.json", "exported_at.json",
                           "portable.json"):
                assert legacy in names, (zp, legacy)
            raw_all = "".join(z.read(n).decode("utf-8", "ignore") for n in names if n.endswith(".json"))
            assert "用户乙" not in raw_all and "已删除的隐私草稿" not in raw_all
            portable = json.loads(z.read("portable.json"))
            assert portable["format_version"] == 2 and portable["schema_version"] == db.latest_version()
            assert len(portable["items"]) == 5 and len(portable["reminders"]) == 1
            assert len(portable["messages"]) >= 2 and len(portable["attachments"]) == 1

    # 3. 切到全新单人自托管库，用 shiye import 导入 cli-export.zip 并全面验证
    with monkeypatch.context() as mp:
        try:
            _make_single_env(mp, tmp_path)
            with db.use_user(None):
                imp_out = shiye(mp, capsys, "import", str(cli_zip_path))
                assert "条目=5" in imp_out and "附件=1" in imp_out

                client = TestClient(app)
                phone = pair(client)

                # /v1/sync/changes 能拉到全部导入实体
                sync = phone("GET", "/v1/sync/changes?limit=500")
                synced_types = {c["entity_type"] for c in sync["changes"]}
                assert {"item", "message", "reminder", "settings"} <= synced_types
                synced_item_ids = {c["entity_id"] for c in sync["changes"] if c["entity_type"] == "item"}
                assert synced_item_ids == {article_id, idea["id"], task["id"], note["id"], kept["id"]}

                # /v1/items
                listed = phone("GET", "/v1/items?archived=all&limit=50")["items"]
                by_id = {x["id"]: x for x in listed}
                assert set(by_id) == {article_id, idea["id"], task["id"], note["id"], kept["id"]}
                assert by_id[article_id]["analysis"] is not None
                assert by_id[article_id]["note"] == "甲的阅读笔记"
                assert by_id[task["id"]]["task"]["reminder"]["status"] == "scheduled"
                assert by_id[idea["id"]]["body_text"] == "甲的灵光一现：做离线优先的便携导出"
                assert by_id[note["id"]]["type"] == "note"
                assert by_id[kept["id"]]["processing_policy"] == "storage_only_v1"  # 搬家不等于同意处理
                assert by_id[idea["id"]]["processing_policy"] is None

                # /v1/items/{id}/snapshot
                snap = phone("GET", f"/v1/items/{article_id}/snapshot")
                assert snap["item_id"] == article_id and snap["title"] == "甲的长文标题"

                # /v1/items/{id}/messages
                msgs = phone("GET", f"/v1/items/{article_id}/messages")["messages"]
                assert len(msgs) >= 2 and msgs[0]["text"] == "这段里最容易漏哪一步？"

                # /v1/attachments/{id}/content
                dl = client.get(f"/v1/attachments/{att_id}/content", headers={"Authorization": f"Bearer {phone.token}"})
                assert dl.status_code == 200 and dl.content == att_bytes

                # /v1/search（说明 reindex 已执行）
                hits = phone("GET", "/v1/search?q=便携导出&mode=fulltext")["hits"]
                assert any(h["item_id"] == idea["id"] for h in hits)
                hits_note = phone("GET", "/v1/search?q=搜索索引&mode=fulltext")["hits"]
                assert any(h["item_id"] == note["id"] for h in hits_note)

                # /v1/settings
                got_st = phone("GET", "/v1/settings")
                assert got_st["personal_context"] == "我在维护个人知识库与夜班值班清单"
                assert got_st["review_max_cards"] == 5
                assert got_st["categories"] == ["技术开发", "运维实践", "其他"]

                # 非空库拒绝再次导入（已有记录）
                err = shiye(mp, capsys, "import", str(api_zip_path), code=2)
                assert "已有数据" in err
        finally:
            _drop_single_db()
    reload()

    # 4. 也能在多用户模式导入到新的空用户（--user），且非空（哪怕只有已删条目）拒绝导入
    c_user = User(http)
    imp_multi = shiye(monkeypatch, capsys, "import", str(api_zip_path), "--user", c_user.id.hex)
    assert "条目=5" in imp_multi
    assert len(c_user.phone("GET", "/v1/items?archived=all")["items"]) == 5

    d_user = User(http)
    gone = d_user.capture("删掉也算非空")
    d_user.phone("DELETE", f"/v1/items/{gone['id']}")
    err = shiye(monkeypatch, capsys, "import", str(api_zip_path), "--user", d_user.id.hex, code=2)
    assert "已有数据" in err


def _rewrite_zip(src: Path, dst: Path, mutator) -> None:
    with zipfile.ZipFile(src, "r") as zin, zipfile.ZipFile(dst, "w", zipfile.ZIP_DEFLATED) as zout:
        for info in zin.infolist():
            data = zin.read(info.filename)
            mutator(zout, info, data)


def test_import_rejects_corrupted_sha256_and_cleans_up(http, monkeypatch, capsys, tmp_path):
    a = User(http)
    att_id = U()
    a.upload(U(), att_id, b"hello-attachment-bytes", name="hello.txt", kind="file", mime="text/plain")
    good = tmp_path / "good.zip"
    shiye(monkeypatch, capsys, "user-export", a.id.hex, str(good))

    # 篡改附件内容（保持相同字节数，破坏 SHA-256）
    bad_sha = tmp_path / "bad-sha.zip"
    def corrupt_sha(zout, info, data):
        if info.filename.startswith("attachments/"):
            data = b"X" * len(data)
        zout.writestr(info, data)
    _rewrite_zip(good, bad_sha, corrupt_sha)

    target = User(http)
    err = shiye(monkeypatch, capsys, "import", str(bad_sha), "--user", target.id.hex, code=2)
    assert "SHA-256" in err
    assert target.rows("SELECT 1 FROM items") == []
    user_dir = config.get_settings().data_dir / "users" / target.id.hex
    assert not user_dir.exists() or not list(user_dir.rglob("*"))

    # 篡改附件字节数
    bad_size = tmp_path / "bad-size.zip"
    def corrupt_size(zout, info, data):
        if info.filename.startswith("attachments/"):
            data = data + b"extra"
        zout.writestr(info, data)
    _rewrite_zip(good, bad_size, corrupt_size)
    err = shiye(monkeypatch, capsys, "import", str(bad_size), "--user", target.id.hex, code=2)
    assert "大小" in err or "字节数" in err
    assert target.rows("SELECT 1 FROM items") == []


@pytest.mark.parametrize("bad_name", ["../escape.txt", "/etc/passwd", "attachments/../../evil", "a\\b.txt"])
def test_import_rejects_zip_slip(http, tmp_path, bad_name):
    target = User(http)
    zp = tmp_path / "slip.zip"
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        z.writestr("portable.json", json.dumps({"format_version": 2, "schema_version": 1, "items": []}))
        z.writestr(bad_name, b"evil")
    zp.write_bytes(buf.getvalue())
    with target, pytest.raises(portability.ImportError, match="非法路径|越界路径"):
        portability.import_zip(zp)
    assert target.rows("SELECT 1 FROM items") == []


def test_import_rejects_symlink_and_future_schema(http, tmp_path):
    target = User(http)
    sym = tmp_path / "symlink.zip"
    with zipfile.ZipFile(sym, "w") as z:
        z.writestr("portable.json", json.dumps({"format_version": 2, "schema_version": 1, "items": []}))
        info = zipfile.ZipInfo("attachments/link")
        info.create_system = 3
        info.external_attr = (stat.S_IFLNK | 0o777) << 16
        z.writestr(info, "/etc/passwd")
    with target, pytest.raises(portability.ImportError, match="符号链接"):
        portability.import_zip(sym)

    future = tmp_path / "future.zip"
    with zipfile.ZipFile(future, "w") as z:
        z.writestr("portable.json", json.dumps({"format_version": 2, "schema_version": 9999, "items": []}))
    with target, pytest.raises(portability.ImportError, match="版本"):
        portability.import_zip(future)
