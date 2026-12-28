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
    @Published var persistenceFailed = false
    @Published var importingFiles = false
    var flush: (() -> Void)?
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

    func snapshot() -> CaptureDraftSnapshot {
        CaptureDraftSnapshot(
            text: text,
            thoughtful: thoughtful,
            chosenKind: chosenKind,
            attachments: attachments,
            clearedBlank: clearedBlank,
            reminder: reminder
        )
    }

    func restore(_ snapshot: CaptureDraftSnapshot) {
        text = snapshot.text
        thoughtful = snapshot.thoughtful
        chosenKind = snapshot.chosenKind
        attachments = snapshot.attachments
        clearedBlank = snapshot.clearedBlank
        reminder = snapshot.reminder
    }
}

struct CaptureDraftSnapshot: Codable, Equatable {
    var text = ""
    var thoughtful = false
    var chosenKind: Kind? = nil
    var attachments: [Attachment] = []
    var clearedBlank = false
    var reminder: ReminderChoice = .auto

    var isEmpty: Bool {
        text.isEmpty && !thoughtful && chosenKind == nil && attachments.isEmpty && !clearedBlank && reminder == .auto
    }
}

enum ReminderChoice: Equatable, Codable {
    case auto, off
    case manual(Date)
}

/// 画板要摆出来、又只存在于视图里的几种状态。
struct CaptureInitial {
    var saved = false
    var failed = false
    var dropping = false
}

struct CaptureView: View {
    @ObservedObject var store: Store
    @ObservedObject var voice: VoiceCapture
    @ObservedObject var draft: CaptureDraft
    /// true 时作为主窗口右栏书写页，否则是浮窗。
    var page = false
    /// 浮窗的出现和收下动效；隔离运行时直接到位。
    var animated = true
    let close: () -> Void
    let showInbox: () -> Void

    #if DEBUG
    static var boardInitial = CaptureInitial()
    #endif
    /// 浮窗四周留给阴影和出现位移的透明边。
    static let panelMargin = EdgeInsets(top: 38, leading: 30, bottom: 40, trailing: 30)
    static let panelWidth: CGFloat = 460

    private struct Receipt: Equatable {
        let id = UUID()
        let title: String
        let detail: String
        let text: String
        var added = true
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @State private var dropTargeted = false
    @State private var saved: Receipt?
    @State private var failed = false
    @State private var importError: String?
    @State private var textHeight: CGFloat = 0
    @State private var pickingReminder = false
    /// 「收下」按钮在主窗口里的位置。
    @State private var sendFrame: CGRect?
    @State private var buoy = BuoyDriver()
    @State private var appeared = false
    @State private var rise = 0.0
    @State private var sink = 0.0
    @State private var held = false

    private var moves: Bool { animated && !reduceMotion }

    private var canSend: Bool {
        store.isActiveSpace && !draft.importingFiles && !voice.recording && !voice.transcribing &&
        (!draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || voice.audioId != nil || !draft.attachments.isEmpty)
    }

    /// 从未配对时没有模型可用，不提供也不提交「收下后帮我想想」。
    private var offersThinking: Bool { store.everPaired && draft.offersThinking }

    private var isEmpty: Bool {
        draft.text.isEmpty && !voice.recording && voice.audioId == nil && draft.attachments.isEmpty
    }

    private var micDenied: Bool { voice.issue == .microphoneDenied }

    var body: some View {
        Group {
            if page { pageBody } else { panelBody }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted, perform: drop)
        .tint(Palette.teal)
        .font(.ui(13.5))
        .foregroundStyle(Palette.ink)
        .onAppear {
            #if DEBUG
            let initial = Self.boardInitial
            held = initial.saved || initial.dropping || initial.failed
            if initial.saved { saved = Receipt(title: "收下了", detail: "已存在这台 Mac", text: ""); sink = 900 }
            failed = initial.failed
            dropTargeted = initial.dropping
            #endif
            DispatchQueue.main.async { focused = true }
        }
        .onChange(of: draft.text) { _, text in
            failed = false
            importError = nil
            if !text.isEmpty { wake() }
        }
        .onDisappear {
            guard page else { return }
            voice.cancelPendingStart()
            if voice.recording { voice.finishRecording() }
            voice.forgetDeniedMicrophone()
            // 什么都没写就离开：下次打开不沿用这次选的类型。
            if isEmpty { draft.reset() }
        }
    }

    // MARK: 浮窗

