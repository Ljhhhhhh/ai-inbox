"""多用户模式：邮箱登录、邀请码、来源地址、等级额度和全站费用上限。零外网、零真实模型。"""
import hashlib
import json
import logging
import re
import threading
import time
import uuid
from datetime import UTC, datetime, timedelta
from decimal import Decimal
from io import BytesIO

import httpx
import pytest
import stubs
from conftest import pair, startable
from fastapi.testclient import TestClient
from lxml import html
from PIL import Image
from smtpstub import Smtp
from test_mcp import live
from test_multi_user import User, clean, database, reload, shiye  # noqa: F401  自建数据库与逐个测试清理
from test_social_multimodal import _make_png

from shiye import api, config, db, login, quota, search, usage, worker
from shiye.jobs import JobError, Superseded
from shiye.llm import complete
from shiye.main import app

U = lambda: str(uuid.uuid4())  # noqa: E731
WHEN = {"captured_at": "2026-12-19T01:15:00Z", "timezone": "Asia/Taipei"}
T0 = datetime(2026, 12, 19, 4, 0, tzinfo=UTC)
GB = 1024 ** 3


class Clock:
    def __init__(self):
        self.t = T0

    def __call__(self):
        return self.t

    def add(self, **kw):
        self.t += timedelta(**kw)


@pytest.fixture(autouse=True)
def plans(clean):  # noqa: F811
    def reset():
        with db.control_tx() as c:
            c.execute("UPDATE plans SET daily_model_calls = 100, monthly_cost_usd = 0.3, daily_social_calls = 5, "
                      "monthly_transcribe_minutes = 60, storage_bytes = %s WHERE name = 'trial'", (GB,))
    reset()
    yield
    reset()


@pytest.fixture
def clock(monkeypatch):
    c = Clock()
    monkeypatch.setattr(quota, "now", c)
    return c


@pytest.fixture
def smtp(tmp_path, monkeypatch):
    server = Smtp(tmp_path)
    s = config.get_settings()
    for k, v in {"smtp_host": "127.0.0.1", "smtp_port": server.port, "smtp_from": "login@example.com",
                 "smtp_ca_file": server.pem}.items():
        monkeypatch.setattr(s, k, v)
    yield server
    server.shutdown()
    server.server_close()


@pytest.fixture
def relaxed(monkeypatch):
    """不测频率限制时放开。"""
    s = config.get_settings()
    for k in ("login_email_hourly", "login_ip_hourly", "login_daily"):
        monkeypatch.setattr(s, k, 10_000)
    monkeypatch.setattr(s, "login_email_interval_seconds", 0)


def limits(**kw):
    with db.control_tx() as c:
        c.execute(f"UPDATE plans SET {', '.join(f'{k} = %s' for k in kw)} WHERE name = 'trial'", (*kw.values(),))


def control(query, *args):
    with db.control_tx() as c:
        cur = c.execute(query, args)
        return cur.fetchall() if cur.description else []


def invite(email=None, plan="trial", expires=None) -> str:
    code = login.new_invite_code()
    control("INSERT INTO invites (code_hash, plan, email, expires_at) VALUES (%s,%s,%s,%s)",
            login.invite_hash(code), plan, email, expires)
    return code


def ask(http, email, invite_code=None, **kw):
    api._attempts.clear()
    return http.post("/v1/auth/email/code", json={"email": email, "invite_code": invite_code}, **kw)


def check(http, email, code, invite_code=None):
    return http.post("/v1/auth/email/verify", json={"email": email, "code": code, "invite_code": invite_code})


def mailed(smtp, n: int) -> str:
    text = smtp.wait(n)[n - 1].get_body(("plain",)).get_content()
    return re.search(r"^([0-9]{6})\r?$", text, re.M)[1]


def wrong(code: str) -> str:
    return f"{(int(code) + 1) % 1_000_000:06d}"


def sign_in(http, smtp, email, invite_code=None) -> dict:
    n = len(smtp.messages)
    assert ask(http, email, invite_code).status_code == 202
    r = check(http, email, mailed(smtp, n + 1), invite_code)
    assert r.status_code == 201, r.text
    return r.json()


def settle_mail():
    """等后台发信线程空下来：两个线程同时到齐，说明之前排队的邮件都发完了。"""
    barrier = threading.Barrier(2)
    for f in [login._mail.submit(barrier.wait, 15) for _ in range(2)]:
        f.result(20)


def shape(r):
    body = r.json()
    if "error" in body:
        body["error"].pop("request_id")
    return r.status_code, body


def failed(r):
    assert r.status_code == 403 and r.json()["error"]["code"] == "login_failed", r.text


