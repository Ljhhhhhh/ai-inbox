#if os(iOS)  // 要真资料库，macOS 上的逻辑测试脚本不编存储层
import Foundation
import XCTest
@testable import Fubiao

/// 假服务器外面包一层：打开开关后，删除以版本冲突退回。
private actor RefusingDeletes: SyncTransport {
    private let server: UploadServer
    private var refusing = false
    init(_ server: UploadServer) { self.server = server }
    func refuse() { refusing = true }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        if refusing, request.httpMethod == "DELETE" {
            return (Data(#"{"error":{"code":"version_conflict","message":"changed elsewhere"}}"#.utf8), 409)
        }
        return try await server.send(request)
    }
}

/// 删掉的记录的草稿什么时候清。真资料库，假服务器。
@MainActor
final class DeletedDraftsTests: XCTestCase {
    private var root: URL!
    private var suites: [String] = []
    private let clock = UploadClock()
    private let server = UploadServer()
    private let credentials = UploadCredentials()
    private lazy var transport = RefusingDeletes(server)
    private let question = UUID(), message = UUID(), other = UUID()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
        suites = []
        try FileManager.default.removeItem(at: root)
    }

    // MARK: 搭台

    private func open(_ name: String = "inbox.sqlite") throws -> SQLiteInboxStore {
        let clock = clock
        let store = try SQLiteInboxStore(file: root.appendingPathComponent(name), reminders: UploadReminders(),
                                         notificationPrefix: "isolated.", now: { clock.read() })
        addTeardownBlock { await store.close() }  // 先关库，再删目录
        return store
    }

    private func paired() async throws -> (SQLiteInboxStore, InboxSyncService) {
        let store = try open()
        let sync = InboxSyncService(store: store, credential: credentials, transport: transport)
        let preview = try await sync.previewPairing(address: "https://isolated.invalid", code: "ABCD-1234")
        _ = try await sync.confirmPairing(preview, deviceName: "测试", enableReminders: true)
        _ = try await sync.setAuthorization(.allowStorageOnly)
        return (store, sync)
    }

    /// 别处记的一条，已经同步到本机。
    private func synced(_ sync: InboxSyncService) async throws -> UUID {
        let id = UUID()
        await server.seed(id, text: "要删的", extra: ["processing_policy": "storage_only_v1"])
        _ = try await sync.syncNow()
        return id
    }

    private func captured(_ store: SQLiteInboxStore) async throws -> UUID {
        let id = UUID()
        _ = try await store.apply(.capture(id: id, draft: InboxDraft(text: "要删的")))
        clock.advance(30)  // 收下的撤销期过去
        return id
    }

    private func space() -> UserDefaults {
        let suite = "deleted-drafts-" + UUID().uuidString
        suites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    private func keys(_ id: UUID) -> [String] {
        let id = id.uuidString
        return ["edit.draft.\(id)", "manual.draft.\(id)", "manual.draft.\(id).partial", "read.position.\(id)",
                "curate.\(id)", "curate.\(id).\(message.uuidString)"]
    }

    private func write(_ defaults: UserDefaults, _ id: UUID) {
        for key in keys(id) + keys(other) + ["curate.q.\(question.uuidString)"] { defaults.set("写了一半", forKey: key) }
    }

    private func left(_ id: UUID, in defaults: UserDefaults) -> [String] {
        keys(id).filter { defaults.object(forKey: $0) != nil }
    }

    private func assertKept(_ id: UUID, _ defaults: UserDefaults, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(left(id, in: defaults), keys(id), file: file, line: line)
    }

    private func assertCleared(_ id: UUID, _ defaults: UserDefaults, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(left(id, in: defaults), [], file: file, line: line)
        // 别的记录的和按问题存的不受影响。
        XCTAssertEqual(left(other, in: defaults), keys(other), file: file, line: line)
        XCTAssertNotNil(defaults.object(forKey: "curate.q.\(question.uuidString)"), file: file, line: line)
    }

    /// 打开界面：读一遍库，再清一遍。
    @discardableResult
    private func launch(_ store: SQLiteInboxStore, _ defaults: UserDefaults) async -> HomeModel {
        let model = HomeModel(store: store, local: defaults)
        await model.load()
        await model.sweepDeletedDrafts()
        return model
    }

    // MARK: 本机删除

    func testStaysThroughTheUndoWindowThenClearsWhenTheLibraryIsReadAgain() async throws {
        let store = try open()
        let defaults = space()
        let id = try await captured(store)
        write(defaults, id)
        let model = await launch(store, defaults)
        let deleted = await model.delete(id, removeExternalCopies: false)
        XCTAssertTrue(deleted)
        await model.sweepDeletedDrafts()
        await launch(store, defaults)  // 撤销期内被结束又打开
        assertKept(id, defaults)

        clock.advance(30)
        let reopened = HomeModel(store: store, local: defaults)
        await reopened.load()  // 不手动清：拿到快照自己会清
        for _ in 0..<100 where !left(id, in: defaults).isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        assertCleared(id, defaults)
        for _ in 0..<100 {
            if try await store.clearableDeletions().isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let waiting = try await store.clearableDeletions()
        XCTAssertEqual(waiting, [])
    }

    func testUndoKeepsTheDrafts() async throws {
        let store = try open()
        let defaults = space()
        let id = try await captured(store)
        write(defaults, id)
        let model = await launch(store, defaults)
        _ = await model.delete(id, removeExternalCopies: false)
        let toast = try XCTUnwrap(model.toast)
        let undone = await model.undo(toast)
        XCTAssertTrue(undone)
        clock.advance(30)
        await launch(store, defaults)
        assertKept(id, defaults)
    }

    func testAnUnsentDeletionKeepsTheDraftsUntilTheServerAcceptsIt() async throws {
        let (store, sync) = try await paired()
        let defaults = space()
        let id = try await synced(sync)
        write(defaults, id)
        let model = await launch(store, defaults)
        await server.setOffline(true)
        _ = await model.delete(id, removeExternalCopies: false)
        clock.advance(30)
        await launch(store, defaults)
        assertKept(id, defaults)

        await server.setOffline(false)
        _ = try await sync.syncNow()
        await launch(store, defaults)
        assertCleared(id, defaults)
    }

    func testARefusedDeletionThatTheUserGivesUpKeepsTheDrafts() async throws {
        let (store, sync) = try await paired()
        let defaults = space()
        let id = try await synced(sync)
        write(defaults, id)
        let model = await launch(store, defaults)
        _ = await model.delete(id, removeExternalCopies: false)
        clock.advance(30)
        await transport.refuse()
        let conflicted = try await sync.syncNow()
        let conflict = try XCTUnwrap(conflicted.conflicts.first)
        await launch(store, defaults)
        assertKept(id, defaults)

        _ = try await sync.resolve(conflict, choosing: .keepServer)
        let back = try await store.detail(id)
        XCTAssertNotNil(back)
        await launch(store, defaults)
        assertKept(id, defaults)
    }

    // MARK: 别处删除

    func testDeletedElsewhereWithUnsentChangesKeepsTheDraftsUntilTheUserDecides() async throws {
        let (store, sync) = try await paired()
        let defaults = space()
        let id = try await synced(sync)
        write(defaults, id)
        let snapshot = try await store.load()
        let item = try XCTUnwrap(snapshot.items.first { $0.id == id })
        await server.setOffline(true)
        _ = try await store.apply(.edit(item: item, text: "还没传上去的改动"), undoWindow: 4)
        clock.advance(30)
        await server.delete(id)
        await server.setOffline(false)
        let conflicted = try await sync.syncNow()
        let conflict = try XCTUnwrap(conflicted.conflicts.first)
        XCTAssertTrue(conflict.serverDeleted)
        let gone = try await store.detail(id)
        XCTAssertNil(gone)
        await launch(store, defaults)
        assertKept(id, defaults)

        _ = try await sync.resolve(conflict, choosing: .keepServer)
        await launch(store, defaults)
        assertCleared(id, defaults)
    }

    func testDeletedElsewhereWhileTheAppWasClosedIsClearedAtTheNextLaunch() async throws {
        let (store, sync) = try await paired()
        let defaults = space()
        let id = try await synced(sync)
        write(defaults, id)
        await server.delete(id)
        _ = try await sync.syncNow()  // 没有界面
        assertKept(id, defaults)
        await launch(store, defaults)
        assertCleared(id, defaults)
    }

    func testARecordThatCameBackVoidsTheMark() async throws {
        let (store, sync) = try await paired()
        let defaults = space()
        let id = try await synced(sync)
        write(defaults, id)
        await server.delete(id)
        _ = try await sync.syncNow()
        await server.seed(id, text: "又回来了", extra: ["processing_policy": "storage_only_v1"])
        _ = try await sync.syncNow()
        await launch(store, defaults)
        assertKept(id, defaults)
        let marks = try await store.clearableDeletions()
        XCTAssertEqual(marks, [])
    }

    func testMergedRecordsAreNotDeletions() async throws {
        let (store, sync) = try await paired()
        let defaults = space()
        let id = try await synced(sync)
        write(defaults, id)
        await server.merge(id, into: UUID())
        _ = try await sync.syncNow()
        await launch(store, defaults)
        assertKept(id, defaults)
    }

    // MARK: 保留本机版本

    /// 本机改了还没传，别处删掉了；两个输入框里还有没提交的字。返回新建那一条的编号，这时还没打开界面。
    private func keptLocal(_ defaults: UserDefaults) async throws -> (SQLiteInboxStore, old: UUID, new: UUID) {
        let (store, sync) = try await paired()
        let id = try await synced(sync)
        write(defaults, id)
        let snapshot = try await store.load()
        let item = try XCTUnwrap(snapshot.items.first { $0.id == id })
        await server.setOffline(true)
        _ = try await store.apply(.edit(item: item, text: "还没传上去的改动"), undoWindow: 4)
        clock.advance(30)
        let edited = try await store.load()
        var draft = EditDraft()
        draft.set(.body, "又接着写了半句", of: try XCTUnwrap(edited.items.first { $0.id == id }))
        draft.store(id, in: defaults)
        await server.delete(id)
        await server.setOffline(false)
        let conflicted = try await sync.syncNow()
        await launch(store, defaults)
        assertKept(id, defaults)

        _ = try await sync.resolve(try XCTUnwrap(conflicted.conflicts.first), choosing: .keepLocal)
        let after = try await store.load()
        let copy = try XCTUnwrap(after.items.first { $0.text == "还没传上去的改动" })
        XCTAssertNotEqual(copy.id, id)
        return (store, id, copy.id)
    }

    func testKeepingTheLocalVersionCarriesUnfinishedWordsToTheNewRecord() async throws {
        let defaults = space()
        let (store, old, new) = try await keptLocal(defaults)
        let model = await launch(store, defaults)
        assertCleared(old, defaults)
        XCTAssertEqual(defaults.string(forKey: "manual.draft.\(new.uuidString)"), "写了一半")
        XCTAssertEqual(defaults.string(forKey: "manual.draft.\(new.uuidString).partial"), "写了一半")
        XCTAssertEqual(defaults.string(forKey: "read.position.\(new.uuidString)"), "写了一半")
        XCTAssertNil(defaults.object(forKey: "curate.\(new.uuidString)"))

        let item = try XCTUnwrap(model.item(new))
        let draft = EditDraft.load(new, from: defaults)
        XCTAssertEqual(draft.value(.body, of: item), "又接着写了半句")
        XCTAssertEqual(draft.conflicts(with: item), [])
        let saved = await model.save(new, try draft.changes(to: item))
        XCTAssertTrue(saved)
        let detail = try await store.detail(new)
        XCTAssertEqual(detail?.item.text, "又接着写了半句")
    }

    func testKilledWhileCarryingTheNextRunEndsTheSame() async throws {
        let defaults = space()
        let (store, old, new) = try await keptLocal(defaults)
        // 只搬了一样就被结束；新记录上后来又有了自己的补正文。
        defaults.set(defaults.object(forKey: "edit.draft.\(old.uuidString)"), forKey: "edit.draft.\(new.uuidString)")
        defaults.set("新记录上写的", forKey: "manual.draft.\(new.uuidString)")
        let model = await launch(store, defaults)
        await launch(store, defaults)
        assertCleared(old, defaults)
        XCTAssertEqual(defaults.string(forKey: "manual.draft.\(new.uuidString)"), "新记录上写的")
        XCTAssertEqual(defaults.string(forKey: "read.position.\(new.uuidString)"), "写了一半")
        let item = try XCTUnwrap(model.item(new))
        XCTAssertEqual(EditDraft.load(new, from: defaults).value(.body, of: item), "又接着写了半句")
    }

    // MARK: 账号空间

    func testMovingIntoAnAccountCarriesTheDraftsAndClearsNothing() async throws {
        let source = try open("default.sqlite"), target = try open("account.sqlite")
        let defaults = space()
        let id = try await captured(source)
        write(defaults, id)

        let prefix = "deleted-drafts-account-" + UUID().uuidString + "."
        let account = AccountSpaceID.account(UUID())
        suites.append(prefix + account.key)
        let found = try await source.movingRecord(id)
        let record = try XCTUnwrap(found)
        try await target.adoptMoved(record, from: source.mediaFiles)
        SpaceDrafts(standard: defaults, suitePrefix: prefix).move(record: id, attachments: [], from: .standard, to: account)
        try await source.forgetMoved(id, media: record.media)

        let moved = try XCTUnwrap(UserDefaults(suiteName: prefix + account.key))
        await launch(source, defaults)
        await launch(target, moved)
        assertKept(id, moved)
        XCTAssertEqual(left(id, in: defaults), [])
        XCTAssertEqual(left(other, in: defaults), keys(other))
    }

    func testEachSpaceClearsOnlyItsOwn() async throws {
        let mine = try open("mine.sqlite"), theirs = try open("theirs.sqlite")
        let first = space(), second = space()
        let id = try await captured(mine)
        write(first, id)
        write(second, id)
        let model = await launch(mine, first)
        _ = await model.delete(id, removeExternalCopies: false)
        clock.advance(30)
        await launch(mine, first)
        await launch(theirs, second)
        assertCleared(id, first)
        assertKept(id, second)
    }

    // MARK: 中断和读不了

    func testKilledHalfwayTheNextRunEndsTheSame() async throws {
        let store = try open()
        let defaults = space()
        let id = try await captured(store)
        write(defaults, id)
        let item = try await store.load().items.first { $0.id == id }
        _ = try await store.delete(try XCTUnwrap(item), removeExternalCopies: false, undoWindow: 4)
        clock.advance(30)
        _ = try await store.load()
        let due = try await store.clearableDeletions()
        XCTAssertEqual(due, [DeletedRecord(id: id)])
        DeletedDrafts.clear(id, in: defaults)  // 记号还没销就被结束
        await launch(store, defaults)
        assertCleared(id, defaults)
        for _ in 0..<100 {
            if try await store.clearableDeletions().isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let after = try await store.clearableDeletions()
        XCTAssertEqual(after, [])
    }

    func testNothingIsClearedWhileTheLibraryCannotBeRead() async throws {
        let store = try open()
        let defaults = space()
        let id = try await captured(store)
        write(defaults, id)
        let model = await launch(store, defaults)
        _ = await model.delete(id, removeExternalCopies: false)
        clock.advance(30)
        await store.close()
        await model.sweepDeletedDrafts()
        assertKept(id, defaults)

        await launch(try open(), defaults)
        assertCleared(id, defaults)
    }
}
#endif
