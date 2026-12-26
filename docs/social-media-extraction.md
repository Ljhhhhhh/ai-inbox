# 社媒内容解析技术设计规范

本文是「拾页（ai-inbox）」云端社媒内容解析能力的设计与实现唯一依据，涵盖小红书、抖音、微信公众号、X（Twitter）和 B站五大平台。后续开发必须遵守本文定义的边界、状态机、安全约束与分阶段顺序。

## 1. 目标范围与运行环境

- **目标平台**：小红书（`xiaohongshu`）、抖音（`douyin`）、微信公众号（`wechat`）、X（`x`）、B站（`bilibili`）。
- **部署形态**：云端 Docker Compose（见 `server/compose.yaml` 与 `server/Dockerfile`），默认 `read_only: true` 只读根文件系统，可写目录仅 `/data` 持久化卷和 1 GiB `/tmp` tmpfs，镜像已内置 `ffmpeg`。
- **总体策略**：**免费直连优先 + TikHub 统一兜底 + 单 `extract` Job 闭环完成多模态提取**。

## 2. 必须遵守的架构红线

1. **收录接口保持同步无阻塞**：`POST /v1/items`（`server/shiye/items.py:capture`）严禁发起任何外网请求。短链展开、页面/API 解析与媒体处理全部在 `worker` 的 `extract` 阶段异步执行。
2. **单 `extract` Job 闭环，禁止拆分异步子作业汇合**：严禁让父 `extract` 完成后再派生独立 `extract_attachment` / `transcribe` 子任务异步汇合。所有步骤（短链展开 → 文本/元数据获取 → 临时媒体下载 → Vision OCR 或 STT 转写 → 生成最终 `Snapshot` → 入队 `analyze`）必须在**同一个 `extract` job 生命周期内**完成，天然复用 `jobs.fence`、`cancel_processing`、`reprocess`、`manual_content` 与 worker 租约续约/取消机制。
3. **禁止复用用户 `attachments` 表存抓取媒体**：`server/shiye/store.py` 对 `attachments` 使用 `SELECT *`，且 `server/shiye/models.py` 中 `Attachment(Out)` 启用 `extra="forbid"`；同时 `run_reply`、删除、导出与客户端详情页都把 `attachments` 视为用户上传附件。社媒多模态提取只在 `/tmp` 临时目录处理，提取结果写入 `Snapshot` 后立即清理临时文件。若未来需要长期展示社媒原图，必须新建独立表（如 `extracted_assets`）与显式字段投影接口，不得改动用户附件契约。
4. **枚举演进先双端后服务端**：在服务端输出 `xiaohongshu`、`douyin`、`bilibili` 之前，必须先为 macOS（`macos/Sources/Shiye/Models.swift`）和 Android（`android/app/src/main/java/app/fubiao/mobile/Models.kt`、`RecordRow.kt`）补齐新平台定义与未知枚举回退（回退 `.web` / 通用链接），避免旧客户端整条记录解码失败。
5. **全链路 SSRF 防护与子进程隔离**：所有外发 HTTP 请求（短链重定向、第三方 API、媒体 CDN 下载、由 `yt-dlp` 解析出的媒体直链）都必须在 Python 侧通过公网 IP 固定校验、域名白名单、重定向次数上限与流式字节限额。`ffmpeg` 只能读取已落地在 `/tmp` 临时目录的本地文件（`-protocol_whitelist file,pipe`），严禁把任意远端 URL 直接传给 `ffmpeg` 下载。
6. **原文可溯源与诚实范围**：图文 OCR、平台字幕、口播转写统一按结构化小标题写入 `Snapshot.paragraphs`，不改写作者原文，保证 `run_analyze` 的 `ground()` 逐字核对。**原文用后即弃**：`run_analyze` 写入提炼结果（或 analyze 彻底失败）后调用 `purge_original()` 清空 `Snapshot.paragraphs`，原文不进入检索，也不随提炼保存引文；重新提炼时 `reprocess` 自动改走 `extract` 重新获取（可命中 `social_fetch_cache` 短期缓存，默认 24 小时后由 worker 清理）。任一多模态环节未开启、超限或失败时，明确标为 `coverage="partial"` 并在 `extraction.message` 说明原因（例外：识图未开启的视频，口播转写成功时仍为 `full`，但 `message` 说明未读取画面；`ffprobe` 确认无音轨的视频，画面识别成功且无其他缺失时按 `full` 处理，并在 `message` 说明依据画面提炼）。**识别结果加密暂存 24 小时**（`server/shiye/reccache.py`，表 `recognition_cache`）：成功的配图识别、画面识别和语音转写以 Fernet 密文保存，仅供重新提炼时免去重复调用。缓存键含媒体标识（URL 中不随签名变化的部分）、种类、图片序号、模型、提示词版本，转写还含语言；按 `item_id` 隔离，删除记录时立即清除，到期由 worker 清理且读取时也检查到期。密钥取 `SHIYE_CACHE_KEY`，未设置时在 `/data/cache.key` 生成（0600），不进数据库、日志、导出和备份脚本。密钥丢失或密文损坏按未命中处理并删除该行。命中时不调用模型、不计入调用上限；转写和画面都命中时不再下载视频。暂存不进检索、接口和导出，`purge_original()` 行为不变。

