import Foundation
import NaturalLanguage

enum Kind: String, Codable, CaseIterable {
    case article, idea, task, note
    var label: String {
        switch self {
        case .article: "阅读"
        case .idea: "想法"
        case .task: "待办"
        case .note: "笔记"
        }
    }
}

enum Source: String, Codable {
    case wechat, web, x, github, xiaohongshu, douyin, bilibili, voice, text, image, file
    var label: String {
        switch self {
        case .wechat: "公众号"
        case .web: "网页"
        case .x: "X"
        case .github: "GitHub"
        case .xiaohongshu: "小红书"
        case .douyin: "抖音"
        case .bilibili: "B站"
        case .voice: "语音"
        case .text: "文字"
        case .image: "图片"
        case .file: "文件"
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Source(rawValue: raw) ?? .web
    }

    static func classify(_ url: URL) -> Self {
        switch url.host?.lowercased() {
        case "mp.weixin.qq.com": .wechat
        case "x.com", "www.x.com", "mobile.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com", "t.co": .x
        case "github.com", "www.github.com": .github
        case "xiaohongshu.com", "www.xiaohongshu.com", "xhslink.com": .xiaohongshu
        case "douyin.com", "www.douyin.com", "iesdouyin.com", "www.iesdouyin.com", "v.douyin.com": .douyin
        case "bilibili.com", "www.bilibili.com", "m.bilibili.com", "b23.tv": .bilibili
        default: .web
        }
    }
}

enum Skill: String, Codable, CaseIterable {
    case general, grillMe = "grill_me", feasibility = "value_feasibility"
    var label: String {
        switch self {
        case .general: "本条对话"
        case .grillMe: "Grill Me"
        case .feasibility: "价值与可行性"
        }
    }
}

struct Paragraph: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var text: String
    var sectionIndex: Int?
    var kind: String?
}

struct Recommendation: Codable, Equatable {
    var paragraphId: String
    var reason: String
}

struct Assessment: Codable, Equatable {
    var dimension: String
    var label: String
    var level: String
    var levelLabel: String
    var reason: String
    var higherIsBetter: Bool? = nil

    /// 1 正面、0 中性、-1 负面。方向以服务端给的 higher_is_better 为准，旧数据按内置维度推断，未知维度中性。
    var tone: Int {
        let order = ["low": 0, "medium": 1, "high": 2][level] ?? 1
        let better = higherIsBetter ?? ["knowledge": true, "credibility": true, "clickbait": false, "advertorial": false][dimension]
        guard let better, order != 1 else { return 0 }
        return (order == 2) == better ? 1 : -1
    }
}

struct Reading: Codable, Equatable {
    var judgment: String
    var reason: String
    var summary: String
    var recommendations: [Recommendation]
    var oneLine: String? = nil
    var category: String? = nil
    var keyPoints: [String]? = nil
    var assessments: [Assessment]? = nil
}

struct Attachment: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var kind: String
    var filename: String
    var mimeType: String
    var byteSize: Int
    var sha256: String
    var state: String = "pending"
    var extractState: String?
    var extractedText: String?
    var durationMs: Int?
}

struct Message: Codable, Identifiable, Equatable {
    enum Role: String, Codable { case user, assistant }
    var id: UUID = UUID()
    var role: Role
    var text: String
    var skill: Skill
    var createdAt = Date()
    var seq: Int?
    var status: String?
    var error: String?
    var errorCode: String?
    var citations: [Citation]?
    var attachments: [Attachment]?
}

struct Reminder: Codable, Equatable {
    enum Status: String, Codable { case undated, proposed, scheduled, completed }
    var status: Status = .undated
    var date: Date?
    var timezone = TimeZone.current.identifier
    var history: [String] = []
    var id: UUID?
    var version: Int?
    var planVersion: Int?
    var setupState: String?
    var deadlineNote: String?
    var dismissedCandidateKey: String?
    var ambiguousSource: String?
    var ambiguousTimes: [String]?
}

struct TaskSupplement: Codable, Identifiable, Equatable {
    var id: String
    var sourceItemId: UUID?
    var text: String
    var createdAt: Date?
}

struct VoiceCandidateTarget: Codable, Identifiable, Equatable {
    var id: UUID { itemId }
    var itemId: UUID
    var title: String
    var version: Int
    var reminderVersion: Int
    var reminderAt: Date?
    var status: String
    var reason: String?
}

