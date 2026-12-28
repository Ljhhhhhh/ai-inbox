import XCTest
@testable import Fubiao

final class ConsentSyncTests: XCTestCase {
    private var root: URL!
    private let clock = UploadClock()
    private let server = UploadServer()
    private let credentials = UploadCredentials()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func paired() async throws -> (SQLiteInboxStore, InboxSyncService, InboxMediaService) {
        let clock = clock
        let store = try SQLiteInboxStore(file: root.appendingPathComponent("inbox.sqlite"), reminders: UploadReminders(),
                                         notificationPrefix: "isolated.", now: { clock.read() })
        addTeardownBlock { await store.close() }
        let sync = InboxSyncService(store: store, credential: credentials, transport: server)
        await server.offer("scope-a")
        let preview = try await sync.previewPairing(address: "https://isolated.invalid", code: "ABCD-1234")
        _ = try await sync.confirmPairing(preview, deviceName: "测试", enableReminders: true)
        _ = try await sync.setAuthorization(.allowStorageOnly)
        return (store, sync, InboxMediaService(store: store, engine: UnavailableRecordingEngine()))
    }

    private func allow(_ sync: InboxSyncService) async throws {
        let offered = try await sync.syncNow().processingOffer
        let offer = try XCTUnwrap(offered)
        let status = try await sync.allowProcessing(offer)
        XCTAssertTrue(status.processingAllowed)
    }

    private func capture(_ store: SQLiteInboxStore, _ draft: InboxDraft) async throws -> UUID {
        let id = UUID()
        _ = try await store.apply(.capture(id: id, draft: draft))
        clock.advance(10)
        return id
    }

    private func attach(_ media: InboxMediaService, _ text: String) async throws -> InboxAttachment {
        let file = root.appendingPathComponent(UUID().uuidString + ".txt")
        try Data(text.utf8).write(to: file)
        return try await media.importFile(file, id: UUID(), kind: .file, filename: "附件.txt", mimeType: nil)
    }

    private func item(_ store: SQLiteInboxStore, _ id: UUID) async throws -> InboxItem {
        let items = try await store.load().items
        return try XCTUnwrap(items.first { $0.id == id })
    }

    private func edit(_ store: SQLiteInboxStore, _ id: UUID, _ text: String) async throws {
        let current = try await item(store, id)
        _ = try await store.apply(.edit(item: current, text: text))
        clock.advance(30)
    }

    private func rejection(_ status: SyncStatus) -> String {
        guard case let .rejected(reason) = status.pending.first?.state else { return "" }
        return reason
    }

    func testSameLinkWithAnImageKeepsItsFiles() async throws {
        let (store, sync, media) = try await paired()
        _ = try await capture(store, .init(text: "https://example.test/a"))
        _ = try await sync.syncNow()
        let image = try await attach(media, "图片内容")
        _ = try await capture(store, .init(text: "https://example.test/a", attachments: [image]))
        let status = try await sync.syncNow()
        XCTAssertTrue(status.pending.isEmpty)
        let captures = await server.captures
        XCTAssertEqual(captures.last?["allow_duplicate"] as? Bool, true)
        let files = await server.files
        XCTAssertEqual(files[image.id.uuidString.lowercased()], Data("图片内容".utf8))
    }

    /// 本机猜的类型一旦上传，服务端会当成手选，录音就永远认不成待办。
    func testUploadsATypeOnlyWhenTheUserChoseIt() async throws {
        let (store, sync, media) = try await paired()
        let audio = try await attach(media, "录音")
        _ = try await capture(store, .init(attachments: [audio]))
        _ = try await capture(store, .init(text: "手选的笔记", selectedKind: .note))
        _ = try await sync.syncNow()
        let captures = await server.captures
        XCTAssertNil(captures.first { $0["text"] as? String == "" }?["type"])
        XCTAssertEqual(captures.first { $0["text"] as? String == "手选的笔记" }?["type"] as? String, "note")
        XCTAssertEqual(captures.count, 2)
    }

