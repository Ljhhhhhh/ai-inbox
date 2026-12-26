<div align="center">

<img src="docs/images/logo.svg" width="72" alt="Shiye">

# Shiye (拾页)

**A self-hosted personal inbox. Capture first, decide later.**

[简体中文](README.md) · English

<img src="docs/images/macos-reading.png" width="860" alt="Shiye on macOS">

</div>

Drop links, ideas, voice notes and to-dos into one place. Your own server distills them, reminds you and helps you find them again.

> The app UI, model prompts and most documentation are currently in Chinese.

## Features

- Capture links (web, WeChat articles, X, GitHub, Xiaohongshu, Douyin, Bilibili), text, voice, images and files
- Key points, categories and configurable judgment dimensions, checked against the source. Link bodies are discarded after distillation
- A separate conversation for every item
- Reminders you confirm before they take effect
- Full-text search, optional semantic search, and cross-item Q&A with citations
- Offline capture on Android and macOS
- Export confirmed notes to Obsidian or Basic Memory

All model features are off by default. Capture, search and reminders work without them.

## Quick start

```sh
git clone https://github.com/Ljhhhhhh/ai-inbox.git
cd ai-inbox/server
cp .env.example .env && chmod 600 .env   # set SHIYE_DB_PASSWORD and SHIYE_PUBLIC_BASE_URL
docker compose up -d --build --wait
docker compose exec api shiye pair-code
```

The API listens on `127.0.0.1:18741`. Put a TLS reverse proxy in front of it for access from other devices. Then install a client from [Releases](https://github.com/Ljhhhhhh/ai-inbox/releases/latest) (Android 8+, or macOS 14+ on Apple Silicon; the Android APK there is the older app, while the source now builds its successor, [浮标](android/README.md), not released yet) and pair it with the code. Phones can also pair by scanning the QR code printed by `pair-code` or shown under “添加手机” (Add phone) in the macOS settings; scanning requires an HTTPS server address. The macOS build is not notarized: run `xattr -dr com.apple.quarantine /Applications/拾页.app` after installing.

See the [development guide](docs/development.md), [server documentation](server/README.md) and [API contract](contracts/v1.md).

## Community and license

Ask questions in [Discussions](https://github.com/Ljhhhhhh/ai-inbox/discussions). Read [CONTRIBUTING.md](CONTRIBUTING.md) before sending code. Licensed under [AGPL-3.0](LICENSE).
