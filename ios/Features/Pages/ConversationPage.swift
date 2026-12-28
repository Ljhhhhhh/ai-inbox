import SwiftUI

/// 一条记录的对话。查找和出处点进来时停在那一条上。版式照安卓「聊一聊」。
struct ConversationPage: View {
    let model: HomeModel
    var sync: SyncModel?
    let id: UUID
    var focus: UUID?
    let player: AudioPlayer
    let microphone: Microphone
    var open: (HomeRoute) -> Void = { _ in }

    @State private var talk: TalkSession
    @State private var recorder: VoiceRecorder?
    @State private var showHistory = false
    @State private var picking = false
    @State private var source: AttachmentSource?
    /// 新的一问刚出现、刚回到这页或键盘刚收起时，页面还在动，这一小会儿的点按不算数。
    @State private var choicesReady = false
    @State private var appearances = 0
    @State private var todos: [UUID: UUID] = [:]
    @FocusState private var typing: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    init(model: HomeModel, sync: SyncModel?, id: UUID, focus: UUID?, player: AudioPlayer, microphone: Microphone,
         open: @escaping (HomeRoute) -> Void) {
        self.model = model
        self.sync = sync
        self.id = id
        self.focus = focus
        self.player = player
        self.microphone = microphone
        self.open = open
        _talk = State(initialValue: TalkSession(model: model, assistant: sync?.assistant, id: id))
    }

    private var gate: ServerGate { ServerGate.of(sync?.status) }
    private var storedOnly: Bool {
        gate != .unpaired && (talk.item?.processing == .storageOnly || talk.item?.processing == .needsConfirmation)
    }
    private var canSend: Bool { TalkText.canSend(gate, storedOnly: storedOnly) }
    private var messages: [RecordMessage] { talk.messages ?? [] }
    private var question: RecordMessage? { TalkText.currentQuestion(messages) }
    private var conclusion: RecordMessage? { focus == nil ? TalkText.latestConclusion(messages) : nil }

