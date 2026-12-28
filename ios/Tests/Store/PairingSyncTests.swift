import Foundation
import XCTest
@testable import Fubiao

private final class SyncTestCredentials: SyncCredentials, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String] = [:]
    func read(server: UUID, device: UUID) throws -> String? { lock.withLock { tokens[server.uuidString + device.uuidString] } }
    func save(_ value: String, server: UUID, device: UUID) throws {
        lock.withLock { tokens[server.uuidString + device.uuidString] = value }
    }
    func remove(server: UUID, device: UUID) throws { lock.withLock { tokens[server.uuidString + device.uuidString] = nil } }
}

private actor SyncTestNotifications: ReminderCenter {
    private var pending = Set<String>()
    func access(request: Bool) async throws -> ReminderAccess { .allowed }
    func inventory() -> ReminderInventory { .init(pending: pending, delivered: []) }
    func remove(pending: Set<String>, delivered: Set<String>) { self.pending.subtract(pending) }
    func schedule(id: String, at date: Date) { pending.insert(id) }
}

/// A notification service that does not answer until released, as on a freshly erased simulator.
private actor StalledNotifications: ReminderCenter {
    private var stalled = true
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var pending = Set<String>()

    private func wait() async {
        if stalled { await withCheckedContinuation { waiting.append($0) } }
    }
    func release() {
        stalled = false
        waiting.forEach { $0.resume() }
        waiting = []
    }
    func access(request: Bool) async throws -> ReminderAccess { await wait(); return .allowed }
    func inventory() async -> ReminderInventory { await wait(); return .init(pending: pending, delivered: []) }
    func remove(pending: Set<String>, delivered: Set<String>) { self.pending.subtract(pending) }
    func schedule(id: String, at date: Date) { pending.insert(id) }
}

