import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class CaptureDraft: ObservableObject {
    @Published var text = ""
    @Published var thoughtful = false
    @Published var kind: Kind = .idea
    @Published var attachments: [Attachment] = []
    @Published private(set) var clearedBlank = false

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
        kind = .idea
        attachments = []
        clearedBlank = false
    }
}

private struct CaptureEditorBridge: NSViewRepresentable {
    var onSubmit: () -> Void
    var onPasteImage: (NSImage) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(onSubmit: onSubmit, onPasteImage: onPasteImage) }

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        context.coordinator.onSubmit = onSubmit
        context.coordinator.onPasteImage = onPasteImage
        nsView.coordinator = context.coordinator
        nsView.configureScrollViews()
    }

    final class Coordinator {
        var onSubmit: () -> Void
        var onPasteImage: (NSImage) -> Bool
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
                guard let self, let win = self.window, event.window === win else { return event }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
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
                if let textView = win.firstResponder as? NSTextView, textView.hasMarkedText() {
                    return event
                }
                self.coordinator?.onSubmit()
                return nil
            }
        }

        func configureScrollViews() {
            DispatchQueue.main.async { [weak self] in
                guard let root = self?.window?.contentView else { return }
                func strip(_ view: NSView) {
                    if let scroll = view as? NSScrollView {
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
    let icon: String
    let title: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(selected ? Palette.green : Palette.muted)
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
    @Binding var selection: Kind
    @State private var open = false
    @State private var hovering = false

    private var isCustom: Bool { selection != .idea }

    var body: some View {
        Button {
            withAnimation(.snappy(duration: 0.18)) { open.toggle() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: selection.icon)
                    .font(.system(size: 11, weight: .medium))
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
                    isCustom ? Palette.selected : (hovering || open ? Palette.parchment : .clear)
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
                    KindOptionRow(icon: kind.icon, title: kind.label, selected: selection == kind) {
                        selection = kind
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
    let close: () -> Void
    let showInbox: () -> Void
    @FocusState private var focused: Bool
    @State private var dropTargeted = false

    private var canSend: Bool {
        !voice.recording && !voice.transcribing &&
        (!draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || voice.audioId != nil || !draft.attachments.isEmpty)
    }

    var body: some View {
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

            if let message = voice.status {
                Text(voice.transcribing ? "正在本机转写…" : message)
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            if voice.audioId != nil, !voice.recording, !voice.transcribing, draft.keepBlankBody {
                Text("已清空文字，发送后服务器转写不会自动填入正文。")
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            if let message = store.storageError {
                Text(message)
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.orange)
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
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
            MediaImport.handleDrop(providers: providers, into: store, maxRemaining: max(0, 20 - draft.attachments.count)) { added in
                draft.attachments.append(contentsOf: added)
            }
        }
        .tint(Palette.green)
        .font(Palette.sans())
        .preferredColorScheme(store.library.settings.resolvedThemeMode.colorScheme)
        .onAppear { DispatchQueue.main.async { focused = true } }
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

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            if draft.text.isEmpty {
                Text("记下一件事，或粘贴链接…")
                    .font(Palette.sans(15))
                    .foregroundStyle(Palette.muted.opacity(0.75))
                    .padding(.leading, 6)
                    .allowsHitTesting(false)
            }
            TextEditor(text: Binding(get: { draft.text }, set: { draft.updateText($0) }))
                .font(Palette.sans(15))
                .scrollContentBackground(.hidden)
                .scrollIndicators(.hidden)
                .background(CaptureEditorBridge(onSubmit: { if canSend { send() } }, onPasteImage: { image in
                    guard draft.attachments.count < 20 else { return false }
                    if let att = try? MediaImport.importPasteboardImage(image, into: store) {
                        draft.attachments.append(att)
                        return true
                    }
                    return false
                }))
                .focused($focused)
                .frame(height: 112)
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
                CaptureIconButton(title: "语音输入", icon: "mic") {
                    draft.resetClearingIfBlank()
                    Task { await voice.start() }
                }
            }

            CaptureIconButton(title: "添加图片或文件", icon: "paperclip", active: !draft.attachments.isEmpty) {
                let added = MediaImport.pickFiles(into: store, maxRemaining: max(0, 20 - draft.attachments.count))
                draft.attachments.append(contentsOf: added)
            }

            modeSwitch

            Spacer(minLength: 8)

            KindPickerPopover(selection: $draft.kind)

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
        if store.capture(draft.text, kind: draft.kind, audioId: voice.audioId, attachments: draft.attachments,
                         thoughtful: draft.thoughtful,
                         keepBlankBody: voice.audioId != nil && draft.keepBlankBody) {
            draft.reset()
            voice.clear(removeRecording: false)
            close()
            Task { await store.sync() }
        }
    }
}
