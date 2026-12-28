# 拾页服务端

FastAPI 与 PostgreSQL 16。API 与后台进程分开运行，任务保存在数据库中，进程中断后会继续。接口见 [`../contracts/v1.md`](../contracts/v1.md) 和 [`../contracts/openapi.json`](../contracts/openapi.json)。

## 本机运行

需要 `uv`、Python 3.12，以及 PostgreSQL 16 的 `initdb`、`pg_ctl`、`psql`。

```sh
cd server
uv sync --all-groups --extra semantic
scripts/dev.sh up       # API 在 127.0.0.1:18741，数据全部在 server/.run
scripts/dev.sh pair     # 显示一次性配对码，10 分钟有效
scripts/dev.sh status
scripts/dev.sh down
```

`scripts/dev.sh reset` 会清空数据，所有设备要重新配对。

验收时另起一套，互不影响。后续命令带同样的变量：

```sh
SHIYE_RUN_DIR=/tmp/shiye-accept SHIYE_PORT=18751 SHIYE_PG_PORT=18752 \
  SHIYE_PUBLIC_BASE_URL=http://127.0.0.1:18751 scripts/dev.sh up
```

Android 模拟器用 `http://10.0.2.2:<端口>` 访问。`/v1/ready` 返回 200 表示数据库和后台进程都已就绪。

## 配置

复制 `.env.example` 为 `.env`。智能体、转写、语义检索和知识库默认关闭，关闭时收录、原文、全文检索和提醒照常工作，客户端会显示关闭原因。

| 能力 | 可选项 | 说明 |
|---|---|---|
| 智能体 | `grok_cli`、`pi_cli`、`openai_compatible` | 内容会发送到对应的模型服务。CLI 需要先在本机登录 |
| 转写 | `whisper_cpp`、`openai_compatible` | `ggml-base` 会听错专业词，中文建议 `small` 或更大的模型 |
| 语义检索 | `fastembed`、`openai_compatible` | `fastembed` 在本机推理，首次使用时下载模型 |
| 精选知识 | Obsidian、Basic Memory | 只写入用户确认过的内容 |
| X 与 GitHub 抓取 | `SHIYE_FETCH_PROXY` | 只对 `SHIYE_FETCH_PROXY_HOSTS` 中的主机使用代理 |

Grok CLI 建议使用独立目录，避免加载个人钩子和配置。在终端执行 `GROK_HOME=/srv/shiye/grok grok login`，再设置 `SHIYE_GROK_HOME`。容器内没有 Grok CLI 和 Pi，容器部署请用 `openai_compatible`。

修改 `.env` 后执行 `scripts/dev.sh restart`，再检查模型是否可用：

```sh
scripts/dev.sh run check-ai
```

其他管理命令用法相同：本机运行 `scripts/dev.sh run <命令>`，容器部署运行 `docker compose exec api shiye <命令>`。

## 容器部署

```sh
cd server
cp .env.example .env && chmod 600 .env    # 填写 SHIYE_DB_PASSWORD 和 SHIYE_PUBLIC_BASE_URL
docker compose up -d --build --wait
docker compose exec api shiye pair-code
```

在终端里执行时，`pair-code` 会同时打印二维码，安卓客户端可直接扫码连接；二维码里的服务器地址取自 `SHIYE_PUBLIC_BASE_URL`。

使用云端转写时，在 `.env` 设置 `SHIYE_STT_PROVIDER=openai_compatible`、`SHIYE_STT_BASE_URL`、`SHIYE_STT_MODEL`、`SHIYE_STT_API_KEY`（示例见 `.env.example`）。需要在容器内本地转写时，在 `.env` 设置 `SHIYE_IMAGE_TARGET=with-whisper`、`SHIYE_MODELS_PATH`、`SHIYE_STT_PROVIDER` 和 `SHIYE_STT_WHISPER_MODEL`。

云端语音转写与识图、文本调用一起计入 `SHIYE_AI_MAX_CALLS_PER_DAY`（本机 whisper 不计）。查看近几天的次数、失败数、token、音频时长和费用：

```sh
docker compose exec api shiye usage --days 7
```

识图模型默认会思考时，可用 `SHIYE_VISION_REASONING_EFFORT=none` 关闭（OpenRouter 写法，只影响识图请求）。

配图识别、视频画面识别和语音转写结果会加密暂存 24 小时，避免重新提炼时重复调用。密钥取 `SHIYE_CACHE_KEY`，未设置时在数据卷生成 `cache.key`（0600）。备份脚本不包含密钥，恢复后旧暂存自动作废。

