import AppKit
import AVFoundation
import SwiftUI

// MARK: - 键盘和点击

/// 盯着书写框所在窗口的按键：回车收下、Esc 收起、粘贴图片。输入法组字时回车和 Esc 都归输入法。
struct CaptureEditorBridge: NSViewRepresentable {
    var onSubmit: () -> Void
    var onPasteImage: (NSImage) -> Bool
    var onCancel: () -> Void
    /// 收下回执还挂着时返回 true，并让窗口留给下一条。
    var onActivity: () -> Bool = { false }
    /// 书写页与列表同处一个窗口：回车只认书写框自己的。
    var page = false
    var enabled = true

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.handlers = self
        return view
    }

    func updateNSView(_ view: BridgeView, context: Context) {
        view.handlers = self
        view.configureScrollViews()
    }

    final class BridgeView: NSView {
        var handlers: CaptureEditorBridge?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            configureScrollViews()
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
                self.map { $0.handle(event) } ?? event
            }
        }

        /// 返回 nil 表示吃掉这个事件。
        func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window, let handlers, handlers.enabled else { return event }
            if event.type == .leftMouseDown {
                _ = handlers.onActivity()
                return event
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let textView = window.firstResponder as? NSTextView
            let escape = event.keyCode == 53
            let enter = event.keyCode == 36 || event.keyCode == 76
            if handlers.onActivity() {
                if escape { handlers.onCancel() }
                return escape || enter ? nil : event
            }
            if escape {
                // 类型菜单等弹出层开着时，Esc 先关它们；组字中、别处的单行输入框里也不抢。
                let popover = window.childWindows?.contains { $0.isVisible && $0.className.contains("Popover") }
                if popover == true || textView?.hasMarkedText() == true || textView?.isFieldEditor == true { return event }
                handlers.onCancel()
                return nil
            }
            if handlers.page {
                guard let textView, isOwnEditor(textView) else { return event }
            }
            // 剪贴板里只有图片时，⌘V 收成附件
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "v" {
                let board = NSPasteboard.general
                if board.string(forType: .string) == nil, let image = NSImage(pasteboard: board),
                   handlers.onPasteImage(image) { return nil }
                return event
            }
            guard enter else { return event }
            // ⇧⏎、⌥⏎ 换行；⌘↩ 和 ⏎ 一样收下
            if flags.contains(.shift) || flags.contains(.option) || flags.contains(.control) { return event }
            if textView?.hasMarkedText() == true { return event }
            handlers.onSubmit()
            return nil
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

/// 浮窗没有标题栏，按住空白处拖动。
struct WindowDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> DragNSView { DragNSView() }
    func updateNSView(_ nsView: DragNSView, context: Context) {}

    final class DragNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
}

// MARK: - 类型

private extension Kind {
    var menuIcon: Icon {
        switch self {
        case .article: .book
        case .idea: .bulb
        case .task: .ring
        case .note: .pen
        }
    }
}

struct CaptureKindMenu: View {
    @ObservedObject var draft: CaptureDraft
    /// 什么都还没有时写「自动判断类型」。
    let blank: Bool
    @State private var open = false

    var body: some View {
        HStack(spacing: 4) {
            Button { open.toggle() } label: {
                HStack(spacing: 6) {
                    Text(draft.chosenKind == nil && blank ? "自动判断类型" : draft.kind.label)
                    LineIcon(.down, size: 14, weight: 2)
                }
                .fixedSize()
            }
            .buttonStyle(PaperStyle(face: .mint, height: .small))
            .help("选择内容分类")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(spacing: 0) {
                    MenuRow(icon: .auto, title: "自动判断", key: draft.chosenKind == nil ? "✓" : nil) { choose(nil) }
                    ForEach([Kind.idea, .task, .note, .article], id: \.self) { kind in
                        MenuRow(icon: kind.menuIcon, title: kind.label, key: draft.chosenKind == kind ? "✓" : nil) { choose(kind) }
                    }
                }
                .padding(6)
                .frame(width: 190)
                .background(Palette.raised)
            }
            if draft.isAutoReading {
                Button("改为想法") { draft.chosenKind = .idea }
                    .buttonStyle(PaperStyle(face: .quiet, height: .small))
                    .fixedSize()
                    .help("有链接的内容会存为「阅读」")
                    .accessibilityIdentifier("capture-kind-idea")
            }
        }
    }

    private func choose(_ kind: Kind?) {
        draft.chosenKind = kind
        open = false
    }
}

// MARK: - 附件

