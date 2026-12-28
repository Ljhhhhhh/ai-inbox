"""彻底注销账号：POST /v1/account/delete 与 shiye user-delete。零外网、零真实模型。"""
import uuid
from decimal import Decimal

from conftest import _pg, pair, snapshot
from fastapi.testclient import TestClient
from test_login_quota import ask, check, control, invite, mailed, plans, relaxed, settle_mail, sign_in, smtp  # noqa: F401
from test_multi_user import ADMIN_DB, User, clean, database, reload, shiye  # noqa: F401
from test_social_multimodal import _make_png

from shiye import account_ops, config, db, login, quota
from shiye.main import app

U = lambda: str(uuid.uuid4())  # noqa: E731
SINGLE_DB = "account_delete_single_test"
SINGLE_URL = f"postgresql://shiye@127.0.0.1:{_pg}/{SINGLE_DB}"


def test_single_user_mode_returns_503(monkeypatch, tmp_path):
    import psycopg
    with psycopg.connect(ADMIN_DB, autocommit=True) as c:
        c.execute(f"DROP DATABASE IF EXISTS {SINGLE_DB} WITH (FORCE)")
        c.execute(f"CREATE DATABASE {SINGLE_DB}")
    try:
        with monkeypatch.context() as mp:
            mp.setenv("SHIYE_MULTI_USER", "false")
            mp.setenv("SHIYE_DATABASE_URL", SINGLE_URL)
            mp.setenv("SHIYE_DATA_DIR", str(tmp_path / "single-data"))
            reload()
            db.migrate()
            with db.use_user(None):
                client = TestClient(app)
                phone = pair(client)
                r = client.post(
                    "/v1/account/delete",
                    json={"confirm": "注销账号"},
                    headers={"Authorization": f"Bearer {phone.token}"},
                )
                assert r.status_code == 503, r.text
                body = r.json()["error"]
                assert body["code"] == "capability_unavailable"
                assert body["details"] == {"capability": "account"}
    finally:
        db.close_pool()
        with psycopg.connect(ADMIN_DB, autocommit=True) as c:
            c.execute(f"DROP DATABASE IF EXISTS {SINGLE_DB} WITH (FORCE)")
        reload()


def test_delete_validation_rejects_wrong_confirm_or_email(http, smtp, relaxed):  # noqa: F811
    inv = invite()
    got = sign_in(http, smtp, "alice@example.com", inv)
    uid = uuid.UUID(got["account_id"])
    r = http.post("/v1/pairing/claim", json={
        "code": got["code"], "device_id": U(), "device_name": "手机",
        "platform": "android", "timezone": "Asia/Shanghai", "account_isolation": True,
    })
    assert r.status_code == 201
    token = r.json()["token"]
    h = {"Authorization": f"Bearer {token}"}
    with db.use_user(uid):
        http.post("/v1/items", json={
            "id": U(), "text": "留存记录", "captured_at": "2026-12-19T01:15:00Z", "timezone": "Asia/Shanghai",
        }, headers=h | {"Idempotency-Key": U()})

    # 错确认词 / 缺邮箱 / 错邮箱 / 非法邮箱
    for payload, field in (
        ({"confirm": "删除", "email": "alice@example.com"}, "confirm"),
        ({"confirm": "注销账号"}, "email"),
        ({"confirm": "注销账号", "email": ""}, "email"),
        ({"confirm": "注销账号", "email": "bob@example.com"}, "email"),
        ({"confirm": "注销账号", "email": "not-an-email"}, "email"),
    ):
        resp = http.post("/v1/account/delete", json=payload, headers=h)
        assert resp.status_code == 400, (payload, resp.status_code, resp.text)
        err = resp.json()["error"]
        assert err["code"] == "validation_error"
        assert err["details"]["fields"][0]["field"] == field

    # 账号与数据完好无损
    assert control("SELECT status FROM users WHERE id = %s", uid) == [{"status": "active"}]
    assert http.get("/v1/items", headers=h).status_code == 200
    assert len(http.get("/v1/items", headers=h).json()["items"]) == 1


