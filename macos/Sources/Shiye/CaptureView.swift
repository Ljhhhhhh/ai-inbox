import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class CaptureDraft: ObservableObject {
    @Published var text = ""
    @Published var thoughtful = false
    /// 用户亲自选的类型；没选过时为空，按内容决定。
    @Published var chosenKind: Kind?
    @Published var attachments: [Attachment] = []
    @Published private(set) var clearedBlank = false
    /// 待办的提醒时间：默认按文字识别，手动选过后以手动为准。
    @Published var reminder = ReminderChoice.auto

    func reminderDate(now: Date, calendar: Calendar) -> Date? {
        switch reminder {
        case .auto: Entry.proposedDate(in: text, now: now, calendar: calendar)
        case .off: nil
        case .manual(let date): date
        }
    }

    /// 现在发出会存成的类型。
    var kind: Kind { chosenKind ?? Entry.defaultKind(for: text) }
    /// 因为有链接而归为「阅读」，不是用户选的。
    var isAutoReading: Bool { chosenKind == nil && kind == .article }
    /// 「阅读」会自动提炼，待办和笔记不思考，只有想法可以选「保存并思考」。
    var offersThinking: Bool { kind == .idea }

    private var isBlank: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty
    }

    /// 从带类型的入口打开。已有草稿时原样保留，只在用户没选过类型时补上。
    func begin(_ kind: Kind, link: String?, hasAudio: Bool) {
        guard isBlank, !hasAudio else {
            if chosenKind == nil, kind != .article { chosenKind = kind }
            return
        }
        chosenKind = kind
        if kind == .article, let link { updateText(link) }
    }

    var keepBlankBody: Bool {
        clearedBlank && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func updateText(_ next: String) {
        guard next != text else { return }
        let wasNonBlank = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let nextBlank = next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        text = next
        if !nextBlank { clearedBlank = false }
        else if wasNonBlank { clearedBlank = true }
    }

    func appendTranscript(_ transcript: String) {
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if text.isEmpty { text = transcript }
        else { text += "\n" + transcript }
        clearedBlank = false
    }

    func resetClearingIfBlank() {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            clearedBlank = false
        }
    }

    func reset() {
        text = ""
        thoughtful = false
        chosenKind = nil
        attachments = []
        clearedBlank = false
        reminder = .auto
    }
}

enum ReminderChoice: Equatable {
    case auto, off
    case manual(Date)
}

private struct CaptureEditorBridge: NSViewRepresentable {
    var onSubmit: () -> Void
    var onPasteImage: (NSImage) -> Bool
    /// 仅书写页提供：Esc 离开。同时表示本视图与列表、浮层同处一个窗口。
    var onCancel: (() -> Void)?
    var enabled = true

    func makeCoordinator() -> Coordinator { Coordinator(onSubmit: onSubmit, onPasteImage: onPasteImage) }

    func makeNSView(context: Context) -> BridgeView {
        context.coordinator.onCancel = onCancel
        context.coordinator.enabled = enabled
        let view = BridgeView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        context.coordinator.onSubmit = onSubmit
        context.coordinator.onPasteImage = onPasteImage
        context.coordinator.onCancel = onCancel
        context.coordinator.enabled = enabled
        nsView.coordinator = context.coordinator
        nsView.configureScrollViews()
    }

    final class Coordinator {
        var onSubmit: () -> Void
        var onPasteImage: (NSImage) -> Bool
        var onCancel: (() -> Void)?
        var enabled = true
        init(onSubmit: @escaping () -> Void, onPasteImage: @escaping (NSImage) -> Bool) {
            self.onSubmit = onSubmit
            self.onPasteImage = onPasteImage
        }
    }

