import AppKit
import AVFoundation
import SwiftUI

private struct DetailPopoverRow: View {
    let icon: String
    let title: String
    var subtitle: String?
    var selected = false
    var destructive = false
    var disabled = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: subtitle == nil ? .center : .top, spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(
                        disabled ? Palette.muted.opacity(0.5)
                            : destructive ? Palette.orange
                            : selected ? Palette.green : Palette.muted
                    )
                    .frame(width: 16)
                    .padding(.top, subtitle == nil ? 0 : 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(Palette.sans(12.5).weight(selected ? .semibold : .regular))
                        .foregroundStyle(
                            disabled ? Palette.muted.opacity(0.55)
                                : destructive ? Palette.orange
                                : selected ? Palette.green : Palette.ink
                        )
                    if let subtitle {
                        Text(subtitle)
                            .font(Palette.sans(11))
                            .foregroundStyle(Palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Palette.green)
                        .padding(.top, subtitle == nil ? 0 : 2)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, subtitle == nil ? 6 : 7)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(disabled ? .clear : selected ? Palette.selected : hovering ? Palette.parchment : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointer(disabled: disabled)
    }
}

private struct SkillPickerPopover: View {
    let activeSkill: Skill
    let waiting: Bool
    let onSelect: (Skill) -> Void
    let onStop: () -> Void
    @State private var open = false
    @State private var hovering = false

    private var hasActiveSkill: Bool { activeSkill != .general }

    var body: some View {
        Button {
            withAnimation(.snappy(duration: 0.18)) { open.toggle() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .medium))
                Text(hasActiveSkill ? activeSkill.label : "选择 Skill")
                    .font(Palette.sans(12).weight(hasActiveSkill ? .semibold : .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(open ? 180 : 0))
                    .animation(.snappy(duration: 0.18), value: open)
            }
            .foregroundStyle(hasActiveSkill ? Palette.green : (hovering || open ? Palette.ink : Palette.muted))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                Capsule().fill(
                    hasActiveSkill ? Palette.selected : (hovering || open ? Palette.parchment : .clear)
                )
            )
            .overlay(
                Capsule().strokeBorder(
                    open ? Palette.line : (hasActiveSkill ? Palette.green.opacity(0.2) : Palette.line.opacity(0.65)),
                    lineWidth: 1
                )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointer()
        .help("切换 AI 思考框架")
        .popover(isPresented: $open, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 3) {
                DetailPopoverRow(
                    icon: "bubble.left.and.bubble.right",
                    title: Skill.grillMe.label,
                    subtitle: "逐轮追问，厘清核心问题",
                    selected: activeSkill == .grillMe,
                    disabled: waiting
                ) {
                    open = false
                    onSelect(.grillMe)
                }
                DetailPopoverRow(
                    icon: "scale.3d",
                    title: Skill.feasibility.label,
                    subtitle: "拆解价值假设、约束与验证",
                    selected: activeSkill == .feasibility,
                    disabled: waiting
                ) {
                    open = false
                    onSelect(.feasibility)
                }
                if hasActiveSkill {
                    Rectangle()
                        .fill(Palette.line.opacity(0.55))
                        .frame(height: 1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                    DetailPopoverRow(
                        icon: "xmark.circle",
                        title: "退出当前 Skill",
                        selected: false
                    ) {
                        open = false
                        onStop()
                    }
                }
            }
            .padding(6)
            .frame(width: 214)
            .background(Palette.paper)
        }
    }
}

private struct RecordActionsPopover: View {
    let entry: Entry
    let onArchive: () -> Void
    let onCorrectKind: (Kind) -> Void
    let onDelete: () -> Void
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        Button {
            withAnimation(.snappy(duration: 0.16)) { open.toggle() }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(hovering || open ? Palette.ink : Palette.muted)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(hovering || open ? Palette.parchment : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointer()
        .accessibilityLabel("记录操作")
        .help("记录操作")
        .popover(isPresented: $open, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                DetailPopoverRow(
                    icon: entry.archived ? "tray.and.arrow.up" : "archivebox",
                    title: entry.archived ? "恢复到收件箱" : "归档"
                ) {
                    open = false
                    onArchive()
                }
                Rectangle()
                    .fill(Palette.line.opacity(0.55))
                    .frame(height: 1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                Text("修正分类")
                    .font(Palette.sans(11))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 9)
                    .padding(.top, 2)
                ForEach(Kind.allCases, id: \.self) { kind in
                    DetailPopoverRow(
                        icon: kind.icon,
                        title: kind.label,
                        selected: kind == entry.kind,
                        disabled: kind == entry.kind
                    ) {
                        open = false
                        onCorrectKind(kind)
                    }
                }
                Rectangle()
                    .fill(Palette.line.opacity(0.55))
                    .frame(height: 1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                DetailPopoverRow(
                    icon: "trash",
                    title: "删除记录…",
                    destructive: true
                ) {
                    open = false
                    onDelete()
                }
            }
            .padding(6)
            .frame(width: 164)
            .background(Palette.paper)
        }
    }
}

private struct FormattedMessageView: View {
    let text: String

    private struct Block: Identifiable {
        let id: Int
        let bullet: String?
        let leadLabel: String?
        let content: String
    }

