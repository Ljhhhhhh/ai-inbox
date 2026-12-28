"""浮标隐私政策正文与安全 HTML 渲染（随服务端包内置，兼容只读容器）。"""
import html
import re

PRIVACY_MARKDOWN = """# 浮标隐私政策

生效日期：2026 年 12 月 26 日

欢迎使用「浮标」（拾页个人收件箱客户端及托管服务）。本服务由 **[运营公司全称，正式上线前补齐]**（以下简称「我们」）负责运营。本政策用直白的语言说明我们收集哪些信息、如何存储与处理、哪些内容会发送给第三方服务商，以及你如何随时带走或彻底删除自己的数据。

如对本政策有任何疑问，或需要行使数据导出、注销等权利，请联系：

- 服务地址：https://buoy.plusdoit.com
- 运营主体：**[运营公司全称，正式上线前补齐]**
- 联系邮箱：**[privacy@example.com]**
- 联系地址：**[公司办公地址，正式上线前补齐]**
- 备案信息：**[ICP / APP 备案号，正式上线前补齐]**

## 1. 我们收集的信息与系统权限

我们只收集提供个人收件箱、多端同步、提醒和智能处理所必需的信息：

- **账号与登录信息**：你的电子邮箱地址、邀请码使用记录、登录验证码的带密钥摘要（服务端不保存验证码明文），以及用于防刷限流的请求频率记录。
- **设备信息**：客户端生成的设备标识、设备名称、系统平台、应用版本、时区、通知权限状态和最近在线时间，用于多端同步、设备管理和到点提醒状态判断。
- **你主动收录与产生的内容**：你保存的文字、网页与社媒链接、笔记、语音录音及转写文本、图片和文档附件、围绕单条记录的对话、跨记录问答、待办状态与提醒安排，以及你的个性化设置（分类、判断维度、个人背景说明等）。
- **客户端系统权限**：仅在你主动使用对应功能时申请——麦克风（录制语音）、系统通知（发送你确认过的提醒）、相机（扫码配对设备或拍照收录）、相册与文件选择（添加附件）。拒绝非必要权限不影响文字与链接收录。

## 2. 数据存储与隔离方式

- **境内存储**：托管服务的数据库与附件均存储在中华人民共和国境内服务器。
- **按用户独立隔离**：在多用户托管模式下，每位用户在数据库中拥有独立的 schema（独立表空间）和独立的磁盘附件目录，与其他用户的数据在查询范围和文件路径上彼此隔离。
- **自托管选择**：你也可以自行部署单人自托管版本，把全部数据留在自己的服务器上。

## 3. 第三方模型、语音转写与链接解析

- **按需发送**：只有当你触发对应智能处理（文章提炼、单条对话、跨记录问答、图片或视频画面识别、语音转写、语义向量检索、社媒链接解析）时，服务端才会把完成该次处理所需的必要内容发送给对应的服务提供方。
- **境内已备案模型**：文字提炼、对话、问答等智能处理调用中华人民共和国境内已备案的大模型服务。
- **可随时关闭**：你可以在客户端设置中关闭智能处理；关闭或未触发时，收录、全文检索、多端同步和提醒照常工作，不会向模型服务商发送你的收录内容。
- **公开链接解析**：当你收录公开网页或社媒链接时，服务端会代为抓取该链接内容用于提炼；部分境外网站链接在境内网络环境下可能无法抓取，此时仅保存链接本身，你可自行补录正文。

## 4. 链接原文与短期暂存规则

- **提炼成功后丢弃原文**：链接文章的正文快照仅用于生成提炼结果。提炼成功后，服务端会立即丢弃原文快照正文，只保留标题、作者、来源站点等元信息与提炼结果。
- **提炼未成功时的保留**：在多用户模式下，如因额度用尽、服务暂时不可用、输出超限或重试耗尽导致提炼未成功，服务端会暂时保留该条记录的原文正文，方便你之后手动重试，直到提炼成功丢弃或该记录被彻底删除。
- **短期识别暂存**：配图识别、视频画面识别、语音转写结果以及上游社媒解析结果仅做短期暂存（默认 24 小时，识别结果按记录隔离并加密暂存），用于避免重新提炼时重复调用；删除记录时立即清除，到期自动清理。

## 5. 你的权利：导出、迁移、删除与注销

- **完整导出与自托管迁移**：你可以随时在客户端导出包含全部未删记录、设置、对话、提醒和附件的完整 ZIP 压缩包（内含可重建格式的 `portable.json`），并可通过服务端命令行无损导入你自行部署的自托管版本，数据随时可以带走。
- **删除单条记录**：删除单条记录后，该记录会立即从列表、检索、回顾和问答中隐藏，关联提醒自动取消。回收期默认 24 小时（期内可恢复），期满后服务端彻底清除正文、附件、对话与检索索引。
- **彻底注销账号**：你可以在客户端设置中发起彻底注销，或联系我们协助注销账号。

## 6. 账号注销与灾备备份保留期

- **线上立即清空**：注销确认后，服务端会立即停用账号、使全部已配对设备和配对码失效，并在事务内彻底删除你的独立数据库 schema、账号记录、验证码与频控记录，同时清空磁盘上的附件与缩略图目录。已使用的邀请码保持作废状态；为核算全站预算上限，已发生的费用汇总数字会以匿名方式保留，不再关联你的账号编号、邮箱或任何收录内容。
- **灾备备份最长保留 30 天**：为防范硬件故障或误操作导致数据丢失，服务端会定期创建全站灾备备份。灾备备份最长保留 **30 天**，到期后由自动清理脚本彻底删除。在备份到期前，默认恢复流程会拒绝复活已注销的账号。

## 7. 政策更新

如果本政策有实质性变化（例如新增第三方服务商、调整存储或保留期限），我们会更新文首生效日期并在客户端内提示。继续使用本服务即表示你已知悉更新后的政策。
"""


