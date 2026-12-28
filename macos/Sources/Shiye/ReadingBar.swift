import SwiftUI

/// 右侧纸面顶上的一行：返回、分段切换、查看原文、书签、分享、更多。
struct ReadingBar: View {
    @ObservedObject var store: Store
    let entry: Entry
    let onDelete: () -> Void

    /// 纸面窄于此值时「查看原文」只留图标。
    static let compactWidth: CGFloat = 700

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < Self.compactWidth
            ZStack {
                HStack(spacing: 4) {
                    if let context = store.returnContext {
                        ActionButton(title: context.label, icon: .left, face: .quiet, height: .small) {
                            store.returnContext = nil
                            switch context {
                            case .seek: store.navigate(.search)
                            case .review: store.navigate(.review)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    RecordActions(store: store, entry: entry, compact: compact, onDelete: onDelete)
                }
                .padding(.leading, 18).padding(.trailing, 14)
                segments
            }
            .frame(width: geometry.size.width, height: HeaderMetrics.height)
        }
        .frame(height: HeaderMetrics.height)
        .background(HeaderDragRegion())
    }

    private var segments: some View {
        var options: [(value: Store.DetailTab, title: String)] =
            [(.reading, entry.kind == .article ? "提炼" : "记录"), (.discussion, "对话")]
        if entry.kind == .article, entry.snapshotId != nil || !entry.paragraphs.isEmpty || store.tab == .snapshot {
            options.append((.snapshot, "原文"))
        }
        return Segmented(options: options, selection: Binding(
            get: { entry.kind != .article && store.tab == .snapshot ? .reading : store.tab },
            set: { store.anchor = nil; store.tab = $0 }))
    }

}

/// 查看原文、书签、分享、更多。阅读页在纸面顶上，打开的待办写在海面上。
struct RecordActions: View {
    @ObservedObject var store: Store
    let entry: Entry
    let compact: Bool
    var sky = false
    let onDelete: () -> Void

    var body: some View {
        if let url = entry.sourceUrl, ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
            if compact {
                IconButton(icon: .ext, help: "查看原文", sky: sky) { NSWorkspace.shared.open(url) }
            } else {
                ActionButton(title: "查看原文", icon: .ext, face: .quiet, height: .small) { NSWorkspace.shared.open(url) }
                    .fixedSize()
                    .help(url.absoluteString)
            }
        }
        IconButton(icon: entry.bookmarked == true ? .markFilled : .mark,
                   help: entry.bookmarked == true ? "取消书签" : "添加书签", sky: sky) {
            store.toggleBookmark(entry)
            Task { await store.sync() }
        }
        if entry.isShareable {
            IconButton(icon: .share, help: "分享海报", sky: sky) { SharePoster.preview(entry) }
        }
        RecordMenu(store: store, entry: entry, sky: sky, onDelete: onDelete)
    }
}

private struct RecordMenu: View {
    @ObservedObject var store: Store
    let entry: Entry
    var sky = false
    let onDelete: () -> Void
    @State private var open = false
    @State private var choosingKind = false

    var body: some View {
        IconButton(icon: .more, help: "更多", on: open, sky: sky) {
            choosingKind = false
            open.toggle()
        }
        .popover(isPresented: $open, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                if choosingKind { kinds } else { main }
            }
            .padding(6)
            .frame(width: 216)
            .background(Palette.raised)
        }
    }

    private func row(_ icon: Icon, _ title: String, key: String? = nil, danger: Bool = false, action: @escaping () -> Void) -> some View {
        MenuRow(icon: icon, title: title, key: key, danger: danger) {
            open = false
            action()
        }
    }

    @ViewBuilder private var main: some View {
        row(.copy, "复制内容", key: "⇧⌘C") { store.copyContent(entry) }
        if entry.isShareable {
            row(.file, "复制为 Markdown") { ShareOut.copy(entry.shareText(markdown: true)) }
            row(.share, "分享海报…") { SharePoster.preview(entry) }
            row(.send, "分享文字…") { ShareOut.present(entry.shareText()) }
        }
        MenuSeparator()
        if entry.canToggleRead {
            row(.eye, entry.read == false ? "标为已读" : "标为未读", key: "⇧⌘U") {
                store.setRead(entry, entry.read == false)
                Task { await store.sync() }
            }
        }
        MenuRow(icon: .merge, title: "调整类型", key: "›") { choosingKind = true }
        row(.archive, entry.archived ? "移回收件箱" : "归档", key: "⌘E") {
            store.archive(entry)
            Task { await store.sync() }
        }
        MenuSeparator()
        row(.trash, "删除…", danger: true) { onDelete() }
    }

    @ViewBuilder private var kinds: some View {
        MenuRow(icon: .left, title: "调整类型") { choosingKind = false }
        MenuSeparator()
        ForEach(Kind.allCases, id: \.self) { kind in
            row(kind.glyph.icon, kind.label, key: kind == entry.kind ? "✓" : nil) {
                store.correctKind(entry, kind)
                Task { await store.sync() }
            }
            .disabled(kind == entry.kind)
            .accessibilityAddTraits(kind == entry.kind ? .isSelected : [])
        }
    }
}