struct VoiceProposalState: Codable, Equatable {
    var status: String?
    var remindAt: Date?
    var timezone: String?
    var reminderState: String?
    var noteText: String?
    var deadlineNote: String?
}

struct VoiceProposal: Codable, Identifiable, Equatable {
    var id: UUID
    var sourceItemId: UUID
    var sourceRevision: Int
    var revision: Int = 1
    var action: String
    var status: String
    var targetItemId: UUID?
    var candidateTargets: [VoiceCandidateTarget] = []
    var excerpt: String
    var beforeState: VoiceProposalState?
    var afterState: VoiceProposalState?
    var targetVersion: Int?
    var reminderVersion: Int?
    var needsTimeInput = false
    var reason: String?
    var localPendingAction: String?
}

struct ServerTranscription: Codable, Equatable {
    let state: String
    let text: String?
    let provider: String?
    let error: String?
    let errorCode: String?

    init(state: String, text: String?, provider: String?, error: String?, errorCode: String? = nil) {
        self.state = state
        self.text = text
        self.provider = provider
        self.error = error
        self.errorCode = errorCode
    }
}

struct Entry: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var kind: Kind
    /// 类型只是本机的临时判断，上传时交给服务端识别。旧版本留下的记录没有这一项，按原来的方式发送类型。
    var autoKind: Bool?
    var title: String
    var originalText: String
    var source: Source = .text
    var sourceUrl: URL?
    var audioId: UUID?
    var attachments: [Attachment]?
    var serverTranscription: ServerTranscription?
    var paragraphs: [Paragraph] = []
    var reading: Reading?
    var processingError: String?
    var processingErrorCode: String?
    var processingPending = false
    var snapshotId: String?
    var coverage: String?
    var extractionState: String?
    var extractionMessage: String?
    var extractionErrorCode: String?
    var bodyText: String?
    var originalBeforeCorrection: String?
    var author: String?
    var siteName: String?
    var captureNotes: [String]?
    var captureMode: String?
    var supplementalText: String?
    var bookmarked: Bool?
    /// 只有服务端返回过这个字段才有值；没有时当作已读，也绝不发送。
    var read: Bool?
    var messages: [Message] = []
    var skill: Skill = .general
    var reminder: Reminder?
    var archived = false
    var deleted = false
    var snoozedUntil: Date?
    /// 用户选了“暂不设置”的建议时间。服务端没有清除建议的接口，同步回来后仍按本机的选择显示。
    var dismissedProposal: Date?
    /// 服务端的待办状态，冲突卡片用来区分放弃和无提醒。
    var taskStatus: String?
    /// 仅用于冲突副本：提醒类修改被服务端拒绝时的说明。
    var reminderConflict: String?
    var createdAt = Date()
    var timezone = TimeZone.current.identifier
    var version = 0
    var transcriptRevision: Int?
    var captureContextItemId: UUID?
    var supplements: [TaskSupplement]?
    var voiceProposals: [VoiceProposal]?
    /// 由 Agent 存入时是它的名称。旧服务端和旧缓存没有这一项。
    var agentName: String?

    /// 列表、详情和回顾共用的来源说明，名称过长时截断。
    var agentLabel: String? {
        guard let name = agentName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return "\(name.count > 20 ? name.prefix(19) + "…" : name[...]) 整理"
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != "帖文正文", !trimmed.isEmpty { return trimmed }
        if let firstBody = paragraphs.first(where: { $0.kind != "heading" && $0.text.trimmingCharacters(in: .whitespacesAndNewlines) != "帖文正文" }) {
            let line = firstBody.text.trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: .newlines).first ?? ""
            if !line.isEmpty {
                return Self.clipSentence(line, maxLength: 60)
            }
        }
        return trimmed
    }

    /// 无独立标题的社媒短帖（如 X 推文）：标题只是正文首段前缀时，在快照视图中避免将首句重复渲染为巨幅 H1。
    var isTitleDuplicatedInBody: Bool {
        guard let firstBody = paragraphs.first(where: {
            $0.kind != "heading" && $0.text.trimmingCharacters(in: .whitespacesAndNewlines) != "帖文正文"
        }) else { return false }
        let body = firstBody.text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        var head = displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        if head.hasSuffix("…") { head = String(head.dropLast()).trimmingCharacters(in: .whitespaces) }
        else if head.hasSuffix("...") { head = String(head.dropLast(3)).trimmingCharacters(in: .whitespaces) }
        guard head.count >= 10 else { return false }
        return body.hasPrefix(head)
    }

    private static func clipSentence(_ text: String, maxLength: Int) -> String {
        if text.count <= maxLength { return text }
        let prefix = String(text.prefix(maxLength))
        let terminators: Set<Character> = ["。", "！", "？", "!", "?"]
        if let idx = prefix.firstIndex(where: { terminators.contains($0) }),
           prefix.distance(from: prefix.startIndex, to: idx) >= 12 {
            return String(prefix[...idx])
        }
        return String(text.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// 列表卡片的副预览：避免与标题重复，优先展示摘要、最新 AI 回复或正文后续内容。
    var listPreview: String? {
        func clean(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\n", with: " ")
        }
        let normTitle = clean(title)
        func distinct(_ candidate: String?) -> String? {
            guard let candidate else { return nil }
            let text = clean(candidate)
            guard !text.isEmpty, text != normTitle else { return nil }
            if normTitle.count >= 8 && text.hasPrefix(normTitle) {
                let tail = text.dropFirst(normTitle.count).trimmingCharacters(in: .whitespacesAndNewlines)
                return tail.isEmpty ? nil : String(tail)
            }
            if text.count >= 8 && normTitle.hasPrefix(text) { return nil }
            return text
        }

        if kind == .article {
            if let s = distinct(reading?.summary) { return s }
            if let s = distinct(paragraphs.first?.text) { return s }
            if sourceUrl != nil { return "已保留来源链接" }
        }
        if let reply = messages.last(where: { $0.role == .assistant && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            let firstLine = reply.text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            if let s = distinct(firstLine) { return s }
        }
        // 改过内容的想法和笔记，列表跟着现在的内容走。
        let own = kind == .article ? originalText : content
        let lines = own
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if lines.count > 1, let s = distinct(lines.dropFirst().joined(separator: " ")) {
            return s
        }
        if let s = distinct(own) { return s }
        if let atts = attachments, !atts.isEmpty {
            let imgs = atts.filter { $0.kind == "image" }.count
            let files = atts.filter { $0.kind == "file" }.count
            if imgs > 0 && files > 0 { return "图片 ×\(imgs)，文件 ×\(files)" }
            if imgs > 0 { return imgs == 1 ? "图片附件" : "图片 ×\(imgs)" }
            if files > 0 { return files == 1 ? atts.first(where: { $0.kind == "file" })?.filename : "文件 ×\(files)" }
        }
        return originalText.isEmpty ? "已保留录音" : nil
    }

    static let defaultPartialNotice = "仅读到部分正文，以下基于已取得的片段。"

    /// 旧版缓存会把非失败的 extraction.message 写入 processingError；与 partial 的 reading.reason 一致时不是错误。
    private var legacyPartialMessageInError: String? {
        guard extractionState == nil, extractionMessage == nil, coverage == "partial",
              let err = processingError?.trimmingCharacters(in: .whitespacesAndNewlines), !err.isEmpty,
              let reason = reading?.reason.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else {
            return nil
        }
        let stem = err.trimmingCharacters(in: CharacterSet(charactersIn: "。"))
        return !stem.isEmpty && reason.hasPrefix(stem) ? err : nil
    }

    /// 真正的提取或提炼失败，不含 succeeded / partial 的正常说明。
    var hasProcessingFailure: Bool {
        guard let err = processingError?.trimmingCharacters(in: .whitespacesAndNewlines), !err.isEmpty else {
            return false
        }
        return legacyPartialMessageInError == nil
    }

    /// 非失败状态下的提取说明（包括 succeeded 时的说明与 partial 时的实际原因）。
    var extractionNote: String? {
        guard extractionState != "failed" else { return nil }
        if let msg = extractionMessage?.trimmingCharacters(in: .whitespacesAndNewlines), !msg.isEmpty {
            return msg
        }
        if let legacy = legacyPartialMessageInError { return legacy }
        return nil
    }

    /// coverage == "partial" 时的展示原因；优先使用服务端实际原因，缺失时回退默认文案。
    var partialCoverageNotice: String {
        if let note = extractionNote { return note }
        if let reason = reading?.reason.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            return reason
        }
        return Self.defaultPartialNotice
    }

    /// 阅读记录既没有链接也没有正文（比如语音被归成阅读），没有东西可提取。
    var hasNothingToExtract: Bool {
        kind == .article && reading == nil && sourceUrl == nil && snapshotId == nil
            && paragraphs.isEmpty && !processingPending && !hasProcessingFailure
    }

    var statusLabel: String { statusLabel(connected: true) }

    /// 未连接服务器时，等待服务器处理的状态改说连接后能做什么。
    func statusLabel(connected: Bool) -> String {
        switch kind {
        case .article:
            if let reading { return reading.judgment }
            if hasNothingToExtract { return "" }
            if hasProcessingFailure { return extractionState == "failed" || snapshotId == nil ? "提取失败" : "提炼失败" }
            if processingPending || paragraphs.isEmpty {
                return !connected ? "连接后可提炼" : processingPending ? "待提炼" : "待提取"
            }
            return "原文已缓存"
        case .task:
            switch reminder?.status {
            case .proposed: return "待确认"
            case .scheduled: return (reminder?.date ?? .distantFuture) < Date() ? "已到期" : "已确认时间"
            case .completed: return "已完成"
            default: return "无日期"
            }
        default:
            if !messages.isEmpty { return "讨论中" }
            return !processingPending ? "仅保存" : connected ? "待思考" : "连接后可思考"
        }
    }

    static func capture(_ text: String, kind override: Kind?, audioId: UUID?, attachments: [Attachment] = [],
                        now: Date = Date(), calendar: Calendar = .current) -> Entry {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = firstWebURL(in: normalized)
        let reminderIntent = ["提醒我", "明天下午", "待办", "记得", "帮我发", "发给"].contains { text.contains($0) }
        let kind = override ?? (url != nil ? .article : reminderIntent ? .task : .idea)
        let summaryLine = normalized.components(separatedBy: .newlines).first ?? normalized
        let imagesOnly = !attachments.isEmpty && attachments.allSatisfy { $0.kind == "image" }
        let fallbackTitle: String
        if audioId != nil { fallbackTitle = "语音记录" }
        else if imagesOnly { fallbackTitle = "图片记录" }
        else if let first = attachments.first { fallbackTitle = String(first.filename.prefix(72)) }
        else { fallbackTitle = "新记录" }
        let title = summaryLine.isEmpty ? fallbackTitle : String(summaryLine.prefix(72))
        var entry = Entry(kind: kind, title: title, originalText: text)
        entry.autoKind = override == nil
        if let url { entry.source = Source.classify(url) }
        else if audioId != nil { entry.source = .voice }
        else if imagesOnly { entry.source = .image }
        else if !attachments.isEmpty { entry.source = .file }
        else { entry.source = .text }
        entry.sourceUrl = url
        entry.audioId = audioId
        entry.attachments = attachments.isEmpty ? nil : attachments
        entry.createdAt = now
        entry.timezone = calendar.timeZone.identifier
        if kind == .task {
            let date = proposedDate(in: text, now: now, calendar: calendar)
            entry.reminder = Reminder(status: date == nil ? .undated : .proposed, date: date, timezone: calendar.timeZone.identifier)
        }
        return entry
    }

    /// 没有亲自选类型时的归属：写明 http(s) 的链接归「阅读」，其余都是「想法」。
    static func defaultKind(for text: String) -> Kind { explicitWebURL(in: text) == nil ? .idea : .article }

    static func firstWebURL(in text: String) -> URL? { explicitWebURL(in: text) ?? webURLs(in: text).first?.url }

    /// 只认写明 http:// 或 https:// 的链接；「example.com」这类裸域名不算。
    static func explicitWebURL(in text: String) -> URL? {
        guard text.range(of: "http", options: .caseInsensitive) != nil else { return nil }
        return webURLs(in: text).first {
            let typed = $0.typed.lowercased()
            return typed.hasPrefix("http://") || typed.hasPrefix("https://")
        }?.url
    }

    private static func webURLs(in text: String) -> [(url: URL, typed: Substring)] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let url = match.url, let range = Range(match.range, in: text),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil, url.user == nil, url.password == nil else { return nil }
            return (url, text[range])
        }
    }

    /// 与安卓端 `Capture.suggested` 同一套规则，认不出的再交给系统识别。
    static func proposedDate(in text: String, now: Date, calendar: Calendar) -> Date? {
        let sentence = arabicHours(text)
        if let match = sentence.firstMatch(of: #/(\d{1,4})\s*(分钟|小时)后/#), let amount = Int(match.1), amount > 0 {
            return now.addingTimeInterval(Double(amount) * (match.2 == "分钟" ? 60 : 3600))
        }
        let clock = sentence.firstMatch(of: #/(凌晨|早上|上午|中午|下午|傍晚|晚上)?\s*(\d{1,2})(?:[:：](\d{2})|点(半|\d{1,2})?)/#)
        let part = ["凌晨", "早上", "上午", "中午", "下午", "傍晚", "晚上"].first { sentence.contains($0) }
        var hour: Int? = nil
        var minute = 0
        if let clock {
            hour = Int(clock.2)
            if let digits = clock.3 ?? clock.4 { minute = digits == "半" ? 30 : Int(digits) ?? 0 }
        }
        if let found = hour, let part, (1...11).contains(found), ["中午", "下午", "傍晚", "晚上"].contains(part) { hour = found + 12 }
        if hour == nil, let part {
            let defaults: [String: Int] = ["凌晨": 2, "早上": 9, "上午": 9, "中午": 12, "下午": 15, "傍晚": 18, "晚上": 20]
            hour = defaults[part]
        }
        if let hour {
            let days = sentence.contains("后天") ? 2 : sentence.contains("明天") ? 1 : 0
            guard (0...23).contains(hour), (0...59).contains(minute),
                  let day = calendar.date(byAdding: .day, value: days, to: now),
                  let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
                  date > now else { return nil }
            return date
        }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
        guard let match = detector?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let date = match.date, date > now else { return nil }
        return date
    }

    /// 「下午三点」换成「下午3点」。只认跟在日子或时段后面的数字，避免把「三点建议」当成钟点。
    static func arabicHours(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "今晚", with: "今天晚上")
            .replacingOccurrences(of: "明晚", with: "明天晚上").replacingOccurrences(of: "明早", with: "明天早上")
        let names = ["十二", "十一", "十", "九", "八", "七", "六", "五", "四", "三", "两", "二", "一"]
        let values = [12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 2, 1]
        for (name, value) in zip(names, values) {
            result = result.replacingOccurrences(of: "(?<=今天|明天|后天|凌晨|早上|上午|中午|下午|傍晚|晚上)\\s*\(name)点", with: "\(value)点", options: .regularExpression)
        }
        return result
    }
}

