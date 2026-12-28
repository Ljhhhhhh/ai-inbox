import XCTest
@testable import Fubiao
import SQLite3

private actor TestReminderCenter: ReminderCenter {
    var permission: ReminderAccess = .allowed
    var pending: [String: Date] = [:]
    var delivered = Set<String>()
    var prompts = 0
    var reject = false
    var failures = 0
    var attempts: [String] = []

    func access(request: Bool) async throws -> ReminderAccess {
        if request { prompts += 1 }
        return permission
    }
    func inventory() -> ReminderInventory { .init(pending: Set(pending.keys), delivered: delivered) }
    func remove(pending old: Set<String>, delivered seen: Set<String>) {
        for key in old { pending.removeValue(forKey: key) }
        delivered.subtract(seen)
    }
    func schedule(id: String, at date: Date) throws {
        attempts.append(id)
        if failures > 0 { failures -= 1; throw StoreError.damaged }
        if reject { throw StoreError.damaged }
        pending[id] = date
    }
    func setAccess(_ value: ReminderAccess) { permission = value }
    func rejectSchedules(_ flag: Bool) { reject = flag }
    func failNext(_ count: Int) { failures = count }
    func fire(_ id: String) { pending.removeValue(forKey: id); delivered.insert(id) }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_850_000_000)
    func read() -> Date { lock.withLock { date } }
    func advance(_ seconds: Double) { lock.withLock { date.addTimeInterval(seconds) } }
}

final class SQLiteInboxStoreTests: XCTestCase {
    private var root: URL!
    private var file: URL { root.appendingPathComponent("inbox.sqlite") }
    private let center = TestReminderCenter()
    private let clock = TestClock()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testOnlyARecognizedShortageIsBlamedOnSpace() {
        let full = "手机存储空间满了，浮标暂时打不开。记录都还在，腾出一点空间后点「重新打开」。"
        XCTAssertEqual(openFailureMessage(StoreError.database(13)), full)
        XCTAssertEqual(openFailureMessage(CocoaError(.fileWriteOutOfSpace)), full)
        XCTAssertEqual(openFailureMessage(POSIXError(.ENOSPC)), full)
        // 现在写得进去，“打不开”就不是空间的事；其余照原样说。
        for error in [StoreError.database(14), .database(10), .damaged, .unsupportedVersion] {
            XCTAssertEqual(openFailureMessage(error), error.localizedDescription)
        }
        XCTAssertNotEqual(openFailureMessage(POSIXError(.EACCES)), full)
    }

    /// 提醒出错时日志里要认得出是哪种库错误，又不能带路径和内容。
    func testALoggedDatabaseErrorKeepsOnlyItsCode() {
        XCTAssertEqual(errorCode(StoreError.database(6922)), "sqlite 6922")
        let denied = NSError(domain: NSCocoaErrorDomain, code: 513, userInfo: [NSFilePathErrorKey: "/不该出现"])
        XCTAssertEqual(errorCode(denied), NSCocoaErrorDomain + " 513")
    }

    private func open(capacity: Int = 64, retries: [TimeInterval] = []) throws -> SQLiteInboxStore {
        let clock = clock
        let store = try SQLiteInboxStore(file: file, reminders: center, notificationPrefix: "isolated.", capacity: capacity,
                                         reminderRetryDelays: retries, now: { clock.read() })
        addTeardownBlock { await store.close() }
        return store
    }