    private var panelBody: some View {
        VStack(spacing: -1) {
            CaptureSurf(driver: buoy, rise: rise, sink: sink)
                .background(WindowDragRegion())
            panelPaper
                .padding(EdgeInsets(top: 2, leading: 18, bottom: 16, trailing: 18))
                .frame(width: Self.panelWidth, alignment: .leading)
                .background {
                    let shape = UnevenRoundedRectangle(bottomLeadingRadius: 22, bottomTrailingRadius: 22, style: .continuous)
                    ZStack {
                        // 阴影从纸面上沿渐入，不在海面上压出一道灰
                        shape.fill(Palette.raised)
                            .shadow(color: Color(rgb: 0x0A2832, alpha: 0.24), radius: 13, y: 12)
                            .mask {
                                VStack(spacing: 0) {
                                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                                        .frame(height: 40)
                                    Color.black
                                }
                                .padding(.horizontal, -30)
                                .padding(.bottom, -40)
                            }
                        shape.fill(Palette.raised)
                    }
                        .overlay(WindowDragRegion())
                }
        }
        .frame(width: Self.panelWidth)
        .opacity(appeared || !moves ? 1 : 0)
        .offset(y: appeared || !moves ? 0 : 26)
        .padding(Self.panelMargin)
        .preferredColorScheme(store.library.settings.resolvedThemeMode.colorScheme)
        .task { await surface() }
        .onReceive(voice.meter.$levels) { levels in
            buoy.level = voice.recording ? levels.last.map(Double.init) : nil
        }
        .onChange(of: voice.recording) { _, recording in
            if !recording { buoy.level = nil }
        }
        .task(id: saved?.id) {
            guard let saved, !held else { return }
            try? await Task.sleep(for: .milliseconds(520))
            guard !Task.isCancelled else { return }
            if moves && saved.added { buoy.dip(side: 1) }
            try? await Task.sleep(for: .milliseconds(880))
            if !Task.isCancelled { close() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("随手记浮窗")
    }

    /// 涨潮，浮标晃一下就停。
    private func surface() async {
        guard moves else {
            appeared = true
            rise = 1500
            return
        }
        withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.32)) { appeared = true }
        withAnimation(.linear(duration: 1.5)) { rise = 1500 }
        // 等浮标的出帧源认到窗口
        try? await Task.sleep(for: .milliseconds(160))
        if !Task.isCancelled { buoy.nudge(1, strength: 0.9) }
    }

    /// 编辑框始终留在原处（收起时高度归零），回执和录音时焦点与输入法不丢。
    private var panelPaper: some View {
        let collapsed = saved != nil || (voice.recording && draft.text.isEmpty) || (micDenied && draft.text.isEmpty)
        return VStack(alignment: .leading, spacing: 0) {
            editor(minHeight: 58, maxHeight: min(max(textHeight, 58), 156))
                .frame(height: collapsed ? 0 : nil)
                .opacity(collapsed ? 0 : 1)
                .clipped()
                .accessibilityHidden(collapsed)
            if let saved {
                receipt(saved)
            } else if voice.recording {
                listening.padding(.top, 8)
            } else if micDenied {
                microphoneCard.padding(.top, 10)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    extras
                    if draft.kind == .task { reminderChip }
                    messages
                    if offersThinking { thinkingSwitch.frame(maxWidth: .infinity, alignment: .trailing) }
                    HStack(spacing: 4) {
                        CaptureKindMenu(draft: draft, blank: isEmpty)
                        if voice.audioId == nil { IconButton(icon: .wave, help: "说一句", action: startVoice) }
                        IconButton(icon: .plus, help: "图片或文件") { pickFiles() }
                        Spacer(minLength: 8)
                        sendButton(height: .regular)
                    }
                }
                .padding(.top, 8)
            }
        }
        .opacity(dropTargeted ? 0 : 1)
        .frame(minHeight: dropTargeted ? 128 : nil, alignment: .top)
        .overlay { if dropTargeted { dropZone.padding(.top, 6) } }
        .overlay(alignment: .topLeading) {
            if moves, let saved, !saved.text.isEmpty { FlyingSlip(text: saved.text).id(saved.id) }
        }
    }

