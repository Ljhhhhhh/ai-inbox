# iOS 浮标：App Store 隐私问卷与出口合规草稿

**这是草稿。** 没有登录 App Store Connect，没有向任何平台提交。提交前由运营主体复核。整理日期 2026-12-27，代码基线 `feat/ios-fubiao@6787639`。下文路径相对 `ios/`，服务端路径另写 `server/`。

## 一、口径

- 按**运营方托管的多用户服务**申报。用户连自己的服务器时，开发者拿不到任何数据，但应用是同一个，按上限申报。
- 苹果的“收集”指数据离开设备，且开发者或第三方能在处理当次请求之外继续访问（[App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/)）。只留在本机的记录、附件、草稿、提醒不算。
- 不登录、不配对时，应用不发任何记录内容。本机收下和登录无关。
- **追踪：无。** 没有广告、分析、崩溃上报等第三方 SDK（`Package.swift` 没有任何依赖）。清单里 `NSPrivacyTracking` 为 `false`，追踪域名为空。

问卷第一问“是否收集数据”：**是**。

## 二、按数据类型填

下面每一项的回答都相同：**关联到身份＝是**（请求带账号令牌），**用于追踪＝否**，**用途只选“App 功能”**。与 `App/PrivacyInfo.xcprivacy` 的十项一一对应。

| 问卷类目 | 实际发出的内容 | 什么时候发 | 代码依据 |
|---|---|---|---|
| 联系信息 · 电子邮件地址 | 邮箱；首次注册时可带邀请码；注销账号时再确认一次邮箱 | 登录、注销 | `Services/AccountSpaces.swift` 的 `fields(_:_:)`、`requestEmailCode`、`signIn`、`deleteAccount` |
| 标识符 · 用户 ID | 账号令牌（`Authorization: Bearer`），服务器按它认出账号；服务器标识头 | 登录或配对后的每个请求 | `Services/SyncWire.swift` 的 `authorized` |
| 标识符 · 设备 ID | 应用自己生成的随机 UUID `device_id`。不是 IDFA，也不是 `identifierForVendor` | 配对、登录；之后服务器凭令牌对应到设备 | `AccountSpaces.signIn`、`InboxSyncService.confirmPairing`（`POST /pairing/claim`） |
| 用户内容 · 其他用户内容 | 记录正文、标题、备注、链接；文件附件及其文件名、类型、大小、摘要；对话消息；手动补充的正文；知识库草稿；提醒时间 | 同步已授权后 | `Services/InboxSyncService.swift` 的 `request(_:target:current:consent:)`、`describe`；`Services/SyncWire.swift` 的分块上传；`Services/RecordService.swift`（`manual-content`）；`Services/AskService.swift`（`/knowledge/drafts`） |
| 用户内容 · 照片或视频 | 图片、视频附件（相册、拍照、「文件」、分享进来的） | 同上 | `Features/Capture/AttachmentViews.swift`、`ShareExtension/ShareIntake.swift`、`InboxSyncService.describe` |
| 用户内容 · 音频数据 | 录音和音频附件，含时长 | 同上 | `Core/CaptureMedia.swift`（`InboxAttachmentKind.audio`）、`InboxSyncService.describe` 的 `duration_ms` |
| 位置 · 精确位置 | 照片文件里自带的经纬度。只来自「文件」选的和系统分享进来的原件；**应用自己不请求定位**，没有定位权限和定位代码 | 随附件上传 | `Features/Capture/AttachmentViews.swift` 的 `add(_ url:)`、`ShareExtension/ShareIntake.swift`；相册路径的去除见 `Features/Capture/PhotoLocation.swift` |
| 搜索记录 | 搜索词（`GET /search?q=`）、知识库查找词（`/knowledge/lookup?q=`）、索问的问题（`POST /questions`） | 用户主动搜索或提问 | `Services/AskService.swift` 的 `searchOnline`、`lookupKnowledge`；`InboxSyncService` 的 `ask` |
| 使用数据 · 产品交互 | 已读、读到哪一段、收藏、归档、任务完成状态、收下时选的“只存/帮我想”、提醒是否已登记或送达 | 同步已授权后 | `InboxSyncService.request`（`patch`、`task`、`capture_mode`）、`reportReminders`（`/reminders/{id}/deliveries`） |
| 其他数据 | 设备名、平台、应用版本、时区、通知权限状态、是否主提醒设备 | 配对、登录、状态变化时 | `AccountSpaces.signIn`、`InboxSyncService.confirmPairing`、`reportReminders`（`PATCH /devices/me`） |

补充说明：

