# 开发说明

## 目录结构

| 路径 | 内容 |
|---|---|
| `server/` | FastAPI 服务端与后台 `worker`，PostgreSQL 16 |
| `contracts/` | 接口契约、OpenAPI 与双端共享样例 |
| `macos/` | macOS 客户端（SwiftUI + AppKit） |
| `android/` | Android 客户端（Kotlin / Compose） |
| `docs/` | 专项设计与规范 |
| `integration/`、`qa/`、`design-review-v1/`、`openpencil-v1/` | 早期联调记录、验收材料与设计稿，日常开发不需要 |

## 环境要求

| 组件 | 要求 |
|---|---|
| 服务端 | [uv](https://docs.astral.sh/uv/)、Python 3.12、PostgreSQL 16（`initdb`、`pg_ctl`、`psql` 在 `PATH` 中）、`ffmpeg` |
| macOS | macOS 14+、Xcode（Swift 工具链） |
| Android | JDK 17、Android SDK Platform 35 与 Build Tools 35 |

只改某一端时，只需要装那一端的依赖。

## 服务端

```sh
cd server
uv sync --all-groups --extra semantic
scripts/dev.sh up        # API 在 127.0.0.1:18741，数据全部在 server/.run
scripts/dev.sh pair      # 配对码
scripts/dev.sh logs
scripts/dev.sh down
```

```sh
uv run pytest            # 自带临时 PostgreSQL，不访问外网，不调用真实模型
uv run ruff check .
```

`scripts/real_check.py` 和 `scripts/social_check.py` 会访问真实服务，可能产生费用。

## macOS

```sh
swift test --package-path macos          # 需要服务端的联调用例会跳过
macos/scripts/build.sh release           # 生成 macos/dist/浮标.app
```

`build.sh` 默认使用本机第一个开发证书签名。没有证书，或不希望签名里带个人身份时，用 `SHIYE_SIGN_IDENTITY=-` 做临时签名。

用示例数据启动，不影响正式资料库：

```sh
SHIYE_DATA_DIR="$(mktemp -d)" SHIYE_FIXTURES=1 SHIYE_TEST_HOTKEY=1 macos/dist/浮标.app/Contents/MacOS/Shiye
```

装到「应用程序」后，执行 `xattr -dr com.apple.quarantine /Applications/浮标.app`。从旧版换过来时删掉 `/Applications/拾页.app`，资料还在。

完整的隔离联调见 [macos/README.md](../macos/README.md)。

## Android

用 `ANDROID_HOME` 或未纳管的 `android/local.properties`（`sdk.dir=...`）指定 SDK。

```sh
cd android
./gradlew :app:testDebugUnitTest :app:assembleDebug
```

模拟器访问本机服务端用 `http://10.0.2.2:18741`。明文 HTTP 只允许回环地址和 `10.0.2.2`，真机请用 HTTPS。

界面叫「浮标」，行为规则和代码目录见 [android/SUNSET.md](../android/SUNSET.md)。

正式包需要签名配置，见 [Android 签名规范](android-release-signing.md)。Fork 后请使用自己的密钥，并把 `android/version.properties` 中的 `EXPECTED_CERT_SHA256` 换成自己证书的指纹。

## 持续集成

推送到 `main` 的提交和其他人发起的 PR 会运行 [CI](../.github/workflows/ci.yml)（仓库所有者发起的 PR 跳过，可直接合并）：服务端 `ruff` 与 `pytest`、macOS `swift test`、Android 单元测试与调试包构建。CI 不需要任何密钥。

## 开发约定

动手前先读[开发哲学](development-philosophy.md)，它说明拿不准时怎么取舍。

提交前请确认：

1. **接口变更**：重新导出 `shiye openapi ../contracts/openapi.json`，同步 [contracts/v1.md](../contracts/v1.md)，`server/tests/test_contract.py` 通过。响应模型为 `extra="forbid"`，给表加列时检查 `store.py` 中的 `SELECT *`。
2. **向后兼容**：客户端忽略未知字段和枚举值。服务端新增枚举值前，先确认双端都有回退。
3. **服务端边界**：`POST /v1/items` 不发起外网请求；外发请求经过 SSRF 校验和体积、超时限制；兼容 compose 的只读容器。
4. **测试**：服务端自动化测试零外网、零真实模型。
5. **专项规范**：改社媒解析先读[设计文档](social-media-extraction.md)，改 macOS 交互控件先读[光标规范](macos-cursor-guidelines.md)。

完整的仓库规则见 [AGENTS.md](../AGENTS.md)，AI 编码助手同样遵守它。

## 发版

1. 更新 [CHANGELOG.md](../CHANGELOG.md)；发 Android 包时递增 `android/version.properties` 的版本号。
2. 三端测试通过后，在 `main` 上打 `vX.Y.Z` 标签。
3. 构建产物，避免带入个人配置：

```sh
(cd android && ./gradlew :app:assembleRelease)
SHIYE_SIGN_IDENTITY=- macos/scripts/build.sh release
```

4. 上传 APK、macOS 压缩包和 `SHA256SUMS`。`latest.json` 是旧拾页（1.11.1）应用内更新读的清单：把上一次发布的那份原样带上，不要改成浮标，否则旧拾页会把浮标当成自己的更新。

自建下载页用 [publish_update.sh](../android/scripts/publish_update.sh)（只写 `fubiao*` 文件，不碰旧拾页的清单），目标写在 `~/.config/shiye/publish.env`。
