import Foundation

// 分享这一页。照安卓 ReadShare.kt：海报预览、导出图和发文字只读这一份过滤结果，
// 备注、对话、内容判断和原始录音永远不在里面。

enum ShareField: CaseIterable, Sendable {
    case title, body, summary, points, source

    var label: String {
        switch self {
        case .title: "标题"
        case .body: "记录文字"
        case .summary: "提炼"
        case .points: "要点"
        case .source: "原文出处"
        }
    }
}

struct ShareContent: Equatable, Sendable {
    var article = false
    var title = ""
    var body = ""
    var summary = ""
    var partialNotice = ""
    var points: [String] = []
    var source = ""
    /// 正文或标题里混着备注时，省去了什么。
    var omitted = ""

    var fields: [ShareField] {
        ShareField.allCases.filter { field in
            switch field {
            case .title: !title.isEmpty
            case .body: !body.isEmpty
            case .summary: !summary.isEmpty
            case .points: !points.isEmpty
            case .source: !source.isEmpty
            }
        }
    }

    /// 有要点时默认不再铺提炼，其余全选。
    var defaultFields: Set<ShareField> {
        Set(fields.filter { !($0 == .summary && !points.isEmpty) })
    }

    func selected(_ chosen: Set<ShareField>) -> ShareContent {
        var part = self
        if !chosen.contains(.title) { part.title = "" }
        if !chosen.contains(.body) { part.body = "" }
        if !chosen.contains(.summary) { part.summary = "" }
        if !chosen.contains(.points) { part.points = [] }
        if !chosen.contains(.source) { part.source = "" }
        if part.summary.isEmpty && part.points.isEmpty { part.partialNotice = "" }
        return part
    }

    /// 文章标题补书名号。
    var posterTitle: String {
        article && !title.isEmpty && !title.hasPrefix("《") ? "《\(title)》" : title
    }

    var plainText: String {
        var parts: [String] = []
        if !title.isEmpty { parts.append(title) }
        if !body.isEmpty { parts.append(body) }
        if !summary.isEmpty {
            let head = partialNotice.isEmpty ? "" : "（\(partialNotice)）\n"
            parts.append("【内容提炼】\n\(head)\(summary)")
        }
        if !points.isEmpty {
            let head = summary.isEmpty && !partialNotice.isEmpty ? "（\(partialNotice)）\n" : ""
            parts.append("【要点】\n\(head)" + points.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))
        }
        if !source.isEmpty && !body.contains(source) { parts.append("原文：\(source)") }
        return parts.joined(separator: "\n\n")
    }
}

enum ShareResult: Equatable {
    case ready(ShareContent)
    case unavailable(String)
}

extension ShareContent {
    private static let autoTitles: Set<String> = ["帖文正文", "语音记录", "图片记录", "随手记", "分享的链接"]

    static func make(_ detail: RecordDetail) -> ShareResult {
        let item = detail.item
        let article = item.kind == .article
        let notes = unique(([item.shareNote ?? ""] + detail.captureNotes).map(trimmed).filter { !$0.isEmpty })
        let text = trimmed(item.text)
        let captured = [detail.originalText ?? "", item.transcript?.text ?? ""]
        let cleared = text.isEmpty && captured.contains { !trimmed($0).isEmpty }
        var omitted: [String] = []

        // 原始输入里去掉备注后剩下的，才能确定是分享来的公开内容。
        let publicPart = notes.reduce(detail.originalText ?? "") { $0.replacingOccurrences(of: $1, with: "") }

        let rawTitle = trimmed(item.title ?? "")
        let titleMixed = contains(rawTitle, notes) || cutFromNote(rawTitle, notes, publicPart)
        var title = titleMixed || autoTitles.contains(rawTitle) ? "" : rawTitle
        if cleared && !title.isEmpty && captured.contains(where: { repeatsStart(title, trimmed($0)) }) { title = "" }
        if titleMixed { omitted.append("标题含备注内容，已默认省去") }

        // 只在备注里写过的链接也是备注。
        var source = detail.source?.url?.absoluteString ?? ""
        if !source.isEmpty, notes.contains(where: { $0.contains(source) }), !publicPart.contains(source) { source = "" }

        var body = ""
        var mixedBody = false
        if !article {
            (body, mixedBody) = publicBody(text, notes)
            if mixedBody {
                omitted.append(body.isEmpty ? "原记录正文与备注混在一起，无法可靠分开，已默认省去正文"
                               : "原记录正文尾部混有备注，已省去备注部分，发前请核对")
            }
        }

        // 只有对得上当前原文的提炼才带出；提炼时模型读过收录附言，原样带出附言的句子不进分享。
        var summary = "", partialNotice = ""
        var points: [String] = []
        if let analysis = detail.analysis, detail.processing == nil, !detail.analysisStale,
           detail.extraction?.state != "failed", analysis.coverage != "none",
           !(cleared && !article), !trimmed(analysis.summary).isEmpty {
            summary = trimmed(analysis.summary)
            let all = analysis.keyPoints.map(trimmed).filter { !$0.isEmpty }
            points = all.filter { !contains($0, notes) }
            var dropped = points.count != all.count
            if contains(summary, notes) {
                summary = ""
                dropped = true
            }
            if dropped { omitted.append("提炼里带有备注原话，已省去那几句") }
            let reading = Reading(detail: detail, paired: true)
            if reading.partial { partialNotice = String(reading.partialNotice.reversed().drop { $0 == "。" }.reversed()) }
        }

        // 标题就是正文开头时只留一份。
        if !body.isEmpty && !title.isEmpty && repeatsStart(title, body) { title = "" }

        let content = ShareContent(article: article, title: title, body: body, summary: summary,
                                   partialNotice: partialNotice, points: points, source: source,
                                   omitted: unique(omitted).joined(separator: "；"))
        if !content.fields.isEmpty { return .ready(content) }

        let reason: String
        if mixedBody || titleMixed {
            reason = "原记录正文或标题与备注混在一起，无法可靠分开，没有可安全分享的内容。"
        } else if cleared {
            reason = "你已经清空了这条记录的正文，没有可分享的内容。"
        } else if item.attachments.contains(where: { $0.mimeType.hasPrefix("audio/") }) {
            reason = "这条语音还没有可分享的文字，原始录音不会自动带出。"
        } else if !item.attachments.isEmpty {
            reason = "这条记录目前只有附件或备注，没有可安全分享的文字。"
        } else if !notes.isEmpty {
            reason = "这条记录只有私人备注，不会带出去。"
        } else {
            reason = "这一页目前没有可分享的内容。"
        }
        return .unavailable(reason)
    }

