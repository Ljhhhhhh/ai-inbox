import XCTest
@testable import Fubiao

/// The synthetic server, with the change feed scripted page by page.
private actor ScriptedFeed: SyncTransport {
    enum Step {
        case page([[String: Any]], next: String, more: Bool), lost, expired
    }
    let base: UploadServer
    private var steps: [Step] = []
    private(set) var cursors: [String] = []

    init(_ base: UploadServer) { self.base = base }
    func script(_ values: [Step]) {
        steps = values
        cursors = []
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        guard request.url!.path.hasSuffix("/sync/changes") else { return try await base.send(request) }
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
        cursors.append(query.first { $0.name == "cursor" }!.value ?? "")
        guard !steps.isEmpty else { return try await base.send(request) }
        switch steps.removeFirst() {
        case .lost: throw URLError(.networkConnectionLost)
        case .expired: return (Data(#"{"error":{"code":"cursor_expired"}}"#.utf8), 410)
        case let .page(changes, next, more):
            let body: [String: Any] = ["changes": changes, "next_cursor": next, "has_more": more]
            return (try JSONSerialization.data(withJSONObject: body), 200)
        }
    }
}

/// T05 and T06: what goes wrong between devices and on the way.
final class SyncFaultTests: XCTestCase {
    private var root: URL!
    private let clock = UploadClock()
    private let server = UploadServer()
    private let credentials = UploadCredentials()
    private lazy var feed = ScriptedFeed(server)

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
        return (store, InboxSyncService(store: store, credential: credentials, transport: feed))
    }

    private func paired() async throws -> (SQLiteInboxStore, InboxSyncService) {
        let (store, sync) = try open()
        let preview = try await sync.previewPairing(address: "https://isolated.invalid", code: "ABCD-1234")
        _ = try await sync.confirmPairing(preview, deviceName: "测试", enableReminders: true)
        _ = try await sync.setAuthorization(.allowStorageOnly)
        return (store, sync)
    }

    private func items(_ store: SQLiteInboxStore) async throws -> [InboxItem] { try await store.load().items }

    private func capture(_ store: SQLiteInboxStore, _ draft: InboxDraft) async throws -> UUID {
        let id = UUID()
        _ = try await store.apply(.capture(id: id, draft: draft))
        clock.advance(10)
        return id
    }

    private func edit(_ store: SQLiteInboxStore, _ id: UUID, _ text: String) async throws {
        let item = try await items(store).first { $0.id == id }
        _ = try await store.apply(.edit(item: try XCTUnwrap(item), text: text))
        clock.advance(10)
    }

    private func upsert(_ id: UUID, _ text: String) -> [String: Any] {
        ["entity_type": "item", "entity_id": id.uuidString, "op": "upsert",
         "data": ["id": id.uuidString, "version": 1, "type": "note", "body_text": text,
                  "captured_at": "2026-12-20T02:00:00Z", "processing_policy": "storage_only_v1"]]
    }

    private func settled(_ status: SyncStatus, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(status.pending.isEmpty && status.conflicts.isEmpty, "\(status.pending) \(status.conflicts)",
                      file: file, line: line)
    }

    // MARK: - T05

    func testAnEditWhoseReplyIsLostIsSentAgainUnchangedAndAppliedOnce() async throws {
        let (store, sync) = try await paired()
        await server.setOffline(true)
        let id = try await capture(store, .init(text: "离线记的"))
        try await edit(store, id, "离线改过")
        await server.setOffline(false)
        await server.loseNextEditReply()
        let broken = try await sync.syncNow()
        XCTAssertEqual(broken.block, .offline)
        let (reopened, next) = try open()
        clock.advance(60)
        settled(try await next.syncNow())
        let attempts = await server.patchAttempts
        XCTAssertEqual(attempts.count, 2)
        XCTAssertEqual(attempts.first, attempts.last)
        let remote = await server.item(id)
        XCTAssertEqual(remote?["version"] as? Int, 2)
        XCTAssertEqual(remote?["body_text"] as? String, "离线改过")
        let kept = try await items(reopened)
        XCTAssertEqual(kept.map(\.id), [id])
        XCTAssertEqual(kept.map(\.text), ["离线改过"])
    }

    func testALinkAlreadyInTheLibraryBecomesThatRecordAndTheOldIdStillOpens() async throws {
        let (store, sync) = try await paired()
        let existing = UUID()
        await server.seed(existing, text: "https://example.com/same", extra: ["processing_policy": "storage_only_v1"])
        await server.setOffline(true)
        let mine = try await capture(store, .init(text: "https://example.com/same"))
        await server.setOffline(false)
        settled(try await sync.syncNow())
        let kept = try await items(store)
        XCTAssertEqual(kept.map(\.id), [existing])
        let detail = try await store.detail(mine)
        XCTAssertEqual(detail?.item.id, existing)
        XCTAssertEqual(detail?.originalText, nil)  // this server sends no raw_text
    }

    func testAnUploadOffsetTheServerDisagreesWithIsAskedForAndResumed() async throws {
        let (store, sync) = try await paired()
        let media = InboxMediaService(store: store, engine: UnavailableRecordingEngine())
        let source = root.appendingPathComponent("原件.txt")
        try Data("0123456789".utf8).write(to: source)
        let value = try await media.importFile(source, id: UUID(), kind: .file, filename: "原件.txt", mimeType: nil)
        _ = try await capture(store, .init(attachments: [value]))
        let server = server
        // An earlier attempt's second chunk lands after the first one is acknowledged.
        await server.onNextChunk { await server.land(value.id, Data("4567".utf8)) }
        settled(try await sync.syncNow())
        let chunks = await server.chunks
        XCTAssertEqual(chunks.map(\.1), [0, 8])
        let files = await server.files
        XCTAssertEqual(files[value.id.uuidString.lowercased()], Data("0123456789".utf8))
    }

    func testAPullCutOffBetweenPagesResumesWhereItStopped() async throws {
        let (store, sync) = try await paired()
        let first = UUID(), second = UUID()
        await feed.script([.page([upsert(first, "第一页")], next: "p1", more: true), .lost])
        let broken = try await sync.syncNow()
        XCTAssertEqual(broken.block, .offline)
        var kept = try await items(store)
        XCTAssertEqual(kept.map(\.id), [first])

        let (reopened, next) = try open()
        await feed.script([.page([upsert(second, "第二页")], next: "p2", more: false)])
        settled(try await next.syncNow())
        let asked = await feed.cursors
        XCTAssertEqual(asked, ["p1"], "the cursor neither restarts nor skips")
        kept = try await items(reopened)
        XCTAssertEqual(Set(kept.map(\.id)), [first, second])
    }

    func testAnExpiredCursorRebuildsWithoutLosingUnsentWorkEvenIfCutOff() async throws {
        let (store, sync) = try await paired()
        let kept = UUID(), later = UUID(), gone = UUID()
        await feed.script([.page([upsert(kept, "还在"), upsert(later, "第二页才到"), upsert(gone, "服务器上已没有")],
                                 next: "p1", more: false)])
        _ = try await sync.syncNow()
        // Still inside their undo time, so both stay queued while the library is rebuilt.
        let unsent = UUID()
        _ = try await store.apply(.capture(id: unsent, draft: .init(text: "还没发出去")))
        let second = try await items(store).first { $0.id == later }
        _ = try await store.apply(.edit(item: try XCTUnwrap(second), text: "第二页那条，本机改过"))

        // The rebuild stops after its first page: nothing may be judged missing yet.
        await feed.script([.expired, .page([upsert(kept, "还在")], next: "r1", more: true), .lost])
        _ = try await sync.syncNow()
        var texts = Set(try await items(store).map(\.text))
        XCTAssertEqual(texts, ["还在", "第二页那条，本机改过", "服务器上已没有", "还没发出去"])

        let early = await server.item(unsent)
        XCTAssertNil(early, "still only on this device")
        await feed.script([.page([upsert(later, "第二页才到")], next: "r2", more: false)])
        let resumed = try await sync.syncNow()
        XCTAssertEqual(resumed.pending.count, 2)
        let asked = await feed.cursors
        XCTAssertEqual(asked.first, "r1", "the rebuild continues from its own cursor")
        texts = Set(try await items(store).map(\.text))
        XCTAssertEqual(texts, ["还在", "第二页那条，本机改过", "还没发出去"])

        // The edited record was made elsewhere; give the synthetic server its copy before the edit is sent.
        await server.seed(later, text: "第二页才到", extra: ["processing_policy": "storage_only_v1"])
        clock.advance(10)
        settled(try await sync.syncNow())
        let sent = await server.item(unsent)
        XCTAssertEqual(sent?["body_text"] as? String, "还没发出去")
        let edited = await server.item(later)
        XCTAssertEqual(edited?["body_text"] as? String, "第二页那条，本机改过")
    }

    // MARK: - T06

    func testChangesToDifferentFieldsOnTwoDevicesBothSurvive() async throws {
        let (store, sync) = try await paired()
        let id = try await capture(store, .init(text: "原文"))
        settled(try await sync.syncNow())
        await server.setOffline(true)
        try await edit(store, id, "本机改正文")
        await server.change(id, ["title": "另一端改标题", "note": "另一端写备注"])
        await server.setOffline(false)
        settled(try await sync.syncNow())
        let kept = try await items(store)
        let local = try XCTUnwrap(kept.first)
        XCTAssertEqual(local.text, "本机改正文")
        XCTAssertEqual(local.title, "另一端改标题")
        XCTAssertEqual(local.shareNote, "另一端写备注")
        let sent = await server.patches
        XCTAssertEqual(sent.first?["base_version"] as? Int, 1, "the server decides whether the fields collide")
        XCTAssertNil(sent.first?["title"])
    }

    func testARecordDeletedHereStaysDeletedWhileAnotherDeviceEditsIt() async throws {
        let (store, sync) = try await paired()
        let id = try await capture(store, .init(text: "要删的"))
        settled(try await sync.syncNow())
        let mine = try await items(store)
        _ = try await store.delete(try XCTUnwrap(mine.first), removeExternalCopies: false, undoWindow: 4)
        await server.change(id, ["body_text": "另一端此时改了"])
        _ = try await sync.syncNow()   // inside the undo time: the change arrives, the deletion waits
        var kept = try await items(store)
        XCTAssertTrue(kept.isEmpty)
        clock.advance(30)
        settled(try await sync.syncNow())
        kept = try await items(store)
        XCTAssertTrue(kept.isEmpty)
        let removed = await server.removals
        XCTAssertEqual(removed.count, 1)
    }
}
