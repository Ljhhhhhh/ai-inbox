import CryptoKit
import XCTest
@testable import Fubiao

final class LiveCredentials: SyncCredentials, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?
    var current: String? { lock.withLock { token } }
    func read(server: UUID, device: UUID) throws -> String? { current }
    func save(_ value: String, server: UUID, device: UUID) throws { lock.withLock { token = value } }
    func remove(server: UUID, device: UUID) throws { lock.withLock { token = nil } }
}

private actor LiveReminders: ReminderCenter {
    func access(request: Bool) async throws -> ReminderAccess { .allowed }
    func inventory() -> ReminderInventory { .init(pending: [], delivered: []) }
    func remove(pending: Set<String>, delivered: Set<String>) {}
    func schedule(id: String, at date: Date) {}
}

final class LiveClock: @unchecked Sendable {
    private let lock = NSLock()
    private var offset: TimeInterval = 0
    func read() -> Date { lock.withLock { Date().addingTimeInterval(offset) } }
    func skip(_ seconds: TimeInterval) { lock.withLock { offset += seconds } }
}

/// Real HTTP with one injected disconnect, so a restart has something to resume.
private actor Interrupting: SyncTransport {
    private let real = HTTPSyncTransport()
    private var allowedChunks: Int?
    private(set) var offsets: [String] = []

    func limit(_ count: Int?) { allowedChunks = count }
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        if let offset = request.value(forHTTPHeaderField: "Upload-Offset") {
            if let allowedChunks, offsets.count >= allowedChunks { throw URLError(.networkConnectionLost) }
            offsets.append(offset)
        }
        return try await real.send(request)
    }
}

/// Runs only against an isolated local server:
///   FUBIAO_LIVE_SERVER=http://127.0.0.1:PORT FUBIAO_LIVE_CODE=XXXX-XXXX swift test --filter LiveServerTests
final class LiveServerTests: XCTestCase {
    func testStorageOnlyUploadResumesAgainstRealServer() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["FUBIAO_LIVE_SERVER"], let code = env["FUBIAO_LIVE_CODE"] else {
            throw XCTSkip("needs an isolated local server")
        }
        XCTAssertTrue(address.hasPrefix("http://127.0.0.1:"))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let credentials = LiveCredentials()
        let transport = Interrupting()
        let clock = LiveClock()
        func open() throws -> (SQLiteInboxStore, InboxSyncService, InboxMediaService) {
            let store = try SQLiteInboxStore(file: root.appendingPathComponent("inbox.sqlite"), reminders: LiveReminders(),
                                             notificationPrefix: "live.", now: { clock.read() })
            addTeardownBlock { await store.close() }
            return (store, InboxSyncService(store: store, credential: credentials, transport: transport, allowLoopback: true),
                    InboxMediaService(store: store, engine: UnavailableRecordingEngine()))
        }
        let (store, sync, media) = try open()
        let preview = try await sync.previewPairing(address: address, code: code)
        _ = try await sync.confirmPairing(preview, deviceName: "联调", enableReminders: false)
        _ = try await sync.setAuthorization(.allowStorageOnly)

