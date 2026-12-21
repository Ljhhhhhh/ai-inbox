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
        .disabled(disabled)
        .onHover { hovering = $0 }
        .pointer()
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
                        } else {
                            sourceLine
                            Text(entry.title)
                                .font(Palette.title(28))
                                .foregroundStyle(Palette.green)
                                .lineSpacing(4)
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
                    .padding(.horizontal, 32).padding(.vertical, 24)
                    .frame(maxWidth: .infinity, alignment: .center)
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
        HStack(spacing: 16) {
            if entry.kind == .article {
                ForEach(Store.DetailTab.allCases, id: \.self) { tab in
                    Button(tab.rawValue) { store.anchor = nil; store.tab = tab }
                        .buttonStyle(PaperStyle(face: .tab, selected: tab == store.tab))
                        .accessibilityAddTraits(tab == store.tab ? .isSelected : [])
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
                ActionButton(title: entry.bookmarked == true ? "取消书签" : "添加书签",
                             icon: entry.bookmarked == true ? "bookmark.fill" : "bookmark", face: .quiet) {
                    store.toggleBookmark(entry)
                    Task { await store.sync() }
                }.labelStyle(.iconOnly)
                RecordActionsPopover(
                    entry: entry,
                    onArchive: { store.archive(entry); Task { await store.sync() } },
                    onCorrectKind: { kind in store.correctKind(entry, kind); Task { await store.sync() } },
                    onDelete: { showDelete = true }
                )
            }
        }
        .padding(.horizontal, 24)
        .frame(height: 54)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 1) }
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

    private var sourceLine: some View {
        HStack(spacing: 8) {
            if let site = entry.siteName { Text(site) }
            Text(entry.source.label)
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
            VStack(alignment: .leading, spacing: 10) {
                Text(reading.judgment).font(Palette.sans(17).weight(.semibold))
                Text(reading.reason).font(Palette.sans(14)).lineSpacing(5).textSelection(.enabled)
            }.foregroundStyle(Palette.green).padding(.leading, 16)
                .overlay(alignment: .leading) { Rectangle().fill(Palette.orange).frame(width: 3) }
            if entry.coverage == "partial" {
                Text("仅读到部分正文。以下内容基于已取得的片段。").foregroundStyle(Palette.orange)
            }
            Rectangle().fill(Palette.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 10) {
                Text("内容提炼").font(Palette.sans(15).weight(.semibold)).foregroundStyle(Palette.green)
                Text(reading.summary).font(Palette.title(18)).lineSpacing(7).textSelection(.enabled)
            }
            if !reading.recommendations.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("推荐段落").font(Palette.sans(15).weight(.semibold)).foregroundStyle(Palette.green)
                    ForEach(Array(reading.recommendations.enumerated()), id: \.offset) { _, rec in
                        let paragraph = entry.paragraphs.first { $0.id == rec.paragraphId }
                        Button {
                            store.tab = .snapshot
                            store.anchor = rec.paragraphId
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 14) {
                                if let section = paragraph?.sectionIndex ?? Int(rec.paragraphId) {
                                    Text(String(format: "%02d", section)).font(Palette.title(16)).foregroundStyle(Palette.orange)
                                }
                                Text(paragraph?.title ?? "原文段落")
                                    .fontWeight(.semibold).frame(width: 124, alignment: .leading)
                                Text(rec.reason).foregroundStyle(Palette.muted)
                                Spacer(minLength: 4)
                                Image(systemName: "arrow.right")
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(PaperStyle(face: .row))
                    }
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
                    if entry.snapshotId != nil || !entry.paragraphs.isEmpty {
                        ActionButton(title: "阅读已取得的原文", face: .quiet) { store.tab = .snapshot }
                    }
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
            if entry.coverage == "partial" { Text("以下仅为已取得的部分正文。").foregroundStyle(Palette.orange) }
            ForEach(entry.paragraphs) { paragraph in
                VStack(alignment: .leading, spacing: 9) {
                    Text(paragraph.title).font(Palette.sans(13).weight(.semibold)).foregroundStyle(Palette.muted)
                    Text(paragraph.text).font(Palette.title(18)).lineSpacing(8).textSelection(.enabled)
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(store.anchor == paragraph.id ? Palette.selected : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .id(paragraph.id)
            }
        }
        links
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