## 3. 单 `extract` Job 执行流水线

```text
POST /v1/items（纯本地入库，入队 extract）
  │
  ▼
worker: run_extract(job, cancelled)
  ├─ 1. 短链展开与规范化（xhslink / v.douyin.com / b23.tv / t.co）
  │     └─ 得到最终 canonical_url、稳定平台 ID 与最终 source_kind
  ├─ 2. 分层解析（server/shiye/social.py + fetch.py）
  │     ├─ Layer 1 [免费优先]：公众号直连 / FxTwitter(X) / yt-dlp(B站字幕) / trafilatura(通用网页)
  │     └─ Layer 2 [TikHub 统一兜底]：先查 social_fetch_cache → 未命中时原子预留配额并调用 TikHub → 写缓存
  ├─ 3. 多模态补全（仅在 /tmp 临时目录，透传 cancelled 事件，finally 清理）
  │     ├─ 图文帖（含配图且 Vision 可用）：最多 3 张并行下载识别，按原图顺序组装配图段落
  │     ├─ 有字幕视频（B站）：直接清洗字幕 → 组装字幕段落。不下载媒体，因此也不识别画面
  │     ├─ 无字幕视频：口播与画面分别处理。STT 可用则转写；Vision 可用则抽最多 6 帧、一次请求识别
  │     └─ 未开启 Vision/STT 或超限/部分失败：保留已得文字，标 coverage="partial" 并写明原因
  ├─ 4. 写库栅栏与原子提交
  │     └─ write() 事务内校验 fence(conn, job) 且未被 manual_content 覆盖
  │        → 写 Snapshot → 更新 items 元数据/canonical_url/source_kind → start_stage("analyze") → reindex()
  └─ 5. 子步骤失败重试时，重跑 extract 优先命中 social_fetch_cache，不重复消耗 TikHub 额度
```

### 3.1 短链展开与去重边界

- **展开方式**（`fetch.expand_url`）：每跳先做 SSRF 校验；HEAD 返回任何错误（如 `xhslink.com/o/…` 对 HEAD 回 404）都改用 GET 再试；一旦离开短链域名立即停止跟随，不继续追目标站的跳转（海外服务器访问 `www.xiaohongshu.com` 会被导向 `rednote.com` 登录错误页，追过去会被误判为普通网页）。
- **同步去重不变**：`capture()` 仅对已规范化的链接按现有规则合并去重。
- **异步展开冲突处理**：`run_extract` 展开短链后更新当前条目的 `canonical_url` 和 `source_kind`（保留原始 `url` 与 `raw_text` 不变）。若发现数据库中已存在相同 `canonical_url` 的其他未删除条目，**不异步删除或合并当前条目**（避免客户端已创建记录突然收到 `410`），而是照常写入本条快照（可直接复用缓存结果节省外部调用）。
- **元数据写入优先级**：永远不覆盖用户主动修改过的字段（`title_source='user'`、`type_source='user'`、`body_edited=true`）。`title`、`author`、`site_name`、`published_at` 仅在本次 `extract` 成功落库时按“结构化接口 > 网页 meta > 自动回退值”更新。

### 3.2 快照段落组织格式

合并后的纯文本通过 `paragraphs_from_text` / `numbered` 生成段落，确保 `run_analyze` 能按节号和逐字原话引用：

