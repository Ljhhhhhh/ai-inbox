"""多用户模式的运营命令。只处理账号、邀请、等级和费用，不读任何收录内容。"""
import argparse
import ipaddress
import sys
from datetime import timedelta
from decimal import Decimal
from pathlib import Path
from uuid import UUID

from .errors import ApiError
from .util import iso

COMMANDS = ("user-add", "user-list", "user-set", "user-export", "user-delete", "invite-add", "invite-list", "invite-revoke",
            "plan-list", "plan-set", "site-usage", "preflight")
GB = 1024 ** 3
# plan-set 的参数名、列名、类型
PLAN_FIELDS = (("label", "label", str), ("daily-model-calls", "daily_model_calls", int),
               ("monthly-cost-usd", "monthly_cost_usd", float), ("daily-social-calls", "daily_social_calls", int),
               ("monthly-transcribe-minutes", "monthly_transcribe_minutes", int), ("storage-gb", "storage_bytes", float))


def add_parsers(sub) -> None:
    c = sub.add_parser("user-add", help="多用户模式：新建用户，输出用户编号")
    c.add_argument("--email")
    c.add_argument("--plan", default="trial")
    sub.add_parser("user-list", help="多用户模式：列出用户、等级和本月用量")
    c = sub.add_parser("user-set", help="多用户模式：改等级、邮箱，停用或启用")
    c.add_argument("user_id")
    c.add_argument("--plan")
    c.add_argument("--email")
    g = c.add_mutually_exclusive_group()
    g.add_argument("--disable", dest="status", action="store_const", const="disabled")
    g.add_argument("--enable", dest="status", action="store_const", const="active")
    c = sub.add_parser("user-export", help="多用户模式：导出指定用户的完整数据到 ZIP 文件")
    c.add_argument("user_id")
    c.add_argument("out", type=Path)
    c = sub.add_parser("user-delete", help="多用户模式：彻底注销并清除用户全部数据与附件")
    c.add_argument("user_id")
    c.add_argument("--yes", action="store_true", help="确认彻底删除，不可恢复")
    c = sub.add_parser("invite-add", help="多用户模式：发邀请码，只显示一次")
    c.add_argument("--plan", default="trial")
    c.add_argument("--days", type=int, default=14, help="有效天数，0 表示不过期")
    c.add_argument("--email", help="只允许这个邮箱使用")
    c.add_argument("--count", type=int, default=1)
    sub.add_parser("invite-list", help="多用户模式：列出邀请码状态（不含邀请码本身）")
    sub.add_parser("invite-revoke", help="多用户模式：作废未使用的邀请码").add_argument("invite_id")
    sub.add_parser("plan-list", help="多用户模式：列出等级和上限")
    c = sub.add_parser("plan-set", help="多用户模式：修改等级上限，立即生效")
    c.add_argument("name")
    for flag, column, kind in PLAN_FIELDS:
        c.add_argument(f"--{flag}", dest=column, type=kind)
    c = sub.add_parser("site-usage", help="多用户模式：全站和各用户费用及人均日成本")
    c.add_argument("--days", type=int, help="统计最近 N 个自然日（默认统计当月）")
    c = sub.add_parser("preflight", help="多用户模式：上线前配置、数据库、隐私占位与可选 SMTP 自检")
    c.add_argument("--smtp-to", help="发送一封真实测试邮件以验证 SMTP 凭据与 TLS")
    c.add_argument("--strict", action="store_true", help="存在告警项时也返回非零退出码")


def _uuid(p: argparse.ArgumentParser, text: str, what: str) -> UUID:
    try:
        return UUID(text)
    except ValueError:
        p.error(f"{what}格式不对。")


def _email(p: argparse.ArgumentParser, text: str | None) -> str | None:
    if text is None:
        return None
    from . import login
    try:
        return login.normalize_email(text)
    except ApiError as e:
        p.error(e.message)


def _plan(p: argparse.ArgumentParser, conn, name: str) -> None:
    if not conn.execute("SELECT 1 FROM plans WHERE name = %s", (name,)).fetchone():
        p.error(f"没有 {name} 这个等级，可用 shiye plan-list 查看。")


def run(p: argparse.ArgumentParser, a: argparse.Namespace) -> None:
    import psycopg
    try:
        _run(p, a)
    except psycopg.errors.UniqueViolation:
        p.error("这个邮箱已经属于另一个用户。")


