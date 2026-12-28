import AppKit
import SwiftUI

extension Citation {
    func detailTab(for kind: Kind?) -> Store.DetailTab {
        if paragraphId?.hasPrefix("message-") == true { return .discussion }
        guard let paragraphId, !paragraphId.isEmpty, kind == .article else { return .reading }
        return .snapshot
    }

    var detailAnchor: String? {
        guard let paragraphId, !paragraphId.isEmpty else { return nil }
        if paragraphId.hasPrefix("message-"), let id = UUID(uuidString: String(paragraphId.dropFirst(8))) {
            return "message-\(id.uuidString)"
        }
        return paragraphId
    }
}

extension Store {
    @discardableResult
    func openDetailCitation(_ citation: Citation, returnTo: ReturnContext? = nil) -> Bool {
        guard let entry = entries.first(where: { $0.id == citation.entryId }) else { return false }
        let tab = citation.detailTab(for: entry.kind)
        open(entry.id, tab: tab, anchor: tab == .reading ? nil : citation.detailAnchor, returnTo: returnTo)
        return true
    }
}

struct DetailView: View {
    @ObservedObject var store: Store
    let entry: Entry
    @ObservedObject var drafts = DetailDrafts.shared
    @StateObject var playback = Playback()
    @State var composerDropTargeted = false
    @State var bodyDraft = ""
    @State var partial = false
    @State var showSupplement = false
    @State var showCaptureCorrection = false
    @State var correctedText = ""
    @State var showDate = false
    @State var showQuickTime = false
    /// 点了某个时段后，选时间先停在那个时刻。
    @State var timeStart: Date?
    @State var showDelete = false
    @State var showDiscardEdit = false
    /// 正文保存失败时的说明；草稿原样留着。
    @State var editError: String?
    /// 每点一次「全部 N 项」加一。
    @State var marksJump = 0
    @State var copiedMessageId: UUID?
    @FocusState var composerFocused: Bool
    @FocusState var editorFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var waitingForReply: Bool {
        store.api != nil && (store.isProcessing(entry.id) || entry.messages.contains { ["queued", "running"].contains($0.status ?? "") })
    }

    var hasOfflineQueuedReply: Bool {
        store.api == nil && (
            store.library.intents.contains { $0.entryId == entry.id && ($0.action == .reply || $0.action == .analyze) }
            || entry.messages.contains { ["queued", "running"].contains($0.status ?? "") }
        )
    }

    /// 本机资料库读不出来时写入已暂停，界面上的写操作一起停用。
    var readOnly: Bool { store.storageError != nil }

    private var showsComposer: Bool {
        store.tab == .discussion
    }

    /// 提炼、记录页底下的提问入口；待办和原文页没有。
    private var showsAskBar: Bool {
        store.tab == .reading && entry.kind != .task
    }