- **图文帖**：
  ```markdown
  # 帖文正文
  （作者原始文案，保留自然段与标签）

  # 配图内容（共 N 张）
  ## 图 1
  画面描述：……
  图中文字：
  ……
  ```
- **视频画面**（与口播转写同在一个 Snapshot）：
  ```markdown
  # 画面内容
  ## 约 00:12
  画面描述：……
  图中文字：
  ……
  ```
- **音视频帖**：
  ```markdown
  # 视频简介
  （标题与简介）

  # 字幕内容（或：口播转写）
  （按自然句或语义段落切分，避免单段过长）
  ```

### 3.3 视频口播与画面

- **音源与画面源分开传递**（`Fetched.media_audio` / `media_video`）。抖音的 `audio_url` 取自 `music.play_url`，是配乐而不是口播，有视频时转写一律用视频里的声音。B站转写用独立音频流，抽帧另选视频流（360p 以上中最小的 H.264）。
- **抽帧**（`server/shiye/frames.py`）：在本地文件上均匀取最多 36 个候选帧，按时间分段优先取变化最大处，去掉几乎相同的帧，最多保留 6 帧。`ffmpeg` 只读本地文件（`-protocol_whitelist file,pipe`），支持取消与超时。
- **覆盖规则**：口播与画面都成功为 `full`；`ffprobe` 确认无音轨、画面识别成功且无其他缺失时按 `full` 处理，并在 `message` 说明「视频无音轨，以下依据画面提炼。」；有音轨（或无法确认无音轨）但识别结果为空时不得断言无音轨，标为 `partial` 并保守提示「未识别到有效人声，以下依据画面提炼。」；未开启语音转写或转写失败、仅取得画面时标为 `partial` 并写明具体原因；只有口播而画面识别失败为 `partial`；识图未开启时只转写，仍按 `full` 并在 `message` 说明。纯音频没有画面可取，不算失败。超时长、超体积规则与原来一致。

## 4. 五大平台分层路由规则

| 平台 (`source_kind`) | 域名与短链 | 规范化稳定键 | Layer 1（免费优先） | 触发 Layer 2 降级条件 | Layer 2（TikHub 兜底） | 多模态策略 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `xiaohongshu` | `xiaohongshu.com`、`www.xiaohongshu.com`、`xhslink.com` | `xiaohongshu.com/explore/{note_id}` | 仅短链展开提取 `note_id` | 始终走 Layer 2（未配置时报错提示补录） | 小红书笔记详情接口（区分图文与视频） | 图文：前 `N` 张图走 Vision OCR；视频：音频流走 STT（视频笔记的 `image_list` 只是封面，有视频流时丢弃，不走 OCR） |
| `douyin` | `douyin.com`、`www.douyin.com`、`iesdouyin.com`、`v.douyin.com` | `douyin.com/video/{aweme_id}` 或 `/note/{aweme_id}` | 仅短链展开提取 `aweme_id` | 始终走 Layer 2（未配置时报错提示补录） | 抖音作品详情接口（兼容视频与图文） | 图文：配图走 Vision OCR；视频：抽音轨走 STT |
| `wechat` | `mp.weixin.qq.com` | 保留现有 `__biz/mid/idx/sn` 规则 | 保留现有 `fetch._wechat` 直连（0 成本） | 命中 `verification_required`、`empty_content`、403 或 429 | TikHub 公众号正文接口 | 正文直出 `Snapshot` |
| `x` | `x.com`、`twitter.com`、`mobile.x.com`、`t.co` | `https://x.com/{user}/status/{id}` | FxTwitter API（`api.fxtwitter.com/{user}/status/{id}`），失败回退原 `oembed` | 401/403/404、长文仍截断或需完整 Thread | TikHub X/Twitter 推文详情接口 | 含配图且 Vision 可用时 OCR（最多 4 张） |
| `bilibili` | `bilibili.com`、`m.bilibili.com`、`b23.tv` | `bilibili.com/video/{bvid}`（或 `/opus/{id}`） | `yt-dlp --dump-single-json --skip-download --no-cache-dir` 提取简介与 CC 字幕 | 命中 412 风控、字幕需登录、空结果或失败 | TikHub B站视频详情/字幕接口 | 有字幕直接拼快照；无字幕且在时长上限内抽音轨走 STT |