private actor SyncTestServer: SyncTransport {
    private(set) var id = UUID()
    let reminderID = UUID()
    var legacy = false
    var lost = true
    var revoked = false
    var outdated = false
    var completed = false
    var editCollision = false
    var deleted = false
    private var paused: CheckedContinuation<Void, Never>?
    private var pauseArrival: CheckedContinuation<Void, Never>?
    private var pauseCapture = false
    var version = 1
    var text = ""
    private(set) var device: String?
    private(set) var item: String?
    private(set) var recorded: [(String, Data)] = []
    private(set) var reports = [String]()
    private(set) var pulls = [String]()
    private let now = "2026-12-26T02:00:00Z"
    private let due = "2030-12-26T03:00:00Z"

    func configure(legacy: Bool) { self.legacy = legacy }
    func expireAndComplete() { outdated = true; completed = true }
    func switchLibrary() { id = UUID() }
    func revoke() { revoked = true }
    func collide() { editCollision = true; version += 1; text = "对端文字" }
    func deleteItem() { deleted = true }
    func pauseNextCapture() { pauseCapture = true }
    func waitForPausedCapture() async {
        if paused != nil { return }
        await withCheckedContinuation { pauseArrival = $0 }
    }
    func resumeCapture() { paused?.resume(); paused = nil }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        let path = url.path
        let method = request.httpMethod ?? "GET"
        let body = try request.httpBody.map { try JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? nil
        switch path {
        case "/v1/health":
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            var answer: [String: Any] = ["server_id": id.uuidString]
            if !legacy { answer["supported_platforms"] = ["android", "macos", "ios", "other"] }
            return try json(answer)
        case "/v1/pairing/claim":
            guard body?["code"] as? String != "EXPIRED" else { return try error(403, "pairing_code_invalid") }
            if let device { XCTAssertEqual(device, body?["device_id"] as? String) }
            device = body?["device_id"] as? String
            XCTAssertEqual(body?["expected_server_id"] as? String, legacy ? nil : id.uuidString)
            let platform = legacy ? "other" : "ios"
            XCTAssertEqual(body?["platform"] as? String, platform)
            revoked = false
            return try json(["token": "synthetic-credential", "server_id": id.uuidString, "device": makeDevice(enable: !legacy)], 201)
        default: break
        }
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-credential")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Shiye-Server-ID"), id.uuidString.lowercased())
        if revoked { return try error(401, "device_revoked") }
        if path == "/v1/capabilities" { return try json(legacy ? [:] : ["processing_policy": "storage_only_v1"]) }
        if path == "/v1/devices/me" { return try json(makeDevice(enable: body?["is_primary_reminder"] as? Bool ?? true)) }
        if path == "/v1/items" && method == "POST" {
            XCTAssertEqual(body?["processing_policy"] as? String, "storage_only_v1")
            recorded.append((try XCTUnwrap(request.value(forHTTPHeaderField: "Idempotency-Key")), try XCTUnwrap(request.httpBody)))
            item = body?["id"] as? String
            text = body?["text"] as? String ?? ""
            if pauseCapture {
                pauseCapture = false
                await withCheckedContinuation { continuation in
                    paused = continuation
                    pauseArrival?.resume()
                    pauseArrival = nil
                }
            }
            if lost { lost = false; throw URLError(.networkConnectionLost) }
            return try json(["item": remote(), "merged_from": NSNull()], 201)
        }
        if path.hasSuffix("/reminder"), method == "PUT" { return try json(reminder()) }
        if path.hasSuffix("/deliveries") {
            reports.append(body?["state"] as? String ?? "")
            return try json(reminder())
        }
        if path == "/v1/sync/changes" {
            let cursor = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "cursor" }?.value ?? ""
            pulls.append(cursor)
            if !cursor.isEmpty && outdated {
                outdated = false
                return try error(410, "cursor_expired")
            }
            guard let item else { return try json(["changes": [], "next_cursor": "e.0", "has_more": false]) }
            if deleted {
                return try json(["changes": [["entity_type": "item", "entity_id": item, "op": "delete"]],
                                 "next_cursor": "e.3", "has_more": false])
            }
            if cursor.isEmpty {
                return try json(["changes": [["entity_type": "reminder", "entity_id": reminderID.uuidString,
                                               "op": "upsert", "data": reminder()]], "next_cursor": "e.1", "has_more": true])
            }
            return try json(["changes": [["entity_type": "item", "entity_id": item, "op": "upsert", "data": remote()]],
                             "next_cursor": "e.2", "has_more": false])
        }
        if method == "PATCH", path.hasPrefix("/v1/items/"), deleted { return try error(410, "item_deleted") }
        if method == "PATCH", path.hasPrefix("/v1/items/"), editCollision {
            return try json(["error": ["code": "version_conflict", "details": ["current": remote(),
                             "conflict_ids": ["97bb86ff-8a0c-4282-a8eb-1832baff9303"]]]], 409)
        }
        if path.contains("/conflicts/") {
            XCTAssertEqual(body?["choice"] as? String, "merged")
            text = body?["text"] as? String ?? ""
            version += 1
            editCollision = false
            return try json(remote())
        }
        if method == "GET", path.hasPrefix("/v1/items/") { return try json(remote()) }
        if path == "/v1/pairing/codes" {
            return try json(["code": "SYNTHETIC", "expires_at": due, "pairing_uri": "shiye://pair?base_url=https%3A%2F%2Fexample.test&code=SYNTHETIC"], 201)
        }
        XCTFail("Unexpected synthetic endpoint \(method) \(path)")
        return try error(500, "unexpected")
    }

    private func makeDevice(enable: Bool) -> [String: Any] {
        ["id": device ?? "", "platform": legacy ? "other" : "ios", "is_primary_reminder": enable, "is_current": true]
    }

    private func reminder() -> [String: Any] {
        ["id": reminderID.uuidString, "item_id": item ?? "", "version": completed ? 2 : 1,
         "plan_version": 1, "status": completed ? "completed" : "scheduled", "remind_at": due, "deliveries": []]
    }

    private func remote() -> [String: Any] {
        ["id": item ?? "", "version": version, "type": "task", "body_text": text, "captured_at": now,
         "processing_policy": "storage_only_v1",
         "task": ["status": completed ? "done" : "open", "completed_at": completed ? now as Any : NSNull(),
                  "reminder": reminder()]]
    }

    private func error(_ status: Int, _ code: String) throws -> (Data, Int) { try json(["error": ["code": code]], status) }

    private func json(_ value: [String: Any], _ status: Int = 200) throws -> (Data, Int) {
        (try JSONSerialization.data(withJSONObject: value), status)
    }
}

final class PairingSyncTests: XCTestCase {
    private var root: URL!
    private let server = SyncTestServer()
    private let credentials = SyncTestCredentials()
    private let notifications = SyncTestNotifications()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func open() throws -> SQLiteInboxStore {
        let store = try SQLiteInboxStore(file: root.appendingPathComponent("test.sqlite"), reminders: notifications, notificationPrefix: "sync-test.",
                                         now: { Date(timeIntervalSince1970: 1_798_250_400) })
        addTeardownBlock { await store.close() }
        return store
    }

    private func service(_ store: SQLiteInboxStore) -> InboxSyncService {
        InboxSyncService(store: store, credential: credentials, transport: server)
    }