        let bytes = Data((0..<(9 * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let source = root.appendingPathComponent("合成原件.bin")
        try bytes.write(to: source)
        let attachment = try await media.importFile(source, id: UUID(), kind: .file, filename: nil, mimeType: nil)
        let item = UUID()
        _ = try await store.apply(.capture(id: item, draft: .init(attachments: [attachment])))
        let text = UUID()
        _ = try await store.apply(.capture(id: text, draft: .init(text: "联调文字")))

        clock.skip(30)  // operations wait out the receipt window before they are sent
        await transport.limit(1)
        let broken = try await sync.syncNow()
        XCTAssertEqual(broken.block, .offline)
        XCTAssertEqual(broken.pending.map(\.itemID), [item], "text goes first")

        await transport.limit(nil)
        let (nextStore, resumed, nextMedia) = try open()
        let done = try await resumed.syncNow()
        XCTAssertNil(done.block)
        XCTAssertTrue(done.pending.isEmpty, "\(done.pending)")
        let offsets = await transport.offsets
        XCTAssertEqual(offsets, ["0", String(8 * 1024 * 1024)])

        let token = try XCTUnwrap(credentials.current)
        func get(_ path: String) async throws -> Data {
            var request = URLRequest(url: URL(string: address + "/v1" + path)!)
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            return try await URLSession.shared.data(for: request).0
        }
        let remote = try await get("/attachments/" + attachment.id.uuidString.lowercased() + "/content")
        XCTAssertEqual(SHA256.hash(data: remote), SHA256.hash(data: bytes))
        let data = try await get("/items/" + item.uuidString.lowercased())
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(record["processing_policy"] as? String, "storage_only_v1")
        XCTAssertEqual((record["attachments"] as? [[String: Any]])?.first?["state"] as? String, "ready")
        let url = try await nextMedia.localFile(for: attachment)
        XCTAssertEqual(try Data(contentsOf: url), bytes)

        // Processing consent against the real capabilities, headers and item shapes. No model is configured.
        func post(_ path: String, _ fields: [String: Any], token: String?) async throws -> [String: Any] {
            var request = URLRequest(url: URL(string: address + "/v1" + path)!)
            request.httpMethod = "POST"
            if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
            request.setValue(UUID().uuidString, forHTTPHeaderField: "Idempotency-Key")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: fields)
            let data = try await URLSession.shared.data(for: request).0
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let offered = try await resumed.syncNow().processingOffer
        let offer = try XCTUnwrap(offered)
        XCTAssertEqual(offer.providers.map(\.purpose), ["link_fetch"], "the server must run without models")
        _ = try await resumed.allowProcessing(offer)
        let consented = UUID()
        _ = try await nextStore.apply(.capture(id: consented, draft: .init(text: "联调同意处理")))

        let invite = try await post("/pairing/codes", [:], token: token)["code"]
        let claim = try await post("/pairing/claim", [
            "code": try XCTUnwrap(invite), "device_id": UUID().uuidString, "device_name": "联调电脑",
            "platform": "macos", "timezone": "Asia/Taipei"
        ], token: nil)
        let other = UUID()
        _ = try await post("/items", ["id": other.uuidString, "text": "电脑上记的", "captured_at": "2026-12-26T04:00:00Z",
                                      "timezone": "Asia/Taipei"], token: try XCTUnwrap(claim["token"] as? String))
        clock.skip(30)
        var status = try await resumed.syncNow()
        XCTAssertTrue(status.pending.isEmpty, "\(status.pending)")
        let theirs = try await nextStore.load().items.first { $0.id == other }
        _ = try await nextStore.apply(.edit(item: try XCTUnwrap(theirs), text: "手机改过"))
        clock.skip(30)
        status = try await resumed.syncNow()
        XCTAssertTrue(status.pending.isEmpty, "\(status.pending)")
        _ = try await resumed.allowProcessing(itemID: text)

        let mine = try JSONSerialization.jsonObject(with: await get("/items/" + consented.uuidString.lowercased())) as? [String: Any]
        XCTAssertEqual(mine?["processing_scope"] as? String, offer.scope)
        let edited = try JSONSerialization.jsonObject(with: await get("/items/" + other.uuidString.lowercased())) as? [String: Any]
        XCTAssertEqual(edited?["body_text"] as? String, "手机改过")
        let lifted = try await nextStore.load().items.first { $0.id == text }
        XCTAssertEqual(lifted?.processing, .allowed)

        // An original uploaded by the other device arrives in verified ranges.
        let theirBytes = Data((0..<(5 * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        let theirToken = try XCTUnwrap(claim["token"] as? String)
        let theirFile = UUID(), theirRecord = UUID()
        _ = try await post("/items", [
            "id": theirRecord.uuidString, "text": "", "captured_at": "2026-12-26T05:00:00Z", "timezone": "Asia/Taipei",
            "attachments": [["id": theirFile.uuidString, "kind": "file", "filename": "电脑原件.bin",
                             "mime_type": "application/octet-stream", "byte_size": theirBytes.count,
                             "sha256": SHA256.hash(data: theirBytes).map { String(format: "%02x", $0) }.joined()]]
        ], token: theirToken)
        var upload = URLRequest(url: URL(string: address + "/v1/attachments/" + theirFile.uuidString.lowercased() + "/content")!)
        upload.httpMethod = "PATCH"
        upload.setValue("Bearer " + theirToken, forHTTPHeaderField: "Authorization")
        upload.setValue("0", forHTTPHeaderField: "Upload-Offset")
        upload.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        _ = try await URLSession.shared.upload(for: upload, from: theirBytes)
        _ = try await resumed.syncNow()
        let arrived = try await nextStore.load().items.first { $0.id == theirRecord }
        XCTAssertEqual(arrived?.notDownloaded, [theirFile])
        let fetched = try await resumed.attachmentFile(try XCTUnwrap(arrived?.attachments.first))
        XCTAssertEqual(try Data(contentsOf: fetched), theirBytes)

        // Declining a time the server read out of another device's note.
        let meeting = UUID()
        _ = try await post("/items", ["id": meeting.uuidString, "text": "明天下午三点开会", "captured_at": SyncWire.date(Date()),
                                      "timezone": "Asia/Taipei"], token: theirToken)
        _ = try await resumed.syncNow()
        let suggested = try await nextStore.load().items.first { $0.id == meeting }
        XCTAssertNotNil(suggested?.reminderSuggestion)
        try await resumed.dismissReminderSuggestion(itemID: meeting)
        let declined = try await nextStore.load().items.first { $0.id == meeting }
        XCTAssertNil(declined?.reminderSuggestion)
        XCTAssertNil(declined?.actionNotice)
        XCTAssertEqual(declined?.actionQueued, false)

        // Record edits, task status and deletion against the real field rules.
        func object(_ path: String) async throws -> [String: Any] {
            let data = try await get(path)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        func local(_ id: UUID) async throws -> InboxItem {
            let snapshot = try await nextStore.load()
            return try XCTUnwrap((snapshot.items + snapshot.archived).first { $0.id == id })
        }
        func path(_ id: UUID) -> String { "/items/" + id.uuidString.lowercased() }
        try await resumed.refresh(other)
        for edit in [RecordEdit.title("联调标题"), .note("联调备注"), .bookmarked(true), .archived(true)] {
            _ = try await nextStore.edit(try await local(other), edit, undoWindow: 4)
        }
        try await nextStore.setRead(other, false)
        _ = try await nextStore.edit(try await local(meeting), .taskStatus("paused"), undoWindow: 4)
        clock.skip(30)
        status = try await resumed.syncNow()
        XCTAssertTrue(status.pending.isEmpty && status.conflicts.isEmpty, "\(status.pending)")
        let server = try await object(path(other))
        XCTAssertEqual(server["title"] as? String, "联调标题")
        XCTAssertEqual(server["note"] as? String, "联调备注")
        XCTAssertEqual(server["bookmarked"] as? Bool, true)
        XCTAssertEqual(server["archived"] as? Bool, true)
        XCTAssertEqual(server["read"] as? Bool, false)
        let paused = try await object(path(meeting))
        XCTAssertEqual((paused["task"] as? [String: Any])?["status"] as? String, "paused")
        let kept = try await local(other)
        XCTAssertTrue(kept.archived)
        XCTAssertEqual(kept.read, false)

        _ = try await nextStore.delete(try await local(consented), removeExternalCopies: false, undoWindow: 4)
        clock.skip(30)
        status = try await resumed.syncNow()
        XCTAssertTrue(status.pending.isEmpty && status.conflicts.isEmpty, "\(status.pending)")
        let trashed = try await object(path(consented))
        XCTAssertNotNil(trashed["deleted_at"] as? String)

        // Conversation, supplied text and questions. Without a model the server accepts and then fails them.
        let asked = OutgoingMessage(itemID: other, text: "联调提问")
        try await resumed.send(asked)
        var said = try await resumed.messages(other)
        XCTAssertEqual(said.map(\.fromUser), [true, false], "\(said)")
        XCTAssertEqual(said.first?.status, "succeeded")
        try await Task.sleep(nanoseconds: 3_000_000_000)
        try await resumed.refresh(other)
        said = try await resumed.messages(other)
        XCTAssertEqual(said.last?.status, "failed")
        try await resumed.retry(replyID: asked.replyID, itemID: other)
        try await resumed.stop(replyID: asked.replyID, itemID: other)
        let skills = try await resumed.skills()
        XCTAssertFalse(skills.isEmpty)
        try await resumed.supplementContent(other, title: nil, text: "联调补录的第一段。\n\n第二段。", partial: true)
        try await resumed.cancelProcessing(other)
        status = try await resumed.syncNow()
        XCTAssertTrue(status.pending.isEmpty, "\(status.pending)")
        try await resumed.refresh(other)
        let found = try await nextStore.detail(other)
        let detail = try XCTUnwrap(found)
        XCTAssertEqual(detail.extraction?.manual, true)
        XCTAssertEqual(detail.title, "联调标题")
        XCTAssertNotNil(detail.snapshot)

        let question = UUID()
        try await resumed.ask(question, question: "联调索问", itemIDs: [other], includeKnowledge: false)
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let answered = try await resumed.refreshQuestion(question)
        XCTAssertEqual(answered.question, "联调索问")
        try await resumed.deleteQuestion(question)
        let history = try await resumed.questions()
        XCTAssertTrue(history.isEmpty)
        let hits = try await resumed.searchOnline("手机改过")
        XCTAssertTrue(hits.contains { $0.itemID == other }, "\(hits)")

        // The record page's captured words and reschedule history, under the server's own field names.
        XCTAssertEqual(detail.originalText, "电脑上记的", "the edit does not replace what was first captured")
        let reminded = UUID()
        _ = try await nextStore.apply(.capture(id: reminded, draft: .init(text: "联调改期", selectedKind: .task)))
        clock.skip(30)
        _ = try await resumed.syncNow()
        for hours in [24.0, 48.0] {
            _ = try await nextStore.apply(.reschedule(item: try await local(reminded),
                                                      date: clock.read().addingTimeInterval(hours * 3600)))
            clock.skip(30)
            status = try await resumed.syncNow()
            XCTAssertTrue(status.pending.isEmpty && status.conflicts.isEmpty, "\(status.pending)")
        }
        try await resumed.refresh(reminded)
        let moved = try await nextStore.detail(reminded)
        XCTAssertEqual(moved?.originalText, "联调改期")
        XCTAssertGreaterThanOrEqual(moved?.reminderHistory?.count ?? 0, 2, "\(String(describing: moved?.reminderHistory))")

        // Knowledge, when the server was started with a throwaway vault.
        guard env["FUBIAO_LIVE_VAULT"] != nil else { return }
        let targets = try await resumed.knowledgeTargets()
        XCTAssertTrue(targets.contains { $0.target == "obsidian" && $0.writable }, "\(targets)")
        var draft = try await resumed.createDraft(UUID(), itemID: other, messageID: nil, questionID: nil,
                                                  paragraphIDs: [], targets: ["obsidian"])
        draft = try await resumed.updateDraft(draft, title: "联调精选", text: "联调精选内容", targets: ["obsidian"])
        XCTAssertNotNil(draft.previews.first?.contentHash)
        draft = try await resumed.confirmDraft(draft)
        for _ in 0..<20 where draft.status == "writing" {
            try await Task.sleep(nanoseconds: 500_000_000)
            draft = try await resumed.refreshDraft(draft.id)
        }
        XCTAssertEqual(draft.status, "synced", "\(draft.writes)")
        let copies = try await nextStore.detail(other)
        XCTAssertEqual(copies?.externalCopies.map(\.target), ["obsidian"])
        draft = try await resumed.withdrawDraft(draft.id)
        for _ in 0..<20 where draft.status == "withdrawing" {
            try await Task.sleep(nanoseconds: 500_000_000)
            draft = try await resumed.refreshDraft(draft.id)
        }
        XCTAssertEqual(draft.status, "withdrawn", "\(draft.writes)")
    }
}