    private var blocks: [Block] {
        let rawLines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        return rawLines.enumerated().map { idx, line in
            // Detect bullet / numbered list prefix
            var working = line
            var bullet: String?
            if working.hasPrefix("- ") || working.hasPrefix("• ") || working.hasPrefix("* ") {
                bullet = "•"
                working = String(working.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            } else if let range = working.range(of: #"^\d+[\.、]\s*"#, options: .regularExpression) {
                bullet = String(working[range]).trimmingCharacters(in: .whitespaces)
                working = String(working[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            }

            // Detect short Chinese structured lead label (e.g. "价值假设：", "可行性约束：", "下一步：")
            var leadLabel: String?
            if !working.hasPrefix("**"),
               let colonRange = working.range(of: "：") {
                let prefix = String(working[..<colonRange.lowerBound])
                if (2...8).contains(prefix.count),
                   !prefix.contains("，"), !prefix.contains("。"), !prefix.contains(" ") {
                    leadLabel = prefix + "："
                    working = String(working[colonRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                }
            }

            return Block(id: idx, bullet: bullet, leadLabel: leadLabel, content: working)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if let bullet = block.bullet {
                        Text(bullet)
                            .font(Palette.sans(14).weight(.semibold))
                            .foregroundStyle(Palette.green)
                            .frame(minWidth: 14, alignment: .leading)
                    }
                    renderedLine(leadLabel: block.leadLabel, content: block.content)
                        .font(Palette.sans(14.5))
                        .lineSpacing(6)
                        .foregroundStyle(Palette.ink)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func renderedLine(leadLabel: String?, content: String) -> Text {
        let bodyAttr = (try? AttributedString(
            markdown: content,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(content)

        if let leadLabel {
            var lead = AttributedString(leadLabel)
            lead.font = Palette.sans(14.5).weight(.semibold)
            lead.foregroundColor = Palette.green
            return Text(lead + bodyAttr)
        }
        return Text(bodyAttr)
    }
}

private struct MessageGhostButton: View {
    let icon: String
    let title: String
    var active = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(Palette.sans(12).weight(.medium))
            }
            .foregroundStyle(active ? Palette.green : hovering ? Palette.ink : Palette.muted)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(active ? Palette.selected : hovering ? Palette.parchment : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointer()
    }
}

private struct DiscussionKeyBridge: NSViewRepresentable {
    var isActive: Bool
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(isActive: isActive, onSubmit: onSubmit) }

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        context.coordinator.isActive = isActive
        context.coordinator.onSubmit = onSubmit
        nsView.coordinator = context.coordinator
    }

    final class Coordinator {
        var isActive: Bool
        var onSubmit: () -> Void
        init(isActive: Bool, onSubmit: @escaping () -> Void) {
            self.isActive = isActive
            self.onSubmit = onSubmit
        }
    }

    final class BridgeView: NSView {
        weak var coordinator: Coordinator?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let coord = self.coordinator, coord.isActive,
                      let win = self.window, event.window === win else { return event }
                guard event.keyCode == 36 || event.keyCode == 76 else { return event }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if flags.contains(.shift) || flags.contains(.option) || flags.contains(.control) {
                    return event
                }
                if let textView = win.firstResponder as? NSTextView, textView.hasMarkedText() {
                    return event
                }
                coord.onSubmit()
                return nil
            }
        }

        private func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit { removeMonitor() }
    }
}

struct DetailView: View {
    @ObservedObject var store: Store
    let entry: Entry
    @State private var reply = ""
    @State private var replyAttachments: [Attachment] = []
    @State private var composerDropTargeted = false
    @State private var bodyDraft = ""
    @State private var partial = false
    @State private var showSupplement = false
    @State private var showCaptureCorrection = false
    @State private var correctedText = ""
    @State private var showDate = false
    @State private var showDelete = false
    @State private var reminderDate = Date()
    @State private var audio: AVAudioPlayer?
    @State private var playback = false
    @State private var copiedMessageId: UUID?
    @FocusState private var composerFocused: Bool

    var waitingForReply: Bool {
        store.api != nil && (store.isProcessing(entry.id) || entry.messages.contains { ["queued", "running"].contains($0.status ?? "") })
    }

    private var hasOfflineQueuedReply: Bool {
        store.api == nil && (
            store.library.intents.contains { $0.entryId == entry.id && ($0.action == .reply || $0.action == .analyze) }
            || entry.messages.contains { ["queued", "running"].contains($0.status ?? "") }
        )
    }

    private var canSendReply: Bool {
        (!reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !replyAttachments.isEmpty) && !waitingForReply
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if store.tab == .discussion {
                            discussionPromptHeader
                        } else if store.tab == .snapshot && entry.kind == .article && entry.isTitleDuplicatedInBody {
                            socialSnapshotMasthead
                        } else {
                            sourceLine
                            Text(entry.displayTitle)
                                .font(Palette.title(26))
                                .foregroundStyle(Palette.green)
                                .lineSpacing(5)
                                .textSelection(.enabled)
                        }
                        if let conflict = store.library.conflicts[entry.id.wire] {
                            conflictCard(conflict)
                        }
                        if let failure = store.library.failedIntents.first(where: { $0.entryId == entry.id && $0.action == .upsert && $0.previous == nil }) {
                            VStack(alignment: .leading, spacing: 9) {
                                Text(failure.error ?? "此条记录同步失败，原文仍在本机。").foregroundStyle(Palette.orange)
                                HStack {
                                    ActionButton(title: "复制本机原文", face: .line) { copy(entry.originalText) }
                                    if !store.library.remoteEntries.contains(where: { $0.id == entry.id }) {
                                        ActionButton(title: "修正后同步") {
                                            correctedText = entry.originalText.replacingOccurrences(of: "\0", with: "")
                                            showCaptureCorrection = true
                                        }
                                    }
                                }
                            }.padding(12).background(Palette.parchment, in: RoundedRectangle(cornerRadius: 8))
                        }
                        switch store.tab {
                        case .reading:
                            if entry.kind == .article { reading }
                            else {
                                original
                                if entry.kind == .task { reminder }
                                links
                            }
                        case .snapshot: snapshot
                        case .discussion: discussion
                        }
                    }
                    .frame(maxWidth: 640, alignment: .leading)
                    .padding(.horizontal, 40).padding(.vertical, 28)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .paperScrollbars()
                }
                .onChange(of: store.anchor) { _, _ in moveToAnchor(using: proxy) }
                .onChange(of: entry.paragraphs) { _, _ in moveToAnchor(using: proxy) }
                .onChange(of: store.tab) { _, _ in moveToAnchor(using: proxy) }
                .onChange(of: entry.messages.last?.id) { _, _ in
                    if store.tab == .discussion && store.anchor == nil { proxy.scrollTo("thread-end", anchor: .bottom) }
                }
                .onAppear {
                    moveToAnchor(using: proxy)
                    if store.tab == .discussion && store.anchor == nil {
                        DispatchQueue.main.async { proxy.scrollTo("thread-end", anchor: .bottom) }
                    }
                }
            }
            if store.tab == .discussion { composer }
        }
        .task(id: entry.snapshotId) { await store.loadDetails(entry.id) }
        .sheet(isPresented: $showSupplement) { manualSheet }
        .sheet(isPresented: $showCaptureCorrection) { correctionSheet }
        .sheet(isPresented: $showDate) { dateSheet }
        .confirmationDialog("删除这条记录？", isPresented: $showDelete, titleVisibility: .visible) {
            Button("删除记录", role: .destructive) { store.delete(entry); Task { await store.sync() } }
            Button("取消", role: .cancel) {}
        } message: { Text("记录将从收件箱和检索中移除。已同步到外部知识库的副本保留。") }
        .onDisappear { audio?.stop() }
    }

