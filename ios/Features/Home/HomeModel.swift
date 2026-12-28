import Foundation
import Observation

struct HomeToast: Equatable, Identifiable {
    enum Action: Equatable { case captured, completed, rescheduled, edited, info, error }

    let id = UUID()
    var action: Action
    var title: String
    var detail: String?
    var undoID: UUID?
    var itemID: UUID?
    /// 存储给的撤销到期时间，过了就没有撤销入口。
    var undoUntil: Date?
    /// 语音回执上还能改的「主动思考」选择；nil 表示没有这个选择。
    var reflection: CaptureReflection?
    fileprivate var draftRevision = 0
    /// 出现时叠了几层页面；更深的页面上不露面。
    fileprivate var depth = 0
}

/// 写字面板里提醒时间那一行的状态。
enum PanelTime: Equatable {
    /// 不是待办。
    case hidden
    /// 用户在时间页或快捷项里选定的。
    case chosen(Date)
    /// 文字里写明的钟点；面板上照实显示，收下即生效，可点「不用提醒」。
    case written(Date)
    /// 只说了时段，问一句，点了才算。
    case suggested(Date)
    case off
    case none
}

/// 首页的状态与本机存储的唯一往来口。所有存储调用排成一队，旧草稿不会盖住新内容。
@MainActor
@Observable
final class HomeModel {
    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    private struct EditBuffer {
        let base: String
        var text: String
    }

    let store: any InboxStore
    /// nil 时界面不放任何录音和附件入口。
    let media: (any InboxCaptureMedia)?
    /// 界面自己记的草稿和说明放在哪。由装配方按账号给，换账号后互相看不到。
    let local: UserDefaults
    /// 每次写入时向存储要多长的撤销期：读屏开着时更长。
    @ObservationIgnored private let undoWindow: () -> TimeInterval
    @ObservationIgnored private let clock: () -> Date
    var calendar: Calendar

    private(set) var phase = Phase.loading
    private(set) var items: [InboxItem] = []
    /// 有记录在等服务端出结果。
    var processing: Bool { items.contains { $0.activity?.running == true } }
    /// 归档的记录不在首页出现，查找和详情仍要找得到。
    private(set) var archived: [InboxItem] = []
    /// 每从存储重读一次加一；详情页据此重读提炼和原文。
    private(set) var reads = 0
    private(set) var draft = InboxDraft()
    private(set) var now: Date
    private(set) var toast: HomeToast?
    private var depth = 0
    private(set) var saving = false
    private(set) var panelError: String?
    private(set) var draftUnsaved = false
    private(set) var busy: Set<UUID> = []
    private(set) var justDone: JustDone?
    /// 海面「撤销完成」用做完时的那张回执，回执条消失后仍然有效。
    private(set) var justDoneUndo: HomeToast?
    /// 本机每写成一次加一；界面据此在撤销期过后催一次发送。
    private(set) var writes = 0

    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var draftSaveQueued = false
    @ObservationIgnored private var draftRevision = 0
    /// 上次没存成的收下：同样的内容重试时沿用同一个 ID，不会收成两条。
    @ObservationIgnored private var attempt: (id: UUID, draft: InboxDraft)?
    private var buffers: [UUID: EditBuffer] = [:]
    /// 能不能选「主动思考」，由同步状态决定。
    var reflectionAccess = ReflectionAccess.unconnected
    /// 没有记录也没有草稿引用的原件：等用户决定收下还是不要。
    private(set) var recovery: [CaptureRecovery] = []
    /// 正在往记录里放的原件，不算「没存成」。
    @ObservationIgnored private var heldMedia: Set<UUID> = []
    private(set) var importing = 0
    /// 语音每收下一条加一，首页据此滚到顶上。
    private(set) var voiceCaptures = 0