分类准确率可用固定样例实测（真实调用模型，计入上限）。镜像不含 `scripts/`，需要挂载进去：

```sh
docker compose run --rm -v "$PWD/scripts:/app/scripts:ro" api python scripts/category_check.py
```

服务默认只监听本机。从外网访问时，在前面放置 TLS 反向代理，不要直接公开端口。

## 让其他 Agent 读写拾页（MCP）

Claude Code、Codex 可以查找和读取收件箱，有管理授权时还能存入想法、笔记和待办。工具与限制见[契约第 13 节](../contracts/v1.md)。读到的内容会发给该 Agent 使用的模型服务商。

1. 打开：在 `.env` 设置 `SHIYE_MCP_ENABLED=true`，确认 `SHIYE_PUBLIC_BASE_URL` 是 Agent 实际访问的地址，重启服务。
2. 签发：每个 Agent 一个令牌，默认只读，需要写入才加 `--access manage`。令牌只显示一次。

```sh
docker compose exec api shiye agent-add "Claude Code" --access manage    # 本机运行用 scripts/dev.sh run agent-add …
```

3. 接入：把令牌放进环境变量 `SHIYE_AGENT_TOKEN`，不要写进项目文件。

```sh
claude mcp add --transport http --scope user shiye https://shiye.example.com/mcp --header 'Authorization: Bearer ${SHIYE_AGENT_TOKEN}'
codex mcp add shiye --url https://shiye.example.com/mcp --bearer-token-env-var SHIYE_AGENT_TOKEN
```

4. 撤销：`shiye devices` 找到 Agent 的 ID，再执行 `shiye revoke <ID>`，立即失效。它存过的记录保留并仍标明来源。

反向代理必须保留原始 `Host`，否则 `/mcp` 一律返回 421。nginx 默认会改写，需要：

```nginx
proxy_set_header Host $http_host;
```

能在你电脑上执行命令的 Agent 与你同权，这套授权防的是误操作和经由 MCP 的越权。

## 多用户模式

设置 `SHIYE_MULTI_USER=true` 后，每个用户在同一个 PostgreSQL 里有自己的 schema，附件和缩略图放在 `data_dir/users/<用户编号>/`。账号、邀请、等级和费用账目放在 `control` schema，不存收录内容。向量模型缓存和 `cache.key` 全站共用（验证码的服务端密钥也由它派生）。默认不设置，单人模式的行为、数据和已配对设备都不变。隐私政策公开页面见 `GET /privacy`（正文位于 `docs/privacy-policy.md` 并随镜像内置）。

两种模式不能共用数据库：请用空数据库开启。数据库里已有单人数据时多用户模式拒绝启动和迁移，反过来也一样。

### 启动要求

- 每个启用的付费服务都要配单价（美元），缺一项 `api` 和 `worker` 就拒绝启动：

  | 启用的服务 | 需要的配置 |
  |---|---|
  | `SHIYE_AI_PROVIDER=openai_compatible` | `SHIYE_AI_PRICE_INPUT`、`SHIYE_AI_PRICE_OUTPUT`（每百万 token） |
  | 识图用另一个模型或地址 | `SHIYE_VISION_PRICE_INPUT`、`SHIYE_VISION_PRICE_OUTPUT` |
  | `SHIYE_STT_PROVIDER=openai_compatible` | `SHIYE_STT_PRICE_PER_MINUTE` |
  | `SHIYE_SOCIAL_PROVIDER=tikhub` | `SHIYE_SOCIAL_PRICE_PER_CALL`（按你实际调用的最贵接口填） |
  | `SHIYE_EMBED_PROVIDER=openai_compatible` | `SHIYE_EMBED_PRICE_INPUT`（每百万 token） |

- 不能设置 `SHIYE_FETCH_ALLOW_PRIVATE_HOSTS`。
- `SHIYE_FETCH_PROXY_HOSTS` 里**不要加内网主机**：这些主机经代理访问，不做公网地址校验，任何用户都能借它访问。

### 邮箱登录

配置 `SHIYE_SMTP_HOST`、`SHIYE_SMTP_PORT`（默认 465）、`SHIYE_SMTP_SECURITY`（`tls` 默认，或 `starttls`）、`SHIYE_SMTP_USERNAME`、`SHIYE_SMTP_PASSWORD`、`SHIYE_SMTP_FROM`。一定走 TLS，`starttls` 升级失败就不发。没配 SMTP 时登录接口返回不可用。

