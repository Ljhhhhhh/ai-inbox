import AppKit
import SwiftUI

@MainActor
final class CaptureDraft: ObservableObject {
    @Published var text = ""
    @Published var thoughtful = false
    @Published var kind: Kind?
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
        kind = nil
        clearedBlank = false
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

    private var canSend: Bool {
        !voice.recording && !voice.transcribing &&
        (!draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || voice.audioId != nil)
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
        .tint(Palette.green)
        .font(Palette.sans())
        .preferredColorScheme(store.library.settings.resolvedThemeMode.colorScheme)
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private var header: some View {
        HStack(spacing: 6) {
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

            if !store.hotKeyStatus.isEmpty && store.library.settings.hotKeyEnabled {
                Text(GlobalShortcut.display(store.library.settings))
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Palette.parchment, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            CaptureIconButton(title: "打开收件箱", icon: "tray", action: showInbox)
            CaptureIconButton(title: "关闭", icon: "xmark", action: close)
                .keyboardShortcut(.cancelAction)
        }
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

            Menu {
                Button("自动分类") { draft.kind = nil }
                ForEach(Kind.allCases, id: \.self) { kind in
                    Button(kind.label) { draft.kind = kind }
                }
            } label: {
                Text(draft.kind?.label ?? "自动分类")
                    .font(Palette.sans(12.5).weight(draft.kind == nil ? .regular : .medium))
                    .foregroundStyle(draft.kind == nil ? Palette.muted : Palette.green)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .pointer()

            modeSwitch

            Spacer(minLength: 8)

            Button(action: send) {
                HStack(spacing: 5) {
                    Text("发送")
                    Text("⌘↵")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .opacity(0.8)
                }
                .font(Palette.sans(12.5).weight(.semibold))
                .foregroundStyle(canSend ? Palette.onGreen : Palette.muted)
                .padding(.horizontal, 13)
                .frame(height: 28)
                .background(
                    Capsule().fill(canSend ? Palette.green : Palette.parchment)
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .pointer()
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!canSend)
            .accessibilityLabel("发送  ⌘↵")
            .accessibilityIdentifier("capture-send")
        }
    }

    private var modeSwitch: some View {
        HStack(spacing: 2) {
            modeOption("仅保存", selected: !draft.thoughtful) { draft.thoughtful = false }
            modeOption("主动思考", selected: draft.thoughtful) { draft.thoughtful = true }
        }
        .padding(2)
        .background(Palette.parchment, in: Capsule())
        .help("想法默认只保存，随时可回到原条目继续讨论")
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
        if store.capture(draft.text, kind: draft.kind, audioId: voice.audioId, thoughtful: draft.thoughtful,
                         keepBlankBody: voice.audioId != nil && draft.keepBlankBody) {
            draft.reset()
            voice.clear(removeRecording: false)
            close()
            Task { await store.sync() }
        }
    }
}
