"""多用户上线前自检（shiye preflight）与全站人均日成本统计（shiye site-usage --days）。"""
from datetime import UTC, datetime, timedelta
from decimal import Decimal

import pytest
from smtpstub import Smtp
from test_multi_user import clean, database, reload, shiye  # noqa: F401

from shiye import cli, config, db, privacy, quota

T0 = datetime(2026, 12, 20, 4, 0, tzinfo=UTC)  # Asia/Shanghai 2026-12-20 12:00


@pytest.fixture
def smtp(tmp_path, monkeypatch):
    server = Smtp(tmp_path)
    s = config.get_settings()
    for k, v in {
        "fetch_allow_private_hosts": "",
        "smtp_host": "127.0.0.1",
        "smtp_port": server.port,
        "smtp_from": "login@example.com",
        "smtp_ca_file": server.pem,
    }.items():
        monkeypatch.setattr(s, k, v)
    yield server
    server.shutdown()
    server.server_close()


pytestmark = pytest.mark.usefixtures("clean")


def test_preflight_passes_and_sends_test_mail(smtp, monkeypatch, capsys):
    out = shiye(monkeypatch, capsys, "preflight", "--smtp-to", "ops@example.com")
    assert "[OK] SMTP 已配置" in out
    assert "[OK] SMTP 测试邮件已发送。" in out
    assert "[WARN] SHIYE_PUBLIC_BASE_URL 未使用 HTTPS" in out
    assert "[WARN] 隐私政策仍含上线前占位符" in out
    assert "自检通过：FAIL=0" in out
    msg = smtp.wait(1)[0]
    assert msg["To"] == "ops@example.com"
    assert msg["Subject"] == "浮标发信自检" and msg.get_content_type() == "multipart/alternative"
    plain, html = msg.iter_parts()
    assert plain.get_content_type() == "text/plain" and html.get_content_type() == "text/html"
    for part in (plain, html):
        body = part.get_content()
        assert "SMTP 发信自检" in body and "测试邮件已送达" in body and "无需操作" in body
        assert "验证码" not in body and "<img" not in body and "cid:" not in body


def test_preflight_reports_smtp_failure_and_can_retry(smtp, monkeypatch, capsys):
    smtp.fail = True
    monkeypatch.setattr("sys.argv", ["shiye", "preflight", "--smtp-to", "ops@example.com"])
    with pytest.raises(SystemExit) as exc:
        cli.main()
    assert exc.value.code == 1
    cap = capsys.readouterr()
    assert "[FAIL] SMTP 测试发信失败（SMTPDataError）" in cap.out
    assert "ops@example.com" not in cap.out + cap.err and not smtp.messages
    smtp.fail = False
    out = shiye(monkeypatch, capsys, "preflight", "--smtp-to", "ops@example.com")
    assert "[OK] SMTP 测试邮件已发送。" in out
    assert smtp.wait(1)[0]["To"] == "ops@example.com"


def test_preflight_strict_fails_on_warnings_and_passes_when_clean(smtp, monkeypatch, capsys):
    # 默认仍有 HTTP、未配代理、隐私占位符、无 worker 心跳等告警，--strict 应退出 1
    shiye(monkeypatch, capsys, "preflight", "--strict", code=1)

    s = config.get_settings()
    monkeypatch.setattr(s, "public_base_url", "https://fubiao.example.com")
    monkeypatch.setattr(s, "trusted_proxies", "127.0.0.1/32")
    monkeypatch.setattr(privacy, "PRIVACY_MARKDOWN", "# 浮标隐私政策\n正式主体已填好。")
    with db.control_tx() as conn:
        conn.execute(
            "INSERT INTO worker_heartbeat (worker_id, seen_at) VALUES ('w1', now()) "
            "ON CONFLICT (worker_id) DO UPDATE SET seen_at = excluded.seen_at"
        )
    out = shiye(monkeypatch, capsys, "preflight", "--strict")
    assert "自检通过：FAIL=0 WARN=0" in out


def test_preflight_catches_blocking_misconfigs(monkeypatch, capsys):
    s = config.get_settings()
    monkeypatch.setattr(s, "fetch_allow_private_hosts", "127.0.0.1:9999")
    monkeypatch.setattr(s, "ai_provider", "openai_compatible")
    monkeypatch.setattr(s, "ai_price_input", None)
    monkeypatch.setattr(s, "ai_price_output", None)
    monkeypatch.setattr(s, "fetch_proxy", "http://proxy.example.com:8080")
    monkeypatch.setattr(s, "fetch_proxy_hosts", "api.github.com,127.0.0.1,localhost")
    monkeypatch.setattr(s, "smtp_host", "")
    monkeypatch.setattr(s, "smtp_from", "")

    shiye(monkeypatch, capsys, "preflight", code=1)
    # 再次捕获 stdout/stderr 验证每条 FAIL 都明确指出原因
    with pytest.raises(SystemExit) as exc:
        monkeypatch.setattr("sys.argv", ["shiye", "preflight"])
        cli.main()
    assert exc.value.code == 1
    cap = capsys.readouterr()
    assert "[FAIL] SHIYE_FETCH_ALLOW_PRIVATE_HOSTS" in cap.out
    assert "[FAIL] 启用的付费服务缺少单价配置：SHIYE_AI_PRICE_INPUT、SHIYE_AI_PRICE_OUTPUT" in cap.out
    assert "[FAIL] SHIYE_FETCH_PROXY_HOSTS 包含内网或本机主机：127.0.0.1、localhost" in cap.out
    assert "[FAIL] 缺少 SHIYE_SMTP_HOST 或 SHIYE_SMTP_FROM" in cap.out
    assert "FAIL=4" in cap.err


def test_site_usage_daily_per_user_cost(monkeypatch, capsys):
    monkeypatch.setattr(quota, "now", lambda: T0)
    u1 = db.add_user(email="u1@example.com", plan="trial")
    u2 = db.add_user(email="u2@example.com", plan="standard")
    with db.control_tx() as conn:
        conn.execute(
            "INSERT INTO usage (user_id, at, purpose, model, cost, seconds) VALUES "
            "(%s, %s, 'analyze', 'm', 0.28, NULL), "
            "(%s, %s, 'analyze', 'm', 0.56, NULL), "
            "(NULL, %s, 'check', 'm', 0.14, NULL)",
            (u1, T0 - timedelta(days=2), u2, T0 - timedelta(days=1), T0),
        )
    # 14 天：总费用 0.98，活跃用户 2 人（0.28 + 0.56 = 0.84），全站日均 0.0700，人均每天 0.84 / 28 = 0.0300
    out14 = shiye(monkeypatch, capsys, "site-usage", "--days", "14")
    assert "近 14 天全站费用 $0.9800" in out14
    assert "统计口径：14 天，活跃用户 2 人，全站日均 $0.0700，人均每天 $0.0300" in out14
    assert u1.hex in out14 and u2.hex in out14 and "运营检查" in out14

    # 默认按当月（2026-12-20 为第 20 天）
    out_month = shiye(monkeypatch, capsys, "site-usage")
    assert "本月全站费用 $0.9800" in out_month
    assert "统计口径：20 天，活跃用户 2 人" in out_month
    assert f"人均每天 ${Decimal('0.84') / Decimal(40):.4f}" in out_month

    shiye(monkeypatch, capsys, "site-usage", "--days", "0", code=2)
