# 拾页 Mac V1

SwiftUI 界面由 AppKit 承载，最低 macOS 14。安装包见 [Releases](https://github.com/Ljhhhhhh/ai-inbox/releases/latest)。

## 启动

先按下文构建，再从项目根目录执行。

```sh
open 'macos/dist/拾页.app'
```

要以空资料库试用，可在项目根目录运行独立进程。

```sh
profile=$(mktemp -d "${TMPDIR:-/tmp}/shiye-mac-local.XXXXXX")
SHIYE_DATA_DIR="$profile" SHIYE_TEST_HOTKEY=1 "$PWD/macos/dist/拾页.app/Contents/MacOS/Shiye"
```

独立目录用于测试收录、缓存与联调。该模式跳过系统通知登记，将测试设备会话写入权限受限的本机文件。正常启动使用 `~/Library/Application Support/Shiye` 和钥匙串。已有拾页进程运行时，测试模式的默认全局键可能注册失败，可在应用内另选组合。

## 操作路径

- 第一次打开、还没有记录时显示欢迎页，可以粘贴链接、记想法或记待办。收下第一条后，列表上方出现三步卡片，关闭后不再出现。
- 「随手记」按钮与搜索同一行，在主窗口右栏书写。拾页不在前台时，菜单栏图标或可配置的全局快捷键打开浮窗。默认 `⌥ 空格`。`⌘ Return` 保存，`Esc` 关闭。没有选类型时，带 http(s) 链接的内容存为「阅读」，其余存为「想法」；自己选过的类型不会被改。想法默认仅保存，连接过服务器后可按次选择「保存并思考」。
- 在「同步与设置」按三步连接服务器：填地址、填一次性配对码、完成。服务器在本机时点「服务器就在这台 Mac 上」填入 `http://127.0.0.1:18741`，非本机地址使用 HTTPS。没有连接服务器时顶部显示「仅本机」，内容照常存在本机，连接成功后上传。资料库绑定服务端身份，更换服务端需新建独立资料库。配对后可在同一页点「添加手机」显示二维码。
- 在文章详情阅读提炼、定位原文快照、打开来源网页。提取失败可重试或补录正文。每条记录的对话、Skill 与证据独立。录音可保留、回听，并使用设备支持的本地普通话识别进行可编辑转写。
- 待办的时间建议需确认。详情可改期、延期一小时、取消或完成。可在设置申请 Mac 系统通知权限并切换主提醒设备。站内时间、设备登记和送达回报分别显示。
- 搜索默认使用拾页记录。外部知识可以单独查询，也可按次勾选供本次问答使用，结果区展示引用路径。精选在编辑、预览差异并确认后上传，设置中显示写入结果与撤回入口。服务器资料可导出为 ZIP。

## 构建与复验

```sh
macos/scripts/build.sh release
swift test --package-path macos
macos/scripts/verify.sh
```

普通测试可独立运行，需要服务端的联调场景会显式跳过。`verify.sh` 需要已准备依赖的 `server/.venv`、服务端开发工具和当前可用的 macOS 图形会话，且服务端源码目录不含 `.env`。它使用隔离的 PostgreSQL、API、worker、模型替身和空 Obsidian 文件夹，默认端口 18831、18832、18833，可用 `SHIYE_VERIFY_API_PORT`、`SHIYE_VERIFY_PG_PORT`、`SHIYE_VERIFY_PROVIDER_PORT` 改用空闲端口。退出时停止本轮服务并清理配对码。

验证产物在 `macos/dist/`。测试和构建输出分别为 `test.log`、`build.log`。原生配对和从菜单栏提交输入的记录为 `native-pair.log`、`native-keyboard.log`。`boards/` 存放原生应用实际渲染截图，`board-comparison/` 提供画板对照。ZIP 由全部脚本检查通过的应用生成。

## 本机权限与跨应用复验

```sh
macos/scripts/verify-local.sh
```

脚本只使用 `dist/拾页验收.app`、临时测试目录和本机 `say` 生成的中文合成音频。测试宿主先占用一个独立 Carbon 组合，再通过受限的 Quartz 事件源触发新组合。事件发送前检查测试宿主仍是前台并拥有文本编辑焦点，未向其他用户应用发按键。日志写入 `dist/native-cross-app.log` 和 `dist/native-permissions.log`。

Speech 未授权时，脚本跳过端上转写并继续验证音频解码和回放，不会自动申请授权。