# ---------- 登录 ----------
def test_register_login_and_pair(http, smtp, relaxed, monkeypatch):
    monkeypatch.setattr(config.get_settings(), "login_email_format", "html")
    codes = iter((38261, 705482))
    monkeypatch.setattr(login.secrets, "randbelow", lambda _: next(codes))
    code = invite(plan="standard")
    got = sign_in(http, smtp, " New.User@Example.com ", code)
    msg = smtp.messages[0]
    assert msg["From"].addresses[0].display_name == "浮标" and msg["To"] == "new.user@example.com"
    assert msg["Subject"] == "浮标登录验证码"
    assert msg.get_content_type() == "multipart/alternative"
    plain, related = msg.iter_parts()
    assert plain.get_content_type() == "text/plain"
    assert "10 分钟" in plain.get_content() and "忽略" in plain.get_content() and "请勿分享" in plain.get_content()
    assert "038261" not in "\n".join(plain.get_content().splitlines()[:2]) and mailed(smtp, 1) == "038261"
    assert related.get_content_type() == "multipart/related" and related.get_param("type") == "text/html"
    document, *images = related.iter_parts()
    assert document.get_content_type() == "text/html"
    page = html.document_fromstring(document.get_content())
    digits, = page.xpath('//span[contains(@class,"digits")]')
    assert digits.text == "038261" and len(digits) == 0 and digits.get("dir") == "ltr"
    assert "user-select:all" in digits.get("style")
    assert "038261" not in page.xpath('//head/title/text()')[0]
    preheader, = page.xpath('//body/div[@aria-hidden="true"]/text()')
    assert preheader.startswith("验证码 10 分钟内有效，请勿分享给任何人。") and "038261" not in preheader
    assert "请勿与任何人分享验证码。" in page.text_content() and "请忽略这封邮件。" in page.text_content()
    references = page.xpath("//img/@src")
    assert len(references) == len(images) == 2
    assert references == [f"cid:{image['Content-ID'][1:-1]}" for image in images]
    assert len(set(references)) == 2 and page.xpath("//img/@alt") == ["", ""]
    for image in images:
        assert image.get_content_type() == "image/png" and image.get_content_disposition() == "inline"
        with Image.open(BytesIO(image.get_content())) as artwork:
            assert artwork.size == (1040, 224)
            artwork.verify()
    assert not any(part.defects for part in msg.walk())
    assert not page.xpath("//script | //link | //a | //iframe") and "url(" not in document.get_content()
    claim = {"code": got["code"], "device_id": U(), "device_name": "手机", "platform": "android", "timezone": "Asia/Shanghai"}
    old = http.post("/v1/pairing/claim", json=claim)
    assert old.status_code == 409 and old.json()["error"]["code"] == "client_upgrade_required"
    assert old.json()["error"]["message"] == "请先更新应用再登录。"
    new = http.post("/v1/pairing/claim", json=claim | {"account_isolation": True})  # 旧客户端没有消耗配对码
    assert new.status_code == 201 and new.json()["account_id"] == got["account_id"]
    token = {"Authorization": f"Bearer {new.json()['token']}"}
    account = http.get("/v1/account", headers=token).json()
    assert (account["account_id"], account["email"], account["plan"]) == (got["account_id"], "new.user@example.com", "标准")
    assert not {"cost", "monthly_cost_usd"} & set(json.dumps(account).replace('"', " ").split())
    assert http.get("/v1/health").json()["login_method"] == "email"
    # 再次登录不需要邀请码，还是同一个账号
    monkeypatch.setattr(config.get_settings(), "login_email_format", config.Settings().login_email_format)
    again = sign_in(http, smtp, "new.user@example.com")
    assert again["account_id"] == got["account_id"] and len(control("SELECT 1 FROM users")) == 1
    plain = smtp.messages[1]
    assert plain.get_content_type() == "text/plain" and len(list(plain.walk())) == 1
    assert "705482" in plain.get_content() and "10 分钟" in plain.get_content()
    assert "请勿分享" in plain.get_content() and "忽略" in plain.get_content()


def test_no_enumeration(http, smtp, relaxed):
    good = invite()
    sign_in(http, smtp, "active@example.com", invite())
    sign_in(http, smtp, "gone@example.com", invite())
    control("UPDATE users SET status = 'disabled' WHERE email = 'gone@example.com'")
    smtp.messages.clear()
    cases = [("active@example.com", None), ("nobody@example.com", None), ("nobody@example.com", "WRONG-INVITE"),
             ("gone@example.com", None), ("gone@example.com", good), ("fresh@example.com", good)]
    answers = [shape(ask(http, e, c)) for e, c in cases]
    assert all(a == answers[0] for a in answers) and answers[0][0] == 202
    settle_mail()
    assert sorted(m["To"] for m in smtp.messages) == ["active@example.com", "fresh@example.com"]
    failures = [shape(check(http, e, "000000", c)) for e, c in cases + [("never@example.com", None)]]
    assert all(f == failures[0] for f in failures) and failures[0][0] == 403
    # 停用账号拿着停用前发出的验证码也进不去，回复相同
    control("UPDATE users SET status = 'active' WHERE email = 'gone@example.com'")
    n = len(smtp.messages)
    ask(http, "gone@example.com")
    code = mailed(smtp, n + 1)
    control("UPDATE users SET status = 'disabled' WHERE email = 'gone@example.com'")
    assert shape(check(http, "gone@example.com", code)) == failures[0]


def test_response_does_not_wait_for_mail(smtp, relaxed):
    sign_in(TestClient(app), smtp, "a@example.com", invite())
    smtp.delay = 3
    with startable(), live() as base:
        for email in ("a@example.com", "nobody@example.com"):
            t = time.monotonic()
            assert httpx.post(base + "/v1/auth/email/code", json={"email": email}, trust_env=False).status_code == 202
            assert time.monotonic() - t < 1.5, email
    smtp.wait(2)