登录验证码默认用纯文本发出。发件链路通过真实邮箱投递验收后，可设 `SHIYE_LOGIN_EMAIL_FORMAT=html` 启用海景品牌模板。

放在反向代理后面时，用 `SHIYE_TRUSTED_PROXIES`（代理直连过来的 IP 或网段，逗号分隔）让限流看到真实来源。默认不信任任何 `X-Forwarded-For`，此时所有请求在限流上算同一个来源。频率可调：`SHIYE_LOGIN_EMAIL_INTERVAL_SECONDS`（60）、`SHIYE_LOGIN_EMAIL_HOURLY`（5）、`SHIYE_LOGIN_EMAIL_DAILY`（10，自然日）、`SHIYE_LOGIN_IP_HOURLY`（20）、`SHIYE_LOGIN_DAILY`（200，全站发信数）。

### 运营命令

```sh
shiye migrate                       # 先迁移公共部分，再逐个迁移用户；失败会指出用户编号，修好后重跑
shiye invite-add --plan trial --days 14 [--email 邮箱] [--count 3]   # 邀请码只显示这一次
shiye invite-list                   # 状态，不含邀请码
shiye invite-revoke <邀请编号>
shiye user-add [--email 邮箱] [--plan standard]   # 输出用户编号
shiye user-list                     # 编号、状态、创建时间、等级、邮箱、本月用量
shiye user-set <用户编号> [--plan …] [--email …] [--disable | --enable]
shiye user-export <用户编号> <out.zip>   # 导出完整便携 ZIP（0600 权限，不打印正文）
shiye user-delete <用户编号> --yes  # 彻底注销并清空该用户数据库与附件目录
shiye plan-list
shiye plan-set <trial|standard|premium> [--daily-model-calls N] [--monthly-cost-usd X] [--daily-social-calls N] [--monthly-transcribe-minutes N] [--storage-gb X] [--label 名称]
shiye site-usage [--days 14]        # 本月（或近 N 天）全站费用、各用户费用及活跃用户人均日成本
shiye preflight [--smtp-to 邮箱] [--strict]  # 上线前配置、迁移、隐私占位与可选 SMTP 自检
shiye pair-code --user <用户编号>    # 给这个用户的设备配对
shiye import <export.zip> [--user <用户编号>]  # 无损导入到空自托管库（单人）或空账号（多用户）
```

`pair-code`、`devices`、`revoke`、`agent-add`、`new-epoch`、`reindex`、`purge-originals`、`usage`、`eval-search`、`import` 在多用户模式下都要带 `--user <用户编号>`。`check-ai` 不属于任何用户，只记全站费用。停用后该用户的请求、任务和提醒推进立即停止（正在跑的任务退回队列），启用后恢复。改等级立即生效，不用重启。

### 额度和费用

- 等级上限见[方案第 3 节](../docs/multi-user-plan.md)。全站每月费用上限 `SHIYE_SITE_MONTHLY_BUDGET_USD`（默认 20），到顶后所有人花钱的处理暂停，下月恢复；收录、全文搜索和提醒照常。天和月按 Asia/Shanghai。
- 调用前按估价占用额度，返回后换成接口给的费用；接口没给就按单价和用量算；超时、中途断开、5xx、返回无法解析、进程被杀时保留估价。明确没有计费的失败记 0（次数和转写分钟仍计）：连接没建立，或被 408、499 以外的 4xx 拒绝；TikHub 只对返回 200 的请求计费，规则相同。模型请求带 `max_tokens`（`SHIYE_AI_MAX_OUTPUT_TOKENS`，默认 16000），估价按这个输出上限和「一个字算一个输入 token」计算。
- 超出上限的部分只可能来自单次实际费用高于估价（例如单价填低了），最多是同时进行中的调用数乘以单次超出额。

### 与单人模式的区别

