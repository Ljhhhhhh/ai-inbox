import AppKit
import UniformTypeIdentifiers

extension Entry {
    /// 现在这条记录的内容：改过或转写整理过的正文，没有时是原话。
    var content: String {
        bodyText.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? originalText
    }

    /// 「复制内容」写进剪贴板的文字。阅读是标题、正文和原文链接，其余是现在的内容和语音补充。
    /// 提炼与要点走「复制为 Markdown」。
    var copyText: String {
        func clean(_ text: String?) -> String { (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func first(_ texts: [String?]) -> String { texts.map(clean).first { !$0.isEmpty } ?? "" }
        var blocks: [String] = []
        if kind == .article {
            let paragraphText = paragraphs.map { clean($0.text) }
                .filter { !$0.isEmpty && $0 != "帖文正文" }.joined(separator: "\n\n")
            let body = first([paragraphText, bodyText, originalText])
            var head = displayTitle
            while head.hasSuffix("…") { head.removeLast() }
            if !body.hasPrefix(head) { blocks.append(displayTitle) }
            blocks.append(body)
            if let url = sourceUrl?.absoluteString, !body.contains(url) { blocks.append(url) }
        } else {
            blocks.append(first([content, serverTranscription?.text, displayTitle]))
            blocks += (supplements ?? []).map { clean($0.text) }
        }
        return blocks.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

enum Clipboard {
    static func openCopiesDirectory(isolatedUnder directory: URL? = nil) -> URL {
        (directory ?? FileManager.default.temporaryDirectory).appendingPathComponent("shiye-open", isDirectory: true)
    }

    /// 本机附件以编号命名，打开或复制出去前换回原文件名。按编号分目录，同名附件互不覆盖。
    static func namedCopy(of source: URL, for attachment: Attachment, isolatedUnder directory: URL? = nil) throws -> URL {
        var name = attachment.filename.replacingOccurrences(of: "/", with: "_")
        if ["", ".", ".."].contains(name) { name = "附件" }
        let folder = openCopiesDirectory(isolatedUnder: directory)
            .appendingPathComponent(attachment.id.uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    static func write(_ text: String, to board: NSPasteboard) {
        board.clearContents()
        board.setString(text, forType: .string)
    }

    /// 文件地址供访达和聊天软件粘贴成文件；图片另带图像数据，供文稿和修图软件直接贴图。
    static func write(_ attachment: Attachment, from source: URL, to board: NSPasteboard = .general,
                      isolatedUnder directory: URL? = nil) throws {
        let file = try namedCopy(of: source, for: attachment, isolatedUnder: directory)
        let item = NSPasteboardItem()
        item.setString(file.absoluteString, forType: .fileURL)
        if attachment.kind == "image" {
            let data = try Data(contentsOf: file)
            if let type = UTType(mimeType: attachment.mimeType) {
                item.setData(data, forType: NSPasteboard.PasteboardType(type.identifier))
            }
            if let tiff = NSImage(data: data)?.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        }
        board.clearContents()
        guard board.writeObjects([item]) else { throw ClientFailure(message: "无法写入剪贴板。") }
    }

    @MainActor static var latestRequest = 0
}

extension Store {
    /// 没打开过的阅读记录，正文还在服务端，先取回再复制；取不到就如实说明。
    func copyContent(_ entry: Entry, to board: NSPasteboard = .general) {
        Clipboard.latestRequest += 1
        let missingBody = entry.kind == .article && entry.snapshotId != nil
            && entry.paragraphs.isEmpty && (entry.bodyText ?? "").isEmpty
        guard missingBody else {
            Clipboard.write(entry.copyText, to: board)
            notice = "已复制内容"
            return
        }
        let request = Clipboard.latestRequest
        let before = board.changeCount
        notice = "正在取得正文…"
        Task {
            await loadDetails(entry.id)
            guard request == Clipboard.latestRequest else { return }
            guard board.changeCount == before else {
                notice = "剪贴板已有新内容，没有覆盖。需要这条内容请再复制一次。"
                return
            }
            let latest = entries.first { $0.id == entry.id } ?? entry
            Clipboard.write(latest.copyText, to: board)
            notice = latest.paragraphs.isEmpty && (latest.bodyText ?? "").isEmpty
                ? "正文没有取到，只复制了标题和链接。" : "已复制内容"
        }
    }

    /// 本机没有原件时先下载。等待期间用户又复制了别的，就不覆盖。
    @discardableResult
    func copyAttachment(_ attachment: Attachment, to board: NSPasteboard = .general) async -> Bool {
        Clipboard.latestRequest += 1
        let request = Clipboard.latestRequest
        let before = board.changeCount
        let noun = attachment.kind == "image" ? "图片" : "文件"
        if !FileManager.default.fileExists(atPath: attachmentURL(attachment.id).path) { notice = "正在下载\(noun)…" }
        do {
            let source = try await downloadAttachment(attachment)
            guard request == Clipboard.latestRequest else { return false }
            guard board.changeCount == before else {
                notice = "剪贴板已有新内容，没有覆盖。需要这个\(noun)请再复制一次。"
                return false
            }
            try Clipboard.write(attachment, from: source, to: board, isolatedUnder: isolated ? directory : nil)
            notice = "已复制\(noun)"
            return true
        } catch {
            guard request == Clipboard.latestRequest else { return false }
            notice = "复制\(noun)失败：\(error.localizedDescription)"
            return false
        }
    }
}