struct Citation: Identifiable, Codable, Equatable {
    // 同一记录可能有多条不带段落的引用（标题、提炼、附件），带上引文区分
    var id: String { "\(entryId.uuidString)-\(paragraphId ?? "record-\(quote)")" }
    var entryId: UUID
    var paragraphId: String?
    var title: String
    var source: String
    var quote: String
    /// 回答正文里用的编号。
    var n: Int?
}

struct StandingAnswer: Codable, Equatable {
    var text: String
    var citations: [Citation]
    var scope: String?
    var questionId: UUID?
    var points: [String]?
    var knowledge: [KnowledgeCitation]?
    /// 服务端没有答成（失败或引用被删）；`text` 是原因。
    var failed: Bool?
    var errorCode: String?
}

struct KnowledgeCitation: Identifiable, Codable, Equatable {
    let id: Int
    let title: String
    let path: String
    let quote: String
}

enum KnowledgeTarget: String, CaseIterable, Codable {
    case obsidian, basicMemory = "basic_memory"
    var label: String { self == .obsidian ? "Obsidian" : "Basic Memory" }
}

struct KnowledgeMatch: Identifiable, Equatable {
    let target: KnowledgeTarget
    let title: String
    let path: String
    let snippet: String

    var id: String { target.rawValue + ":" + path }
}

