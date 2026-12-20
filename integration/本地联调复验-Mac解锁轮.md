# 拾页 V1 本地真实联调复验（Mac 图形会话解锁轮）

**结论：本轮优先复验项全部通过。** 在 Mac 图形会话解锁（`CGSSessionScreenIsLocked=nil`、`AXIsProcessTrusted=true`、`CGPreflightScreenCaptureAccess=true`）环境下，使用已交付 Mac 包 `67f41618`、Android APK `2f2a746c`（仅现有 ARM64 模拟器 `emulator-5582`）与冻结服务端（`fetch.py` `40b9f760`、`processing.py` `e853f743`、`items.py` `e89644d6`），在隔离端口（`18941–18944`、临时 PostgreSQL 16.14、独立 `SHIYE_DATA_DIR`）完成了真实 Mac UI 与真实 Android 模拟器双端联调。

证据目录：[evidence/mac-unlocked-r5/](evidence/mac-unlocked-r5/) · [版本与哈希](evidence/mac-unlocked-r5/versions.txt) · [脱敏代理流水](evidence/mac-unlocked-r5/proxy-trace.jsonl)

## 冻结对象与隔离边界

| 对象 | 哈希（SHA-256 前 8 位）与运行环境 |
|---|---|
| Mac 交付包 | `67f41618`（`macos/dist/拾页-macOS-arm64.zip`），解包二进制 `bb3f4d58`；macOS 27.0.1（26A434），独立 `SHIYE_DATA_DIR` |
| Android 交付包 | `2f2a746c`（`android/dist/shiye-v1-voice149-debug.apk`）；隔离模拟器 `emulator-5582`（ADB `5053`，API 35 / `AE3A.240806.019`） |
| 冻结服务端 | `fetch.py` `40b9f760`、`processing.py` `e853f743`、`items.py` `e89644d6`；1.0.0 / contract 1.0，本地回环合成模型与转写 |

未修改任何业务源码，未远程部署，未复制 `device-auth.json`、令牌或配对码；原 `integration/` 证据与报告保持不变。

## 一、X04 / X05 / CT09 真实 Mac UI 冲突卡与字段合并（全部通过）

详细结构化结果：[group1-conflicts.json](evidence/mac-unlocked-r5/group1-conflicts.json)