    func testConsentCoversOnlyRecordsCapturedAfterIt() async throws {
        let (store, sync, _) = try await paired()
        let before = try await capture(store, .init(text: "同意之前", reflection: .requestReflection))
        try await allow(sync)
        let after = try await capture(store, .init(text: "同意之后", reflection: .requestReflection))
        let status = try await sync.syncNow()
        XCTAssertTrue(status.pending.isEmpty)
        XCTAssertEqual(status.processingOffer?.providers.map(\.dataSent), ["这条记录的正文"])

        let captures = await server.captures
        let old = try XCTUnwrap(captures.first { $0["text"] as? String == "同意之前" })
        XCTAssertEqual(old["processing_policy"] as? String, "storage_only_v1")
        XCTAssertNil(old["processing_scope"])
        XCTAssertEqual(old["capture_mode"] as? String, "save_only")
        let new = try XCTUnwrap(captures.first { $0["text"] as? String == "同意之后" })
        XCTAssertNil(new["processing_policy"])
        XCTAssertEqual(new["processing_scope"] as? String, "scope-a")
        XCTAssertEqual(new["capture_mode"] as? String, "think")
        let headers = await server.policies.filter { $0.0 == "POST /v1/items" }
        XCTAssertEqual(headers.map(\.1), ["storage_only_v1", nil])
        XCTAssertEqual(headers.map(\.2), [nil, "scope-a"])
        let first = try await item(store, before), second = try await item(store, after)
        XCTAssertEqual(first.processing, .storageOnly)
        XCTAssertEqual(second.processing, .allowed)
    }

    func testChangedProcessingStopsUploadsUntilConfirmedAgain() async throws {
        let (store, sync, _) = try await paired()
        try await allow(sync)
        let offered = try await sync.status().processingOffer
        let old = try XCTUnwrap(offered)
        await server.offer("scope-b")
        _ = try await capture(store, .init(text: "变化之后"))
        var status = try await sync.syncNow()
        var captures = await server.captures
        XCTAssertTrue(captures.isEmpty)
        XCTAssertTrue(status.processingChanged)
        XCTAssertFalse(status.processingAllowed)
        XCTAssertEqual(status.authorization, .awaitingDecision)
        XCTAssertEqual(status.processingOffer?.scope, "scope-b")
        do {
            _ = try await sync.allowProcessing(old)
            XCTFail("outdated offer")
        } catch { XCTAssertEqual(error as? ProcessingConsentError, .changed) }

        let current = try XCTUnwrap(status.processingOffer)
        _ = try await sync.allowProcessing(current)
        status = try await sync.syncNow()
        XCTAssertFalse(status.processingChanged)
        captures = await server.captures
        // It keeps the range it was captured under; the server holds its jobs until asked.
        XCTAssertEqual(captures.map { $0["processing_scope"] as? String }, ["scope-a"])
    }

    func testStorageOnlyKeepsEditsToOtherDevicesRecordsLocal() async throws {
        let (store, sync, _) = try await paired()
        let id = UUID()
        await server.seed(id, text: "电脑上记的")
        _ = try await sync.syncNow()
        try await edit(store, id, "手机改过")
        var status = try await sync.syncNow()
        XCTAssertTrue(rejection(status).contains("只存着"))
        var writes = await server.writes
        XCTAssertFalse(writes.contains { $0.hasPrefix("PATCH /v1/items") })

        try await allow(sync)
        status = try await sync.syncNow()
        XCTAssertTrue(status.pending.isEmpty)
        let header = await server.policies.last { $0.0.hasPrefix("PATCH /v1/items") }
        XCTAssertNil(header?.1)
        XCTAssertEqual(header?.2, "scope-a")
        writes = await server.writes
        XCTAssertEqual(writes.filter { $0.hasPrefix("PATCH /v1/items") }.count, 1)
        let saved = await server.item(id)
        XCTAssertEqual(saved?["body_text"] as? String, "手机改过")
    }