> **云端现实前提**：B站 `yt-dlp` 在云机房 IP 下可能触发 WBI/playurl 412 或字幕需登录；FxTwitter 属于无 SLA 社区接口。两者的任何失败都必须可捕获、可降级到 TikHub 或输出清晰的 `partial`/错误提示，不得假定免费层 100% 稳定。

## 5. 模块结构与数据库迁移

### 5.1 服务端模块清单

- `server/shiye/urls.py`：扩展平台识别、短链域名识别与规范化函数（保持纯本地无网络）。
- `server/shiye/social.py`（新增）：
  - 统一数据结构：`SocialPayload`（元信息、正文、字幕、图片 URL 列表、音视频候选流、平台请求头 `Referer/UA`、`coverage`、`note`、`provider`）。
  - 抽象接口：`SocialProvider`（目前实现 `TikHubProvider`，预留后续扩展其他供应商）。
  - 免费层适配器：短链展开、`FxTwitter`、`BilibiliYtDlp`。
  - 缓存与原子配额访问封装。
- `server/shiye/fetch.py`：
  - 扩展 `Fetched` 承载 `final_url`、`resolved_kind`、`media_images`、`media_audio`、`media_headers`、`provider`。
  - 提供统一的公网安全流式下载函数 `download_to_path(...)`（复用 `_PinnedBackend` 校验、白名单主机、限重定向、限体积、校验 MIME 与文件魔数、支持 `cancelled` 中断）。
- `server/shiye/processing.py`：
  - 在 `run_extract` 中整合短链结果回写、临时目录多模态补全（直接调用 `media.prepare_image_for_vision` + `llm.complete(ImageExtractOut)` 及 `transcribe.transcribe()`，复用其 `ai_usage` 计费与超时控制）、`Snapshot` 拼装与写库栅栏。
- `server/shiye/config.py` & `server/.env.example`：新增 `SHIYE_SOCIAL_*` 与 `SHIYE_TIKHUB_*` 配置项。
- `server/shiye/api_ai.py`：`/v1/capabilities` 的 `sources` 数组动态透出 `xiaohongshu`、`douyin`、`bilibili` 当前可用状态与说明。
- `server/pyproject.toml`：补充 `yt-dlp` 与 `pillow` 依赖，并同步 `uv.lock`。

### 5.2 数据库迁移：`server/shiye/migrations/0006_social_media.sql`

```sql
-- 上游社媒解析结果短期缓存：防止多模态或分析重试时重复调用付费接口
CREATE TABLE IF NOT EXISTS social_fetch_cache (
  provider text NOT NULL,
  platform text NOT NULL,
  canonical_key text NOT NULL,
  payload jsonb NOT NULL,
  schema_version int NOT NULL DEFAULT 1,
  fetched_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  PRIMARY KEY (provider, platform, canonical_key)
);
CREATE INDEX IF NOT EXISTS social_fetch_cache_expires
  ON social_fetch_cache (expires_at);

-- 每日原子配额表：防止多 worker 并发穿透预算上限
CREATE TABLE IF NOT EXISTS external_fetch_quota (
  provider text NOT NULL,
  quota_date date NOT NULL,
  used_calls int NOT NULL DEFAULT 0,
  PRIMARY KEY (provider, quota_date)
);

-- 外部解析调用审计日志（不记录密钥与完整正文）
CREATE TABLE IF NOT EXISTS external_fetch_usage (
  id bigserial PRIMARY KEY,
  job_id uuid,
  item_id uuid,
  provider text NOT NULL,
  platform text NOT NULL,
  endpoint text NOT NULL,
  cache_hit bool NOT NULL DEFAULT false,
  ok bool NOT NULL DEFAULT false,
  error_code text,
  latency_ms int,
  at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS external_fetch_usage_at
  ON external_fetch_usage (provider, at DESC);
```

- 原子配额预留采用单条 SQL：`INSERT INTO external_fetch_quota ... ON CONFLICT DO UPDATE SET used_calls = used_calls + 1 WHERE used_calls < %s RETURNING used_calls`，确保多 worker 并发时不会超额。
- `worker.py` 的周期清理 `tick()` 增加过期 `social_fetch_cache` 与超期 `external_fetch_usage` 清理。

## 6. 配置项、限额与错误码

### 6.1 环境变量默认值