    private struct Guard: Equatable {
        let question: UUID?
        let typing: Bool
        let appearances: Int
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    content
                    Color.clear.frame(height: 1).id("talk.bottom")
                }
                .padding(Tide.pageMargin)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
            .task {
                await talk.load()
                await scroll(proxy, first: true)
                async let skills: Void = talk.loadSkills()
                await talk.refresh()
                await skills
            }
            .onChange(of: "\(messages.count)/\(messages.last?.status ?? "")") { Task { await scroll(proxy) } }
            .onChange(of: typing) { _, now in
                if now && conclusion == nil { Task { await scroll(proxy) } }
            }
        }
        // 有一句没回完时隔一会儿看一次；离开这页就停，回来再接着看。
        .task(id: talk.replying && gate.canSearchOnline) {
            while !Task.isCancelled && talk.replying && gate.canSearchOnline {
                try? await Task.sleep(for: .seconds(3))
                if Task.isCancelled { return }
                if messages.contains(where: { $0.status == "waiting" }) { await sync?.syncQuietly() }
                await talk.refresh()
            }
        }
        .task(id: Guard(question: question?.id, typing: typing, appearances: appearances)) {
            choicesReady = false
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { choicesReady = true }
        }
        .overlay(alignment: .bottom) {
            if let recorder, let session = recorder.session {
                VoicePanel(recorder: recorder, session: session, sends: true)
            }
        }
        .sheet(isPresented: Binding(get: { recorder?.prompt != nil }, set: { if !$0 { recorder?.prompt = nil } })) {
            if let recorder {
                VoicePromptSheet(recorder: recorder, type: {
                    recorder.prompt = nil
                    typing = true
                })
            }
        }
        .attachmentPickers(source: $source, failed: { talk.problem = $0 }) { url, kind, name, mime, location in
            await talk.stage(url, kind: kind, filename: name, mimeType: mime, location: location)
        }
        .onAppear {
            appearances += 1
            if recorder == nil {
                let talk = talk
                recorder = VoiceRecorder(model: model, microphone: microphone) { await talk.voice($0, released: $1) }
            }
        }
        .onDisappear { recorder?.keep() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { recorder?.keep() }
        }
        .onChange(of: recorder?.recording ?? false) { _, recording in
            if recording { player.stop() }
        }
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle("聊一聊")
        .navigationBarTitleDisplayMode(.inline)
        .pageToast(model)
    }

    private func scroll(_ proxy: ScrollViewProxy, first: Bool = false) async {
        // 等列表排好再滚。
        try? await Task.sleep(for: .milliseconds(100))
        if let focus, first {
            proxy.scrollTo(focus, anchor: .center)
        } else if conclusion == nil {
            proxy.scrollTo("talk.bottom", anchor: .bottom)
        }
    }

    // MARK: 内容

    @ViewBuilder private var content: some View {
        // 别处删掉时输入框会清空：当场说清打的话还在哪。
        if let conflict = sync?.status?.conflicts.first(where: { $0.itemID == talk.target && $0.serverDeleted }) {
            TideNotice(glyph: .history, title: "这页在别处删掉了，没发的话还留着", isError: true, actionTitle: "去看看") {
                open(.conflict(conflict.id))
            }
        }
        if let item = talk.item {
            Text(HomeList.title(of: item)).tideFont(13).foregroundStyle(Tide.sub).lineLimit(1)
        }
        if let skill = talk.activeSkill { activeSkill(skill) }
        if talk.messages == nil {
            ProgressView().tint(Tide.teal).frame(maxWidth: .infinity)
        } else if messages.isEmpty {
            empty
        } else {
            if let focus, !messages.contains(where: { $0.id == focus }) {
                Text("要找的那条话现在不在这段对话里了。").tideFont(14).foregroundStyle(Tide.rust)
            }
            if let conclusion {
                conclusionCard(conclusion)
                if messages.count > 1 {
                    TidePill(title: showHistory ? "收起聊过的话" : "展开聊过的话", primary: false) { showHistory.toggle() }
                        .accessibilityIdentifier("talk.history")
                    if showHistory { history(Array(messages.dropLast())) }
                }
            } else {
                history(question == nil ? messages : Array(messages.dropLast()))
                if let question { asking(question) }
            }
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("想从哪里聊起？").tideFont(20, .semibold).foregroundStyle(Tide.ink).accessibilityAddTraits(.isHeader)
            Text(canSend ? "写一句就开始。浮标只替你存着，聊不聊由你。" : "浮标只替你存着，聊不聊由你。").tideFont(14).foregroundStyle(Tide.sub)
            if canSend {
                ForEach(talk.skills) { skill in
                    Button { Task { await talk.start(skill) } } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(skill.name).tideFont(15, .semibold).foregroundStyle(Tide.teal)
                            if !skill.detail.isEmpty { Text(skill.detail).tideFont(13.5).foregroundStyle(Tide.sub) }
                        }
                        .multilineTextAlignment(.leading)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(TidePressStyle(shape: AnyShape(RoundedRectangle(cornerRadius: 18, style: .continuous)),
                                                base: Tide.field))
                    .disabled(talk.sending)
                    .accessibilityIdentifier("talk.skill." + skill.id)
                }
            }
        }
    }

    private func activeSkill(_ skill: RecordSkill) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(Tide.teal).frame(width: 7, height: 7)
            Text(talk.ending ? "已记下，连上后结束「\(skill.name)」" : "正在聊「\(skill.name)」")
                .tideFont(13.5, .semibold).foregroundStyle(Tide.teal)
                .accessibilityIdentifier("talk.active")
            Spacer(minLength: 0)
            if !talk.ending && gate != .unpaired {
                TidePill(title: "结束这次聊法", primary: false, enabled: !talk.sending) { Task { await talk.end() } }
                    .accessibilityIdentifier("talk.end")
            }
        }
    }

    @ViewBuilder private func history(_ part: [RecordMessage]) -> some View {
        ForEach(TalkText.lines(part)) { line in
            Group {
                if line.message.fromUser { own(line.message) } else { reply(line.message, note: line.note) }
            }
            .padding(line.message.id == focus ? 8 : 0)
            .overlay {
                if line.message.id == focus {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Tide.teal, lineWidth: 1.5)
                }
            }
            .id(line.message.id)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(line.message.id == focus ? "talk.focused" : "talk.message")
        }
    }

    /// 用户说的：靠右的薄荷底。
    private func own(_ message: RecordMessage) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !message.text.isEmpty {
                Text(message.text).tideFont(15.5).foregroundStyle(Tide.ink).lineSpacing(4).textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Tide.mint, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            if !message.attachments.isEmpty { attachments(message.attachments) }
        }
        .padding(.leading, 40)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func attachments(_ list: [InboxAttachment]) -> some View {
        AttachmentList(attachments: list, blocker: sync?.status?.downloadBlocker, player: player, notes: model.local)
    }

    /// 眼下这一问：承接的话小一号，只有问题用大字。
    private func asking(_ message: RecordMessage) -> some View {
        let parts = TalkText.splitAsk(message.text)
        return VStack(alignment: .leading, spacing: 8) {
            if !parts.lead.isEmpty { Text(parts.lead).tideFont(15).foregroundStyle(Tide.body) }
            Text(parts.ask).tideFont(20, .semibold).foregroundStyle(Tide.ink).textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("talk.question")
            citations(message)
            // 键盘开着就是在答，收起这两个按钮，也免得收键盘时点到。
            if !typing && canSend {
                HStack(spacing: 8) {
                    TidePill(title: "换个问法", primary: false, enabled: !talk.sending) { quick(TalkText.rephrase) }
                        .accessibilityIdentifier("talk.rephrase")
                    TidePill(title: "先不答", primary: false, enabled: !talk.sending) { quick(TalkText.pass) }
                        .accessibilityIdentifier("talk.pass")
                }
            }
        }
        .padding(.top, 8)
        .id(message.id)
    }

    private func quick(_ text: String) {
        guard choicesReady else { return }
        Task { await talk.quick(text) }
    }

    /// 浮标说的：靠左，不加底。
    private func reply(_ message: RecordMessage, note: String) -> some View {
        let parts = TalkText.splitAsk(message.text)
        return VStack(alignment: .leading, spacing: 6) {
            if message.kind == "question" && !message.text.isEmpty {
                // 没答的问题只留问题本身，退淡一档。
                if !parts.lead.isEmpty && note.isEmpty { Text(parts.lead).tideFont(13.5).foregroundStyle(Tide.sub) }
                Text(parts.ask).tideFont(note.isEmpty ? 16 : 15).foregroundStyle(note.isEmpty ? Tide.ink : Tide.sub)
                    .lineSpacing(5).textSelection(.enabled)
            } else if !message.text.isEmpty {
                Text(message.text).tideFont(16).foregroundStyle(Tide.body).lineSpacing(5).textSelection(.enabled)
            }
            if !note.isEmpty { Text(note).tideFont(12.5).foregroundStyle(Tide.sub) }
            if !message.attachments.isEmpty { attachments(message.attachments) }
            if message.kind != "conclusion" { structured(message) }
            state(message)
            citations(message)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func structured(_ message: RecordMessage) -> some View {
        if let details = message.conclusion {
            ForEach([("价值", details.value), ("难处", details.feasibility), ("成本", details.cost),
                     ("可以先试", details.experiment), ("下一问", details.nextQuestion),
                     ("要留意", details.risks.joined(separator: "\n"))], id: \.0) { label, text in
                if let text, !text.isEmpty, !message.text.contains(text) { section(label, text) }
            }
        }
    }

    private func section(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).tideFont(12.5, .semibold).foregroundStyle(Tide.teal)
            Text(text).tideFont(15.5).foregroundStyle(Tide.body).textSelection(.enabled)
        }
        .padding(.top, 6)
    }

    /// 这一句现在到哪一步了，能做什么。
    @ViewBuilder private func state(_ message: RecordMessage) -> some View {
        let said = messages.first { $0.id == message.replyTo }
        let unsent = message.status == "waiting" || (message.status == "failed" && said?.status == "failed")
        let latest = message.id == messages.last?.id
        if message.isPending {
            HStack(spacing: 8) {
                if message.status == "running" { ProgressView().tint(Tide.teal) }
                Text(TalkText.waiting(message.status, gate: gate)).tideFont(14).foregroundStyle(Tide.sub)
                    .accessibilityIdentifier("talk.waiting")
            }
            // 记录在别处删掉后，没发的话由冲突页决定去留，这里不再给撤回。
            if message.status != "stopping" && gate != .unpaired && talk.item != nil {
                TidePill(title: unsent ? "撤回来改" : "停止", primary: false, enabled: !talk.sending) {
                    Task { await talk.stop(message) }
                }
                .accessibilityIdentifier("talk.stop")
            }
        } else if message.status == "failed" || message.status == "cancelled" {
            // 自己叫停的不算出错。
            Text(message.status == "cancelled" ? "已停止，这句没有答完。"
                 : unsent ? "没发出去：\(message.errorMessage ?? "服务器没有收下。")"
                 : message.errorMessage ?? "浮标这次没答上。")
                .tideFont(13.5).foregroundStyle(message.status == "cancelled" ? Tide.sub : Tide.rust)
                .accessibilityIdentifier("talk.failed")
            if latest && gate != .unpaired && talk.item != nil {
                HStack(spacing: 8) {
                    TidePill(title: unsent ? "重新发送" : "重试回复", primary: false, enabled: canSend && !talk.sending) {
                        Task { await talk.retry(message) }
                    }
                    .accessibilityIdentifier("talk.retry")
                    if unsent {
                        TidePill(title: "撤回来改", primary: false, enabled: !talk.sending) { Task { await talk.stop(message) } }
                            .accessibilityIdentifier("talk.withdraw")
                    }
                }
            }
        }
    }

    /// 引的原话放薄荷卡，能定位时整张卡点开。
    @ViewBuilder private func citations(_ message: RecordMessage) -> some View {
        ForEach(Array(message.citations.enumerated()), id: \.offset) { _, source in
            let route: HomeRoute? = source.itemID.map {
                source.paragraphID == nil ? .detail($0) : .snapshot($0, paragraph: source.paragraphID)
            }
            Button {
                if let route { open(route) }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    if route != nil {
                        Text(source.title.isEmpty ? "看出处" : source.title).tideFont(14, .semibold)
                            .foregroundStyle(Tide.teal).lineLimit(2)
                    }
                    if !source.quote.isEmpty {
                        Text(source.quote).tideFont(14).foregroundStyle(Tide.body).lineLimit(6)
                    }
                }
                .multilineTextAlignment(.leading)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(TidePressStyle(shape: AnyShape(RoundedRectangle(cornerRadius: 18, style: .continuous)),
                                        base: Tide.mint))
            .disabled(route == nil)
            .accessibilityIdentifier("talk.source")
        }
    }

    private func conclusionCard(_ message: RecordMessage) -> some View {
        let details = message.conclusion
        let turns = TalkText.lines(messages).filter { $0.message.fromUser }.count
        let assumed = details?.assumptions ?? []
        let unverified = assumed + (details?.risks ?? []).filter { !assumed.contains($0) }
        return VStack(alignment: .leading, spacing: 14) {
            Text(turns == 0 ? "整理成这样" : "聊了 \(turns) 轮，整理成这样")
                .tideFont(22, .semibold).foregroundStyle(Tide.ink)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("talk.conclusion")
            if let decision = details?.decision, !decision.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("你已经定了").tideFont(12.5, .semibold).foregroundStyle(Tide.teal)
                    Text(decision).tideFont(18).foregroundStyle(Tide.ink).textSelection(.enabled)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Tide.mint, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            if !message.text.isEmpty {
                Text(message.text).tideFont(15.5).foregroundStyle(Tide.body).lineSpacing(5).textSelection(.enabled)
            }
            if !unverified.isEmpty { section("还没验证", unverified.joined(separator: "\n")) }
            if let experiment = details?.experiment, !experiment.isEmpty {
                section("可以先试", experiment)
                todoButton(message.id, experiment)
            }
            citations(message)
            TidePill(title: "放进知识库", primary: false) {
                open(.curate(.message(item: talk.item?.id ?? id, message: message.id)))
            }
            .accessibilityIdentifier("talk.curate")
        }
    }

    /// 点了才记，记过一次就改成去看它。
    @ViewBuilder private func todoButton(_ message: UUID, _ text: String) -> some View {
        let key = "talk.todo." + message.uuidString
        let known = todos[message] ?? model.local.string(forKey: key).flatMap(UUID.init)
        if let known, model.item(known) != nil {
            TidePill(title: "看看这条待办", primary: false) { open(.detail(known)) }
        } else {
            TidePill(title: "记成待办", primary: false) {
                let new = known ?? UUID()
                todos[message] = new
                model.local.set(new.uuidString, forKey: key)
                Task { await model.captureTask(id: new, text: text) }
            }
            .accessibilityIdentifier("talk.todo")
        }
    }

    // MARK: 回话条

    private var draftText: Binding<String> {
        Binding(get: { talk.draft.text }, set: { talk.type($0) })
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            notice
            if let problem = talk.problem {
                Text(problem).tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
                    .accessibilityIdentifier("talk.problem")
            }
            if talk.importing > 0 { Text("正在存附件。").tideFont(13).foregroundStyle(Tide.sub) }
            if !talk.draft.attachments.isEmpty {
                AttachmentStrip(model: model, attachments: talk.draft.attachments) { id in Task { await talk.remove(id) } }
                    .padding(.horizontal, -18)
            }
            if picking {
                AttachmentSourceRow { chosen in
                    picking = false
                    source = chosen
                }
                .padding(.horizontal, -18)
            }
            if canSend && !talk.skills.isEmpty && !messages.isEmpty && !talk.replying && talk.draft.isEmpty && !typing {
                skillRow
            }
            entryRow
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tide.paper.ignoresSafeArea(edges: [.bottom, .horizontal]))
    }

    @ViewBuilder private var notice: some View {
        if talk.messages != nil, let text = TalkText.notice(gate, storedOnly: storedOnly) {
            VStack(alignment: .leading, spacing: 6) {
                Text(text).tideFont(13).foregroundStyle(Tide.sub).accessibilityIdentifier("talk.notice")
                if gate == .unpaired || gate == .reconnect {
                    TidePill(title: "连接服务器", primary: false) { open(.connect) }.accessibilityIdentifier("talk.fix")
                } else if gate == .notAuthorized || (gate == .noConsent && !storedOnly) {
                    TidePill(title: "去设置", primary: false) { open(.settings) }.accessibilityIdentifier("talk.fix")
                } else if storedOnly && gate != .blocked {
                    TidePill(title: "回记录里允许", primary: false) { dismiss() }.accessibilityIdentifier("talk.fix")
                }
            }
        }
    }

    private var skillRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(talk.skills) { skill in
                    TidePill(title: skill.name, primary: false, enabled: !talk.sending) {
                        Task { await talk.start(skill) }
                    }
                    .accessibilityIdentifier("talk.skill." + skill.id)
                }
            }
        }
    }

    private var entryRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if model.media != nil {
                Button { picking.toggle() } label: {
                    TideIcon(picking ? .close : .plus, size: 20).foregroundStyle(Tide.teal).frame(width: 48, height: 48)
                }
                .buttonStyle(TidePressStyle(shape: AnyShape(Circle())))
                .disabled(talk.sending)
                .accessibilityLabel(picking ? "收起附件" : "添加附件")
                .accessibilityIdentifier("talk.add")
            }
            TextField(TalkText.hint(replying: talk.replying, asked: question != nil), text: draftText, axis: .vertical)
                .lineLimit(1...6)
                .tideFont(16)
                .foregroundStyle(Tide.ink)
                .focused($typing)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Tide.field, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .disabled(!talk.ready)
                .accessibilityIdentifier("talk.text")
            trailing
        }
    }

    /// 有内容是发送；空着时，回话中是停止，平时是话筒。
    @ViewBuilder private var trailing: some View {
        if !talk.draft.isEmpty {
            TidePill(title: talk.sending ? "正在发" : "发送",
                     enabled: canSend && !talk.sending && talk.importing == 0 && !talk.replying) {
                Task { await talk.send() }
            }
            .accessibilityIdentifier("talk.send")
        } else if canSend, !talk.replying, let recorder, recorder.isAvailable {
            TideIcon(.mic, size: 20)
                .foregroundStyle(Tide.teal)
                .frame(width: 48, height: 48)
                .background(Tide.field, in: Circle())
                // 按住开录时键盘保持原样。
                .holdToRecord(recorder, immediate: true) { recorder.start(.tap) }
                .accessibilityElement()
                .accessibilityLabel("说一句")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { recorder.start(.tap) }
                .accessibilityIdentifier("talk.mic")
        }
    }
}
