# 拾页（ai-inbox）开发协作规范

本文件汇总给所有协作 Agent 的仓库级强制约束；具体领域细则位于各自的权威文档，修改对应模块前请先阅读。

## 目录结构

- `server/`：FastAPI + PostgreSQL 16 服务端与后台 `worker`（部署与运维见 [server/README.md](server/README.md)）。
- `contracts/`：服务端与双端共享契约（[contracts/v1.md](contracts/v1.md)、`contracts/openapi.json`、`contracts/fixtures/`）。
- `macos/`：macOS 原生客户端（SwiftUI）。
- `android/`：Android 原生客户端（Kotlin / Compose）。
- `docs/`：产品设计目标、架构与专项技术设计规范。

## 拾页的产品设计目标

**先收下，再决定下一步。** 拾页是由用户自己掌控的个人收件箱。让用户用尽量少的注意力收下信息、想法和承诺，在合适的时机找回来，转化为理解、决策和行动。

设计或调整产品功能、双端交互、AI 行为、设计稿与推广材料前，先读[拾页产品设计目标](docs/product-design-goals.md)。遇到取舍，依次优先保障 **数据安全与可信 → 记录效率与注意力 → 理解与决策 → 找回与复用 → 操作愉悦与品牌表达**。

1. **随手就能记。** 不强制起标题、分类、整理或等待模型。先可靠保存，离线保留输入，明确区分本机保存和跨端同步。
2. **保护注意力。** 回顾有终点，可跳过、暂缓或结束。到期事项单独处理，历史积累不变成每日负担。
3. **帮用户判断。** 阅读给要点、依据和局限，方便用户决定是否继续读。允许看完提炼直接归档。
4. **让 AI 懂得分寸。** 想法默认静默保存，用户主动要求时再推敲。区分原话、提炼和推论，依据不足时说清缺口。
5. **让旧记录派上用场。** 搜索、索问、关联和归档都应能回到对应记录。说明关联理由，允许忽略，保留继续思考的上下文。
6. **把决定权交给用户。** 提醒建议与已生效安排要分清，明确选定的时间避免重复确认。分享范围可核对，精选写入须确认，不擅自执行外部任务。
7. **让整理有轻松的结束感。** 保持纸面安静、主操作清楚，动效只解释状态或回应操作。避免用连续打卡、积压数字或强制清空制造压力。

评审时说明用户因此少了哪一步、做出了什么判断或找回了什么。按改动范围验证正常、失败和恢复路径。**设计探索、体验目标和已交付能力要分开表述**，功能承诺以当前实现和契约为准。

## 拾页的开发哲学

**先存住，再说真话，然后才谈好看。** 写代码或做技术取舍前，先读[拾页开发哲学](docs/development-philosophy.md)。冲突时依次优先 **内容不丢 → 状态真实 → 新旧兼容 → 代码简单 → 速度 → 动效装饰**。

1. **先存住，再做别的。** 网络、模型和动画都不能挡在本机保存前面。
2. **界面说的必须是真的。** 状态来自事实，成功动画由保存成功触发。
3. **做两遍，结果一样。** 重试不重复入库，旧操作不覆盖新结果。
4. **契约先行，老版本照样能用。** 只加字段，不改含义。
5. **慢的、会坏的、要花钱的放在外圈。** 模型全关时，收录、检索和提醒照常可用。
6. **代码能算准的，不问模型。** 模型输出只是建议，不直接触发外部动作。
7. **少写一点。** 先复用，再用平台自带能力，有第二个真实用处才抽象。
8. **跑过才算做完。** 正常、失败、恢复都要验证，没验证的如实写出。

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
7. **严禁单边圆角边框（设计稿与所有客户端通用）**：
   - 严禁在圆角卡片、列表行、提示条、浮层等圆角容器上，只给某一条边加色条、粗描边或异色描边（典型样式：圆角卡片左侧贴一条橙色或绿色竖条），无论色条贯穿整边还是只占一段、贴边还是紧挨边缘内侧。选中态、悬停态、告警态和暗色模式同样禁止。
   - 不得换写法绕过，包括：`HStack` 首位放窄 `Rectangle` 再 `clipShape`、`.overlay(alignment: .leading)` 叠竖条、Compose `drawBehind` / 窄 `Box`、CSS `border-left`、设计稿中贴边的窄矩形或单边描边。
   - 圆角容器只能四边同色同宽描边，或不描边。状态与分类改用标签前的小圆点或图标、标签文字颜色、整体底色、四边统一的描边颜色来表达。
   - 需要装饰时使用「淡彩远山」：低对比的松绿山影，可配一轮淡橙暖日，放在卡片右下留白处，画在内容之下、描边之内。不得压到文字和按钮，不得盖住描边；留白不足时只用整体淡渐变底色。高频列表行和正文阅读区不加图案。参考画板 24B、26B。
   - 安卓和 Mac 的「浮标」界面用海景，不用「淡彩远山」；海景出现在哪里以 [docs/android-fubiao.md](docs/android-fubiao.md) 和 [docs/macos-fubiao.md](docs/macos-fubiao.md) 为准，阅读和写作的地方不放。
   - 新增或修改界面、更新 `openpencil-v1/Shiye.fig` 时须逐项自查；发现存量违规应一并改掉，不得沿用或复制。
8. **安卓界面标准「浮标」**：
   - 安卓只继续开发「浮标」（包名 `app.fubiao.mobile`，界面代码在 `android/app/src/main/java/app/fubiao/mobile/sunset`）。新增或修改它的页面、浮层、小组件、图标或设计稿前，**必须先阅读并遵守** [docs/android-fubiao.md](docs/android-fubiao.md)；保存、同步和提醒规则见 [android/SUNSET.md](android/SUNSET.md)。
   - 按 347×754 dp、字号 1.0、手势导航验收，只做竖屏：首页收起海景后内容区至少占屏高 78%，键盘弹出时写字面板不超过剩余高度的 85%。
   - 朱日落山、票根已停止开发，存在标签 `archive/theme-sunset`、`archive/theme-ticket`，不再同步新功能。
9. **分支**：
   - `dev` 是服务端、Mac 和安卓唯一的开发主线，只留在本地；它的历史含内网地址和未公开的设计稿，**严禁推送**。`archive/*` 标签同样只留本地，不要用 `git push --tags`。部署服务端也从 `dev` 出发，部署前先提交。
   - `main` 只跟随公开仓库的 `origin/main`。公开发布时从 `origin/main` 另开分支，把要公开的改动整理过去。
   - 新工作从 `dev` 开短分支，合回后删除分支和工作区。
10. **Mac 界面标准「浮标」**：
    - 新增或修改 macOS 的页面、浮层、图标或设计稿前，**必须先阅读并遵守** [docs/macos-fubiao.md](docs/macos-fubiao.md)。

## 常用验证命令

```sh
cd server
uv run pytest
uv run ruff check .
```
