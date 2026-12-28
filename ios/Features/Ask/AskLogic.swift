import Foundation

/// 查找和索问里能脱离界面算清楚的部分：能不能用服务器、结果怎么合、每种状态怎么说。
/// 说法照安卓 FindPages.kt；只说有证据的话。
enum ServerGate: Equatable {
    case ready, offline, unpaired, reconnect, blocked, notAuthorized, noConsent

    static func of(_ status: SyncStatus?) -> ServerGate {
        guard let status, status.connection != nil else { return .unpaired }
        switch status.block {
        case .needsPairing: return .reconnect
        case .differentLibrary, .unsupportedProtection: return .blocked
        default: break
        }
        guard status.authorization == .allowStorageOnly else { return .notAuthorized }
        guard status.processingAllowed else { return .noConsent }
        return status.block == .offline || status.block == .serverUnavailable ? .offline : .ready
    }

    /// 联网找字不需要处理授权（服务器只按字面找）。离线时照样试一次，取不到再说。
    var canSearchOnline: Bool { self == .ready || self == .noConsent || self == .offline }
    /// 离线时问题先存本机。
    var canAsk: Bool { self == .ready || self == .offline }

    /// 提问页上的说明；能直接问时为 nil。
    var askNotice: String? {
        switch self {
        case .ready: nil
        case .offline: "现在连不上服务器。问题会先存在本机，连上后发出去。"
        case .unpaired: "问浮标要先连接服务器，现在只能搜本机记录。"
        case .reconnect: "登录已失效，重新连接服务器后才能问。"
        case .blocked: "现在这台服务器用不了，不能问；查找仍搜本机记录。"
        case .notAuthorized: "要先允许把记录发到服务器，才能问浮标。"
        case .noConsent: "问浮标要服务器处理内容，先在设置里允许处理。"
        }
    }
}

extension SyncStatus {
    /// 只在服务器上的原件现在取不下来的原因；取得到时为 nil。取原件不需要处理授权，停止发送后也不取。
    var downloadBlocker: String? {
        if connection == nil { return "没连服务器" }
        switch block {
        case .needsPairing: return "登录已失效"
        case .differentLibrary: return "服务器现在用不了"
        default: break
        }
        if authorization == .declined { return "已停止发送" }
        return block == .offline || block == .serverUnavailable ? "现在连不上服务器" : nil
    }
}

/// 一次查找：本机结果先出，联网结果补上来。换了词以后，旧词的回应一律丢掉。
struct SearchSession: Equatable {
    enum Online: Equatable { case off, searching, done, failed }

    private(set) var query = ""
    private(set) var local: [SearchHit]?
    private(set) var remote: [SearchHit] = []
    private(set) var online = Online.off

    static func trimmed(_ query: String) -> String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 同一个词重查（记录变了）时先留着旧结果，不闪空。
    mutating func start(_ text: String) {
        let next = Self.trimmed(text)
        guard next != query else { return }
        query = next
        local = nil
        remote = []
        online = .off
    }

    mutating func takeLocal(_ hits: [SearchHit], for text: String) {
        guard Self.trimmed(text) == query else { return }
        local = hits
    }

    mutating func searching(for text: String) {
        guard Self.trimmed(text) == query else { return }
        online = .searching
    }

    /// nil 表示没取到。
    mutating func takeRemote(_ hits: [SearchHit]?, for text: String) {
        guard Self.trimmed(text) == query else { return }
        if let hits { remote = hits }
        online = hits == nil ? .failed : .done
    }

    /// 联网排好的在前，本机多出来的接在后面；一页只出一行。
    var hits: [SearchHit] {
        var seen: Set<UUID> = []
        return (remote + (local ?? [])).filter { seen.insert($0.itemID).inserted }
    }

    /// 结果上方的一句。
    func status(_ gate: ServerGate) -> String {
        let count = "找到 \(hits.count) 条记录"
        switch gate {
        case .unpaired: return count + "。还没连接服务器，只搜这台手机里的记录。"
        case .reconnect: return count + "。登录已失效，只搜这台手机里的记录。"
        case .blocked: return count + "。服务器现在用不了，只搜这台手机里的记录。"
        case .notAuthorized: return count + "。还没允许发到服务器，只搜这台手机里的记录。"
        case .ready, .offline, .noConsent: break
        }
        switch online {
        case .searching: return "正在向服务器查找…"
        case .failed:
            return count + (gate == .offline ? "。现在离线，只显示这台手机里的记录。" : "。服务器搜索暂时连不上，先显示本机结果。")
        case .done where gate == .noConsent: return count + "。还没允许服务器处理，联网只按字面找。"
        case .off, .done: return count
        }
    }
}

/// 点一条结果或出处该去哪里。
enum HitTarget: Equatable {
    case record
    case paragraph(String)
    case message(UUID)

    static func of(paragraphID: String?, messageID: UUID?) -> HitTarget {
        if let messageID { return .message(messageID) }
        if let paragraphID { return .paragraph(paragraphID) }
        return .record
    }
}

enum AskText {
    /// 命中不在正文时说明字出在哪。标题命中沿用列表自己的提要。
    static func snippet(_ hit: SearchHit) -> String? {
        let text = hit.snippet.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty, hit.field != "title", text != hit.title else { return nil }
        return switch hit.field {
        case "note": "补充里写着：" + text
        case "message": "聊过的内容：" + text
        case "analysis": "提炼：" + text
        case "transcript": "录音里说：" + text
        case "attachment": "附件识别：" + text
        case "snapshot": "原文里：" + text
        default: text
        }
    }

