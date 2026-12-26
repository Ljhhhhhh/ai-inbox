import AppKit
import AVFoundation
import SwiftUI

private struct DetailPopoverRow: View {
    let icon: String
    /// 分类行用类型图形代替系统图标。
    var glyph: Kind?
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
                Group {
                    if let glyph {
                        KindGlyph(glyph: glyph.glyph, color: Palette.kind(glyph), size: 15)
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(
                                disabled ? Palette.muted.opacity(0.5)
                                    : destructive ? Palette.rust
                                    : selected ? Palette.green : Palette.muted
                            )
                    }
                }
                .frame(width: 16)
                .padding(.top, subtitle == nil ? 0 : 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(Palette.sans(12.5).weight(selected ? .semibold : .regular))
                        .foregroundStyle(
                            disabled ? Palette.muted.opacity(0.55)
                                : destructive ? Palette.rust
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
    let onCopy: () -> Void
    let onArchive: () -> Void
    let onToggleRead: () -> Void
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
                DetailPopoverRow(icon: "doc.on.clipboard", title: "复制内容") {
                    open = false
                    onCopy()
                }
                if entry.isShareable {
                    DetailPopoverRow(icon: "photo", title: "分享海报…") {
                        open = false
                        SharePoster.preview(entry)
                    }
                    DetailPopoverRow(icon: "square.and.arrow.up", title: "分享文字…") {
                        open = false
                        ShareOut.present(entry.shareText())
                    }
                    DetailPopoverRow(icon: "doc.on.doc", title: "复制为 Markdown") {
                        open = false
                        ShareOut.copy(entry.shareText(markdown: true))
                    }
                }
                DetailPopoverRow(
                    icon: entry.archived ? "tray.and.arrow.up" : "archivebox",
                    title: entry.archived ? "移回收件箱" : "归档"
                ) {
                    open = false
                    onArchive()
                }
                if entry.canToggleRead {
                    DetailPopoverRow(
                        icon: entry.read == false ? "envelope.open" : "envelope.badge",
                        title: entry.read == false ? "标为已读" : "标为未读"
                    ) {
                        open = false
                        onToggleRead()
                    }
                }
                Rectangle()
                    .fill(Palette.line.opacity(0.55))
                    .frame(height: 1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                Text("调整类型")
                    .font(Palette.sans(11))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 9)
                    .padding(.top, 2)
                ForEach(Kind.allCases, id: \.self) { kind in
                    DetailPopoverRow(
                        icon: "",
                        glyph: kind,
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
    @State private var audio: AVAudioPlayer?
    /// 正在回听的录音。
    @State private var playingAudio: UUID?
    /// 每点一次「全部 N 项」加一。
    @State private var marksJump = 0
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
                                FailureLabel(failure.error ?? "此条记录同步失败，原文仍在本机。", size: 13)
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
                        if let proposals = entry.voiceProposals?.filter({ $0.status == "pending" }), !proposals.isEmpty {
                            ForEach(proposals) { proposal in
                                VoiceProposalCard(entry: entry, proposal: proposal) { targetId in
                                    store.open(targetId)
                                }
                            }
                        }
                        switch store.tab {
                        case .reading:
                            if entry.kind == .article && !entry.hasNothingToExtract { reading }
                            else if entry.kind == .task {
                                taskOriginal
                                reminder
                                if !Store.isClosed(entry) {
                                    TaskFollowupVoiceBar(entry: entry)
                                }
                                links
                            } else {
                                original(showHeading: true, showText: true)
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
                // macOS 上滚动区域默认不裁剪，正文会画到顶栏上。
                .clipped()
                .onChange(of: marksJump) { _, _ in
                    withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo("assessments", anchor: .top) }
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
            if let url = entry.sourceUrl, ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                ActionButton(title: "查看原文", icon: "arrow.up.right", face: .soft) { NSWorkspace.shared.open(url) }
                    .fixedSize()
                    .help(url.absoluteString)
            }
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
                    onCopy: { store.copyContent(entry) },
                    onArchive: { store.archive(entry); Task { await store.sync() } },
                    onToggleRead: { store.setRead(entry, entry.read == false); Task { await store.sync() } },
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
                    if selected { Rectangle().fill(Palette.green).frame(height: 2) }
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
        HStack(alignment: .top, spacing: 10) {
            KindTile(kind: entry.kind, glyph: entry.source == .voice ? .voice : entry.glyph)
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.displayTitle)
                    .font(Palette.sans(18).weight(.semibold))
                    .foregroundStyle(Palette.ink)
                    .lineSpacing(5)
                    .textSelection(.enabled)
                sourceLine
            }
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
                        KindGlyph(glyph: entry.glyph, color: Palette.kind(entry.kind), size: 19)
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
                        if let agent = entry.agentLabel {
                            Text("·")
                            Text(agent)
                        }
                        if store.isPending(entry.id) { pendingMark }
                    }
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 0)
            }
            Rectangle().fill(Palette.line.opacity(0.65)).frame(height: 1)
        }
    }

    private var pendingMark: some View { Text(store.everPaired ? "· 待同步" : "· 仅本机") }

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
            if entry.kind == .task {
                KindGlyph(glyph: entry.glyph, color: Palette.kind(entry.kind), size: 14)
                Text(entry.kind.label)
                Text("·")
            }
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
            if let agent = entry.agentLabel {
                Text("·")
                Text(agent)
            }
            if store.isPending(entry.id) { pendingMark }
            if let id = entry.audioId {
                let playing = playingAudio == id
                ActionButton(title: playing ? "停止回听" : "回听录音", icon: playing ? "stop.fill" : "play.fill", face: .quiet) { play(id) }
            }
        }
        .font(Palette.sans(12))
        .foregroundStyle(Palette.muted)
    }

    private func original(showHeading: Bool, showText: Bool) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            if showHeading {
                Text("原始记录").font(Palette.sans(14).weight(.semibold)).foregroundStyle(Palette.green)
            }
            if showText {
                Text(entry.originalText.isEmpty ? (entry.audioId != nil ? "语音原件见上方回听。" : "附件原件见下方。") : entry.originalText)
                    .font(Palette.sans(16)).lineSpacing(5).textSelection(.enabled)
            }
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
            if let supps = entry.supplements, !supps.isEmpty {
                Text("语音补充").font(Palette.sans(13).weight(.semibold)).foregroundStyle(Palette.green)
                ForEach(supps) { supp in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(supp.text).textSelection(.enabled)
                        Spacer()
                        if let srcId = supp.sourceItemId, store.entries.contains(where: { $0.id == srcId }) {
                            Button {
                                store.open(srcId)
                            } label: {
                                Text("回听补充录音")
                                    .font(Palette.sans(12))
                                    .foregroundStyle(Palette.green)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .pointer()
                        }
                    }
                }
            }
        }
    }

    /// 分类旁写最突出的几项判断，完整判断仍在下方。
    @ViewBuilder private func readingTags(_ reading: Reading) -> some View {
        let marks = reading.assessments ?? []
        if entry.categoryName != nil || !reading.judgment.isEmpty || !marks.isEmpty {
            TagFlow(spacing: 8) {
                if let category = entry.categoryName {
                    let active = store.categoryScope != nil
                    let count = store.categoryCount(category)
                    if active || count > 1 {
                        CategoryButton(text: category, active: active,
                                       help: active ? "返回\(store.listTitle)" : "看同类的 \(count) 篇文章") {
                            if active { store.closeCategory() } else { store.openCategory(category) }
                        }
                    } else {
                        CategoryChip(text: category)
                    }
                }
                if !reading.judgment.isEmpty { ReadingChip(text: reading.judgment).frame(minHeight: 22) }
                ForEach(Array(reading.highlights(3).enumerated()), id: \.offset) { _, mark in HighlightTag(mark: mark) }
                if !marks.isEmpty {
                    Button { marksJump += 1 } label: {
                        HStack(spacing: 3) {
                            Text("全部 \(marks.count) 项")
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        }
                        .font(Palette.sans(12))
                        .foregroundStyle(Palette.green)
                        .frame(height: 22)
                        .padding(.horizontal, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointer()
                }
            }
        }
    }

    @ViewBuilder private var reading: some View {
        if let reading = entry.reading {
            if entry.coverage == "partial" {
                Text(entry.partialCoverageNotice).foregroundStyle(Palette.badgeOrange)
            } else if let note = entry.extractionNote {
                Text(note).font(Palette.sans(13)).foregroundStyle(Palette.muted)
            }
            readingTags(reading)
            VStack(alignment: .leading, spacing: 10) {
                Text("内容提炼").font(Palette.sans(15).weight(.semibold)).foregroundStyle(Palette.green)
                Text(reading.summary).font(Palette.title(18)).lineSpacing(7).textSelection(.enabled)
            }
            if let points = reading.keyPoints, !points.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("要点").font(Palette.sans(15).weight(.semibold)).foregroundStyle(Palette.green)
                    ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(String(format: "%02d", index + 1)).font(Palette.title(15)).foregroundStyle(Palette.muted)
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
                .id("assessments")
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
                if entry.hasProcessingFailure, let error = entry.processingError {
                    FailureLabel(error, size: 15)
                } else {
                    if let note = entry.extractionNote {
                        Text(note)
                            .font(Palette.sans(14))
                            .foregroundStyle(entry.coverage == "partial" ? Palette.badgeOrange : Palette.muted)
                    }
                    Text(!store.connected ? "已存本机，连接服务器后可提炼。"
                         : entry.processingPending ? "等待取得正文与提炼结果。" : "当前只有已保存的原始内容。")
                        .font(Palette.sans(15)).foregroundStyle(Palette.muted)
                }
                HStack {
                    if store.connected {
                        ActionButton(title: entry.snapshotId == nil ? "重新提取" : "重新提炼", face: .line) {
                            store.requestAnalysis(entry, skill: .general)
                            Task { await store.sync() }
                        }.disabled(store.isProcessing(entry.id))
                    } else {
                        ActionButton(title: "连接服务器", face: .line) { store.openSettingsOverlay(tab: .sync) }
                    }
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
                ActionButton(title: "继续追问", face: entry.kind == .task ? .soft : .solid) { store.tab = .discussion }
                ActionButton(title: "复制内容", icon: "doc.on.doc", face: .quiet) { store.copyContent(entry) }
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
        if entry.kind != .article { original(showHeading: true, showText: true) }
        else if entry.paragraphs.isEmpty {
            Text(entry.snapshotId != nil ? "此设备尚未缓存原文全文。" : "当前没有已取得的原文快照。")
                .foregroundStyle(Palette.muted)
            if entry.snapshotId != nil {
                ActionButton(title: "载入原文快照") { Task { await store.loadDetails(entry.id) } }
            }
            original(showHeading: true, showText: true)
        } else {
            if entry.coverage == "partial" {
                HStack(spacing: 7) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 12.5))
                    Text(entry.partialCoverageNotice)
                        .font(Palette.sans(12.5))
                }
                .foregroundStyle(Palette.badgeOrange)
            } else if let note = entry.extractionNote {
                HStack(spacing: 7) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 12.5))
                    Text(note)
                        .font(Palette.sans(12.5))
                }
                .foregroundStyle(Palette.muted)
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
                        .fill(highlighted ? .clear : Palette.green)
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
        let reminderDraft = !store.isRecordConflict(entry.id)
        let summary = Store.reminderDraftSummary(conflict, server: entry)
        let (local, server) = store.conflictSides(entry)
        let redoRecord = local.kind != server.kind || local.title != server.title || local.bodyText != server.bodyText
            || local.archived != server.archived || (local.bookmarked ?? false) != (server.bookmarked ?? false)
        let redo = reminderDraft ? summary.redo : redoRecord ? "重做本机修改" : nil
        func body(_ text: String?) -> String { text.flatMap { $0.isEmpty ? nil : $0 } ?? "（空）" }
        // 本机有排队的提醒修改时，当前记录上显示的是它，不能当成服务器状态
        let reminderPending = store.library.intents.contains { $0.entryId == entry.id && Store.reminderChange($0) }
        let serverTask = entry.kind == .task && !reminderPending ? entry : server
        return VStack(alignment: .leading, spacing: 9) {
            if reminderDraft {
                Text("提醒冲突（已按服务器状态更新提醒）")
                Text("本机离线草稿 · \(summary.draft)")
                Text("服务器当前状态 · \(summary.server)")
                if let message = conflict.reminderConflict { Text(message).foregroundStyle(Palette.muted) }
            } else {
                Text("这条记录在另一台设备上改过。")
                Text("本机修改 · \(local.kind.label) · \(local.archived ? "归档" : "收件箱")")
                Text("服务器版本 · \(server.kind.label) · \(server.archived ? "归档" : "收件箱")\(server.kind == .task ? " · " + Store.serverState(serverTask) : "")")
                if local.title != server.title {
                    Text("本机标题 · \(local.title)").lineLimit(2)
                    Text("服务器标题 · \(server.title)").lineLimit(2)
                }
                if local.bodyText != server.bodyText {
                    Text("本机正文 · \(body(local.bodyText))").lineLimit(3)
                    Text("服务器正文 · \(body(server.bodyText))").lineLimit(3)
                }
                Text("选好之前，之后改的类型、归档和提醒只存本机。").foregroundStyle(Palette.muted)
            }
            HStack {
                ActionButton(title: "采用服务器版本") { store.resolve(entry.id, useLocal: false); Task { await store.sync() } }
                if let redo {
                    ActionButton(title: redo) { store.resolve(entry.id, useLocal: true); Task { await store.sync() } }
                }
            }
        }.padding(12).background(Palette.selected, in: RoundedRectangle(cornerRadius: 8))
    }

    private var reminder: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let card = reminderPresentation(now: context.date)
            VStack(alignment: .leading, spacing: 20) {
                ReminderCard(card: card, confirmEnabled: (entry.reminder?.date ?? .distantPast) > context.date, perform: perform)
                    .popover(isPresented: $showDate, arrowEdge: .trailing) {
                        ReminderPickerSheet(title: entry.displayTitle, existing: entry.reminder?.date,
                                            confirm: { updateReminder(.scheduled, date: $0); showDate = false },
                                            remove: entry.reminder?.status == .scheduled
                                                ? { updateReminder(.undated); showDate = false } : nil)
                    }
                if let history = entry.reminder?.history, !history.isEmpty {
                    ReminderHistory(lines: history)
                }
            }
        }
    }

    private func reminderPresentation(now: Date) -> ReminderPresentation {
        let paired = store.library.settings.serverId != nil
        let local = Store.notificationKey(entry).flatMap { store.library.notifiedPlans[$0] }
        return .make(reminder: entry.reminder, fallbackTimezone: entry.timezone, paired: paired,
                     pendingSync: paired && store.library.intents.contains { $0.entryId == entry.id && Store.reminderChange($0) },
                     setupState: paired ? entry.reminder?.setupState : local, now: now)
    }

    private func perform(_ action: ReminderPresentation.Action) {
        switch action {
        case .confirm:
            if let date = entry.reminder?.date { updateReminder(.scheduled, date: date) }
        case .change, .pick, .add: showDate = true
        case .dismiss, .cancel: updateReminder(.undated)
        case .complete: updateReminder(.completed)
        case .snooze: updateReminder(.scheduled, date: Date().addingTimeInterval(3600))
        }
    }

    /// 待办：标题之外还有内容时才接在标题下，不加小标题；没有内容时整块不占位。
    static func taskOriginalHasExtras(_ entry: Entry) -> Bool {
        entry.attachments?.contains { $0.kind != "audio" } == true
            || entry.originalBeforeCorrection != nil || entry.serverTranscription != nil
            || entry.captureNotes?.isEmpty == false
            || entry.supplements?.isEmpty == false
            || entry.bodyText.map { !$0.isEmpty && $0 != entry.originalText } == true
    }

    @ViewBuilder private var taskOriginal: some View {
        let typed = entry.originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        let showText = !typed.isEmpty && typed != entry.displayTitle
        if showText || Self.taskOriginalHasExtras(entry) { original(showHeading: false, showText: showText) }
    }

    private var discussion: some View {
        VStack(alignment: .leading, spacing: 14) {
            if entry.messages.isEmpty {
                Text(entry.skill == .general ? "可以围绕这条记录提问，或在右上角选择一个 Skill 开始深挖。" : "已选择 \(entry.skill.label)。")
                    .font(Palette.sans(13.5))
                    .foregroundStyle(Palette.muted)
                if waitingForReply {
                    Text(store.connected ? "等待同步或生成…" : "已存本机，连接服务器后自动发送。").font(Palette.sans(13)).foregroundStyle(Palette.muted)
                } else if entry.skill == .general && reply.isEmpty && replyAttachments.isEmpty {
                    promptSuggestions
                }
            }
            ForEach(entry.messages) { message in
                Group {
                    if message.role == .user { ownMessage(message) } else { assistantMessage(message) }
                }
                .id("message-\(message.id.uuidString)")
            }
            if hasOfflineQueuedReply, !(entry.messages.last?.role == .assistant && (entry.messages.last?.text.isEmpty ?? true)) {
                HStack(spacing: 10) {
                    Image(systemName: "clock")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted)
                    Text("已存本机，连接服务器后自动发送")
                        .font(Palette.sans(13))
                        .foregroundStyle(Palette.muted)
                    Spacer()
                    ActionButton(title: "连接服务器", face: .line) { store.navigate(.settings) }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Palette.parchment, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            Color.clear.frame(height: 1).id("thread-end")
        }
    }

    /// 点了只填进输入框，要不要发由用户决定。
    private var promptSuggestions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("可以这样问")
                .font(Palette.sans(11.5).weight(.semibold))
                .foregroundStyle(Palette.muted)
            ForEach(DiscussionPrompts.questions(for: entry.kind), id: \.self) { question in
                Button {
                    reply = question
                    composerFocused = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Palette.green)
                        Text(question)
                            .font(Palette.sans(13))
                            .foregroundStyle(Palette.ink)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .pointer()
            }
        }
    }

    /// 我的消息靠右、松绿底；附件沿用自己的浅色卡片，放在气泡下面。
    private func ownMessage(_ message: Message) -> some View {
        let voices = message.attachments?.filter { $0.kind == "audio" } ?? []
        let others = message.attachments?.filter { $0.kind != "audio" } ?? []
        return HStack(spacing: 0) {
            Spacer(minLength: 72)
            VStack(alignment: .trailing, spacing: 8) {
                if !message.text.isEmpty || !voices.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(voices) { voice in
                            let playing = playingAudio == voice.id
                            Button { play(voice.id) } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: playing ? "stop.fill" : "play.fill")
                                    Text(playing ? "停止回听" : "回听语音")
                                }
                                .font(Palette.sans(12.5).weight(.semibold))
                                .foregroundStyle(Palette.onGreen)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .pointer()
                        }
                        if !message.text.isEmpty {
                            Text(message.text)
                                .font(Palette.sans(14.5))
                                .lineSpacing(6)
                                .foregroundStyle(Palette.onGreen)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(Palette.green, in: UnevenRoundedRectangle(
                        topLeadingRadius: 16, bottomLeadingRadius: 16, bottomTrailingRadius: 16, topTrailingRadius: 6, style: .continuous))
                }
                if !others.isEmpty {
                    AttachmentsGalleryView(attachments: others, store: store)
                        .frame(maxWidth: 360)
                }
                if let error = message.error {
                    FailureLabel(error, size: 12)
                }
                if message.status == "failed" || message.status == "cancelled" {
                    ActionButton(title: "重试回复", face: .line) { store.retryMessage(message, entry: entry) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("我")
    }

    /// 拾页的回复靠左、浅底。
    private func assistantMessage(_ message: Message) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                BrandMark(size: 14)
                Text(message.skill == .general ? "拾页" : "拾页 · \(message.skill.label)")
                    .font(Palette.sans(12).weight(.semibold))
                    .foregroundStyle(Palette.green)
            }
            if message.text.isEmpty && (message.attachments?.isEmpty ?? true) {
                if message.status == "failed" {
                    Text("这次回复失败。")
                        .font(Palette.sans(14.5))
                        .foregroundStyle(Palette.muted)
                } else if store.api == nil {
                    HStack(spacing: 10) {
                        Text("已存本机，连接服务器后自动发送")
                            .font(Palette.sans(13.5))
                            .foregroundStyle(Palette.muted)
                        ActionButton(title: "连接服务器", face: .line) { store.navigate(.settings) }
                    }
                } else {
                    Text("正在思考…")
                        .font(Palette.sans(14.5))
                        .foregroundStyle(Palette.muted)
                }
            } else if !message.text.isEmpty {
                FormattedMessageView(text: message.text)
            }
            if let atts = message.attachments?.filter({ $0.kind != "audio" }), !atts.isEmpty {
                AttachmentsGalleryView(attachments: atts, store: store)
            }
            if let error = message.error {
                FailureLabel(error, size: 12)
            }
            ForEach(message.citations ?? []) { citation in
                ActionButton(title: citation.source + " · " + citation.title, icon: "arrow.right", face: .quiet) {
                    store.open(citation.entryId, tab: .snapshot, anchor: citation.paragraphId)
                }
            }
            if message.status == "failed" || message.status == "cancelled" {
                ActionButton(title: "重试回复", face: .line) { store.retryMessage(message, entry: entry) }
            }
            if !message.text.isEmpty {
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
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(message.status == "failed" ? Palette.warm : Palette.parchment, in: UnevenRoundedRectangle(
            topLeadingRadius: 6, bottomLeadingRadius: 16, bottomTrailingRadius: 16, topTrailingRadius: 16, style: .continuous))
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

    private func play(_ id: UUID) {
        let stopping = playingAudio == id
        audio?.stop()
        playingAudio = nil
        if stopping { return }
        Task {
            guard await store.downloadAudio(id) else { return }
            do {
                let player = try AVAudioPlayer(contentsOf: store.audioURL(id))
                audio?.stop()
                audio = player
                guard player.play() else { return }
                playingAudio = id
                while player.isPlaying { try await Task.sleep(for: .milliseconds(200)) }
                if audio === player { playingAudio = nil }
            } catch { store.notice = "回听失败。\(error.localizedDescription)" }
        }
    }
}

/// 分类只是归档信息，样式要和带圆点的判断亮点分得开。
private struct CategoryChip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Palette.sans(11.5))
            .foregroundStyle(Palette.muted)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Palette.parchment, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// 还有别的同类文章时，点分类在左侧列出它们；再点一次返回。