    private func pair(_ service: InboxSyncService, code: String = "SYNTHETIC") async throws -> SyncStatus {
        let preview = try await service.previewPairing(address: "https://example.test/", code: code)
        return try await service.confirmPairing(preview, deviceName: "测试机", enableReminders: true)
    }

    private func capture(_ store: SQLiteInboxStore) async throws {
        _ = try await store.apply(.capture(id: UUID(), draft: .init(text: "离线待办", selectedKind: .task,
                                reminderAt: try XCTUnwrap(ISO8601DateFormatter().date(from: "2030-12-26T03:00:00Z")))))
        try await releaseUndoWindow(store)
    }

    private func releaseUndoWindow(_ store: SQLiteInboxStore) async throws {
        try await store.releaseUndoWindowForTest()
    }

    func testPairingAuthorizationReplayThenPagedRestoreAndCrossDeviceCompletion() async throws {
        let store = try open()
        let client = service(store)
        try await capture(store)
        let paired = try await pair(client)
        XCTAssertEqual(paired.block, .needsApproval)
        _ = try await client.setAuthorization(.declined)
        let declined = try await client.syncNow()
        XCTAssertEqual(declined.block, .declined)
        let before = await server.recorded
        XCTAssertTrue(before.isEmpty)
        _ = try await client.setAuthorization(.allowStorageOnly)
        let interrupted = try await client.syncNow()
        XCTAssertEqual(interrupted.block, .offline)

        let reopened = try open()
        let restarted = service(reopened)
        let synced = try await restarted.syncNow()
        XCTAssertTrue(synced.pending.isEmpty)
        let recorded = await server.recorded
        XCTAssertEqual(recorded.count, 2)
        XCTAssertEqual(recorded[0].0, recorded[1].0)
        XCTAssertEqual(recorded[0].1, recorded[1].1)
        await restarted.finishReminderWork()
        let reports = await server.reports
        XCTAssertEqual(reports, ["registered"])
        let registered = await notifications.inventory()
        XCTAssertEqual(registered.pending.count, 1)
        await server.expireAndComplete()
        _ = try await restarted.syncNow()
        let finished = try await reopened.load()
        XCTAssertNotNil(finished.items.first?.completedAt)
        let inventory = await notifications.inventory()
        XCTAssertTrue(inventory.pending.isEmpty)
        let cursors = await server.pulls
        XCTAssertTrue(cursors.suffix(3).elementsEqual(["e.2", "", "e.1"]))
    }

    func testStalledNotificationServiceNeverBlocksPairingCaptureOrSync() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let center = StalledNotifications()
        let server = SyncTestServer()
        let store = try SQLiteInboxStore(file: root.appendingPathComponent("inbox.sqlite"), reminders: center,
                                         notificationPrefix: "stalled.", now: { Date().addingTimeInterval(60) })
        addTeardownBlock { await store.close() }
        let client = InboxSyncService(store: store, credential: SyncTestCredentials(), transport: server)

        // Any await on the stalled service would hang here and time the test out.
        let flow = Task {
            let preview = try await client.previewPairing(address: "https://isolated.invalid", code: "ABCD-1234")
            _ = try await client.confirmPairing(preview, deviceName: "测试", enableReminders: true)
            _ = try await client.setAuthorization(.allowStorageOnly)
            _ = try await store.apply(.capture(id: UUID(), draft: .init(text: "通知没反应也要收下")))
            _ = try await client.syncNow()
            _ = try await client.setAuthorization(.declined)
            _ = try await client.setAuthorization(.allowStorageOnly)
            return try await client.syncNow()
        }
        let watchdog = Task {
            try await Task.sleep(nanoseconds: 5_000_000_000)
            XCTFail("sync waited for the notification service")
            await center.release()
        }
        let status = try await flow.value
        watchdog.cancel()
        XCTAssertNotNil(status.lastSyncedAt)
        let before = await server.reports
        XCTAssertTrue(before.isEmpty, "nothing is reported before it is verified")