def _run(p: argparse.ArgumentParser, a: argparse.Namespace) -> None:
    from . import db, login, quota
    if a.cmd == "user-add":
        email = _email(p, a.email)
        with db.control_tx() as conn:
            _plan(p, conn, a.plan)
        print(db.add_user(email=email, plan=a.plan).hex)
        return
    if a.cmd == "user-export":
        from . import portability
        uid = _uuid(p, a.user_id, "用户编号")
        with db.control_tx() as conn:
            if not conn.execute("SELECT 1 FROM users WHERE id = %s", (uid,)).fetchone():
                p.error("没有这个用户。")
        with db.use_user(uid):
            counts = portability.export_to_path(a.out)
        print(f"已导出到 {a.out}（条目={counts['items']} 附件={counts['attachments']} "
              f"消息={counts['messages']} 提醒={counts['reminders']} 问答={counts['questions']}）")
        return
    if a.cmd == "user-delete":
        from . import account_ops
        uid = _uuid(p, a.user_id, "用户编号")
        if not a.yes:
            p.error("彻底注销不可恢复，请显式传入 --yes 确认。")
        with db.control_tx() as conn:
            if not conn.execute("SELECT 1 FROM users WHERE id = %s", (uid,)).fetchone():
                p.error("没有这个用户。")
        account_ops.delete_user(uid)
        print(f"已彻底注销用户 {uid.hex}")
        return
    with db.control_tx() as conn:
        if a.cmd == "user-list":
            _, _, month, next_month = quota.periods(quota.now())
            used = {r["user_id"]: r for r in quota.site_usage(conn)[1]}
            for u in conn.execute("SELECT * FROM users ORDER BY created_at, id"):
                r = used.get(u["id"], {"calls": 0, "seconds": 0, "cost": 0})
                print(u["id"].hex, "有效" if u["status"] == "active" else "已停用", iso(u["created_at"]), u["plan"],
                      u["email"] or "-", f"本月调用={r['calls']} 转写分钟={r['seconds'] / 60:.0f} 费用=${r['cost']:.4f}")
        elif a.cmd == "user-set":
            uid = _uuid(p, a.user_id, "用户编号")
            if not conn.execute("SELECT 1 FROM users WHERE id = %s", (uid,)).fetchone():
                p.error("没有这个用户。")
            if a.plan:
                _plan(p, conn, a.plan)
            changes = {"plan": a.plan, "email": _email(p, a.email), "status": a.status}
            changes = {k: v for k, v in changes.items() if v is not None}
            if not changes:
                p.error("没有要修改的内容。")
            conn.execute(f"UPDATE users SET {', '.join(f'{k} = %s' for k in changes)} WHERE id = %s", (*changes.values(), uid))
            if a.status == "disabled":  # 已发出的配对码一并作废，令牌本身在停用期间无法使用
                conn.execute("DELETE FROM pairing_codes WHERE user_id = %s", (uid,))
            print("已更新")
        elif a.cmd == "invite-add":
            _plan(p, conn, a.plan)
            email = _email(p, a.email)
            if not 1 <= a.count <= 100 or a.days < 0:
                p.error("数量须为 1 到 100，有效天数不能为负。")
            expires = quota.now() + timedelta(days=a.days) if a.days else None
            for _ in range(a.count):
                code = login.new_invite_code()
                conn.execute("INSERT INTO invites (code_hash, plan, email, expires_at) VALUES (%s, %s, %s, %s)",
                             (login.invite_hash(code), a.plan, email, expires))
                print(code)
        elif a.cmd == "invite-list":
            for r in conn.execute("SELECT * FROM invites ORDER BY created_at, id"):
                state = ("已使用" if (r["used_by"] or r["used_at"]) else "已作废" if r["revoked_at"]
                         else "已过期" if r["expires_at"] and r["expires_at"] <= quota.now() else "可用")
                print(r["id"], state, r["plan"], r["email"] or "-",
                      "到期 " + iso(r["expires_at"]) if r["expires_at"] else "不过期", r["used_by"].hex if r["used_by"] else "")
        elif a.cmd == "invite-revoke":
            done = conn.execute("UPDATE invites SET revoked_at = now() WHERE id = %s AND used_by IS NULL AND used_at IS NULL AND revoked_at IS NULL "
                                "RETURNING id", (_uuid(p, a.invite_id, "邀请编号"),)).fetchone()
            if not done:
                p.error("没有这个未使用的邀请码。")
            print("已作废")
        elif a.cmd == "plan-list":
            for r in conn.execute("SELECT * FROM plans ORDER BY monthly_cost_usd, name"):
                print(f"{r['name']} {r['label']} 每天模型调用={r['daily_model_calls']} 每月费用=${r['monthly_cost_usd']} "
                      f"每天社媒解析={r['daily_social_calls']} 每月转写分钟={r['monthly_transcribe_minutes']} "
                      f"附件空间={r['storage_bytes'] / GB:g}GB")
        elif a.cmd == "plan-set":
            _plan(p, conn, a.name)
            changes = {column: getattr(a, column) for _, column, _ in PLAN_FIELDS if getattr(a, column) is not None}
            if not changes:
                p.error("没有要修改的内容。")
            if "storage_bytes" in changes:
                changes["storage_bytes"] = int(changes["storage_bytes"] * GB)
            if any(k != "label" and v < 0 for k, v in changes.items()):
                p.error("上限不能为负。")
            conn.execute(f"UPDATE plans SET {', '.join(f'{k} = %s' for k in changes)} WHERE name = %s",
                         (*changes.values(), a.name))
            print("已更新")
        elif a.cmd == "site-usage":
            from . import account_ops
            if a.days is not None and a.days < 1:
                p.error("天数须大于 0。")
            cap = quota.get_settings().site_monthly_budget_usd
            day, _, month, _ = quota.periods(quota.now())
            if a.days is not None:
                total, rows = quota.site_usage(conn, days=a.days)
                month_total, _ = quota.site_usage(conn)
                span_days = a.days
                print(f"近 {span_days} 天全站费用 ${total:.4f}（本月累计 ${month_total:.4f}，上限 ${cap:g}"
                      + ("，已暂停付费功能" if month_total >= quota.money(cap) else "") + "）")
            else:
                total, rows = quota.site_usage(conn)
                span_days = max(1, (day - month).days + 1)
                print(f"本月全站费用 ${total:.4f}，上限 ${cap:g}" + ("，已暂停付费功能" if total >= quota.money(cap) else ""))
            real_rows = [r for r in rows if r["user_id"] not in (None, account_ops.DELETED_USER_ID)]
            real_cost = sum((r["cost"] for r in real_rows), Decimal(0))
            daily_site = total / Decimal(span_days)
            if real_rows:
                per_user_day = real_cost / Decimal(len(real_rows) * span_days)
                print(f"统计口径：{span_days} 天，活跃用户 {len(real_rows)} 人，全站日均 ${daily_site:.4f}，人均每天 ${per_user_day:.4f}")
            else:
                print(f"统计口径：{span_days} 天，活跃用户 0 人，全站日均 ${daily_site:.4f}")
            for r in rows:
                who = ("运营检查" if r["user_id"] is None
                       else "已注销用户" if r["user_id"] == account_ops.DELETED_USER_ID
                       else r["user_id"].hex)
                print(who, f"调用={r['calls']} "
                      f"转写分钟={r['seconds'] / 60:.0f} 费用=${r['cost']:.4f}")
        elif a.cmd == "preflight":
            _preflight(p, conn, smtp_to=a.smtp_to, strict=a.strict)


