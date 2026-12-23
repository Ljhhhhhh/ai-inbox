import AppKit

extension Entry {
    /// 能往外分享的类型。
    var isShareable: Bool { kind == .article || kind == .idea }

    /// 文字分享和海报共用的内容。备注、对话和内容判断不带出去。与 Android 的 ShareText.kt 一致。
    var shareParts: ShareParts {
        func clean(_ text: String?) -> String { (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        var body = ""
        if kind == .idea {
            body = clean(bodyText ?? originalText)
            if body.isEmpty { body = clean(serverTranscription?.text) }
        }
        var title = clean(displayTitle)
        var prefix = title
        while prefix.hasSuffix("…") { prefix.removeLast() }
        // 想法的标题常常就是正文开头，不重复。
        if title == "帖文正文" || (!body.isEmpty && body.hasPrefix(prefix)) { title = "" }
        var parts = ShareParts(title: title, body: body, source: sourceUrl)
        if let reading, coverage != "none", extractionState != "failed", !clean(reading.summary).isEmpty {
            parts.summary = clean(reading.summary)
            if coverage == "partial" {
                parts.partialNotice = partialCoverageNotice.trimmingCharacters(in: CharacterSet(charactersIn: "。"))
            }
            parts.points = (reading.keyPoints ?? []).map { clean($0) }.filter { !$0.isEmpty }
        }
        return parts
    }

    /// 分享出去的纯文本：标题、内容提炼、要点和原文链接；想法另带正文。
    func shareText(markdown: Bool = false) -> String {
        let parts = shareParts
        func heading(_ name: String) -> String { markdown ? "## \(name)" : "【\(name)】" }
        var blocks: [String] = []
        if !parts.title.isEmpty { blocks.append(markdown ? "# \(parts.title)" : parts.title) }
        if !parts.body.isEmpty { blocks.append(parts.body) }
        if !parts.summary.isEmpty {
            let partial = parts.partialNotice.isEmpty ? "" : "（\(parts.partialNotice)）\n"
            blocks.append("\(heading("内容提炼"))\n\(partial)\(parts.summary)")
        }
        if !parts.points.isEmpty {
            blocks.append(heading("要点") + "\n" + parts.points.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))
        }
        // 正文里已经写了链接就不再附一遍。
        if let url = parts.source?.absoluteString, !parts.body.contains(url) {
            blocks.append(markdown ? "原文：<\(url)>" : "原文：\(url)")
        }
        return blocks.joined(separator: "\n\n")
    }
}

struct ShareParts {
    var title: String
    var body: String
    var summary = ""
    var partialNotice = ""
    var points: [String] = []
    var source: URL?
}

@MainActor
enum ShareOut {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// 弹窗里的按钮点完弹窗就关了，系统分享菜单改挂在主窗口的指针位置。
    static func present(_ text: String) {
        DispatchQueue.main.async {
            guard let window = NSApp.mainWindow, let view = window.contentView else { return }
            let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            NSSharingServicePicker(items: [text])
                .show(relativeTo: NSRect(origin: point, size: NSSize(width: 1, height: 1)), of: view, preferredEdge: .minY)
        }
    }
}
