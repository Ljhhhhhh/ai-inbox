import Foundation

/// 一篇文章读到哪一步，照安卓 ReadingState。只按本机已有的事实判断。
enum ReadingState: Equatable {
    case ready, fetching, analyzing, noBody, failed, cancelled, stale, local, waiting
}

extension InboxItem {
    /// 先放着或已经取消：不再建议定提醒，也不说哪台设备会响。
    var setAside: Bool { taskStatus == "paused" || taskStatus == "dropped" }
}

/// 文章页的说法。纯逻辑，方便测。
struct Reading {
    let detail: RecordDetail
    /// 这台手机连着服务器。
    let paired: Bool
    var online = true

    static let partialDefault = "仅读到部分正文，以下基于已取得的片段。"

    var state: ReadingState {
        let processing = detail.processing
        let stage = processing?.stage
        let extraction = detail.extraction?.state
        if processing?.isRunning == true {
            return stage == "analyze" || (stage != "extract" && extraction != "failed" && hasBody) ? .analyzing : .fetching
        }
        if processing?.state == "cancelled" { return .cancelled }
        if extraction == "failed" { return .noBody }
        if processing?.state == "failed" {
            return stage == "extract" || (!hasBody && !summarized && stage != "analyze") ? .noBody : .failed
        }
        if summarized { return detail.analysisStale ? .stale : .ready }
        if !paired { return .local }
        if hasBody { return .waiting }
        return extraction == "pending" ? .fetching : .waiting
    }

    var hasBody: Bool {
        detail.snapshot != nil || ["succeeded", "partial"].contains(detail.extraction?.state ?? "")
    }

    private var summarized: Bool {
        guard let analysis = detail.analysis else { return false }
        return !analysis.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && analysis.coverage != "none"
    }

    var partial: Bool { detail.analysis?.coverage == "partial" || detail.extraction?.coverage == "partial" }

    var partialNotice: String {
        [detail.extraction?.state == "failed" ? nil : detail.extraction?.message, detail.analysis?.reason]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? Self.partialDefault
    }

    /// 在这台手机上记下、还没发出去的处理请求。
    private var queued: Bool { detail.processing?.state == "waiting" }

    /// 状态卡的标题；一切正常时为空。
    var statusTitle: String? {
        if queued { return !paired ? "已存本机，连接后处理" : !online ? "已排队，等联网" : "等服务器处理" }
        switch state {
        case .fetching: return !paired || !detail.synced ? "链接已存本机" : "正在读正文"
        case .analyzing: return detail.synced ? "正在提炼" : "已存本机"
        case .noBody: return "没读到正文"
        case .failed: return "提炼失败"
        case .cancelled: return "处理已取消"
        case .stale: return "提炼需要更新"
        case .local: return "已存本机"
        case .waiting: return "还没有提炼结果"
        case .ready: return partial ? "只读到部分正文" : nil
        }
    }

    var statusMessage: String {
        let extractionError = detail.extraction?.message ?? ""
        let processingError = detail.processing?.message ?? ""
        switch state {
        case .noBody:
            let why = !extractionError.isEmpty ? extractionError
                : !processingError.isEmpty ? processingError : "暂时读不到来源的正文。"
            guard detail.source?.url != nil else { return why }
            return why + "\n" + (detail.item.shareNote?.isEmpty == false ? "链接和你写的备注都还在。" : "链接还在。")
        case .failed: return processingError.isEmpty ? "服务器没能生成提炼。" : processingError
        case .cancelled: return processingError.isEmpty ? "可以再试一次。" : processingError
        case .local, .fetching: return paired ? "" : "连接服务器后可以提炼。"
        case .stale: return "之前的提炼对应的是旧正文。"
        case .waiting: return "目前没有可看的要点和判断。"
        case .ready: return partial ? partialNotice : ""
        case .analyzing: return ""
        }
    }

    /// 出了问题，用暖色提示。
    var needsAttention: Bool { [.noBody, .failed, .cancelled, .stale].contains(state) }

    /// 只存着、或处理方式变了还没确认：服务器不会动手。
    var storedOnly: Bool { detail.item.processing == .storageOnly || detail.item.processing == .needsConfirmation }

    /// 服务器正在处理或马上要处理，详情页要隔一会再问一次。
    var awaitsServer: Bool {
        detail.synced && !storedOnly && (detail.processing?.isRunning == true || state == .fetching)
    }