    private func moveToAnchor(using proxy: ScrollViewProxy) {
        guard let anchor = store.anchor else { return }
        DispatchQueue.main.async { proxy.scrollTo(anchor, anchor: .center) }
    }

    private var header: some View {
        HStack(spacing: 14) {
            if let returnContext = store.returnContext {
                Button {
                    let target = returnContext
                    store.returnContext = nil
                    switch target {
                    case .seek: store.navigate(.search)
                    case .review: store.navigate(.review)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text(returnContext.label)
                            .font(Palette.sans(12).weight(.medium))
                    }
                    .foregroundStyle(Palette.green)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Palette.selected, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Palette.line.opacity(0.75), lineWidth: 1)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .pointer()
            }
            if entry.kind == .article {
                // 原文只作引用核对：从引用跳入时才显示该页签
                HStack(spacing: 22) {
                    ForEach(Store.DetailTab.allCases.filter { $0 != .snapshot || store.tab == .snapshot }, id: \.self) { tab in
                        headerTab(tab)
                    }
                }
            } else {
                HStack(spacing: 2) {
                    segmentTab("记录", selected: store.tab != .discussion) {
                        store.anchor = nil
                        store.tab = .reading
                    }
                    segmentTab("对话", selected: store.tab == .discussion) {
                        store.anchor = nil
                        store.tab = .discussion
                    }
                }
                .padding(2)
                .background(Palette.parchment, in: Capsule())
            }
            Spacer()
            if store.tab == .discussion {
                SkillPickerPopover(
                    activeSkill: entry.skill,
                    waiting: waitingForReply,
                    onSelect: { skill in
                        store.requestAnalysis(entry, skill: skill)
                        Task { await store.sync() }
                    },
                    onStop: { store.stopSkill(entry) }
                )
            } else {
                bookmarkButton
                RecordActionsPopover(
                    entry: entry,
                    onArchive: { store.archive(entry); Task { await store.sync() } },
                    onCorrectKind: { kind in store.correctKind(entry, kind); Task { await store.sync() } },
                    onDelete: { showDelete = true }
                )
            }
        }
        .padding(.horizontal, 28)
        .frame(height: HeaderMetrics.height)
        // 细线垫在内容之下，页签下划线才能完整露出 2pt。
        .background(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 1) }
        .background(HeaderDragRegion())
    }

