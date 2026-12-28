import XCTest
@testable import Fubiao

private actor FakeCenter: ReminderCenter {
    var pending: [String: Date] = [:]
    var delivered: Set<String> = []

    func access(request: Bool) -> ReminderAccess { .allowed }
    func inventory() -> ReminderInventory { .init(pending: Set(pending.keys), delivered: delivered) }
    func remove(pending ids: Set<String>, delivered gone: Set<String>) {
        ids.forEach { pending[$0] = nil }
        delivered.subtract(gone)
    }
    func schedule(id: String, at date: Date) { pending[id] = date }
    func deliver(_ id: String) { delivered.insert(id) }
}

private actor Notices: ResultNotifying {
    private(set) var posted: [ResultNotice] = []
    func post(_ notice: ResultNotice) { posted.append(notice) }
}

private final class Clock: @unchecked Sendable {
    var date = Date(timeIntervalSinceReferenceDate: 800_000_000)
}

private final class Switch: @unchecked Sendable {
    var locked = false
}

final class ReminderActionsTests: XCTestCase {
    private let appID = "app.fubiao.ios.acceptance"
    private var root: URL!
    private var store: SQLiteInboxStore!
    private var actions: ReminderActions!
    private let center = FakeCenter()
    private let notices = Notices()
    private let clock = Clock()
    private let library = Switch()
    private var journal: ReminderJournal!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("fubiao-reminder-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let clock = clock, library = library
        let store = try SQLiteInboxStore(file: root.appendingPathComponent("inbox.sqlite3"), reminders: center,
                                         notificationPrefix: appID + ".reminder.", capacity: 2, handoff: nil,
                                         now: { clock.date })
        addTeardownBlock { await store.close() }
        self.store = store
        journal = ReminderJournal(directory: root.appendingPathComponent("actions"))
        actions = ReminderActions(appID: appID, journal: journal, notices: notices, now: { clock.date }) {
            if library.locked { throw StoreError.invalidConfiguration }
            return store
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func task(after seconds: TimeInterval = 600) async throws -> (InboxItem, ReminderTarget) {
        let id = UUID()
        var draft = InboxDraft()
        draft.text = "交房租"
        draft.selectedKind = .task
        draft.reminderAt = clock.date.addingTimeInterval(seconds)
        _ = try await store.apply(.capture(id: id, draft: draft))
        _ = try await store.reconcileReminders()
        return (try await item(id), try await target(id))
    }

    private func item(_ id: UUID) async throws -> InboxItem {
        let snapshot = try await store.load()
        return try XCTUnwrap(snapshot.items.first { $0.id == id })
    }

    private func target(_ id: UUID) async throws -> ReminderTarget {
        let row = try await store.record(id)
        return ReminderTarget(itemID: id, planRevision: try XCTUnwrap(row).planRevision)
    }

    private func identifier(_ target: ReminderTarget) -> String {
        "\(appID).reminder.\(target.itemID.uuidString).\(target.planRevision)"
    }

    func testIdentifierNamesOnePlanOfThisAppOnly() {
        let id = UUID()
        XCTAssertEqual(ReminderTarget(identifier: "\(appID).reminder.\(id.uuidString).3", appID: appID),
                       ReminderTarget(itemID: id, planRevision: 3))
        for text in ["app.fubiao.ios.reminder.\(id.uuidString).3", "\(appID).reminder.\(id.uuidString)",
                     "\(appID).reminder.\(id.uuidString).x", "\(appID).reminder.abc.3", "\(appID).result.\(id.uuidString)"] {
            XCTAssertNil(ReminderTarget(identifier: text, appID: appID), text)
        }
    }

    func testScheduledIdentifierMatchesWhatTheActionChecks() async throws {
        let (_, target) = try await task()
        let pending = await center.pending
        XCTAssertEqual(Array(pending.keys), [identifier(target)])
    }

    func testDoneCompletesOnceAndRemovesTheReminder() async throws {
        let (item, target) = try await task()
        let response = await actions.respond(action: ReminderNotice.done, identifier: identifier(target), info: [:])
        XCTAssertEqual(response, ReminderResponse(changed: true))
        let done = try await self.item(item.id)
        XCTAssertNotNil(done.completedAt)
        let again = await actions.perform(.done, on: target)
        XCTAssertEqual(again, .ignored)
        let pending = await center.pending, posted = await notices.posted
        XCTAssertTrue(pending.isEmpty)
        XCTAssertTrue(posted.isEmpty)
        XCTAssertTrue(journal.all().isEmpty)
    }

    func testOldNotificationCannotTouchTheNewPlan() async throws {
        let (item, old) = try await task()
        let later = clock.date.addingTimeInterval(7200)
        _ = try await store.apply(.reschedule(item: item, date: later))
        for kind in [PendingReminderAction.Kind.done, .snooze] {
            let outcome = await actions.perform(kind, on: old)
            XCTAssertEqual(outcome, .outdated)
        }
        let now = try await self.item(item.id)
        XCTAssertNil(now.completedAt)
        XCTAssertEqual(now.reminderAt, later)
        let posted = await notices.posted
        XCTAssertEqual(posted.map(\.body), Array(repeating: "这条提醒的时间已经改过，这次没有动它。", count: 2))
    }

    func testMissingRecordIsIgnored() async {
        let outcome = await actions.perform(.done, on: ReminderTarget(itemID: UUID(), planRevision: 1))
        XCTAssertEqual(outcome, .ignored)
        let posted = await notices.posted
        XCTAssertTrue(posted.isEmpty)
    }

    func testSnoozeThenUndoWithinTheWindow() async throws {
        let (item, target) = try await task()
        let response = await actions.respond(action: ReminderNotice.snooze, identifier: identifier(target), info: [:])
        let offer = try XCTUnwrap(response.offer)
        XCTAssertEqual(offer.until, clock.date.addingTimeInterval(20))
        let moved = try await self.item(item.id)
        XCTAssertEqual(moved.reminderAt, clock.date.addingTimeInterval(3600))
        XCTAssertEqual(moved.reminderState, .registered)
        let first = await notices.posted
        let notice = try XCTUnwrap(first.last)
        XCTAssertTrue(notice.body.hasPrefix("已推迟到"), notice.body)
        XCTAssertFalse(notice.body.contains("交房租"), "通知里不带正文")

        // 点结果通知正文：应用里给同一个撤销入口。
        let opened = await actions.respond(action: "com.apple.UNNotificationDefaultActionIdentifier",
                                           identifier: notice.identifier, info: notice.userInfo)
        XCTAssertEqual(opened.show?.action, .snoozed(undoID: offer.undoID, until: offer.until))

        let undone = await actions.respond(action: ReminderNotice.undo, identifier: notice.identifier, info: notice.userInfo)
        XCTAssertTrue(undone.changed)
        let back = try await self.item(item.id)
        XCTAssertEqual(back.reminderAt, item.reminderAt)
        let last = await notices.posted.last
        XCTAssertEqual(last?.body, "已撤销，回到原来的时间。")
    }

    func testExpiredUndoKeepsTheNewTimeAndSaysSo() async throws {
        let (item, target) = try await task()
        guard case let .snoozed(offer) = await actions.perform(.snooze, on: target) else { return XCTFail("应当延后") }
        let posted = await notices.posted
        let notice = try XCTUnwrap(posted.last)
        let moved = offer.until.addingTimeInterval(-20 + 3600)
        clock.date = offer.until.addingTimeInterval(1)
        let response = await actions.respond(action: ReminderNotice.undo, identifier: notice.identifier, info: notice.userInfo)
        XCTAssertFalse(response.changed)
        let now = try await self.item(item.id)
        XCTAssertEqual(now.reminderAt, moved)
        let last = await notices.posted.last
        XCTAssertEqual(last?.body, "撤销时间过了，新时间仍然有效。打开浮标可以改期。")
    }

    func testLockedLibraryKeepsTheActionAndAppliesItOnce() async throws {
        let (item, target) = try await task()
        library.locked = true
        let response = await actions.respond(action: ReminderNotice.done, identifier: identifier(target), info: [:])
        XCTAssertFalse(response.changed)
        XCTAssertEqual(journal.all().count, 1, "没写成的动作要留着")
        let posted = await notices.posted
        XCTAssertEqual(posted.map(\.body), ["还没记下「做完了」。打开浮标时会补上。"])
        let stillLocked = await actions.drain()
        XCTAssertEqual(stillLocked, [.waiting])

        library.locked = false
        let applied = await actions.drain()
        XCTAssertEqual(applied, [.completed])
        let done = try await self.item(item.id)
        XCTAssertNotNil(done.completedAt)
        let again = await actions.drain()
        XCTAssertEqual(again, [])
    }

    func testReplayedSnoozeCountsFromTheTap() async throws {
        let (item, target) = try await task()
        library.locked = true
        let tapped = clock.date
        _ = await actions.perform(.snooze, on: target)
        clock.date = tapped.addingTimeInterval(1800)
        library.locked = false
        _ = await actions.drain()
        let moved = try await self.item(item.id)
        XCTAssertEqual(moved.reminderAt, tapped.addingTimeInterval(3600))
    }

    func testReplayAfterTheSnoozedTimeChangesNothing() async throws {
        let (item, target) = try await task()
        library.locked = true
        _ = await actions.perform(.snooze, on: target)
        clock.date = clock.date.addingTimeInterval(4000)
        library.locked = false
        let outcomes = await actions.drain()
        XCTAssertEqual(outcomes, [.missed])
        let now = try await self.item(item.id)
        XCTAssertEqual(now.reminderAt, item.reminderAt)
    }

    /// 写进库了、记录还没删就被杀：补做时认得出已经做过。
    func testReplayOfAnAppliedSnoozeIsSilent() async throws {
        let (_, target) = try await task()
        let tapped = clock.date
        _ = await actions.perform(.snooze, on: target)
        try journal.add(PendingReminderAction(target: target, kind: .snooze, at: tapped))
        let count = await notices.posted.count
        let outcomes = await actions.drain()
        XCTAssertEqual(outcomes, [.ignored])
        let after = await notices.posted.count
        XCTAssertEqual(after, count)
    }

    func testPickTimeOnlyForTheCurrentPlan() async throws {
        let (item, target) = try await task()
        var response = await actions.respond(action: ReminderNotice.pickTime, identifier: identifier(target), info: [:])
        XCTAssertEqual(response.show?.action, .pickTime)
        XCTAssertEqual(response.show?.itemID, item.id)
        _ = try await store.apply(.reschedule(item: item, date: clock.date.addingTimeInterval(900)))
        response = await actions.respond(action: ReminderNotice.pickTime, identifier: identifier(target), info: [:])
        XCTAssertEqual(response.show?.action, .open)
        library.locked = true
        response = await actions.respond(action: ReminderNotice.pickTime, identifier: identifier(target), info: [:])
        XCTAssertEqual(response.show?.action, .open)
    }

    func testForeignNotificationsDoNothing() async {
        let response = await actions.respond(action: ReminderNotice.done, identifier: "other.\(UUID())", info: [:])
        XCTAssertEqual(response, ReminderResponse())
    }

    /// 名额只算待发的提醒：结果通知不占名额，对账也不把它清掉。
    func testResultNoticesNeitherTakeCapacityNorGetRemoved() async throws {
        let result = "\(appID).result.\(UUID().uuidString)"
        await center.deliver(result)
        for seconds in [600.0, 700, 800] { _ = try await task(after: seconds) }
        _ = try await store.reconcileReminders()
        let pending = await center.pending, delivered = await center.delivered
        XCTAssertEqual(pending.count, 2)
        XCTAssertEqual(delivered, [result])
    }
}
