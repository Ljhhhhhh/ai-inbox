import AppKit
import SwiftUI

/// 问法的界面名称。协议里的值不变。
extension Skill {
    var askLabel: String {
        switch self {
        case .general: "直接回答"
        case .grillMe: "挑毛病"
        case .feasibility: "算算可不可行"
        }
    }
}

extension Kind {
    var askPlaceholder: String {
        switch self {
        case .article: "接着问这篇"
        case .idea: "接着想，或者问一句"
        case .task, .note: "问问这条记录"
        }
    }
}

extension DetailView {
    static let attachmentLimit = 20

    private var draft: DetailDrafts.Reply { drafts.replies[entry.id] ?? .init() }

    private var draftText: Binding<String> {
        Binding(get: { drafts.replies[entry.id]?.text ?? "" }, set: { drafts.replies[entry.id, default: .init()].text = $0 })
    }

    private var draftAttachments: Binding<[Attachment]> {
        Binding(get: { drafts.replies[entry.id]?.attachments ?? [] },
                set: { drafts.replies[entry.id, default: .init()].attachments = $0 })
    }

    var canSendReply: Bool {
        (!draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.attachments.isEmpty)
            && !waitingForReply && !readOnly
    }

    // MARK: - 对话

    var discussion: some View {
        VStack(alignment: .leading, spacing: 22) {
            if entry.messages.isEmpty { emptyDiscussion }
            ForEach(entry.messages) { message in
                Group {
                    if message.role == .user { ownMessage(message) } else { assistantMessage(message) }
                }
                .anchorHighlight(store.anchor == "message-\(message.id.uuidString)")
                .id("message-\(message.id.uuidString)")
            }
            replyState
            Color.clear.frame(height: 1).id("thread-end")
        }
    }

