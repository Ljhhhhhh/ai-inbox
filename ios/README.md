# 浮标 iOS

最低 iOS 17，iPhone 竖屏。工程需要 Xcode 16 或更新版本，使用 Swift 5 语言模式和系统框架。主应用、分享扩展、小组件随 `Fubiao.xcodeproj` 一起构建。

## 构建和隔离测试

在仓库根目录执行以下命令。工程会自动收录 `ios/Design/`、`ios/Features/`、`ios/Resources/`、`ios/Tests/Home/` 和 `ios/UITests/` 中对应目标的文件。合入首页后，主应用通过 `FubiaoHome(store:)` 打开 SQLite 资料库。对工程配置的修改写入 `ios/generate-project.py`，再运行 `python3 ios/generate-project.py` 更新已提交的工程、配置和共享 scheme。

```sh
test_root=$(mktemp -d /tmp/fubiao-test.XXXXXX)
swift test --package-path ios --scratch-path "$test_root/swift"
xcodebuild -project ios/Fubiao.xcodeproj -scheme Fubiao-Acceptance \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$test_root/xcode" \
  CODE_SIGNING_ALLOWED=NO build-for-testing
```

数据层性能用 `sh ios/Tests/bench.sh` 重跑：在 100、1000、10000 条合成记录上测打开库、snapshot、检索、收下、应用一页同步变更和内存（Release 构建，本机数值，手机更慢）。2026-12-26 在 M5 Pro 上，10000 条时打开 93 毫秒、snapshot 30 毫秒、收下 59 毫秒、应用 100 条变更 37 毫秒、检索 260 到 580 毫秒；检索用只读连接，不挡写入。

应用里的表现用 `python3 ios/perf.py [条数…] [--sample]` 重跑（默认 100 和 10000 条，优化编译，和验收用同一把锁，约四到五分钟，其中量两种条数约三分钟）：冷启动到首页出来、收下、滚动掉帧、查找、同步拉取、切换账号、移入账号、内存。只在模拟器上量过，不代表真机。

`Fubiao` 的运行配置是 Debug，`Fubiao-Acceptance` 的运行配置是 Acceptance。两个 scheme 的 Test 动作都使用 Acceptance。开发、验收、个人配置拥有各自的应用标识、数据库目录、App Group 标识和通知前缀。离线存储测试每项使用新建的临时库，验收 App 自身也有独立资料库。

| 配置 | Bundle ID | 应用容器内目录 | App Group |
| --- | --- | --- | --- |
| Debug | `app.fubiao.ios.dev` | `Application Support/Fubiao/development` | `group.app.fubiao.ios.dev.share` |
| Acceptance | `app.fubiao.ios.acceptance` | `Application Support/Fubiao/acceptance` | `group.app.fubiao.ios.acceptance.share` |
| Release | `app.fubiao.ios` | `Application Support/Fubiao/personal` | `group.app.fubiao.ios.share` |

## 一次性验收

需要 iOS 模拟器运行时、PostgreSQL 16 和 `server/.venv`。脚本首次运行会预热一台没装过应用的模拟器 `fubiao-acceptance-base`，以后每次从它克隆，配一套临时服务端，结束后删除克隆和服务端，不碰其他模拟器和资料库。

```sh
python3 ios/acceptance.py        # 默认整套，含 access，不含 interop，最多五台模拟器并行
FUBIAO_IOS=26.0 python3 ios/acceptance.py  # 指定模拟器系统版本
python3 ios/acceptance.py unit   # 单测和主路径界面测试
python3 ios/acceptance.py tour   # 逐页截图巡览
python3 ios/acceptance.py login  # 登录页和账号页连本机临时的多用户服务端
python3 ios/acceptance.py access # 16 Pro 和 SE3 最大字号日夜巡览、系统无障碍审计
python3 ios/acceptance.py loop   # 配对回路
python3 ios/acceptance.py share  # 系统分享面板和通知动作
python3 ios/acceptance.py account  # 账号空间：真杀进程、钥匙串、通知和交接归属
python3 ios/acceptance.py upgrade  # 旧提交的包覆盖安装到当前包，再装回旧包
python3 ios/acceptance.py nospace  # 空间不足：打开资料库、收下、录音封存、分享导入、移入账号
python3 ios/acceptance.py interop  # 单独运行三端互通，需要本机安卓开发环境
python3 ios/acceptance.py store    # 虚构资料出 6.3 和 6.9 英寸商店截图，不在默认整套里
```

`access` 在一次性设备上切换外观和字号，保留截图与审计结果。系统审计可能改变滚动位置。排查账号报错是否自动露出时，对照普通 `login` 流程与审计前后的截图。实际 VoiceOver 滑读和回焦需要单独验证。