        await center.release()
        await client.finishReminderWork()
        let state = try await store.syncMetadata()
        XCTAssertEqual(state.permission, "granted")
    }

    func testLegacyPairingRejectsContentAndRefusesDifferentLibrary() async throws {
        await server.configure(legacy: true)
        let store = try open()
        let client = service(store)
        try await capture(store)
        let paired = try await pair(client)
        XCTAssertEqual(paired.connection?.platform, "other")
        _ = try await client.setAuthorization(.allowStorageOnly)
        let blocked = try await client.syncNow()
        XCTAssertEqual(blocked.block, .unsupportedProtection)
        XCTAssertEqual(blocked.pending.count, 1)
        let received = await server.recorded
        XCTAssertTrue(received.isEmpty)
        await server.switchLibrary()
        let mismatch = try await client.syncNow()
        XCTAssertEqual(mismatch.block, .differentLibrary)
    }

    func testConflictMergeAndRevokedRePair() async throws {
        let store = try open()
        let client = service(store)
        _ = try await pair(client)
        _ = try await client.setAuthorization(.allowStorageOnly)
        try await capture(store)
        _ = try await client.syncNow()
        _ = try await client.syncNow()
        let snapshot = try await store.load()
        let saved = try XCTUnwrap(snapshot.items.first)
        _ = try await store.apply(.edit(item: saved, text: "本机文字"))
        try await releaseUndoWindow(store)
        await server.collide()
        let conflict = try await client.syncNow()
        let copy = try XCTUnwrap(conflict.conflicts.first)
        XCTAssertEqual(copy.localText, "本机文字")
        XCTAssertEqual(copy.serverText, "对端文字")
        let merged = try await client.resolve(copy, choosing: .merge("合并文字"))
        XCTAssertTrue(merged.pending.isEmpty)
        let final = try await store.load()
        XCTAssertEqual(final.items.first?.text, "合并文字")
        await server.revoke()
        let revoked = try await client.syncNow()
        XCTAssertEqual(revoked.block, .needsPairing)
        let recovered = try await pair(client)
        XCTAssertEqual(recovered.connection?.deviceID, revoked.connection?.deviceID)
        XCTAssertEqual(recovered.authorization, .awaitingDecision)
        let invite = try await client.invite()
        XCTAssertEqual(invite.code, "SYNTHETIC")
    }

    func testExpiredCodeAndInvalidHTTP() async throws {
        let client = service(try open())
        do {
            _ = try await client.previewPairing(address: "http://example.test", code: "SYNTHETIC")
            XCTFail("Insecure address accepted")
        } catch SyncFailure.invalidAddress {}
        do {
            _ = try await pair(client, code: "EXPIRED")
            XCTFail("Expired code accepted")
        } catch SyncFailure.http(403, "pairing_code_invalid", _, _) {}
        let state = try await client.status()
        XCTAssertNil(state.connection)
    }

    func testRevokingAuthorizationDuringUploadStopsFollowingContents() async throws {
        let store = try open()
        let client = service(store)
        _ = try await pair(client)
        _ = try await client.setAuthorization(.allowStorageOnly)
        try await capture(store)
        try await capture(store)
        await server.pauseNextCapture()
        let running = Task { try await client.syncNow() }
        await server.waitForPausedCapture()
        _ = try await client.setAuthorization(.declined)
        await server.resumeCapture()
        let state = try await running.value
        XCTAssertEqual(state.block, .declined)
        XCTAssertEqual(state.pending.count, 2)
        let sent = await server.recorded
        XCTAssertEqual(sent.count, 1)
    }

    func testRemoteDeleteKeepsNewestUnsentTextAndRestoresAsNewItem() async throws {
        let store = try open()
        let client = service(store)
        _ = try await pair(client)
        _ = try await client.setAuthorization(.allowStorageOnly)
        try await capture(store)
        _ = try await client.syncNow()
        _ = try await client.syncNow()
        let original = try await store.load()
        let item = try XCTUnwrap(original.items.first)
        var receipt = try await store.apply(.edit(item: item, text: "第一版"))
        receipt = try await store.apply(.edit(item: XCTUnwrap(receipt.snapshot.items.first), text: "最后一版"))
        try await releaseUndoWindow(store)
        await server.deleteItem()
        let synced = try await client.syncNow()
        let conflict = try XCTUnwrap(synced.conflicts.first)
        XCTAssertTrue(conflict.serverDeleted)
        XCTAssertEqual(conflict.localText, "最后一版")
        let removed = try await store.load()
        XCTAssertTrue(removed.items.isEmpty)
        _ = try await client.resolve(conflict, choosing: .keepLocal)
        let restored = try await store.load()
        XCTAssertEqual(restored.items.map(\.text), ["最后一版"])
        XCTAssertNotEqual(restored.items.first?.id, item.id)
    }
}

private extension SQLiteInboxStore {
    func releaseUndoWindowForTest() throws {
        // A second connection is unnecessary. Mutate only the isolated queue under its actor.
        try db.exec("UPDATE outbox SET available_at=0")
    }
}