| 编号 | 场景与双端操作 | 冲突卡文案与按钮可用性 | 服务器状态验证 | 结果与证据 |
|---|---|---|---|---|
| 1A | 提醒冲突（已完成 + Mac 离线改期）→ 点**采用服务器版本** | 标题「提醒冲突（已按服务器状态更新提醒）」、草稿「本机离线草稿 · 改期至 …」、状态「服务器当前状态 · 已完成」；「采用服务器版本」「重新打开并采用本地草稿」均出现且可用 | Mac 重连 `PUT /reminder` 获 `409 version_conflict`；点击前服务器为 `task.status=done`；点击后卡片消失，未发额外写请求，服务器保持 `done` | **通过** · [冲突卡](evidence/mac-unlocked-r5/c01b-mac-conflict-done-card.png) · [采用后](evidence/mac-unlocked-r5/c01c-mac-conflict-done-adopted-server.png) |
| 1B | 提醒冲突（原无提醒待办 + Mac 离线补时间 + Android 标完成）→ 点**重新打开并采用本地草稿** | 原无提醒待办同样生成冲突卡；文案含「服务器当前状态 · 已完成」；两按钮均出现且可用 | Mac 重连 `PUT /reminder` 获 `409 invalid_state`，自动 `GET /items/{id}` 拉取现值；点击前服务器保持 `done`；点击后依次发 `POST /task-status (open) 200` 与 `PUT /reminder 200`，服务器变为 `open + scheduled`，Android 同步后登记系统闹钟 | **通过** · [冲突卡](evidence/mac-unlocked-r5/c02a-mac-conflict-undated-done-card.png) · [重开后](evidence/mac-unlocked-r5/c02b-mac-conflict-undated-reopened.png) · [Android 闹钟](evidence/mac-unlocked-r5/c02c-android-alarms-after-reopen.txt) |
| 2A | 提醒冲突（Mac 离线改期 vs Android 延期一小时）→ 点**采用服务器版本** | 文案含「服务器当前状态 · 已改期至 …」「本机离线草稿 · 改期至 …」；「采用服务器版本」「采用本地草稿」均出现且可用 | `PUT /reminder` 获 `409 version_conflict`；点击后卡片消失，服务器保留 Android 计划时间与 `reminder_version=2` | **通过** · [冲突卡](evidence/mac-unlocked-r5/c03a-mac-conflict-resched-card.png) · [采用后](evidence/mac-unlocked-r5/c03b-mac-conflict-resched-adopted-server.png) |
| 2B | 提醒冲突（Mac 离线改期 vs Android 延期一小时）→ 点**采用本地草稿** | 同 2A，两按钮均出现且可用 | `PUT /reminder` 获 `409 version_conflict`；点击后 Mac 按新版本重发 `PUT /reminder 200`，服务器推进至 `reminder_version=3` 并采用 Mac 草稿时间 | **通过** · [冲突卡](evidence/mac-unlocked-r5/c04a-mac-conflict-resched-card.png) · [采用后](evidence/mac-unlocked-r5/c04b-mac-conflict-resched-adopted-local.png) |
| 3A | 记录字段冲突（同改 `type`：Mac 离线改「笔记」vs Android 改「待办」）→ 点**采用服务器版本** | 文案含「这条记录在另一台设备上改过。」「本机修改 · 笔记 · 收件箱」「服务器版本 · 待办 · 收件箱 · 无提醒」；「采用服务器版本」「重做本机修改」均出现且可用 | `PATCH` 获 `409 version_conflict`；点击后卡片消失，服务器保持 `type=task, version=2` | **通过** · [冲突卡](evidence/mac-unlocked-r5/c05a-mac-conflict-record-card.png) · [采用后](evidence/mac-unlocked-r5/c05b-mac-conflict-record-adopted-server.png) |
| 3B | 记录字段冲突（同改 `type`：Mac 离线改「笔记」vs Android 改「待办」）→ 点**重做本机修改** | 同 3A，两按钮均出现且可用 | `PATCH` 获 `409 version_conflict`；点击后 Mac 重发 `PATCH 200`，服务器更新为 `type=note, version=3` | **通过** · [冲突卡](evidence/mac-unlocked-r5/c06a-mac-conflict-record-card.png) · [重做后](evidence/mac-unlocked-r5/c06b-mac-conflict-record-redone-local.png) |
| 3C | 同字段改为相同目标值（双端均从想法改为待办） | 无多余冲突卡 | 服务端直接收敛返回 `PATCH 200`，双方一致为 `task` | **通过** · [结果](evidence/mac-unlocked-r5/c08-mac-conflict-same-target.png) |
| 4 (X05) | 不同字段自动合并（Mac 离线添加书签 `bookmarked=true` vs Android 改分类为 `note`） | 无冲突卡 | Mac 重连发送 `PATCH (base_version=1)` 直接返回 **`200`**（非 `409`）；服务器同时保留 `type=note` 与 `bookmarked=true`（`version=3`） | **通过** · [合并结果](evidence/mac-unlocked-r5/c07-mac-x05-merged.png) |

## 二、事项 166：Mac 改成待办（在线、离线重启补传、立即设提醒，全部通过）

详细结构化结果：[group2-item166.json](evidence/mac-unlocked-r5/group2-item166.json)

| 编号 | 场景 | 验证要点与结论 | 结果与证据 |
|---|---|---|---|
| 166-A | 在线改成待办 | Mac 对已同步无提醒想法执行「记录操作 → 修正分类 → 待办」，实发 `PATCH 200`（未静默丢失）；服务器 `type=task, version=2`，Android 模拟器同步显示为待办 | **通过** · [Mac](evidence/mac-unlocked-r5/i166a-mac-online-task.png) · [Android](evidence/mac-unlocked-r5/i166a-android-online-task.png) |
| 166-B | 离线改成待办 → 退出重启 → 联网补传 | Mac 断网下改分类为待办，退出并重启 Mac 进程后仍保留待办与待同步队列（服务器仍为 `idea`）；恢复网络后自动补传 `PATCH 200`，服务器变为 `task`，Android 同步可见 | **通过** · [重启前离线](evidence/mac-unlocked-r5/i166b-mac-offline-before-restart.png) · [重启后离线](evidence/mac-unlocked-r5/i166b-mac-after-restart-offline.png) · [补传后 Mac](evidence/mac-unlocked-r5/i166b-mac-after-restart-synced.png) · [补传后 Android](evidence/mac-unlocked-r5/i166b-android-after-restart-synced.png) |
| 166-C1 | 改成待办后立即设提醒 | 「修正分类 → 待办」后立即「补时间 → 确认时间」，依次 `PATCH 200` + `PUT /reminder 200`，零 `409` 冲突；服务器 `task + scheduled (reminder_version=1)`，Android 登记精确闹钟 | **通过** · [Mac](evidence/mac-unlocked-r5/i166c1-mac-immediate-reminder.png) · [Android 闹钟](evidence/mac-unlocked-r5/i166c1-android-alarms.txt) |
| 166-C2 | 曾有提醒改回想法再改回待办后立即设提醒 | 将已有 `reminder_version=1` 的待办改回想法同步后，再改回待办并立即补时间；Mac 正确携带旧提醒版本号，`PATCH 200` + `PUT /reminder 200`，零 `409` 冲突，服务器推进至 `reminder_version=3` | **通过** · [Mac](evidence/mac-unlocked-r5/i166c2-mac-reconvert-immediate-reminder.png) |

