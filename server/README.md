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

## 备份与恢复

```sh
scripts/backup.sh /path/to/backups              # 可在运行时执行，输出备份目录
scripts/restore.sh /path/to/backups/<备份> --yes  # 覆盖现有数据
```

备份含全部收录内容，未加密，请放在受保护的位置。恢复会先校验备份，损坏时不做改动。恢复前的数据保留在数据库 `shiye_before_restore` 和 `/data/attachments.old`，确认无误后再删除。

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
.venv/bin/python scripts/drill.py   # 在独立 compose 项目中演练备份恢复与升级回退
```

本机装有 `basic-memory` 时，测试会对临时目录运行真实命令。`scripts/real_check.py` 用真实模型检查完整流程，会产生模型调用。
