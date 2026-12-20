# 拾页 Android V1

Kotlin / Jetpack Compose 应用。当前首页调试包为 [shiye-home-debug.apk](dist/shiye-home-debug.apk)，包名 `app.shiye.mobile`，版本 `1.0`，最低 Android 8.0（API 26）。该包使用隔离环境生成的调试签名。

[正常速度模拟器录屏](dist/shiye-home-demo.mp4) · [浅色](dist/shiye-home-light.png) · [深色](dist/shiye-home-dark.png) · [交互反馈与动效规范](MOTION.md) · [上一版语音候选包](dist/shiye-v1-voice149-debug.apk)

录屏和截图使用模拟器中的示例数据，展示的同步状态为模拟状态。

## 构建

本机为 Apple Silicon，JDK 17.0.18、Gradle 8.11.1、Android SDK Platform 35、Build Tools 35.0.0 和 API 35 ARM64 AVD 已可用。SDK 和 Gradle 用户缓存位于 `android/.tooling/`。`local.properties` 指向此工作区的 SDK。其他机器可通过自己的 `ANDROID_HOME` 或修改未纳管的 `local.properties` 指向本机 SDK。

```sh
cd android
export GRADLE_USER_HOME="$PWD/.tooling/gradle-home"
export ANDROID_USER_HOME="$PWD/.tooling/user"
./gradlew --offline :app:assembleDebug :app:assembleDebugAndroidTest :app:testDebugUnitTest :app:lintDebug
```

首次构建需要取得依赖，届时删除 `--offline`。已有下载的 `./.tooling/gradle-8.11.1/bin/gradle` 可用于本机离线复跑。

## 使用

- 点左上角的分区标题可在收件箱、今日回顾、归档之间切换。首页回顾卡片可直接进入今日回顾。在回顾或归档按系统返回，回到收件箱并保留筛选和滚动位置。
- 在首页「记下一件事」中输入，内容会自动换行并让输入框增长，最多展示五行，继续输入时在框内纵向滚动。按回车、键盘发送键或右侧箭头创建。输入框上方可指定类型、开启主动思考。成功后恢复自动识别和仅保存，键盘保持打开。保存失败时保留内容和选项，可原地重试。
- 输入框为空时点麦克风进入录音，文字和语音草稿分开保存。仍可从其他应用分享至「拾页」。本机保存后可在「同步与缓存」查看待传操作。
- 列表用蓝色勾选框、琥珀色灯泡、绿色书本和紫色笔记本区分待办、想法、阅读和笔记。云朵里的上箭头、勾和感叹号分别表示待同步、已同步和同步失败。冲突记录点开详情处理。
- 在「同步与缓存」填服务器地址及一次性配对码。API 基址不含 `/v1`。模拟器默认 `http://10.0.2.2:18741`，本次隔离联调为 `http://10.0.2.2:18751`。常规服务器使用 HTTPS。
- 录音结束后自动尝试本机中文离线转写，支持回听、修改文字和在重启后恢复本机草稿。缺少识别能力时可手工核对，或选择发送后转写。配对同步之前可丢弃整份草稿。
- 对有时间建议的待办先核对日期、时区并确认。通知或准时权限受限时，详情显示当前状态。改期未同步时，其他设备可能保留旧计划。
- 精选资料先核对目标、拟写入内容和来源，再确认写入。搜索页可选择只查拾页历史，也可主动选择查阅已连接的可读知识库。

[完整场景验收](verification/验收.md) · [#149 语音补验、故障注入与复跑](verification/voice149/验收.md)