## 三、事项 164：Mac 只录音待办识别与清空语音文字撤回（全部通过）

详细结构化结果：[group3-item164.json](evidence/mac-unlocked-r5/group3-item164.json)

本组仅替换隔离 worker 的回环 STT 替身（使用合成语音 `macos/dist/synthetic-chinese-audio.m4a` 注入隔离 Mac `Audio/` 草稿，不采集宿主麦克风），返回含明确中文时间的待办语句。

| 编号 | 场景 | 验证要点与结论 | 结果与证据 |
|---|---|---|---|
| 164-A | Mac「自动分类」下只录音待办识别 | Mac 随手记空白正文 + 录音草稿直接发送，不带人工 `type` 与占位标题；服务端转写为「明天下午三点提醒我核对赤铜检具表」，自动识别为 `type=task`（`type_source=auto`）、标题「核对赤铜检具表」、候选时间 `2026-12-21 15:00`；Mac 与 Android 均呈现待办与「待确认」 | **通过** · [随手记草稿](evidence/mac-unlocked-r5/i164a-mac-capture-audio-only.png) · [Mac 识别结果](evidence/mac-unlocked-r5/i164a-mac-audio-only-task-recognized.png) · [Android 识别结果](evidence/mac-unlocked-r5/i164a-android-audio-only-task-recognized.png) |
| 164-B1 | Mac 随手记发送前清空语音文字（`keepBlankBody`） | 录音草稿下输入再清空文字，随手记提示「已清空文字，发送后服务器转写不会自动填入正文。」；发送后服务端完成转写（「明天下午四点提醒我核对白银标尺表」）并接受 `PATCH body_text=""`；服务器与 Mac 均保持标题「语音记录」、类型 `idea`、无待办/候选时间、`body_text=""`、服务端检索「白银标尺表」返回 `0` 命中，详情保留「服务器转写」原文 | **通过** · [清空提示](evidence/mac-unlocked-r5/i164b1-mac-capture-cleared-blank.png) · [Mac 终态](evidence/mac-unlocked-r5/i164b1-mac-cleared-before-send-result.png) |
| 164-B2 | 转写填入成待办后清空语音文字 → 标题/类型/日期撤回 | 对 164-A 已识别为待办且可搜（2 命中）的条目，在 Android「核对转写」清空正文并保存；服务器撤回为标题「语音记录」、`type=idea`、`task=null`、`body_text=""`，检索「赤铜检具表」归零；Mac 同步后列表旧标题消失、详情标题回到「语音记录」且无待办/候选日期、保留「服务器转写」原文，Mac UI「搜索与问答 → 查找记录」显示「没有找到匹配的记录。」 | **通过** · [Android 清空](evidence/mac-unlocked-r5/i164b2-android-cleared-after-stt.png) · [Mac 撤回详情](evidence/mac-unlocked-r5/i164b2-mac-rolled-back-detail.png) · [Mac 检索归零](evidence/mac-unlocked-r5/i164b2-mac-search-zero.png) |

## 未验证范围

- **Android 真机**：本轮仅使用现有隔离模拟器 `emulator-5582`，真机锁屏、厂商省电策略、跨时区、物理重启与系统分享面板未验证。
- **真实麦克风与真实外部 AI/STT**：语音录制采用合成 `.m4a` 草稿与本地回环 STT 替身，未使用宿主麦克风与外部模型/转写服务。
- **Mac 系统通知权限与投递**：隔离 `SHIYE_DATA_DIR` 模式跳过 Mac 系统通知中心注册，通知权限与系统横幅仅覆盖模拟器 `AlarmManager`。
- **其余长周期与定量验收项**：20 篇真实文章阅读判定、30 次真机分享计时、20 条提醒、5 组对话、完整历史问答样本与连续 7 天试用仍不在本轮范围内。
- **Android 本机离线搜索**：按既有说明（`task_cab83bdb55d8-report.md`），Android 本机搜索索引包含 `transcript`，本轮未改 `android/` 源码，清空后服务端及 Mac UI 检索归零已实测通过，Android 本机离线搜索未另作变更验证。
