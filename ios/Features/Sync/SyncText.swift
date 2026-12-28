import Foundation

/// 同步状态的说法，照安卓 syncStatus / syncLine / pendingWhy。只说有证据的话。
enum SyncText {
    struct Summary: Equatable {
        var title: String
        var detail: String
        var warn = false
    }

    struct Notice: Equatable {
        var title: String
        var isError: Bool
        /// 点进去看待传；否则去设置。
        var opensPending: Bool
    }

    static func waitingCount(_ status: SyncStatus) -> Int { Set(status.pending.map(\.itemID)).count }

    /// 从没连过服务器就没有在传，不说「还没传完」。
    static func showsUnsent(_ status: SyncStatus) -> Bool {
        !status.conflicts.isEmpty || (status.connection != nil && waitingCount(status) > 0)
    }

    private static func rejection(_ status: SyncStatus) -> String? {
        status.pending.lazy.compactMap { if case .rejected(let reason) = $0.state { reason } else { nil } }.first
    }

    static func syncedAgo(_ at: Date, dates: HomeDates) -> String {
        let minutes = Int(dates.now.timeIntervalSince(at) / 60)
        if minutes < 1 { return "刚刚" }
        if minutes < 60 { return "\(minutes) 分钟前" }
        return dates.headline(at)
    }

    static func summary(_ status: SyncStatus, dates: HomeDates, server: String = "你自己的服务器") -> Summary {
        let waiting = waitingCount(status)
        let before = status.lastSyncedAt.map { syncedAgo($0, dates: dates) + "同步过" }
        guard status.connection != nil else {
            return Summary(title: "只在这台手机上", detail: "还没连服务器，别的设备看不到这些记录。")
        }
        switch status.block {
        case .needsPairing:
            return Summary(title: "需要重新连接", detail: "登录已失效，记录都在这台手机里。", warn: true)
        case .differentLibrary:
            return Summary(title: "这不是原来的资料库", detail: "这个地址现在指向另一个资料库。内容先留在本机，不会发过去。", warn: true)
        case .unsupportedProtection:
            return Summary(title: "服务器还不能只存着",
                           detail: "它无法保证发上去的内容不被拿去分析，所以先不发。升级服务器后再同步。", warn: true)
        default: break
        }
        switch status.authorization {
        case .awaitingDecision:
            return Summary(title: "连上了，还没开始传", detail: "要不要把记录发过去，由你决定。", warn: true)
        case .declined:
            return Summary(title: "连着服务器，但不发送", detail: "记录都留在这台手机上。随时可以改。")
        case .allowStorageOnly: break
        }
        if status.block == .offline {
            return Summary(title: "手机没有网络", detail: (before.map { $0 + "，" } ?? "") + "新记的先存在手机里")
        }
        if status.block == .serverUnavailable {
            return Summary(title: "连不上服务器", detail: (before.map { $0 + "，" } ?? "") + "内容都还在手机里", warn: true)
        }
        if !status.conflicts.isEmpty {
            return Summary(title: "有 \(status.conflicts.count) 页两边改得不一样", detail: "选好之前，两版都留着。", warn: true)
        }
        if let reason = rejection(status) {
            return Summary(title: "有内容没传上去", detail: reason, warn: true)
        }
        if waiting > 0 { return Summary(title: "还有 \(waiting) 条没传完", detail: before ?? "还没同步成功过") }
        guard let before else { return Summary(title: "还没同步过", detail: "连着\(server)") }
        return Summary(title: "都传完了", detail: "\(before)，连着\(server)")
    }

    /// 首页顶上的一句。一切正常、从没连过、或用户自己选了不发时不出现。
    static func homeNotice(_ status: SyncStatus?) -> Notice? {
        guard let status else { return nil }
        let waiting = waitingCount(status)
        if !status.conflicts.isEmpty {
            return Notice(title: "有 \(status.conflicts.count) 页两边改得不一样", isError: true, opensPending: true)
        }
        if rejection(status) != nil { return Notice(title: "有内容没传上去", isError: true, opensPending: true) }
        guard status.connection != nil else { return nil }
        switch status.block {
        case .needsPairing: return Notice(title: "要重新连接服务器", isError: false, opensPending: false)
        case .differentLibrary: return Notice(title: "服务器换了资料库，内容先留在本机", isError: true, opensPending: false)
        case .unsupportedProtection: return Notice(title: "服务器版本太旧，内容先留在本机", isError: false, opensPending: false)
        default: break
        }
        switch status.authorization {
        case .awaitingDecision: return Notice(title: "还没决定要不要发到服务器", isError: false, opensPending: false)
        case .declined: return nil
        case .allowStorageOnly: break
        }
        switch status.block {
        case .offline:
            return Notice(title: waiting > 0 ? "离线，\(waiting) 页在等网络" : "离线", isError: false, opensPending: waiting > 0)
        case .serverUnavailable where waiting > 0:
            return Notice(title: "连不上服务器，\(waiting) 页在等", isError: false, opensPending: true)
        default: return nil
        }
    }