    /// 页签占满头部高度，下划线贴头部底边。
    private func headerTab(_ tab: Store.DetailTab) -> some View {
        let selected = tab == store.tab
        return Button { store.anchor = nil; store.tab = tab } label: {
            Text(tab.rawValue)
                .font(Palette.sans(13).weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? Palette.green : Palette.muted)
                .frame(height: HeaderMetrics.height)
                .overlay(alignment: .bottom) {
                    if selected { Rectangle().fill(Palette.orange).frame(height: 2) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var bookmarkButton: some View {
        let title = entry.bookmarked == true ? "取消书签" : "添加书签"
        return Button {
            store.toggleBookmark(entry)
            Task { await store.sync() }
        } label: {
            Image(systemName: entry.bookmarked == true ? "bookmark.fill" : "bookmark")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.green)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer()
        .help(title)
        .accessibilityLabel(title)
    }

    private func segmentTab(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Palette.sans(12.5).weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Palette.green : Palette.muted)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(
                    Capsule()
                        .fill(selected ? Palette.paper : .clear)
                        .shadow(color: selected ? .black.opacity(0.06) : .clear, radius: 1.5, y: 0.5)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .pointer()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var discussionPromptHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(entry.title)
                .font(Palette.sans(18).weight(.semibold))
                .foregroundStyle(Palette.ink)
                .lineSpacing(5)
                .textSelection(.enabled)
            sourceLine
        }
        .padding(.leading, 13)
        .padding(.vertical, 2)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Palette.green.opacity(0.45))
                .frame(width: 2.5)
        }
    }

    private var socialSnapshotMasthead: some View {
        let rawAuthor = entry.author?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parsedAuthor: (name: String, handle: String?) = {
            if let open = rawAuthor.range(of: " (@"), rawAuthor.hasSuffix(")") {
                let name = String(rawAuthor[..<open.lowerBound]).trimmingCharacters(in: .whitespaces)
                let handle = String(rawAuthor[open.lowerBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " ()"))
                return (name.isEmpty ? entry.source.label : name, handle)
            }
            return (rawAuthor.isEmpty ? entry.source.label : rawAuthor, nil)
        }()
        let avatarGlyph = rawAuthor.isEmpty ? nil : String(parsedAuthor.name.prefix(1)).uppercased()
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(Palette.selected)
                    if let avatarGlyph {
                        Text(avatarGlyph)
                            .font(Palette.sans(14).weight(.semibold))
                            .foregroundStyle(Palette.green)
                    } else {
                        Image(systemName: entry.kind.icon)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.green)
                    }
                }
                .frame(width: 36, height: 36)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(parsedAuthor.name)
                            .font(Palette.sans(15).weight(.semibold))
                            .foregroundStyle(Palette.ink)
                        if let handle = parsedAuthor.handle {
                            Text(handle)
                                .font(Palette.sans(12.5))
                                .foregroundStyle(Palette.muted)
                        }
                    }
                    HStack(spacing: 6) {
                        Text(entry.source.label)
                        Text("·")
                        Text(displayDate(entry.createdAt, timezone: entry.timezone))
                        if store.isPending(entry.id) {
                            Text("· 待同步").foregroundStyle(Palette.orange)
                        }
                    }
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 0)
            }
            Rectangle().fill(Palette.line.opacity(0.65)).frame(height: 1)
        }
    }

    private var sourceLine: some View {
        let label = entry.source.label
        let site = entry.siteName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = entry.author?.trimmingCharacters(in: .whitespacesAndNewlines)
        let showSite = site.map {
            !$0.isEmpty
                && $0.caseInsensitiveCompare(label) != .orderedSame
                && (author.map { $0.caseInsensitiveCompare(site ?? "") != .orderedSame } ?? true)
        } ?? false
        return HStack(spacing: 6) {
            if let author, !author.isEmpty {
                Text(author)
                Text("·")
            }
            if showSite, let site {
                Text(site)
                Text("·")
            }
            Text(label)
            Text("·")
            Text(displayDate(entry.createdAt, timezone: entry.timezone))
            if store.isPending(entry.id) { Text("· 待同步").foregroundStyle(Palette.orange) }
            if entry.audioId != nil {
                ActionButton(title: playback ? "停止回听" : "回听录音", icon: playback ? "stop.fill" : "play.fill", face: .quiet) { play() }
            }
        }
        .font(Palette.sans(12))
        .foregroundStyle(Palette.muted)
    }

    private var original: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("原始记录").font(Palette.sans(14).weight(.semibold)).foregroundStyle(Palette.green)
            Text(entry.originalText.isEmpty ? (entry.audioId != nil ? "语音原件见上方回听。" : "附件原件见下方。") : entry.originalText)
                .font(Palette.sans(16)).lineSpacing(5).textSelection(.enabled)
            if let atts = entry.attachments?.filter({ $0.kind != "audio" }), !atts.isEmpty {
                AttachmentsGalleryView(attachments: atts, store: store)
            }
            if let original = entry.originalBeforeCorrection {
                ActionButton(title: "复制修正前的原始输入", face: .line) { copy(original) }
            }
            if let transcription = entry.bodyText, transcription != entry.originalText,
               transcription != entry.serverTranscription?.text, !transcription.isEmpty {
                Text("转写或整理后的文字").font(Palette.sans(13).weight(.semibold))
                Text(transcription).textSelection(.enabled)
            }
            if let speech = entry.serverTranscription {
                if let text = speech.text, !text.isEmpty {
                    Text(speech.provider.map { "服务器转写 · \($0)" } ?? "服务器转写")
                        .font(Palette.sans(13).weight(.semibold))
                    Text(text).textSelection(.enabled)
                } else if let error = speech.error {
                    Text("服务器转写 · \(error)").foregroundStyle(Palette.muted)
                } else if speech.state == "pending" {
                    Text("等待服务器转写").foregroundStyle(Palette.muted)
                }
            }
            if let notes = entry.captureNotes, !notes.isEmpty {
                Text("重复收录时的附言").font(Palette.sans(13).weight(.semibold))
                ForEach(Array(notes.enumerated()), id: \.offset) { _, note in Text(note).textSelection(.enabled) }
            }
        }
    }

    @ViewBuilder private var reading: some View {
        if let reading = entry.reading {
            if entry.coverage == "partial" {
                Text("仅读到部分正文。以下内容基于已取得的片段。").foregroundStyle(Palette.orange)
            }
            if reading.category != nil || !reading.judgment.isEmpty {
                HStack(spacing: 10) {
                    if let category = reading.category { ReadingChip(text: category, strong: true) }
                    if reading.category != nil && !reading.judgment.isEmpty {
                        Text("|")
                            .font(Palette.sans(12))
                            .foregroundStyle(Palette.muted.opacity(0.45))
                    }
                    if !reading.judgment.isEmpty { ReadingChip(text: reading.judgment, strong: false) }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("内容提炼").font(Palette.sans(15).weight(.semibold)).foregroundStyle(Palette.green)
                Text(reading.summary).font(Palette.title(18)).lineSpacing(7).textSelection(.enabled)
            }
            if let points = reading.keyPoints, !points.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("要点").font(Palette.sans(15).weight(.semibold)).foregroundStyle(Palette.green)
                    ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(String(format: "%02d", index + 1)).font(Palette.title(15)).foregroundStyle(Palette.orange)
                            Text(point).font(Palette.sans(15)).lineSpacing(6).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            if let marks = reading.assessments, !marks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("内容判断").font(Palette.sans(15).weight(.semibold)).foregroundStyle(Palette.green)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(Array(marks.enumerated()), id: \.offset) { _, mark in AssessmentCard(mark: mark) }
                    }
                }
            }
            if reading.keyPoints == nil && reading.assessments == nil {
                HStack(spacing: 10) {
                    Text("这条是旧版提炼，重新提炼后可得到要点、分类与内容判断。")
                        .font(Palette.sans(13)).foregroundStyle(Palette.muted)
                    ActionButton(title: "重新提炼", face: .line) {
                        store.requestAnalysis(entry, skill: .general)
                        Task { await store.sync() }
                    }.disabled(store.isProcessing(entry.id))
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(entry.processingError ?? (entry.processingPending ? "等待取得正文与提炼结果。" : "当前只有已保存的原始内容。"))
                    .font(Palette.sans(15)).foregroundStyle(entry.processingError == nil ? Palette.muted : Palette.orange)
                HStack {
                    ActionButton(title: entry.snapshotId == nil ? "重新提取" : "重新提炼", face: .line) {
                        store.requestAnalysis(entry, skill: .general)
                        Task { await store.sync() }
                    }.disabled(store.isProcessing(entry.id))
                    ActionButton(title: "补录正文", face: .line) { bodyDraft = ""; showSupplement = true }
                }
            }
        }
        if let notes = entry.captureNotes, !notes.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("收录附言").fontWeight(.semibold)
                ForEach(Array(notes.enumerated()), id: \.offset) { _, note in Text(note).textSelection(.enabled) }
            }
        }
        links
    }

    private var links: some View {
        VStack(spacing: 15) {
            Rectangle().fill(Palette.line).frame(height: 1)
            HStack(spacing: 10) {
                if let url = entry.sourceUrl, ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                    ActionButton(title: "查看原文", icon: "arrow.up.right", face: .solid) { NSWorkspace.shared.open(url) }
                }
                ActionButton(title: "继续追问", face: entry.sourceUrl == nil ? .solid : .soft) { store.tab = .discussion }
                Spacer()
                ActionButton(title: "精选到知识库", face: .quiet) {
                    let paragraph = entry.paragraphs.first { $0.id == store.anchor } ?? entry.paragraphs.first
                    let text = paragraph?.text ?? entry.bodyText ?? entry.originalText
                    if !text.isEmpty {
                        store.stageExcerpt(text: text, citations: [Citation(entryId: entry.id, paragraphId: paragraph?.id,
                                                                        title: entry.title, source: entry.source.label, quote: text)])
                    }
                }.disabled(entry.paragraphs.isEmpty && entry.originalText.isEmpty)
            }
        }
    }

    @ViewBuilder private var snapshot: some View {
        if entry.kind != .article { original }
        else if entry.paragraphs.isEmpty {
            Text(entry.snapshotId != nil ? "此设备尚未缓存原文全文。" : "当前没有已取得的原文快照。")
                .foregroundStyle(Palette.muted)
            if entry.snapshotId != nil {
                ActionButton(title: "载入原文快照") { Task { await store.loadDetails(entry.id) } }
            }
            original
        } else {
            if entry.coverage == "partial" {
                HStack(spacing: 7) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 12.5))
                    Text("以下仅为已取得的部分正文。")
                        .font(Palette.sans(12.5))
                }
                .foregroundStyle(Palette.orange)
            }
            let blocks = buildSnapshotBlocks(entry.paragraphs)
            VStack(alignment: .leading, spacing: 18) {
                ForEach(Array(blocks.enumerated()), id: \.element.id) { idx, block in
                    switch block {
                    case .heading(let paragraph, let major):
                        snapshotHeadingView(paragraph: paragraph, major: major, isFirstVisible: idx == 0)
                            .id(paragraph.id)
                    case .body(let paragraph, let legacySectionTitle):
                        snapshotBodyView(paragraph: paragraph, isFirstVisible: idx == 0, legacySectionTitle: legacySectionTitle)
                            .id(paragraph.id)
                    case .imageCard(let group):
                        SnapshotImageCard(group: group, anchor: store.anchor)
                            .id(group.anchorId)
                    }
                }
            }
        }
        links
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
                var descText: String?
                var descId: String?
                var ocrItems: [SnapshotImageGroup.OcrChunk] = []
                var j = i + 1
                while j < paragraphs.count {
                    let sub = paragraphs[j]
                    if isSnapshotHeading(sub) { break }
                    let subText = sub.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if subText.hasPrefix("画面描述：") {
                        if let range = subText.range(of: "\n图中文字：") {
                            let d = String(subText[..<range.lowerBound].dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
                            let o = String(subText[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                            if !d.isEmpty { descText = d; descId = sub.id }
                            if !o.isEmpty { ocrItems.append(.init(id: sub.id, text: o)) }
                        } else {
                            let d = String(subText.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
                            if !d.isEmpty { descText = d; descId = sub.id }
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
                    description: descText,
                    descriptionId: descId,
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

    @ViewBuilder
    private func snapshotHeadingView(paragraph: Paragraph, major: Bool, isFirstVisible: Bool) -> some View {
        let highlighted = store.anchor == paragraph.id
        let text = paragraph.text.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: major ? 12 : 4) {
            if major && !isFirstVisible {
                Rectangle()
                    .fill(Palette.line.opacity(0.8))
                    .frame(height: 1)
                    .padding(.top, 10)
            }
            HStack(spacing: 8) {
                if major {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(highlighted ? .clear : Palette.orange)
                        .frame(width: 3, height: 14)
                }
                Text(text)
                    .font(Palette.sans(major ? 14 : 15).weight(.semibold))
                    .foregroundStyle(Palette.green)
            }
            .padding(.top, major ? 2 : (isFirstVisible ? 0 : 8))
        }
        .padding(.horizontal, highlighted ? 10 : 0)
        .padding(.vertical, highlighted ? 6 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(highlighted ? Palette.selected : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func snapshotBodyView(paragraph: Paragraph, isFirstVisible: Bool, legacySectionTitle: String?) -> some View {
        let highlighted = store.anchor == paragraph.id
        Group {
            if paragraph.kind == "code" {
                Text(paragraph.text)
                    .font(.system(size: 13.5, design: .monospaced))
                    .foregroundStyle(Palette.ink)
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.parchment, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else if paragraph.kind == "quote" {
                Text(paragraph.text)
                    .font(Palette.sans(15.5))
                    .foregroundStyle(Palette.muted)
                    .lineSpacing(8)
                    .textSelection(.enabled)
                    .padding(.leading, 14)
                    .padding(.vertical, 3)
                    .overlay(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(highlighted ? .clear : Palette.green.opacity(0.45))
                            .frame(width: 3)
                    }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if let legacySectionTitle {
                        Text(legacySectionTitle)
                            .font(Palette.sans(13.5).weight(.semibold))
                            .foregroundStyle(Palette.green)
                            .padding(.top, isFirstVisible ? 0 : 6)
                    }
                    SnapshotRichParagraph(text: paragraph.text)
                }
            }
        }
        .padding(.horizontal, highlighted ? 10 : 0)
        .padding(.vertical, highlighted ? 8 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(highlighted ? Palette.selected : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func conflictCard(_ conflict: Entry) -> some View {
        let reminderDraft = Store.isReminderDraft(conflict, server: entry)
        let summary = Store.reminderDraftSummary(conflict, server: entry)
        let redo = reminderDraft ? summary.redo : Store.recordDraftDiffers(conflict, server: entry) ? "重做本机修改" : nil
        return VStack(alignment: .leading, spacing: 9) {
            if reminderDraft {
                Text("提醒冲突（已按服务器状态更新提醒）")
                Text("本机离线草稿 · \(summary.draft)")
                Text("服务器当前状态 · \(summary.server)")
                if let message = conflict.reminderConflict { Text(message).foregroundStyle(Palette.muted) }
            } else {
                Text("这条记录在另一台设备上改过。")
                Text("本机修改 · \(conflict.kind.label) · \(conflict.archived ? "归档" : "收件箱")")
                Text("服务器版本 · \(entry.kind.label) · \(entry.archived ? "归档" : "收件箱")\(entry.kind == .task ? " · " + summary.server : "")")
            }
            HStack {
                ActionButton(title: "采用服务器版本") { store.resolve(entry.id, useLocal: false) }
                if let redo {
                    ActionButton(title: redo) { store.resolve(entry.id, useLocal: true); Task { await store.sync() } }
                }
            }
        }.padding(12).background(Palette.selected, in: RoundedRectangle(cornerRadius: 8))
    }

    private var reminder: some View {
        let status = entry.reminder?.status ?? .undated
        return VStack(alignment: .leading, spacing: 12) {
            Text(status == .proposed ? "待确认" : entry.statusLabel).font(Palette.sans(16).weight(.semibold))
                .foregroundStyle(status == .proposed ? Palette.orange : Palette.green)
            if let date = entry.reminder?.date {
                Text(displayDate(date, timezone: entry.reminder?.timezone ?? entry.timezone)).font(Palette.title(28))
                Text(entry.reminder?.timezone ?? entry.timezone).font(Palette.sans(12)).foregroundStyle(Palette.muted)
            }
            if status == .proposed {
                Text("确认后才会安排提醒。")
                HStack {
                    ActionButton(title: "确认时间", face: .solid) {
                        if let date = entry.reminder?.date { updateReminder(.scheduled, date: date) }
                    }.disabled((entry.reminder?.date ?? .distantPast) <= Date())
                    ActionButton(title: "换个时间") { proposeDate() }
                    ActionButton(title: "暂不设置", face: .quiet) { updateReminder(.undated) }
                }
            } else if status == .scheduled {
                if store.library.settings.serverId != nil &&
                    store.library.intents.contains(where: { $0.entryId == entry.id && Store.reminderChange($0) }) {
                    Text("时间已存本机，跨端安排等待同步。旧提醒仍可能响起。").foregroundStyle(Palette.orange)
                } else {
                    Text(planLabel).foregroundStyle(Palette.muted)
                }
                HStack {
                    ActionButton(title: "一小时后再提醒", face: .solid) { updateReminder(.scheduled, date: Date().addingTimeInterval(3600)) }
                    ActionButton(title: "指定时间") { proposeDate() }
                    ActionButton(title: "取消提醒", face: .quiet) { updateReminder(.undated) }
                }
            } else if status == .undated {
                ActionButton(title: "补时间", face: .solid) { proposeDate() }
            }
            if status != .completed {
                ActionButton(title: "标为完成", face: .line) { updateReminder(.completed) }
            }
            if let history = entry.reminder?.history, !history.isEmpty {
                Text("提醒记录").fontWeight(.semibold)
                ForEach(Array(history.enumerated()), id: \.offset) { _, line in Text(line).font(Palette.sans(12)).foregroundStyle(Palette.muted) }
            }
        }.padding(17).frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.parchment, in: RoundedRectangle(cornerRadius: 12))
    }

    private var planLabel: String {
        let local = Store.notificationKey(entry).flatMap { store.library.notifiedPlans[$0] }
        let state = store.library.settings.serverId == nil ? local : entry.reminder?.setupState
        return switch state {
        case "registered": "已设提醒"
        case "delivered": "设备已报告送达"
        case "permission_denied": "提醒设备未获通知权限，站内提醒可用。"
        case "failed": "设备登记失败，站内提醒可用。"
        case "missed": "设备未报告送达，原计划已到期。"
        default: store.library.settings.serverId == nil ? "站内时间已确认。" : "站内时间已确认，等待提醒设备登记。"
        }
    }

    private var discussion: some View {
        VStack(alignment: .leading, spacing: 20) {
            if entry.messages.isEmpty {
                Text(entry.skill == .general ? "可以围绕这条记录提问，或在右上角选择一个 Skill 开始深挖。" : "已选择 \(entry.skill.label)。")
                    .font(Palette.sans(13.5))
                    .foregroundStyle(Palette.muted)
                if waitingForReply { Text("等待同步或生成…").font(Palette.sans(13)).foregroundStyle(Palette.muted) }
            }
            ForEach(entry.messages) { message in
                VStack(alignment: .leading, spacing: 11) {
                    Rectangle().fill(Palette.line.opacity(0.75)).frame(height: 1)
                    HStack(spacing: 6) {
                        if message.role == .assistant {
                            BrandMark(size: 14)
                        }
                        Text(message.role == .user ? "我" : message.skill == .general ? "拾页" : "拾页 · \(message.skill.label)")
                            .font(Palette.sans(12).weight(.semibold))
                            .foregroundStyle(message.role == .user ? Palette.muted : Palette.green)
                    }
                    if message.text.isEmpty && (message.attachments?.isEmpty ?? true) {
                        if message.status == "failed" {
                            Text("这次回复失败。")
                                .font(Palette.sans(14.5))
                                .foregroundStyle(Palette.muted)
                        } else if store.api == nil {
                            HStack(spacing: 10) {
                                Text("已存本机，配对后自动发送并生成回复")
                                    .font(Palette.sans(13.5))
                                    .foregroundStyle(Palette.muted)
                                ActionButton(title: "去配对", face: .line) { store.navigate(.settings) }
                            }
                        } else {
                            Text("正在思考…")
                                .font(Palette.sans(14.5))
                                .foregroundStyle(Palette.muted)
                        }
                    } else if !message.text.isEmpty {
                        if message.role == .assistant {
                            FormattedMessageView(text: message.text)
                        } else {
                            Text(message.text)
                                .font(Palette.sans(14.5))
                                .lineSpacing(6)
                                .foregroundStyle(Palette.ink)
                                .textSelection(.enabled)
                        }
                    }
                    if let atts = message.attachments?.filter({ $0.kind != "audio" }), !atts.isEmpty {
                        AttachmentsGalleryView(attachments: atts, store: store)
                    }
                    if let error = message.error {
                        Text(error).font(Palette.sans(12)).foregroundStyle(Palette.orange)
                    }
                    ForEach(message.citations ?? []) { citation in
                        ActionButton(title: citation.source + " · " + citation.title, icon: "arrow.right", face: .quiet) {
                            store.open(citation.entryId, tab: .snapshot, anchor: citation.paragraphId)
                        }
                    }
                    if message.status == "failed" || message.status == "cancelled" {
                        ActionButton(title: "重试回复", face: .line) { store.retryMessage(message, entry: entry) }
                    }
                    if !message.text.isEmpty, message.role == .assistant {
                        HStack(spacing: 4) {
                            MessageGhostButton(icon: "bookmark", title: "精选摘录") {
                                store.stageExcerpt(text: message.text, citations: [Citation(entryId: entry.id,
                                    paragraphId: "message-\(message.id.uuidString)", title: entry.title, source: "本条对话", quote: message.text)])
                            }
                            MessageGhostButton(
                                icon: copiedMessageId == message.id ? "checkmark" : "doc.on.doc",
                                title: copiedMessageId == message.id ? "已复制" : "复制",
                                active: copiedMessageId == message.id
                            ) {
                                copy(message.text)
                                copiedMessageId = message.id
                                Task {
                                    try? await Task.sleep(for: .seconds(1.5))
                                    if copiedMessageId == message.id { copiedMessageId = nil }
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                }.id("message-\(message.id.uuidString)")
            }
            if hasOfflineQueuedReply, !(entry.messages.last?.role == .assistant && (entry.messages.last?.text.isEmpty ?? true)) {
                HStack(spacing: 10) {
                    Image(systemName: "clock")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.orange)
                    Text("已存本机，配对后自动发送")
                        .font(Palette.sans(13))
                        .foregroundStyle(Palette.muted)
                    Spacer()
                    ActionButton(title: "去配对", face: .line) { store.navigate(.settings) }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Palette.parchment, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            Color.clear.frame(height: 1).id("thread-end")
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !replyAttachments.isEmpty {
                DraftAttachmentsStrip(attachments: $replyAttachments, store: store)
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
            }
            HStack(alignment: .bottom, spacing: 10) {
                Button {
                    let added = MediaImport.pickFiles(into: store, maxRemaining: max(0, 20 - replyAttachments.count))
                    replyAttachments.append(contentsOf: added)
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(replyAttachments.isEmpty ? Palette.muted : Palette.green)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(replyAttachments.isEmpty ? .clear : Palette.selected)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointer()
                .disabled(waitingForReply)
                .help("添加图片或文件")
                .accessibilityLabel("添加图片或文件")

                TextField("继续这条讨论…", text: $reply, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Palette.sans(14))
                    .lineLimit(1...5)
                    .focused($composerFocused)
                    .padding(.vertical, 5)
                    .background(DiscussionKeyBridge(isActive: composerFocused) {
                        if canSendReply { sendReply() }
                    })
                    .accessibilityIdentifier("discussion-input")

                Button(action: sendReply) {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 12.5, weight: .medium))
                        .offset(x: -0.5, y: 0.5)
                        .foregroundStyle(canSendReply ? Palette.onGreen : Palette.muted)
                        .frame(width: 28, height: 28)
                        .background(
                            Circle().fill(canSendReply ? Palette.green : Palette.parchment)
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .pointer()
                .disabled(!canSendReply)
                .help("发送追问（回车；Shift+回车换行）")
                .accessibilityLabel("发送追问")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Palette.index)
                .shadow(color: .black.opacity(0.04), radius: 6, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(composerDropTargeted ? Palette.green : (composerFocused ? Palette.green.opacity(0.65) : Palette.line), lineWidth: composerDropTargeted ? 1.5 : 1)
        )
        .onDrop(of: [.fileURL, .image], isTargeted: $composerDropTargeted) { providers in
            MediaImport.handleDrop(providers: providers, into: store, maxRemaining: max(0, 20 - replyAttachments.count)) { added in
                replyAttachments.append(contentsOf: added)
            }
        }
        .frame(maxWidth: 640)
        .padding(.horizontal, 32)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
    }

    private var correctionSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("修正本次收录").font(Palette.title(26))
            Text("修正前的原始输入会继续保留在本机。")
            TextEditor(text: $correctedText).font(Palette.sans()).frame(minHeight: 175).accessibilityLabel("修正后的内容")
            HStack {
                Spacer()
                ActionButton(title: "取消", face: .quiet) { showCaptureCorrection = false }.keyboardShortcut(.cancelAction)
                ActionButton(title: "保存修正并重试", face: .solid) {
                    if store.correctFailedCapture(entry, text: correctedText) {
                        showCaptureCorrection = false
                        Task { await store.sync() }
                    }
                }.disabled(correctedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                           correctedText.unicodeScalars.contains { $0.value == 0 })
            }
        }.padding(24).frame(width: 500).background(Palette.paper)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private var manualSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("补录正文").font(Palette.title(26))
            Text("贴入可核查的原文。来源和原始输入会单独保存。")
            TextEditor(text: $bodyDraft).font(Palette.sans()).frame(minHeight: 180).accessibilityLabel("补录正文")
            Toggle("只有部分正文", isOn: $partial).pointer()
            HStack {
                Spacer()
                ActionButton(title: "取消", face: .quiet) { showSupplement = false }.keyboardShortcut(.cancelAction)
                ActionButton(title: "保存正文", face: .solid) {
                    if store.supplement(entry, with: bodyDraft, partial: partial) {
                        showSupplement = false
                        store.tab = .snapshot
                        Task { await store.sync() }
                    }
                }.disabled(bodyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width: 500).background(Palette.paper)
    }

    private var dateSheet: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("确认提醒时间").font(Palette.title(26))
            DatePicker("日期与时间", selection: $reminderDate, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                .accessibilityIdentifier("reminder-date")
            Text(TimeZone.current.identifier).foregroundStyle(Palette.muted)
            HStack {
                Spacer()
                ActionButton(title: "取消", face: .quiet) { showDate = false }.keyboardShortcut(.cancelAction)
                ActionButton(title: "确认时间", face: .solid) { updateReminder(.scheduled, date: reminderDate); showDate = false }
                    .disabled(reminderDate <= Date())
            }
        }.padding(24).frame(width: 390).background(Palette.paper)
    }

    private func proposeDate() {
        reminderDate = max(entry.reminder?.date ?? .distantPast, Date().addingTimeInterval(3600))
        showDate = true
    }

    private func updateReminder(_ status: Reminder.Status, date: Date? = nil) {
        store.setReminder(entry, status: status, date: date)
        Task { await store.sync() }
    }

    private func sendReply() {
        if store.reply(entry, text: reply, attachments: replyAttachments) {
            reply = ""
            replyAttachments = []
            Task { await store.sync() }
        }
    }

    private func play() {
        if audio?.isPlaying == true { audio?.stop(); playback = false; return }
        guard let id = entry.audioId else { return }
        Task {
            guard await store.downloadAudio(id) else { return }
            do {
                audio = try AVAudioPlayer(contentsOf: store.audioURL(id))
                playback = audio?.play() == true
                while audio?.isPlaying == true { try await Task.sleep(for: .milliseconds(200)) }
                playback = false
            } catch { store.notice = "回听失败。\(error.localizedDescription)" }
        }
    }
}

/// 静态元信息印记（浅底小圆角 R5 / 轻点文本），严格区别于实心松墨主按钮。
private struct ReadingChip: View {
    let text: String
    let strong: Bool

    var body: some View {
        if strong {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Palette.green.opacity(0.75))
                    .frame(width: 2.5, height: 10)
                Text(text)
                    .font(Palette.sans(11.5).weight(.medium))
                    .foregroundStyle(Palette.green)
            }
            .padding(.leading, 6)
            .padding(.trailing, 8)
            .frame(height: 22)
            .background(Palette.tagFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Palette.tagBorder, lineWidth: 1)
            )
        } else {
            HStack(spacing: 5) {
                Circle()
                    .fill(Palette.green.opacity(0.65))
                    .frame(width: 5.5, height: 5.5)
                Text(text)
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
            }
        }
    }
}

private struct AssessmentCard: View {
    let mark: Assessment

    private var color: Color {
        switch mark.tone {
        case 1: Palette.green
        case -1: Palette.orange
        default: Palette.ink
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(mark.label).font(Palette.sans(12.5)).foregroundStyle(Palette.muted)
                Spacer(minLength: 6)
                LevelDots(level: mark.level, color: color)
            }
            Text(mark.levelLabel).font(Palette.sans(15).weight(.semibold)).foregroundStyle(color)
            if !mark.reason.isEmpty {
                Text(mark.reason).font(Palette.sans(12.5)).foregroundStyle(Palette.muted)
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .background(mark.tone == -1 ? Palette.warm : Palette.parchment, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(mark.tone == -1 ? Palette.warmBorder : .clear, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

private struct LevelDots: View {
    let level: String
    let color: Color

    var body: some View {
        let filled = ["low": 1, "medium": 2, "high": 3][level] ?? 0
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { i in
                Circle().fill(i < filled ? color : Palette.line).frame(width: 6, height: 6)
            }
        }.accessibilityHidden(true)
    }
}

private struct SnapshotImageGroup: Identifiable {
    struct OcrChunk: Identifiable {
        let id: String
        let text: String
    }

    let id: String
    let label: String
    let description: String?
    let descriptionId: String?
    let ocrChunks: [OcrChunk]

    var anchorId: String { descriptionId ?? id }
    var totalOcrChars: Int { ocrChunks.reduce(0) { $0 + $1.text.count } }
    var shouldCollapseByDefault: Bool { totalOcrChars > 160 || ocrChunks.count > 2 }

    func containsAnchor(_ anchor: String?) -> Bool {
        guard let anchor else { return false }
        return anchor == id || anchor == descriptionId || ocrChunks.contains { $0.id == anchor }
    }

    func ocrContainsAnchor(_ anchor: String?) -> Bool {
        guard let anchor else { return false }
        return ocrChunks.contains { $0.id == anchor }
    }
}

private struct SnapshotImageCard: View {
    let group: SnapshotImageGroup
    let anchor: String?
    @State private var expanded: Bool

    init(group: SnapshotImageGroup, anchor: String?) {
        self.group = group
        self.anchor = anchor
        _expanded = State(initialValue: !group.shouldCollapseByDefault || group.ocrContainsAnchor(anchor))
    }

    var body: some View {
        let cardHighlighted = anchor == group.id || anchor == group.descriptionId
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "photo")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Palette.green)
                Text(group.label)
                    .font(Palette.sans(13).weight(.semibold))
                    .foregroundStyle(Palette.green)
                Spacer(minLength: 4)
                if !group.ocrChunks.isEmpty {
                    Text("图内文字 · 约 \(group.totalOcrChars) 字")
                        .font(Palette.sans(11))
                        .foregroundStyle(Palette.muted)
                }
            }

            if let desc = group.description, !desc.isEmpty {
                Text(desc)
                    .font(Palette.sans(14.5))
                    .foregroundStyle(Palette.ink)
                    .lineSpacing(6.5)
                    .textSelection(.enabled)
            }

            if !group.ocrChunks.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    if group.shouldCollapseByDefault {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "doc.text.viewfinder")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Palette.green)
                                Text(expanded ? "收起图中文字" : "展开图中文字（共 \(group.ocrChunks.count) 段 · 约 \(group.totalOcrChars) 字）")
                                    .font(Palette.sans(12.5).weight(.medium))
                                    .foregroundStyle(Palette.green)
                                Spacer(minLength: 4)
                                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Palette.muted)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointer()
                    } else {
                        Text("图中文字")
                            .font(Palette.sans(11.5).weight(.semibold))
                            .foregroundStyle(Palette.muted)
                            .padding(.horizontal, 12)
                            .padding(.top, 10)
                            .padding(.bottom, 4)
                    }

                    if expanded {
                        if group.shouldCollapseByDefault {
                            Rectangle()
                                .fill(Palette.line.opacity(0.65))
                                .frame(height: 1)
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(group.ocrChunks.enumerated()), id: \.offset) { _, chunk in
                                let chunkHighlighted = anchor == chunk.id
                                Text(chunk.text)
                                    .font(Palette.sans(13.5))
                                    .foregroundStyle(Palette.ink.opacity(0.92))
                                    .lineSpacing(6)
                                    .textSelection(.enabled)
                                    .padding(.horizontal, chunkHighlighted ? 8 : 0)
                                    .padding(.vertical, chunkHighlighted ? 5 : 0)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        chunkHighlighted ? Palette.selected : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    )
                                    .id(chunk.id)
                            }
                        }
                        .padding(12)
                    }
                }
                .background(Palette.paper.opacity(0.72), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Palette.line.opacity(0.65), lineWidth: 1)
                )
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (cardHighlighted ? Palette.selected : Palette.parchment.opacity(0.65)),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Palette.line.opacity(0.75), lineWidth: 1)
        )
        .onChange(of: anchor) { _, newAnchor in
            if group.ocrContainsAnchor(newAnchor) && !expanded {
                expanded = true
            }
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
            styledText(items.first?.content ?? text)
                .lineSpacing(9)
                .textSelection(.enabled)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items) { item in
                    if item.isBullet {
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            Text("·")
                                .font(Palette.sans(16).weight(.bold))
                                .foregroundStyle(Palette.green.opacity(0.85))
                                .frame(width: 10, alignment: .center)
                            styledText(item.content)
                                .lineSpacing(8)
                                .textSelection(.enabled)
                        }
                        .padding(.leading, 6)
                    } else {
                        styledText(item.content)
                            .lineSpacing(9)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func styledText(_ raw: String) -> Text {
        if let colon = raw.range(of: "：") {
            let lead = String(raw[..<colon.lowerBound])
            let tail = String(raw[colon.upperBound...])
            let cleanLead = lead.replacingOccurrences(of: #"^\d+[\.、]\s*"#, with: "", options: .regularExpression)
            if (2...12).contains(cleanLead.count),
               !lead.contains("，"), !lead.contains("。"), !tail.trimmingCharacters(in: .whitespaces).isEmpty {
                return Text(lead + "：")
                    .font(Palette.sans(16).weight(.semibold))
                    .foregroundStyle(Palette.ink)
                + Text(tail)
                    .font(Palette.sans(16))
                    .foregroundStyle(Palette.ink.opacity(0.92))
            }
        }
        return Text(raw)
            .font(Palette.sans(16))
            .foregroundStyle(Palette.ink.opacity(0.92))
    }
}
