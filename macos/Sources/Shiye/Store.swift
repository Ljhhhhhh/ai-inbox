import Foundation
import SwiftUI

@MainActor
final class Store: ObservableObject {
    @Published private(set) var library = Library()
    @Published var notice: String?
    @Published var storageError: String?
    @Published var syncStatus: String?
    /// 配对没有成功的原因，只在连接卡片里显示。
    @Published var pairingError: String?
    /// 配对错误写在连接卡片的哪一步下面：1 地址，2 配对码，3 连接。
    var pairingStep = 1
    @Published var syncing = false
    @Published var asking = false
    @Published var route: Route = .inbox
    @Published var filter: Kind?
    @Published var selection: UUID?
    @Published var tab: DetailTab = .reading
    @Published var anchor: String?
    @Published var excerptDraft: Excerpt?
    @Published var notificationStatus = "站内提醒可用"
    @Published var hotKeyStatus = ""
    /// 全局快捷键已开启并注册成功。
    @Published var hotKeyReady = false
    /// 本机每收下一条加一。
    @Published private(set) var captureCount = 0
    @Published var capabilities: ServerCapabilities?
    @Published var searchAnswer: StandingAnswer?
    @Published var searchQuery = ""
    @Published var searchHits: [Citation] = []
    @Published var knowledgeMatches: [KnowledgeMatch] = []
    @Published var knowledgeUnavailable: [String] = []
    @Published var searchedKnowledge = false
    /// 从索问打开记录时输入框里的字，「回到索问」时放回去。
    var seekDraft: String?
    @Published var askedQuestions: [AskedQuestion] = []
    /// 右栏是否为随手记书写页。
    @Published private(set) var composing = false
    @Published var showSeekOverlay = false
    @Published var showSettingsOverlay = false
    @Published var settingsTab: SettingsTab = .sync
    @Published var connectMode: ConnectMode = .email
    @Published var settingsExpandQueue = false
    @Published var returnContext: ReturnContext?
    /// 左侧正在看的同类文章；为空时按 `route` 和 `filter` 显示。
    @Published private(set) var categoryScope: CategoryScope?
    @Published var recentSeekQueries: [String] = []
    /// 「待办」标签里展开了的已完成、已取消分组。
    @Published var expandedTodoGroups: Set<TodoGroup> = []
    /// 用户亲自打开的记录；程序自动选中的不算，据此决定能否标为已读。
    @Published private(set) var openedByUser: UUID?
    /// 手动标为未读后仍停在这一页的记录，离开再打开前不自动变回已读。
    private var heldUnread: UUID?
    /// 刚归档、还可以撤销的记录。
    @Published var archivedUndo: UUID?
    /// 最近一次写进本机的提醒改动，回执和撤销用。
    @Published var reminderReceipt: ReminderReceipt?
    /// 最后一次做完「今天的提醒」的回执，海面上的「撤销完成」用。
    @Published var finishedReceipt: ReminderReceipt?
    /// 最近一次写盘失败的说明；下次写成功就清掉。
    @Published var saveFailure: String?
    /// 右栏没有打开任何记录：刚启动，或按 Esc 收起。
    @Published var paneClosed = true
    /// 窗口内点「收下」时按钮的位置，收下后圆点从这里飞出。
    var captureOrigin: CGRect?
    /// 到分钟变化时触发界面重算「今天」、到期等。
    @Published private(set) var minute = 0
    var lastReviewAttempt = Date.distantPast
    var authBlocked = false
    var nextAutomaticSync = Date.distantPast
    var retryDelay: TimeInterval = 2
    var nextDeviceRefresh = Date.distantPast
    var refreshingNotifications = false
    var notificationsNeedRefresh = false
    /// 本空间是否仍是当前活动空间。切换走后置为 false，禁止再操作通知中心和发起新一轮同步。
    @Published private(set) var isActiveSpace = true
    /// 本空间目录已被新的 Store 实例接管，禁止再写回 library.json。
    private(set) var diskWriteRevoked = false
    /// 当前空间的账号与额度缓存（多用户服务）。
    @Published var accountInfo: AccountInfo?
    /// 已水合过的快照 ID（按 Store 实例隔离，避免跨账号串缓存）。
    var hydratedSnapshots = Set<String>()
    var readingPositions: [UUID: (DetailTab, String?)] = [:]
    let directory: URL
    let fixture: Bool
    let isolated: Bool
    /// 多用户账号空间绑定的 `account_id`；默认空间为空。
    let expectedAccountId: String?
    var credentials: Credentials?
    let notifications = ReminderNotifications()

    enum Route: String, CaseIterable {
        case inbox = "收件箱", review = "今日回顾", search = "索问", archive = "归档"
        case settings = "同步与设置"
        case bookmarks = "书签"
        var icon: String {
            switch self {
            case .inbox: "tray"
            case .review: "clock.arrow.circlepath"
            case .search: "magnifyingglass"
            case .archive: "archivebox"
            case .settings: "arrow.triangle.2.circlepath"
            case .bookmarks: "bookmark"
            }
        }
    }

    enum SettingsTab: String, CaseIterable, Identifiable {
        case sync = "账号与同步"
        case general = "通用与录入"
        case judgment = "判断与分类"
        case reminders = "提醒与知识库"

