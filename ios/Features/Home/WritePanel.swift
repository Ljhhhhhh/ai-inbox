import SwiftUI
import UIKit

/// 写字面板：贴着键盘，上圆角 26。类型胶囊、文字（最多六行）、链接与时间提示、「收下」。
struct WritePanel: View {
    let model: HomeModel
    /// 时间页盖着；回来以后把键盘还给输入框。
    var covered = false
    let onClose: () -> Void
    let onPickTime: () -> Void
    /// 参数是「收下」按钮中心（窗口坐标），圆点从这里起飞。
    let onSubmit: (CGPoint) -> Void
    /// 从输入条的「＋」进来时直接展开附件来处。
    var startsAdding = false
    @State private var adding = false
    @State private var source: AttachmentSource?
    @FocusState private var focused: Bool
    @AccessibilityFocusState(for: .voiceOver) private var readingText: Bool
    @State private var submitCenter = CGPoint.zero
    @State private var dragDown: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var canSubmit: Bool {
        !model.saving && model.importing == 0 && model.draftReady
    }

    var body: some View {
        let kind = model.panelKind
        let prompt = hint(model.draft.selectedKind)
        VStack(alignment: .leading, spacing: 6) {
            header(kind)
            TextField(prompt, text: Binding(get: { model.draft.text }, set: model.setText),
                      prompt: Text(prompt).foregroundStyle(Tide.hint), axis: .vertical)
                .tideFont(16.5)
                .foregroundStyle(Tide.ink)
                .tint(Tide.teal)
                // 带了附件或大字号时少占几行，「收下」不被顶出屏幕。
                .lineLimit(typeSize.isAccessibilitySize || adding || !model.draft.attachments.isEmpty ? 1...3 : 2...6)
                .focused($focused)
                .disabled(model.saving)
                .padding(.horizontal, 18)
                .accessibilityLabel("记下一件事")
                .accessibilityIdentifier("composer.text")
                .accessibilityFocused($readingText)
            if kind == .article && HomeText.link(in: model.draft.text) != nil {
                HStack(spacing: 6) {
                    TideIcon(.link, size: 14)
                    Text("已识别为阅读").tideFont(12.5, .semibold)
                }
                .foregroundStyle(Tide.teal)
                .padding(.horizontal, 18)
            }
            timeRow
            if let error = model.panelError {
                HStack {
                    Text(error).tideFont(13, .semibold).foregroundStyle(Tide.rust)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if canSubmit {
                        Button("重试") { submit() }.tideFont(14, .semibold).tint(Tide.rust).frame(minHeight: 44)
                    }
                }
                .padding(.horizontal, 18)
                .accessibilityIdentifier("composer.error")
            } else if model.draftUnsaved {
                Text("草稿还没存上，先别退出").tideFont(13, .semibold).foregroundStyle(Tide.rust).padding(.horizontal, 18)
            }
            if !model.draft.attachments.isEmpty { AttachmentStrip(model: model) }
            if model.importing > 0 {
                Text("正在存附件…").tideFont(13).foregroundStyle(Tide.sub).padding(.horizontal, 18)
            }
            if adding && model.media != nil {
                AttachmentSourceRow {
                    focused = false
                    source = $0
                }
                .disabled(model.saving)
            }
            if case .storageOnly(let reason) = model.reflectionAccess {
                Text(reason).tideFont(12.5).foregroundStyle(Tide.sub).padding(.horizontal, 18)
                    .accessibilityIdentifier("composer.storageOnly")
            }
            HStack(spacing: 8) {
                if model.media != nil {
                    Button { adding.toggle() } label: {
                        TideIcon(.plus, size: 22).foregroundStyle(Tide.teal).frame(width: 48, height: 48)
                    }
                    .buttonStyle(TidePressStyle(shape: AnyShape(Circle()), base: adding ? Tide.mint : .clear))
                    .disabled(model.saving)
                    .accessibilityLabel(adding ? "收起附件" : "添加附件")
                    .accessibilityIdentifier("composer.attach")
                }
                if model.reflectionAccess == .available {
                    Toggle(isOn: Binding(get: { model.draft.reflection != .saveOnly }, set: model.setThinking)) {
                        Text("主动思考").tideFont(13.5).foregroundStyle(Tide.ink)
                    }
                    .tint(Tide.fill)
                    .fixedSize()
                    .disabled(model.saving)
                    .accessibilityIdentifier("composer.think")
                }
                Spacer()
                TidePill(title: model.saving ? "正在收下" : "收下", enabled: canSubmit) { submit() }
                    .onGeometryChange(for: CGPoint.self) { proxy in
                        let frame = proxy.frame(in: .global)
                        return CGPoint(x: frame.midX, y: frame.midY)
                    } action: { submitCenter = $0 }
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityIdentifier("composer.submit")
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
        .background(
            UnevenRoundedRectangle(topLeadingRadius: Tide.paperRadius, topTrailingRadius: Tide.paperRadius, style: .continuous)
                .fill(Tide.raised)
                .shadow(color: .black.opacity(0.14), radius: 16, y: -2)
                .ignoresSafeArea(edges: [.bottom, .horizontal])
        )
        // 超大字号下面板仍要放得进键盘上方。
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .offset(y: dragDown)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { close() }
        .onAppear {
            adding = startsAdding
            focused = true
        }
        .task {
            guard UIAccessibility.isVoiceOverRunning else { return }
            await Task.yield()
            if !Task.isCancelled { readingText = true }
        }
        .onChange(of: covered) { _, value in
            if !value { focused = true }
        }
        .onChange(of: source) { _, value in
            if value == nil { focused = true }
        }
        .attachmentPickers(model, source: $source)
    }

    private func header(_ kind: InboxKind) -> some View {
        VStack(spacing: 2) {
            Capsule().fill(Tide.grab).frame(width: 40, height: 4).padding(.top, 8)
            HStack(spacing: 4) {
                TideChips(options: InboxKind.composerOrder, selected: kind, label: \.label, enabled: !model.saving) {
                    model.chooseKind($0)
                }
                Button { close() } label: {
                    TideIcon(.down, size: 18).foregroundStyle(Tide.sub).frame(width: 48, height: 48)
                }
                .buttonStyle(TidePressStyle(shape: AnyShape(Circle())))
                .accessibilityLabel("收起写字面板")
                .accessibilityIdentifier("composer.close")
            }
            .padding(.leading, 10)
            .padding(.trailing, 4)
        }
        .contentShape(Rectangle())
        // 把手区下拉关闭，草稿留着。
        .gesture(DragGesture(minimumDistance: 12)
            .onChanged {
                if !reduceMotion { dragDown = max(0, $0.translation.height) }
            }
            .onEnded {
                if $0.translation.height > 60 || $0.predictedEndTranslation.height > 160 { close() }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { dragDown = 0 }
            })
    }

    @ViewBuilder private var timeRow: some View {
        let time = model.panelTime
        if time != .hidden {
            let (text, active, suggested) = describe(time)
            HStack(spacing: 4) {
                Button {
                    if case .suggested(let at) = time {
                        model.chooseTime(at)
                    } else {
                        focused = false
                        onPickTime()
                    }
                } label: {
                    HStack(spacing: 7) {
                        TideIcon(.bell, size: 16).foregroundStyle(active ? Tide.rust : Tide.teal)
                        Text(text).tideFont(13.5, active ? .semibold : .regular)
                            .foregroundStyle(active ? Tide.rust : Tide.sub)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, 8)
                    .frame(minHeight: 44)
                }
                .buttonStyle(TidePressStyle(shape: AnyShape(RoundedRectangle(cornerRadius: 14))))
                .accessibilityIdentifier("composer.time")
                if active || suggested {
                    Button { model.removeReminder() } label: {
                        Text("不用提醒").tideFont(14, .semibold).foregroundStyle(Tide.sub)
                            .padding(.horizontal, 8)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(TidePressStyle())
                }
            }
            .padding(.horizontal, 10)
            .disabled(model.saving)
        }
    }

    private func describe(_ time: PanelTime) -> (text: String, active: Bool, suggested: Bool) {
        switch time {
        case .chosen(let at), .written(let at): ("\(model.dates.headline(at)) 提醒", true, false)
        case .suggested(let at): ("\(model.dates.headline(at)) 提醒？点一下定下", false, true)
        case .off: ("不提醒", false, false)
        case .none, .hidden: ("定个提醒时间", false, false)
        }
    }

    private func hint(_ chosen: InboxKind?) -> String {
        switch chosen {
        case .idea: "想到什么，写下来"
        case .article: "贴个链接"
        case .task: "要做什么，什么时候"
        case .note: "记点什么"
        case nil: "写一句，或贴个链接"
        }
    }

    private func close() {
        focused = false
        onClose()
    }

    private func submit() {
        guard canSubmit else { return }
        let center = submitCenter
        onSubmit(center)
    }
}