    /// 旧版把备注拼在正文尾部。能分开就去掉尾部备注；分不开就整段不带。
    private static func publicBody(_ text: String, _ notes: [String]) -> (String, mixed: Bool) {
        if text.isEmpty || notes.isEmpty { return (text, false) }
        var current = text
        var stripped = false
        var changed = true
        while changed && !current.isEmpty {
            changed = false
            for note in notes {
                if current == note { return ("", true) }
                if current.hasSuffix("\n" + note) {
                    current = trimmed(String(current.dropLast(note.count + 1)))
                    stripped = true
                    changed = true
                }
            }
        }
        let noteLines = Set(notes.flatMap { $0.components(separatedBy: "\n") }.map(trimmed).filter { $0.count >= 4 })
        if contains(current, notes) || current.components(separatedBy: "\n").contains(where: { noteLines.contains(trimmed($0)) }) {
            return ("", true)
        }
        return (current, stripped)
    }

    /// 旧分享页会从备注里截出标题：某一行开头，或「提醒我」后面那半句。
    private static func cutFromNote(_ title: String, _ notes: [String], _ publicPart: String) -> Bool {
        let stem = trimmed(String(title.reversed().drop { $0 == "…" }.reversed()))
        guard stem.count >= 2, !publicPart.contains(stem) else { return false }
        return notes.contains { note in
            note.components(separatedBy: "\n").contains { line in
                let after = line.range(of: "提醒我").map { String(line[$0.upperBound...]) } ?? line
                return trimmed(line).hasPrefix(stem) || trimmed(after).hasPrefix(stem)
            }
        }
    }

    private static func contains(_ text: String, _ notes: [String]) -> Bool {
        guard !text.isEmpty else { return false }
        let lines = text.components(separatedBy: "\n").map(trimmed)
        return notes.contains { note in
            text == note || text.hasSuffix("\n" + note) || lines.contains(note) || (note.count >= 4 && text.contains(note))
        }
    }

    private static func repeatsStart(_ title: String, _ body: String) -> Bool {
        let stem = String(title.reversed().drop { $0 == "…" }.reversed())
        return !stem.isEmpty && body.hasPrefix(trimmed(stem))
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
}

enum PosterStyle: String, CaseIterable, Sendable {
    case sea, night, plain

    var label: String {
        switch self {
        case .sea: "海面"
        case .night: "夜航"
        case .plain: "素纸"
        }
    }

    /// 上次选的样式记在本机偏好里。
    static let key = "share.style"
}

/// 存进相册的结果，和接着该做什么。
enum PosterSave: Equatable, Sendable {
    case saved, denied
    /// 应用还没有写相册的用途说明，系统不许直接存。
    case unsupported
    case failed

    var message: String {
        switch self {
        case .saved: "已存到相册"
        case .denied: "没有写入相册的权限，改用系统分享。"
        case .unsupported: "这个版本还不能直接存相册，改用系统分享。"
        case .failed: "没能存到相册，请再试一次。"
        }
    }

    var sharesInstead: Bool { self == .denied || self == .unsupported }
}