def test_wrong_code_five_times(http, smtp, relaxed):
    code = invite()
    ask(http, "a@example.com", code)
    right = mailed(smtp, 1)
    for _ in range(5):
        failed(check(http, "a@example.com", wrong(right), code))
    failed(check(http, "a@example.com", right, code))
    assert not control("SELECT 1 FROM users") and control("SELECT used_by FROM invites")[0]["used_by"] is None
    # 重新发送后可以继续
    assert sign_in(http, smtp, "a@example.com", code)


def test_concurrent_guesses_cannot_exceed_five(http, smtp, relaxed, monkeypatch):
    code = invite()
    ask(http, "a@example.com", code)
    right = mailed(smtp, 1)
    compared, real = [], login.hmac.compare_digest
    monkeypatch.setattr(login.hmac, "compare_digest", lambda a, b: compared.append(1) or real(a, b))
    gate, results = threading.Barrier(16), []

    def guess():
        gate.wait()
        results.append(check(TestClient(app), "a@example.com", wrong(right), code).status_code)
    threads = [threading.Thread(target=guess) for _ in range(16)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert results == [403] * 16 and len(compared) == 5
    assert control("SELECT attempts FROM email_codes")[0]["attempts"] == 5


def test_code_is_single_use_expires_and_is_replaced(http, smtp, relaxed, clock):
    code = invite()
    ask(http, "a@example.com", code)
    first = mailed(smtp, 1)
    ask(http, "a@example.com", code)
    second = mailed(smtp, 2)
    if first != second:
        failed(check(http, "a@example.com", first, code))
    assert check(http, "a@example.com", second, code).status_code == 201
    failed(check(http, "a@example.com", second, code))  # 重放
    ask(http, "a@example.com")
    third = mailed(smtp, 3)
    clock.add(minutes=10, seconds=1)
    failed(check(http, "a@example.com", third))
    stored = json.dumps(control("SELECT * FROM email_codes"), default=str)
    assert third not in stored and "a@example.com" not in stored
    # 不投递的请求不会顶掉仍然有效的验证码
    ask(http, "new@example.com", code_ok := invite(email="new@example.com"))
    pending = mailed(smtp, 4)
    ask(http, "new@example.com", "WRONG-INVITE")
    assert check(http, "new@example.com", pending, code_ok).status_code == 201


def test_daily_email_limit(http, smtp, clock, monkeypatch):
    monkeypatch.setattr(config.get_settings(), "login_email_hourly", 1000)
    monkeypatch.setattr(config.get_settings(), "login_ip_hourly", 1000)
    clock.t = datetime(2026, 12, 19, 10, 0, tzinfo=UTC)  # 上海 18:00
    for email in ("a@example.com", "nobody@example.com"):  # 能不能收到邮件，限制都一样
        statuses = []
        for _ in range(11):
            clock.add(seconds=61)
            r = ask(http, email, invite() if email.startswith("a@") else None)
            statuses.append(r.status_code)
        assert statuses == [202] * 10 + [429]
    assert 0 < int(r.headers["Retry-After"]) <= 6 * 3600  # 到上海的下一个零点
    clock.t = datetime(2026, 12, 19, 16, 0, 1, tzinfo=UTC)
    assert ask(http, "a@example.com").status_code == 202


def test_rate_limits(http, smtp, clock, monkeypatch):
    def status(email, ip="203.0.113.1", invite_code=None):
        api._attempts.clear()
        c = TestClient(app, client=(ip, 1))
        return c.post("/v1/auth/email/code", json={"email": email, "invite_code": invite_code})

    assert status("a@example.com").status_code == 202
    r = status("a@example.com")
    assert r.status_code == 429 and r.headers["Retry-After"] == "60"
    for _ in range(4):
        clock.add(seconds=61)
        assert status("a@example.com").status_code == 202
    clock.add(seconds=61)
    assert status("a@example.com").status_code == 429  # 每小时 5 次
    reload_app_state = login.client_ip  # 计数在库里，换进程仍然有效
    assert reload_app_state and control("SELECT count(*) n FROM auth_events WHERE kind = 'email'")[0]["n"] == 5
    clock.add(hours=1)
    assert status("a@example.com").status_code == 202
    # 同一 IP 每小时 20 次
    clock.add(hours=2)
    assert [status(f"u{i}@example.com").status_code for i in range(21)] == [202] * 20 + [429]
    assert status("u99@example.com", ip="203.0.113.2").status_code == 202
    # IPv6 按 /64
    clock.add(hours=2)
    for i in range(20):
        assert status(f"v{i}@example.com", ip=f"2001:db8:1:2::{i + 1:x}").status_code == 202
    assert status("v99@example.com", ip="2001:db8:1:2:ffff::1").status_code == 429
    assert status("v99@example.com", ip="2001:db8:1:3::1").status_code == 202
    # 全站每天按实际发出的邮件算：无效请求耗不掉
    clock.add(days=1)
    monkeypatch.setattr(config.get_settings(), "login_daily", 2)
    for i in range(5):
        assert status(f"w{i}@example.com").status_code == 202
    for i in range(2):
        assert status(f"x{i}@example.com", invite_code=invite()).status_code == 202
    for email in ("x9@example.com", "w9@example.com"):
        assert status(email).status_code == 429
    clock.add(days=1)
    assert status("x9@example.com").status_code == 202


@pytest.mark.parametrize("trusted,peer,forwarded,expected", [
    ("", "198.51.100.7", "1.2.3.4", "198.51.100.7"),  # 默认不信任
    ("10.0.0.0/8", "198.51.100.7", "1.2.3.4", "198.51.100.7"),
    ("10.0.0.0/8", "10.0.0.1", "1.2.3.4, 198.51.100.7", "198.51.100.7"),  # 客户端自带的部分不算数
    ("10.0.0.0/8", "10.0.0.1", "1.2.3.4, 198.51.100.7, 10.0.0.2", "198.51.100.7"),
    ("10.0.0.1", "10.0.0.1", "garbage", "10.0.0.1"),
    ("10.0.0.1", "::ffff:10.0.0.1", "2001:db8::5", "2001:db8::/64"),
])
def test_client_ip(monkeypatch, trusted, peer, forwarded, expected):
    from starlette.requests import Request
    monkeypatch.setattr(config.get_settings(), "trusted_proxies", trusted)
    request = Request({"type": "http", "client": (peer, 1), "headers": [(b"x-forwarded-for", forwarded.encode())]})
    assert login.client_ip(request) == expected


def test_pairing_limit_uses_the_same_address(monkeypatch):
    api._attempts.clear()
    body = {"code": "AAAA-AAAA", "device_id": U(), "device_name": "x", "platform": "other", "timezone": "UTC",
            "account_isolation": True}

    def claim(forwarded):
        return TestClient(app, client=("10.0.0.1", 1)).post("/v1/pairing/claim", json=body,
                                                            headers={"X-Forwarded-For": forwarded}).status_code
    assert [claim(f"1.1.1.{i}") for i in range(11)][-1] == 429  # 伪造的转发头换不出新额度
    api._attempts.clear()
    monkeypatch.setattr(config.get_settings(), "trusted_proxies", "10.0.0.1")
    assert [claim(f"1.1.1.{i}") for i in range(11)] == [403] * 11


def test_one_invite_one_account(http, smtp, relaxed):
    code = invite()
    mails = {}
    for n, email in enumerate(("a@example.com", "b@example.com", "c@example.com", "d@example.com")):
        ask(http, email, code)
        mails[email] = mailed(smtp, n + 1)
    gate, results = threading.Barrier(len(mails)), []

    def go(email):
        gate.wait()
        results.append(check(TestClient(app), email, mails[email], code).status_code)
    threads = [threading.Thread(target=go, args=(e,)) for e in mails]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert sorted(results) == [201, 403, 403, 403] and len(control("SELECT 1 FROM users")) == 1
    assert control("SELECT count(*) n FROM pg_namespace WHERE nspname ~ '^u_'")[0]["n"] == 1


@pytest.mark.parametrize("how", ["expired", "revoked", "other_email"])
def test_unusable_invites(http, smtp, relaxed, how):
    code = invite(email="someone@example.com" if how == "other_email" else None,
                  expires=quota.now() - timedelta(seconds=1) if how == "expired" else None)
    if how == "revoked":
        control("UPDATE invites SET revoked_at = now()")
    assert ask(http, "a@example.com", code).status_code == 202
    settle_mail()
    assert not smtp.messages
    failed(check(http, "a@example.com", "000000", code))


def test_failed_registration_consumes_nothing(http, smtp, relaxed, monkeypatch):
    code = invite()
    ask(http, "a@example.com", code)
    right = mailed(smtp, 1)
    real = db._apply
    monkeypatch.setattr(db, "_apply", lambda *a: (_ for _ in ()).throw(RuntimeError("迁移中断")))
    assert TestClient(app, raise_server_exceptions=False).post(
        "/v1/auth/email/verify", json={"email": "a@example.com", "code": right, "invite_code": code}).status_code == 500
    assert not control("SELECT 1 FROM users") and control("SELECT used_by FROM invites")[0]["used_by"] is None
    assert not control("SELECT 1 FROM pg_namespace WHERE nspname ~ '^u_'")
    monkeypatch.setattr(db, "_apply", real)
    assert check(http, "a@example.com", right, code).status_code == 201


def test_lost_response_does_not_waste_the_invite(http, smtp, relaxed):
    code = invite()
    first = sign_in(http, smtp, "a@example.com", code)  # 假设这个响应没有送到
    again = sign_in(http, smtp, "a@example.com", code)
    assert again["account_id"] == first["account_id"]
    assert len(control("SELECT 1 FROM users")) == 1 and len(control("SELECT 1 FROM invites WHERE used_by IS NOT NULL")) == 1


def test_mail_failure_is_quiet_and_private(http, smtp, relaxed, caplog, monkeypatch):
    caplog.set_level(logging.DEBUG)
    codes = iter((61536, 7918))
    monkeypatch.setattr(login.secrets, "randbelow", lambda _: next(codes))
    smtp.fail = True
    code = invite()
    assert ask(http, "secret.person@example.com", code).status_code == 202
    settle_mail()
    assert "login mail failed type=SMTPDataError" in caplog.text and not smtp.messages
    for secret in ("secret.person", code, login.auth.norm(code), "061536"):
        assert secret not in caplog.text
    smtp.fail = False
    assert ask(http, "secret.person@example.com", code).status_code == 202
    digits = mailed(smtp, 1)
    failed(check(http, "secret.person@example.com", "061536", code))
    assert digits == "007918" and check(http, "secret.person@example.com", digits, code).status_code == 201
    assert "secret.person" not in caplog.text and digits not in caplog.text


@pytest.mark.parametrize("offers", [True, False])
def test_starttls_never_falls_back_to_plaintext(http, relaxed, tmp_path, monkeypatch, offers):
    server = Smtp(tmp_path, implicit_tls=False, starttls=offers)
    s = config.get_settings()
    for k, v in {"smtp_host": "127.0.0.1", "smtp_port": server.port, "smtp_from": "login@example.com",
                 "smtp_ca_file": server.pem, "smtp_security": "starttls"}.items():
        monkeypatch.setattr(s, k, v)
    try:
        assert ask(http, "a@example.com", invite()).status_code == 202
        settle_mail()
        assert len(server.messages) == int(offers) and (offers or "MAIL" not in server.commands)
    finally:
        server.shutdown()
        server.server_close()


def test_login_unavailable(http, monkeypatch):
    for path, body in (("code", {"email": "a@example.com"}), ("verify", {"email": "a@example.com", "code": "000000"})):
        r = http.post(f"/v1/auth/email/{path}", json=body)
        assert r.status_code == 503 and r.json()["error"]["code"] == "capability_unavailable", r.text
        assert r.json()["error"]["details"] == {"capability": "login"}
    monkeypatch.setenv("SHIYE_MULTI_USER", "false")
    monkeypatch.setattr(config.get_settings(), "multi_user", False)
    assert http.post("/v1/auth/email/code", json={"email": "a@example.com"}).status_code == 503


# ---------- 额度 ----------
def codes_of(fn, n: int) -> list[str]:
    out = []
    for _ in range(n):
        try:
            fn()
            out.append("ok")
        except JobError as e:
            out.append(e.code)
    return out


def concurrently(user, fn, n=16) -> list[str]:
    gate, out = threading.Barrier(n), []

    def go():
        with db.use_user(user.id):
            gate.wait()
            out.extend(codes_of(fn, 1))
    threads = [threading.Thread(target=go) for _ in range(n)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    return sorted(out)


def model_call():
    return quota.charge("analyze", "m", 0.000001)


def test_daily_model_calls(http, clock):
    a, b = User(http), User(http)
    limits(daily_model_calls=3)
    clock.t = datetime(2026, 12, 19, 15, 59, tzinfo=UTC)  # 上海 23:59
    with a:
        assert codes_of(model_call, 4) == ["ok"] * 3 + ["ai_budget_exceeded"]
        with pytest.raises(JobError, match="ai_budget_exceeded") as e:
            model_call()
        assert "明天 0 点恢复" in e.value.message and "已保存的内容不受影响" in e.value.message and not e.value.retryable
        quota.charge("embed", "m", 0.000001)  # 向量不占模型次数
    with b:
        assert codes_of(model_call, 1) == ["ok"]  # 一个人用完不影响别人
    clock.add(minutes=1)  # 上海次日
    with a:
        assert codes_of(model_call, 4) == ["ok"] * 3 + ["ai_budget_exceeded"]


@pytest.mark.parametrize("purpose,limit,kwargs,code", [
    ("analyze", {"daily_model_calls": 5}, {}, "ai_budget_exceeded"),
    ("social", {"daily_social_calls": 5}, {}, "provider_budget_exceeded"),
    ("transcribe", {"monthly_transcribe_minutes": 5}, {"seconds": 60}, "transcription_budget_exceeded"),
    ("analyze", {"monthly_cost_usd": Decimal("0.05")}, {}, "ai_budget_exceeded"),
])
def test_limits_hold_under_concurrency(http, purpose, limit, kwargs, code):
    a = User(http)
    limits(**limit)
    got = concurrently(a, lambda: quota.charge(purpose, "m", 0.01, **kwargs))
    assert got == sorted(["ok"] * 5 + [code] * 11)


def test_monthly_cost_and_month_boundary(http, clock):
    a = User(http)
    limits(monthly_cost_usd=Decimal("0.3"))
    clock.t = datetime(2026, 12, 31, 15, 59, tzinfo=UTC)  # 上海 12 月 31 日 23:59
    with a:
        assert codes_of(lambda: quota.charge("analyze", "m", 0.1), 4) == ["ok"] * 3 + ["ai_budget_exceeded"]  # 恰好到上限
        with pytest.raises(JobError) as e:
            quota.charge("analyze", "m", 0.1)
        assert "1 月 1 日恢复" in e.value.message and "费" not in e.value.message and "$" not in e.value.message
        quota.charge("transcribe", "local", 0, seconds=1)  # 不花钱的本地处理不受金额限制
    account = a.phone("GET", "/v1/account")
    assert account["monthly_allowance_used_up"] and not account["service_paused"]
    assert account["monthly_resets_at"] == "2026-12-31T16:00:00Z"
    clock.add(minutes=1)
    with a:
        assert codes_of(lambda: quota.charge("analyze", "m", 0.1), 1) == ["ok"]
    assert not a.phone("GET", "/v1/account")["monthly_allowance_used_up"]


def test_social_and_transcribe_limits_reset(http, clock):
    a = User(http)
    limits(daily_social_calls=2, monthly_transcribe_minutes=2)
    social = lambda: quota.charge("social", "tikhub", 0.001)  # noqa: E731
    audio = lambda: quota.charge("transcribe", "m", 0.001, seconds=60)  # noqa: E731
    with a:
        assert codes_of(social, 3) == ["ok", "ok", "provider_budget_exceeded"]
        assert codes_of(audio, 3) == ["ok", "ok", "transcription_budget_exceeded"]
        quota.charge("social_extra", "tikhub", 0.001)  # 同一次解析的第二个请求只记费用
    clock.add(days=1)
    with a:
        assert codes_of(social, 1) == ["ok"] and codes_of(audio, 1) == ["transcription_budget_exceeded"]
    clock.add(days=20)
    with a:
        assert codes_of(audio, 1) == ["ok"]


def ledger():
    return control("SELECT purpose, model, cost, seconds FROM usage ORDER BY id")


def test_cost_is_never_lost(http, monkeypatch):
    from pydantic import BaseModel

    class Out(BaseModel):
        answer: str

    s = config.get_settings()
    monkeypatch.setattr(s, "ai_price_input", 1.0)
    monkeypatch.setattr(s, "ai_price_output", 2.0)
    a = User(http)

    def call():
        try:
            complete(Out, "说明", "内容", purpose="analyze", version="v")
        except JobError:
            pass
        return ledger()[-1]["cost"]

    with a:
        monkeypatch.setattr(stubs.Llm, "cost", 0.0123)
        assert call() == Decimal("0.0123")  # 接口返回的费用
        assert stubs.Llm.calls[-1]["max_tokens"] == 16000
        stubs.Llm.cost = None
        assert call() == Decimal("0.00002")  # 按用量：10 × 1 + 5 × 2（每百万）
        estimate = Decimal("0.032")  # 16000 个输出 token 打底
        for mode in ("error",):
            stubs.Llm.mode = mode
            assert estimate < call() < estimate + Decimal("0.02"), mode  # 失败：估价留在账上
        stubs.Llm.mode = "ok"
        monkeypatch.setattr(usage, "record", lambda *a, **kw: None)  # 进程在结算前被杀
        assert estimate < call()
        assert len(ledger()) == 4


def test_missing_price_never_calls(http, monkeypatch):
    a = User(http)
    monkeypatch.setattr(config.get_settings(), "ai_price_input", None)
    with a, pytest.raises(JobError, match="ai_unavailable"):
        complete(type("Out", (__import__("pydantic").BaseModel,), {}), "s", "u", purpose="analyze", version="v")
    assert not stubs.Llm.calls


def test_embedding_cost_and_quota(http, monkeypatch):
    s = config.get_settings()
    for k, v in {"embed_provider": "openai_compatible", "embed_base_url": "http://127.0.0.1:9/v1", "embed_model": "e",
                 "embed_price_input": 1.0}.items():
        monkeypatch.setattr(s, k, v)
    a = User(http)
    usage_body = {"prompt_tokens": 7}

    def post(url, **kw):
        return httpx.Response(200, request=httpx.Request("POST", url),
                              json={"data": [{"index": 0, "embedding": [1.0, 0.0]}], "usage": usage_body})
    monkeypatch.setattr(search.httpx, "post", post)
    with a:
        search.embed(["一二三四五六七八九十"])
        assert ledger()[-1]["cost"] == Decimal("0.000007")
        usage_body.clear()
        search.embed(["一二三四五六七八九十"])
        assert ledger()[-1]["cost"] == Decimal("0.00001")  # 没有用量：保留估价
        limits(monthly_cost_usd=Decimal("0"))
        monkeypatch.setattr(search, "_down_until", 0.0)
        assert search.query_vector("超额") is None and search._down_until == 0.0  # 超额不让别人进入冷却
    assert a.capture("超额时也能搜到的记录")
    assert a.phone("GET", "/v1/search?q=超额时也能搜到")["hits"]


def test_site_cap_pauses_everyone_but_capture_search_and_reminders_work(http, clock, monkeypatch):
    a, b = User(http), User(http)
    monkeypatch.setattr(config.get_settings(), "site_monthly_budget_usd", 0.03)
    with a:
        assert codes_of(lambda: quota.charge("analyze", "m", 0.01), 4) == ["ok"] * 3 + ["service_paused"]
    with b, pytest.raises(JobError) as e:
        quota.charge("social", "tikhub", 0.01)
    assert e.value.message == "本月的智能处理已暂停，下月 1 日恢复。收录、搜索和提醒照常。"
    item = b.capture("暂停期间的待办", type="task")
    assert b.phone("GET", "/v1/search?q=暂停期间")["hits"]
    b.phone("PUT", f"/v1/items/{item['id']}/reminder",
            {"base_version": 0, "remind_at": "2099-01-01T01:00:00Z", "timezone": "Asia/Taipei"})
    b.run("UPDATE reminders SET remind_at = now() - interval '1 second'")
    worker.tick()
    assert b.rows("SELECT status FROM reminders")[0]["status"] == "due"
    assert b.phone("GET", "/v1/account")["service_paused"]
    version = b.phone("GET", f"/v1/items/{item['id']}")["version"]
    b.phone("PUT", f"/v1/items/{item['id']}/manual-content", {"base_version": version, "text": "夜班交接要核对温度。" * 10})
    b.drain()
    got = b.phone("GET", f"/v1/items/{item['id']}")
    assert got["processing"]["state"] == "failed" and got["processing"]["error"]["code"] == "service_paused"
    assert not got["processing"]["error"]["retryable"] and not stubs.Llm.calls
    assert not b.rows("SELECT 1 FROM jobs WHERE state = 'queued' AND kind = 'analyze'")  # 不自动反复重试
    clock.add(days=20)  # 下个月手动重试
    b.phone("POST", f"/v1/items/{item['id']}/reprocess", {"stage": "analyze"}, expect=202)
    b.drain()
    assert b.phone("GET", f"/v1/items/{item['id']}")["analysis"]


def test_embed_job_waits_for_reset(http, monkeypatch):
    s = config.get_settings()
    for k, v in {"embed_provider": "openai_compatible", "embed_base_url": "http://127.0.0.1:9/v1", "embed_model": "e"}.items():
        monkeypatch.setattr(s, k, v)
    monkeypatch.setattr(config.get_settings(), "site_monthly_budget_usd", 0.0)
    a = User(http)
    a.capture("需要向量的记录")
    a.drain()
    [job] = a.rows("SELECT state, attempts, run_at FROM jobs WHERE kind = 'embed'")
    month_end = quota.periods(quota.now())[3]
    assert (job["state"], job["attempts"], job["run_at"]) == ("queued", 0, month_end.replace(microsecond=0))


def test_quota_failed_attachment_can_be_retried(http, clock):
    a = User(http)
    limits(daily_model_calls=0)
    item, att = U(), U()
    a.upload(item, att, _make_png())
    a.drain()
    [row] = a.rows("SELECT extract_state, extract_error FROM attachments")
    assert row["extract_state"] == "failed" and row["extract_error"]["code"] == "ai_budget_exceeded"
    limits(daily_model_calls=100)
    a.phone("POST", f"/v1/items/{item}/reprocess", {"stage": "analyze"}, expect=202)
    a.drain()
    assert a.rows("SELECT extract_state FROM attachments")[0]["extract_state"] == "succeeded"


def test_storage_limit(http):
    a, b = User(http), User(http)
    limits(storage_bytes=2000)

    def register(user, size, item=None):
        data = uuid.uuid4().bytes * (size // 16)
        att = {"id": U(), "kind": "file", "filename": "f.bin", "mime_type": "application/octet-stream", "byte_size": len(data),
               "sha256": hashlib.sha256(data).hexdigest()}
        item = item or U()
        user.phone("POST", "/v1/items", {"id": item, "text": "带附件", "attachments": [att], **WHEN}, expect=201)
        return item, att["id"], data

    def put(user, att, data, offset=0, part=None):
        return TestClient(app).patch(f"/v1/attachments/{att}/content", content=data[offset:part],
                                     headers={"Authorization": f"Bearer {user.phone.token}", "Upload-Offset": str(offset)})

    item, first, data = register(a, 992)
    assert put(a, first, data).status_code == 200
    _, second, data2 = register(a, 1008)  # 恰好到上限
    assert put(a, second, data2, part=16).status_code == 200  # 开始上传即按登记大小占位
    _, third, data3 = register(a, 16)  # 登记（收录）总能成功
    r = put(a, third, data3)
    assert r.status_code == 413 and r.json()["error"]["code"] == "storage_full" and "原件还在本机" in r.json()["error"]["message"]
    assert put(a, second, data2, offset=16).status_code == 200  # 已经开始的能传完
    assert a.phone("GET", "/v1/account")["used"]["storage_bytes"] == 2000
    _, other, data4 = register(b, 992)
    assert put(b, other, data4).status_code == 200
    a.phone("DELETE", f"/v1/items/{item}")
    assert put(a, third, data3).status_code == 413  # 回收站里的仍占用
    a.run("UPDATE items SET purge_at = now() WHERE deleted_at IS NOT NULL")
    worker.tick()
    assert put(a, third, data3).status_code == 200
    # 并发上传不能一起越过
    limits(storage_bytes=1008 + 16 + 3 * 160)
    pending = [register(a, 160) for _ in range(8)]
    gate, results = threading.Barrier(8), []

    def go(att, data):
        gate.wait()
        results.append(put(a, att, data).status_code)
    threads = [threading.Thread(target=go, args=(att, data)) for _, att, data in pending]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert sorted(results) == [200] * 3 + [413] * 5


# ---------- 停用 ----------
def test_disabling_stops_everything_and_enabling_restores(http, monkeypatch, capsys):
    a = User(http)
    item = a.capture("停用前的待办", type="task")
    a.phone("PUT", f"/v1/items/{item['id']}/reminder",
            {"base_version": 0, "remind_at": "2099-01-01T01:00:00Z", "timezone": "Asia/Taipei"})
    a.run("UPDATE reminders SET remind_at = now() - interval '1 second'")
    shiye(monkeypatch, capsys, "user-set", a.id.hex, "--disable")
    a.phone("GET", "/v1/items", expect=401)
    worker.tick()
    assert a.rows("SELECT status FROM reminders")[0]["status"] == "scheduled"
    with a, pytest.raises(Superseded):
        model_call()
    assert not ledger()
    shiye(monkeypatch, capsys, "user-set", a.id.hex, "--enable")
    a.phone("GET", "/v1/items")
    worker.tick()
    assert a.rows("SELECT status FROM reminders")[0]["status"] == "due"


def test_disabling_requeues_the_running_job(http, monkeypatch):
    a = User(http)
    item = a.capture("记录")
    a.phone("PUT", f"/v1/items/{item['id']}/manual-content", {"base_version": 1, "text": "夜班交接要核对温度。" * 10})
    monkeypatch.setattr(stubs.Llm, "gate", threading.Event())
    with a:
        uid, job = worker.claim_next("test")
    with db.use_user(uid):
        import contextvars
        t = threading.Thread(target=contextvars.copy_context().run, args=(worker.execute, job, threading.Event()))
        t.start()
    while not stubs.Llm.calls:
        time.sleep(0.02)
    control("UPDATE users SET status = 'disabled'")
    t.join(20)
    stubs.Llm.gate.set()
    assert not t.is_alive()
    assert a.rows("SELECT state, attempts FROM jobs WHERE id = %s", job["id"]) == [{"state": "queued", "attempts": 0}]


# ---------- 启动检查与运营者状态 ----------
def test_startup_refusals(monkeypatch):
    monkeypatch.delenv("SHIYE_FETCH_ALLOW_PRIVATE_HOSTS", raising=False)
    reload()
    db.check_mode()
    monkeypatch.setenv("SHIYE_FETCH_ALLOW_PRIVATE_HOSTS", "10.0.0.1:80")
    reload()
    with pytest.raises(SystemExit, match="SHIYE_FETCH_ALLOW_PRIVATE_HOSTS"):
        db.check_mode()
    with pytest.raises(RuntimeError, match="SHIYE_FETCH_ALLOW_PRIVATE_HOSTS"), TestClient(app):
        pass
    monkeypatch.delenv("SHIYE_FETCH_ALLOW_PRIVATE_HOSTS")
    for name, extra in (("AI_PRICE_OUTPUT", {}), ("VISION_PRICE_INPUT", {"VISION_MODEL": "other"}),
                        ("STT_PRICE_PER_MINUTE", {"STT_PROVIDER": "openai_compatible"}),
                        ("SOCIAL_PRICE_PER_CALL", {"SOCIAL_PROVIDER": "tikhub"}),
                        ("EMBED_PRICE_INPUT", {"EMBED_PROVIDER": "openai_compatible"})):
        with monkeypatch.context() as m:
            for k, v in extra.items():
                m.setenv(f"SHIYE_{k}", v)
            m.delenv(f"SHIYE_{name}")
            reload()
            with pytest.raises(SystemExit, match=name):
                db.check_mode()
    monkeypatch.undo()
    reload()


def test_operator_problems_are_not_shown_to_users(http, monkeypatch, caplog):
    from shiye.social import TikHubProvider
    a = User(http)
    message = "这个平台的解析暂时不可用，已保存链接，可以稍后重试或补充正文。"
    for status in (401, 402):
        with pytest.raises(JobError) as e:
            TikHubProvider()._check_http_status(status, {})
        assert e.value.message == message and e.value.code == "provider_unauthorized"
    assert "余额不足" in caplog.text and "密钥无效" in caplog.text
    monkeypatch.setattr(stubs.Llm, "mode", "unauthorized")
    with a, pytest.raises(JobError) as e:
        complete(type("Out", (__import__("pydantic").BaseModel,), {}), "s", "u", purpose="analyze", version="v")
    assert e.value.code == "ai_unauthorized" and "密钥" not in e.value.message and "登录" not in e.value.message
    monkeypatch.setattr(config.get_settings(), "ai_base_url", "")
    assert "地址" not in a.phone("GET", "/v1/capabilities")["ai"]["reason"]


# ---------- 命令行 ----------
def test_operator_commands(http, monkeypatch, capsys):
    run = lambda *argv, **kw: shiye(monkeypatch, capsys, *argv, **kw)  # noqa: E731
    codes = run("invite-add", "--count", "2", "--plan", "standard", "--days", "3").split()
    assert len(set(codes)) == 2 and not control("SELECT 1 FROM invites WHERE code_hash = ANY(%s)", codes)
    listed = run("invite-list")
    assert listed.count("可用 standard") == 2 and not any(c in listed for c in codes)
    run("invite-revoke", listed.split()[0])
    assert "已作废" in run("invite-list")
    run("invite-add", "--plan", "nope", code=2)

    uid = run("user-add", "--email", "Ops@Example.com", "--plan", "premium").strip()
    other = run("user-add").strip()
    run("user-add", "--email", "ops@example.com", code=2)
    run("user-set", other, "--email", "ops@example.com", code=2)
    run("user-set", other, "--plan", "standard", "--email", "b@example.com")
    with db.use_user(uuid.UUID(uid)):
        phone = pair(http)
        phone("POST", "/v1/items", {"id": U(), "text": "绝密内容", **WHEN}, expect=201)
        quota.charge("analyze", "m", 0.25)
    users = run("user-list")
    assert f"{uid} 有效" in users and "premium ops@example.com 本月调用=1" in users and "费用=$0.2500" in users
    site = run("site-usage")
    assert "本月全站费用 $0.2500" in site and uid in site
    assert "绝密" not in users + site

    assert "trial 体验 每天模型调用=100" in run("plan-list")
    run("plan-set", "premium", "--daily-model-calls", "1", "--storage-gb", "0.5")
    assert phone("GET", "/v1/account")["limits"]["daily_model_calls"] == 1  # 不用重启
    with db.use_user(uuid.UUID(uid)):
        assert codes_of(model_call, 1) == ["ai_budget_exceeded"]
    run("plan-set", "premium", "--daily-model-calls", "1000", "--storage-gb", "20")
    run("plan-set", "premium", code=2)
    run("plan-set", "premium", "--daily-model-calls", "-1", code=2)