| 变量名 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `SHIYE_SOCIAL_FXTWITTER_ENABLED` | `true` | X 优先走 FxTwitter |
| `SHIYE_SOCIAL_YTDLP_ENABLED` | `true` | B站优先走 `yt-dlp` 查元数据与字幕 |
| `SHIYE_SOCIAL_YTDLP_BIN` | `yt-dlp` | `yt-dlp` 可执行路径 |
| `SHIYE_SOCIAL_PROVIDER` | `none` | 兜底聚合提供方：`none` / `tikhub` |
| `SHIYE_TIKHUB_API_KEY` | `None` | TikHub API Key（`SecretStr`，不落日志） |
| `SHIYE_TIKHUB_BASE_URL` | `https://api.tikhub.io` | TikHub 服务地址 |
| `SHIYE_SOCIAL_MAX_CALLS_PER_DAY` | `100` | 付费聚合 API 每日调用上限（UTC 日历日） |
| `SHIYE_SOCIAL_CACHE_TTL_HOURS` | `24` | 上游解析结果缓存时长（小时） |
| `SHIYE_SOCIAL_FETCH_MEDIA` | `true` | 是否下载媒体执行 Vision OCR / STT |
| `SHIYE_SOCIAL_MAX_IMAGES` | `20` | 单条帖文最多自动 OCR 的配图张数（超出提示 `partial`） |
| `SHIYE_SOCIAL_IMAGE_CONCURRENCY` | `3` | 单条帖文同时下载并识别的配图数 |
| `SHIYE_VISION_REASONING_EFFORT` | 空 | 仅识图请求（配图、画面、图片附件）发送 `reasoning.effort`；`none` 关闭思考 |
| `SHIYE_CACHE_KEY` | 空 | 识别结果暂存的密钥；空则生成 `/data/cache.key` |
| `SHIYE_SOCIAL_MAX_IMAGE_BYTES` | `10485760` | 单张图片上限（10 MiB） |
| `SHIYE_SOCIAL_MAX_AUDIO_BYTES` | `104857600` | 单条音视频下载上限（100 MiB） |
| `SHIYE_SOCIAL_MAX_AUDIO_SECONDS` | `1200` | 自动 STT 最长时长（20 分钟，超出标 `partial` 不自动转写） |
| `SHIYE_SOCIAL_MEDIA_CONCURRENCY` | `2` | 进程内同时下载/处理社媒大媒体的并发信号量上限 |

### 6.2 错误码与重试策略

| `error_code` | `retryable` | 适用场景 |
| :--- | :--- | :--- |
| `provider_unavailable` | `false` | 平台需要聚合兜底但 `SHIYE_SOCIAL_PROVIDER=none` |
| `provider_unauthorized` | `false` | TikHub Key 无效或余额不足（401/402） |
| `provider_budget_exceeded` | `false` | 达到 `SHIYE_SOCIAL_MAX_CALLS_PER_DAY` 上限 |
| `provider_schema_changed` | `false` | 上游返回结构与预期映射不符，记录脱敏键名供排查 |
| `rate_limited` | `true` | 上游 429，遵循 `Retry-After` 退避 |
| `subtitle_login_required` | `false` | 免费层字幕需要登录（配置 TikHub 时自动降级，未配置时提示） |
| `media_download_failed` | `true` / 降级 `partial` | CDN 临时超时/签名失效；若已有文字文案则降级为 `partial` |
| `media_too_large` | 降级 `partial` | 媒体超过字节上限，跳过该媒体并说明原因 |
| `duration_exceeded` | 降级 `partial` | 视频超过自动转写时长上限，保留简介并说明原因 |

## 7. 安全、CDN 与容器运维约束

1. **CDN 请求头与格式兼容**：按平台白名单附带必要 `Referer` 与 `User-Agent`；下载图片时校验魔数/MIME（支持 JPEG/PNG/WebP/GIF，经 Pillow 规范化为 JPEG 再喂 Vision）；下载音频时优先选择纯音频流，遇合并视频流先校验大小后下载到 `/tmp` 再由本地 `ffmpeg` 抽音轨；若为分离流或 `m3u8` 需限定音频轨并受总字节上限保护。
2. **只读容器与 `/tmp` 保护**：
   - `yt-dlp` 必须传 `--no-cache-dir` 且禁止写 `$HOME`。
   - 所有临时下载放在 `tempfile.TemporaryDirectory(prefix="shiye-social-")`（位于 `/tmp`），任何异常或取消必须在 `finally` 删除。
   - 通过 `SHIYE_SOCIAL_MEDIA_CONCURRENCY` 信号量限制并发媒体下载，避免多个长视频同时打满 1 GiB `/tmp` tmpfs。
   - `transcribe.transcribe()` 需支持传入 `max_seconds` 参数（默认保持语音附件 7200s，社媒转写传 `SHIYE_SOCIAL_MAX_AUDIO_SECONDS`）。
