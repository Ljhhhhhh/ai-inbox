import AppKit
import SwiftUI

// MARK: - 分组标题

struct ListSectionHeader: View {
    let section: ListSection
    let expanded: Bool
    let toggle: () -> Void

    private var needsAction: Bool {
        switch section.style {
        case .attention, .todo(.overdue), .todo(.proposed): true
        default: false
        }
    }

    var body: some View {
        if case .todo(let group) = section.style, group.collapsible {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Text("\(section.title) \(section.total)")
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                    Spacer()
                }
                .font(Palette.sans(11.5).weight(.medium))
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointer()
            .accessibilityValue(expanded ? "已展开" : "已收起")
        } else {
            HStack(spacing: 6) {
                if needsAction { Circle().fill(Palette.orange).frame(width: 6, height: 6) }
                Text(section.title)
                Spacer()
            }
            .font(Palette.sans(11.5).weight(.semibold))
            .foregroundStyle(needsAction ? Palette.badgeOrange : Palette.muted)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
        }
    }
}

// MARK: - 列表行

struct EntryRow: View {
    @ObservedObject var store: Store
    let entry: Entry
    let isSelected: Bool
    let showsTime: Bool
    let delete: () -> Void

    private var syncFailed: Bool { store.library.failedIntents.contains { $0.entryId == entry.id } }

    /// 已到期和待确认的待办，图标换成橙色。
    private var waiting: Bool {
        guard entry.kind == .task else { return false }
        let group = TodoGroup.of(entry, now: Date())
        return group == .overdue || group == .proposed
    }

    private func color(_ tone: RowMeta.Tone) -> Color {
        switch tone {
        case .muted: Palette.muted
        case .green: Palette.green
        case .rust: Palette.rust
        // 选中底上橙色小字对比度不够，改用锈红。
        case .orange: isSelected ? Palette.rust : Palette.badgeOrange
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Button { store.select(entry.id) } label: { content }
                .buttonStyle(.plain)
                .pointer()
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .contextMenu { menu }
            if !isSelected {
                Rectangle()
                    .fill(Palette.line.opacity(0.6))
                    .frame(height: 1)
                    .padding(.horizontal, 10)
            }
        }
    }

