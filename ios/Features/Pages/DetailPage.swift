import SwiftUI
import UIKit
import UserNotifications

/// 一条记录：待办带海景头，正文可直接改；离开页面或退到后台时存下去。
struct DetailPage: View {
    let model: HomeModel
    let id: UUID
    var sync: SyncModel?
    let player: AudioPlayer
    var microphone: Microphone? = nil
    var open: (HomeRoute) -> Void = { _ in }
    let reschedule: (UUID) -> Void
    @FocusState private var editing: Bool
    @FocusState private var replyFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    /// 过了点的记录不再带「通知没开」，要问系统。
    @State private var notificationsOff = false
    @State private var detail: RecordDetail?
    @State private var talk: TalkSession
    @State private var recorder: VoiceRecorder?
    @State private var picking = false
    @State private var source: AttachmentSource?
    @State private var moreAnchor: CGRect?
    @State private var choosing = false
    @State private var deleting = false
    /// 面板收下去以后再做的事。
    @State private var afterSheet: (() -> Void)?
    /// 归档或删掉后正在返回，不闪「记录不在了」。
    @State private var leaving = false
    @State private var onScreen = false
    /// 这次打开里用户标过未读，就不再自动标回已读。
    @State private var keepUnread = false
    @State private var showOriginal = false
    @State private var sideInsets = EdgeInsets()

    init(
        model: HomeModel,
        id: UUID,
        sync: SyncModel? = nil,
        player: AudioPlayer,
        microphone: Microphone? = nil,
        open: @escaping (HomeRoute) -> Void = { _ in },
        reschedule: @escaping (UUID) -> Void
    ) {
        self.model = model
        self.id = id
        self.sync = sync
        self.player = player
        self.microphone = microphone
        self.open = open
        self.reschedule = reschedule
        _talk = State(initialValue: TalkSession(model: model, assistant: sync?.assistant, id: id))
    }

    /// 同一链接被并进另一条时，跟着存储走。
    private var current: UUID { model.item(id) != nil ? id : detail?.item.id ?? id }
    private var gate: ServerGate { ServerGate.of(sync?.status) }
    private var storedOnly: Bool {
        gate != .unpaired && (model.item(current)?.processing == .storageOnly || model.item(current)?.processing == .needsConfirmation)
    }
    private var canSendReply: Bool { sync?.assistant != nil && TalkText.canSend(gate, storedOnly: storedOnly) }
    private var conversationCount: Int { max(detail?.messageCount ?? 0, talk.messages?.count ?? 0) }
    private var hasConversation: Bool { conversationCount > 0 }