struct Excerpt: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var text: String
    var citations: [Citation]
    var target: KnowledgeTarget
    var destination: String?
    var error: String?
    var preview: String?
    var hash: String?
    var version: Int?
    var status: String?
    var writeStatus: String?
    var questionId: UUID?
}

struct WireRequest: Codable, Equatable {
    var method: String
    var path: String
    var body: Data?
}

struct Intent: Codable, Identifiable, Equatable {
    enum Action: String, Codable {
        case upsert, analyze, reply, publish, cancelExcerpt, retry, exitSkill, reviewAction
        var label: String {
            switch self {
            case .upsert: "新增/更新记录"
            case .analyze: "主动思考"
            case .reply: "发送追问"
            case .publish: "精选同步"
            case .cancelExcerpt: "取消精选"
            case .retry: "重试操作"
            case .exitSkill: "退出 Skill"
            case .reviewAction: "回顾处理"
            }
        }
    }
    var id: UUID = UUID()
    var action: Action
    var entryId: UUID
    var entry: Entry?
    var message: Message?
    var excerpt: Excerpt?
    var skill: Skill?
    var previous: Entry?
    var wire: WireRequest?
    var selectedParagraph: String?
    var selectedSnapshot: String?
    var reviewAction: String?
    var error: String?
    var errorCode: String?
}