        var id: String { rawValue }
    }

    enum ConnectMode: Equatable {
        case email
        case selfHosted
    }

    enum ReturnContext: Equatable {
        case seek
        case review

        var label: String {
            switch self {
            case .seek: "回到索问"
            case .review: "返回今日回顾"
            }
        }
    }

    /// 从某篇文章进入的同类列表。`route` 和 `filter` 保持不变，返回时直接用。
    struct CategoryScope: Equatable {
        let name: String
        let origin: UUID?
        let returnContext: ReturnContext?
    }

    enum DetailTab: String, CaseIterable {
        case reading = "提炼", snapshot = "引用原文", discussion = "本条对话"
    }

    init(directory: URL, fixture: Bool = false, isolated: Bool = true, expectedAccountId: String? = nil) {
        self.directory = directory
        self.fixture = fixture
        self.isolated = isolated
        self.expectedAccountId = expectedAccountId.flatMap(AccountSpaceID.normalizeAccountId)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try FileManager.default.createDirectory(at: directory.appendingPathComponent("Audio"), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            var decoded = Library()
            let file = directory.appendingPathComponent("library.json")
            if FileManager.default.fileExists(atPath: file.path) {
                do { decoded = try JSONDecoder().decode(Library.self, from: Data(contentsOf: file)) }
                catch {
                    storageError = "本地资料库读取失败，写入已暂停。\(error.localizedDescription)"
                    return
                }
            } else if fixture {
                decoded.entries = Fixtures.entries()
                try persist(decoded)
            } else {
                decoded.settings.onboarding = Onboarding()
                if let expected = self.expectedAccountId {
                    decoded.settings.accountId = expected
                }
            }
            // 校验空间与账号绑定一致性，防止把别的账号数据当作当前空间读写
            if let expected = self.expectedAccountId {
                if let stored = decoded.settings.accountId, stored != expected {
                    storageError = "本机账号空间与当前账号不一致，写入已暂停。"
                    return
                }
                if decoded.settings.accountId == nil && decoded.settings.serverId != nil {
                    storageError = "该资料库已绑定其他服务，写入已暂停。"
                    return
                }
            } else if decoded.settings.accountId != nil {
                storageError = "默认空间包含多用户账号绑定，写入已暂停。"
                return
            }
            library = decoded
            if expectedAccountId == nil && library.settings.serverId != nil {
                connectMode = .selfHosted
            }
            accountInfo = library.settings.accountInfo
            if let id = library.settings.deviceId {
                if let loaded = try CredentialStorage.read(id: id, directory: isolated ? directory : nil) {
                    if loaded.accountId == self.expectedAccountId && loaded.accountId == library.settings.accountId {
                        credentials = loaded
                    } else {
                        authBlocked = true
                        syncStatus = "本机凭证与当前账号空间不匹配，请重新登录。"
                    }
                }
            }
        } catch { storageError = "本地存储初始化失败。\(error.localizedDescription)" }
        selection = shownEntries.first?.id
    }

    func deactivate() {
        isActiveSpace = false
    }

    func revokeDiskOwnership() {
        isActiveSpace = false
        diskWriteRevoked = true
    }

    var storageFullIntents: [Intent] {
        library.failedIntents.filter { $0.errorCode == ServiceErrorCode.storageFull }
    }

    func retryStorageFull() {
        let ids = storageFullIntents.map(\.id)
        guard !ids.isEmpty else { return }
        transaction { db in
            for id in ids {
                guard let index = db.failedIntents.firstIndex(where: { $0.id == id }) else { continue }
                var intent = db.failedIntents.remove(at: index)
                intent.error = nil
                intent.errorCode = nil
                if intent.action == .upsert && intent.previous == nil { db.intents.insert(intent, at: 0) }
                else { db.intents.append(intent) }
            }
        }
        Task { await sync() }
    }

    var entries: [Entry] { library.entries.filter { !$0.deleted } }
    var visibleEntries: [Entry] {
        entries.filter { entry in
            if let name = categoryScope?.name {
                // 正在看的这篇补录正文或重新提炼时暂时没有分类，留在列表里
                return entry.categoryName == name || (entry.id == selection && entry.kind == .article && entry.reading == nil)
            }
            switch route {
            case .archive: return entry.archived
            case .bookmarks: return entry.bookmarked == true
            default: return !entry.archived && (filter == nil || filter == entry.kind)
            }
        }.sorted { $0.createdAt > $1.createdAt }
    }
    /// 不看同类文章时左侧列表的名字。
    var listTitle: String {
        switch route {
        case .archive: "已归档"
        case .bookmarks: "书签"
        default: "收件箱"
        }
    }
    func listSections(now: Date = Date()) -> [ListSection] {
        ListSection.make(visibleEntries, inbox: categoryScope == nil && route != .archive && route != .bookmarks, filter: filter,
                         expanded: expandedTodoGroups, now: now)
    }
    /// 列表里实际显示的行，按显示顺序。
    var shownEntries: [Entry] { listSections().flatMap(\.entries) }
    var current: Entry? {
        let all = visibleEntries
        // 折叠分组里的记录仍可停留；没有选中项时取显示顺序的第一条。
        return all.first { $0.id == selection } ?? shownEntries.first ?? all.first
    }