    final class BridgeView: NSView {
        weak var coordinator: Coordinator?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            configureScrollViews()
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let win = self.window, event.window === win,
                      self.coordinator?.enabled == true else { return event }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let textView = win.firstResponder as? NSTextView
                if let cancel = self.coordinator?.onCancel {
                    // Esc：输入法组字中、或焦点在别处的单行输入框时不抢。
                    if event.keyCode == 53 {
                        // 类型菜单等弹出层开着时，Esc 先关它们。
                        let popover = win.childWindows?.contains { $0.isVisible && $0.className.contains("Popover") }
                        if popover == true || textView?.hasMarkedText() == true || textView?.isFieldEditor == true { return event }
                        cancel()
                        return nil
                    }
                    guard let textView, self.isOwnEditor(textView) else { return event }
                }
                // Cmd+V: paste screenshot/image if pasteboard holds image without plain text
                if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "v" {
                    let pb = NSPasteboard.general
                    if pb.string(forType: .string) == nil, let img = NSImage(pasteboard: pb) {
                        if self.coordinator?.onPasteImage(img) == true { return nil }
                    }
                    return event
                }
                guard event.keyCode == 36 || event.keyCode == 76 else { return event }
                // Shift+Return or Option+Return inserts a newline
                if flags.contains(.shift) || flags.contains(.option) || flags.contains(.control) {
                    return event
                }
                // Let IME commit marked text instead of sending
                if textView?.hasMarkedText() == true {
                    return event
                }
                self.coordinator?.onSubmit()
                return nil
            }
        }

        private func isOwnEditor(_ textView: NSTextView) -> Bool {
            guard !textView.isFieldEditor, let scroll = textView.enclosingScrollView else { return false }
            return scroll.convert(scroll.bounds, to: nil).intersects(convert(bounds, to: nil))
        }

        func configureScrollViews() {
            DispatchQueue.main.async { [weak self] in
                guard let root = self?.window?.contentView else { return }
                func strip(_ view: NSView) {
                    // 只处理输入框自己的滚动视图，不动同一窗口里的列表与正文。
                    if let scroll = view as? NSScrollView, let text = scroll.documentView as? NSTextView,
                       self?.isOwnEditor(text) == true {
                        scroll.drawsBackground = false
                        scroll.hasVerticalScroller = false
                        scroll.hasHorizontalScroller = false
                        scroll.autohidesScrollers = true
                        scroll.scrollerStyle = .overlay
                    }
                    for child in view.subviews { strip(child) }
                }
                strip(root)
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

private struct WindowDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> DragNSView { DragNSView() }
    func updateNSView(_ nsView: DragNSView, context: Context) {}

    final class DragNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

private struct KindOptionRow: View {
    let kind: Kind
    let title: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                KindGlyph(glyph: kind.glyph, color: Palette.kind(kind), size: 15)
                    .frame(width: 16)
                Text(title)
                    .font(Palette.sans(12.5).weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Palette.green : Palette.ink)
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Palette.green)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? Palette.selected : hovering ? Palette.parchment : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointer()
    }
}

private struct KindPickerPopover: View {
    let selection: Kind
    let choose: (Kind) -> Void
    /// 书写页里常带底色。
    var filled = false
    @State private var open = false
    @State private var hovering = false

    private var isCustom: Bool { selection != .idea }

    var body: some View {
        Button {
            withAnimation(.snappy(duration: 0.18)) { open.toggle() }
        } label: {
            HStack(spacing: 5) {
                KindGlyph(glyph: selection.glyph, color: Palette.kind(selection), size: 15)
                Text(selection.label)
                    .font(Palette.sans(12).weight(isCustom ? .medium : .regular))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(open ? 180 : 0))
                    .animation(.snappy(duration: 0.18), value: open)
            }
            .foregroundStyle(isCustom ? Palette.green : (hovering || open ? Palette.ink : Palette.muted))
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(
                Capsule().fill(
                    isCustom || filled ? Palette.selected : (hovering || open ? Palette.parchment : .clear)
                )
            )
            .overlay(
                Capsule().strokeBorder(
                    open ? Palette.line : (isCustom ? Palette.green.opacity(0.18) : .clear),
                    lineWidth: 1
                )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointer()
        .help("选择内容分类")
        .popover(isPresented: $open, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Kind.allCases, id: \.self) { kind in
                    KindOptionRow(kind: kind, title: kind.label, selected: selection == kind) {
                        choose(kind)
                        open = false
                    }
                }
            }
            .padding(6)
            .frame(width: 146)
            .background(Palette.paper)
        }
    }
}

