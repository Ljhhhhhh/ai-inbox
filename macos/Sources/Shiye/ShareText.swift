import AppKit

extension Entry {
    /// 能往外分享的类型。
    var isShareable: Bool { kind == .article || kind == .idea }

    /// 文字分享和海报共用的内容。备注、对话和内容判断不带出去。
    var shareParts: ShareParts {
        func clean(_ text: String?) -> String {
            ShareSource.cleanLinks(in: text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var body = ""
        if kind == .idea {
            body = clean(bodyText ?? originalText)
            if body.isEmpty { body = clean(serverTranscription?.text) }
        }
        let savedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var title = clean(displayTitle)
        if savedTitle.isEmpty || savedTitle == "帖文正文",
           let firstBody = paragraphs.first(where: {
               $0.kind != "heading" && $0.text.trimmingCharacters(in: .whitespacesAndNewlines) != "帖文正文"
           }) {
            // 先清理整行再截短，避免把链接截在参数中间。
            let line = firstBody.text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first ?? ""
            let safe = clean(line)
            if safe != line { title = safe.count > 60 ? String(safe.prefix(59)) + "…" : safe }
        }
        var prefix = title
        while prefix.hasSuffix("…") { prefix.removeLast() }
        // 想法的标题常常就是正文开头，不重复。
        if title == "帖文正文" || (!body.isEmpty && body.hasPrefix(prefix)) { title = "" }
        let source = sourceUrl.flatMap(ShareSource.publicURL)
        if title == source?.absoluteString { title = "" }
        var parts = ShareParts(title: title, body: body, source: source, sourceAdjusted: source != sourceUrl)
        if let reading, coverage != "none", extractionState != "failed" {
            let summary = clean(reading.summary)
            guard !summary.isEmpty else { return parts }
            parts.summary = summary
            if coverage == "partial" {
                parts.partialNotice = clean(partialCoverageNotice).trimmingCharacters(in: CharacterSet(charactersIn: "。"))
            }
            parts.points = (reading.keyPoints ?? []).map { clean($0) }.filter { !$0.isEmpty }
        }
        return parts
    }

    /// 分享出去的纯文本：标题、内容提炼、要点和原文链接；想法另带正文。
    func shareText(markdown: Bool = false) -> String { shareParts.text(markdown: markdown) }
}

/// 分享时只带公开的网页定位信息。原记录和应用内的「查看原文」仍用原地址。
enum ShareSource {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func publicURL(_ url: URL) -> URL? {
        guard PosterLink.isPublic(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        // 仅保留已知站点的公开文章或视频编号；任意参数名和值都可能带访问凭据。
        let allowed: [String]
        switch parts.host?.lowercased() {
        case "mp.weixin.qq.com" where parts.path == "/s": allowed = ["__biz", "mid", "idx", "sn"]
        case "www.youtube.com", "youtube.com", "m.youtube.com": allowed = parts.path == "/watch" ? ["v"] : []
        default: allowed = []
        }
        let identifiers = (parts.queryItems ?? []).filter {
            allowed.contains($0.name) && $0.value?.range(of: #"^[A-Za-z0-9_+=-]{1,64}$"#,
                                                       options: .regularExpression) != nil
        }
        parts.queryItems = identifiers.isEmpty ? nil : identifiers
        parts.fragment = nil
        return parts.url
    }

    static func cleanLinks(in text: String) -> String {
        let result = NSMutableString(string: text)
        let matches = detector?.matches(in: text, range: NSRange(location: 0, length: result.length)) ?? []
        for match in matches.reversed() {
            guard let url = match.url, let range = Range(match.range, in: text),
                  text[range].lowercased().hasPrefix("http://") || text[range].lowercased().hasPrefix("https://") else { continue }
            let safe = publicURL(url)
            if safe == url { continue }
            result.replaceCharacters(in: match.range, with: safe?.absoluteString ?? "〔私有链接已省略〕")
        }
        return result as String
    }
}

struct ShareParts {
    var title: String
    var body: String
    var summary = ""
    var partialNotice = ""
    var points: [String] = []
    var source: URL?
    var sourceAdjusted = false

    func text(markdown: Bool = false) -> String {
        func heading(_ name: String) -> String { markdown ? "## \(name)" : "【\(name)】" }
        var blocks: [String] = []
        if !title.isEmpty { blocks.append(markdown ? "# \(title)" : title) }
        if !body.isEmpty { blocks.append(body) }
        if !summary.isEmpty {
            let partial = partialNotice.isEmpty ? "" : "（\(partialNotice)）\n"
            blocks.append("\(heading("内容提炼"))\n\(partial)\(summary)")
        }
        if !points.isEmpty {
            let partial = summary.isEmpty && !partialNotice.isEmpty ? "（\(partialNotice)）\n" : ""
            blocks.append(heading("要点") + "\n" + partial
                          + points.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))
        }
        // 正文里已经写了链接就不再附一遍。
        if let url = source?.absoluteString, !body.contains(url) {
            blocks.append(markdown ? "原文：<\(url)>" : "原文：\(url)")
        }
        return blocks.joined(separator: "\n\n")
    }

    /// 只留下图上要放的几项。标题和想法正文总在。
    func keeping(summary keepSummary: Bool, points keepPoints: Bool, source keepSource: Bool) -> ShareParts {
        var parts = self
        if !keepSummary { parts.summary = "" }
        if !keepPoints { parts.points = [] }
        if !keepSummary && !keepPoints { parts.partialNotice = "" }
        if !keepSource { parts.source = nil }
        return parts
    }
}

@MainActor
enum ShareOut {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// 系统分享菜单挂在指针位置。弹窗里的按钮点完弹窗就关了，所以默认挂在主窗口。
    static func present(_ text: String, in target: NSWindow? = nil) {
        DispatchQueue.main.async {
            guard let window = target ?? NSApp.mainWindow, let view = window.contentView else { return }
            let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            NSSharingServicePicker(items: [text])
                .show(relativeTo: NSRect(origin: point, size: NSSize(width: 1, height: 1)), of: view, preferredEdge: .minY)
        }
    }
}