    func dueTaskCount(now: Date = Date()) -> Int {
        entries.count { $0.kind == .task && !$0.archived && TodoGroup.of($0, now: now) == .overdue }
    }

    func tick(_ now: Date = Date()) {
        let value = Int(now.timeIntervalSince1970 / 60)
        if value != minute { minute = value }
    }

    func toggleTodoGroup(_ group: TodoGroup) {
        expandedTodoGroups.formSymmetricDifference([group])
    }

    /// 配对过服务器。断开或会话失效后仍为真。
    var everPaired: Bool { library.settings.serverId != nil }
    var connected: Bool { credentials != nil }

    var hotKeyLabel: String? { hotKeyReady ? GlobalShortcut.display(library.settings) : nil }

    var starterSteps: StarterSteps? {
        .resolve(library.settings.onboarding, everPaired: everPaired, hasRecords: !entries.isEmpty)
    }

    func markWelcomeSeen() {
        guard entries.isEmpty, library.settings.onboarding?.welcomeSeen == false else { return }
        updateSettings { $0.onboarding?.welcomeSeen = true }
    }

    func dismissStarterSteps() { updateSettings { $0.onboarding?.dismissed = true } }

    static let savedLocally = "已存本机。"
    static let savedPendingSync = "已存本机，等待同步。"
    var savedNotice: String { everPaired ? Self.savedPendingSync : Self.savedLocally }
    static func isSavedNotice(_ notice: String?) -> Bool { notice == savedLocally || notice == savedPendingSync }

    var syncState: SyncState {
        .resolve(failed: library.failedIntents.count, problem: syncStatus != nil, pending: library.intents.count,
                 syncing: syncing, everPaired: everPaired, connected: connected)
    }

    var pendingEntries: [Entry] {
        let ids = Set(library.intents.map(\.entryId))
        return entries.filter { ids.contains($0.id) }
    }

    var reviewEntries: [Entry] {
        return entries.filter {
            guard $0.kind == .task, $0.reminder?.status != .completed else { return false }
            if $0.reminder?.status == .scheduled { return ($0.reminder?.date ?? .distantFuture) <= Date() }
            return library.settings.showReview && !$0.archived && ($0.snoozedUntil ?? .distantPast) <= Date()
        }.sorted { $0.createdAt < $1.createdAt }
    }

    var todaysReview: DailyReview? {
        guard let review = library.dailyReview, review.timezone == TimeZone.current.identifier,
              Calendar.current.isDateInToday(review.date) else { return nil }
        return review
    }

    var remoteReview: [ReviewCard] {
        guard library.settings.showReview else { return [] }
        let available = Set(entries.filter { !$0.archived }.map(\.id))
        return (todaysReview?.cards ?? []).filter { card in
            card.items.allSatisfy { item in
                guard available.contains(item.entryId) else { return false }
                guard ["undated_task", "unconfirmed_task"].contains(card.kind) else { return true }
                return reviewEntries.contains { $0.id == item.entryId && $0.reminder?.status != .scheduled }
            }
        }
    }

    var localReviewCards: [Entry] {
        reviewEntries.filter { $0.reminder?.status != .scheduled && (library.settings.serverId == nil || $0.version == 0) }
    }

    var reviewDueCount: Int { reviewEntries.count { $0.reminder?.status == .scheduled } }

    var reviewCount: Int {
        return reviewDueCount + min(3, localReviewCards.count + remoteReview.count + (association == nil ? 0 : 1))
    }

    var association: (Entry, Entry, Citation)? {
        guard library.settings.showReview, library.settings.serverId == nil,
              (library.settings.skippedAssociationUntil ?? .distantPast) <= Date() else { return nil }
        let active = entries.filter { !$0.archived }
        for idea in active where idea.kind == .idea {
            let articles = active.filter { $0.kind == .article && !$0.paragraphs.isEmpty }
            let ideaTokens = LocalSearch.tokens(idea.title + " " + idea.originalText)
            for article in articles {
                if let paragraph = article.paragraphs.first(where: {
                    !LocalSearch.tokens($0.title + " " + $0.text).intersection(ideaTokens).isEmpty
                }) {
                    return (idea, article, Citation(entryId: article.id, paragraphId: paragraph.id,
                                                  title: article.title, source: article.source.label, quote: paragraph.text))
                }
            }
        }
        return nil
    }

    /// - Parameter byUser: 收录后程序自动跳过去时传 false，不计入已读。
    func open(_ id: UUID, tab: DetailTab = .reading, anchor: String? = nil, returnTo: ReturnContext? = nil,
              byUser: Bool = true) {
        preserveReadingPosition()
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        showSeekOverlay = false
        showSettingsOverlay = false
        let holding = heldUnread == id && showingDetail && current?.id == id
        composing = false
        paneClosed = false
        categoryScope = nil
        route = entry.archived ? .archive : .inbox
        filter = nil
        if byUser { userOpened(id, holding: holding) } else { leaveDetail() }
        selection = id
        self.tab = tab
        self.anchor = anchor
        returnContext = returnTo
    }