private struct CaptureIconButton: View {
    let title: String
    let icon: String
    var active = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? Palette.green : hovering ? Palette.ink : Palette.muted)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(active ? Palette.selected : hovering ? Palette.parchment : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
        .onHover { hovering = $0 }
        .pointer()
    }
}

struct CaptureView: View {
    @ObservedObject var store: Store
    @ObservedObject var voice: VoiceCapture
    @ObservedObject var draft: CaptureDraft
    /// true 时作为主窗口右栏书写页，否则是浮窗。
    var page = false
    let close: () -> Void
    let showInbox: () -> Void
    @FocusState private var focused: Bool
    @State private var dropTargeted = false
    /// 书写页里正文的排版高度：有录音或附件时让它们紧跟文字。
    @State private var textHeight: CGFloat = 0
    @State private var pickingReminder = false

    private var canSend: Bool {
        !voice.recording && !voice.transcribing &&
        (!draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || voice.audioId != nil || !draft.attachments.isEmpty)
    }

    /// 从未配对时没有模型可用，不提供也不提交「保存并思考」。
    private var offersThinking: Bool { store.everPaired && draft.offersThinking }

    private var isEmpty: Bool {
        draft.text.isEmpty && !voice.recording && voice.audioId == nil && draft.attachments.isEmpty
    }

    var body: some View {
        Group {
            if page { pageBody } else { panelBody }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
            MediaImport.handleDrop(providers: providers, into: store, maxRemaining: max(0, 20 - draft.attachments.count)) { added in
                draft.attachments.append(contentsOf: added)
            }
        }
        .tint(Palette.green)
        .font(Palette.sans())
        .onAppear { DispatchQueue.main.async { focused = true } }
        .onDisappear {
            guard page else { return }
            if voice.recording { voice.finishRecording() }
            // 什么都没写就离开：下次打开不沿用这次选的类型。
            if isEmpty { draft.reset() }
        }
    }

    // MARK: 浮窗

