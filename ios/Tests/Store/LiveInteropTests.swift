import CryptoKit
import XCTest
@testable import Fubiao

/// 协议互通：另一侧是 `contracts/fixtures` 里的安卓、Mac 请求经真实 HTTP 发出，这一侧是 iOS 数据层。
/// 不代表安卓应用或 Mac 应用本身和 iPhone 应用互通过。
///
/// 只能对空的隔离服务端运行（样例里的 ID 和操作键原样重放）：python3 ios/interop.py
final class LiveInteropTests: XCTestCase {
    private var address = ""
    private var tokens: [String: String] = [:]
    private let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("contracts/fixtures")

    // MARK: - 另一端

    private func call(_ method: String, _ path: String, as device: String? = nil, json: [String: Any]? = nil,
                      data: Data? = nil, headers: [String: String] = [:]) async throws -> (Int, [String: Any], Data) {
        var request = URLRequest(url: try XCTUnwrap(URL(string: address + path)))
        request.httpMethod = method
        if let device { request.setValue("Bearer " + (try XCTUnwrap(tokens[device])), forHTTPHeaderField: "Authorization") }
        if method != "GET" { request.setValue(UUID().uuidString, forHTTPHeaderField: "Idempotency-Key") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        } else if let data {
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.httpBody = data
        }
        let (body, response) = try await URLSession.shared.data(for: request)
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, object ?? [:], body)
    }

    private func read(_ path: String, as device: String = "android") async throws -> [String: Any] {
        let (status, body, _) = try await call("GET", "/v1" + path, as: device)
        XCTAssertEqual(status, 200, "GET \(path) \(body)")
        return body
    }

    private func step(_ fixture: String, _ index: Int) throws -> (device: String, request: [String: Any], status: Int) {
        let file = try Data(contentsOf: fixtures.appendingPathComponent(fixture + ".json"))
        let steps = try XCTUnwrap((JSONSerialization.jsonObject(with: file) as? [String: Any])?["steps"] as? [[String: Any]])
        let step = steps[index]
        return (try XCTUnwrap(step["device"] as? String), try XCTUnwrap(step["request"] as? [String: Any]),
                try XCTUnwrap((step["response"] as? [String: Any])?["status"] as? Int))
    }

    /// 原样重放一步样例请求，状态码必须和样例里记下的一致。只换服务端生成的 ID、配对码和二进制正文。
    @discardableResult
    private func replay(_ fixture: String, _ index: Int, path: String? = nil, set: [String: Any] = [:],
                        data: Data? = nil, as sender: String? = nil,
                        file: StaticString = #filePath, line: UInt = #line) async throws -> [String: Any] {
        let step = try step(fixture, index)
        var headers = step.request["headers"] as? [String: String] ?? [:]
        let signed = headers.removeValue(forKey: "Authorization") != nil
        var json = step.request["body"] as? [String: Any]
        for (key, value) in set { json?[key] = value }
        let target = try path ?? XCTUnwrap(step.request["path"] as? String)
        let (status, body, _) = try await call(try XCTUnwrap(step.request["method"] as? String), target,
                                               as: signed ? sender ?? step.device : nil, json: json, data: data,
                                               headers: headers)
        XCTAssertEqual(status, step.status, "\(fixture)[\(index)] \(body)", file: file, line: line)
        return body
    }

    private func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private func id(_ value: UUID) -> String { value.uuidString.lowercased() }
    private func when(_ value: Any?) -> Date? { (value as? String).flatMap { ISO8601DateFormatter().date(from: $0) } }

    // MARK: -

    func testProtocolInteropWithOtherDevices() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["FUBIAO_INTEROP_SERVER"], let adminCode = env["FUBIAO_INTEROP_CODE"] else {
            throw XCTSkip("needs an empty isolated server, see ios/interop.py")
        }
        XCTAssertTrue(server.hasPrefix("http://127.0.0.1:"))
        address = server

        // 安卓、Mac 先配对，再由安卓给 iPhone 生成配对码。
        let android = try await replay("01_pairing", 0, set: ["code": adminCode])
        tokens["android"] = try XCTUnwrap(android["token"] as? String)
        func pairingCode() async throws -> String {
            let (status, body, _) = try await call("POST", "/v1/pairing/codes", as: "android", json: [:])
            XCTAssertEqual(status, 201, "\(body)")
            return try XCTUnwrap(body["code"] as? String)
        }
        let mac = try await replay("01_pairing", 1, set: ["code": try await pairingCode()])
        tokens["macos"] = try XCTUnwrap(mac["token"] as? String)
        try await replay("01_pairing", 2)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let credentials = LiveCredentials(), clock = LiveClock(), notifications = ShelfReminders()
        let store = try SQLiteInboxStore(file: root.appendingPathComponent("inbox.sqlite"), reminders: notifications,
                                         notificationPrefix: "interop.", now: { clock.read() })
        let sync = InboxSyncService(store: store, credential: credentials, transport: HTTPSyncTransport(), allowLoopback: true)
        let media = InboxMediaService(store: store, engine: UnavailableRecordingEngine())
        addTeardownBlock {
            await sync.finishReminderWork()
            await media.shutDown()
            await store.close()
            try? FileManager.default.removeItem(at: root)
        }
        let preview = try await sync.previewPairing(address: server, code: try await pairingCode())
        _ = try await sync.confirmPairing(preview, deviceName: "互通 iPhone", enableReminders: true)
        _ = try await sync.setAuthorization(.allowStorageOnly)

        @discardableResult
        func exchange(_ file: StaticString = #filePath, line: UInt = #line) async throws -> SyncStatus {
            clock.skip(30)  // 本机操作等过撤销窗口才发
            let status = try await sync.syncNow()
            await sync.finishReminderWork()
            XCTAssertNil(status.block, file: file, line: line)
            return status
        }
        func settled(_ file: StaticString = #filePath, line: UInt = #line) async throws {
            let status = try await exchange(file, line: line)
            XCTAssertTrue(status.pending.isEmpty && status.conflicts.isEmpty,
                          "\(status.pending) \(status.conflicts)", file: file, line: line)
        }
        func all() async throws -> [InboxItem] {
            let snapshot = try await store.load()
            return snapshot.items + snapshot.archived
        }
        func local(_ item: String, _ file: StaticString = #filePath, line: UInt = #line) async throws -> InboxItem {
            let id = try XCTUnwrap(UUID(uuidString: item))
            let found = try await all().first { $0.id == id }
            return try XCTUnwrap(found, "iPhone 上没有 \(item)", file: file, line: line)
        }
        /// 系统通知的登记在后台做。
        func pendingNotifications(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async throws {
            for _ in 0..<100 {
                if await notifications.pending.count == count { return }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            let pending = await notifications.pending
            XCTFail("待发通知应有 \(count) 条，实有 \(pending)", file: file, line: line)
        }

        // MARK: 对端 → iPhone：收录与去重
        let idea = "6040d87c-250c-59ef-94e1-bc3c67262628"
        try await replay("02_offline_retry_dedup", 0)
        try await replay("02_offline_retry_dedup", 1)
        try await replay("02_offline_retry_dedup", 2)
        try await replay("02_offline_retry_dedup", 3)
        try await settled()
        var items = try await all()
        XCTAssertEqual(items.map(\.id), [UUID(uuidString: idea)!], "重发四次，iPhone 上仍只有一条")
        XCTAssertEqual(items.first?.text, "能不能让班长说一段话，自动整理出夜班交接清单？最后再由本人核对。")

        let link = "781c81d4-0238-503b-a5bb-cf974cecfd97"
        try await replay("03_duplicate_link", 0)
        try await replay("03_duplicate_link", 1)
        try await settled()
        items = try await all()
        XCTAssertEqual(items.count, 2, "Mac 又存同一链接不产生第二条")
        try await sync.refresh(UUID(uuidString: link)!)
        let merged = try await store.detail(UUID(uuidString: link)!)
        XCTAssertEqual(merged?.captureNotes, ["Mac 上又看到了"])

        // MARK: 对端 → iPhone：编辑与冲突
        try await replay("06_edit_conflict", 0)
        try await replay("06_edit_conflict", 1)
        try await settled()
        var seen = try await local(idea)
        XCTAssertEqual(seen.title, "用语音做夜班交接")
        XCTAssertEqual(seen.shareNote, "手机写的补充")
        let refused = try await replay("06_edit_conflict", 2)
        let details = (refused["error"] as? [String: Any])?["details"] as? [String: Any]
        let conflict = try XCTUnwrap((details?["conflict_ids"] as? [String])?.first)
        try await replay("06_edit_conflict", 3, path: "/v1/items/\(idea)/conflicts/\(conflict)/resolve")
        try await settled()
        seen = try await local(idea)
        XCTAssertEqual(seen.shareNote, "手机写的补充\nMac 写的补充")

        // MARK: 对端 → iPhone：待办、确认时间、改期、完成
        let task = "9d1d4d1e-dfe2-54c4-b9b1-dac2702110cc"
        try await replay("04_reminder_stale_postpone", 0)
        try await settled()
        seen = try await local(task)
        XCTAssertEqual(seen.kind, .task)
        XCTAssertNil(seen.reminderAt, "候选时间不能安排通知")
        try await pendingNotifications(0)
        try await replay("04_reminder_stale_postpone", 1)
        try await settled()
        seen = try await local(task)
        XCTAssertEqual(seen.reminderAt, when("2035-12-20T07:00:00Z"))
        try await pendingNotifications(1)
        try await replay("04_reminder_stale_postpone", 3)
        try await replay("04_reminder_stale_postpone", 4)
        try await settled()
        seen = try await local(task)
        XCTAssertEqual(seen.reminderAt, when("2035-12-20T08:00:00Z"), "Mac 改期生效，安卓的旧版本改期被拒")
        try await pendingNotifications(1)
        try await replay("05_done_wins", 0)
        try await replay("05_done_wins", 1)
        try await settled()
        seen = try await local(task)
        XCTAssertNotNil(seen.completedAt)
        XCTAssertNil(seen.reminderAt)
        try await pendingNotifications(0)

        // MARK: 对端 → iPhone：附件分块、删除墓碑、恢复
        let original = Data("合成音频占位内容，仅用于验证上传".utf8), cut = Data("合成音频".utf8).count
        let filed = "80110b32-43a9-547c-933a-c46db12a2e64"
        let file = "9b99da5e-bd75-5426-95ca-1c092b600a2a"
        let created = try await replay("07_resumable_upload", 0)
        let registered = ((created["item"] as? [String: Any])?["attachments"] as? [[String: Any]])?.first
        XCTAssertEqual(registered?["sha256"] as? String, digest(original), "样例原件和这里拼的是同一份")
        try await replay("07_resumable_upload", 1, data: original.prefix(cut))
        try await replay("07_resumable_upload", 2, data: original.prefix(cut))
        try await replay("07_resumable_upload", 3)
        try await replay("07_resumable_upload", 4, data: Data(original.dropFirst(cut)))
        try await settled()
        seen = try await local(filed)
        XCTAssertEqual(seen.notDownloaded, [UUID(uuidString: file)!])
        let fetched = try await sync.attachmentFile(try XCTUnwrap(seen.attachments.first))
        XCTAssertEqual(try Data(contentsOf: fetched), original)

        try await replay("08_delete_tombstone", 0)
        try await replay("08_delete_tombstone", 1)
        try await replay("08_delete_tombstone", 2)
        try await replay("08_delete_tombstone", 3)
        try await settled()
        items = try await all()
        XCTAssertFalse(items.contains { $0.id == UUID(uuidString: filed) })
        var (status, body, _) = try await call("POST", "/v1/items/\(filed)/restore", as: "macos")
        XCTAssertEqual(status, 200, "\(body)")
        try await settled()
        seen = try await local(filed)
        let again = try await sync.attachmentFile(try XCTUnwrap(seen.attachments.first))
        XCTAssertEqual(try Data(contentsOf: again), original, "恢复后原件仍能取回")

        // MARK: 对端 → iPhone：归档
        for archived in [true, false] {
            let current = try await read("/items/\(idea)")
            let version = try XCTUnwrap(current["version"] as? Int)
            (status, body, _) = try await call("PATCH", "/v1/items/\(idea)", as: "macos",
                                               json: ["base_version": version, "archived": archived])
            XCTAssertEqual(status, 200, "\(body)")
            try await settled()
            let snapshot = try await store.load()
            XCTAssertEqual(snapshot.archived.contains { $0.id == UUID(uuidString: idea) }, archived)
            XCTAssertEqual(snapshot.items.contains { $0.id == UUID(uuidString: idea) }, !archived)
        }

        // MARK: 对端 → iPhone：仅存储
        let spoken = Data("用文本字节代替录音".utf8), at = 10
        let voice = "5b0f8a57-2f0c-4f57-9a56-0c0b7a1d2e31"
        var attachment = try XCTUnwrap(((try step("24_ios_storage_only_attachments", 0).request["body"]
            as? [String: Any])?["attachments"] as? [[String: Any]])?.first)
        attachment["byte_size"] = spoken.count
        attachment["sha256"] = digest(spoken)
        try await replay("24_ios_storage_only_attachments", 0, set: ["attachments": [attachment]], as: "macos")
        try await replay("24_ios_storage_only_attachments", 1, data: spoken.prefix(at), as: "macos")
        try await replay("24_ios_storage_only_attachments", 2, data: Data(spoken.dropFirst(at)), as: "macos")
        try await settled()
        seen = try await local(voice)
        XCTAssertEqual(seen.processing, .storageOnly)
        XCTAssertEqual(seen.transcript?.state, .unavailable)
        let heard = try await sync.attachmentFile(try XCTUnwrap(seen.attachments.first))
        XCTAssertEqual(try Data(contentsOf: heard), spoken)

        // MARK: iPhone → 对端：仅存储收录带附件
        let photo = Data((0..<(9 * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let source = root.appendingPathComponent("合成原件.bin")
        try photo.write(to: source)
        let imported = try await media.importFile(source, id: UUID(), kind: .file, filename: nil, mimeType: nil)
        let kept = UUID()
        _ = try await store.apply(.capture(id: kept, draft: .init(text: "iPhone 仅存储", attachments: [imported])))
        try await settled()
        func theirs(_ item: UUID, as device: String = "android") async throws -> [String: Any] {
            try await read("/items/" + id(item), as: device)
        }
        var other = try await theirs(kept)
        XCTAssertEqual(other["processing_policy"] as? String, "storage_only_v1")
        XCTAssertEqual(other["body_text"] as? String, "iPhone 仅存储")
        XCTAssertEqual((other["attachments"] as? [[String: Any]])?.first?["state"] as? String, "ready")
        let (downloaded, _, bytes) = try await call("GET", "/v1/attachments/\(id(imported.id))/content", as: "android")
        XCTAssertEqual(downloaded, 200)
        XCTAssertEqual(digest(bytes), digest(photo))

        // MARK: iPhone → 对端：收录、编辑、归档和其他字段
        let offered = try await exchange().processingOffer
        _ = try await sync.allowProcessing(try XCTUnwrap(offered))
        let note = UUID()
        _ = try await store.apply(.capture(id: note, draft: .init(text: "iPhone 记下的想法")))
        try await settled()
        let changes = try await read("/sync/changes?cursor=&limit=200", as: "macos")
        let upserted = (changes["changes"] as? [[String: Any]] ?? []).compactMap { $0["entity_id"] as? String }
        XCTAssertTrue(upserted.contains(id(note)) && upserted.contains(id(kept)), "对端从同步流里拿得到")

        _ = try await store.apply(.edit(item: try await local(note.uuidString), text: "iPhone 改过的想法"))
        try await settled()
        for edit in [RecordEdit.title("iPhone 起的标题"), .note("iPhone 的备注"), .bookmarked(true), .archived(true)] {
            _ = try await store.edit(try await local(note.uuidString), edit, undoWindow: 4)
        }
        try await settled()
        other = try await theirs(note, as: "macos")
        XCTAssertEqual(other["body_text"] as? String, "iPhone 改过的想法")
        XCTAssertEqual(other["raw_text"] as? String, "iPhone 记下的想法")
        XCTAssertEqual(other["title"] as? String, "iPhone 起的标题")
        XCTAssertEqual(other["note"] as? String, "iPhone 的备注")
        XCTAssertEqual(other["bookmarked"] as? Bool, true)
        XCTAssertEqual(other["archived"] as? Bool, true)

        // MARK: 两边同时改正文
        _ = try await store.apply(.edit(item: try await local(note.uuidString), text: "iPhone 的版本"))
        let version = try XCTUnwrap(other["version"] as? Int)
        (status, body, _) = try await call("PATCH", "/v1/items/\(id(note))", as: "android",
                                           json: ["base_version": version, "body_text": "安卓的版本"])
        XCTAssertEqual(status, 200, "\(body)")
        let clashed = try await exchange()
        let clash = try XCTUnwrap(clashed.conflicts.first, "两边的字都要留着让人选")
        XCTAssertEqual(clash.localText, "iPhone 的版本")
        XCTAssertEqual(clash.serverText, "安卓的版本")
        _ = try await sync.resolve(clash, choosing: .merge("安卓的版本\niPhone 的版本"))
        try await settled()
        other = try await theirs(note)
        XCTAssertEqual(other["body_text"] as? String, "安卓的版本\niPhone 的版本")

        // MARK: iPhone → 对端：待办、改期、完成
        let mine = UUID()
        _ = try await store.apply(.capture(id: mine, draft: .init(text: "iPhone 的待办", selectedKind: .task)))
        try await settled()
        var plan = 0
        for hours in [24.0, 48.0] {
            let date = Date(timeIntervalSince1970: (clock.read().timeIntervalSince1970 + hours * 3600).rounded())
            _ = try await store.apply(.reschedule(item: try await local(mine.uuidString), date: date))
            try await settled()
            let reminder = (try await theirs(mine)["task"] as? [String: Any])?["reminder"] as? [String: Any]
            XCTAssertEqual(when(reminder?["remind_at"]), date)
            XCTAssertGreaterThan(reminder?["plan_version"] as? Int ?? 0, plan)
            plan = reminder?["plan_version"] as? Int ?? 0
        }
        try await pendingNotifications(1)
        _ = try await store.apply(.complete(item: try await local(mine.uuidString)))
        try await settled()
        try await pendingNotifications(0)
        other = try await theirs(mine, as: "macos")
        let done = other["task"] as? [String: Any]
        XCTAssertEqual(done?["status"] as? String, "done")
        let version5 = (done?["reminder"] as? [String: Any])?["version"] as? Int ?? 0
        (status, body, _) = try await call("PUT", "/v1/items/\(id(mine))/reminder", as: "macos", json: [
            "base_version": version5, "remind_at": "2035-12-21T08:00:00Z", "timezone": "Asia/Taipei"
        ])
        XCTAssertEqual(status, 409, "完成后对端迟到的改期不能复活提醒 \(body)")

        // MARK: iPhone → 对端：删除；对端恢复
        _ = try await store.delete(try await local(kept.uuidString), removeExternalCopies: false, undoWindow: 4)
        try await settled()
        other = try await theirs(kept)
        XCTAssertNotNil(other["deleted_at"] as? String)
        (status, body, _) = try await call("PATCH", "/v1/items/\(id(kept))", as: "android",
                                           json: ["base_version": 1, "title": "离线改的标题"])
        XCTAssertEqual(status, 410, "\(body)")
        (status, body, _) = try await call("POST", "/v1/items/\(id(kept))/restore", as: "android")
        XCTAssertEqual(status, 200, "\(body)")
        try await settled()
        seen = try await local(kept.uuidString)
        XCTAssertEqual(seen.text, "iPhone 仅存储")
        let back = try await sync.attachmentFile(try XCTUnwrap(seen.attachments.first))
        XCTAssertEqual(digest(try Data(contentsOf: back)), digest(photo))
    }
}