enum ThemeMode: String, Codable, CaseIterable {
    case system, light, dark
    var label: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }
}

struct Settings: Codable, Equatable {
    static let localServer = "http://127.0.0.1:18741"
    var server = localServer
    var deviceId: UUID?
    var cursor: String?
    var serverId: String?
    /// 多用户账号空间绑定的账号编号；单人/默认空间为空。
    var accountId: String?
    /// 最近一次从 `/v1/account` 读取的账号与额度缓存。
    var accountInfo: AccountInfo?
    var isPrimary: Bool?
    var lastReportedPermission: String?
    var lastSync: Date?
    /// 是否已为补齐 `read` 从头拉取过一次。
    var readBackfilled: Bool?
    var hotKeyCode: UInt32 = 49
    var hotKeyModifiers: UInt32 = 2048
    var hotKeyEnabled = true
    var showReview = true
    var localNotifications = false
    var reviewOpenedAt: Date?
    var skippedAssociationUntil: Date?
    var themeMode: ThemeMode?
    var onboarding: Onboarding?

    var resolvedThemeMode: ThemeMode { themeMode ?? .system }
}

struct Library: Codable, Equatable {
    var entries: [Entry] = []
    var intents: [Intent] = []
    var conflicts: [String: Entry] = [:]
    /// 记录冲突里被服务端拒绝的那次请求。旧版本的资料库没有这一项。
    var conflictPatches: [String: WireRequest]?
    var failedIntents: [Intent] = []
    var excerpts: [Excerpt] = []
    var settings = Settings()
    var remoteEntries: [Entry] = []
    var notifiedPlans: [String: String] = [:]
    var dailyReview: DailyReview?
}