def _inline(text: str) -> str:
    escaped = html.escape(text, quote=False)
    escaped = re.sub(r"`([^`]+)`", r"<code>\1</code>", escaped)
    escaped = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", escaped)
    return escaped


def render_html(markdown_text: str = PRIVACY_MARKDOWN) -> str:
    """将简单 Markdown 安全转换为独立 HTML 页面（不加载外部资源）。"""
    parts: list[str] = []
    in_list = False
    for raw_line in markdown_text.strip().splitlines():
        line = raw_line.strip()
        if not line:
            if in_list:
                parts.append("</ul>")
                in_list = False
            continue
        if line.startswith("# "):
            if in_list:
                parts.append("</ul>")
                in_list = False
            parts.append(f"<h1>{_inline(line[2:].strip())}</h1>")
        elif line.startswith("## "):
            if in_list:
                parts.append("</ul>")
                in_list = False
            parts.append(f"<h2>{_inline(line[3:].strip())}</h2>")
        elif line.startswith("- "):
            if not in_list:
                parts.append("<ul>")
                in_list = True
            parts.append(f"<li>{_inline(line[2:].strip())}</li>")
        else:
            if in_list:
                parts.append("</ul>")
                in_list = False
            parts.append(f"<p>{_inline(line)}</p>")
    if in_list:
        parts.append("</ul>")
    body = "\n".join(parts)
    return f"""<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>浮标隐私政策</title>
<style>
  :root {{
    color-scheme: light dark;
    --bg: #f8f6f1;
    --card: #ffffff;
    --ink: #1f2421;
    --muted: #5a635e;
    --line: #e4e0d8;
    --code-bg: #f0ece3;
  }}
  @media (prefers-color-scheme: dark) {{
    :root {{
      --bg: #141817;
      --card: #1b211f;
      --ink: #ecebe7;
      --muted: #a6afa9;
      --line: #2b3330;
      --code-bg: #252d2a;
    }}
  }}
  * {{ box-sizing: border-box; }}
  body {{
    margin: 0;
    padding: 28px 16px 56px;
    background: var(--bg);
    color: var(--ink);
    font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Noto Sans SC", "Hiragino Sans GB", sans-serif;
    line-height: 1.75;
    font-size: 16px;
  }}
  main {{
    max-width: 740px;
    margin: 0 auto;
    padding: 32px 28px;
    background: var(--card);
    border: 1px solid var(--line);
    border-radius: 14px;
  }}
  h1 {{
    margin: 0 0 12px;
    font-size: 26px;
    line-height: 1.3;
    letter-spacing: -0.01em;
  }}
  h2 {{
    margin: 28px 0 10px;
    padding-top: 16px;
    border-top: 1px solid var(--line);
    font-size: 18px;
    line-height: 1.4;
  }}
  p {{ margin: 0 0 12px; }}
  ul {{ margin: 0 0 14px; padding-left: 22px; }}
  li {{ margin: 6px 0; }}
  code {{
    padding: 1px 6px;
    border-radius: 4px;
    background: var(--code-bg);
    font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
    font-size: 0.9em;
  }}
  @media (max-width: 560px) {{
    main {{ padding: 22px 18px; }}
    h1 {{ font-size: 22px; }}
  }}
</style>
</head>
<body>
<main>
{body}
</main>
</body>
</html>
"""