private struct CategoryButton: View {
    let text: String
    let active: Bool
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(text).font(Palette.sans(11.5).weight(active ? .semibold : .medium))
                Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .semibold))
            }
            .foregroundStyle(Palette.green)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(active || hovering ? Palette.selected : Palette.parchment,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer()
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel("分类：" + text)
        .accessibilityHint(help)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// 总评：轻点文本，不带底色。
private struct ReadingChip: View {
    let text: String

    var body: some View {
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

/// 标题下的亮点：负面锈红，优点松绿。
private struct HighlightTag: View {
    let mark: Assessment

    var body: some View {
        let negative = mark.tone < 0
        HStack(spacing: 5) {
            Circle().fill(negative ? Palette.rust : Palette.green).frame(width: 5.5, height: 5.5)
            Text(mark.levelLabel)
                .font(Palette.sans(11.5).weight(.medium))
                .foregroundStyle(negative ? Palette.rust : Palette.green)
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(negative ? Palette.warm : Palette.tagFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
            .strokeBorder(negative ? Palette.warmBorder : Palette.tagBorder, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(mark.label)：\(mark.levelLabel)")
    }
}

/// 标签放不下时换行。
private struct TagFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(width: bounds.width, subviews: subviews).frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var origin = CGPoint.zero
        var rowHeight: CGFloat = 0
        var used: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if origin.x > 0 && origin.x + size.width > width {
                origin = CGPoint(x: 0, y: origin.y + rowHeight + spacing)
                rowHeight = 0
            }
            frames.append(CGRect(origin: origin, size: size))
            origin.x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            used = max(used, origin.x - spacing)
        }
        return (frames, CGSize(width: used, height: origin.y + rowHeight))
    }
}

private struct AssessmentCard: View {
    let mark: Assessment

    private var color: Color {
        switch mark.tone {
        case 1: Palette.green
        case -1: Palette.rust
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