    func navigate(_ destination: Route) {
        preserveReadingPosition()
        switch destination {
        case .search:
            showSettingsOverlay = false
            showSeekOverlay = true
            returnContext = nil
        case .settings:
            openSettingsOverlay()
        case .review:
            leaveDetail()
            composing = false
            showSeekOverlay = false
            showSettingsOverlay = false
            categoryScope = nil
            route = .review
            anchor = nil
            returnContext = nil
        case .inbox, .archive, .bookmarks:
            leaveDetail()
            composing = false
            showSeekOverlay = false
            showSettingsOverlay = false
            categoryScope = nil
            route = destination
            filter = nil
            anchor = nil
            returnContext = nil
        }
    }

    /// 停在收件箱，右边什么也没开。
    var idleOnInbox: Bool {
        route == .inbox && paneClosed && !composing && !showSeekOverlay && !showSettingsOverlay
    }

    func openSettingsOverlay(tab: SettingsTab? = nil, expandQueue: Bool = false, connectMode: ConnectMode? = nil) {
        showSeekOverlay = false
        if let connectMode {
            self.connectMode = connectMode
        }
        if let tab {
            settingsTab = tab
        } else if credentials == nil {
            settingsTab = .sync
        }
        settingsExpandQueue = expandQueue
        showSettingsOverlay = true
    }

    func recordRecentSeekQuery(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recentSeekQueries.removeAll { $0 == trimmed }
        recentSeekQueries.insert(trimmed, at: 0)
        if recentSeekQueries.count > 4 { recentSeekQueries = Array(recentSeekQueries.prefix(4)) }
    }

    /// 打开书写页；路由与选中项不变，离开时原样回到之前的位置。
    func compose() {
        preserveReadingPosition()
        showSeekOverlay = false
        showSettingsOverlay = false
        composing = true
    }

    func endComposing() { composing = false }

    private var showingDetail: Bool { !composing && route != .review }

    private func userOpened(_ id: UUID, holding: Bool) {
        guard !holding else { return }
        heldUnread = nil
        openedByUser = id
    }

    private func leaveDetail() {
        heldUnread = nil
        openedByUser = nil
    }

    /// 上下键切换；到头时停住。
    @discardableResult
    func moveSelection(_ step: Int) -> Bool {
        let rows = shownEntries
        guard !rows.isEmpty else { return false }
        let currentID = current?.id
        let index = rows.firstIndex { $0.id == currentID }
        let next = index.map { min(rows.count - 1, max(0, $0 + step)) } ?? (step > 0 ? 0 : rows.count - 1)
        if index != next { select(rows[next].id) }
        return true
    }

    func select(_ id: UUID) {
        preserveReadingPosition()
        userOpened(id, holding: heldUnread == id && showingDetail && current?.id == id)
        composing = false
        paneClosed = false
        if route == .review { route = .inbox }
        returnContext = nil
        selection = id
        tab = readingPositions[id]?.0 ?? .reading
        anchor = readingPositions[id]?.1
    }

    /// 收件箱和归档里同一分类的文章数。
    func categoryCount(_ name: String) -> Int { entries.count { $0.categoryName == name } }

    /// 左侧换成同类文章，右侧仍是当前这篇。
    func openCategory(_ name: String) {
        guard categoryCount(name) > 0 else { return }
        let id = current?.id
        categoryScope = CategoryScope(name: name, origin: id, returnContext: returnContext)
        selection = id
    }

    /// 回到进入前的列表和那篇文章。
    func closeCategory() {
        guard let scope = categoryScope else { return }
        if let id = scope.origin, id != current?.id || composing { select(id) }
        categoryScope = nil
        returnContext = scope.returnContext
        selectIfMissing()
    }

    private func preserveReadingPosition() {
        if let id = current?.id { readingPositions[id] = (tab, anchor) }
    }