    func testWithdrawingBeforeTheRecordArrivesSendsItStoredOnly() async throws {
        let (store, sync, _) = try await paired()
        try await allow(sync)
        let id = try await capture(store, .init(text: "没发到"))
        await server.loseNextRequest()
        _ = try await sync.syncNow()
        _ = try await sync.setAuthorization(.allowStorageOnly)
        let status = try await sync.syncNow()
        XCTAssertTrue(status.pending.isEmpty)
        let captures = await server.captures
        XCTAssertEqual(captures.map { $0["processing_policy"] as? String }, ["storage_only_v1"])
        let saved = try await item(store, id)
        XCTAssertEqual(saved.processing, .storageOnly)
    }

    func testWithdrawingAfterTheRecordArrivedDoesNotSendItAgain() async throws {
        let (store, sync, _) = try await paired()
        try await allow(sync)
        _ = try await capture(store, .init(text: "到了但没收到回应"))
        await server.loseNextReply()
        _ = try await sync.syncNow()
        _ = try await sync.setAuthorization(.allowStorageOnly)
        let status = try await sync.syncNow()
        XCTAssertTrue(status.pending.isEmpty)
        let captures = await server.captures
        XCTAssertEqual(captures.count, 1)
    }

    func testWithdrawingStopsAttachmentBytesOfAProcessedRecord() async throws {
        let (store, sync, media) = try await paired()
        try await allow(sync)
        let value = try await attach(media, "0123456789")
        _ = try await capture(store, .init(text: "带附件", attachments: [value]))
        await server.onNextChunk { _ = try? await sync.setAuthorization(.allowStorageOnly) }
        var status = try await sync.syncNow()
        var chunks = await server.chunks
        XCTAssertEqual(chunks.count, 1)
        XCTAssertTrue(rejection(status).contains("处理授权已停用"))
        status = try await sync.syncNow()
        chunks = await server.chunks
        XCTAssertEqual(chunks.count, 1)
        XCTAssertEqual(status.pending.count, 1)

        try await allow(sync)
        status = try await sync.syncNow()
        XCTAssertTrue(status.pending.isEmpty)
        let files = await server.files
        XCTAssertEqual(files[value.id.uuidString.lowercased()], Data("0123456789".utf8))
    }

    func testStoredRecordIsProcessedOnlyWhenAskedFor() async throws {
        let (store, sync, _) = try await paired()
        let sent = try await capture(store, .init(text: "已经存着"))
        _ = try await sync.syncNow()
        let waiting = try await capture(store, .init(text: "还没发"))
        do {
            _ = try await sync.allowProcessing(itemID: sent)
            XCTFail("needs consent first")
        } catch { XCTAssertEqual(error as? ProcessingConsentError, .required) }
        _ = try await sync.setAuthorization(.allowStorageOnly)
        let offered = try await sync.status().processingOffer
        _ = try await sync.allowProcessing(try XCTUnwrap(offered))
        var writes = await server.writes
        XCTAssertFalse(writes.contains { $0.hasSuffix("/processing-consent") })

        _ = try await sync.allowProcessing(itemID: sent)
        _ = try await sync.allowProcessing(itemID: waiting)
        _ = try await sync.syncNow()
        writes = await server.writes
        XCTAssertEqual(writes.filter { $0.hasSuffix("/processing-consent") }.count, 1)
        let first = try await item(store, sent), second = try await item(store, waiting)
        XCTAssertEqual([first.processing, second.processing], [.allowed, .allowed])
    }

    func testTranscriptAndHeldStateComeFromTheServer() async throws {
        let (store, sync, _) = try await paired()
        let done = UUID(), held = UUID()
        await server.seed(done, text: "", extra: ["transcription": ["state": "succeeded", "text": "转写出来的话"]])
        await server.seed(held, text: "", extra: [
            "processing_scope": "scope-old",
            "transcription": ["state": "failed", "error": ["code": "processing_scope_changed", "message": "确认后继续"]],
        ])
        _ = try await sync.syncNow()
        let first = try await item(store, done), second = try await item(store, held)
        XCTAssertEqual(first.transcript, InboxTranscript(state: .succeeded, text: "转写出来的话", message: nil))
        XCTAssertEqual(second.processing, .needsConfirmation)
        XCTAssertEqual(second.transcript?.message, "确认后继续")
    }
}
