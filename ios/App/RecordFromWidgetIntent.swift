import AppIntents

/// 组件上的录音键。链接谁都能拼，只有组件按钮能走到这里，所以只有它可以直接开麦。
/// 同时编进应用和组件；`openAppWhenRun` 让 `perform` 在应用里跑。
struct RecordFromWidgetIntent: AppIntent {
    static let title: LocalizedStringResource = "录音"
    static let openAppWhenRun = true
    static let isDiscoverable = false  // 不给快捷指令和 Siri

    @MainActor func perform() async throws -> some IntentResult {
        WidgetRecordingInbox.receive()
        return .result()
    }
}

/// 冷启动时点击可能早于应用装配好，先记着。
@MainActor enum WidgetRecordingInbox {
    private static var pending = false
    private static var handler: (() -> Void)?

    static func receive() {
        if let handler { handler() } else { pending = true }
    }

    static func connect(_ new: @escaping () -> Void) {
        handler = new
        if pending {
            pending = false
            new()
        }
    }
}