`account` 用本机临时的多用户服务端和邮件替身。为了在指定位置真杀进程，动作由只编进验收包的 `AccountScenarioView` 执行，不经过登录页，分享交接是它按扩展的写法写的，没有经过系统分享面板。真杀的位置有切换指针前后、移入到一半（记录、改到一半的编辑、对话草稿、散件、首页草稿各一处以上）和退出清理到一半。断点和这个视图都包在 `#if ACCEPTANCE` 里，正式包里没有。

`upgrade` 用 `git archive` 取库版本 1、2、3 各一个历史提交（`acceptance_upgrade.py` 里的 `VERSIONS`）编出旧包，由旧包里的代码造数据，再覆盖安装当前包核对，最后装回旧包确认它拒绝打开新库且不改文件。浅克隆里没有这些提交时跑不了。

`nospace` 不占本机磁盘：`Tests/NoSpace/nospace.c` 编成库注入应用进程，开关文件存在时，应用写自己容器和 App Group 会得到空间不足。它拦不到系统进程代写的部分，也拦不到 Foundation 建目录；分享扩展进程、录到一半写满、录音转 m4a 没有覆盖。

配对回路先在未连接时收下一条，再手填配对、选择先不发送、改为允许、杀掉重开并读到另一台设备的记录。脚本同时在服务端核对：允许前没有上传，允许后只到一份且受保护，受保护记录没有外发任务，模型替身没有收到请求。「另一台设备」是用 API 登记的测试身份，不等于安卓或 Mac 实机。模型和转写也是本机替身。

日志和 `xcresult` 留在脚本最后打印的临时目录，回路那一份含已失效的一次性配对码，不要转发。

`SystemReminderTests` 检查真实待发通知的更换和清理，通知权限未授予时跳过，新建的模拟器上会跳过。它只证明系统待发清单正确，不证明通知已经送达。

## 互通验证

`python3 ios/acceptance.py interop` 用 iPhone 模拟器、安卓模拟器、Mac 客户端测试进程连接同一台隔离服务端。安卓从本地 `dev` 导出源码，使用主工作区 `android/.tooling` 的 SDK 和离线缓存。构建前先读[安卓签名规范](../docs/android-release-signing.md)，沿用已登记的签名配置。测试不启动 Mac 应用界面。判断结果要同时核对三端场景和 iPhone 代理的测试结果，代理正常退出仍可能有场景失败。

改动删除冲突的验收逻辑时，可先执行 `python3 ios/Tests/Interop/test_scenarios.py`。它用合成状态分别检查旧编号是否复活、离线修改能否找回。实际同步仍需跑三端互通。

`python3 ios/interop.py` 起一台空的临时服务端，让 iOS 数据层和另一端对着它收发：另一端把 `contracts/fixtures` 里安卓、Mac 的请求原样经真实 HTTP 发出。需要 PostgreSQL 16 和 `server/.venv`。它跑在 Mac 上，只证明协议互通，不代表安卓应用、Mac 应用和 iPhone 应用在真机上互通过。iOS 端没有回收站恢复入口，删除恢复只验证对端恢复后 iPhone 收回。

## 代码在哪里

| 位置 | 内容 |
| --- | --- |
| `Core/` | 界面和数据层之间的接口：收下、录音与附件、配对与同步 |
| `Storage/` | SQLite 资料库、附件原件、待传、提醒核对。只有主应用能写 |
| `Services/` | 同步、系统通知、分享交接目录 |
| `App/` | 装配、生命周期、小组件地址与通知入口 |
| `Features/`、`Design/` | 页面，以及海景、浮标和配色 |
| `ShareExtension/`、`Widget/` | 收进浮标、桌面小组件。都不读资料库，也没有设备令牌 |

配对、授权、同步顺序和仅存储的边界见 [P2.md](P2.md)。

## 几条不能破的约定

- 收下、草稿清理、撤销凭证和待传在同一个事务里提交，提交成功后界面才显示回执。未来版本的数据库不写入，原数据保留。
- 分享扩展只写 App Group 里的交接目录。原件和清单齐备后同卷改名提交，主应用导入成功后才清除。导入编号唯一，重复打开只有一条。
- 用户另写的备注存在 `shareNote`，不并进原文。
- 小组件地址只认固定的三条，随配置隔离。录音地址只打开录音准备界面，不会直接开麦。组件上的录音键走 App Intent（`RecordFromWidgetIntent`），点了直接录音。
- 没有明确授权，或服务端没有声明相应保护时，内容留在本机。服务端需要和 API 同版本的 worker，并完成迁移 0013。
- 通知正文用通用文案，不带记录内容。「已登记」只表示系统待发清单里有这一项。

## 已验证与待验证

逐项状态、证据和缺口只记在[发布标准与进度](../docs/ios-release.md)，这里不再另抄一份。商店资料见 [ios-store.md](../docs/ios-store.md)，隐私问卷见 [ios-privacy.md](../docs/ios-privacy.md)。