    func audioURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("Audio").appendingPathComponent("\(id.uuidString.lowercased()).m4a")
    }

    func attachmentURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("Attachments").appendingPathComponent(id.uuidString.lowercased())
    }

    func thumbnailURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("Thumbnails").appendingPathComponent("\(id.uuidString.lowercased()).jpg")
    }

    func downloadAttachment(_ attachment: Attachment) async throws -> URL {
        let local = attachmentURL(attachment.id)
        if FileManager.default.fileExists(atPath: local.path) { return local }
        guard let api else { throw ClientFailure(message: "尚未配对服务器。") }
        let data = try await api.raw(WireRequest(method: "GET", path: "/attachments/\(attachment.id.wire)/content"))
        try FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: local, options: .atomic)
        return local
    }

    func downloadThumbnail(_ attachment: Attachment) async throws -> URL {
        let local = thumbnailURL(attachment.id)
        if FileManager.default.fileExists(atPath: local.path) { return local }
        guard let api else { throw ClientFailure(message: "尚未配对服务器。") }
        let data = try await api.raw(WireRequest(method: "GET", path: "/attachments/\(attachment.id.wire)/thumbnail?max_px=480"))
        try FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: local, options: .atomic)
        return local
    }

    private func persist(_ snapshot: Library) throws {
        let file = directory.appendingPathComponent("library.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(snapshot).write(to: file, options: .atomic)
    }

    @discardableResult
    func transaction(_ change: (inout Library) -> Void) -> Bool {
        guard storageError == nil else {
            notice = storageError
            return false
        }
        guard !diskWriteRevoked else { return false }
        var snapshot = library
        change(&snapshot)
        do {
            try persist(snapshot)
            library = snapshot
            if saveFailure != nil { saveFailure = nil }
            return true
        } catch {
            notice = "保存失败。\(error.localizedDescription)"
            saveFailure = notice
            return false
        }
    }

    /// - Parameter fromPanel: 在浮窗里收下的。
    @discardableResult
    func capture(_ text: String, kind: Kind?, audioId: UUID?, attachments: [Attachment] = [], thoughtful: Bool,
                 keepBlankBody: Bool = false, fromPanel: Bool = false, remind: Date?? = nil,
                 contextItemId: UUID? = nil) -> Bool {
        let first = entries.isEmpty
        let count = library.entries.count
        guard record(text, kind: kind, audioId: audioId, attachments: attachments, thoughtful: thoughtful,
                     keepBlankBody: keepBlankBody, contextItemId: contextItemId) else { return false }
        guard library.entries.count > count else { return true }
        // remind 为 nil 表示沿用「建议时间待确认」；界面上看得见时间的入口直接定下或不设。
        if let remind, let added = library.entries.last, added.kind == .task {
            if let date = remind { setReminder(added, status: .scheduled, date: date) }
            else if added.reminder?.status == .proposed { setReminder(added, status: .undated) }
        }
        captureCount += 1
        if var progress = library.settings.onboarding {
            if first { progress.firstCaptured = true }
            if fromPanel { progress.panelCaptured = true }
            if progress != library.settings.onboarding { updateSettings { $0.onboarding = progress } }
        }
        return true
    }

    private func record(_ text: String, kind: Kind?, audioId: UUID?, attachments: [Attachment], thoughtful: Bool,
                        keepBlankBody: Bool, contextItemId: UUID? = nil) -> Bool {
        let blankBody = keepBlankBody && audioId != nil && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let submitted = blankBody ? "" : text
        guard !submitted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || audioId != nil || !attachments.isEmpty else { return false }
        if let audioId, !FileManager.default.fileExists(atPath: audioURL(audioId).path) {
            notice = "录音文件不可用。"
            return false
        }
        var record = Entry.capture(submitted, kind: kind, audioId: audioId, attachments: attachments)
        record.captureContextItemId = contextItemId
        let analyze = record.kind == .article || (record.kind == .idea && thoughtful)
        record.processingPending = analyze
        record.captureMode = thoughtful && record.kind == .idea ? "think" : "save_only"
        if thoughtful && record.kind == .idea { record.skill = .feasibility }
        if submitted.unicodeScalars.contains(where: { $0.value == 0 }) {
            let error = "原始输入含空字符 U+0000，已完整保存在本机。请复制原文或修正后同步。"
            guard transaction({ db in
                db.entries.append(record)
                db.failedIntents.append(Intent(action: .upsert, entryId: record.id, entry: record, error: error))
            }) else { return false }
            open(record.id, byUser: false)
            notice = error
            return true
        }
        if let url = record.sourceUrl, record.kind == .article,
           let existing = entries.first(where: { $0.sourceUrl == url && $0.kind == .article }) {
            if existing.originalText != record.originalText || record.audioId != nil || !attachments.isEmpty {
                // The prior source and its discussion stay intact. The new input remains a separate note.
                record.kind = .note
                record.autoKind = false
                if !put(record) { return false }
            }
            notice = record.kind == .article ? "已打开之前收录的链接。" : "已打开之前收录的链接，本次输入已另存为笔记。"
            open(existing.id, byUser: false)
            return true
        }
        if blankBody {
            guard let patch = try? API.wire("PATCH", "/items/\(record.id.wire)", ["base_version": 1, "body_text": ""]) else {
                notice = "保存失败。"
                return false
            }
            record.bodyText = ""
            var patched = record
            patched.version = 1
            var prior = record
            prior.bodyText = nil
            prior.version = 1
            guard transaction({ db in
                db.entries.append(record)
                db.intents.append(Intent(action: .upsert, entryId: record.id, entry: record, previous: nil))
                db.intents.append(Intent(action: .upsert, entryId: record.id, entry: patched, previous: prior, wire: patch))
            }) else { return false }
            notice = savedNotice
            open(record.id, tab: record.captureMode == "think" ? .discussion : .reading, byUser: false)
            return true
        }
        guard put(record) else { return false }
        notice = savedNotice
        open(record.id, tab: record.captureMode == "think" ? .discussion : .reading, byUser: false)
        return true
    }

    @discardableResult
    func put(_ entry: Entry, analyze: Bool = false) -> Bool {
        let stored = transaction { db in
            let previous = db.entries.first { $0.id == entry.id }
            if let index = db.entries.firstIndex(where: { $0.id == entry.id }) { db.entries[index] = entry }
            else { db.entries.append(entry) }
            if previous != entry { db.intents.append(Intent(action: .upsert, entryId: entry.id, entry: entry, previous: previous)) }
            if analyze { db.intents.append(Intent(action: .analyze, entryId: entry.id, skill: entry.skill)) }
        }
        return stored
    }

    /// 菜单和弹窗持有的是打开时的副本，修改要落在最新记录上，否则同步刚带来的内容会被当成用户改动发回去。
    private func latest(_ entry: Entry) -> Entry { entries.first { $0.id == entry.id } ?? entry }

    func toggleBookmark(_ entry: Entry) {
        var edited = latest(entry)
        edited.bookmarked = !(edited.bookmarked ?? false)
        if put(edited) { selectIfMissing() }
    }

    /// 打开着且提炼结果可见时才能自动标为已读。
    func awaitsRead(_ id: UUID) -> Bool {
        openedByUser == id && current?.id == id && showingDetail && !showSeekOverlay && !showSettingsOverlay
            && tab == .reading && current?.isUnread == true
    }

    func setRead(_ entry: Entry, _ read: Bool) {
        var edited = latest(entry)
        guard edited.canToggleRead, edited.read != read else { return }
        edited.read = read
        if !read {
            heldUnread = edited.id
            if openedByUser == edited.id { openedByUser = nil }
        }
        _ = put(edited)
    }

    /// - Parameter reveal: 从列表里改时不跳走。
    func correctKind(_ entry: Entry, _ kind: Kind, reveal: Bool = true) {
        var edited = latest(entry)
        edited.kind = kind
        edited.autoKind = false
        if kind == .task, edited.reminder == nil {
            let date = Entry.proposedDate(in: entry.originalText, now: Date(), calendar: .current)
            edited.reminder = Reminder(status: date == nil ? .undated : .proposed, date: date)
        }
        if kind != .task { edited.reminder = nil }
        edited.processingPending = kind == .article && edited.reading == nil
        if put(edited, analyze: edited.processingPending) {
            if reveal { open(edited.id) } else { selectIfMissing() }
            Task { await refreshNotifications() }
        }
    }

    @discardableResult
    func correctFailedCapture(_ entry: Entry, text: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !text.unicodeScalars.contains(where: { $0.value == 0 }),
              library.remoteEntries.contains(where: { $0.id == entry.id }) == false else { return false }
        guard library.failedIntents.contains(where: { $0.entryId == entry.id && $0.previous == nil && $0.action == .upsert }) else { return false }
        var corrected = Entry.capture(text, kind: entry.autoKind == true ? nil : entry.kind, audioId: entry.audioId)
        corrected.id = entry.id
        corrected.originalBeforeCorrection = entry.originalBeforeCorrection ?? entry.originalText
        corrected.createdAt = entry.createdAt
        corrected.timezone = entry.timezone
        corrected.archived = entry.archived
        corrected.messages = entry.messages
        corrected.captureMode = entry.captureMode
        corrected.processingPending = entry.kind == .article || entry.captureMode == "think"
        return transaction { db in
            guard let row = db.entries.firstIndex(where: { $0.id == entry.id }) else { return }
            db.entries[row] = corrected
            db.failedIntents.removeAll { $0.entryId == entry.id && $0.previous == nil && $0.action == .upsert }
            db.intents.insert(Intent(action: .upsert, entryId: entry.id, entry: corrected), at: 0)
        }
    }

    @discardableResult
    func supplement(_ entry: Entry, with text: String, partial: Bool) -> Bool {
        guard !text.unicodeScalars.contains(where: { $0.value == 0 }) else {
            notice = "正文含空字符 U+0000，请修正后保存。原输入仍在编辑框中。"
            return false
        }
        var edited = latest(entry)
        edited.paragraphs = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.enumerated().map { Paragraph(id: String($0.offset + 1), title: "第 \($0.offset + 1) 段", text: $0.element) }
        guard !edited.paragraphs.isEmpty else { return false }
        edited.reading = nil
        edited.processingError = nil
        edited.extractionState = "pending"
        edited.extractionMessage = partial ? "由你补充的部分正文。" : nil
        edited.processingPending = true
        edited.supplementalText = text
        edited.coverage = partial ? "partial" : "full"
        return put(edited)
    }

    func requestAnalysis(_ entry: Entry, skill: Skill) {
        var edited = latest(entry)
        edited.skill = skill
        edited.processingError = nil
        edited.processingPending = true
        _ = put(edited, analyze: true)
    }

    @discardableResult
    func reply(_ entry: Entry, text: String, attachments: [Attachment] = []) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty else { return false }
        guard !text.unicodeScalars.contains(where: { $0.value == 0 }) else {
            notice = "问题含空字符 U+0000，请修正后发送。原输入仍在编辑框中。"
            return false
        }
        var edited = entry
        let message = Message(role: .user, text: text, skill: entry.skill,
                              attachments: attachments.isEmpty ? nil : attachments)
        edited.messages.append(message)
        return transaction { db in
            guard let index = db.entries.firstIndex(where: { $0.id == entry.id }) else { return }
            db.entries[index] = edited
            db.intents.append(Intent(action: .reply, entryId: entry.id, message: message, skill: entry.skill,
                                     selectedParagraph: anchor, selectedSnapshot: entry.snapshotId))
        }
    }

    func setReminder(_ entry: Entry, status: Reminder.Status, date: Date? = nil) {
        guard var edited = entries.first(where: { $0.id == entry.id }),
              edited.kind == .task, edited.reminder?.status != .completed else { return }
        if status == .scheduled, (date ?? .distantPast) <= Date() {
            notice = "请选择未来的提醒时间。"
            return
        }
        if status == .completed { confirmAsTask(&edited) }
        var reminder = edited.reminder ?? Reminder()
        let previous = reminder.status
        var dismissedCandidate = false
        if previous == .proposed, status == .undated {
            edited.dismissedProposal = reminder.date
            dismissedCandidate = true
        }
        reminder.status = status
        reminder.date = date ?? (status == .completed ? reminder.date : nil)
        if status == .scheduled { reminder.timezone = TimeZone.current.identifier }
        let action: String
        switch status {
        case .completed: action = "标为完成"
        case .scheduled: action = (previous == .scheduled ? "改期至 " : "确认 ") + (date.map { displayDate($0, timezone: reminder.timezone) } ?? "")
        case .undated: action = dismissedCandidate ? "不提醒了" : "暂不设置时间"
        case .proposed: action = "建议时间待确认"
        }
        reminder.history.append("\(displayDate(Date())) · \(action)")
        edited.reminder = reminder
        if put(edited) {
            if dismissedCandidate, let wire = try? API.wire("POST", "/items/\(edited.id.wire)/task-candidate/dismiss", [:]) {
                transaction { db in
                    db.intents.append(Intent(action: .upsert, entryId: edited.id, wire: wire))
                }
                Task { await sync() }
            }
            Task { await refreshNotifications() }
        }
    }

    func selectVoiceProposalTarget(sourceId: UUID, proposal: VoiceProposal, targetId: UUID) {
        guard let wire = try? API.wire(
            "POST", "/voice-proposals/\(proposal.id.wire)/select-target",
            ["target_item_id": targetId.wire, "expected_proposal_revision": proposal.revision]
        ) else { return }
        if transaction({ db in
            if let idx = db.entries.firstIndex(where: { $0.id == sourceId }),
               var props = db.entries[idx].voiceProposals,
               let pidx = props.firstIndex(where: { $0.id == proposal.id }) {
                props[pidx].localPendingAction = "select"
                db.entries[idx].voiceProposals = props
            }
            db.intents.append(Intent(action: .upsert, entryId: sourceId, wire: wire))
        }) {
            Task { await sync() }
        }
    }

    func applyVoiceProposal(sourceId: UUID, proposal: VoiceProposal) {
        var body: JSON = [
            "base_target_version": proposal.targetVersion ?? 1,
            "proposal_revision": proposal.revision,
            "source_revision": proposal.sourceRevision,
        ]
        if let tid = proposal.targetItemId { body["target_item_id"] = tid.wire }
        if let rv = proposal.reminderVersion { body["base_reminder_version"] = rv }
        if let date = proposal.afterState?.remindAt { body["remind_at"] = API.timestamp(date) }
        if let tz = proposal.afterState?.timezone { body["timezone"] = tz }
        guard let wire = try? API.wire("POST", "/voice-proposals/\(proposal.id.wire)/apply", body) else { return }
        if transaction({ db in
            if let idx = db.entries.firstIndex(where: { $0.id == sourceId }),
               var props = db.entries[idx].voiceProposals,
               let pidx = props.firstIndex(where: { $0.id == proposal.id }) {
                props[pidx].localPendingAction = "apply"
                db.entries[idx].voiceProposals = props
            }
            db.intents.append(Intent(action: .upsert, entryId: sourceId, wire: wire))
        }) {
            Task { await sync() }
        }
    }

    func rejectVoiceProposal(sourceId: UUID, proposalId: UUID, reason: String) {
        guard let wire = try? API.wire("POST", "/voice-proposals/\(proposalId.wire)/reject",
                                       ["reason": reason]) else { return }
        if transaction({ db in
            if let idx = db.entries.firstIndex(where: { $0.id == sourceId }),
               var props = db.entries[idx].voiceProposals,
               let pidx = props.firstIndex(where: { $0.id == proposalId }) {
                props[pidx].localPendingAction = "reject"
                db.entries[idx].voiceProposals = props
            }
            db.intents.append(Intent(action: .upsert, entryId: sourceId, wire: wire))
        }) {
            Task { await sync() }
        }
    }

    /// 重新打开已完成或已取消的待办。旧提醒不会恢复。
    func reopen(_ entry: Entry) {
        let previous = latest(entry)
        guard previous.kind == .task, Self.isClosed(previous),
              let wire = try? API.wire("POST", "/items/\(previous.id.wire)/task-status", ["status": "open"]) else { return }
        var edited = previous
        var reminder = edited.reminder ?? Reminder()
        reminder.status = .undated
        reminder.date = nil
        reminder.history.append("\(displayDate(Date())) · 重新打开")
        edited.reminder = reminder
        edited.taskStatus = "open"
        if transaction({ db in
            guard let row = db.entries.firstIndex(where: { $0.id == edited.id }) else { return }
            db.entries[row] = edited
            db.intents.append(Intent(action: .upsert, entryId: edited.id, entry: edited, previous: previous, wire: wire))
        }) { Task { await refreshNotifications() } }
    }

    /// 只有待办能标为完成。首次同步前服务端可能识别成别的类型，先在创建之后明确提交类型。
    private func confirmAsTask(_ entry: inout Entry) {
        guard entry.version == 0, entry.autoKind == true,
              let patch = try? API.wire("PATCH", "/items/\(entry.id.wire)", ["base_version": 1, "type": "task"]) else { return }
        entry.autoKind = false
        var sent = entry
        sent.version = 1
        transaction { $0.intents.append(Intent(action: .upsert, entryId: sent.id, entry: sent, previous: sent, wire: patch)) }
    }

    func snoozeReview(_ entry: Entry) {
        var edited = latest(entry)
        edited.snoozedUntil = Calendar.current.date(byAdding: .day, value: 1, to: Date())
        _ = put(edited)
    }

    func skipAssociation() {
        transaction { $0.settings.skippedAssociationUntil = Calendar.current.date(byAdding: .day, value: 1, to: Date()) }
    }

    func archive(_ entry: Entry) {
        var edited = latest(entry)
        edited.archived.toggle()
        if put(edited) {
            archivedUndo = edited.archived ? edited.id : nil
            selectIfMissing()
        }
    }

    func undoArchive() {
        guard let id = archivedUndo, var edited = entries.first(where: { $0.id == id }), edited.archived else { return }
        edited.archived = false
        archivedUndo = nil
        if put(edited), route == .inbox {
            selection = id
            selectIfMissing()
        }
    }

    func delete(_ entry: Entry) {
        if archivedUndo == entry.id { archivedUndo = nil }
        if library.failedIntents.contains(where: { $0.entryId == entry.id && $0.action == .upsert && $0.previous == nil }),
           !library.remoteEntries.contains(where: { $0.id == entry.id }) {
            if transaction({ Self.tombstone(entry.id, in: &$0) }) {
                removeTombstoneAudio()
                selectIfMissing()
            }
            return
        }
        var edited = latest(entry)
        edited.deleted = true
        if put(edited) {
            selectIfMissing()
            Task { await refreshNotifications() }
        }
    }

    func selectIfMissing() {
        // 同类文章都删掉或改了类型，回到原来的列表
        if categoryScope != nil, visibleEntries.isEmpty { closeCategory() }
        if current?.id != selection { leaveDetail(); selection = current?.id; tab = .reading; anchor = nil }
    }

    @discardableResult
    func confirm(_ excerpt: Excerpt) -> Bool {
        guard !excerpt.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !excerpt.text.unicodeScalars.contains(where: { $0.value == 0 }),
              excerpt.version != nil, excerpt.hash != nil, excerpt.error == nil,
              let record = excerpt.citations.first?.entryId else { return false }
        if let existing = library.excerpts.first(where: { $0.id == excerpt.id }), existing.status != "needs_preview" { return true }
        return transaction { db in
            db.excerpts.removeAll { $0.id == excerpt.id }
            db.failedIntents.removeAll { $0.excerpt?.id == excerpt.id }
            db.excerpts.append(excerpt)
            db.intents.append(Intent(action: .publish, entryId: record, excerpt: excerpt))
        }
    }

    static func shouldReloadReview(_ review: DailyReview?, lastAttempt: Date, minimumGap: TimeInterval,
                                   now: Date, calendar: Calendar) -> Bool {
        let fresh = review.map { $0.timezone == calendar.timeZone.identifier && calendar.isDate($0.date, inSameDayAs: now) } ?? false
        return !fresh && now.timeIntervalSince(lastAttempt) >= minimumGap
    }

    /// 应用一直开着时跨天补取回顾。失败不提示，隔一段时间再试。
    func reloadReviewIfStale(minimumGap: TimeInterval) async {
        guard library.settings.showReview, api != nil,
              Self.shouldReloadReview(library.dailyReview, lastAttempt: lastReviewAttempt, minimumGap: minimumGap,
                                      now: Date(), calendar: .current) else { return }
        await loadReview(quiet: true)
    }

    func updateSettings(_ change: (inout Settings) -> Void) {
        transaction { change(&$0.settings) }
    }

    func isPending(_ id: UUID) -> Bool {
        library.intents.contains { $0.entryId == id && $0.action == .upsert }
    }

    func isProcessing(_ id: UUID) -> Bool {
        library.intents.contains { $0.entryId == id && ($0.action == .reply || $0.action == .analyze) }
    }
}

/// 窗口顶部的同步状态。
enum SyncState: Equatable {
    case synced, syncing, pending(count: Int), attention(count: Int), localOnly

    /// 从未配对时，存在本机就是正常状态，待传内容不算待办；真正的失败始终要提示。
    static func resolve(failed: Int, problem: Bool, pending: Int, syncing: Bool, everPaired: Bool, connected: Bool) -> SyncState {
        if failed > 0 { return .attention(count: failed) }
        if problem { return .attention(count: 1) }
        guard everPaired else { return .localOnly }
        if pending > 0 { return .pending(count: pending) }
        if syncing { return .syncing }
        return connected ? .synced : .localOnly
    }
}

func displayDate(_ date: Date, timezone: String = TimeZone.current.identifier) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "zh_Hans")
    formatter.timeZone = TimeZone(identifier: timezone)
    formatter.dateFormat = "M 月 d 日 HH:mm"
    return formatter.string(from: date)
}
