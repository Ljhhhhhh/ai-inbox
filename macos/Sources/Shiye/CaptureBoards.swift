#if DEBUG
import AppKit

/// `SHIYE_BOARD=capture-<panel|page>-<状态>`：随手记的各种情况。只在固定数据模式里调用。
extension AppController {
    static let captureBoards = ["empty", "text", "link", "idea", "todo", "files", "drop", "recording",
                                "transcribing", "failed", "nomic", "saved", "savefail", "reopen", "exit"]

    func applyCaptureBoard(_ name: String) {
        let parts = name.split(separator: "-")
        guard store.fixture, parts.count == 2, Self.captureBoards.contains(String(parts[1])) else { return }
        let page = parts[0] == "page", state = String(parts[1])
        if state == "exit" {
            guard quiet, environment["SHIYE_BOARD_EXIT"] == "1" else { return }
            captureDraft.updateText("退出前马上写下的草稿\n第二行 🛟")
            // 同一轮立刻退出，验证不能只依赖延迟自动保存。
            NSApp.terminate(nil)
            return
        }
        if state == "reopen" {
            if page { store.compose() } else { showCapturePanel() }
            return
        }
        _ = store.transaction { library in
            library.entries = Fixtures.board("due")
            library.intents = []
            library.settings.onboarding = nil
            // 「收下后帮我想想」只在配对过时出现
            library.settings.serverId = state == "idea" ? "fixture" : nil
        }
        // 样例目录里可能带着上一张画板的录音草稿
        voice.clear(removeRecording: true)
        captureDraft.reset()
        switch state {
        case "text": captureDraft.text = "周末去东边那片礁石滩试一下慢门。带上脚架和雨衣，先看潮汐表。"
        case "link": captureDraft.text = "https://example.com/slow-shutter"
        case "idea":
            captureDraft.text = "把阳台灯换成声控的"
            captureDraft.chosenKind = .idea
            captureDraft.thoughtful = true
        case "todo":
            captureDraft.text = "明天下午三点去物业拿门禁卡"
            captureDraft.chosenKind = .task
        case "files":
            captureDraft.text = "这张椅子的尺寸，回头比一下"
            captureDraft.chosenKind = .note
            captureDraft.attachments = boardFiles()
            boardRecording()
        case "recording":
            voice.audioId = UUID()
            voice.recording = true
            voice.meter.levels = (0..<VoiceMeter.bars).map { abs(sin(Double($0) * 1.7) * cos(Double($0) * 0.37)) }
            voice.meter.seconds = 7
        case "transcribing":
            boardRecording()
            voice.transcribing = true
        case "failed":
            boardRecording()
            voice.issue = .notHeard(title: "这次没听清，录音留着", detail: nil)
        case "nomic": voice.issue = .microphoneDenied
        case "savefail":
            captureDraft.text = "把阳台灯换成声控的"
            captureDraft.chosenKind = .idea
        default: break
        }
        CaptureView.boardInitial = CaptureInitial(saved: state == "saved", failed: state == "savefail", dropping: state == "drop")
        if page { store.compose() } else { showCapturePanel() }
    }

    private func boardRecording() {
        let id = UUID()
        try? Data().write(to: store.audioURL(id))
        voice.audioId = id
    }

    private func boardFiles() -> [Attachment] {
        let image = NSImage(size: NSSize(width: 200, height: 200), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: NSRect(x: 100, y: 100, width: 60, height: 60)).fill()
            return true
        }
        var result: [Attachment] = []
        if let picture = try? MediaImport.importPasteboardImage(image, into: store) { result.append(picture) }
        if let file = try? MediaImport.saveBlob(data: Data(repeating: 37, count: 640_000), kind: "file", filename: "椅子尺寸.pdf",
                                                mimeType: "application/pdf", into: store) {
            result.append(file)
        }
        return result
    }
}
#endif
