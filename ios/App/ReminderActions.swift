import Foundation

/// 通知标识指向的那一版计划。默认空间是 `<appID>.reminder.<itemID>.<planRevision>`，
/// 账号空间在 itemID 前多一段账号编号。
struct ReminderTarget: Codable, Equatable, Sendable {
    let itemID: UUID
    let planRevision: Int
    var account: UUID? = nil  // 旧的动作记录没有这一项，即默认空间

    var space: AccountSpaceID { account.map(AccountSpaceID.account) ?? .standard }

    init(itemID: UUID, planRevision: Int, account: UUID? = nil) {
        self.itemID = itemID
        self.planRevision = planRevision
        self.account = account
    }

    init?(identifier: String, appID: String) {
        let prefix = appID + ".reminder."
        guard identifier.hasPrefix(prefix) else { return nil }
        var parts = identifier.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false)
        var account: UUID?
        if parts.count == 3 {
            guard let value = UUID(uuidString: String(parts.removeFirst())) else { return nil }
            account = value
        }
        guard parts.count == 2, let id = UUID(uuidString: String(parts[0])), let revision = Int(parts[1]) else { return nil }
        self.init(itemID: id, planRevision: revision, account: account)
    }
}

struct UndoOffer: Equatable, Sendable {
    let itemID: UUID
    let undoID: UUID
    let until: Date

    var request: NotificationRequest { .init(itemID: itemID, action: .snoozed(undoID: undoID, until: until)) }
}

/// 动作之后发的无声结果通知。只说时间和状态，不带正文。
struct ResultNotice: Equatable, Sendable {
    let identifier: String
    let itemID: UUID
    let body: String
    var undo: UndoOffer? = nil
    var space = AccountSpaceID.standard

    var userInfo: [String: String] {
        var info = ["item": itemID.uuidString]
        if space != .standard { info["space"] = space.key }
        if let undo {
            info["undo"] = undo.undoID.uuidString
            info["until"] = String(undo.until.timeIntervalSince1970)
        }
        return info
    }
}

protocol ResultNotifying: Sendable {
    func post(_ notice: ResultNotice) async
}

protocol ReminderActing: Sendable {
    var space: AccountSpaceID { get }
    func record(_ id: UUID) async throws -> StoredItem?
    func apply(_ change: InboxChange, undoWindow: TimeInterval) async throws -> InboxReceipt
    func undo(_ id: UUID) async throws -> InboxSnapshot
    func reconcileReminders() async throws -> InboxSnapshot
}

extension SQLiteInboxStore: ReminderActing {}

struct PendingReminderAction: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case done, snooze }
    let target: ReminderTarget
    let kind: Kind
    let at: Date
}

/// 按下的动作先记在这里，做完才删。只有编号和版本，不含正文，所以不加锁屏保护：库打不开时也能记下。
struct ReminderJournal: Sendable {
    let directory: URL

    private func file(_ action: PendingReminderAction) -> URL {
        let target = action.target
        let account = target.account.map { $0.uuidString + "." } ?? ""
        return directory.appendingPathComponent("\(account)\(target.itemID.uuidString).\(target.planRevision).\(action.kind.rawValue).json")
    }

    /// 账号从本机删掉后，它没做完的动作一起丢掉。
    func purge(_ space: AccountSpaceID) {
        all().filter { $0.target.space == space }.forEach(remove)
    }

    func add(_ action: PendingReminderAction) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(action).write(to: file(action), options: [.atomic, .noFileProtection])
    }

    func all() -> [PendingReminderAction] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { try? JSONDecoder().decode(PendingReminderAction.self, from: Data(contentsOf: $0)) }
            .sorted { $0.at < $1.at }
    }

    func remove(_ action: PendingReminderAction) {
        try? FileManager.default.removeItem(at: file(action))
    }
}

enum ReminderOutcome: Equatable, Sendable {
    case completed
    case snoozed(UndoOffer)
    /// 条目已完成、已删除，或这一下已经做过。
    case ignored
    /// 通知对应的计划已经改过。
    case outdated
    /// 补做时「一小时后」那个时间已经过了。
    case missed
    /// 库打不开或没写成，动作留着下次再做。
    case waiting
    /// 通知属于别的账号。当前账号不动，动作留到那个账号回来再做。
    case elsewhere
}