struct DailyReview: Codable, Equatable {
    var date: Date
    let timezone: String
    var cards: [ReviewCard]
}

enum LocalSearch {
    static func tokens(_ text: String) -> Set<String> {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text.lowercased()
        var result: Set<String> = []
        guard let normalized = tokenizer.string else { return [] }
        tokenizer.enumerateTokens(in: normalized.startIndex..<normalized.endIndex) { range, _ in
            let token = String(normalized[range])
            if token.count > 1 { result.insert(token) }
            return true
        }
        return result
    }

    static func citations(for query: String, entries: [Entry]) -> [Citation] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let terms = tokens(query)
        guard !query.isEmpty else { return [] }
        func score(_ text: String) -> Int {
            let haystack = text.lowercased()
            return haystack.contains(query) ? 100 : terms.filter { haystack.contains($0) }.count
        }
        return entries.filter { !$0.deleted }.compactMap { entry -> (Int, Citation)? in
            let title = entry.displayTitle
            // 备注和提炼结果没有段落锚点，点开后落在提炼页。
            var candidates: [(String?, String)] = [(nil, entry.originalText)]
            candidates += (entry.captureNotes ?? []).map { (nil, $0) }
            if let reading = entry.reading {
                candidates += ([reading.summary] + (reading.keyPoints ?? []) + [reading.category].compactMap { $0 }).map { (nil, $0) }
            }
            candidates += entry.paragraphs.map { ($0.id, $0.text) }
            if let body = entry.bodyText { candidates.append((nil, body)) }
            candidates += entry.messages.map { ("message-\($0.id.uuidString)", $0.text) }
            let matched = candidates.filter { score($0.1) > 0 }
                .map { (total: score(title + " " + $0.1), own: score($0.1), anchor: $0.0, quote: $0.1) }
                .max { ($0.total, $0.own) < ($1.total, $1.own) }
            let titleScore = score(title)
            let best = max(titleScore, matched?.total ?? 0)
            guard best > 0 else { return nil }
            let quote = matched?.quote ?? entry.reading?.summary ?? entry.paragraphs.first?.text ?? entry.originalText
            return (best * 2 + (titleScore > 0 ? 1 : 0),
                    Citation(entryId: entry.id, paragraphId: matched?.anchor, title: title,
                             source: entry.source.label, quote: String(quote.prefix(520))))
        }.sorted { $0.0 > $1.0 }.prefix(5).map(\.1)
    }
}