    static func pendingWhy(_ status: SyncStatus) -> String {
        let kept = "都存在这台手机里。"
        if status.connection == nil { return "还没连服务器。\(kept)" }
        if status.block == .needsPairing { return "要重新连接服务器。\(kept)" }
        if status.block == .differentLibrary { return "这个地址换成了另一个资料库。\(kept)" }
        if status.block == .unsupportedProtection { return "服务器还不能保证只存着。\(kept)" }
        if status.authorization == .declined { return "你选了先不发。\(kept)" }
        if status.authorization == .awaitingDecision { return "等你决定要不要发。\(kept)" }
        if status.block == .offline { return "手机没有网络。\(kept)" }
        if status.block == .serverUnavailable { return "连不上服务器。\(kept)" }
        if rejection(status) != nil { return "有些改动还没传上去，原因写在下面。\(kept)" }
        if !status.conflicts.isEmpty { return "有两边改得不一样的，选好才能传。\(kept)" }
        return "在排队，会自动传。\(kept)"
    }

    static func pendingLine(_ intent: String) -> String {
        switch intent {
        case "capture", "create": "新记的一页，还没传上去"
        case "edit": "改过的正文还没传上去"
        case "complete": "划掉了，别的设备还不知道"
        case "reschedule": "改了提醒时间，别的设备还不知道"
        case "proposal": "对语音待办的选择还没传上去"
        case "dismiss": "「不用提醒」还没传上去"
        case "transcribe": "重新转写的请求还没传上去"
        case "patch": "改过的标题、备注或标记还没传上去"
        case "task": "待办状态的改动还没传上去"
        case "delete": "删掉了，服务器还不知道"
        case "message": "聊的话还没发出去"
        case "draft": "对话里打了一半的话还没发"
        case "skill": "选的聊法还没发出去"
        case "manual": "补充的正文还没传上去"
        case "reprocess": "重新处理的请求还没传上去"
        case "halt": "取消处理的请求还没传上去"
        case "cancel": "停止回复的请求还没传上去"
        case "retry": "重试回复的请求还没传上去"
        case "endskill": "结束这次聊法的请求还没传上去"
        case "ask": "提的问题还没发出去"
        case "unask": "删掉提问的请求还没传上去"
        default: "还有一处改动没传上去"
        }
    }

    /// 改期或完成还没传上去时，别的设备上的旧提醒仍可能响。
    static func staleAlarmWarning(_ intents: [String]) -> String? {
        intents.contains("complete") || intents.contains("reschedule") ? "别的设备上原来的提醒仍可能响" : nil
    }

    /// 处理用途的中文名；认不出来的原样显示。
    static func purposeName(_ purpose: String) -> String {
        switch purpose {
        case "analysis": "分析与提炼"
        case "vision": "看图"
        case "transcription": "录音转文字"
        case "embedding": "语义检索"
        case "link_fetch": "抓取链接内容"
        default: purpose
        }
    }

    static func providerLines(_ provider: ProcessingProvider) -> [String] {
        var lines = ["交给：" + ([provider.provider, provider.model].compactMap { $0 }.joined(separator: " · "))]
        if let location = provider.location, !location.isEmpty { lines.append("运行位置：\(location)") }
        lines.append(provider.dataSent.map { "发出服务器的内容：\($0)" } ?? "内容不离开服务器")
        return lines
    }

    static func shownAddress(_ url: URL) -> String {
        var text = url.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return text.hasPrefix("https://") ? String(text.dropFirst(8)) : text
    }

    /// 只有本机能访问的地址，别的设备扫了也连不上。
    static func isLoopback(_ uri: URL) -> Bool {
        let base = URLComponents(url: uri, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "base_url" }?.value
        let host = (base.flatMap(URL.init(string:)) ?? uri).host?.lowercased() ?? ""
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    static func countdown(_ left: TimeInterval) -> String {
        let seconds = Int(max(left, 0).rounded(.up))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// 「合在一起改」先填上的内容：两版不同就都放进去。
    static func merged(_ conflict: SyncConflict) -> String {
        var parts: [String] = []
        for text in [conflict.localText, conflict.serverText ?? ""] where !text.isEmpty && !parts.contains(text) {
            parts.append(text)
        }
        return parts.joined(separator: "\n")
    }
}