def test_account_delete_wipes_everything_and_isolates_other_user(http, smtp, relaxed, monkeypatch, capsys):  # noqa: F811
    # 用户乙先建立数据与附件并做基线快照
    bob = User(http)
    bob.capture("乙的待办", type="task")
    bob.upload(U(), U(), _make_png((10, 180, 90)), name="bob.png")
    data_dir = config.get_settings().data_dir
    bob_before = snapshot(bob.id, data_dir)

    # 用户甲通过邀请码 + 邮箱注册，配对两台设备（手机 + Mac）
    inv_code = invite(plan="standard")
    got = sign_in(http, smtp, "alice@example.com", inv_code)
    alice_id = uuid.UUID(got["account_id"])
    claim1 = http.post("/v1/pairing/claim", json={
        "code": got["code"], "device_id": U(), "device_name": "手机",
        "platform": "android", "timezone": "Asia/Shanghai", "account_isolation": True,
    })
    assert claim1.status_code == 201
    token_phone = claim1.json()["token"]

    # 配对第二台设备 Mac
    code2 = http.post("/v1/pairing/codes", headers={"Authorization": f"Bearer {token_phone}"}).json()["code"]
    claim2 = http.post("/v1/pairing/claim", json={
        "code": code2, "device_id": U(), "device_name": "Mac",
        "platform": "macos", "timezone": "Asia/Shanghai", "account_isolation": True,
    })
    assert claim2.status_code == 201
    token_mac = claim2.json()["token"]

    # 甲上传附件、生成缩略图、产生费用，并再发一次登录验证码（确保 email_codes 与 auth_events 均有记录）
    att_id = U()
    img = _make_png((200, 60, 40))
    import hashlib
    meta = {"id": att_id, "kind": "image", "filename": "a.png", "mime_type": "image/png",
            "byte_size": len(img), "sha256": hashlib.sha256(img).hexdigest()}
    assert http.post("/v1/items", json={
        "id": U(), "text": "甲的附件", "attachments": [meta],
        "captured_at": "2026-12-19T01:15:00Z", "timezone": "Asia/Shanghai",
    }, headers={"Authorization": f"Bearer {token_phone}", "Idempotency-Key": U()}).status_code == 201
    assert http.patch(f"/v1/attachments/{att_id}/content", content=img,
                      headers={"Authorization": f"Bearer {token_phone}", "Upload-Offset": "0"}).status_code == 200
    assert http.get(f"/v1/attachments/{att_id}/thumbnail?max_px=64",
                    headers={"Authorization": f"Bearer {token_phone}"}).status_code == 200
    alice_dir = data_dir / "users" / alice_id.hex
    assert alice_dir.exists() and any(alice_dir.rglob("*"))

    with db.use_user(alice_id):
        quota.charge("analyze", "m", 0.15)
    assert ask(http, "alice@example.com").status_code == 202
    settle_mail()

    email_key = login._mac("email", "alice@example.com")
    assert control("SELECT 1 FROM email_codes WHERE email_key = %s", email_key)
    assert control("SELECT 1 FROM auth_events WHERE kind = 'email' AND key = %s", email_key)

    # 执行彻底注销（邮箱大小写/空白归一化后应通过）
    resp = http.post(
        "/v1/account/delete",
        json={"confirm": "注销账号", "email": "  Alice@Example.COM "},
        headers={"Authorization": f"Bearer {token_phone}"},
    )
    assert resp.status_code == 200, resp.text
    assert resp.json() == {"status": "deleted", "account_id": str(alice_id)}

    # 1. schema 消失、control.users 消失、磁盘目录清空
    assert not control("SELECT 1 FROM pg_namespace WHERE nspname = %s", db.schema(alice_id))
    assert not control("SELECT 1 FROM users WHERE id = %s", alice_id)
    assert not alice_dir.exists()

    # 2. 两台设备令牌立刻 401
    for tok in (token_phone, token_mac):
        r = http.get("/v1/items", headers={"Authorization": f"Bearer {tok}"})
        assert r.status_code == 401 and r.json()["error"]["code"] == "unauthorized"

    # 3. email_codes 与 auth_events 清除
    assert not control("SELECT 1 FROM email_codes WHERE email_key = ANY(%s)",
                       [email_key, login._mac("void", "alice@example.com")])
    assert not control("SELECT 1 FROM auth_events WHERE kind = 'email' AND key = %s", email_key)

    # 4. 原邀请码绝不复活，且 invite-list 显示“已使用”
    smtp.messages.clear()
    assert ask(http, "newcomer@example.com", inv_code).status_code == 202
    settle_mail()
    assert not smtp.messages
    assert check(http, "newcomer@example.com", "000000", inv_code).status_code == 403
    inv_out = shiye(monkeypatch, capsys, "invite-list")
    assert "已使用" in inv_out and "可用" not in inv_out

    # 5. 全站本月费用统计仍包含甲此前的开销，并匿名显示为“已注销用户”
    usage_rows = control("SELECT user_id, cost FROM usage")
    assert len(usage_rows) == 1
    assert usage_rows[0]["user_id"] == account_ops.DELETED_USER_ID
    assert usage_rows[0]["cost"] == Decimal("0.15")
    site_out = shiye(monkeypatch, capsys, "site-usage")
    assert "已注销用户" in site_out and "$0.1500" in site_out and alice_id.hex not in site_out

    # 6. 用户乙全库表和附件一字未变
    assert snapshot(bob.id, data_dir) == bob_before


def test_account_delete_without_email_and_cli_user_delete(http, monkeypatch, capsys):
    # CLI 建的无邮箱账号可通过接口注销（无需传 email）
    a = User(http)
    a.capture("无邮箱账号的记录")
    r = http.post(
        "/v1/account/delete",
        json={"confirm": "注销账号"},
        headers={"Authorization": f"Bearer {a.phone.token}"},
    )
    assert r.status_code == 200 and r.json() == {"status": "deleted", "account_id": str(a.id)}
    assert not control("SELECT 1 FROM users WHERE id = %s", a.id)

    # 运营命令 shiye user-delete：缺 --yes 拒绝，带 --yes 彻底清除，且不影响其他用户
    target, keep = User(http), User(http)
    target.upload(U(), U(), _make_png((50, 50, 50)))
    keep.upload(U(), U(), _make_png((80, 120, 40)))
    data_dir = config.get_settings().data_dir
    keep_before = snapshot(keep.id, data_dir)

    err = shiye(monkeypatch, capsys, "user-delete", target.id.hex, code=2)
    assert "--yes" in err
    assert control("SELECT 1 FROM users WHERE id = %s", target.id)
    assert (data_dir / "users" / target.id.hex).exists()

    assert "没有这个用户" in shiye(monkeypatch, capsys, "user-delete", U(), "--yes", code=2)

    ok = shiye(monkeypatch, capsys, "user-delete", target.id.hex, "--yes")
    assert target.id.hex in ok
    assert not control("SELECT 1 FROM users WHERE id = %s", target.id)
    assert not control("SELECT 1 FROM pg_namespace WHERE nspname = %s", db.schema(target.id))
    assert not (data_dir / "users" / target.id.hex).exists()
    assert target.phone("GET", "/v1/items", expect=401)
    assert snapshot(keep.id, data_dir) == keep_before