    init(store: any InboxStore, media: (any InboxCaptureMedia)? = nil, local: UserDefaults = .standard,
         calendar: Calendar = .autoupdatingCurrent,
         undoWindow: @escaping () -> TimeInterval = { 4 }, clock: @escaping () -> Date = { Date() }) {
        self.store = store
        self.media = media
        self.local = local
        self.undoWindow = undoWindow
        self.calendar = calendar
        self.clock = clock
        now = clock()
    }

    var dates: HomeDates { HomeDates(now: now, calendar: calendar) }
    var headline: HomeHeadline { HomeList.headline(items, dates: dates, justDone: justDone) }
    var isBlank: Bool { phase == .ready && items.isEmpty }

    func item(_ id: UUID) -> InboxItem? { items.first { $0.id == id } ?? archived.first { $0.id == id } }

    private func take(_ snapshot: InboxSnapshot) {
        items = snapshot.items
        archived = snapshot.archived
        reads += 1
        Task { await sweepDeletedDrafts() }
    }

    /// 调用时就排进队尾，顺序在这里确定；状态在队内写回。
    private func enqueue<T>(_ operation: @escaping @MainActor () async throws -> T) -> Task<T, Error> {
        let previous = tail
        let task = Task { @MainActor () async throws -> T in
            await previous?.value
            return try await operation()
        }
        tail = Task { _ = try? await task.value }
        return task
    }

    /// 等队里的操作都做完（测试和退到后台时用）。
    func drain() async { await tail?.value }

