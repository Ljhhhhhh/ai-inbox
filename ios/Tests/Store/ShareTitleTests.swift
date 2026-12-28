import XCTest
@testable import Fubiao

final class ShareTitleTests: XCTestCase {
    private var root: URL!
    private let clock = UploadClock()
    private let server = UploadServer()
    private let credentials = UploadCredentials()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func open() throws -> (SQLiteInboxStore, InboxSyncService) {
        let clock = clock
        let store = try SQLiteInboxStore(file: root.appendingPathComponent("inbox.sqlite"), reminders: UploadReminders(),
                                         notificationPrefix: "isolated.", now: { clock.read() })
        addTeardownBlock { await store.close() }
        return (store, InboxSyncService(store: store, credential: credentials, transport: server))
    }

    private func pair(_ sync: InboxSyncService) async throws {
        let preview = try await sync.previewPairing(address: "https://isolated.invalid", code: "ABCD-1234")
        _ = try await sync.confirmPairing(preview, deviceName: "测试", enableReminders: true)
        _ = try await sync.setAuthorization(.allowStorageOnly)
    }

    private func title(_ store: SQLiteInboxStore, _ id: UUID) async throws -> String? {
        try await store.load().items.first { $0.id == id }?.title
    }

    func testRecordsAndDraftsWrittenBeforeTitlesStillOpen() async throws {
        let id = UUID()
        do {
            let (store, _) = try open()
            _ = try await store.apply(.capture(id: id, draft: .init(text: "升级前记的")))
            try await store.saveDraft(.init(text: "升级前的草稿"))
        }
        do {
            let database = try SQLite(file: root.appendingPathComponent("inbox.sqlite"))
            try database.exec("DROP TABLE cache")
            try database.exec("PRAGMA user_version=3")
        }
        let (store, _) = try open()
        let snapshot = try await store.load()
        XCTAssertEqual(snapshot.items.map(\.id), [id])
        XCTAssertNil(snapshot.items.first?.title)
        XCTAssertEqual(snapshot.draft.text, "升级前的草稿")
        XCTAssertNil(snapshot.draft.title)
        let old = try JSONDecoder().decode(InboxDraft.self, from: Data(#"{"text":"旧"}"#.utf8))
        XCTAssertNil(old.title)
    }

    func testSharedTitleShowsOfflineAndIsUploadedWithTheSameBodyOnRetry() async throws {
        let (store, sync) = try open()
        try await pair(sync)
        let id = UUID()
        try await store.acceptShare(id: id, draft: .init(text: "https://example.com/a", title: "  网页标题  "),
                                    capturedAt: clock.read())
        let shown = try await title(store, id)
        XCTAssertEqual(shown, "网页标题")
        await server.loseNextReply()
        _ = try await sync.syncNow()
        let (reopened, next) = try open()
        clock.advance(60)
        let status = try await next.syncNow()
        XCTAssertTrue(status.pending.isEmpty, "\(status.pending)")
        let captures = await server.captures
        XCTAssertEqual(captures.map { $0["title"] as? String }, ["网页标题"], "the retry is answered from the same operation")
        let bodies = await server.captureBodies
        XCTAssertEqual(bodies.count, 2)
        XCTAssertEqual(Set(bodies).count, 1)
        let kept = try await title(reopened, id)
        XCTAssertEqual(kept, "网页标题")
    }

    func testTheServersTitleWinsAndAnEmptyOneErasesNothing() async throws {
        let (store, sync) = try open()
        try await pair(sync)
        let id = UUID()
        try await store.acceptShare(id: id, draft: .init(text: "正文", title: String(repeating: "长", count: 600)),
                                    capturedAt: clock.read())
        _ = try await sync.syncNow()
        var shown = try await title(store, id)
        XCTAssertEqual(shown?.count, 500)
        await server.change(id, ["title": ""])
        _ = try await sync.syncNow()
        shown = try await title(store, id)
        XCTAssertEqual(shown?.count, 500)
        await server.change(id, ["title": "服务器的标题"])
        _ = try await sync.syncNow()
        shown = try await title(store, id)
        XCTAssertEqual(shown, "服务器的标题")
    }

    func testUndoingACaptureGivesTheTitleBack() async throws {
        let (store, _) = try open()
        let id = UUID()
        let receipt = try await store.apply(.capture(id: id, draft: .init(text: "正文", title: "带来的标题")))
        let restored = try await store.undo(try XCTUnwrap(receipt.undoID))
        XCTAssertEqual(restored.draft.title, "带来的标题")
    }
}