    /// 「再试一次」交给服务器哪一步；没有可重试的为 nil。没获准处理时由页面底部的说明接手。
    var retryStage: String? {
        guard !storedOnly, [.noBody, .failed, .cancelled, .stale, .waiting].contains(state),
              detail.extraction?.manual != true else { return nil }
        let link = detail.source?.url != nil
        if state == .noBody { return link ? "extract" : nil }
        let stopped = ["failed", "cancelled"].contains(detail.processing?.state ?? "") || detail.extraction?.state == "failed"
        if hasBody, stopped || state == .waiting || state == .stale { return "analyze" }
        return link && (stopped || state == .stale || !hasBody) ? "extract" : nil
    }

    /// 能交给服务器动手：连着、这条在服务器上、且没有正在跑的。
    var canAct: Bool { paired && detail.synced && detail.processing?.isRunning != true }

    // MARK: - 来源与时间

    static func sourceLabel(_ kind: String) -> String {
        switch kind {
        case "wechat": "公众号"
        case "x": "X"
        case "github": "GitHub"
        case "xiaohongshu": "小红书"
        case "douyin": "抖音"
        case "bilibili": "B站"
        case "web": "网页"
        case "voice", "audio": "语音"
        case "image": "图片"
        case "file": "文件"
        default: "文字"
        }
    }

    static func sourceLine(_ source: RecordSource?) -> String {
        guard let source else { return "" }
        let label = sourceLabel(source.kind)
        let name = [source.author, source.siteName].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        if name.isEmpty { return label }
        return name.caseInsensitiveCompare(label) == .orderedSame ? name : "\(name)，来自\(label)"
    }

    static func capturedWords(_ at: Date, dates: HomeDates) -> String {
        let minutes = Int(dates.now.timeIntervalSince(at) / 60)
        if minutes < 10 { return "刚刚收下" }
        if minutes < 60 { return "\(minutes) 分钟前收下" }
        let day = dates.spokenDay(at)
        return day == "今天" || day == "昨天" ? "\(day) \(dates.clock(at)) 收下" : "\(day)收下"
    }

    /// 1 正面、0 中性、-1 负面。方向以服务端给的为准，旧数据按内置维度推断。
    static func tone(_ mark: RecordAnalysis.Assessment) -> Int {
        let better = mark.higherIsBetter ?? (["knowledge", "credibility"].contains(mark.dimension) ? true
            : ["clickbait", "advertorial"].contains(mark.dimension) ? false : nil)
        guard let better else { return 0 }
        switch mark.level {
        case "high": return better ? 1 : -1
        case "low": return better ? -1 : 1
        default: return 0
        }
    }

    /// 只有提炼好、没归档、服务器给了已读状态的文章能标已读和未读。
    static func canToggleRead(_ item: InboxItem, detail: RecordDetail?) -> Bool {
        guard item.kind == .article, item.read != nil, !item.archived, let detail else { return false }
        return Reading(detail: detail, paired: true).state == .ready
    }

    /// 删除确认里的话。服务器有的记录会在那边暂存一段时间，但 App 里没有找回入口。
    static func deleteWarning(_ item: InboxItem, copies: Int, onServer: Bool) -> String {
        let alarm = item.completedAt == nil && item.reminderAt != nil ? "，提醒也会一起取消" : ""
        var text = onServer
            ? "过了撤销时间，在 App 里就找不回来\(alarm)。服务器上那份会暂存一段时间再彻底清除。"
            : "过了撤销时间就找不回来\(alarm)。"
        if copies > 0 { text += "\n这条写进过知识库 \(copies) 处。" }
        return text
    }

    /// 记录页顶上的归档、书签和另一台设备。响铃只在确知、且提醒还没到点也没做完时说。
    static func placement(_ item: InboxItem, detail: RecordDetail?, now: Date) -> [String] {
        let ahead = item.reminderAt.map { $0 > now } == true
        let rings = detail?.otherDeviceRings == true && ahead && item.completedAt == nil && !item.setAside
        return [item.archived ? "已归档，首页不再列出" : nil, item.bookmarked ? "加了书签" : nil,
                rings ? "另一台设备也会响" : nil].compactMap { $0 }
    }
}