struct CaptureAttachments: View {
    @Binding var attachments: [Attachment]
    let store: Store

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(attachments) { item in
                    tile(item)
                        .overlay(alignment: .topTrailing) {
                            Button { remove(item) } label: {
                                LineIcon(.close, size: 13, weight: 2.2)
                                    .foregroundStyle(Palette.teal)
                                    .frame(width: 22, height: 22)
                                    .background(Palette.raised, in: Circle())
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .pointer()
                            .help("移除附件")
                            .accessibilityLabel("移除附件 \(item.filename)")
                            .padding(5)
                        }
                }
            }
        }
        .frame(height: 92)
    }

    @ViewBuilder
    private func tile(_ item: Attachment) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        if item.kind == "image" {
            LocalImageThumb(url: store.attachmentURL(item.id), size: 92)
                .frame(width: 92, height: 92)
                .clipShape(shape)
                .help(item.filename)
                .accessibilityLabel(item.filename)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                LineIcon(.file, size: 20).foregroundStyle(Palette.teal)
                Spacer(minLength: 4)
                Text(item.filename).font(.ui(12.5, .medium)).lineLimit(1).truncationMode(.middle)
                Text(MediaImport.formatBytes(item.byteSize)).font(.ui(12)).foregroundStyle(Palette.sub)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(width: 150, height: 92, alignment: .leading)
            .background(Palette.field, in: shape)
        }
    }

    private func remove(_ item: Attachment) {
        attachments.removeAll { $0.id == item.id }
        try? FileManager.default.removeItem(at: store.attachmentURL(item.id))
    }
}

// MARK: - 录音

private func clock(_ seconds: Int) -> String { String(format: "%d:%02d", seconds / 60, seconds % 60) }

/// 正在听：真实音量和时长。只有这一块跟着音量重画。
struct CaptureListening: View {
    @ObservedObject var meter: VoiceMeter
    let cancel: () -> Void
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(Palette.cancel).frame(width: 8, height: 8).accessibilityHidden(true)
                Text("正在听").font(.ui(16, .semibold))
                Spacer()
                Text(clock(meter.seconds)).font(.ui(15, .medium)).monospacedDigit()
            }
            Canvas { context, size in
                let levels = meter.levels
                let width = (size.width - 4 * CGFloat(levels.count - 1)) / CGFloat(levels.count)
                for (index, level) in levels.enumerated() {
                    let height = 5 + 34 * level
                    let bar = CGRect(x: CGFloat(index) * (width + 4), y: (size.height - height) / 2, width: width, height: height)
                    context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(Palette.teal))
                }
            }
            .frame(height: 44)
            .accessibilityHidden(true)
            HStack {
                Button(action: cancel) {
                    HStack(spacing: 6) {
                        Text("取消")
                        KeyCap("Esc")
                    }
                    .fixedSize()
                }
                .buttonStyle(PaperStyle(face: .quiet))
                .help("停止录音，不转成文字，录音留着")
                Spacer()
                ActionButton(title: "说完了", icon: .stop, face: .solid, action: done)
            }
        }
    }
}

/// 录好还没收下的录音。
struct CaptureRecording: View {
    @ObservedObject var voice: VoiceCapture
    let transcribe: () -> Void
    let remove: () -> Void
    @State private var seconds: Int?

    var body: some View {
        HStack(spacing: 10) {
            Button { voice.togglePlayback() } label: {
                LineIcon(voice.playing ? .stop : .play, size: 17)
                    .foregroundStyle(Palette.teal)
                    .frame(width: 36, height: 36)
                    .background(Palette.mint, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .modifier(FocusRing(shape: Circle()))
            .pointer()
            .help(voice.playing ? "停止回听" : "回听录音")
            .accessibilityLabel(voice.playing ? "停止回听" : "回听录音")
            VStack(alignment: .leading, spacing: 0) {
                Text("录音").font(.ui(13.5, .medium))
                if let seconds { Text(clock(seconds)).font(.ui(12)).foregroundStyle(Palette.sub) }
            }
            Spacer(minLength: 8)
            ActionButton(title: "转成文字", face: .plain, height: .small, action: transcribe)
            IconButton(icon: .close, help: "拿掉这段录音", action: remove)
        }
        .padding(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 14))
        .background(Palette.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .environment(\.onTintedSurface, true)
        .task(id: voice.audioId) {
            guard let id = voice.audioId else { return }
            seconds = (try? AVAudioPlayer(contentsOf: voice.store.audioURL(id))).map { Int($0.duration.rounded()) }
        }
    }
}
