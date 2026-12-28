import argparse
import json
import logging
import sys
from pathlib import Path
from uuid import UUID

from . import admin
from .config import get_settings

# 多用户模式下这些命令只作用于 --user 指定的用户
PER_USER = ("pair-code", "devices", "revoke", "agent-add", "new-epoch", "reindex", "purge-originals", "usage", "eval-search",
            "import")


def agent_help(s) -> str:
    url = s.public_base_url.rstrip("/") + "/mcp"
    off = "" if s.mcp_enabled else "\n注意：服务端还没打开 MCP，请设置 SHIYE_MCP_ENABLED=true 后重启。"
    return f"""
令牌只显示这一次。先放进环境变量 SHIYE_AGENT_TOKEN（不要写进项目文件），再接入：

Claude Code：
  claude mcp add --transport http --scope user shiye {url} --header 'Authorization: Bearer ${{SHIYE_AGENT_TOKEN}}'

Codex：
  codex mcp add shiye --url {url} --bearer-token-env-var SHIYE_AGENT_TOKEN{off}"""


def main() -> None:
    p = argparse.ArgumentParser(prog="shiye", description="拾页服务端")
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("migrate", help="执行数据库迁移")
    sub.add_parser("api", help="启动 API")
    sub.add_parser("worker", help="启动后台进程")
    sub.add_parser("pair-code", help="生成一次性配对码")
    sub.add_parser("devices", help="列出设备")
    sub.add_parser("revoke", help="撤销设备").add_argument("device_id")
    e = sub.add_parser("new-epoch", help="从备份恢复后执行，使客户端重新全量同步。默认撤销全部设备")
    e.add_argument("--keep-devices", action="store_true", help="保留备份中的设备，仅在确认备份之后没有撤销过设备时使用")
    e.add_argument("--version-floor", type=int, default=0, help="恢复前旧库对外发布的最大实体或提醒计划版本")
    sub.add_parser("reindex", help="重建检索索引")
    sub.add_parser("purge-originals", help="丢弃已提炼记录中保存的原文正文（不可恢复），并重建这些记录的索引")
    imp = sub.add_parser("import", help="从导出 ZIP 无损导入到空数据库或空用户空间")
    imp.add_argument("zip_path", type=Path)
    v = sub.add_parser("eval-search", help="用题目文件测检索命中率，不改动任何数据")
    v.add_argument("path", type=Path)
    v.add_argument("--mode", choices=["hybrid", "fulltext"], default="hybrid")
    sub.add_parser("check-ai", help="用一句固定文本验证智能体可用")
    sub.add_parser("usage", help="按用途和模型列出近期调用次数与用量").add_argument("--days", type=int, default=7)
    o = sub.add_parser("openapi", help="导出 OpenAPI")
    o.add_argument("path", type=Path)
    g = sub.add_parser("agent-add", help="签发 Agent 令牌，只显示一次")
    g.add_argument("name")
    g.add_argument("--access", choices=["read", "manage"], default="read")
    admin.add_parsers(sub)
    for name in PER_USER:
        sub.choices[name].add_argument("--user", help="用户编号，多用户模式必填")
    a = p.parse_args()
    s = get_settings()
    logging.basicConfig(level=s.log_level, format="%(asctime)s %(levelname)s %(name)s %(message)s")
    for noisy in ("httpx", "httpcore", "trafilatura"):
        logging.getLogger(noisy).setLevel(logging.WARNING)
    from . import db
    user = None
    if a.cmd in admin.COMMANDS and not s.multi_user:
        p.error(f"{a.cmd} 只用于多用户模式。")
    if a.cmd in PER_USER:
        if not s.multi_user and a.user is not None:
            p.error("单人模式不接受 --user。")
        if s.multi_user:
            if a.user is None:
                p.error(f"多用户模式下 {a.cmd} 需要 --user <用户编号>。")
            user = find_user(p, a.user)
    with db.use_user(user):
        run_command(p, a, s)
    db.close_pool()
    sys.exit(0)


def find_user(p: argparse.ArgumentParser, text: str) -> UUID:
    from . import db
    try:
        uid = UUID(text)
    except ValueError:
        p.error("用户编号格式不对。")
    with db.control_tx() as conn:
        if not conn.execute("SELECT 1 FROM users WHERE id = %s", (uid,)).fetchone():
            p.error("没有这个用户。")
    return uid