    static func searchEmpty(_ query: String, gate: ServerGate, online: SearchSession.Online) -> (title: String, detail: String) {
        let detail = switch gate {
        case .unpaired, .reconnect, .blocked, .notAuthorized: "只找过这台手机里的记录。换个词试试。"
        default: online == .done ? "本机和服务器都找过了。换个词试试。" : "只找过这台手机里的记录。换个词试试。"
        }
        return ("没找到含“\(query)”的记录", detail)
    }

    /// 原话、网页原文、提炼和附件识别分开叫。
    static func sourceLabel(_ citation: SourceCitation) -> String {
        if citation.fromKnowledge { return "知识库" }
        return switch citation.field {
        case "title": "标题"
        case "body": "记录正文"
        case "note": "你的备注"
        case "transcript": "录音转写"
        case "snapshot": "网页原文"
        case "message": "对话里"
        case "analysis": "提炼，不是原文"
        case "attachment": "附件识别"
        default: "引用"
        }
    }

    /// 还没有答案时的标题和说明。有答案返回 nil。
    static func waiting(_ question: AskedQuestion, gate: ServerGate) -> (title: String, detail: String)? {
        switch question.status {
        case "succeeded": return nil
        case "waiting":
            let title = switch gate {
            case .ready: "问题已存本机，等待发送"
            case .offline: "问题已存本机，连上后发出去"
            case .unpaired, .reconnect: "问题已存本机，连接服务器后会自动回答"
            case .blocked, .notAuthorized, .noConsent: "问题已存本机，还没发出去"
            }
            return (title, gate == .noConsent || gate == .notAuthorized ? gate.askNotice ?? "" : "离开这页也不会丢。")
        case "invalidated":
            return ("引用的记录有变动，旧答案已失效", "之前参考的记录已经删掉或变了，旧答案已清空。可以重新问一次。")
        case "failed", "cancelled":
            return ("这次没能答出来", question.errorMessage ?? "服务器暂时没返回结果，可以再试一次。")
        default:
            // queued、running 和以后新增的状态。
            if gate == .offline { return ("现在离线，连上网后再取回答", "问题已经交给服务器，不会丢。") }
            if gate == .ready { return ("正在翻以前的记录", "不用一直等着，回答好了回来还在。") }
            return ("还没取到回答", gate.askNotice ?? "")
        }
    }

    static func stillRunning(_ status: String) -> Bool { !["succeeded", "failed", "cancelled", "invalidated"].contains(status) }

    /// 历史列表里的一个词。
    static func historyState(_ question: AskedQuestion) -> String {
        switch question.status {
        case "waiting": "等待发送"
        case "succeeded": question.grounded == false ? "依据不足" : "有回答"
        case "failed", "cancelled": "没答出来"
        case "invalidated": "已失效"
        default: "回答中"
        }
    }

    static func todoTitle(_ question: String) -> String {
        "确认：" + question.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// 限定范围时真正能交给服务器的记录。
struct AskScope: Hashable, Codable {
    /// nil 表示翻全部记录。
    var ids: [UUID]?
    /// 从哪次查找来的，只用来说明。
    var query = ""
    /// 命中但交不了的条数（只存着或还没同步）。
    var left = 0

    static let limit = 100
    static let all = AskScope()

    var line: String {
        guard let ids else { return "翻全部可处理的记录。只存着的记录不会交给服务器。" }
        if left > 0 { return "只查这 \(ids.count) 页，另有 \(left) 条结果只存着或还没同步，不会引用。" }
        return "只查这 \(ids.count) 页搜索结果。"
    }

    /// 范围一旦定下就不再变大；交不了的宁可少查，不能改成查全部。
    static func narrowed(to candidates: [(id: UUID, usable: Bool)], query: String) -> (scope: AskScope?, problem: String?) {
        if candidates.count > limit { return (nil, "命中超过 \(limit) 页。请缩小搜索范围后再问。") }
        let ids = candidates.filter(\.usable).map(\.id)
        if ids.isEmpty { return (nil, "这批结果里没有能交给服务器查的记录（只存着，或还没同步）。") }
        return (AskScope(ids: ids, query: query, left: candidates.count - ids.count), nil)
    }
}

/// 没问出去的问题和问过的范围留在本机。
struct AskDrafts {
    struct Draft: Codable, Equatable {
        /// 发送失败后重发沿用同一个 ID，不会问两遍；改过字就换一个。
        var id = UUID()
        var text = ""
        var scope = AskScope.all
        var includeKnowledge = false
    }

    let defaults: UserDefaults

    /// 全部记录和限定范围各留一份。
    func load(scoped: Bool) -> Draft? { read(key(scoped)) }

    func save(_ draft: Draft) {
        let key = key(draft.scope.ids != nil)
        if draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { defaults.removeObject(forKey: key) }
        else { write(draft, key) }
    }

    func clear(scoped: Bool) { defaults.removeObject(forKey: key(scoped)) }

    /// 打开提问页：同一范围的草稿接着写，换了范围只带走新问题。
    func opening(_ scope: AskScope, prefill: String) -> Draft {
        if let kept = load(scoped: scope.ids != nil), kept.scope.ids == scope.ids {
            return kept
        }
        return Draft(text: prefill, scope: scope)
    }

    func remember(scope: AskScope, for question: UUID) {
        guard scope.ids != nil else { return }
        write(scope, "ask.scope." + question.uuidString)
    }

    /// 再问一次时沿用原来的范围；别的设备问的不知道范围。
    func scope(for question: UUID) -> AskScope { read("ask.scope." + question.uuidString) ?? .all }

    private func key(_ scoped: Bool) -> String { scoped ? "ask.draft.scoped" : "ask.draft" }

    private func read<T: Decodable>(_ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func write<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