3. **超时与成本保护**：TikHub 请求单次超时固定为可控值（如 25s），网络超时若可能已被上游处理，重试前应明确记录审计日志；图片 Vision 复用 `ai_usage` 每日配额限制。

## 8. 契约与客户端兼容顺序

实现时严格遵守以下先后顺序，且同步更新相关测试：

1. **客户端先行兼容**：
   - `macos/Sources/Shiye/Models.swift`：`SourceKind` 新增 `xiaohongshu`（小红书）、`douyin`（抖音）、`bilibili`（B站），并实现容错 `init(from:)` 将未来未知值回退为 `.web`。
   - `android/app/src/main/java/app/fubiao/mobile/Models.kt` 与 `RecordRow.kt`：补充 3 个平台域名识别、中文名称与链接图标映射。
2. **服务端模型与契约导出**：
   - 扩展 `server/shiye/models.py` 的 `Source.kind` Literal。
   - 运行 `shiye openapi ../contracts/openapi.json` 重新导出 OpenAPI，并同步更新 `contracts/v1.md`（包含 `source.kind`、`extraction.error_code` 与变更记录）。
   - 确保 `server/tests/test_contract.py` 全量通过。

## 9. 分阶段实施计划与验收矩阵

### Phase 1：平台识别、客户端兼容与免费层（纯文本/字幕）
- 完成客户端 `source.kind` 兼容与服务端 `urls.py` 扩展、短链展开（带 SSRF 防护）。
- 实现 `FxTwitter`（X）与 `yt-dlp`（B站简介与 CC 字幕）免费适配器，保持公众号现有直连。
- 更新 `contracts/openapi.json`、`contracts/v1.md` 与 `/v1/capabilities`。
- 补充离线单元测试（全部使用本地 mock/fixture，不访问外网）。

### Phase 2：TikHub 统一兜底、缓存与原子配额
- 新增迁移 `0006_social_media.sql`（缓存表、原子配额表、审计表）及 `tick()` 过期清理。
- 实现 `TikHubProvider` 对五大平台的字段映射与降级路由（小红书/抖音直走；公众号/X/B站失败降级）。
- 新增手动实测脚本 `server/scripts/social_check.py`（仅人工执行，不进 `pytest`），用真实 TikHub Key 校准 5 平台字段映射。

### Phase 3：单 Job 多模态闭环（图文 Vision OCR + 音视频 STT）
- 实现安全媒体流式下载、`ffmpeg` 本地抽音轨、Vision OCR 与 STT 结果拼入 `Snapshot`。
- 完整实现优雅降级（无 Vision / 无 STT / 超图数 / 超时长 / 部分 CDN 失败 → `partial` + 明确说明）。
- 补齐并发信号量、临时目录清理与 `cancelled` 中断测试。

### 必跑测试与回归矩阵（每个 Phase 完成前必须验证）
- `cd server && uv run pytest`（全程零外网、零真实模型依赖）与 `uv run ruff check .`。
- 契约一致性：`server/tests/test_contract.py` + macOS/Android 未知 `source.kind` 解码测试。
- 关键异常与边界测试：
  - `cancel_processing` 中断在途下载/OCR/STT，无残留写入、无临时文件泄漏；
  - 提取过程中用户提交 `manual_content`，旧 `extract` 写库栅栏拒绝覆盖；
  - `reprocess` 重跑时命中 `social_fetch_cache`，不二次扣除 `external_fetch_quota`；
  - 并发触发配额边界时原子拦截，不超 `SHIYE_SOCIAL_MAX_CALLS_PER_DAY`；
  - 短链展开后命中已有 `canonical_url` 不删除当前条目；
  - 短链与 CDN 重定向指向内网 IP（如 `127.0.0.1`、`169.254.169.254`）被拦截为 `blocked_address`；
  - 超过最大图数/最大时长/最大字节，以及未开启 Vision 或 STT 时正确降级为 `partial` 且仍可完成 `analyze`。