def run_command(p: argparse.ArgumentParser, a: argparse.Namespace, s) -> None:
    from . import db
    if a.cmd in admin.COMMANDS:
        admin.run(p, a)
    elif a.cmd == "migrate":
        done = db.migrate()
        print("已执行：" + ", ".join(done) if done else "数据库已是最新版本。")
    elif a.cmd == "api":
        import uvicorn
        # 不让 uvicorn 按 X-Forwarded-For 改写来源地址，可信代理由 SHIYE_TRUSTED_PROXIES 决定
        uvicorn.run("shiye.main:app", host=s.host, port=s.port, access_log=False, log_config=None, proxy_headers=False)
    elif a.cmd == "worker":
        from .worker import main as run
        run()
    elif a.cmd == "openapi":
        from .main import app
        a.path.write_text(json.dumps(app.openapi(), ensure_ascii=False, indent=1) + "\n", "utf-8")
    elif a.cmd == "usage":
        from .usage import format_report, report
        days = max(1, a.days)
        with db.tx() as conn:
            print(format_report(report(conn, days), days))
    elif a.cmd == "eval-search":
        from .evalsearch import run
        print(run(a.path, a.mode))
    elif a.cmd == "check-ai":
        from .llm import check
        print(json.dumps(check(), ensure_ascii=False, indent=2))
    elif a.cmd == "import":
        from . import portability
        try:
            counts = portability.import_zip(a.zip_path)
        except portability.ImportError as e:
            p.error(str(e))
        print(f"已导入：条目={counts['items']} 附件={counts['attachments']} "
              f"消息={counts['messages']} 提醒={counts['reminders']} 问答={counts['questions']}")
    else:
        from . import auth
        with db.write() as conn:
            if a.cmd == "pair-code":
                c = auth.new_code(conn)
                print(f"{c['code']}\n有效至 {c['expires_at']}\n{c['pairing_uri']}")
                # 只在终端里画二维码；脚本读取输出时仍然只有上面三行。
                if sys.stdout.isatty():
                    import segno

                    print("用手机上的拾页扫码连接：")
                    segno.make(c["pairing_uri"], error="m").terminal(compact=True, border=2)
            elif a.cmd == "agent-add":
                name = a.name.strip()
                if not 1 <= len(name) <= 100:
                    p.error("名称须为 1 到 100 个字符。")
                token = auth.new_agent(conn, name, a.access)
                print(token)
                # 只在终端里给接入示例；脚本读取时仍然只有令牌一行。
                if sys.stdout.isatty():
                    print(agent_help(s))
            elif a.cmd == "devices":
                for d in conn.execute("SELECT * FROM devices ORDER BY paired_at"):
                    kind = f"Agent（{'读取' if d['access'] == 'read' else '管理'}）" if d["kind"] == "agent" else d["platform"]
                    print(d["id"], kind, d["name"], "已撤销" if d["revoked_at"] else "有效")
            elif a.cmd == "revoke":
                print("已撤销" if auth.revoke(conn, a.device_id, {"id": None}) else "")
            elif a.cmd == "new-epoch":
                from .recovery import after_restore
                left = after_restore(conn, a.keep_devices, a.version_floor)
                print("已更新同步周期，客户端将重新全量同步。" + ("" if left else "全部设备需要重新配对。"))
                for d in left:
                    print("仍有效：", d["id"], d["platform"], d["name"])
            elif a.cmd == "reindex":
                from .store import reindex
                ids = [r["id"] for r in conn.execute("SELECT id FROM items WHERE deleted_at IS NULL")]
                for i in ids:
                    reindex(conn, i)
                print(f"已重建 {len(ids)} 条记录的索引。")
            elif a.cmd == "purge-originals":
                from .processing import purge_original
                from .store import reindex
                ids = [r["item_id"] for r in conn.execute(
                    "SELECT DISTINCT s.item_id FROM snapshots s JOIN items i ON i.id = s.item_id "
                    "WHERE s.paragraphs <> '[]'::jsonb AND i.analysis IS NOT NULL")]
                for i in ids:
                    purge_original(conn, i)
                    reindex(conn, i)
                print(f"已丢弃 {len(ids)} 条记录的原文。")


if __name__ == "__main__":
    main()
