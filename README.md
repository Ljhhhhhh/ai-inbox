<div align="center">

<img src="docs/images/logo.svg" width="72" alt="拾页">

# 拾页 · Shiye

**自托管的个人收件箱。先收下，再决定下一步。**

链接、想法、语音和待办随手丢进来，服务端帮你提炼、提醒和找回。数据在你自己的服务器上。

[![CI](https://github.com/Ljhhhhhh/ai-inbox/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Ljhhhhhh/ai-inbox/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/Ljhhhhhh/ai-inbox)](https://github.com/Ljhhhhhh/ai-inbox/releases/latest)
[![License: AGPL-3.0](https://img.shields.io/badge/license-AGPL--3.0-blue.svg)](LICENSE)
[![Discussions](https://img.shields.io/github/discussions/Ljhhhhhh/ai-inbox)](https://github.com/Ljhhhhhh/ai-inbox/discussions)

简体中文 · [English](README.en.md)

<img src="docs/images/macos-reading.png" width="860" alt="拾页 macOS 端：收件箱与提炼阅读">

</div>

## 为什么做它

收藏夹里只剩标题，要不要读还得从头看。临时想法容易被一大段自动分析打断。口头答应的事混在聊天记录里，时间一模糊就忘。拾页把它们收进同一个地方，按内容分别处理。

## 能做什么

- **随手收录**：公众号、网页、X、GitHub、小红书、抖音、B站链接，以及文字、语音、图片和文件。
- **提炼而非囤积**：给出要点、分类和可自定义的判断维度。要点逐条与原文核对，链接正文提炼后即丢弃。
- **每条记录都能接着聊**：独立对话，想法默认静默保存，需要时再用 Grill Me、价值与可行性等方式推敲。
- **待办与提醒**：识别时间建议，由你确认后生效，支持延期和完成。
- **找得回来**：全文检索、可选语义检索、带出处的跨记录问答。
- **离线可用**：Android 与 macOS 本地缓存，离线收录，联网后补传。
- **沉淀知识**：确认过的内容可写入 Obsidian 或 Basic Memory。

模型、转写、语义检索默认全部关闭。不配置任何模型时，收录、全文检索和提醒照常工作。

| 本条对话 | 索问：搜索与问答 |
|---|---|
| <img src="docs/images/macos-discussion.png" alt="单条记录的对话"> | <img src="docs/images/macos-search.png" alt="跨记录搜索与问答"> |

<sub>截图使用内置示例数据。</sub>

## 快速开始

### 1. 部署服务端

需要 Docker 与 Docker Compose。

```sh
git clone https://github.com/Ljhhhhhh/ai-inbox.git
cd ai-inbox/server
cp .env.example .env && chmod 600 .env
```

编辑 `.env`，至少填写：

```sh
SHIYE_DB_PASSWORD=          # openssl rand -hex 24
SHIYE_PUBLIC_BASE_URL=https://inbox.example.com
```

启动并生成一次性配对码（10 分钟有效）：

```sh
docker compose up -d --build --wait
docker compose exec api shiye pair-code
```

### 2. 配置 HTTPS

服务默认只监听 `127.0.0.1:18741`。手机和其他电脑访问时，在前面放一个 TLS 反向代理，例如 [Caddy](https://caddyserver.com/)：

```
inbox.example.com {
    reverse_proxy 127.0.0.1:18741
}
```

不要把 18741 端口直接暴露到公网。只在本机试用时可以跳过这一步，`SHIYE_PUBLIC_BASE_URL` 保持默认值。

### 3. 安装客户端

从 [Releases](https://github.com/Ljhhhhhh/ai-inbox/releases/latest) 下载，打开设置，填服务器地址和配对码。手机也可以直接扫码连接：扫 `pair-code` 打印的二维码，或在 Mac 端设置里点「添加手机」。扫码要求服务器地址是 HTTPS。

| 平台 | 要求 | 说明 |
|---|---|---|
| Android | 8.0 及以上 | 安装 APK。系统可能提示来源未知。Releases 里是旧版「拾页」；源码已换成「[浮标](android/README.md)」，还没有发布安装包 |
| macOS | 14 及以上，Apple Silicon | 应用未经 Apple 公证。解压移入「应用程序」后，执行 `xattr -dr com.apple.quarantine /Applications/浮标.app`，或在「系统设置 → 隐私与安全性」中点「仍要打开」。Releases 里现在是旧名「拾页」的包，命令里的名字换成 `拾页.app`；源码已改名「[浮标](macos/README.md)」，装好后删掉旧的 `拾页.app`，资料还在 |

### 4. 接入模型（可选）

任何支持 JSON Schema 输出的 OpenAI 兼容接口都可以：

```sh
SHIYE_AI_PROVIDER=openai_compatible
SHIYE_AI_BASE_URL=https://openrouter.ai/api/v1
SHIYE_AI_MODEL=<模型名>
SHIYE_AI_API_KEY=<密钥>
```

改完执行 `docker compose up -d --wait`，再用 `docker compose exec api shiye check-ai` 验证。语音转写、识图、语义检索、社媒解析等选项见 [`.env.example`](server/.env.example) 与[服务端文档](server/README.md)。

## 隐私与数据

- 收录内容保存在你的服务器和你的设备上，项目不含遥测。
- 启用云端模型或转写后，相应内容会发送给你配置的服务商。
- 抓取链接时服务端会访问目标网站。X 链接默认经 FxTwitter 解析。启用 TikHub 后，部分社媒链接会发给它（付费服务，默认关闭）。
- 备份文件未加密，请放在受保护的位置。见[备份与恢复](server/README.md#备份与恢复)。

## 架构

```
Android (Kotlin / Compose)  ─┐
                             ├─ HTTPS ─▶  FastAPI  ─▶  PostgreSQL 16
macOS (SwiftUI)             ─┘                │              ▲
                                              └─ 任务队列 ─▶ worker ─▶ 网页抓取 / 模型 / 转写
```

单人使用设计：一台服务器对应一个用户的多台设备。

## 文档

| 文档 | 内容 |
|---|---|
| [开发说明](docs/development.md) | 环境、构建、测试、发版 |
| [服务端](server/README.md) | 配置、部署、备份、升级、排障 |
| [API 契约](contracts/v1.md) | 客户端与服务端接口（[OpenAPI](contracts/openapi.json)） |
| [社媒内容解析](docs/social-media-extraction.md) | 抓取与多模态提取设计 |
| [更新日志](CHANGELOG.md) | 版本变化 |

## 参与

- 提问、想法和使用分享：[Discussions](https://github.com/Ljhhhhhh/ai-inbox/discussions)
- 缺陷与明确的需求：[Issues](https://github.com/Ljhhhhhh/ai-inbox/issues)
- 提交代码前请读[贡献指南](CONTRIBUTING.md)
- 安全问题请按[安全策略](SECURITY.md)私下报告

## 许可证

[AGPL-3.0](LICENSE)。修改后通过网络向他人提供服务时，需要向这些用户公开修改后的源码。需要其他授权方式请在 Discussions 联系。
