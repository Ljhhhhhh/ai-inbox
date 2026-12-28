import XCTest
@testable import Fubiao

private actor QuietCenter: ReminderCenter {
    private var pending = Set<String>()
    func access(request: Bool) async throws -> ReminderAccess { .allowed }
    func inventory() -> ReminderInventory { .init(pending: pending, delivered: []) }
    func remove(pending ids: Set<String>, delivered: Set<String>) { pending.subtract(ids) }
    func schedule(id: String, at date: Date) { pending.insert(id) }
}

private actor SpaceNotices: ResultNotifying {
    private(set) var posted: [ResultNotice] = []
    func post(_ notice: ResultNotice) { posted.append(notice) }
}

private final class CurrentStore: @unchecked Sendable {
    var value: SQLiteInboxStore!
}

/// 通知上的动作只能改它自己那个账号的记录。
final class ReminderSpaceTests: XCTestCase {
    private let appID = "app.test"
    private let account = UUID()

    func testAnotherAccountsNotificationChangesNothingUntilItsOwnerIsBack() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fubiao-space-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        func open(_ space: AccountSpaceID) throws -> SQLiteInboxStore {
            let store = try SQLiteInboxStore(file: root.appendingPathComponent(space.key + ".sqlite3"), reminders: QuietCenter(),
                                             notificationPrefix: appID + ".reminder.", space: space)
            addTeardownBlock { await store.close() }
            return store
        }
        let mine = try open(.account(account)), other = try open(.standard)
        let current = CurrentStore()
        current.value = mine
        let id = UUID()
        var draft = InboxDraft(text: "交房租", selectedKind: .task)
        draft.reminderAt = Date().addingTimeInterval(600)
        _ = try await mine.apply(.capture(id: id, draft: draft))
        let row = try await mine.record(id)
        let identifier = "\(appID).reminder.\(account.uuidString.lowercased()).\(id.uuidString).\(row!.planRevision)"
        XCTAssertEqual(ReminderTarget(identifier: identifier, appID: appID),
                       ReminderTarget(itemID: id, planRevision: row!.planRevision, account: account))
        XCTAssertNil(ReminderTarget(identifier: "\(appID).reminder.abc.\(id.uuidString).1", appID: appID))

        let notices = SpaceNotices()
        let journal = ReminderJournal(directory: root.appendingPathComponent("actions"))
        let actions = ReminderActions(appID: appID, journal: journal, notices: notices) { current.value }

        current.value = other
        let done = await actions.respond(action: ReminderNotice.done, identifier: identifier, info: [:])
        XCTAssertFalse(done.changed)
        let opened = await actions.respond(action: "open", identifier: identifier, info: [:])
        XCTAssertNil(opened.show, "不能跳到别的账号的记录")
        let posted = await notices.posted
        XCTAssertEqual(posted.map(\.space), [.account(account), .account(account)])
        XCTAssertEqual(posted.first?.userInfo["space"], account.uuidString.lowercased())
        let result = await actions.respond(action: "open", identifier: "\(appID).result.\(id.uuidString)",
                                           info: posted[0].userInfo)
        XCTAssertNil(result.show)
        XCTAssertEqual(journal.all().count, 1)
        let kept = await actions.drain()
        XCTAssertEqual(kept, [.elsewhere])

        current.value = mine
        let applied = await actions.drain()
        XCTAssertEqual(applied, [.completed])
        let finished = try await mine.record(id)
        XCTAssertNotNil(finished?.completedAt)
        XCTAssertTrue(journal.all().isEmpty)

        try journal.add(.init(target: .init(itemID: id, planRevision: 1, account: account), kind: .done, at: Date()))
        try journal.add(.init(target: .init(itemID: id, planRevision: 1), kind: .done, at: Date()))
        journal.purge(.account(account))
        XCTAssertEqual(journal.all().map(\.target.space), [.standard])
    }
}
