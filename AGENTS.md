# 拾页（ai-inbox）开发协作规范

本文件汇总给所有协作 Agent 的仓库级强制约束；具体领域细则位于各自的权威文档，修改对应模块前请先阅读。

## 目录结构

- `server/`：FastAPI + PostgreSQL 16 服务端与后台 `worker`（部署与运维见 [server/README.md](server/README.md)）。
- `contracts/`：服务端与双端共享契约（[contracts/v1.md](contracts/v1.md)、`contracts/openapi.json`、`contracts/fixtures/`）。
- `macos/`：macOS 原生客户端（SwiftUI）。
- `android/`：Android 原生客户端（Kotlin / Compose）。
- `docs/`：架构与专项技术设计规范。

## 必须遵守的仓库规则

1. **契约与响应模型严格一致**：
   - `server/shiye/models.py` 中所有响应模型基类 `Out` 均启用 `extra="forbid"`。给数据表加列时，必须检查 `server/shiye/store.py` 中是否使用了 `SELECT *`，避免响应校验崩溃。
   - 修改任何接口、字段或枚举后，必须重新导出 `contracts/openapi.json`（`shiye openapi ../contracts/openapi.json`），同步更新 [contracts/v1.md](contracts/v1.md)，并确保 `server/tests/test_contract.py` 通过。
2. **枚举与协议向后兼容**：
   - 客户端必须忽略未知字段和未知枚举值。服务端引入新的枚举值（如 `source.kind`）前，须先确认 macOS / Android 均具备未知值回退逻辑。
3. **服务端核心工程边界**：
   - `POST /v1/items` 保持纯本地入库，严禁在收录接口内发起外网请求。
   - 所有外发 HTTP 请求必须通过 SSRF 公网 IP 校验与体积/超时限制；严禁把未校验 URL 直接传给外部子进程不受控下载。
   - 保持兼容 `server/compose.yaml` 的只读容器约束（`read_only: true`，仅 `/data` 和 1 GiB `/tmp` tmpfs 可写）。
   - `server` 自动化测试必须保持零外网、零真实模型依赖。
4. **社媒内容解析专项规范**：
   - 涉及小红书、抖音、微信公众号、X、B站抓取、短链展开、TikHub 接入或社媒多模态提取时，**必须先阅读并严格遵守** [docs/social-media-extraction.md](docs/social-media-extraction.md)。
5. **Android 签名一致性与发版规范**：
   - 构建或发布 Android APK 前，**必须先阅读并遵守** [docs/android-release-signing.md](docs/android-release-signing.md)。
   - `debug` 与 `release` 统一使用持久化密钥 `~/.config/shiye/android-release.jks`（预期证书 SHA-256 锁定在 `android/version.properties` 的 `EXPECTED_CERT_SHA256`），严禁随意重新生成 keystore 或发布指纹不匹配的 APK。
6. **macOS 交互光标与禁用手势规范**：
   - 修改或新增 macOS SwiftUI 交互控件前，**必须遵守** [docs/macos-cursor-guidelines.md](docs/macos-cursor-guidelines.md)。
   - 严禁在业务视图中使用 `.onHover` + `NSCursor.*.set()` 或 `hitTest -> nil` 的 `addCursorRect`；统一使用 [Design.swift](macos/Sources/Shiye/Design.swift) 基于 `WindowCursorManager` 窗口级几何仲裁的 `.pointer()` / `.pointer(disabled:)` / `.cursor(_:)`（可用态手型、禁用态 `operationNotAllowed`）；严禁把 `.disabled(...)` 写在 `.pointer()` 之前，并保持 `macos/Tests/ShiyeTests/CursorTests.swift` 门禁通过。

## 常用验证命令

```sh
cd server
uv run pytest
uv run ruff check .
```