- **设备名**可能带真名（用户可在连接页改，`Features/Sync/ConnectPage.swift`）。iOS 16 起不申请专门权限时，`UIDevice.current.name` 只给机型名，应用没有申请该权限。
- **搜索记录**按保守口径申报。服务端访问日志关闭（`server/shiye/cli.py` 的 `access_log=False`），搜索词不落库；索问的问题会入库（`server/shiye/api_ai.py`）。
- **IP 地址**应用不主动发。服务端只为登录限流用它，以 HMAC 形式存在 `auth_events`，两天后删除（`server/shiye/login.py`）。苹果要求按用途归类，这里算在“其他数据”里，不单独申报位置或设备 ID。
- **交给模型厂商处理**由服务端做，且要求用户同意过处理授权。应用里没有厂商代码，苹果定义里它们不算应用内的“第三方合作伙伴”；隐私政策里仍须写明（`server/shiye/privacy.py`，公司信息还是占位符）。

不申报的类目：健康与健身、财务、粗略位置、敏感信息、系统通讯录、浏览记录（用户存下的链接按用户内容算）、购买记录、诊断、广告数据、姓名、电话、地址。用户在自由文本里写什么，苹果归到“其他用户内容”。

## 三、应用、分享扩展、小组件各做什么

| 部分 | 实际行为 | 清单里的收集声明 |
|---|---|---|
| 应用 | 存本机库；授权后把上表内容发给服务器 | 十项 |
| 分享扩展 | 读用户分享给它的文字、链接、文件，复制进 App Group 交接目录。**不联网**，之后由应用收下和上传 | 空 |
| 小组件 | 只按组件配置生成打开应用的链接。**不联网**，不读记录 | 空 |

## 四、需要说明原因的接口

依据 [Describing use of required reason API](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api) 和 [NSPrivacyAccessedAPIType](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype)。核对办法：查源码，再对 Release 模拟器包的三个二进制跑 `nm -u`。

| 部分 | 类别 | 原因码 | 实际用到 |
|---|---|---|---|
| 应用 | 文件时间戳 | `C617.1`（应用和 App Group 容器内的文件） | `stat` 类调用、修改时间：`Services/MediaFiles.swift`、`Services/ShareHandoff.swift` |
| 应用 | UserDefaults | `CA92.1`（只有应用自己读写） | `UserDefaults`、`@AppStorage`；按账号分的 suite 也只有应用访问（`Services/AccountSpaceFiles.swift`、`App/LibraryHost.swift`） |
| 分享扩展 | 文件时间戳 | `C617.1`、`3B52.1`（用户交给应用的文件） | 交接目录里的 `lstat`、修改时间；对用户分享来的源文件 `fstat`（`Services/ShareHandoff.swift`） |
| 小组件 | 无 | — | 二进制没有引用任何清单内接口 |

三份清单原有内容与代码一致，这次没有增删。没有用到磁盘空间、系统启动时间、键盘列表接口。App Group 里没有共享的 UserDefaults，所以不需要 `1C8F.1`。

## 五、照片自带的位置

用户给的原件保持字节不变，所以从「文件」选的和系统分享进来的照片，EXIF 里的经纬度随原件上传，清单和上表按“精确位置”申报。其余情况：

- 相册选的图片先去掉 GPS 再保存（`Features/Capture/PhotoLocation.swift`）；去不掉或读不出时仍用原图。
- 应用内拍照生成的 JPEG 不带 GPS。相册选择器只让选图片。
- 「文件」或分享进来的视频、PDF、音频同样原样上传，里面自带的元数据（包括视频的拍摄位置）不处理。

## 六、加密出口

应用用到的全部加密：

| 用途 | 实现 | 位置 |
|---|---|---|
| 网络传输 | 系统 `URLSession` 的 HTTPS/TLS；正式包只接受 `https` 地址，验收包另放行本机回环 `http` | `Services/SyncWire.swift` |
| 凭据保存 | 系统钥匙串 | `Services/SyncWire.swift` 的 `KeychainTokens` |
| 文件保护 | iOS 数据保护等级 | `App/LibraryHost.swift`、`Services/MediaFiles.swift` 等 |
| 摘要 | CryptoKit `SHA256`（校验附件是否一致） | `Services/MediaFiles.swift`、`Services/ShareHandoff.swift`、`Services/SpaceMove.swift` |

没有自己实现或引入任何加密算法，没有第三方库，系统 `libsqlite3` 不带加密，没有 CommonCrypto 调用。二维码生成不是加密。

结论：只使用苹果操作系统里的加密，属于豁免范围，[无需提交文档](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption)。正式包 `Info.plist` 写 `ITSAppUsesNonExemptEncryption = NO`（`generate-project.py`；[键说明](https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption)、[出口合规](https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations)）。

运营方自己确认一件事：苹果的[说明](https://developer.apple.com/help/app-store-connect/manage-app-information/determine-and-upload-app-encryption-documentation/)写明，用豁免加密的应用**仍可能**需要向美国政府提交年度自分类报告。以后引入端到端加密、自带加密库或第三方 SDK，要重新判断。

## 七、没有验证的

- 没有归档，也就没有用 Xcode 生成隐私报告与本表对照。
- 没有在 App Store Connect 里实际填过，类目名称以填写时页面为准。
- 在法国上架是否另有要求没有查；按苹果的表，只用系统加密不需要法国声明。