    private func wait(_ what: String, until done: () async throws -> Bool) async throws {
        for _ in 0..<500 {
            if try await done() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("timed out: " + what)
    }

    private func planned(_ store: SQLiteInboxStore, after seconds: Double = 1800) async throws {
        let due = clock.read().addingTimeInterval(seconds)
        _ = try await store.apply(.capture(id: UUID(), draft: .init(text: "明确安排", reminderAt: due)))
    }

    private func state(_ store: SQLiteInboxStore) async throws -> LocalReminderState? {
        try await store.load().items.first?.reminderState
    }

    func testRejectedRegistrationRetriesUntilItSucceeds() async throws {
        await center.failNext(2)
        let store = try open(retries: [0.05, 0.05, 0.05, 0.05])
        let posted = expectation(forNotification: .inboxReminderStatesChanged, object: nil)
        try await planned(store)
        try await wait("first attempt") { await self.center.attempts.count == 1 }
        let during = try await state(store)
        XCTAssertEqual(during, .pending)
        try await wait("registered") { try await self.state(store) == .registered }
        await fulfillment(of: [posted], timeout: 2)
        try await Task.sleep(nanoseconds: 150_000_000)
        let attempts = await center.attempts, inventory = await center.inventory()
        XCTAssertEqual(attempts.count, 3, "nothing is scheduled again once registered")
        XCTAssertEqual(inventory.pending.count, 1)
    }

    func testRegistrationFailsOnlyAfterTheRetriesAreUsedUp() async throws {
        await center.rejectSchedules(true)
        let store = try open(retries: [0.02, 0.02, 0.02])
        try await planned(store)
        try await wait("failed") { try await self.state(store) == .failed }
        try await Task.sleep(nanoseconds: 150_000_000)
        var attempts = await center.attempts
        XCTAssertEqual(attempts.count, 4)

        // Coming back to the app starts over.
        await center.rejectSchedules(false)
        let resumed = try await store.resumeReminders()
        XCTAssertEqual(resumed.items.first?.reminderState, .registered)
        attempts = await center.attempts
        XCTAssertEqual(attempts.count, 5)
    }

    func testRetriesStopWhenThePlanChangesOrCompletes() async throws {
        await center.rejectSchedules(true)
        let store = try open(retries: [0.3])
        try await planned(store)
        try await wait("first plan") { await self.center.attempts.count == 1 }
        var items = try await store.load().items
        let original = await center.attempts[0]

        _ = try await store.apply(.reschedule(item: XCTUnwrap(items.first), date: clock.read().addingTimeInterval(3600)))
        try await wait("new plan failed") { try await self.state(store) == .failed }
        var attempts = await center.attempts
        XCTAssertEqual(attempts.filter { $0 == original }.count, 1)
        XCTAssertEqual(attempts.count, 3, "one attempt and one retry for the new plan")

        await center.rejectSchedules(false)
        await center.failNext(1)
        items = try await store.load().items
        _ = try await store.apply(.reschedule(item: XCTUnwrap(items.first), date: clock.read().addingTimeInterval(7200)))
        try await wait("third plan") { await self.center.attempts.count == 4 }
        items = try await store.load().items
        _ = try await store.apply(.complete(item: XCTUnwrap(items.first)))
        try await Task.sleep(nanoseconds: 600_000_000)
        attempts = await center.attempts
        let inventory = await center.inventory()
        XCTAssertEqual(attempts.count, 4)
        XCTAssertTrue(inventory.pending.isEmpty)
    }

    private func operations() throws -> Int {
        try SQLite(file: file).rows("SELECT COUNT(*) FROM outbox") { Int(sqlite3_column_int($0, 0)) }[0]
    }

    func testClassificationAndExplicitTimes() throws {
        XCTAssertEqual(CaptureKind.resolve(.init(text: "读一读 https://example.org/a，再记几句")), .article)
        XCTAssertEqual(CaptureKind.resolve(.init(text: "买 example.org 这个名字")), .idea)
        XCTAssertEqual(CaptureKind.resolve(.init(text: "提醒我交材料")), .task)
        XCTAssertEqual(CaptureKind.resolve(.init(text: "提醒我发昨天的单据")), .task)
        XCTAssertEqual(CaptureKind.resolve(.init(text: "不用提醒我交材料")), .idea)
        XCTAssertEqual(CaptureKind.resolve(.init(text: "明天下午三点开会")), .task)
        XCTAssertEqual(CaptureKind.resolve(.init(text: "20 分钟后打电话")), .task)
        XCTAssertEqual(CaptureKind.resolve(.init(text: "明天99点开会")), .idea)
        XCTAssertEqual(CaptureKind.resolve(.init(text: "下午开会讨论了预算")), .idea)
        XCTAssertEqual(CaptureKind.resolve(.init(text: "https://example.org", selectedKind: .note)), .note)
    }

    func testCaptureRestartReplayAndUndo() async throws {
        let store = try open()
        let draft = InboxDraft(text: " 第一行\n第二行 ")
        let id = UUID()
        try await store.saveDraft(draft)
        let before = try await open().load()
        XCTAssertEqual(before.draft, draft)
        let receipt = try await store.apply(.capture(id: id, draft: draft))
        XCTAssertEqual(receipt.snapshot.draft, InboxDraft())
        XCTAssertEqual(receipt.snapshot.items.first?.text, draft.text)
        let reopened = try open()
        let retry = try await reopened.apply(.capture(id: id, draft: draft))
        XCTAssertNil(retry.undoID)
        XCTAssertEqual(retry.snapshot.items.map(\.id), [id])
        XCTAssertEqual(try operations(), 1)
        let restored = try await reopened.undo(XCTUnwrap(receipt.undoID))
        XCTAssertEqual(restored.draft, draft)
        XCTAssertTrue(restored.items.isEmpty)
        XCTAssertEqual(try operations(), 0)
        let replay = try await reopened.apply(.capture(id: id, draft: draft))
        XCTAssertTrue(replay.snapshot.items.isEmpty)
    }

    func testAccessibleUndoAndReminderOptOutSurviveRestart() async throws {
        let store: any InboxStore = try open()
        let draft = InboxDraft(text: "明晚八点交材料", selectedKind: .task, reminderSuppressed: true)
        try await store.saveDraft(draft)
        let restored = try await open().load()
        XCTAssertEqual(restored.draft, draft)
        let receipt = try await store.apply(.capture(id: UUID(), draft: draft), undoWindow: 20)
        XCTAssertEqual(receipt.undoUntil, clock.read().addingTimeInterval(20))
        XCTAssertNil(receipt.snapshot.items.first?.reminderAt)
        let available = try SQLite(file: file).rows("SELECT available_at FROM outbox") {
            Date(timeIntervalSince1970: sqlite3_column_double($0, 0))
        }
        XCTAssertEqual(available.first, receipt.undoUntil)
        clock.advance(19)
        let reverted = try await open().undo(XCTUnwrap(receipt.undoID))
        XCTAssertEqual(reverted.draft, draft)
        XCTAssertTrue(reverted.items.isEmpty)
        XCTAssertEqual(try operations(), 0)
    }

    func testLegacyDraftAndUndoDeadline() async throws {
        let draft = try JSONDecoder().decode(InboxDraft.self, from: Data(#"{"text":"旧草稿"}"#.utf8))
        XCTAssertNil(draft.reminderSuppressed)
        let store: any InboxStore = try open()
        let receipt = try await store.apply(.capture(id: UUID(), draft: draft), undoWindow: 20)
        clock.advance(20)
        do {
            _ = try await store.undo(XCTUnwrap(receipt.undoID))
            XCTFail("expired undo modified the record")
        } catch StoreError.expired {}
        XCTAssertEqual(try operations(), 1)
    }

    func testWriteFailureRollsBackWholeCaptureAndCanRetry() async throws {
        let store = try open()
        let draft = InboxDraft(text: "未提交")
        let id = UUID()
        try await store.saveDraft(draft)
        let inspector = try SQLite(file: file)
        try inspector.exec("CREATE TRIGGER fail_write BEFORE INSERT ON outbox BEGIN SELECT RAISE(ABORT,'test'); END")
        do {
            _ = try await store.apply(.capture(id: id, draft: draft))
            XCTFail("Capture reported success")
        } catch {}
        let afterFailure = try await open().load()
        XCTAssertEqual(afterFailure, InboxSnapshot(items: [], draft: draft))
        XCTAssertEqual(try operations(), 0)
        try inspector.exec("DROP TRIGGER fail_write")
        let result = try await store.apply(.capture(id: id, draft: draft))
        XCTAssertEqual(result.snapshot.items.map(\.id), [id])
        XCTAssertEqual(try operations(), 1)
    }

    func testNewerDraftAndEditAreProtectedFromOldUndo() async throws {
        let store = try open()
        let receipt = try await store.apply(.capture(id: UUID(), draft: .init(text: "原话")))
        try await store.saveDraft(.init(text: "另一次输入"))
        do { _ = try await store.undo(XCTUnwrap(receipt.undoID)); XCTFail("overwrote draft") } catch StoreError.stale {}
        let item = try XCTUnwrap(receipt.snapshot.items.first)
        let edit = try await store.apply(.edit(item: item, text: "修改"))
        do { _ = try await store.apply(.edit(item: item, text: "旧修改")); XCTFail("stale edit") } catch StoreError.stale {}
        let restored = try await store.undo(XCTUnwrap(edit.undoID))
        XCTAssertEqual(restored.items.first?.text, item.text)
        XCTAssertEqual(restored.draft.text, "另一次输入")
        XCTAssertEqual(restored.items.first?.revision, item.revision + 2)
        XCTAssertEqual(try operations(), 1)
    }

    func testConcurrentRetryProducesOneOperationAndPreservesAnotherDraft() async throws {
        let store = try open()
        let id = UUID()
        let nextDraft = InboxDraft(text: "正在编辑的新草稿")
        try await store.saveDraft(nextDraft)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<12 {
                group.addTask { _ = try await store.apply(.capture(id: id, draft: .init(text: "重试"))) }
            }
            try await group.waitForAll()
        }
        let result = try await store.load()
        XCTAssertEqual(result.items.map(\.id), [id])
        XCTAssertEqual(result.draft, nextDraft)
        XCTAssertEqual(try operations(), 1)
    }

    func testExpiryAndInvalidInputSurviveRestart() async throws {
        let store = try open()
        let receipt = try await store.apply(.capture(id: UUID(), draft: .init(text: "保留")))
        clock.advance(5)
        let reopened = try open()
        do { _ = try await reopened.undo(XCTUnwrap(receipt.undoID)); XCTFail("late undo") } catch StoreError.expired {}
        do { _ = try await store.apply(.capture(id: UUID(), draft: .init(text: " \n "))); XCTFail("empty") } catch StoreError.empty {}
        do {
            _ = try await store.apply(.capture(id: UUID(), draft: .init(text: "过期", reminderAt: clock.read())))
            XCTFail("past")
        } catch StoreError.pastTime {}
        XCTAssertEqual(try operations(), 1)
    }

    func testCompleteRescheduleUndoAndPermissionInventory() async throws {
        let store = try open()
        let due = clock.read().addingTimeInterval(1800)
        await center.setAccess(.denied)
        let receipt = try await store.apply(.capture(id: UUID(), draft: .init(text: "明确安排", reminderAt: due)))
        var actual = try await store.reconcileReminders()
        XCTAssertEqual(actual.items.first?.reminderState, .denied)
        await center.setAccess(.allowed)
        await center.rejectSchedules(true)
        actual = try await store.reconcileReminders()
        XCTAssertEqual(actual.items.first?.reminderState, .failed)
        await center.rejectSchedules(false)
        actual = try await store.reconcileReminders()
        XCTAssertEqual(actual.items.first?.reminderState, .registered)
        var inventory = await center.inventory()
        let oldKey = try XCTUnwrap(inventory.pending.first)
        await center.fire(oldKey)
        let moved = try await store.apply(.reschedule(item: XCTUnwrap(actual.items.first), date: due.addingTimeInterval(60)))
        _ = try await store.reconcileReminders()
        inventory = await center.inventory()
        XCTAssertFalse(inventory.delivered.contains(oldKey))
        XCTAssertEqual(inventory.pending.count, 1)
        do { _ = try await store.undo(XCTUnwrap(receipt.undoID)); XCTFail("stale receipt") } catch StoreError.stale {}
        let done = try await store.apply(.complete(item: XCTUnwrap(moved.snapshot.items.first)))
        _ = try await store.reconcileReminders()
        inventory = await center.inventory()
        XCTAssertTrue(inventory.pending.isEmpty)
        let restored = try await store.undo(XCTUnwrap(done.undoID))
        XCTAssertEqual(restored.items.first?.reminderAt, due.addingTimeInterval(60))
        actual = try await store.reconcileReminders()
        XCTAssertEqual(actual.items.first?.reminderState, .registered)
        let cleared = try await store.apply(.reschedule(item: XCTUnwrap(actual.items.first), date: nil))
        XCTAssertNil(cleared.snapshot.items.first?.reminderAt)
        _ = try await store.reconcileReminders()
        inventory = await center.inventory()
        XCTAssertTrue(inventory.pending.isEmpty)
    }

    func testCapacityPrioritizesFutureAndPreservesOtherNamespaces() async throws {
        let store = try open(capacity: 2)
        let due = clock.read().addingTimeInterval(30)
        try await center.schedule(id: "unrelated", at: due)
        for delay in [60.0, 0] {
            _ = try await store.apply(.capture(id: UUID(), draft: .init(text: "时间", reminderAt: due.addingTimeInterval(delay))))
        }
        var actual = try await store.reconcileReminders()
        XCTAssertEqual(actual.items.first { $0.reminderAt == due }?.reminderState, .registered)
        XCTAssertEqual(actual.items.first { $0.reminderAt != due }?.reminderState, .pending)
        clock.advance(32)
        actual = try await store.reconcileReminders()
        XCTAssertEqual(actual.items.first { $0.reminderAt == due }?.reminderState, LocalReminderState.none)
        XCTAssertEqual(actual.items.first { $0.reminderAt != due }?.reminderState, .registered)
        let inventory = await center.inventory()
        XCTAssertTrue(inventory.pending.contains("unrelated"))
    }

    func testEditingTextAndUndoKeepSameRegisteredNotificationAcrossReopen() async throws {
        let store = try open()
        let due = clock.read().addingTimeInterval(60)
        _ = try await store.apply(.capture(id: UUID(), draft: .init(text: "旧正文", reminderAt: due)))
        let scheduled = try await store.reconcileReminders()
        let inventory = await center.inventory()
        let id = try XCTUnwrap(inventory.pending.first)
        await center.rejectSchedules(true)
        let edit = try await store.apply(.edit(item: XCTUnwrap(scheduled.items.first), text: "新正文"))
        _ = try await store.reconcileReminders()

        let reopened = try open()
        let afterEdit = try await reopened.reconcileReminders()
        XCTAssertEqual(afterEdit.items.first?.reminderState, .registered)
        XCTAssertEqual(afterEdit.items.first?.text, "新正文")
        _ = try await reopened.undo(XCTUnwrap(edit.undoID))
        let afterUndo = try await reopened.reconcileReminders()
        let afterUndoInventory = await center.inventory()
        XCTAssertEqual(afterUndo.items.first?.text, "旧正文")
        XCTAssertEqual(afterUndoInventory.pending, [id])
    }

    func testPermissionRecoveryOnlyForPersistedExplicitDate() async throws {
        let store = try open()
        await center.setAccess(.undetermined)
        _ = try await store.apply(.capture(id: UUID(), draft: .init(text: "明天下午三点开会")))
        let inferred = try await store.resumeReminders()
        let promptsBefore = await center.prompts
        XCTAssertNil(inferred.items.first?.reminderAt)
        XCTAssertEqual(promptsBefore, 0)

        _ = try await store.apply(.reschedule(item: XCTUnwrap(inferred.items.first), date: clock.read().addingTimeInterval(600)))
        _ = try await store.reconcileReminders()
        let reopened = try open()
        let promptsBeforeResume = await center.prompts
        let pending = try await reopened.resumeReminders()
        let promptsAfterResume = await center.prompts
        XCTAssertEqual(promptsAfterResume, promptsBeforeResume + 1)
        XCTAssertEqual(pending.items.first?.reminderState, .pending)
    }

    func testHandoffRecoveryBeforeAndAfterDatabaseCommit() async throws {
        let handoff = ShareHandoff(root: root.appendingPathComponent("group"), library: "acceptance")
        let store = try open()
        let draft = InboxDraft(text: "正在写")
        try await store.saveDraft(draft)
        let envelope = ShareEnvelope(version: 1, id: UUID(), library: "acceptance", capturedAt: clock.read(), text: "分享")
        let abandoned = handoff.root.appendingPathComponent("staging/unfinished")
        try FileManager.default.createDirectory(at: abandoned, withIntermediateDirectories: true)
        XCTAssertTrue(try handoff.entries().isEmpty)
        try handoff.publish(envelope)
        try handoff.publish(envelope)
        let url = try XCTUnwrap(handoff.entries().first)
        try await store.accept(handoff.read(url), library: "acceptance")
        let reopened = try open()
        // Simulate termination after the DB commit but before removing the manifest.
        try await reopened.importCommitted(from: handoff)
        let result = try await reopened.load()
        XCTAssertEqual(result.items.map(\.id), [envelope.id])
        XCTAssertEqual(result.draft, draft)
        XCTAssertEqual(try operations(), 1)
        XCTAssertTrue(try handoff.entries().isEmpty)
        XCTAssertThrowsError(try ShareHandoff(root: handoff.root, library: "other").publish(envelope))
    }

    func testMalformedHandoffPreservedWhileOtherSubmissionImports() async throws {
        let handoff = ShareHandoff(root: root.appendingPathComponent("group"), library: "isolated")
        let store = try open()
        let invalid = handoff.root.appendingPathComponent("committed/broken")
        try FileManager.default.createDirectory(at: invalid, withIntermediateDirectories: true)
        let envelope = ShareEnvelope(version: 1, id: UUID(), library: handoff.library, capturedAt: clock.read(), text: "有效")
        try handoff.publish(envelope)
        // Written by an extension newer than this app (T14): kept for the build that can read it.
        let newer = handoff.root.appendingPathComponent("committed/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: newer, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: [
            "version": 2, "id": newer.lastPathComponent, "library": "isolated", "capturedAt": 0, "text": "新版本写的"
        ]).write(to: newer.appendingPathComponent("manifest.json"))
        do { try await store.importCommitted(from: handoff); XCTFail("malformed") } catch HandoffError.incomplete {}
        let result = try await store.load()
        XCTAssertEqual(result.items.first?.id, envelope.id)
        XCTAssertEqual(Set(try handoff.entries().map(\.lastPathComponent)), ["broken", newer.lastPathComponent])
    }

    func testSharePublishFailureCanRetryWithSameEnvelope() async throws {
        let handoff = ShareHandoff(root: root.appendingPathComponent("group"), library: "acceptance")
        try FileManager.default.createDirectory(at: handoff.root, withIntermediateDirectories: true)
        let blocked = handoff.root.appendingPathComponent("committed")
        try Data().write(to: blocked)
        let envelope = ShareEnvelope(version: 1, id: UUID(), library: handoff.library,
                                     capturedAt: clock.read(), text: "保留并重试")
        XCTAssertThrowsError(try handoff.publish(envelope))
        let store = try open()
        let beforeRetry = try await store.load()
        XCTAssertTrue(beforeRetry.items.isEmpty)
        try FileManager.default.removeItem(at: blocked)
        try handoff.publish(envelope)
        try await store.importCommitted(from: handoff)
        let afterRetry = try await store.load()
        XCTAssertEqual(afterRetry.items.map(\.id), [envelope.id])
        XCTAssertEqual(try operations(), 1)
    }

    func testFutureSchemaFailsClosedWithoutDeletingUserData() async throws {
        let store = try open()
        try await store.saveDraft(.init(text: "来自较新版本"))
        let inspector = try SQLite(file: file)
        try inspector.exec("PRAGMA user_version=5")
        XCTAssertThrowsError(try open())
        let saved = try inspector.rows("SELECT payload FROM draft") { try SQLite.decode(InboxDraft.self, $0) }
        XCTAssertEqual(saved.first?.text, "来自较新版本")
    }
}