    private func receipt(_ receipt: Receipt) -> some View {
        HStack(spacing: 10) {
            LineIcon(.tick, size: 20, weight: 2.4).foregroundStyle(Palette.teal)
            Text(receipt.title).font(.ui(15, .semibold))
            Spacer(minLength: 8)
            Text(receipt.detail).font(.ui(12)).foregroundStyle(Palette.sub)
        }
        .frame(height: 44)
        .modifier(RiseIn(delay: moves ? 0.48 : nil))
        .accessibilityElement(children: .combine)
    }

    // MARK: 书写页

    private var pageBody: some View {
        VStack(spacing: 0) {
            pageBar
            let task = draft.kind == .task
            HStack(alignment: .top, spacing: 28) {
                pageColumn
                if task { reminderBlock.frame(width: 236) }
            }
            .frame(maxWidth: task ? 700 : 640)
            .padding(.horizontal, 24)
            .padding(.top, 14)
            .padding(.bottom, 26)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Palette.paper)
        .overlay {
            if dropTargeted { dropZone.padding(24).background(Palette.paper.opacity(0.92)) }
        }
    }

    private var pageBar: some View {
        HStack(spacing: 10) {
            Text("随手记").font(.ui(14, .semibold)).accessibilityAddTraits(.isHeader)
            Text("收起后还留着").font(.ui(12)).foregroundStyle(Palette.sub)
            Spacer(minLength: 8)
            Button(action: close) {
                HStack(spacing: 6) {
                    Text("收起")
                    KeyCap("Esc")
                }
                .fixedSize()
            }
            .buttonStyle(PaperStyle(face: .quiet, height: .small))
            .accessibilityLabel("收起")
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .frame(height: HeaderMetrics.height)
        .background(HeaderDragRegion())
    }

    private var pageColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 长文在框里滚，底栏留在窗口里
            editor(minHeight: 60, maxHeight: max(140, textHeight))
                .frame(minHeight: 60)
            if voice.recording {
                listening.card(.field)
            } else {
                extras
            }
            if micDenied { microphoneCard.card(.field) }
            messages
            Rectangle().fill(Palette.line).frame(height: 1).padding(.top, 2)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    pageTools
                    Spacer(minLength: 4)
                    pageSend
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) { pageTools }
                    HStack(spacing: 8) { pageSend }.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
    }

    @ViewBuilder private var pageTools: some View {
        CaptureKindMenu(draft: draft, blank: isEmpty)
        if !voice.recording && voice.audioId == nil { IconButton(icon: .wave, help: "说一句", action: startVoice) }
        IconButton(icon: .img, help: "图片") { pickFiles(types: [.image]) }
        IconButton(icon: .file, help: "文件") { pickFiles() }
    }

    @ViewBuilder private var pageSend: some View {
        if offersThinking {
            thinkingSwitch
        } else {
            HStack(spacing: 4) {
                Text("换行").font(.ui(12)).foregroundStyle(Palette.sub)
                Text("⇧⏎").font(.ui(12)).foregroundStyle(Palette.sub)
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("换行按 Shift 回车")
            .padding(.trailing, 6)
        }
        sendButton(height: .large)
    }

    // MARK: 两处共用

    private func editor(minHeight: CGFloat, maxHeight: CGFloat) -> some View {
        let size: CGFloat = page ? 17 : 16
        let spacing: CGFloat = page ? 9 : 7
        return ZStack(alignment: .topLeading) {
            if draft.text.isEmpty {
                Text(draft.chosenKind?.placeholder ?? "记一句，或贴链接")
                    .font(.ui(size))
                    .foregroundStyle(Palette.hint)
                    .allowsHitTesting(false)
            }
            TextEditor(text: Binding(get: { draft.text }, set: { draft.updateText($0) }))
                .font(.writing(size))
                .lineSpacing(spacing)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.hidden)
                .background(CaptureEditorBridge(
                    onSubmit: { if canSend { send() } },
                    onPasteImage: paste,
                    onCancel: { if voice.recording { cancelRecording() } else { close() } },
                    onActivity: wake, page: page,
                    enabled: !page || (!store.showSeekOverlay && !store.showSettingsOverlay)))
                .focused($focused)
                // 抵掉系统输入框左右的内边距
                .padding(.horizontal, -5)
                .background(alignment: .topLeading) {
                    Text(draft.text + " ")
                        .font(.writing(size))
                        .lineSpacing(spacing)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
                        .hidden()
                        .accessibilityHidden(true)
                }
                .frame(minHeight: minHeight, maxHeight: maxHeight)
                .accessibilityLabel("原始记录")
                .accessibilityIdentifier("capture-input")
        }
    }

    /// 附件和录音。
    @ViewBuilder private var extras: some View {
        if !draft.attachments.isEmpty {
            CaptureAttachments(attachments: $draft.attachments, store: store)
        }
        if voice.transcribing {
            HStack(spacing: 10) {
                WaveSpinner()
                Text("正在转成文字")
                Spacer(minLength: 8)
                ActionButton(title: "停下", face: .quiet, height: .small) { voice.stopTranscription() }
            }
        } else if case .notHeard(let title, let detail) = voice.issue {
            StateCard(icon: .warn, title: title, detail: detail, tone: .field) {
                ActionButton(title: "再转一次", face: .plain, height: .small, action: transcribe)
                ActionButton(title: "自己打字", face: .quiet, height: .small, action: typeInstead)
            }
        }
        if voice.audioId != nil, !voice.recording, !voice.transcribing {
            CaptureRecording(voice: voice, transcribe: transcribe) {
                voice.clear(removeRecording: true)
                draft.resetClearingIfBlank()
            }
        }
    }

    @ViewBuilder private var messages: some View {
        if draft.importingFiles { footnote("正在导入附件") }
        if let status = voice.status, voice.issue == nil, !voice.recording, !voice.transcribing {
            footnote(status)
        }
        if voice.audioId != nil, !voice.recording, !voice.transcribing, draft.keepBlankBody {
            footnote("已清空文字，发送后服务器转写不会自动填入正文。")
        }
        if let importError { FailureLabel(importError, size: 12) }
        if draft.persistenceFailed { FailureLabel("草稿还没存进这台 Mac，输入暂时留在这里。", size: 12) }
        if failed {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    LineIcon(.warn, size: 16, weight: 2)
                    Text("没存成，字还在这里").font(.ui(13))
                    Spacer(minLength: 8)
                    ActionButton(title: "再试一次", face: .plain, height: .small, action: send)
                }
                .foregroundStyle(Palette.rust)
                if let reason = store.storageError ?? store.saveFailure {
                    footnote(reason)
                }
            }
        } else if let message = store.storageError {
            FailureLabel(message, size: 12)
        }
    }

    private func footnote(_ text: String) -> some View {
        Text(text).font(.ui(12)).foregroundStyle(Palette.sub).fixedSize(horizontal: false, vertical: true)
    }

    private var listening: some View {
        CaptureListening(meter: voice.meter, cancel: cancelRecording) { voice.stop(draft.appendTranscript) }
    }

    private var microphoneCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("浮标还不能用麦克风").font(.ui(15, .semibold)).accessibilityAddTraits(.isHeader)
            Text("在系统设置里打开后，回来就能说。").font(.ui(13)).foregroundStyle(Palette.body)
            HStack(spacing: 8) {
                ActionButton(title: "去打开", face: .solid) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                        NSWorkspace.shared.open(url)
                    }
                }
                ActionButton(title: "改用打字", face: .quiet, action: typeInstead)
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dropZone: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(spacing: 4) {
            LineIcon(.tray, size: 26).foregroundStyle(Palette.teal)
            Text("松手就放进来").font(.ui(13.5, .semibold))
            Text("一次最多 20 个").font(.ui(12)).foregroundStyle(Palette.sub)
        }
        .frame(maxWidth: .infinity, minHeight: 120, maxHeight: .infinity)
        .background(Palette.mint, in: shape)
        .overlay(shape.strokeBorder(Palette.teal, lineWidth: 1.5))
        .allowsHitTesting(false)
    }

    private var thinkingSwitch: some View {
        Toggle(isOn: $draft.thoughtful) {
            Text("收下后帮我想想").font(.ui(12.5)).foregroundStyle(Palette.sub)
        }
        .toggleStyle(.paperSwitch)
        .fixedSize()
        .help("打开后，保存到本机再让模型接着想")
    }

    private func sendButton(height: ControlHeight) -> some View {
        Button(action: send) {
            HStack(spacing: 8) {
                Text("收下")
                KeyCap("⏎")
            }
            .fixedSize()
        }
        .buttonStyle(PaperStyle(face: .solid, height: height))
        .disabled(!canSend)
        .help("收下（回车或 ⌘↩；Shift+回车换行）")
        .accessibilityLabel("收下")
        .accessibilityIdentifier("capture-send")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MainView.space)) } action: { sendFrame = $0 }
    }

    // MARK: 提醒时间

    private var reminderCalendar: Calendar { TodoTime.calendar(TimeZone.current.identifier) }

    private func dial(now: Date) -> some View {
        ReminderDial(value: draft.reminderDate(now: now, calendar: reminderCalendar),
                     fromText: draft.reminder == .auto, now: now, calendar: reminderCalendar,
                     compact: true, set: { draft.reminder = .manual($0) }, clear: { draft.reminder = .off })
            .capturePopover()
    }

    /// 浮窗里的时间条。文字里的时间随输入更新，过期与否随钟点更新。
    private var reminderChip: some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            let date = draft.reminderDate(now: context.date, calendar: reminderCalendar)
            let past = date.map { $0 <= context.date } ?? false
            HStack(spacing: 0) {
                Button { pickingReminder = true } label: {
                    HStack(spacing: 6) {
                        LineIcon(past ? .warn : .bell, size: 14, weight: 2)
                        Text(date.map { TodoTime.headline($0, now: context.date, calendar: reminderCalendar) + (past ? "，已过去" : "") } ?? "定提醒时间")
                    }
                    .padding(.leading, 11)
                    .padding(.trailing, date == nil ? 11 : 4)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointer()
                .help("选提醒时间")
                .popover(isPresented: $pickingReminder, arrowEdge: .bottom) { dial(now: context.date) }
                if date != nil {
                    Button { draft.reminder = .off } label: {
                        LineIcon(.close, size: 13, weight: 2)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointer()
                    .help("不提醒")
                    .accessibilityLabel("不提醒")
                }
            }
            .font(.ui(12.5, .semibold))
            .foregroundStyle(past ? Palette.rust : Palette.teal)
            .background(Palette.mint, in: Capsule())
        }
    }

    /// 书写页右侧的建议时间。
    private var reminderBlock: some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            let now = context.date, calendar = reminderCalendar
            let date = draft.reminderDate(now: now, calendar: calendar)
            let past = date.map { $0 <= now } ?? false
            VStack(alignment: .leading, spacing: 0) {
                if let date {
                    let distance = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day
                    let near = distance == 0 ? "今天，" : distance == 1 ? "明天，" : ""
                    Text(near + TodoTime.format(date, "M 月 d 日 EEE", calendar))
                        .font(.ui(12)).foregroundStyle(Palette.sub)
                    Text(TodoTime.format(date, "HH:mm", calendar))
                        .font(.ui(36, .medium))
                        .foregroundStyle(past ? Palette.rust : Palette.ink)
                        .frame(height: 46)
                    if past { FailureLabel("这个时间已经过去", size: 12) }
                } else {
                    Text(draft.reminder == .off ? "这条不提醒" : "还没定时间").font(.ui(15, .semibold))
                    if draft.reminder == .auto {
                        Text("文字里写了时间会认出来").font(.ui(12)).foregroundStyle(Palette.sub).padding(.top, 2)
                    }
                }
                HStack(spacing: 6) {
                    ForEach(QuickTime.options(now: now, calendar: calendar).filter { $0.kind != .hour }) { option in
                        Button("\(option.title) \(option.detail)") { draft.reminder = .manual(option.date) }
                            .buttonStyle(ChipStyle())
                            .fixedSize()
                    }
                }
                .padding(.top, 10)
                HStack(spacing: 4) {
                    Button { pickingReminder = true } label: {
                        HStack(spacing: 6) {
                            LineIcon(.cal, size: 16, weight: 2)
                            Text("选别的时间")
                        }
                        .fixedSize()
                    }
                    .buttonStyle(PaperStyle(face: .plain, height: .small))
                    .popover(isPresented: $pickingReminder, arrowEdge: .leading) { dial(now: now) }
                    if draft.reminder != .off {
                        Button("不提醒") { draft.reminder = .off }
                            .buttonStyle(PaperStyle(face: .quiet, height: .small))
                            .fixedSize()
                    }
                }
                .padding(.top, 10)
                .padding(.leading, -8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(.field)
        }
    }

    // MARK: 动作

    /// 回执还挂着时有了新动作：窗口留给下一条。
    @discardableResult
    private func wake() -> Bool {
        guard saved != nil else { return false }
        saved = nil
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { sink = 0 }
        return true
    }

    private func startVoice() {
        draft.resetClearingIfBlank()
        Task { await voice.start() }
    }

    /// 取消只是不转写，录音留着。
    private func cancelRecording() { voice.finishRecording() }

    private func transcribe() { voice.transcribe(draft.appendTranscript) }

    private func typeInstead() {
        voice.issue = nil
        voice.status = nil
        focused = true
    }

    private var room: Int { max(0, 20 - draft.attachments.count) }

    /// 导入失败的原因由 `MediaImport` 写进 `notice`；先清掉，结束后读到的就是这一次的。
    private func beginImport() {
        store.notice = nil
        importError = nil
    }

    private func pickFiles(types: [UTType] = []) {
        guard store.isActiveSpace, !draft.importingFiles else { return }
        guard room > 0 else { importError = "最多 20 个附件。"; return }
        beginImport()
        draft.importingFiles = true
        defer { draft.importingFiles = false }
        let added = MediaImport.pickFiles(into: store, maxRemaining: room, types: types)
        guard store.isActiveSpace else {
            for item in added { try? FileManager.default.removeItem(at: store.attachmentURL(item.id)) }
            return
        }
        draft.attachments.append(contentsOf: added)
        importError = store.notice
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard store.isActiveSpace, !draft.importingFiles else { return false }
        let room = room
        guard room > 0 else { importError = "最多 20 个附件。"; return false }
        beginImport()
        let accepted = MediaImport.handleDrop(providers: providers, into: store, maxRemaining: room) { added in
            draft.attachments.append(contentsOf: added)
            draft.importingFiles = false
            importError = providers.count > room ? "最多 20 个附件，多出的没有放进来。" : store.notice
        }
        if accepted {
            wake()
            draft.importingFiles = true
        }
        return accepted
    }

    private func paste(_ image: NSImage) -> Bool {
        guard store.isActiveSpace, !draft.importingFiles else { return false }
        guard room > 0 else { importError = "最多 20 个附件。"; return false }
        beginImport()
        do {
            draft.attachments.append(try MediaImport.importPasteboardImage(image, into: store))
            return true
        } catch {
            importError = error.localizedDescription
            return false
        }
    }

    private func send() {
        guard canSend else { return }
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
            remind = .some(draft.reminderDate(now: Date(), calendar: reminderCalendar))
        }
        // 语音记录在未手动选择类型且未手动定时间时透传 nil，由服务端转写识别；手动选了类型或时间则明确传值。
        let outboundKind: Kind? = voice.audioId != nil && draft.chosenKind == nil && !manualReminder ? nil : draft.kind
        if page { store.captureOrigin = sendFrame }
        let text = draft.text
        let count = store.library.entries.count
        guard store.capture(text, kind: outboundKind, audioId: voice.audioId, attachments: draft.attachments,
                            thoughtful: draft.thoughtful && offersThinking,
                            keepBlankBody: voice.audioId != nil && draft.keepBlankBody, fromPanel: !page,
                            remind: remind) else {
            failed = true
            return
        }
        failed = false
        let added = store.library.entries.count > count
        draft.reset()
        draft.flush?()
        voice.clear(removeRecording: false)
        if page {
            close()
        } else {
            held = false
            // 同一个链接收过了时什么也没多存，照实说
            saved = added ? Receipt(title: "收下了", detail: "已存在这台 Mac", text: text)
                : Receipt(title: "这个链接收过了", detail: "没有重复保存", text: "", added: false)
            if moves && added { withAnimation(.linear(duration: 1.7)) { sink = 1700 } }
        }
        Task { await store.sync() }
    }
}

/// 收下的那张纸条飞向浮标。只在本机写成之后出现。
private struct FlyingSlip: View {
    let text: String
    @State private var gone = false

    var body: some View {
        Text(text)
            .font(.writing(16))
            .lineLimit(2)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: 300, alignment: .leading)
            .background(Palette.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .fixedSize(horizontal: false, vertical: true)
            .scaleEffect(gone ? 0.16 : 1)
            .rotationEffect(.degrees(gone ? 16 : 0))
            .offset(x: gone ? 196 : 0, y: gone ? -52 : 0)
            .opacity(gone ? 0 : 1)
            .onAppear {
                withAnimation(.timingCurve(0.3, 0, 0.4, 1, duration: 0.52)) { gone = true }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// `delay` 为 nil 时直接到位。
private struct RiseIn: ViewModifier {
    let delay: Double?
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown || delay == nil ? 1 : 0)
            .offset(y: shown || delay == nil ? 0 : 10)
            .onAppear {
                guard let delay else { return }
                withAnimation(.easeOut(duration: 0.26).delay(delay)) { shown = true }
            }
    }
}