    private var panelBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)

            editor
                .padding(.horizontal, 11)
                .padding(.bottom, 10)

            if voice.recording || voice.audioId != nil {
                audioStrip
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
            }

            if !draft.attachments.isEmpty {
                DraftAttachmentsStrip(attachments: $draft.attachments, store: store)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
            }

            if draft.kind == .task {
                reminderChip
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
            }

            voiceMessages
            if let message = store.storageError {
                FailureLabel(message, size: 12)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }

            Rectangle()
                .fill(Palette.line.opacity(0.65))
                .frame(height: 1)
                .padding(.horizontal, 16)

            footer
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .frame(width: 460)
        .foregroundStyle(Palette.ink)
        .background(
            Palette.paper
                .overlay(WindowDragRegion())
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Palette.green, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .opacity(dropTargeted ? 0.85 : 0)
                .padding(4)
                .allowsHitTesting(false)
        )
        .preferredColorScheme(store.library.settings.resolvedThemeMode.colorScheme)
    }

    @ViewBuilder
    private var voiceMessages: some View {
        if let message = voice.status {
            footnote(voice.transcribing ? "正在本机转写…" : message)
        }
        if voice.audioId != nil, !voice.recording, !voice.transcribing, draft.keepBlankBody {
            footnote("已清空文字，发送后服务器转写不会自动填入正文。")
        }
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(Palette.sans(12))
            .foregroundStyle(Palette.muted)
            .padding(.horizontal, page ? 0 : 16)
            .padding(.bottom, page ? 0 : 8)
    }

    // MARK: 书写页

    private var pageBody: some View {
        VStack(spacing: 0) {
            pageBar
            Rectangle().fill(Palette.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 14) {
                sheet
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        inputTools
                        Spacer(minLength: 12)
                        sendGroup
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        inputTools
                        sendGroup.frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                Text("回车记下 · Shift + 回车换行 · 可直接拖入或粘贴图片、文件")
                    .font(Palette.sans(11.5))
                    .foregroundStyle(Palette.muted)
            }
            .frame(maxWidth: draft.kind == .task ? 880 : 640)
            .padding(.horizontal, 24)
            .padding(.top, draft.kind == .task ? 24 : 40)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .foregroundStyle(Palette.ink)
    }

    private var pageBar: some View {
        HStack(spacing: 12) {
            Text("随手记")
                .font(Palette.title(17).weight(.bold))
                .foregroundStyle(Palette.green)
                .accessibilityAddTraits(.isHeader)
            if !isEmpty {
                Text("草稿自动保留")
                    .font(Palette.sans(11.5))
                    .foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 8)
            Button(action: close) {
                HStack(spacing: 8) {
                    Text("取消")
                        .font(Palette.sans(12.5).weight(.medium))
                    Text("Esc")
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                }
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 8)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointer()
            .accessibilityLabel("取消")
        }
        .padding(.leading, 28)
        .padding(.trailing, 18)
        .frame(height: HeaderMetrics.height)
        .background(HeaderDragRegion())
    }

    private var sheet: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let task = draft.kind == .task
        // 布局切换不换掉输入框所在的视图，选类型时不丢焦点和光标。
        return HStack(spacing: 0) {
        VStack(alignment: .leading, spacing: 14) {
            editor
            if voice.recording || voice.audioId != nil { audioStrip }
            if !draft.attachments.isEmpty {
                DraftAttachmentsStrip(attachments: $draft.attachments, store: store)
            }
            voiceMessages
        }
        .padding(EdgeInsets(top: 22, leading: 21, bottom: 22, trailing: 26))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        if task {
            Rectangle().fill(Palette.line).frame(width: 1)
            dial(scrolls: true)
                .frame(width: 316)
        }
        }
        .frame(maxWidth: .infinity, minHeight: 200, maxHeight: task ? 540 : 452, alignment: .top)
        .background {
            ZStack {
                shape.fill(Palette.card)
                if isEmpty {
                    DistantHills(size: CGSize(width: 240, height: 64), sunOffset: CGSize(width: 60, height: 76), sunSize: 13)
                        .clipShape(shape)
                }
            }
        }
        .overlay(shape.strokeBorder(Palette.line, lineWidth: 1))
        .overlay {
            if dropTargeted {
                VStack(spacing: 8) {
                    Image(systemName: "paperclip")
                        .font(.system(size: 20, weight: .medium))
                    Text("松手添加到这条记录")
                        .font(Palette.sans(14).weight(.semibold))
                    Text("最多 20 个附件")
                        .font(Palette.sans(11.5))
                        .foregroundStyle(Palette.muted)
                }
                .foregroundStyle(Palette.green)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.selected, in: shape)
                .overlay(shape.strokeBorder(Palette.green, style: StrokeStyle(lineWidth: 2, dash: [6, 4])))
                .allowsHitTesting(false)
            }
        }
    }

    private var inputTools: some View {
        HStack(spacing: 8) {
            if !voice.recording && voice.audioId == nil {
                pageTool("语音", icon: "mic", action: startVoice)
                    .accessibilityLabel("语音输入")
            }
            pageTool("图片或文件", icon: "paperclip", action: pickFiles)
        }
    }

    private func pageTool(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.muted)
                Text(title)
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.ink)
            }
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: 32)
            .overlay(Capsule().strokeBorder(Palette.line, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .pointer()
    }

    private var sendGroup: some View {
        HStack(spacing: 10) {
            kindPicker(filled: true)
                .fixedSize()
            if offersThinking {
                modeSwitch
                    .fixedSize()
            }
            Button(action: send) {
                HStack(spacing: 8) {
                    Text("记下")
                        .font(Palette.sans(13).weight(.semibold))
                    Text("⏎")
                        .font(.system(size: 12, weight: .medium))
                }
                .fixedSize()
                .foregroundStyle(canSend ? Palette.onGreen : Palette.muted)
                .padding(.horizontal, 17)
                .frame(height: 34)
                .background(Capsule().fill(canSend ? Palette.green : Palette.parchment))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .pointer()
            .disabled(!canSend)
            .help("记下（回车；Shift+回车换行）")
            .accessibilityLabel("记下")
            .accessibilityIdentifier("capture-send")
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            BrandMark(size: 18)
            Text("随手记")
                .font(Palette.sans(14).weight(.semibold))
                .foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
        }
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .contentShape(Rectangle())
        .overlay(WindowDragRegion())
    }

    // MARK: 提醒时间

    private var reminderCalendar: Calendar { TodoTime.calendar(TimeZone.current.identifier) }

    /// 文字里的时间随输入更新，过期与否随钟点更新。
    private func dial(scrolls: Bool) -> some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            let dial = ReminderDial(value: draft.reminderDate(now: context.date, calendar: reminderCalendar),
                                    fromText: draft.reminder == .auto, now: context.date, calendar: reminderCalendar,
                                    set: { draft.reminder = .manual($0) }, clear: { draft.reminder = .off })
                .padding(18)
            if scrolls { ScrollView { dial }.scrollIndicators(.never) } else { dial }
        }
    }

    private var reminderChip: some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            let date = draft.reminderDate(now: context.date, calendar: reminderCalendar)
            Button { pickingReminder = true } label: {
                HStack(spacing: 6) {
                    Circle().fill(date == nil ? Palette.line : Palette.orange).frame(width: 6, height: 6)
                    Text(date.map { TodoTime.headline($0, now: context.date, calendar: reminderCalendar) } ?? "定提醒时间")
                        .font(Palette.sans(12).weight(.semibold))
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(Palette.green)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Palette.selected, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .pointer()
            .popover(isPresented: $pickingReminder, arrowEdge: .bottom) {
                dial(scrolls: false)
                    .frame(width: 320)
                    .background(Palette.paper)
                    .foregroundStyle(Palette.ink)
            }
        }
    }

    private var editorLimit: CGFloat {
        voice.recording || voice.audioId != nil || !draft.attachments.isEmpty ? max(60, textHeight) : .infinity
    }

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            if draft.text.isEmpty {
                Text(draft.chosenKind?.placeholder ?? "记下一件事，或粘贴链接…")
                    .font(Palette.sans(page ? 17 : 15))
                    .foregroundStyle(Palette.muted.opacity(0.75))
                    .padding(.leading, 6)
                    .allowsHitTesting(false)
            }
            TextEditor(text: Binding(get: { draft.text }, set: { draft.updateText($0) }))
                .font(Palette.sans(page ? 16 : 15))
                .lineSpacing(page ? 6 : 0)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.hidden)
                .background(CaptureEditorBridge(onSubmit: { if canSend { send() } }, onPasteImage: { image in
                    guard draft.attachments.count < 20 else { return false }
                    if let att = try? MediaImport.importPasteboardImage(image, into: store) {
                        draft.attachments.append(att)
                        return true
                    }
                    return false
                }, onCancel: page ? close : nil,
                   enabled: !page || (!store.showSeekOverlay && !store.showSettingsOverlay)))
                .focused($focused)
                .background(alignment: .topLeading) {
                    if page {
                        Text(draft.text + " ")
                            .font(Palette.sans(16))
                            .lineSpacing(6)
                            .padding(.horizontal, 5)
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
                            .hidden()
                            .accessibilityHidden(true)
                    }
                }
                .frame(minHeight: page ? 60 : 112, maxHeight: page ? editorLimit : 112)
                .accessibilityLabel("原始记录")
                .accessibilityIdentifier("capture-input")
        }
    }

    private var audioStrip: some View {
        HStack(spacing: 6) {
            if voice.recording {
                Circle()
                    .fill(Palette.orange)
                    .frame(width: 7, height: 7)
                Text("正在录音…")
                    .font(Palette.sans(12).weight(.medium))
                    .foregroundStyle(Palette.ink)
                Spacer()
                ActionButton(title: "结束录音", icon: "stop.circle", face: .line) {
                    voice.stop(draft.appendTranscript)
                }
            } else if voice.audioId != nil {
                ActionButton(title: voice.playing ? "停止回听" : "回听录音",
                             icon: voice.playing ? "stop" : "play",
                             face: .quiet) {
                    voice.togglePlayback()
                }
                if voice.transcribing {
                    ActionButton(title: "停止转写", face: .quiet) { voice.stopTranscription() }
                } else {
                    ActionButton(title: "转写", face: .quiet) { voice.transcribe(draft.appendTranscript) }
                }
                Spacer()
                CaptureIconButton(title: "移除录音", icon: "trash") {
                    voice.clear(removeRecording: true)
                    draft.resetClearingIfBlank()
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Palette.parchment, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if !voice.recording && voice.audioId == nil {
                CaptureIconButton(title: "语音输入", icon: "mic", action: startVoice)
            }

            CaptureIconButton(title: "添加图片或文件", icon: "paperclip", active: !draft.attachments.isEmpty, action: pickFiles)

            if offersThinking { modeSwitch }

            Spacer(minLength: 8)

            kindPicker(filled: false)

            Button(action: send) {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 12.5, weight: .medium))
                    .offset(x: -0.5, y: 0.5)
                    .foregroundStyle(canSend ? Palette.onGreen : Palette.muted)
                    .frame(width: 28, height: 28)
                    .background(
                        Circle().fill(canSend ? Palette.green : Palette.parchment)
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .pointer()
            .disabled(!canSend)
            .help("发送（回车；Shift+回车换行）")
            .accessibilityLabel("发送")
            .accessibilityIdentifier("capture-send")
        }
    }

    private func kindPicker(filled: Bool) -> some View {
        HStack(spacing: 4) {
            if draft.isAutoReading {
                Button("改为想法") { draft.chosenKind = .idea }
                    .buttonStyle(.plain)
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 6)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                    .pointer()
                    .help("有链接的内容会存为「阅读」")
                    .accessibilityIdentifier("capture-kind-idea")
            }
            KindPickerPopover(selection: draft.kind, choose: { draft.chosenKind = $0 }, filled: filled)
        }
    }

    private func startVoice() {
        draft.resetClearingIfBlank()
        Task { await voice.start() }
    }

    private func pickFiles() {
        let added = MediaImport.pickFiles(into: store, maxRemaining: max(0, 20 - draft.attachments.count))
        draft.attachments.append(contentsOf: added)
    }

    private var modeSwitch: some View {
        HStack(spacing: 2) {
            modeOption("仅保存", selected: !draft.thoughtful) { draft.thoughtful = false }
            modeOption("保存并思考", selected: draft.thoughtful) { draft.thoughtful = true }
        }
        .padding(2)
        .background(Palette.parchment, in: Capsule())
        .help("默认仅保存，选择「保存并思考」将在保存后自动展开 AI 思考")
    }

    private func modeOption(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Palette.sans(12).weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Palette.green : Palette.muted)
                .padding(.horizontal, 9)
                .frame(height: 24)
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

    private func send() {
        var remind: Date??
        var manualReminder = false
        if case .manual(let date) = draft.reminder {
            manualReminder = true
            let now = Date()
            let calendar = reminderCalendar
            if date <= now {
                draft.reminder = .manual(ReminderPick.bump(date, now: now, calendar: calendar))
                return
            }
            remind = .some(date)
        } else if draft.kind == .task {
            let now = Date()
            let calendar = reminderCalendar
            remind = .some(draft.reminderDate(now: now, calendar: calendar))
        }
        // 语音记录在未手动选择类型且未手动定时间时透传 nil，由服务端转写识别；手动选了类型或时间则明确传值。
        let outboundKind: Kind?
        if voice.audioId != nil && draft.chosenKind == nil && !manualReminder {
            outboundKind = nil
        } else {
            outboundKind = draft.kind
        }
        if store.capture(draft.text, kind: outboundKind, audioId: voice.audioId, attachments: draft.attachments,
                         thoughtful: draft.thoughtful && offersThinking,
                         keepBlankBody: voice.audioId != nil && draft.keepBlankBody, fromPanel: !page,
                         remind: remind) {
            draft.reset()
            voice.clear(removeRecording: false)
            close()
            Task { await store.sync() }
        }
    }
}