    @ViewBuilder private var emptyDiscussion: some View {
        VStack(spacing: 4) {
            Text("还没聊过这一条").font(.ui(18, .semibold))
            Text(entry.skill == .general ? "写一句就开始，不会改动原来的记录" : "这次用「\(entry.skill.askLabel)」")
                .font(.ui(13)).foregroundStyle(Palette.sub)
            if entry.skill == .general && draft.text.isEmpty && draft.attachments.isEmpty && !waitingForReply && !hasOfflineQueuedReply {
                // 点了只填进输入框，要不要发由用户决定。
                TagFlow(spacing: 8) {
                    ForEach(DiscussionPrompts.questions(for: entry.kind), id: \.self) { question in
                        Button(question) {
                            draftText.wrappedValue = question
                            composerFocused = true
                        }
                        .buttonStyle(ChipStyle())
                    }
                }
                .padding(.top, 12)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 90)
    }

    /// 这句发出去之后到回答写出来之间的情况。
    @ViewBuilder private var replyState: some View {
        let placeholder = entry.messages.last.map { $0.role == .assistant && $0.text.isEmpty } ?? false
        if hasOfflineQueuedReply {
            if !placeholder {
                StateCard(icon: .clock, title: "已存本机，连接服务器后自动发送", tone: .field) {
                    ActionButton(title: "连接服务器", face: .mint, height: .small) { store.openSettingsOverlay(tab: .sync) }
                }
            }
        } else if let failure = store.library.failedIntents.first(where: { $0.entryId == entry.id && $0.action == .reply }) {
            StateCard(icon: .warn, title: "这句没有发出去", detail: (failure.error ?? "发送失败。") + "\n问题还在这台 Mac。", tone: .err) {
                ActionButton(title: "再试一次", icon: .sync, face: .mint, height: .small) { store.retryHeld(failure.id) }
                    .disabled(readOnly)
            }
        } else if waitingForReply && !placeholder {
            thinking(store.isProcessing(entry.id) ? "已存本机，正在发送" : "正在想")
        }
    }

    private func thinking(_ text: String) -> some View {
        HStack(spacing: 8) {
            WaveSpinner()
            Text(text).font(.ui(13)).foregroundStyle(Palette.sub)
        }
        .accessibilityElement(children: .combine)
    }

    /// 我的消息靠右、浅绿底；附件放在气泡下面。
    private func ownMessage(_ message: Message) -> some View {
        let voices = message.attachments?.filter { $0.kind == "audio" } ?? []
        let others = message.attachments?.filter { $0.kind != "audio" } ?? []
        return HStack(spacing: 0) {
            Spacer(minLength: 72)
            VStack(alignment: .trailing, spacing: 8) {
                ForEach(voices) { voice in
                    AudioBar(id: voice.id, store: store, playback: playback).frame(maxWidth: 360)
                }
                if !message.text.isEmpty {
                    Text(message.text).textSelection(.enabled).chatBubble()
                }
                if !others.isEmpty {
                    AttachmentsGalleryView(attachments: others, store: store).frame(maxWidth: 360)
                }
                if message.status == "failed" || message.status == "cancelled" {
                    stopped(message)
                } else if let error = message.error {
                    FailureLabel(error, size: 12)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("我")
    }

    /// 回答直接写在纸上。
    private func assistantMessage(_ message: Message) -> some View {
        let atts = message.attachments?.filter { $0.kind != "audio" } ?? []
        let empty = message.text.isEmpty && (message.attachments?.isEmpty ?? true)
        let ended = message.status == "failed" || message.status == "cancelled"
        return VStack(alignment: .leading, spacing: 10) {
            if message.skill != .general {
                Text(message.skill.askLabel).font(.ui(12, .semibold)).foregroundStyle(Palette.sub)
            }
            if empty && !ended {
                if store.api == nil {
                    StateCard(icon: .clock, title: "已存本机，连接服务器后自动发送", tone: .field) {
                        ActionButton(title: "连接服务器", face: .mint, height: .small) { store.openSettingsOverlay(tab: .sync) }
                    }
                } else {
                    thinking("正在想")
                }
            } else if !message.text.isEmpty {
                FormattedMessageView(text: message.text)
            }
            if !atts.isEmpty { AttachmentsGalleryView(attachments: atts, store: store) }
            if ended {
                stopped(message)
            } else if let error = message.error {
                FailureLabel(error, size: 12)
            }
            if let citations = message.citations, !citations.isEmpty {
                TagFlow(spacing: 8) {
                    ForEach(citations) { citation in
                        Button {
                            if !store.openDetailCitation(citation, returnTo: store.returnContext) {
                                store.notice = "这条引用在本机不可用。"
                            }
                        } label: {
                            HStack(spacing: 6) {
                                LineIcon(.book, size: 14, weight: 2)
                                Text(citation.title).lineLimit(1).frame(maxWidth: 260).fixedSize()
                            }
                        }
                        .buttonStyle(ChipStyle())
                        .help("\(citation.source)：\(citation.quote)")
                        .accessibilityLabel("引用：\(citation.source)，\(citation.title)")
                    }
                }
            }
            if !message.text.isEmpty {
                HStack(spacing: 2) {
                    ActionButton(title: copiedMessageId == message.id ? "已复制" : "复制",
                                 icon: copiedMessageId == message.id ? .tick : .copy, face: .quiet, height: .small) {
                        copy(message.text)
                        copiedMessageId = message.id
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            if copiedMessageId == message.id { copiedMessageId = nil }
                        }
                    }
                    ActionButton(title: "精选摘录", icon: .lib, face: .quiet, height: .small) {
                        store.stageExcerpt(text: message.text, citations: [Citation(entryId: entry.id,
                            paragraphId: "message-\(message.id.uuidString)", title: entry.title, source: "本条对话", quote: message.text)])
                    }
                }
                .padding(.leading, -11)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("回答")
    }

    /// 没答上来或停下了：问题还在，给出重试和改问两条路。
    private func stopped(_ message: Message) -> some View {
        let failed = message.status == "failed"
        return StateCard(icon: failed ? .warn : .stop, title: failed ? "没有答上来" : "这次回答停下了",
                         detail: message.error ?? (failed ? "服务器没有返回回答，你的问题还在。" : nil),
                         tone: failed ? .err : .field) {
            ActionButton(title: "再试一次", icon: .sync, face: .mint, height: .small) { store.retryMessage(message, entry: entry) }
                .disabled(readOnly)
            if let question = question(for: message), draft.text.isEmpty {
                ActionButton(title: "改一改再问", face: .quiet, height: .small) {
                    draftText.wrappedValue = question
                    composerFocused = true
                }
            }
        }
    }

    private func question(for message: Message) -> String? {
        guard let index = entry.messages.firstIndex(where: { $0.id == message.id }) else { return nil }
        let text = entry.messages[...index].last { $0.role == .user }?.text ?? ""
        return text.isEmpty ? nil : text
    }

    // MARK: - 输入区

    /// 提炼和记录页底下的入口，点了进对话。不用真输入框，免得抢走列表的方向键。
    var askBar: some View {
        let text = draft.text
        let shape = Capsule(style: .circular)
        return Button {
            drafts.focusComposer = true
            store.tab = .discussion
        } label: {
            HStack(spacing: 10) {
                Text(text.isEmpty ? entry.kind.askPlaceholder : text)
                    .font(.ui(14)).lineLimit(1)
                    .foregroundStyle(text.isEmpty ? Palette.hint : Palette.ink)
                Spacer(minLength: 0)
                if !text.isEmpty { Text("草稿").font(.ui(12, .semibold)).foregroundStyle(Palette.teal) }
                LineIcon(.send, weight: 2).foregroundStyle(Palette.hint)
                    .frame(width: 34, height: 34).background(Palette.field, in: Circle())
            }
            .padding(.leading, 18).padding(.trailing, 5).padding(.vertical, 5)
            .background(shape.fill(Palette.raised).shadow(color: Palette.shadow.opacity(0.6), radius: 9, y: 6))
            .overlay { shape.strokeBorder(Palette.stroke, lineWidth: 1) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointer()
        .modifier(FocusRing(shape: shape))
        .accessibilityLabel(entry.kind.askPlaceholder)
        .modifier(BottomColumn())
    }

    var composer: some View {
        // 单行时高 44，半径等于半高，必须用圆弧。
        let shape = RoundedRectangle(cornerRadius: 22, style: .circular)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom, spacing: 6) {
                TextField(composerDropTargeted ? "松手就加到这条消息" : entry.kind.askPlaceholder, text: draftText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.writing(14))
                    .lineLimit(1...5)
                    .focused($composerFocused)
                    .padding(.vertical, 8)
                    .background(DiscussionKeyBridge(isActive: composerFocused) {
                        if canSendReply { sendReply() }
                    })
                    .accessibilityIdentifier("discussion-input")
                IconButton(icon: .plus, help: "添加图片或文件") {
                    let added = MediaImport.pickFiles(into: store, maxRemaining: max(0, Self.attachmentLimit - draft.attachments.count))
                    draftAttachments.wrappedValue.append(contentsOf: added)
                }
                .disabled(waitingForReply || readOnly)
                .padding(.bottom, 2)
                SkillPicker(active: entry.skill, waiting: waitingForReply) { skill in
                    if skill == .general {
                        store.stopSkill(entry)
                    } else {
                        store.requestAnalysis(entry, skill: skill)
                        Task { await store.sync() }
                    }
                }
                .padding(.bottom, 3)
                sendButton
            }
            .padding(.leading, 18).padding(.trailing, 5).padding(.vertical, 5)
            .background(shape.fill(Palette.raised).shadow(color: Palette.shadow.opacity(0.6), radius: 9, y: 6))
            .overlay {
                shape.strokeBorder(composerDropTargeted || composerFocused ? Palette.teal : Palette.stroke,
                                   lineWidth: composerDropTargeted ? 2 : 1)
            }
            if !draft.attachments.isEmpty {
                DraftAttachmentsStrip(attachments: draftAttachments, store: store)
            }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $composerDropTargeted) { providers in
            let id = entry.id
            return MediaImport.handleDrop(providers: providers, into: store,
                                          maxRemaining: max(0, Self.attachmentLimit - draft.attachments.count)) { added in
                DetailDrafts.shared.replies[id, default: .init()].attachments.append(contentsOf: added)
            }
        }
        .modifier(BottomColumn())
        .onAppear {
            guard drafts.focusComposer else { return }
            drafts.focusComposer = false
            DispatchQueue.main.async { composerFocused = true }
        }
    }

    private var sendButton: some View {
        Button(action: sendReply) {
            LineIcon(.send, weight: 2)
                .foregroundStyle(canSendReply ? Palette.onFill : Palette.hint)
                .frame(width: 34, height: 34)
                .background(canSendReply ? Palette.fill : Palette.field, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .pointer()
        .disabled(!canSendReply)
        .modifier(FocusRing(shape: Circle()))
        .help(waitingForReply ? "等这次回答完再发" : "发送追问（回车发送，Shift 加回车换行）")
        .accessibilityLabel("发送追问")
    }

    /// 本机写成功才清空草稿。
    func sendReply() {
        let value = draft
        if store.reply(entry, text: value.text, attachments: value.attachments) {
            drafts.replies[entry.id] = nil
            Task { await store.sync() }
        }
    }
}

/// 底部输入区和正文同一栏宽。
private struct BottomColumn: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: 640)
            .padding(.horizontal, 44)
            .padding(.top, 8).padding(.bottom, 18)
            .frame(maxWidth: .infinity)
    }
}

/// 「换个问法」：直接回答、挑毛病、算算可不可行。
private struct SkillPicker: View {
    let active: Skill
    let waiting: Bool
    let onSelect: (Skill) -> Void
    @State private var open = false

    var body: some View {
        TrailingIconButton(title: active == .general ? "换个问法" : active.askLabel, icon: .up,
                           face: active == .general ? .quiet : .mint) { open.toggle() }
            .help("换个问法")
            .accessibilityValue(active.askLabel)
            .popover(isPresented: $open, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 0) {
                    row(.general, .chat)
                    row(.grillMe, .judge).disabled(waiting)
                    row(.feasibility, .bulb).disabled(waiting)
                    Text("挑毛病：一次只问你一个问题，帮你把想法说清楚。\n算算可不可行：拆开看价值、约束和怎么验证。")
                        .font(.ui(12)).lineSpacing(3).foregroundStyle(Palette.sub)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                }
                .padding(6)
                .frame(width: 272)
                .background(Palette.raised)
            }
    }

    private func row(_ skill: Skill, _ icon: Icon) -> some View {
        MenuRow(icon: icon, title: skill.askLabel, key: skill == active ? "✓" : nil) {
            open = false
            if skill != active { onSelect(skill) }
        }
        .accessibilityAddTraits(skill == active ? .isSelected : [])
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

struct FormattedMessageView: View {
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
                            .font(.ui(15.5, .semibold))
                            .foregroundStyle(Palette.teal)
                            .frame(minWidth: 14, alignment: .leading)
                    }
                    renderedLine(leadLabel: block.leadLabel, content: block.content)
                        .readingText()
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
            lead.font = Font.ui(15.5, .semibold)
            lead.foregroundColor = Palette.teal
            return Text(lead + bodyAttr)
        }
        return Text(bodyAttr)
    }
}