- Obsidian、Basic Memory、`grok_cli`、`pi_cli` 不可用，配置了任何一项会拒绝启动。
- `SHIYE_GITHUB_TOKEN` 全站共用，建议使用没有私有权限的令牌。即使有权限，也只读取公开仓库。
- `SHIYE_ADMIN_TOKEN` 无效，配对码只能由命令行、邮箱登录或该用户已配对的设备生成。
- `SHIYE_AI_MAX_CALLS_PER_DAY` 和 `SHIYE_SOCIAL_MAX_CALLS_PER_DAY` 不起作用，由等级决定。
- 配对时客户端必须声明支持账号隔离，现有版本的 macOS 和安卓客户端会被拒绝。
- 密钥无效、余额不足等运营者的问题，用户只看到「暂时不可用」，具体原因在日志里。多用户模式下，提炼没有成功时（包括超额、服务暂时不可用、输出超过上限，以及超时、模型报错、限流、返回无法识别等重试耗尽）会保留原文正文，供之后手动重试，直到提炼成功丢弃或记录被彻底删除。
- `scripts/backup.sh` 和 `scripts/restore.sh` 自动识别单人与多用户模式；多用户单人恢复用 `scripts/restore-user.sh`，到期备份清理用 `scripts/prune-backups.sh`。
- `scripts/category_check.py` 只用于单人模式。

## 备份、恢复与迁移

```sh
scripts/backup.sh /path/to/backups                                # 单人/多用户自动适配，可在运行时执行
scripts/restore.sh /path/to/backups/<备份> --yes                  # 单人或整站多用户恢复（支持中断续跑）
scripts/restore-user.sh /path/to/backups/<备份> <user_id> --yes   # 仅恢复单个用户，不触碰其他用户；默认拒绝复活已注销账号（加 --recreate 强制重建并撤销旧设备）
scripts/prune-backups.sh /path/to/backups --days 30 [--dry-run]   # 清理超过保留天数的 shiye-* 备份目录
shiye import /path/to/shiye-export.zip                            # 将托管导出的 ZIP 无损导入到全新自托管单人库
```

备份含全部收录内容，未加密，请放在受保护的位置。恢复会先校验备份，损坏或单/多用户模式不匹配时不做改动。整站恢复前的数据保留在数据库 `shiye_before_restore` 和 `/data/attachments.old`（多用户为 `/data/users.old`），单用户恢复前该用户附件保留在 `/data/users/<hex>.old`，确认无误后再删除。建议通过定时任务每日运行 `scripts/prune-backups.sh <备份根目录> --days 30`，确保注销账号数据在灾备到期后彻底清除。

恢复后：

- 客户端会自动重新全量同步，尚未上传的内容仍会补传。
- 在原机器上恢复时，已撤销的设备保持撤销。在新机器上恢复时，所有设备需要重新配对，本地未上传的内容不受影响。
- 已安排的提醒会要求手机重新登记。
- 备份之后删除的记录会重新出现。
- 外部笔记库不在备份范围内。

## 升级与回退

```sh
scripts/backup.sh /path/to/backups
# 在 .env 中把 SHIYE_IMAGE_TAG 改为新版本号
docker compose up -d --build --wait
```

迁移在启动前自动执行。若新版本没有改动数据库，换回旧的 `SHIYE_IMAGE_TAG` 并重新启动即可。若已改动，旧版本会拒绝启动，此时换回旧标签，再用升级前的备份执行 `scripts/restore.sh`。升级前保留旧镜像。

## 故障处理

| 现象 | 处理 |
|---|---|
| `/v1/ready` 返回 503，`worker: stale` | 后台进程未运行，查看 `docker compose logs worker` 或 `scripts/dev.sh logs` |
| 条目显示智能体未授权 | 重新登录对应 CLI 或更换密钥，再在条目上重试 |
| 达到每日调用上限 | 次日恢复，或提高 `SHIYE_AI_MAX_CALLS_PER_DAY` |
| 微信、知乎等提示验证或禁止访问 | 在客户端补录正文 |
| 检索结果缺失 | 执行 `shiye reindex` |
| 换了向量模型后语义搜索没有结果 | 执行 `shiye reindex`，由后台进程重算向量 |
| 想知道检索找得准不准 | 执行 `shiye eval-search <题目文件>`，格式见 `scripts/eval_search.json` |
| 设备丢失 | 在另一台设备上撤销，或执行 `shiye revoke <设备 ID>` |

## 测试

```sh
uv run pytest                 # 自带临时 PostgreSQL，不访问外网，不调用真实模型
uv run ruff check .
.venv/bin/python scripts/drill.py   # 在独立 compose 项目中演练单人备份恢复与升级回退
.venv/bin/python scripts/drill_multi_user.py  # 在独立 compose 项目中演练多用户只读容器、单用户恢复与整站恢复
```

`SHIYE_TEST_MULTI=1 uv run pytest` 让整套测试以多用户模式再跑一遍。

本机装有 `basic-memory` 时，测试会对临时目录运行真实命令。`scripts/real_check.py` 用真实模型检查完整流程，会产生模型调用。