def _private_proxy_hosts(hosts_csv: str) -> list[str]:
    bad: list[str] = []
    for raw in hosts_csv.split(","):
        host = raw.strip().lower().strip("[]")
        if not host:
            continue
        if host in ("localhost",) or host.endswith((".local", ".internal", ".localhost")):
            bad.append(host)
            continue
        try:
            if not ipaddress.ip_address(host).is_global:
                bad.append(host)
        except ValueError:
            pass
    return bad


def _preflight(p: argparse.ArgumentParser, conn, *, smtp_to: str | None, strict: bool) -> None:
    from . import db, login, privacy, quota, reccache
    from .config import get_settings

    s = get_settings()
    fails, warns = 0, 0

    def report(level: str, msg: str) -> None:
        nonlocal fails, warns
        print(f"[{level}] {msg}")
        if level == "FAIL":
            fails += 1
        elif level == "WARN":
            warns += 1

    if s.fetch_allow_private_hosts.strip():
        report("FAIL", "SHIYE_FETCH_ALLOW_PRIVATE_HOSTS 已设置，多用户模式必须留空。")
    else:
        report("OK", "SHIYE_FETCH_ALLOW_PRIVATE_HOSTS 为空。")

    missing_prices = [f"SHIYE_{n.upper()}" for n in quota.required_prices() if getattr(s, n) is None]
    if missing_prices:
        report("FAIL", "启用的付费服务缺少单价配置：" + "、".join(missing_prices))
    else:
        report("OK", "付费服务单价配置完整。")

    if s.fetch_proxy.strip():
        bad_hosts = _private_proxy_hosts(s.fetch_proxy_hosts)
        if bad_hosts:
            report("FAIL", "SHIYE_FETCH_PROXY_HOSTS 包含内网或本机主机：" + "、".join(bad_hosts))
        else:
            report("OK", "SHIYE_FETCH_PROXY_HOSTS 未发现本机或内网字面地址。")

    if not (s.smtp_host and s.smtp_from):
        report("FAIL", "缺少 SHIYE_SMTP_HOST 或 SHIYE_SMTP_FROM，邮箱登录将不可用。")
    else:
        report("OK", f"SMTP 已配置（{s.smtp_host}:{s.smtp_port}，{s.smtp_security}）。")
        if smtp_to:
            try:
                login.send_test_mail(smtp_to)
                report("OK", "SMTP 测试邮件已发送。")
            except ApiError as e:
                report("FAIL", f"SMTP 测试收件地址无效：{e.message}")
            except Exception as e:
                report("FAIL", f"SMTP 测试发信失败（{type(e).__name__}）。")

    expected = {int(f.name[:4]) for f in db.CONTROL_MIGRATIONS.glob("[0-9]*.sql")}
    applied = {r["version"] for r in conn.execute("SELECT version FROM schema_migrations")}
    if expected - applied:
        report("FAIL", "control schema 存在未执行迁移，请先运行 shiye migrate。")
    else:
        report("OK", f"control schema 迁移已最新（共 {len(applied)} 项）。")

    try:
        s.data_dir.mkdir(parents=True, exist_ok=True)
        probe = s.data_dir / ".preflight.tmp"
        probe.write_text("ok", encoding="utf-8")
        probe.unlink()
        if not s.cache_key:
            reccache._file_key()
        report("OK", f"数据目录可写（{s.data_dir}）。")
    except OSError as e:
        report("FAIL", f"数据目录不可写（{type(e).__name__}）。")

    if s.public_base_url.strip().lower().startswith("https://"):
        report("OK", f"对外地址已启用 HTTPS（{s.public_base_url}）。")
    else:
        report("WARN", f"SHIYE_PUBLIC_BASE_URL 未使用 HTTPS（当前：{s.public_base_url}），对外上线前请配置 TLS。")

    if s.trusted_proxies.strip():
        report("OK", f"已配置可信反向代理网段（{s.trusted_proxies}）。")
    else:
        report("WARN", "未设置 SHIYE_TRUSTED_PROXIES；若部署在 Nginx/Caddy 后，请配置代理网段以防限流误伤。")

    placeholders = [m for m in ("[运营公司全称", "privacy@example.com", "公司办公地址", "ICP / APP 备案号")
                    if m in privacy.PRIVACY_MARKDOWN]
    if placeholders:
        report("WARN", "隐私政策仍含上线前占位符：" + "、".join(placeholders))
    else:
        report("OK", "隐私政策主体、联系与备案信息已补齐。")

    hb = conn.execute("SELECT max(seen_at) AS seen FROM worker_heartbeat").fetchone()["seen"]
    if hb and (quota.now() - hb).total_seconds() <= 60:
        report("OK", "后台 worker 心跳正常。")
    else:
        report("WARN", "未检测到近 60 秒内的 worker 心跳（若尚未启动 worker 可忽略）。")

    users_n = conn.execute("SELECT count(*) AS n FROM users WHERE status = 'active'").fetchone()["n"]
    invites_n = conn.execute(
        "SELECT count(*) AS n FROM invites WHERE used_by IS NULL AND used_at IS NULL AND revoked_at IS NULL "
        "AND (expires_at IS NULL OR expires_at > %s)", (quota.now(),)
    ).fetchone()["n"]
    report("OK", f"当前有效用户 {users_n} 人，可用邀请码 {invites_n} 个，全站月预算上限 ${s.site_monthly_budget_usd:g}。")

    if fails or (strict and warns):
        print(f"自检未通过：FAIL={fails} WARN={warns}", file=sys.stderr)
        sys.exit(1)
    print(f"自检通过：FAIL=0 WARN={warns}")