    private var content: some View {
        let meta = RowMeta.make(entry, connected: store.connected, syncFailed: syncFailed, now: Date(),
                                inCategory: store.categoryScope != nil)
        return HStack(alignment: .top, spacing: 10) {
            tile
                .accessibilityElement()
                .accessibilityLabel(entry.kind.label)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 6) {
                    if entry.isUnread {
                        Circle().fill(Palette.green)
                            .frame(width: 7, height: 7)
                            .padding(.top, 6)
                            .accessibilityElement()
                            .accessibilityLabel("未读")
                    }
                    Text(entry.displayTitle)
                        .font(Palette.sans(13.5).weight(entry.kind == .article && entry.read != false ? .regular : .semibold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    if entry.bookmarked == true {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(Palette.green)
                            .padding(.top, 4)
                            .accessibilityLabel("有书签")
                    }
                    if showsTime {
                        Text(entry.createdAt.formatted(.dateTime.hour().minute()))
                            .font(Palette.sans(11))
                            .foregroundStyle(Palette.muted)
                            .padding(.top, 2)
                    }
                }
                if let preview = entry.listPreview {
                    Text(preview)
                        .font(Palette.sans(12))
                        .lineLimit(1)
                        .foregroundStyle(Palette.muted)
                }
                HStack(spacing: 5) {
                    if entry.voiceProposals?.contains(where: { $0.status == "pending" }) == true {
                        Text("有一处改动待确认")
                            .fontWeight(.medium)
                            .foregroundStyle(isSelected ? Palette.rust : Palette.badgeOrange)
                        Text("·").foregroundStyle(Palette.muted.opacity(0.6))
                    }
                    ForEach(Array(meta.parts.enumerated()), id: \.offset) { index, part in
                        if index > 0 { Text("·").foregroundStyle(Palette.muted.opacity(0.6)) }
                        if meta.failed && part.tone == .rust {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(Palette.rust)
                                .accessibilityLabel("需处理")
                        }
                        Text(part.text)
                            .fontWeight(part.tone == .muted ? .regular : .medium)
                            .foregroundStyle(color(part.tone))
                    }
                }
                .font(Palette.sans(11))
                .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Palette.selected : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private var tile: some View {
        let glyph = entry.source == .voice ? Glyph.voice : entry.glyph
        if waiting {
            KindGlyph(glyph: glyph, color: Palette.orange, size: 17)
                .frame(width: 28, height: 28)
                .background(Palette.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            KindTile(kind: entry.kind, glyph: glyph)
        }
    }

    @ViewBuilder
    private var menu: some View {
        if entry.kind == .task {
            if Store.isClosed(entry) {
                Button("恢复") { act { store.reopen(entry) } }
            } else {
                Button("标为完成") { act { store.setReminder(entry, status: .completed) } }
            }
        }
        Button("复制内容") { store.copyContent(entry) }
        if entry.isShareable {
            Button("分享海报…") { SharePoster.preview(entry) }
            ShareLink("分享文字…", item: entry.shareText())
            Button("复制为 Markdown") { ShareOut.copy(entry.shareText(markdown: true)) }
        }
        Button(entry.archived ? "移回收件箱" : "归档") { act { store.archive(entry) } }
        Button(entry.bookmarked == true ? "取消书签" : "添加书签") { act { store.toggleBookmark(entry) } }
        if entry.canToggleRead {
            Button(entry.read == false ? "标为已读" : "标为未读") { act { store.setRead(entry, entry.read == false) } }
        }
        Menu("调整类型") {
            ForEach(Kind.allCases, id: \.self) { kind in
                Button(kind.label) { act { store.correctKind(entry, kind, reveal: false) } }
                    .disabled(kind == entry.kind)
            }
        }
        Divider()
        Button("删除…", role: .destructive, action: delete)
    }

    private func act(_ change: () -> Void) {
        change()
        Task { await store.sync() }
    }
}

// MARK: - 打开后标为已读

/// 用户打开的阅读条目，提炼结果显示满 1 秒后标为已读。
struct MarkReadAfterDisplay: ViewModifier {
    @ObservedObject var store: Store
    let id: UUID
    @Environment(\.controlActiveState) private var windowState

    func body(content: Content) -> some View {
        // 窗口在后台时没有人在看
        let waiting = windowState != .inactive && store.awaitsRead(id)
        content.task(id: waiting) {
            guard waiting else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, store.awaitsRead(id), let entry = store.current else { return }
            store.setRead(entry, true)
            await store.sync()
        }
    }
}

// MARK: - 上下键切换条目

/// 焦点不在输入框、主窗口上没有弹层时，上下键切换列表选中项。
struct ListArrowKeys: NSViewRepresentable {
    let move: (Int) -> Bool

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.move = move
        return view
    }

    func updateNSView(_ nsView: KeyView, context: Context) { nsView.move = move }

    static func dismantleNSView(_ nsView: KeyView, coordinator: ()) { nsView.stop() }

    static func step(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, editingText: Bool) -> Int? {
        guard !editingText, modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return nil }
        return keyCode == 125 ? 1 : keyCode == 126 ? -1 : nil
    }

    final class KeyView: NSView {
        var move: ((Int) -> Bool)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                // 弹出框和确认对话框有自己的窗口，不在这里处理
                guard let self, let window, event.window === window, window.attachedSheet == nil,
                      let step = ListArrowKeys.step(keyCode: event.keyCode, modifiers: event.modifierFlags,
                                                    editingText: (window.firstResponder as? NSText)?.isEditable == true),
                      move?(step) == true else { return event }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

// MARK: - 归档后的撤销提示

struct ArchivedToast: View {
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("已归档")
                .font(Palette.sans(12.5))
                .foregroundStyle(Palette.ink)
            Text("·").foregroundStyle(Palette.muted)
            Button(action: undo) {
                Text("撤销")
                    .font(Palette.sans(12.5).weight(.semibold))
                    .foregroundStyle(Palette.green)
                    .padding(.horizontal, 4)
                    .frame(height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(
            Capsule()
                .fill(Palette.elevated)
                .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
        )
        .overlay(Capsule().strokeBorder(Palette.line, lineWidth: 1))
    }
}
