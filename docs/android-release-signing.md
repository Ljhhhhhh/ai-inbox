# Android 签名一致性与安装提示工程经验规范

本文件记录「拾页」Android 端在打包与 OTA 分发过程中踩过的签名冲突问题、强制防呆机制，以及国内手机安装侧载 APK 时「身份未经核查 / 签名来源不明」提示的根因与应对策略。

---

## 1. 事故复盘：为什么会反复出现「已安装了签名冲突的应用」

Android 系统通过 `applicationId`（`app.shiye.mobile`）+ **APK 签名证书公钥指纹** 共同唯一标识应用身份。只要前后两次安装的 APK 证书指纹不一致，系统安装器就会直接拒绝覆盖升级（`INSTALL_FAILED_UPDATE_INCOMPATIBLE`）。

本仓库早期曾同时存在 **3 个不同的签名证书**：

1. **隔离工具目录调试密钥**：`android/.tooling/user/debug.keystore`（证书 SHA-256 `e5517e98...`）——早期按 `android/README.md` 设置 `ANDROID_USER_HOME="$PWD/.tooling/user"` 打出的 `android/dist/shiye-*-debug.apk` 使用该证书。
2. **本机默认用户调试密钥**：`~/.android/debug.keystore`（证书 SHA-256 `42cb3577...`）——未显式传 `ANDROID_USER_HOME` 直接执行 `./gradlew :app:assembleDebug` 时，Gradle 静默回退到该证书。
3. **持久化发布密钥**：`~/.config/shiye/android-release.jks`（证书 SHA-256 `5d6e88d9...`）——搭建 OTA 更新时新建的正式 Release 密钥。

由于 `debug` 与 `release` 未统一签名、且未对发布包做证书指纹强校验，导致在不同命令或不同构建类型间切换安装时反复触发「签名冲突」。

---

## 2. 强制工程防呆规则（所有开发者与 Agent 必须遵守）

1. **单一持久化密钥，Debug 与 Release 统一签名**：
   - 唯一正式签名密钥保存在仓库外：`~/.config/shiye/android-release.jks` 与 `~/.config/shiye/android-signing.properties`（`chmod 600`，严禁提交到 Git）。
   - `android/app/build.gradle` 已配置：只要检测到签名配置，**`debug` 与 `release` 均统一使用 `signingConfigs.shiye`**（启用 APK Signature Scheme v1 + v2 + v3），不再受 `ANDROID_USER_HOME` 或 `assembleDebug`/`assembleRelease` 切换影响。
   - **禁止无签名静默构建 Release**：缺少签名配置时，Gradle 对 `assembleRelease` / `packageRelease` / `bundleRelease` 直接抛错中止。
2. **发布前强制指纹锁定校验**：
   - 预期公开证书指纹固定记录在 [android/version.properties](../android/version.properties) 的 `EXPECTED_CERT_SHA256` 字段：
     ```text
     5d6e88d9e3aede91c11f41bdbe5222df6d1eaf2d41239610d505afa416eeaaad
     ```
   - [android/scripts/publish_update.sh](../android/scripts/publish_update.sh) 每次上传前必须运行 `apksigner verify --verbose --print-certs` 并比对 `EXPECTED_CERT_SHA256`；只要指纹不一致或校验失败，立即中止发布，绝不允许把冲突包推上更新服务器。
   - 部署目标写在本机 `~/.config/shiye/publish.env`（不入库），发布脚本与 Gradle 都会读取。值不要加引号：
     ```text
     SHIYE_SSH_HOST=my-server
     SHIYE_UPDATE_BASE_URL=https://inbox.example.com/android
     ```
     未配置时构建出的 App 不带默认更新地址。
3. **禁止随意重生成 Keystore**：
   - 除非明确决定要求所有设备卸载重装，否则严禁重新运行 `keytool -genkeypair` 覆盖 `~/.config/shiye/android-release.jks`。
   - 换机或重装系统前必须备份 `~/.config/shiye/android-release.jks` 与 `~/.config/shiye/android-signing.properties`。
4. **遗留调试包的一次性切换**：
   - 如果手机上当前安装的是历史遗留的调试签名包（`e5517e98...` 或 `42cb3577...`），**必须先卸载旧包一次**，再从 自己部署的更新页（`SHIYE_UPDATE_BASE_URL`） 安装统一正式签名包（数据均在服务端，重新配对即可恢复）。完成这一次切换后，后续无论本地装包还是应用内 OTA 均可直接原地覆盖升级。

---

## 3. 关于「身份未经核查 / 签名来源不明」提示的说明与应对

### 为什么会出现这个提示？
- 国内主流手机系统（HyperOS / MIUI、HarmonyOS / MagicOS、ColorOS、OriginOS 等）内置了应用安全守卫/纯净模式，判定依据是 **该包名 + 签名是否在官方应用商店白名单或工信部 App 备案库中**，而不是单纯检查 APK 签名在密码学上是否有效。
- 私有自托管项目使用自签名证书（无应用商店审核、无软件著作权/企业主体与工信部 App 备案），因此通过浏览器或应用内侧载安装时，系统必然弹出「身份未经核查 / 签名来源不明 / 未经安全审核」等风险提醒。**没有任何 Gradle 选项或本地密钥可以绕过手机 OS 的云端白名单校验。**

### 已在工程上做到最优的部分
- 正式证书使用清晰的主体信息（`CN=Shiye Android, OU=Mobile, O=Shiye, L=Hangzhou, ST=Zhejiang, C=CN`），彻底摒弃会被安全扫描高危标记的 `CN=Android Debug`。
- 同时开启 **APK Signature Scheme v1 + v2 + v3**，确保新老 Android 系统均能完整校验防篡改签名。
- OTA 下载全程强制 HTTPS + 字节数校验 + 64 位 SHA-256 校验，确保传输链路与安装包未被篡改。

### 个人设备与公开发布的应对方案
- **个人自用（推荐，零成本）**：
  - 首次通过浏览器装完后，在系统设置中授予「拾页」**安装未知应用**权限；如手机开启了「纯净模式 / 增强防护 / 外部来源应用检查」，在安装提示页选择「继续安装 / 信任此应用（单次授权或加入信任）」。后续通过拾页应用内 OTA 覆盖升级时体验会明显顺畅。
- **若未来面向公众分发（彻底消除提示）**：
  - 需以企业/个体户主体完成 **工信部移动互联网应用程序（App）备案**，并使用当前同一把正式 Keystore 签名后上架各厂商官方应用商店（小米、华为、OPPO、vivo、应用宝或 Google Play）。