    func show(_ toast: HomeToast) {
        var toast = toast
        toast.draftRevision = draftRevision
        toast.depth = depth
        self.toast = toast
        if let undoID = toast.undoID, let until = toast.undoUntil {
            // 比存储端早一点收起，点得到的撤销一定还有效。
            let left = max(0, until.timeIntervalSinceNow - 0.2)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(left))
                self?.expireUndo(undoID)
            }
        }
    }

    /// 回执带撤销凭证。存储没给到期时间时按默认 4 秒算。
    func receiptToast(_ action: HomeToast.Action, title: String, detail: String? = nil,
                              receipt: InboxReceipt, itemID: UUID) -> HomeToast {
        HomeToast(action: action, title: title, detail: detail, undoID: receipt.undoID, itemID: itemID,
                  undoUntil: receipt.undoUntil ?? Date().addingTimeInterval(4))
    }

    /// 页面上该露面的回执。进了更深的页面就收着，退回来还在。
    var visibleToast: HomeToast? {
        guard let toast, toast.depth >= depth else { return nil }
        return toast
    }

    /// 页面叠的层数变了。往里走时，没有可撤销内容的回执直接收掉。
    func moved(toDepth count: Int) {
        depth = count
        guard var current = toast else { return }
        if current.depth < count {
            if current.undoID == nil { toast = nil }
        } else if current.depth > count {
            current.depth = count
            toast = current
        }
    }

    private func expireUndo(_ undoID: UUID) {
        // 改过选择的回执重新计时，先前排下的到期不能收走它的撤销。
        if toast?.undoID == undoID, (toast?.undoUntil?.timeIntervalSinceNow ?? 0) < 0.5 {
            toast?.undoID = nil
            toast?.reflection = nil
            // 收着的回执过了撤销期就没有用了，退回来不再冒出来。
            if let current = toast, current.depth < depth { toast = nil }
        }
        if justDoneUndo?.undoID == undoID { justDoneUndo = nil }
    }

    func fail(_ title: String) { show(HomeToast(action: .error, title: title)) }

    func dismissToast(_ id: UUID) {
        if toast?.id == id { toast = nil }
    }

    func tick() { now = clock() }

    /// 离开首页，「今天的提醒都完成了」收起。
    func leaveHome() { justDone = nil }

    func clearJustDone() { justDone = nil }

    /// 删掉或整页改过以后，详情页留着的编辑框内容作废。
    func forgetEdit(_ id: UUID) { buffers[id] = nil }

    // MARK: 读取

    func load() async {
        phase = .loading
        tick()
        do {
            try await enqueue {
                let snapshot = try await self.store.load()
                self.take(snapshot)
                self.draft = snapshot.draft
                self.phase = .ready
            }.value
        } catch {
            phase = .failed("没能读出本机记录。内容没有被改动，请再试一次。")
            return
        }
        Task { await reconcile() }
    }

    /// 回到前台或提醒变化后核对本机通知。失败时保留原状态，不冒充已登记。
    func reconcile() async {
        guard phase == .ready else { return }
        tick()
        // 后台挂起期间到期的撤销入口，回来立刻收掉。
        for expired in [toast, justDoneUndo] {
            if let id = expired?.undoID, let until = expired?.undoUntil, until <= Date() { expireUndo(id) }
        }
        // 通知系统可能很慢（首次启动、系统授权框挂着），不能排在写入队列里挡住保存；
        // 核对完再排队重读，免得用旧快照盖掉这期间写下的内容。
        guard (try? await store.reconcileReminders()) != nil else { return }
        try? await enqueue {
            self.take(try await self.store.load())
        }.value
    }

    /// 同步或分享导入以后只换记录，正在写的草稿和编辑框不动。
    func refreshItems() async {
        guard phase == .ready else { return }
        tick()
        try? await enqueue {
            self.take(try await self.store.load())
        }.value
        Task { await reconcile() }
    }

    func announce(_ title: String) { show(HomeToast(action: .info, title: title)) }

    // MARK: 草稿

    private func editDraft(_ change: (inout InboxDraft) -> Void) {
        guard phase == .ready, !saving else { return }
        var next = draft
        change(&next)
        guard next != draft else { return }
        draft = next
        draftRevision += 1
        panelError = nil
        persistDraft()
    }

    /// 连续输入只排一次保存，轮到它时写当时最新的草稿。
    private func persistDraft() {
        guard !draftSaveQueued else { return }
        draftSaveQueued = true
        _ = enqueue {
            self.draftSaveQueued = false
            do {
                try await self.store.saveDraft(self.draft)
                self.draftUnsaved = false
            } catch {
                self.draftUnsaved = true
            }
        }
    }

    func flushDraft() {
        if draftUnsaved { persistDraft() }
    }

    func setText(_ text: String) {
        editDraft {
            $0.text = text
            // 整条删空就是另起一条，「不用提醒」不带过去。
            if text.isEmpty { $0.reminderSuppressed = nil }
        }
    }

    /// 写字面板里的「主动思考」，默认开。
    func setThinking(_ on: Bool) {
        editDraft { $0.reflection = on ? nil : .saveOnly }
    }

    func chooseKind(_ kind: InboxKind) {
        editDraft {
            $0.selectedKind = kind
            if kind != .task { $0.reminderAt = nil }
        }
    }

    func chooseTime(_ date: Date) {
        editDraft {
            $0.selectedKind = .task
            $0.reminderSuppressed = nil
            $0.reminderAt = date
        }
    }

    /// 「不用提醒」随草稿一起存下，恢复后不会又按文字里的时间提醒。
    func removeReminder() {
        editDraft {
            $0.selectedKind = .task
            $0.reminderSuppressed = true
            $0.reminderAt = nil
        }
    }

    var panelKind: InboxKind { HomeText.effectiveKind(draft) }

    var panelTime: PanelTime { panelTime(at: now) }

    private func panelTime(at now: Date) -> PanelTime {
        guard panelKind == .task else { return .hidden }
        if let at = draft.reminderAt { return .chosen(at) }
        if draft.reminderSuppressed == true { return .off }
        guard let at = HomeText.suggestedTime(draft.text, now: now, calendar: calendar) else { return .none }
        return HomeText.hasExplicitTime(draft.text) ? .written(at) : .suggested(at)
    }

    // MARK: 收下

    private func submission(at now: Date) -> InboxDraft {
        var submitted = draft
        if case .written(let at) = panelTime(at: now) { submitted.reminderAt = at }
        if submitted.reminderAt != nil { submitted.selectedKind = .task }
        submitted.reflection = reflectionAccess == .available ? draft.reflection ?? .requestReflection : nil
        return submitted
    }

    /// 有字或有附件就能收下。
    var draftReady: Bool {
        !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.attachments.isEmpty
    }

    /// 只有存储成功返回才给回执。返回新记录的 ID。
    @discardableResult
    func capture() async -> UUID? {
        guard phase == .ready, !saving, importing == 0, draftReady else { return nil }
        let original = draft
        // 解析和检查提醒用点击时的时间。列表沿用原来的时间，等落盘成功再刷新。
        let pressedAt = clock()
        let submitted = submission(at: pressedAt)
        if let at = submitted.reminderAt, at <= pressedAt {
            now = pressedAt
            panelError = "这个提醒时间已经过去了，请换一个时间。"
            return nil
        }
        saving = true
        panelError = nil
        defer { saving = false }
        let id = attempt.flatMap { $0.draft == submitted ? $0.id : nil } ?? UUID()
        attempt = (id, submitted)
        do {
            try await enqueue {
                try await self.store.saveDraft(submitted)
                let receipt = try await self.store.apply(.capture(id: id, draft: submitted), undoWindow: self.undoWindow())
                self.draft = receipt.snapshot.draft
                self.draftUnsaved = false
                let saved = receipt.snapshot.items.first { $0.id == id }
                self.show(self.receiptToast(.captured, title: "收下了", detail: saved.flatMap(self.reminderReceipt),
                                            receipt: receipt, itemID: id))
                // 回执先画出来，列表下一帧再换：一万条时重新分组和排版要一两百毫秒，不能挡着回执。
                try? await Task.sleep(for: .milliseconds(30))
                self.tick()
                self.justDone = nil
                self.take(receipt.snapshot)
                self.writes += 1
            }.value
        } catch {
            _ = enqueue { try await self.store.saveDraft(original) }
            tick()
            panelError = "没存上，写的字还在。可以再试一次。"
            return nil
        }
        attempt = nil
        // 到这里已经存下了。登记本机提醒可能弹系统授权框，不让写字面板停在「正在收下」等它。
        if submitted.reminderAt != nil {
            Task {
                await reconcile()
                refreshReceipt(id)
            }
        }
        return id
    }

    /// 从别处点一下记成一条待办，不动写到一半的草稿。同一个 ID 再记一次不会多一条。
    @discardableResult
    func captureTask(id: UUID, text: String) async -> Bool {
        do {
            try await enqueue {
                let task = InboxDraft(text: text, selectedKind: .task)
                let receipt = try await self.store.apply(.capture(id: id, draft: task), undoWindow: self.undoWindow())
                self.take(receipt.snapshot)
                self.writes += 1
                self.justDone = nil
                if receipt.undoID != nil {
                    self.show(self.receiptToast(.captured, title: "记成待办了", receipt: receipt, itemID: id))
                }
            }.value
        } catch {
            fail("没能记成待办，请再试一次。")
            return false
        }
        return true
    }

    // MARK: 录音

    /// 语音单独收下，不动写到一半的草稿。
    @discardableResult
    func captureVoice(_ attachment: InboxAttachment, reflection: CaptureReflection) async -> UUID? {
        holdMedia(attachment.id)
        defer { releaseMedia(attachment.id) }
        let id = UUID()
        let offered = reflectionAccess == .available
        let voice = InboxDraft(attachments: [attachment], reflection: offered ? reflection : nil)
        do {
            try await enqueue {
                let window = self.undoWindow()
                let receipt = try await self.store.apply(.capture(id: id, draft: voice), undoWindow: window)
                self.take(receipt.snapshot)
                self.writes += 1
                self.voiceCaptures += 1
                self.justDone = nil
                var toast = self.receiptToast(.captured, title: Self.voiceTitle(voice.reflection), receipt: receipt, itemID: id)
                toast.reflection = voice.reflection
                self.show(toast)
            }.value
        } catch {
            fail("录音没收进记录，原件还在这台手机上。")
            releaseMedia(attachment.id)
            await refreshRecovery()
            return nil
        }
        return id
    }

    private static func voiceTitle(_ reflection: CaptureReflection?) -> String {
        switch reflection {
        case .requestReflection: "收下了，会主动思考"
        case .saveOnly: "收下了，只存着"
        case nil: "收下了"
        }
    }

    /// 回执还在时改主意。改成了撤销期按原长度重计；没改成要说实话。
    func changeReflection(_ toast: HomeToast) async {
        guard let media, let id = toast.itemID, let chosen = toast.reflection else { return }
        let next: CaptureReflection = chosen == .saveOnly ? .requestReflection : .saveOnly
        do {
            try await enqueue {
                let snapshot = try await media.setReflection(on: id, to: next)
                self.take(snapshot)
                self.writes += 1
                let window = min(20, max(4, self.undoWindow()))
                self.show(HomeToast(action: .captured, title: Self.voiceTitle(next), undoID: toast.undoID, itemID: id,
                                    undoUntil: Date().addingTimeInterval(window), reflection: next))
                // 撤销时仍按收下那一刻判断草稿有没有新写的字。
                self.toast?.draftRevision = toast.draftRevision
            }.value
        } catch {
            fail("这次没改成。" + Self.message(error, fallback: "这条仍按原来的选择。"))
        }
    }

    // MARK: 附件

    /// 服务层给了中文说明就用它的。
    private static func message(_ error: Error, fallback: String) -> String {
        SyncModel.describe(error, fallback: fallback)
    }

    func reportMedia(_ error: Error, fallback: String) { fail(Self.message(error, fallback: fallback)) }

    func holdMedia(_ id: UUID) { heldMedia.insert(id) }
    func releaseMedia(_ id: UUID) { heldMedia.remove(id) }

    /// 把相册、相机或文件里的内容先存一份原件，再挂到草稿上。
    func attach(_ file: URL, kind: InboxAttachmentKind, filename: String? = nil, mimeType: String? = nil,
                location: PhotoLocation.Outcome? = nil) async {
        guard let media, phase == .ready else { return }
        importing += 1
        defer { importing -= 1 }
        panelError = nil
        guard draft.attachments.count < 20 else {
            panelError = "一条记录最多带 20 个附件。"
            return
        }
        do {
            let id = UUID()
            holdMedia(id)
            defer { releaseMedia(id) }
            let attachment = try await media.importFile(file, id: id, kind: kind, filename: filename, mimeType: mimeType)
            if let location { PhotoLocation.remember(location, for: attachment.id, in: local) }
            editDraft { $0.attachments.append(attachment) }
        } catch {
            panelError = Self.message(error, fallback: "这个附件没加上，请再试一次。")
        }
    }

    func attachFailed(_ text: String) { panelError = text }

    /// 先让草稿不再引用，存下以后才删原件。
    func removeAttachment(_ id: UUID) {
        guard let media, draft.attachments.contains(where: { $0.id == id }) else { return }
        editDraft { $0.attachments.removeAll { $0.id == id } }
        _ = enqueue {
            guard !self.draftUnsaved else { return }
            try await media.discardMedia(id)
        }
    }

    /// 只列要用户处理的：没标记的导入件可能是分享正在交接，不能动。
    func refreshRecovery() async {
        guard let media, let found = try? await media.recoverableMedia() else { return }
        recovery = found.filter { $0.needsAttention && !heldMedia.contains($0.id) }
    }

    /// 录音直接收成一条；图片和文件放回草稿，由用户决定收不收。
    func recover(_ value: CaptureRecovery) async {
        guard recovery.contains(value) else { return }
        recovery.removeAll { $0.id == value.id }
        if value.attachment.kind == .audio {
            await captureVoice(value.attachment, reflection: value.reflection ?? .requestReflection)
        } else if draft.attachments.count < 20 {
            holdMedia(value.id)
            editDraft { $0.attachments.append(value.attachment) }
            await drain()
            releaseMedia(value.id)
            announce("放回草稿了，打开写字面板就能收下。")
        } else {
            fail("草稿里的附件已经满了，先收下这一条。")
        }
        await refreshRecovery()
    }

    func discardRecovery(_ value: CaptureRecovery) async {
        guard let media else { return }
        do {
            try await media.discardMedia(value.id)
        } catch {
            fail(Self.message(error, fallback: "没能删掉，原件还在。"))
        }
        await refreshRecovery()
    }

    private func reminderReceipt(_ item: InboxItem) -> String? {
        guard let at = item.reminderAt else { return nil }
        let dates = HomeDates(now: clock(), calendar: calendar)
        let time = dates.headline(at)
        if at <= dates.now { return "\(time)。时间已过，不会再响" }
        return switch item.reminderState {
        case .registered: "\(time) 在本机提醒"
        case .pending, .none: "\(time)，本机提醒待登记"
        case .denied: "\(time)。通知没开，到点不会响"
        case .failed: "\(time)，本机提醒没登记上"
        }
    }

    /// 通知登记核对完以后，回执改成核对到的状态。
    private func refreshReceipt(_ id: UUID) {
        guard var current = toast, current.itemID == id, let saved = item(id) else { return }
        current.detail = reminderReceipt(saved)
        toast = current
    }

    /// 通知上点了「一小时后」，改动已经写进本机；期限内给撤销。
    func showSnoozed(_ id: UUID, undoID: UUID, until: Date) {
        guard let item = item(id) else { return announce("这条记录已经不在了") }
        let title = item.reminderAt.map { "已推迟到\(dates.headline($0))" } ?? "已推迟"
        let open = until > Date()
        show(HomeToast(action: .rescheduled, title: title, undoID: open ? undoID : nil, itemID: id,
                       undoUntil: open ? until : nil))
    }

    // MARK: 已有记录

    private func mutate(_ id: UUID, failure: String, _ change: @escaping @MainActor (InboxItem) -> InboxChange,
                        then receive: @escaping @MainActor (InboxItem, InboxReceipt) -> Void) async -> Bool {
        await write(id, failure: failure, { item, window in
            try await self.store.apply(change(item), undoWindow: window)
        }, then: receive)
    }

    func write(_ id: UUID, failure: String,
                       _ operation: @escaping @MainActor (InboxItem, TimeInterval) async throws -> InboxReceipt,
                       then receive: @escaping @MainActor (InboxItem, InboxReceipt) -> Void) async -> Bool {
        guard phase == .ready, !busy.contains(id), let item = item(id) else { return false }
        busy.insert(id)
        defer { busy.remove(id) }
        tick()
        do {
            try await enqueue {
                let receipt = try await operation(item, self.undoWindow())
                self.take(receipt.snapshot)
                self.writes += 1
                receive(item, receipt)
            }.value
            return true
        } catch {
            fail(failure)
            return false
        }
    }

    /// `fromSea` 时，今天没有别的要紧事了就在海面上写「都完成了」。
    @discardableResult
    func complete(_ id: UUID, fromSea: Bool = false) async -> Bool {
        guard item(id)?.completedAt == nil else { return false }
        let done = await mutate(id, failure: "没能标成做完，请再试一次。", { .complete(item: $0) }) { item, receipt in
            self.show(self.receiptToast(.completed, title: "做完了", receipt: receipt, itemID: id))
            if fromSea && HomeList.headline(receipt.snapshot.items, dates: self.dates).kind == .quiet {
                self.justDone = JustDone(id: id, title: HomeList.title(of: item))
                self.justDoneUndo = self.toast
            }
        }
        // 改动已经存下，界面不等通知登记。
        if done { Task { await reconcile() } }
        return done
    }

    @discardableResult
    func reschedule(_ id: UUID, to date: Date?) async -> Bool {
        tick()
        if let date, date <= now {
            fail("这个时间已经过去了，请换一个时间。")
            return false
        }
        let done = await mutate(id, failure: "没能改时间，请再试一次。", { .reschedule(item: $0, date: date) }) { _, receipt in
            let title = date.map { "已在本机改为\(self.dates.headline($0))" } ?? "已在本机取消提醒"
            self.show(self.receiptToast(.rescheduled, title: title, receipt: receipt, itemID: id))
        }
        // 改动已经存下，界面不等通知登记。
        if done { Task { await reconcile() } }
        return done
    }

    @discardableResult
    func undo(_ toast: HomeToast) async -> Bool {
        guard let undoID = toast.undoID else { return false }
        dismissToast(toast.id)
        do {
            try await enqueue {
                let snapshot = try await self.store.undo(undoID)
                self.take(snapshot)
                self.writes += 1
                if toast.action == .captured {
                    // 收下以后又写了字，就留着新写的；撤回的录音和附件并进来。
                    if self.draftRevision == toast.draftRevision {
                        self.draft = snapshot.draft
                    } else {
                        let kept = Set(self.draft.attachments.map(\.id))
                        self.draft.attachments += snapshot.draft.attachments.filter { !kept.contains($0.id) }
                        self.persistDraft()
                    }
                }
                if self.justDone?.id == toast.itemID { self.justDone = nil }
                self.show(HomeToast(action: .info, title: "已撤销"))
            }.value
        } catch {
            fail("没能撤销。")
            return false
        }
        Task { await reconcile() }
        return true
    }

    // MARK: 编辑

    func editingText(_ id: UUID) -> String { buffers[id]?.text ?? item(id)?.text ?? "" }

    func isEditing(_ id: UUID) -> Bool { buffers[id] != nil }

    func beginEdit(_ id: UUID) {
        guard buffers[id] == nil, let item = item(id) else { return }
        buffers[id] = EditBuffer(base: item.text, text: item.text)
    }

    func setEditingText(_ id: UUID, _ text: String) { buffers[id]?.text = text }

    /// 编辑途中这条记录在别处变过。
    func hasEditClash(_ id: UUID) -> Bool {
        guard let buffer = buffers[id], let item = item(id) else { return false }
        return item.text != buffer.base && item.text != buffer.text
    }

    /// 由用户决定：用编辑框里的这版覆盖，或者丢掉改动看最新的。
    func resolveEditClash(_ id: UUID, keepMine: Bool) async {
        guard let text = buffers[id]?.text, let item = item(id) else { return }
        guard keepMine else {
            buffers[id] = nil
            return
        }
        buffers[id] = EditBuffer(base: item.text, text: text)
        await commitEdit(id)
    }

    /// 退到后台时把还在编辑框里的改动都存下去。
    func commitAllEdits() async {
        for id in Array(buffers.keys) { await commitEdit(id) }
    }

    /// 存编辑中的正文。没存上就保留缓冲，下次打开接着改。
    @discardableResult
    func commitEdit(_ id: UUID) async -> Bool {
        guard let buffer = buffers[id], let item = item(id) else { return true }
        let text = buffer.text
        if text == buffer.base || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            buffers[id] = nil
            return true
        }
        if item.text != buffer.base {
            fail("这条记录刚才变过，改动没有覆盖它。")
            return false
        }
        let saved = await mutate(id, failure: "改动没存上，还留在编辑框里。", { .edit(item: $0, text: text) }) { _, receipt in
            self.show(self.receiptToast(.edited, title: "改动已存本机", receipt: receipt, itemID: id))
        }
        if saved { buffers[id] = nil }
        return saved
    }
}