    var body: some View {
        Group {
            if let item = model.item(current) {
                content(item)
            } else if !leaving {
                gone
            }
        }
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle(model.item(current).map { $0.isTodo ? "待办" : $0.kind.label } ?? "记录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.isEditing(current), model.editingText(current) != model.item(current)?.text {
                Button("保存") { save() }
                    .disabled(model.busy.contains(current))
                    .accessibilityIdentifier("detail.save")
            }
        }
        .pageToast(model)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let item = model.item(current) {
                detailDock(item)
            }
        }
        .coordinateSpace(name: "detail.space")
        .overlay(alignment: .bottom) {
            if let recorder, let session = recorder.session {
                VoicePanel(recorder: recorder, session: session, sends: true)
            }
        }
        .overlay {
            if choosing, let item = model.item(current) {
                MorePopover(
                    item: item,
                    canToggleRead: Reading.canToggleRead(item, detail: detail),
                    canCurate: sync?.assistant != nil,
                    hasConversation: hasConversation,
                    anchor: moreAnchor,
                    choose: { action in perform(action) },
                    onDismiss: { choosing = false }
                )
            }
        }
        .sheet(isPresented: Binding(get: { recorder?.prompt != nil }, set: { if !$0 { recorder?.prompt = nil } })) {
            if let recorder {
                VoicePromptSheet(recorder: recorder, type: {
                    recorder.prompt = nil
                    replyFocused = true
                })
            }
        }
        .attachmentPickers(source: $source, failed: { talk.problem = $0 }) { url, kind, name, mime, location in
            await talk.stage(url, kind: kind, filename: name, mimeType: mime, location: location)
        }
        .sheet(isPresented: $deleting, onDismiss: runAfterSheet) {
            if let item = model.item(current) {
                DeleteSheet(item: item, copies: detail?.externalCopies ?? [], onServer: detail?.synced == true, archive: {
                    afterSheet = { perform(.archive(true)) }
                    deleting = false
                }, delete: { removeCopies in
                    afterSheet = { remove(removeCopies) }
                    deleting = false
                }, keep: { deleting = false })
            }
        }
        // 本机重读一次就跟着重读详情与对话草稿；先显示手机上有的。
        .task(id: model.reads) {
            detail = await model.detail(id)
            await talk.load()
        }
        // 点了允许处理或再试一次，服务器重新接手时也接着问。
        .task(id: FetchKey(id: current, awaiting: awaitsServer)) { await fetch() }
        .task(id: scenePhase) {
            notificationsOff = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
        }
        .onChange(of: model.item(current)?.unread) { old, new in
            if old == false && new == true { keepUnread = true }
        }
        .onChange(of: replyFocused) { _, focused in
            if !focused { picking = false }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { recorder?.keep() }
        }
        .onChange(of: recorder?.recording ?? false) { _, recording in
            if recording { player.stop() }
        }
        .onAppear {
            onScreen = true
            if recorder == nil, let microphone {
                let talk = talk
                let open = open
                recorder = VoiceRecorder(model: model, microphone: microphone) { attachment, released in
                    let sent = await talk.voice(attachment, released: released)
                    if sent { open(.talk(talk.target, message: nil)) }
                }
            }
        }
        .onDisappear {
            onScreen = false
            recorder?.keep()
            Task {
                await talk.flush()
                await model.commitEdit(current)
            }
        }
    }

    private struct FetchKey: Equatable {
        let id: UUID
        let awaiting: Bool
    }

    private var awaitsServer: Bool { detail.map { Reading(detail: $0, paired: true).awaitsServer } ?? false }

    /// 向服务器要这条记录的最新样子；处理还在跑就隔一会再看。取不到就用手机上的。
    private func fetch() async {
        guard let assistant = sync?.assistant else { return }
        while !Task.isCancelled {
            do { try await assistant.refresh(current) } catch { return }
            await model.refreshItems()
            detail = await model.detail(id)
            guard awaitsServer else { return }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    private func runAfterSheet() {
        let action = afterSheet
        afterSheet = nil
        action?()
    }

    private func perform(_ action: RecordAction) {
        let id = current
        if action == .delete {
            deleting = true
            return
        }
        if action == .read(false) { keepUnread = true }
        Task {
            guard await model.commitEdit(id) else { return }
            switch action {
            case .archive(let value):
                if await model.setArchived(id, value), value { leave() }
            case .bookmark(let value): await model.setBookmarked(id, value)
            case .edit: open(.edit(id))
            case .share: open(.share(id))
            case .read(let value): await model.setRead(id, value)
            case .drop: await model.drop(id)
            case .curate: open(.curate(.record(id)))
            case .talk: open(.talk(id, message: nil))
            case .delete: break
            }
        }
    }

    private func remove(_ removeCopies: Bool) {
        let id = current
        Task {
            if await model.delete(id, removeExternalCopies: removeCopies) { leave() }
        }
    }

    private func leave() {
        leaving = true
        dismiss()
    }

    private func markRead() {
        let id = current
        guard !keepUnread, model.item(id)?.unread == true else { return }
        Task {
            try? await Task.sleep(for: .seconds(1))
            guard onScreen, !keepUnread, model.item(id)?.unread == true else { return }
            await model.setRead(id, true, announcing: false)
        }
    }

    /// 记录被撤销或删掉时，刚打还没存的字仍能拷走。
    private var gone: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                TideState(glyph: .inbox, title: "这条记录不在了", detail: "它可能刚被撤销或删除。返回首页看看其他内容。")
                if let conflict = sync?.status?.conflicts.first(where: { $0.itemID == current }) {
                    TideNotice(glyph: .history, title: "手机上还有没传的内容，留着呢", isError: true, actionTitle: "去看看") {
                        open(.conflict(conflict.id))
                    }
                }
                if model.isEditing(current) {
                    Text("你刚改的字还在这里：").tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
                    Text(model.editingText(current)).tideFont(15).foregroundStyle(Tide.body).textSelection(.enabled)
                    TidePill(title: "拷贝这些文字", primary: false) {
                        UIPasteboard.general.string = model.editingText(current)
                        model.announce("已拷贝")
                    }
                }
            }
            .padding(Tide.pageMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func content(_ item: InboxItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if item.isTodo { seaHead(item) }
                VStack(alignment: .leading, spacing: 14) {
                    if item.kind == .article, let detail {
                        placement(item)
                        syncState(item)
                        ArticleContent(model: model, item: item, detail: detail, sync: sync, open: open,
                                       summaryShown: markRead)
                        // 原始输入只是那条链接时不重复列。
                        if !item.text.isEmpty && item.text != detail.source?.url?.absoluteString {
                            quoted("记录文字", item.text)
                        }
                    } else {
                        plain(item)
                    }
                    notes(item)
                    original(item)
                    if !item.attachments.isEmpty {
                        AttachmentList(attachments: item.attachments, missing: item.notDownloaded,
                                       blocker: sync?.status?.downloadBlocker,
                                       player: player, notes: model.local)
                    }
                    transcript(item)
                    VoiceTodoSection(model: model, item: item, sync: sync)
                    talkEntry(item)
                    history
                    if let sync { ItemProcessing(item: item, sync: sync) }
                }
                .padding(.horizontal, Tide.pageMargin)
                .padding(.top, 18)
                .padding(.bottom, 120)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { sideInsets = $0 }
    }

    /// 想法、笔记和待办：正文就地可改。
    @ViewBuilder private func plain(_ item: InboxItem) -> some View {
        tag(item)
        placement(item)
        syncState(item)
        actions(item)
        if let title = HomeList.givenTitle(item), title != item.text {
            Text(title).tideFont(20, .semibold).foregroundStyle(Tide.ink).textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("detail.title")
        }
        TextField(attachmentOnly(item) ? "补一句说明（可不写）" : "正文", text: Binding(get: { model.editingText(current) }, set: {
            model.beginEdit(current)
            model.setEditingText(current, $0)
        }), axis: .vertical)
            .tideFont(16.5)
            .foregroundStyle(Tide.ink)
            .tint(Tide.teal)
            .lineSpacing(5)
            .focused($editing)
            .accessibilityLabel("正文，可直接修改")
            .accessibilityIdentifier("detail.text")
        // 只有附件的记录本来就没有正文。
        if model.editingText(current).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !attachmentOnly(item) {
            Text("正文不能为空；离开后保留原来的内容。").tideFont(13).foregroundStyle(Tide.rust)
        }
    }

    /// 归档和书签要看得出来；另一台设备只在确知时才说。
    @ViewBuilder private func placement(_ item: InboxItem) -> some View {
        let words = Reading.placement(item, detail: detail, now: model.dates.now)
        if !words.isEmpty {
            Text(words.joined(separator: " · ")).tideFont(13).foregroundStyle(Tide.sub)
                .accessibilityIdentifier("detail.placement")
        }
    }

    @ViewBuilder private func notes(_ item: InboxItem) -> some View {
        let notes = ([item.shareNote ?? ""] + (detail?.captureNotes ?? [])).filter { !$0.isEmpty }
        if !notes.isEmpty { quoted("你的备注", notes.joined(separator: "\n\n")) }
    }

    /// 改过字以后，收下时的原话收在一句话后面。
    @ViewBuilder private func original(_ item: InboxItem) -> some View {
        if item.kind != .article, let text = detail?.originalText, !text.isEmpty,
           text.trimmingCharacters(in: .whitespacesAndNewlines)
            != item.text.trimmingCharacters(in: .whitespacesAndNewlines) {
            TidePill(title: showOriginal ? "收起最初写的" : "看最初写的", primary: false) { showOriginal.toggle() }
                .accessibilityIdentifier("detail.original")
            if showOriginal { quoted("最初写的", text) }
        }
    }

    @ViewBuilder private var history: some View {
        let dropped = model.item(current)?.taskStatus == "dropped"
        // 最新的在上面；取消整件事只会是最后一步。
        let rows = (detail?.reminderHistory ?? []).reversed().enumerated().compactMap { index, change -> (String, Date)? in
            HomeText.historyWord(change, dates: model.dates, dropped: index == 0 && dropped).map { ($0, change.at) }
        }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("提醒记录").tideFont(12.5, .semibold).foregroundStyle(Tide.teal).accessibilityAddTraits(.isHeader)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(row.0).tideFont(13.5).foregroundStyle(Tide.body)
                        Spacer(minLength: 8)
                        Text(model.dates.headline(row.1)).tideFont(12.5).foregroundStyle(Tide.sub)
                    }
                }
            }
        }
    }

    private func attachmentOnly(_ item: InboxItem) -> Bool { item.text.isEmpty && !item.attachments.isEmpty }

    private func quoted(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).tideFont(12.5, .semibold).foregroundStyle(Tide.teal)
            Text(text).tideFont(15).foregroundStyle(Tide.body).textSelection(.enabled)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tide.mint, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    /// 已有对话时保留直达入口；空对话时直接用底部回话条发起聊一聊。
    @ViewBuilder private func talkEntry(_ item: InboxItem) -> some View {
        if sync?.assistant != nil, hasConversation {
            TidePill(title: "看聊过的（\(conversationCount) 条）", glyph: .spark, primary: false) {
                editing = false
                replyFocused = false
                Task {
                    guard await model.commitEdit(current) else { return }
                    open(.talk(current, message: nil))
                }
            }
            .accessibilityIdentifier("detail.talk")
        }
    }

    // MARK: 底部回话条与左下角「更多」（与安卓同布局）

    private var replyDraftText: Binding<String> {
        Binding(get: { talk.draft.text }, set: { talk.type($0) })
    }

    private func detailDock(_ item: InboxItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let problem = talk.problem {
                Text(problem).tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
                    .padding(.horizontal, 18)
                    .accessibilityIdentifier("detail.reply.problem")
            }
            if talk.importing > 0 {
                Text("正在存附件。").tideFont(13).foregroundStyle(Tide.sub)
                    .padding(.horizontal, 18)
            }
            if picking {
                AttachmentSourceRow { chosen in
                    withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)) {
                        picking = false
                    }
                    source = chosen
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !talk.draft.attachments.isEmpty {
                AttachmentStrip(model: model, attachments: talk.draft.attachments) { id in
                    Task { await talk.remove(id) }
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                if !replyFocused, model.records != nil {
                    Button {
                        editing = false
                        replyFocused = false
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        choosing = true
                    } label: {
                        HStack(spacing: 3.6) {
                            ForEach(0..<3, id: \.self) { _ in
                                Circle().fill(Tide.teal).frame(width: 3.6, height: 3.6)
                            }
                        }
                        .frame(width: 48, height: 48)
                    }
                    .buttonStyle(TidePressStyle(shape: AnyShape(Circle()), base: Tide.field))
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("detail.space")) } action: {
                        moreAnchor = $0
                    }
                    .padding(.bottom, 2)
                    .accessibilityLabel("更多")
                    .accessibilityIdentifier("detail.more")
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.82).combined(with: .opacity),
                        removal: .scale(scale: 0.82).combined(with: .opacity)
                    ))
                }

                replyPill(item)
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 8)
            .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.82), value: replyFocused)
        }
        .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.82), value: picking)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tide.paper.ignoresSafeArea(edges: [.bottom, .horizontal]))
    }

    private func replyPill(_ item: InboxItem) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        let hasDraft = !talk.draft.isEmpty
        return HStack(alignment: .bottom, spacing: 4) {
            if replyFocused, model.media != nil {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.76)) {
                        picking.toggle()
                    }
                } label: {
                    TideIcon(.plus, size: 19)
                        .foregroundStyle(Tide.teal)
                        .rotationEffect(.degrees(picking ? 45 : 0))
                        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.72), value: picking)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(TidePressStyle(shape: AnyShape(Circle())))
                .disabled(talk.sending)
                .padding(.leading, 4)
                .padding(.bottom, 4)
                .accessibilityLabel(picking ? "收起附件" : "添加附件")
                .accessibilityIdentifier("detail.reply.add")
                .transition(.asymmetric(
                    insertion: .scale(scale: 0.72).combined(with: .opacity),
                    removal: .scale(scale: 0.72).combined(with: .opacity)
                ))
            }

            TextField(TalkText.detailHint(kind: item.kind, replying: talk.replying), text: replyDraftText, axis: .vertical)
                .lineLimit(1...4)
                .tideFont(16)
                .foregroundStyle(Tide.ink)
                .tint(Tide.teal)
                .focused($replyFocused)
                .disabled(!talk.ready || talk.sending)
                .padding(.leading, (replyFocused && model.media != nil) ? 2 : 18)
                .padding(.trailing, hasDraft || canVoiceReply ? 4 : 18)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .accessibilityIdentifier("detail.reply.text")

            if hasDraft {
                Button { sendReply() } label: {
                    Group {
                        if talk.sending {
                            ProgressView().tint(Tide.onFill)
                        } else {
                            TideIcon(.up, size: 18, weight: 2.1).foregroundStyle(Tide.onFill)
                        }
                    }
                    .frame(width: 40, height: 40)
                    .background(Tide.fill, in: Circle())
                    .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .disabled(talk.sending || talk.importing > 0)
                .padding(.trailing, 4)
                .padding(.bottom, 4)
                .accessibilityLabel("发送")
                .accessibilityIdentifier("detail.reply.send")
                .transition(.scale(scale: 0.75).combined(with: .opacity))
            } else if canVoiceReply, let recorder {
                TideIcon(.mic, size: 19)
                    .foregroundStyle(Tide.teal)
                    .frame(width: 44, height: 44)
                    .holdToRecord(recorder, immediate: true) { recorder.start(.tap) }
                    .padding(.trailing, 4)
                    .padding(.bottom, 4)
                    .accessibilityElement()
                    .accessibilityLabel("说一句")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { recorder.start(.tap) }
                    .accessibilityIdentifier("detail.reply.mic")
                    .transition(.scale(scale: 0.75).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.80), value: replyFocused)
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.78), value: hasDraft)
        .background(Tide.raised, in: shape)
        .overlay(shape.stroke(Tide.stroke, lineWidth: 1))
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08), radius: 10, y: 4)
    }

    private var canVoiceReply: Bool {
        canSendReply && !talk.replying && recorder?.isAvailable == true
    }

    private func sendReply() {
        editing = false
        replyFocused = false
        let targetID = current
        Task {
            guard await model.commitEdit(targetID) else { return }
            if canSendReply {
                if await talk.send() {
                    open(.talk(targetID, message: nil))
                }
            } else {
                await talk.flush()
                open(.talk(targetID, message: nil))
            }
        }
    }

    /// 转写是服务器给的另一份内容，和原话分开放；失败和不可用照原因说。
    @ViewBuilder private func transcript(_ item: InboxItem) -> some View {
        if let transcript = item.transcript {
            switch transcript.state {
            case .succeeded:
                if let text = transcript.text, !text.isEmpty { quoted("录音转写", text) }
            case .pending:
                Text("正在转写录音").tideFont(13).foregroundStyle(Tide.sub)
            case .failed, .unavailable:
                Text(transcript.message ?? "这段录音没能转成文字，原录音还在。").tideFont(13).foregroundStyle(Tide.sub)
            }
        }
    }

    private func seaHead(_ item: InboxItem) -> some View {
        let dates = model.dates
        let done = item.completedAt != nil
        let due = !done && item.reminderAt.map { $0 <= dates.now } == true
        return GeometryReader { geometry in
            let bleed = sideInsets.leading + sideInsets.trailing
            let width = geometry.size.width + bleed
            SeaScene(width: width, height: 240 + SeaGeometry.bleedDepth(bleed, width: width),
                     night: colorScheme == .dark ? 1 : 0, boatOffset: -140,
                     side: max(0, sideInsets.trailing - sideInsets.leading))
                .frame(height: 240, alignment: .top)
                .clipped()
                .seaBleed(width: geometry.size.width, sideInsets)
        }
        .frame(height: 240)
        .overlay(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 2) {
                Text(done ? "做完了" : item.taskStatus == "dropped" ? "已取消" : item.taskStatus == "paused" ? "先放着"
                     : item.reminderAt == nil ? "没定时间" : due ? "已到期" : "提醒时间")
                    .tideFont(12.5, .semibold)
                    .foregroundStyle(due ? Tide.onSkyDue : Tide.onSkyTeal)
                if let at = item.reminderAt {
                    Num(dates.clock(at), size: 48).foregroundStyle(Tide.onSky)
                    Text(dates.headline(at)).tideFont(14).foregroundStyle(Tide.onSky)
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .padding(.horizontal, Tide.pageMargin)
            .padding(.top, 16)
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private func syncState(_ item: InboxItem) -> some View {
        if let conflict = sync?.status?.conflicts.first(where: { $0.itemID == current }) {
            TideNotice(glyph: .history, title: "两边改得不一样，两版都留着", isError: true, actionTitle: "去选一版") {
                open(.conflict(conflict.id))
            }
        } else if sync?.status?.connection != nil, sync?.status?.pending.contains(where: { $0.itemID == current }) == true {
            Text("还没传到服务器").tideFont(13).foregroundStyle(Tide.sub)
        }
        if model.hasEditClash(current) {
            VStack(alignment: .leading, spacing: 8) {
                Text("这条记录刚在别处改过。").tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
                Text(item.text).tideFont(13.5).foregroundStyle(Tide.body).lineLimit(4)
                HStack(spacing: 10) {
                    TidePill(title: "用我正在改的") {
                        editing = false
                        Task { await model.resolveEditClash(current, keepMine: true) }
                    }
                    TidePill(title: "看最新的", primary: false) {
                        editing = false
                        Task { await model.resolveEditClash(current, keepMine: false) }
                    }
                }
            }
            .padding(14)
            .background(Tide.warn, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private func tag(_ item: InboxItem) -> some View {
        let note = HomeList.reminderDetail(item, now: model.dates.now, notificationsOff: notificationsOff)
        let fixable = item.reminderState == .denied
            || (notificationsOff && item.completedAt == nil && item.reminderAt.map { $0 <= model.dates.now } == true)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(item.kind.tileInk).frame(width: 7, height: 7)
                Text(item.kind.label).tideFont(13, .semibold).foregroundStyle(item.kind.tileInk)
                Spacer()
                Text("\(model.dates.monthDay(item.createdAt)) \(model.dates.clock(item.createdAt)) 收下")
                    .tideFont(13).foregroundStyle(Tide.sub)
            }
            Text("存在这台手机上").tideFont(13).foregroundStyle(Tide.sub)
            if !note.isEmpty {
                TideNotice(glyph: .bell, title: note, actionTitle: fixable ? "去打开" : nil,
                           action: fixable ? { openNotificationSettings() } : nil)
            }
        }
    }

    @ViewBuilder private func actions(_ item: InboxItem) -> some View {
        let busy = model.busy.contains(current)
        // 完成和定时间只有待办能做，别的类型放了按钮也存不进去。
        if item.kind == .task && model.records != nil
            && (item.completedAt != nil || item.setAside) {
            TidePill(title: "重新打开", primary: false, enabled: !busy) { Task { await model.reopen(current) } }
                .accessibilityIdentifier("detail.reopen")
        } else if item.completedAt == nil && item.kind == .task {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons(item, busy: busy) }
                VStack(alignment: .leading, spacing: 10) { buttons(item, busy: busy) }
            }
        }
    }

    @ViewBuilder private func buttons(_ item: InboxItem, busy: Bool) -> some View {
        TidePill(title: "完成", glyph: .tick, enabled: !busy) {
            editing = false
            Task {
                guard await model.commitEdit(current) else { return }
                if await model.complete(current) { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            }
        }
        .fixedSize()
        .accessibilityIdentifier("detail.complete")
        TidePill(title: item.reminderAt == nil ? "定个提醒时间" : "改时间", glyph: .clock, primary: false, enabled: !busy) {
            editing = false
            Task {
                guard await model.commitEdit(current) else { return }
                reschedule(current)
            }
        }
        .fixedSize()
        .accessibilityIdentifier("detail.reschedule")
    }

    private func save() {
        editing = false
        Task { await model.commitEdit(current) }
    }
}

/// 二级页上的回执条。
private struct PageToast: ViewModifier {
    let model: HomeModel

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if let toast = model.visibleToast {
                ToastView(toast: toast, onUndo: { Task { await model.undo(toast) } },
                          onClose: { model.dismissToast(toast.id) })
                    .padding(.bottom, 8)
            }
        }
    }
}

extension View {
    func pageToast(_ model: HomeModel) -> some View { modifier(PageToast(model: model)) }
}
