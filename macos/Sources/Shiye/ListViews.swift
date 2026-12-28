import AppKit
import SwiftUI

/// 记录行出现于原生列表时，给这一轮收下反馈提供圆点的落点。
struct CaptureLandingProbe: View {
    let flightID: UUID
    let land: (CGPoint) -> Void

    var body: some View {
        GeometryReader { proxy in
            Color.clear.task(id: flightID) {
                guard !Task.isCancelled else { return }
                let frame = proxy.frame(in: .named(MainView.space))
                land(CGPoint(x: frame.minX + 30, y: frame.minY + 28))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 分组标题

struct ListSectionHeader: View {
    let section: ListSection
    let expanded: Bool
    let toggle: () -> Void

    private var needsAction: Bool {
        switch section.style {
        case .todo(.overdue), .todo(.proposed): true
        default: false
        }
    }

    var body: some View {
        if case .todo(let group) = section.style, group.collapsible {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Text("\(section.title) \(section.total)")
                    LineIcon(.right, size: 11, weight: 2).rotationEffect(.degrees(expanded ? 90 : 0))
                    Spacer()
                }
                .font(.ui(12, .medium))
                .foregroundStyle(Palette.sub)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointer()
            .accessibilityValue(expanded ? "已展开" : "已收起")
        } else {
            HStack(spacing: 6) {
                if needsAction { Circle().fill(Palette.dueInk).frame(width: 6, height: 6) }
                // 到期和待确认要看得出有几条
                Text(needsAction ? "\(section.title) \(section.total)" : section.title)
                Spacer()
            }
            .font(.ui(12, .semibold))
            .foregroundStyle(needsAction ? Palette.rust : Palette.sub)
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 4)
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
    /// 「选别的时间…」
    let pickTime: () -> Void
    /// 图标底板上撤销刚做完的那条。
    let undone: () -> Void
    @State private var hovering = false

    private var syncFailed: Bool { store.library.failedIntents.contains { $0.entryId == entry.id } }

    private var closed: Bool { entry.kind == .task && Store.isClosed(entry) }

    private var group: TodoGroup? { entry.kind == .task ? TodoGroup.of(entry, now: Date()) : nil }

    /// 链接刚收下，标题还没取回来。
    private var fetchingTitle: Bool {
        entry.kind == .article && store.connected && !syncFailed && entry.processingPending
            && !entry.hasProcessingFailure && entry.displayTitle.lowercased().hasPrefix("http")
    }

    private var changeWaiting: Bool { entry.voiceProposals?.contains { $0.status == "pending" } == true }

    var body: some View {
        Button { store.select(entry.id) } label: { content }
            .buttonStyle(.plain)
            .pointer()
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .contextMenu { menu }
            .overlay(alignment: .topLeading) { if entry.kind == .task { tileButton } }
            .onHover { hovering = $0 }
    }

    private var content: some View {
        let meta = RowMeta.make(entry, connected: store.connected, syncFailed: syncFailed, now: Date(),
                                inCategory: store.categoryScope != nil)
        // 图标已经说明是想法还是笔记
        let parts = meta.parts.filter { !(($0.text == entry.kind.label) && (entry.kind == .idea || entry.kind == .note)) }
        let preview = fetchingTitle ? URL(string: entry.displayTitle)?.host() : entry.kind == .task ? nil : entry.listPreview
        return HStack(alignment: .top, spacing: 12) {
            tile
                // 待办的图标是单独的按钮
                .opacity(entry.kind == .task ? 0 : 1)
                .accessibilityElement()
                .accessibilityLabel(entry.kind.label)
                .accessibilityHidden(entry.kind == .task)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 6) {
                    title
                        .font(.ui(14, .medium))
                        .strikethrough(closed, color: Palette.off)
                        .foregroundStyle(closed ? Palette.sub : Palette.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .accessibilityLabel(entry.isUnread ? "未读，" + entry.displayTitle : entry.displayTitle)
                    Spacer(minLength: 4)
                    if let time {
                        Text(time).font(.ui(12)).foregroundStyle(Palette.sub).fixedSize().padding(.top, 1)
                    }
                    if entry.bookmarked == true {
                        LineIcon(.markFilled, size: 12)
                            .foregroundStyle(Palette.teal)
                            .padding(.top, 3)
                            .accessibilityLabel("有书签")
                    }
                }
                if changeWaiting {
                    Text("有一处改动等你确认")
                        .font(.ui(12.5, .semibold))
                        .foregroundStyle(Palette.teal)
                        .padding(.top, 1)
                } else if let preview {
                    Text(preview)
                        .font(.ui(12.5))
                        .lineLimit(1)
                        .foregroundStyle(Palette.sub)
                        .padding(.top, 1)
                }
                if !parts.isEmpty, !fetchingTitle {
                    HStack(spacing: 10) {
                        ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                            HStack(spacing: 3) {
                                if meta.failed && part.tone == .rust {
                                    LineIcon(.warn, size: 11, weight: 2)
                                        .accessibilityLabel("需处理")
                                }
                                Text(part.text)
                                    .font(.ui(12, part.tone == .muted ? .regular : .semibold))
                            }
                            .foregroundStyle(color(part.tone))
                        }
                    }
                    .lineLimit(1)
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isSelected ? Palette.mint : hovering ? Palette.hover : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// 未读圆点排在字里，第二行不跟着缩进。
    private var title: Text {
        let text = Text(fetchingTitle ? "正在取标题" : entry.displayTitle)
        guard entry.isUnread else { return text }
        return Text(Image(systemName: "circle.fill")).font(.system(size: 7)).baselineOffset(1.5)
            .foregroundColor(Palette.teal) + Text(" ") + text
    }

    /// 待办写提醒时刻，别的写收下时刻。
    private var time: String? {
        if entry.kind == .task, let reminder = entry.reminder, reminder.status == .scheduled, let date = reminder.date {
            return TodoTime.format(date, "HH:mm", TodoTime.calendar(reminder.timezone))
        }
        return showsTime ? entry.createdAt.formatted(.dateTime.hour().minute()) : nil
    }

    private func color(_ tone: RowMeta.Tone) -> Color {
        if tone == .muted { return Palette.sub }
        if entry.kind == .article && entry.reading != nil && !syncFailed {
            return tone == .green ? Palette.good : Palette.fair
        }
        if entry.kind == .task && group == .proposed && !syncFailed { return Palette.teal }
        return tone == .green ? Palette.teal : Palette.rust
    }

    private var tile: some View {
        KindTile(kind: entry.kind, glyph: entry.source == .voice ? .voice : entry.glyph,
                 due: group == .overdue || group == .proposed, muted: closed)
    }

    private var tileButton: some View {
        Button {
            switch TileAction.of(entry) {
            case .complete:
                if store.changeReminder(entry, .completed) != nil { Task { await store.sync() } }
            case .reopen:
                if let receipt = store.finishedReceipt ?? store.reminderReceipt, receipt.entryId == entry.id, receipt.completed {
                    if store.undoReminder(receipt) { undone(); Task { await store.sync() } }
                } else {
                    act { store.reopen(entry) }
                }
            case .open:
                store.select(entry.id)
            }
        } label: {
            tile.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer()
        .help(closed ? "恢复待办" : "完成")
        .accessibilityLabel(closed ? "恢复待办：\(entry.displayTitle)" : "完成：\(entry.displayTitle)")
        .padding(.leading, 12)
        .padding(.top, 10)
    }

    @ViewBuilder
    private var menu: some View {
        if entry.kind == .task {
            if Store.isClosed(entry) {
                Button("恢复") { act { store.reopen(entry) } }
            } else {
                Button("标为完成") { act { store.changeReminder(entry, .completed) } }
                Menu("改时间") {
                    ForEach(QuickTime.options(now: Date())) { option in
                        Button("\(option.title) \(option.detail)") {
                            // 菜单开着时时间可能已经走过去
                            guard let fresh = QuickTime.options(now: Date()).first(where: { $0.kind == option.kind }) else { return }
                            act { store.changeReminder(entry, .scheduled, date: fresh.date) }
                        }
                    }
                    Divider()
                    Button("选别的时间…", action: pickTime)
                }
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
    /// Esc：从归档、书签、同类列表返回，或收起右栏。
    var escape: () -> Bool = { false }

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.move = move
        view.escape = escape
        return view
    }

    func updateNSView(_ nsView: KeyView, context: Context) {
        nsView.move = move
        nsView.escape = escape
    }

    static func dismantleNSView(_ nsView: KeyView, coordinator: ()) { nsView.stop() }

    static func step(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, editingText: Bool) -> Int? {
        guard !editingText, modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return nil }
        return keyCode == 125 ? 1 : keyCode == 126 ? -1 : nil
    }

    final class KeyView: NSView {
        var move: ((Int) -> Bool)?
        var escape: (() -> Bool)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return handle(event)
            }
        }

        func handle(_ event: NSEvent) -> NSEvent? {
            // 弹出框和确认对话框有自己的窗口，不在这里处理
            guard let window, event.window === window, window.attachedSheet == nil else { return event }
            let editing = (window.firstResponder as? NSText)?.isEditable == true
            if event.keyCode == 53, !editing { return escape?() == true ? nil : event }
            guard let step = ListArrowKeys.step(keyCode: event.keyCode, modifiers: event.modifierFlags,
                                                editingText: editing),
                  move?(step) == true else { return event }
            return nil
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
