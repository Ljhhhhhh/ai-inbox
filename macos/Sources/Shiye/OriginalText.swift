import SwiftUI

/// 存下来的原文。引用跳进来时定位到对应段落。
extension DetailView {
    @ViewBuilder var snapshot: some View {
        topCards
        if entry.kind != .article { original(showHeading: true, showText: true) }
        else if entry.paragraphs.isEmpty {
            Text(entry.snapshotId != nil ? "此设备尚未缓存原文全文。" : "当前没有已取得的原文快照。")
                .font(.ui(13.5)).foregroundStyle(Palette.sub)
            if entry.snapshotId != nil {
                ActionButton(title: "载入原文快照") { Task { await store.loadDetails(entry.id) } }
            }
            original(showHeading: true, showText: true)
        } else {
            if entry.coverage == "partial" {
                StateCard(icon: .warn, title: "只取到一部分", detail: entry.partialCoverageNotice, tone: .warn) {}
            } else if let note = entry.extractionNote {
                Text(note).font(.ui(12.5)).foregroundStyle(Palette.sub)
            }
            if entry.isTitleDuplicatedInBody {
                masthead
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if entry.sourceUrl != nil {
                        Text("这是存下来的原文，原网页后来可能改过").font(.ui(12)).foregroundStyle(Palette.sub)
                    }
                    title(entry.displayTitle)
                }
            }
            let blocks = buildSnapshotBlocks(entry.paragraphs)
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                    switch block {
                    case .heading(let paragraph, let major):
                        heading(paragraph, major: major, first: index == 0).id(paragraph.id)
                    case .body(let paragraph, let legacySectionTitle):
                        paragraphView(paragraph, first: index == 0, legacySectionTitle: legacySectionTitle).id(paragraph.id)
                    case .imageCard(let group):
                        SnapshotImageCard(group: group, anchor: store.anchor)
                    }
                }
            }
        }
        links
    }

    /// 无独立标题的社媒短帖：用作者行代替重复的大标题。
    private var masthead: some View {
        let rawAuthor = entry.author?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parsed: (name: String, handle: String?) = {
            if let open = rawAuthor.range(of: " (@"), rawAuthor.hasSuffix(")") {
                let name = String(rawAuthor[..<open.lowerBound]).trimmingCharacters(in: .whitespaces)
                let handle = String(rawAuthor[open.lowerBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " ()"))
                return (name.isEmpty ? entry.source.label : name, handle)
            }
            return (rawAuthor.isEmpty ? entry.source.label : rawAuthor, nil)
        }()
        return HStack(spacing: 12) {
            KindTile(kind: entry.kind, glyph: entry.glyph)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(parsed.name).font(.ui(15, .semibold))
                    if let handle = parsed.handle { Text(handle).font(.ui(12.5)).foregroundStyle(Palette.sub) }
                }
                sourceLine
            }
        }
    }

    private enum SnapshotBlock: Identifiable {
        case heading(Paragraph, major: Bool)
        case body(Paragraph, legacySectionTitle: String?)
        case imageCard(SnapshotImageGroup)

        var id: String {
            switch self {
            case .heading(let p, _): "h-\(p.id)"
            case .body(let p, _): "b-\(p.id)"
            case .imageCard(let g): "img-\(g.id)"
            }
        }
    }

    private func isSnapshotHeading(_ paragraph: Paragraph) -> Bool {
        if paragraph.kind == "heading" { return true }
        if paragraph.kind != nil { return false }
        let trimmed = paragraph.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed == paragraph.title.trimmingCharacters(in: .whitespacesAndNewlines) && !trimmed.hasPrefix("第 ")
    }

    private func isMajorSectionHeading(_ text: String) -> Bool {
        ["配图内容", "引用帖文", "字幕内容", "口播转写", "视频简介"].contains { text.hasPrefix($0) }
    }

    private func isImageItemHeading(_ text: String) -> Bool {
        text.range(of: #"^图\s*\d+$"#, options: .regularExpression) != nil
    }

    private func buildSnapshotBlocks(_ paragraphs: [Paragraph]) -> [SnapshotBlock] {
        let hasExplicitHeadings = paragraphs.contains { isSnapshotHeading($0) }
        var result: [SnapshotBlock] = []
        var i = 0
        while i < paragraphs.count {
            let p = paragraphs[i]
            let trimmed = p.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let heading = isSnapshotHeading(p)
            if heading && i == 0 && trimmed == "帖文正文" && store.anchor != p.id {
                i += 1
                continue
            }
            if heading && isImageItemHeading(trimmed) {
                var descriptions: [SnapshotImageGroup.Chunk] = []
                var ocrItems: [SnapshotImageGroup.Chunk] = []
                var j = i + 1
                while j < paragraphs.count {
                    let sub = paragraphs[j]
                    if isSnapshotHeading(sub) { break }
                    let subText = sub.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if subText.hasPrefix("画面描述：") {
                        if let range = subText.range(of: "\n图中文字：") {
                            let d = String(subText[..<range.lowerBound].dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
                            let o = String(subText[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                            if !d.isEmpty { descriptions.append(.init(id: sub.id, text: d)) }
                            if !o.isEmpty { ocrItems.append(.init(id: sub.id, text: o)) }
                        } else {
                            let d = String(subText.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
                            if !d.isEmpty { descriptions.append(.init(id: sub.id, text: d)) }
                        }
                    } else if subText.hasPrefix("图中文字：") {
                        let o = String(subText.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !o.isEmpty { ocrItems.append(.init(id: sub.id, text: o)) }
                    } else if !subText.isEmpty {
                        ocrItems.append(.init(id: sub.id, text: subText))
                    }
                    j += 1
                }
                result.append(.imageCard(SnapshotImageGroup(
                    id: p.id,
                    label: trimmed,
                    descriptions: descriptions,
                    ocrChunks: ocrItems
                )))
                i = j
                continue
            }
            if heading {
                result.append(.heading(p, major: isMajorSectionHeading(trimmed)))
            } else {
                let prevTitle = i > 0 ? paragraphs[i - 1].title : nil
                let legacyTitle = (!hasExplicitHeadings && !p.title.hasPrefix("第 ") && p.title != prevTitle && p.title != "帖文正文") ? p.title : nil
                result.append(.body(p, legacySectionTitle: legacyTitle))
            }
            i += 1
        }
        return result
    }

    private func heading(_ paragraph: Paragraph, major: Bool, first: Bool) -> some View {
        Text(paragraph.text.trimmingCharacters(in: .whitespacesAndNewlines))
            .font(.ui(major ? 18 : 15.5, .semibold))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .anchorHighlight(store.anchor == paragraph.id)
            .padding(.top, first ? 0 : major ? 12 : 6)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func paragraphView(_ paragraph: Paragraph, first: Bool, legacySectionTitle: String?) -> some View {
        let highlighted = store.anchor == paragraph.id
        if paragraph.kind == "code" {
            Text(paragraph.text)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(Palette.body)
                .lineSpacing(6)
                .textSelection(.enabled)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(highlighted ? Palette.noteTile : Palette.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else if paragraph.kind == "quote" {
            Text(paragraph.text)
                .readingText()
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.vertical, 16)
                .background(highlighted ? Palette.noteTile : Palette.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if let legacySectionTitle {
                    Text(legacySectionTitle).font(.ui(15.5, .semibold)).padding(.top, first ? 0 : 6)
                }
                SnapshotRichParagraph(text: paragraph.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .anchorHighlight(highlighted)
            }
        }
    }
}

private struct SnapshotImageGroup: Identifiable {
    struct Chunk: Identifiable {
        let id: String
        let text: String
    }

    let id: String
    let label: String
    let descriptions: [Chunk]
    let ocrChunks: [Chunk]

    var totalOcrChars: Int { ocrChunks.reduce(0) { $0 + $1.text.count } }
    var shouldCollapseByDefault: Bool { totalOcrChars > 160 || ocrChunks.count > 2 }

    func ocrContainsAnchor(_ anchor: String?) -> Bool {
        guard let anchor else { return false }
        return ocrChunks.contains { $0.id == anchor }
    }
}

private struct SnapshotImageCard: View {
    let group: SnapshotImageGroup
    let anchor: String?
    @State private var expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(group: SnapshotImageGroup, anchor: String?) {
        self.group = group
        self.anchor = anchor
        _expanded = State(initialValue: !group.shouldCollapseByDefault || group.ocrContainsAnchor(anchor))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                LineIcon(.img, size: 16).foregroundStyle(Palette.teal)
                Text(group.label).font(.ui(13, .semibold))
                Spacer(minLength: 4)
                if !group.ocrChunks.isEmpty {
                    Text("图内文字约 \(group.totalOcrChars) 字").font(.ui(12)).foregroundStyle(Palette.sub)
                }
            }
            .anchorHighlight(anchor == group.id)
            .id(group.id)
            ForEach(group.descriptions) { chunk in
                let sharedWithOCR = group.ocrContainsAnchor(chunk.id)
                Text(chunk.text).readingText().textSelection(.enabled)
                    .anchorHighlight(!sharedWithOCR && anchor == chunk.id)
                    .id(sharedWithOCR ? "description-\(chunk.id)" : chunk.id)
            }
            if !group.ocrChunks.isEmpty {
                if group.shouldCollapseByDefault {
                    ActionButton(title: expanded ? "收起图中文字" : "展开图中文字（\(group.ocrChunks.count) 段）",
                                 icon: expanded ? .up : .down, face: .plain, height: .small) {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { expanded.toggle() }
                    }
                    .padding(.leading, -11)
                } else {
                    Text("图中文字").font(.ui(12, .semibold)).foregroundStyle(Palette.sub)
                }
                if expanded {
                    ForEach(Array(group.ocrChunks.enumerated()), id: \.offset) { _, chunk in
                        Text(chunk.text)
                            .font(.ui(13.5)).lineSpacing(6).foregroundStyle(Palette.body)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .anchorHighlight(anchor == chunk.id)
                            .id(chunk.id)
                    }
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onChange(of: anchor) { _, newAnchor in
            if group.ocrContainsAnchor(newAnchor) && !expanded { expanded = true }
        }
    }
}

private struct SnapshotRichParagraph: View {
    let text: String

    private struct LineItem: Identifiable {
        let id: Int
        let isBullet: Bool
        let content: String
    }

    private var lines: [LineItem] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .enumerated()
            .map { idx, line in
                for prefix in ["· ", "• ", "- ", "* "] {
                    if line.hasPrefix(prefix) {
                        return LineItem(
                            id: idx,
                            isBullet: true,
                            content: String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                        )
                    }
                }
                return LineItem(id: idx, isBullet: false, content: line)
            }
    }

    var body: some View {
        let items = lines
        if items.count <= 1 && items.first?.isBullet != true {
            styled(items.first?.content ?? text)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items) { item in
                    if item.isBullet {
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            Text("•").font(.ui(15.5, .semibold)).foregroundStyle(Palette.teal)
                                .frame(width: 10)
                            styled(item.content)
                        }
                        .padding(.leading, 6)
                    } else {
                        styled(item.content)
                    }
                }
            }
        }
    }

    /// 「标签：内容」的短引导词加粗。
    private func styled(_ raw: String) -> some View {
        var value = AttributedString(raw)
        if let colon = raw.range(of: "：") {
            let lead = String(raw[..<colon.lowerBound])
            let tail = String(raw[colon.upperBound...])
            let cleanLead = lead.replacingOccurrences(of: #"^\d+[\.、]\s*"#, with: "", options: .regularExpression)
            if (2...12).contains(cleanLead.count), !lead.contains("，"), !lead.contains("。"),
               !tail.trimmingCharacters(in: .whitespaces).isEmpty,
               let range = value.range(of: lead + "：") {
                value[range].font = .ui(15.5, .semibold)
                value[range].foregroundColor = Palette.ink
            }
        }
        return Text(value).readingText().textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}