    var body: some View {
        VStack(spacing: 0) {
            // 待办的书签、分享、更多写在海面上，纸面顶上是动作
            if entry.kind == .task {
                todoBar
            } else {
                ReadingBar(store: store, entry: entry, onDelete: { showDelete = true })
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        page
                    }
                    .frame(maxWidth: 640, alignment: .leading)
                    .padding(.horizontal, 44).padding(.top, 18).padding(.bottom, 32)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .paperScrollbars()
                }
                // macOS 上滚动区域默认不裁剪，正文会画到顶栏上。
                .clipped()
                .onChange(of: marksJump) { _, _ in
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                        proxy.scrollTo("assessments", anchor: .top)
                    }
                }
                .onChange(of: store.anchor) { _, _ in moveToAnchor(using: proxy) }
                .onChange(of: entry.paragraphs) { _, _ in moveToAnchor(using: proxy) }
                .onChange(of: store.tab) { _, _ in moveToAnchor(using: proxy) }
                .onChange(of: entry.messages.last?.id) { _, _ in
                    guard store.tab == .discussion else { return }
                    if store.anchor == nil {
                        proxy.scrollTo("thread-end", anchor: .bottom)
                    } else {
                        moveToAnchor(using: proxy)
                    }
                }
                .onAppear {
                    moveToAnchor(using: proxy)
                    if store.tab == .discussion && store.anchor == nil {
                        DispatchQueue.main.async { proxy.scrollTo("thread-end", anchor: .bottom) }
                    }
                }
            }
            if showsComposer { composer }
            if showsAskBar { askBar }
        }
        .background(Palette.paper)
        .foregroundStyle(Palette.ink)
        .task(id: entry.snapshotId) { await store.loadDetails(entry.id) }
        .sheet(isPresented: $showSupplement) { manualSheet }
        .sheet(isPresented: $showDate, onDismiss: { timeStart = nil }) { timeSheet }
        .sheet(isPresented: $showCaptureCorrection) { correctionSheet }
        .confirmationDialog("删除这条记录？", isPresented: $showDelete, titleVisibility: .visible) {
            Button("删除记录", role: .destructive) { store.delete(entry); Task { await store.sync() } }
            Button("留着", role: .cancel) {}
        } message: { Text("会从列表和搜索里移除，不能撤销。已经写进知识库的那份会留着。") }
        .confirmationDialog("丢掉这次改动？", isPresented: $showDiscardEdit, titleVisibility: .visible) {
            Button("丢掉改动", role: .destructive) { drafts.edits[entry.id] = nil; editError = nil }
            Button("继续改", role: .cancel) {}
        }
        .onDisappear { playback.stop() }
    }

    @ViewBuilder private var page: some View {
        switch store.tab {
        case .reading:
            if entry.kind == .article && !entry.hasNothingToExtract {
                articlePage
            } else if entry.kind == .task {
                taskPage
            } else {
                recordPage
            }
        case .snapshot: snapshot
        case .discussion:
            topCards
            discussion
        }
    }

    private func moveToAnchor(using proxy: ScrollViewProxy) {
        guard let anchor = store.anchor else { return }
        let tab = store.tab
        DispatchQueue.main.async {
            guard store.current?.id == entry.id, store.anchor == anchor, store.tab == tab else { return }
            proxy.scrollTo(anchor, anchor: .center)
        }
    }

    func title(_ text: String) -> some View {
        Text(text)
            .font(.ui(24, .semibold))
            .lineSpacing(5)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    /// 冲突、同步失败和待确认的语音改动，三个页签都要看得到。
    @ViewBuilder var topCards: some View {
        if let message = store.storageError {
            StateCard(icon: .lock, title: "现在只能看，不能改", detail: message, tone: .err) {
                ActionButton(title: "复制原文", icon: .copy, face: .mint, height: .small) { copy(entry.originalText) }
            }
        }
        if let conflict = store.library.conflicts[entry.id.wire] {
            conflictCard(conflict)
        }
        syncFailureCard
        voiceWaiting
        if let proposals = entry.voiceProposals?.filter({ $0.status == "pending" }), !proposals.isEmpty {
            ForEach(proposals) { proposal in
                VoiceProposalCard(store: store, entry: entry, proposal: proposal) { targetId in
                    store.open(targetId)
                }
            }
        }
    }

    /// 从待办里说的那句话，还在等服务器转写和对时间。
    @ViewBuilder private var voiceWaiting: some View {
        if let target = entry.captureContextItemId, entry.audioId != nil,
           entry.voiceProposals?.isEmpty != false,
           store.isProcessing(entry.id) || entry.serverTranscription?.state == "pending" {
            VStack(alignment: .leading, spacing: 6) {
                VoiceBar(phase: .waiting(store.api == nil ? "录音已存本机，连上服务器后再对时间" : "听到了，正在对时间"))
                if store.entries.contains(where: { $0.id == target }) {
                    ActionButton(title: "查看原待办", face: .quiet, height: .small) { store.open(target) }
                }
            }
        }
    }

    /// 待办的原话和附件，原文页没有快照时也用它。
    func original(showHeading: Bool, showText: Bool) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            if showHeading { SectionTitle("原始记录") }
            if showText {
                Text(entry.originalText.isEmpty ? (entry.audioId != nil ? "语音原件见上方回听。" : "附件原件见下方。") : entry.originalText)
                    .readingText().textSelection(.enabled)
            }
            originalExtras(shown: entry.originalText)
        }
    }

    /// `shown` 是正文处已经显示过的文字，重复的不再列。
    @ViewBuilder func originalExtras(shown: String) -> some View {
        if let atts = entry.attachments?.filter({ $0.kind != "audio" }), !atts.isEmpty {
            AttachmentsGalleryView(attachments: atts, store: store)
        }
        if let original = entry.originalBeforeCorrection {
            ActionButton(title: "复制修正前的原始输入", icon: .copy, face: .plain, height: .small) { copy(original) }
        }
        if let transcription = entry.bodyText, transcription != shown, transcription != entry.originalText,
           transcription != entry.serverTranscription?.text, !transcription.isEmpty {
            SectionTitle("转写或整理后的文字")
            Text(transcription).readingText().textSelection(.enabled)
        }
        if let speech = entry.serverTranscription {
            if let text = speech.text, !text.isEmpty {
                if text != shown {
                    HStack(spacing: 10) {
                        SectionTitle("服务器转写")
                        if let provider = speech.provider { Text(provider).font(.ui(12)).foregroundStyle(Palette.sub) }
                    }
                    Text(text).readingText().textSelection(.enabled)
                }
            } else if let error = speech.error {
                FailureLabel("服务器转写失败：\(error)")
            } else if speech.state == "pending" {
                Text("等待服务器转写").font(.ui(13)).foregroundStyle(Palette.sub)
            }
        }
        if let notes = entry.captureNotes, !notes.isEmpty {
            SectionTitle("重复收录时的附言")
            ForEach(Array(notes.enumerated()), id: \.offset) { _, note in Text(note).readingText().textSelection(.enabled) }
        }
        if let supps = entry.supplements, !supps.isEmpty {
            SectionTitle("语音补充")
            ForEach(supps) { supp in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(supp.text).readingText().textSelection(.enabled)
                    Spacer()
                    if let srcId = supp.sourceItemId, store.entries.contains(where: { $0.id == srcId }) {
                        ActionButton(title: "回听补充录音", face: .plain, height: .small) { store.open(srcId) }
                    }
                }
            }
        }
    }

    // MARK: - 待办

    @ViewBuilder private var taskPage: some View {
        topCards
        VStack(alignment: .leading, spacing: 8) {
            title(entry.displayTitle)
            taskOriginal
            sourceLine
        }
        if let id = entry.audioId { AudioBar(id: id, store: store, playback: playback) }
        if !Store.isClosed(entry) {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("改这条待办")
                TaskFollowupVoiceBar(store: store, entry: entry)
            }
        }
        links
        if let history = entry.reminder?.history, !history.isEmpty {
            ReminderHistory(lines: history)
        }
    }

    /// 纸面顶上固定的一行：这条现在能做什么，再切记录和对话。
    private var todoBar: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let card = store.reminderPresentation(entry, now: context.date)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    TodoActions(card: card, confirmEnabled: (entry.reminder?.date ?? .distantPast) > context.date,
                                menuShown: $showQuickTime, perform: perform) {
                        QuickTimeMenu(pick: { showQuickTime = false; updateReminder(.scheduled, date: $0) },
                                      custom: { showQuickTime = false; showDate = true })
                    }
                        .disabled(readOnly)
                    Spacer(minLength: 0)
                    Segmented(options: [(value: Store.DetailTab.reading, title: "记录"), (value: .discussion, title: "对话")],
                              selection: Binding(get: { store.tab == .snapshot ? .reading : store.tab },
                                                 set: { store.anchor = nil; store.tab = $0 }))
                        .fixedSize()
                }
                if let note = card.note {
                    Text(note).font(.ui(12.5))
                        .foregroundStyle(card.tone == .rust ? Palette.rust : Palette.sub)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 44).padding(.top, 24).padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var timeSheet: some View {
        ReminderPickerSheet(title: entry.displayTitle, existing: entry.reminder?.date, start: timeStart,
                            confirm: { updateReminder(.scheduled, date: $0); showDate = false },
                            remove: entry.reminder?.status == .scheduled
                                ? { updateReminder(.undated); showDate = false } : nil)
    }

    private func perform(_ action: ReminderPresentation.Action) {
        switch action {
        case .confirm:
            if let date = entry.reminder?.date { updateReminder(.scheduled, date: date) }
        case .change:
            showQuickTime = true
        case .add:
            // 只说了时段时，这个按钮是「选别的时间」
            if entry.reminder?.ambiguousTimes?.isEmpty == false { showDate = true } else { showQuickTime = true }
        case .pickTime(let time):
            timeStart = Self.next(time, now: Date())
            showDate = true
        case .dismiss, .cancel: updateReminder(.undated)
        case .complete: updateReminder(.completed)
        case .snooze: updateReminder(.scheduled, date: Date().addingTimeInterval(3600))
        case .restore:
            store.reopen(entry)
            Task { await store.sync() }
        case .openSettings:
            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
        case .retry:
            Task { await store.refreshNotifications() }
        }
    }

    /// 「15:00」下一次到来的时间。
    static func next(_ time: String, now: Date) -> Date? {
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        return Calendar.current.nextDate(after: now, matching: DateComponents(hour: parts[0], minute: parts[1]),
                                         matchingPolicy: .nextTime)
    }

    /// 待办：标题之外还有内容时才接在标题下，不加小标题；没有内容时整块不占位。
    static func taskOriginalHasExtras(_ entry: Entry) -> Bool {
        entry.attachments?.contains { $0.kind != "audio" } == true
            || entry.originalBeforeCorrection != nil || entry.serverTranscription != nil
            || entry.captureNotes?.isEmpty == false
            || entry.supplements?.isEmpty == false
            || entry.bodyText.map { !$0.isEmpty && $0 != entry.originalText } == true
    }

    @ViewBuilder private var taskOriginal: some View {
        let typed = entry.originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        let showText = !typed.isEmpty && typed != entry.displayTitle
        if showText || Self.taskOriginalHasExtras(entry) { original(showHeading: false, showText: showText) }
    }

    func updateReminder(_ status: Reminder.Status, date: Date? = nil) {
        store.changeReminder(entry, status, date: date)
        Task { await store.sync() }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