/// 处理通知回应以后界面要做的事。
struct ReminderResponse: Equatable {
    var show: NotificationRequest? = nil
    /// 在应用外延后的：撤销期内回到应用时，给同一个撤销入口。
    var offer: UndoOffer? = nil
    var changed = false
}

/// 通知上的动作。一次只做一个，只改通知对应的那一版计划。
actor ReminderActions {
    static let snoozeInterval: TimeInterval = 3600
    /// 存储层给一次改动的撤销期最长就是 20 秒。
    static let undoWindow: TimeInterval = 20

    private let appID: String
    private let journal: ReminderJournal
    private let store: @Sendable () async throws -> any ReminderActing
    private let notices: any ResultNotifying
    private let now: @Sendable () -> Date
    private var last: Task<Void, Never>?

    init(appID: String, journal: ReminderJournal, notices: any ResultNotifying,
         now: @escaping @Sendable () -> Date = { Date() },
         store: @escaping @Sendable () async throws -> any ReminderActing) {
        self.appID = appID
        self.journal = journal
        self.notices = notices
        self.now = now
        self.store = store
    }

    /// 系统通知的回应。认不出的标识什么都不做。
    func respond(action: String, identifier: String, info: [String: String]) async -> ReminderResponse {
        if let target = ReminderTarget(identifier: identifier, appID: appID) {
            if action != ReminderNotice.done && action != ReminderNotice.snooze, await isElsewhere(target.space) {
                await notify(target.itemID, "这条提醒属于另一个账号，登录回那个账号再看。", in: target.space)
                return ReminderResponse()
            }
            switch action {
            case ReminderNotice.done:
                return ReminderResponse(changed: await perform(.done, on: target) == .completed)
            case ReminderNotice.snooze:
                guard case let .snoozed(offer) = await perform(.snooze, on: target) else { return ReminderResponse() }
                return ReminderResponse(offer: offer, changed: true)
            case ReminderNotice.pickTime:
                return ReminderResponse(show: await pickTime(target))
            default:
                return ReminderResponse(show: .init(itemID: target.itemID, action: .open))
            }
        }
        guard identifier.hasPrefix(appID + ".result."), let item = info["item"].flatMap(UUID.init(uuidString:))
        else { return ReminderResponse() }
        let space = info["space"].flatMap(AccountSpaceID.init(key:)) ?? .standard
        if await isElsewhere(space) { return ReminderResponse() }
        let undoID = info["undo"].flatMap(UUID.init(uuidString:))
        if action == ReminderNotice.undo {
            guard let undoID else { return ReminderResponse() }
            return ReminderResponse(changed: await undo(undoID, item: item, in: space))
        }
        if let undoID, let until = info["until"].flatMap(Double.init) {
            return ReminderResponse(show: .init(itemID: item, action: .snoozed(undoID: undoID,
                                                                               until: Date(timeIntervalSince1970: until))))
        }
        return ReminderResponse(show: .init(itemID: item, action: .open))
    }

    func perform(_ kind: PendingReminderAction.Kind, on target: ReminderTarget) async -> ReminderOutcome {
        await serialized {
            let action = PendingReminderAction(target: target, kind: kind, at: self.now())
            do { try self.journal.add(action) } catch { logReminderFailure("journal", error) }
            let outcome = await self.run(action)
            let title = kind == .done ? "做完了" : "一小时后"
            if outcome == .waiting {
                await self.notify(target.itemID, "还没记下「\(title)」。打开浮标时会补上。", in: target.space)
            } else if outcome == .elsewhere {
                await self.notify(target.itemID, "这条提醒属于另一个账号，回到那个账号后补上「\(title)」。", in: target.space)
            }
            return outcome
        }
    }

    /// 资料库能打开时补做留下的动作。
    @discardableResult func drain() async -> [ReminderOutcome] {
        await serialized {
            var outcomes: [ReminderOutcome] = []
            for action in self.journal.all() { outcomes.append(await self.run(action)) }
            return outcomes
        }
    }

    /// 库打不开时不知道现在是谁，按当前账号处理：动作本来就会等库打开再核对。
    private func isElsewhere(_ space: AccountSpaceID) async -> Bool {
        guard let store = try? await store() else { return false }
        return store.space != space
    }

    private func pickTime(_ target: ReminderTarget) async -> NotificationRequest {
        if let store = try? await store(), let row = try? await store.record(target.itemID),
           row.completedAt == nil, row.planRevision == target.planRevision {
            return .init(itemID: target.itemID, action: .pickTime)
        }
        return .init(itemID: target.itemID, action: .open)
    }

    private func undo(_ id: UUID, item: UUID, in space: AccountSpaceID) async -> Bool {
        await serialized {
            do {
                let store = try await self.store()
                _ = try await store.undo(id)
                _ = try? await store.reconcileReminders()
                await self.notify(item, "已撤销，回到原来的时间。", in: space)
                return true
            } catch StoreError.expired, StoreError.stale {
                await self.notify(item, "撤销时间过了，新时间仍然有效。打开浮标可以改期。", in: space)
            } catch {
                logReminderFailure("undo", error)
                await self.notify(item, "没撤销成功，新时间仍然有效。打开浮标可以改期。", in: space)
            }
            return false
        }
    }

    private func run(_ action: PendingReminderAction) async -> ReminderOutcome {
        let outcome: ReminderOutcome
        do {
            // 改正文之类的并发写入会让第一次过期，计划没变就再来一次。
            do { outcome = try await attempt(action) } catch StoreError.stale { outcome = try await attempt(action) }
        } catch {
            logReminderFailure("action", error)
            return .waiting
        }
        if outcome != .elsewhere { journal.remove(action) }
        return outcome
    }

    private func attempt(_ action: PendingReminderAction) async throws -> ReminderOutcome {
        let store = try await store()
        let id = action.target.itemID, space = action.target.space
        guard store.space == space else { return .elsewhere }
        guard let row = try await store.record(id), row.completedAt == nil, row.kind == .task else { return .ignored }
        let date = action.at.addingTimeInterval(Self.snoozeInterval)
        guard row.planRevision == action.target.planRevision else {
            // 上次已经写进去、没来得及删记录，不算过时。
            if action.kind == .snooze && row.reminderAt == date { return .ignored }
            await notify(id, "这条提醒的时间已经改过，这次没有动它。", in: space)
            return .outdated
        }
        switch action.kind {
        case .done:
            _ = try await store.apply(.complete(item: row.item), undoWindow: 4)
            _ = try? await store.reconcileReminders()
            return .completed
        case .snooze:
            guard date > now() else {
                await notify(id, "「一小时后」没有记上，那个时间已经过了。打开浮标重新选。", in: space)
                return .missed
            }
            let receipt = try await store.apply(.reschedule(item: row.item, date: date), undoWindow: Self.undoWindow)
            let checked = try? await store.reconcileReminders()
            guard let undoID = receipt.undoID, let until = receipt.undoUntil else { return .ignored }
            let offer = UndoOffer(itemID: id, undoID: undoID, until: until)
            let registered = checked?.items.first { $0.id == id }?.reminderState == .registered
            await notify(id, registered ? "已推迟到\(clock(date))，\(Int(Self.undoWindow)) 秒内可撤销。"
                         : "时间已改到\(clock(date))，但系统没有登记提醒。打开浮标看看。", in: space, undo: offer)
            return .snoozed(offer)
        }
    }

    private func notify(_ item: UUID, _ body: String, in space: AccountSpaceID, undo: UndoOffer? = nil) async {
        await notices.post(ResultNotice(identifier: appID + ".result." + item.uuidString, itemID: item, body: body,
                                        undo: undo, space: space))
    }

    private func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return (Calendar.current.isDate(date, inSameDayAs: now()) ? " " : "明天 ") + formatter.string(from: date)
    }

    private func serialized<T: Sendable>(_ work: @escaping () async -> T) async -> T {
        let previous = last
        let task = Task {
            await previous?.value
            return await work()
        }
        last = Task { _ = await task.value }
        return await task.value
    }
}
