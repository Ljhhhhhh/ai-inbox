import AppKit
import AVFoundation
import Speech
import UserNotifications

extension AppController {
    func runLocalAcceptance() {
        guard store.isolated, Bundle.main.bundleIdentifier == "com.shiye.macos.localtest",
              let mode = environment["SHIYE_LOCAL_ACCEPTANCE"] else { return }
        switch mode {
        case "hotkey":
            guard let path = environment["SHIYE_ACCEPTANCE_CONTROL"] else { return }
            Task { await acceptExternalShortcut(in: URL(fileURLWithPath: path, isDirectory: true)) }
        case "permissions":
            Task { await acceptPermissions() }
        case "reopen-audio":
            Task { await acceptSavedAudio() }
        default: break
        }
    }

    private func acceptExternalShortcut(in directory: URL) async {
        let status = directory.appendingPathComponent("app-state.json")
        let command = directory.appendingPathComponent("app-command")
        var last: Data?
        var action = ""
        for _ in 0..<1200 {
            if let data = try? Data(contentsOf: command), data != last {
                last = data
                action = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                switch action {
                case "conflict": applyShortcut(40, 2816, true)
                case "change": applyShortcut(17, 2816, true)
                case "stage-save": captureDraft.text = "合成输入：跨应用保存。"
                case "stage-cancel": captureDraft.text = "合成输入：取消后保留草稿。"
                case "quit": NSApp.terminate(nil); return
                default: break
                }
            }
            let state: JSON = ["action": action, "app_active": NSApp.isActive,
                "panel": panel?.isVisible == true, "panel_key": panel?.isKeyWindow == true,
                "status": store.hotKeyStatus, "code": UInt64(store.library.settings.hotKeyCode),
                "saved": store.entries.count,
                "draft": captureDraft.text]
            if let data = try? API.json(state) { try? data.write(to: status, options: .atomic) }
            try? await Task.sleep(for: .milliseconds(60))
        }
        NSApp.terminate(nil)
    }

    private func acceptPermissions() async {
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
        let speech = SFSpeechRecognizer.authorizationStatus()
        let notifications = UNUserNotificationCenter.current()
        let authorization = await notifications.notificationSettings().authorizationStatus
        print("Permission snapshot: speech=\(speech.rawValue) zhAvailable=\(recognizer?.isAvailable == true) zhOnDevice=\(recognizer?.supportsOnDeviceRecognition == true) notifications=\(authorization.rawValue)")
        if voice.audioId != nil {
            if speech == .authorized, recognizer?.isAvailable == true, recognizer?.supportsOnDeviceRecognition == true {
                voice.transcribe { [weak self] in self?.captureDraft.appendTranscript($0) }
                for _ in 0..<110 {
                    if !voice.transcribing { break }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                let text = captureDraft.text
                print("On-device speech: reviewed=\(!text.isEmpty) expectedWords=\(text.contains("夜班") && text.contains("复查")) status=\(voice.status ?? "none")")
            } else {
                print("On-device speech: skipped without a prompt; file still available")
            }
            voice.togglePlayback()
            let started = voice.playing
            if started { voice.togglePlayback() }
            print("Restored draft playback: started=\(started) stopped=\(!voice.playing)")
            let saved = store.capture(captureDraft.text, kind: .note, audioId: voice.audioId, thoughtful: false)
            print("Synthetic audio attachment: saved=\(saved)")
        }
        if authorization == .authorized || authorization == .provisional {
            // Long lead time and an isolated bundle keep the probe out of the user's notification stream.
            let entry = Entry(kind: .task, title: "隔离验收通知", originalText: "合成提醒")
            store.updateSettings { $0.localNotifications = true }
            _ = store.put(entry)
            store.setReminder(entry, status: .scheduled, date: Date().addingTimeInterval(86_400))
            await store.refreshNotifications(using: SystemNotifications(center: notifications))
            let first = await notifications.pendingNotificationRequests().map(\.identifier)
            store.setReminder(entry, status: .scheduled, date: Date().addingTimeInterval(90_000))
            await store.refreshNotifications(using: SystemNotifications(center: notifications))
            let second = await notifications.pendingNotificationRequests().map(\.identifier)
            store.setReminder(entry, status: .undated)
            await store.refreshNotifications(using: SystemNotifications(center: notifications))
            let last = await notifications.pendingNotificationRequests().map(\.identifier)
            print("Native notification: scheduled=\(first.count == 1) replaced=\(second.count == 1 && first != second) cancelled=\(last.isEmpty)")
        } else {
            print("Native notification: not scheduled; current authorization is insufficient")
        }
        NSApp.terminate(nil)
    }

    private func acceptSavedAudio() async {
        if let entry = store.entries.first(where: { $0.audioId != nil }), let id = entry.audioId,
           let player = try? AVAudioPlayer(contentsOf: store.audioURL(id)) {
            player.volume = 0
            let started = player.play()
            try? await Task.sleep(for: .milliseconds(250))
            let advancing = player.currentTime > 0
            player.stop()
            print("Saved audio after relaunch: attached=true decoded=\(player.duration > 3) started=\(started) advancing=\(advancing)")
        } else {
            print("Saved audio after relaunch: attached=false")
        }
        NSApp.terminate(nil)
    }
}
