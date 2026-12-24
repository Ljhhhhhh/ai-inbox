import Foundation
import XCTest
@testable import Shiye

/// 冲突处理顺序。服务端是本机回环上的桩，只用临时目录和虚构记录。
@MainActor
final class ConflictTests: XCTestCase {
    private struct Profile {
        let store: Store
        let server: FakeServer
        let id: UUID

        @MainActor var entry: Entry { store.entries.first { $0.id == id }! }
        @MainActor func sync() async {
            await store.sync()
            XCTAssertNil(store.syncStatus)
        }
        /// 另一台设备改了这些字段。
        @MainActor func remote(_ fields: JSON) async throws {
            _ = try await store.api!.request("POST", "/_remote", ["id": id.wire, "fields": fields])
        }
        @MainActor func serverItem() async throws -> JSON {
            try await store.api!.request("GET", "/items/\(id.wire)")
        }
        /// 到过服务端的写请求，写成「方法 路径尾 字段」。
        @MainActor func writes() async throws -> [String] {
            try await log().map { row in
                let path = row.string("path")!.replacingOccurrences(of: "/v1/items/\(id.wire)", with: "")
                var body = row.object("body")
                body["base_version"] = nil
                return "\(row.string("method")!) \(path) \(body.keys.sorted().joined(separator: ","))"
            }
        }
        @MainActor func log() async throws -> [JSON] {
            try await store.api!.request("GET", "/_log").objects("log")
        }
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-conflict-\(UUID().wire)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    /// 一条已经和服务端对齐的虚构记录。
    private func profile(type: String = "note") async throws -> Profile {
        let server = try FakeServer()
        let store = Store(directory: try directory())
        let id = UUID()
        var item: JSON = ["id": id.wire, "type": type, "title": "清点夹具", "raw_text": "清点夹具", "body_text": "原正文",
                          "archived": false, "bookmarked": false, "read": true, "version": 1,
                          "captured_at": "2026-12-20T01:00:00Z", "timezone": "Asia/Shanghai"]
        if type == "task" { item["task"] = ["status": "open"] }
        XCTAssertTrue(store.transaction {
            $0.settings.server = server.url
            $0.settings.cursor = "c"
            $0.settings.readBackfilled = true
            Store.merge(item, into: &$0)
        })
        store.credentials = Credentials(token: "loopback-only", server: server.url)
        store.capabilities = ServerCapabilities([:])
        _ = try await store.api!.request("POST", "/_seed", ["item": item])
        return Profile(store: store, server: server, id: id)
    }

    /// 另一台设备归档又移回，于是本机的归档修改 A1 会撞上冲突。
    private func rejectArchive(_ p: Profile) async throws {
        try await p.remote(["archived": true])
        try await p.remote(["archived": false])
        p.store.archive(p.entry)
    }

    func testKeepLocalLetsTheLaterEditOfTheSameFieldWin() async throws {
        let p = try await profile()
        try await rejectArchive(p) // A1: 归档
        p.store.archive(p.entry)   // C2: 又移回收件箱
        await p.sync()
        XCTAssertNotNil(p.store.library.conflicts[p.id.wire])

        p.store.resolve(p.id, useLocal: true)
        await p.sync()

        let item = try await p.serverItem()
        XCTAssertFalse(item.flag("archived"), "C2 比 A1 新，服务端应为未归档")
        XCTAssertFalse(p.entry.archived)
        XCTAssertTrue(p.store.library.intents.isEmpty)
        XCTAssertTrue(p.store.library.conflicts.isEmpty)
    }

    func testKeepLocalKeepsFieldsFromBothEdits() async throws {
        let p = try await profile()
        try await p.remote(["type": "idea"])
        p.store.correctKind(p.entry, .task) // A1: 类型
        await p.sync()
        p.store.archive(p.entry)            // C2: 冲突卡片还在时归档
        await p.sync()

        p.store.resolve(p.id, useLocal: true)
        await p.sync()

        let item = try await p.serverItem()
        XCTAssertEqual(item.string("type"), "task")
        XCTAssertTrue(item.flag("archived"))
        XCTAssertEqual(p.entry.kind, .task)
        XCTAssertTrue(p.entry.archived)
        XCTAssertTrue(p.store.library.intents.isEmpty)
    }

    func testLaterRecordEditsWaitForTheChoiceWhileBookmarkIsSent() async throws {
        let p = try await profile()
        try await p.remote(["type": "idea"])
        p.store.correctKind(p.entry, .task)
        await p.sync()
        p.store.archive(p.entry)
        p.store.toggleBookmark(p.entry)
        await p.sync()

        let writes = try await p.writes()
        XCTAssertEqual(writes, ["PATCH  type", "PATCH  bookmarked"])
        XCTAssertTrue(p.entry.archived, "本机照常显示刚做的修改")
    }

    func testTakeServerDropsLaterRecordEditsAndKeepsTheBookmark() async throws {
        let p = try await profile()
        try await p.remote(["type": "idea"])
        p.store.correctKind(p.entry, .task)
        await p.sync()
        p.store.archive(p.entry)
        p.store.toggleBookmark(p.entry)
        await p.sync()

        p.store.resolve(p.id, useLocal: false)
        XCTAssertEqual(p.entry.kind, .idea)
        XCTAssertFalse(p.entry.archived, "选服务器版本后本机立即回到服务器值")
        await p.sync()

        let item = try await p.serverItem()
        XCTAssertEqual(item.string("type"), "idea")
        XCTAssertFalse(item.flag("archived"))
        XCTAssertTrue(item.flag("bookmarked"))
        XCTAssertEqual(p.entry.bookmarked, true)
        XCTAssertTrue(p.store.library.intents.isEmpty)
        XCTAssertTrue(p.store.library.failedIntents.isEmpty)
    }

    func testKeepLocalUsesTheNewestServerVersionSeenWhileWaiting() async throws {
        let p = try await profile()
        try await rejectArchive(p)
        await p.sync()
        try await p.remote(["title": "又改了一次标题"])
        let newest = try await p.serverItem()
        XCTAssertTrue(p.store.transaction { Store.merge(newest, into: &$0) }) // 和拉取同步时一样

        p.store.resolve(p.id, useLocal: true)
        await p.sync()

        let log = try await p.log()
        XCTAssertEqual(log.last?.object("body").number("base_version"), newest.number("version"))
        XCTAssertNotEqual(log.last?.string("operation"), log.first?.string("operation"), "改写的请求换操作 ID")
        let item = try await p.serverItem()
        XCTAssertTrue(item.flag("archived"))
        XCTAssertEqual(item.string("title"), "又改了一次标题")
        XCTAssertTrue(p.store.library.conflicts.isEmpty)
    }

    func testTakeServerAlsoUndoesALaterChangeToTask() async throws {
        let p = try await profile()
        try await rejectArchive(p)
        await p.sync()
        p.store.correctKind(p.entry, .task)

        p.store.resolve(p.id, useLocal: false)

        XCTAssertEqual(p.entry.kind, .note, "撤掉的改类型不能留在本机")
        XCTAssertNil(p.entry.reminder)
        XCTAssertTrue(p.store.library.intents.isEmpty)
    }

    /// Mac 界面没有改标题的入口，这里直接经 `put` 构造，走的是同一条队列。
    func testKeepLocalResendsTitleAndBody() async throws {
        let p = try await profile()
        try await p.remote(["title": "另一台的标题"])
        var edited = p.entry
        edited.title = "本机标题"
        edited.bodyText = ""
        XCTAssertTrue(p.store.put(edited))
        await p.sync()
        XCTAssertNotNil(p.store.library.conflicts[p.id.wire])

        p.store.resolve(p.id, useLocal: true)
        await p.sync()

        let item = try await p.serverItem()
        XCTAssertEqual(item.string("title"), "本机标题")
        XCTAssertEqual(item.string("body_text"), "")
        XCTAssertEqual(p.entry.title, "本机标题")
        XCTAssertEqual(p.entry.bodyText, "")
    }

    func testDeletedOnServerClearsDraftAndQueue() async throws {
        let p = try await profile()
        try await rejectArchive(p)
        await p.sync()
        p.store.correctKind(p.entry, .idea)
        _ = try await p.store.api!.request("POST", "/_remote", ["id": p.id.wire, "deleted": true])
        await p.sync()
        if p.store.library.conflicts[p.id.wire] != nil {
            p.store.resolve(p.id, useLocal: true) // 删除通知还没到时点了保留本机
            await p.sync()
        }

        XCTAssertTrue(p.store.entries.isEmpty)
        XCTAssertTrue(p.store.library.intents.isEmpty)
        XCTAssertTrue(p.store.library.failedIntents.isEmpty)
        XCTAssertTrue(p.store.library.conflicts.isEmpty)
    }

    func testReminderEditWaitsForTheRecordChoiceAndSurvivesTakingServer() async throws {
        let p = try await profile(type: "task")
        try await rejectArchive(p)
        await p.sync()
        let due = Date().addingTimeInterval(86400)
        p.store.setReminder(p.entry, status: .scheduled, date: due)
        await p.sync()
        var writes = try await p.writes()
        XCTAssertEqual(writes, ["PATCH  archived"], "提醒请求等选完再发，不能覆盖冲突副本")

        p.store.resolve(p.id, useLocal: false)
        await p.sync()

        writes = try await p.writes()
        XCTAssertEqual(writes.last, "PUT /reminder remind_at,timezone")
        XCTAssertEqual(p.entry.reminder?.status, .scheduled)
        XCTAssertTrue(p.store.library.intents.isEmpty)
    }

    func testCompletionIsSentDuringTheConflictAndARejectionKeepsTheRecordDraft() async throws {
        let p = try await profile(type: "task")
        try await rejectArchive(p)
        await p.sync()
        let draft = p.store.library.conflicts[p.id.wire]
        _ = try await p.store.api!.request("POST", "/_remote", ["id": p.id.wire, "closed": true])
        p.store.setReminder(p.entry, status: .completed)
        await p.sync()

        let writes = try await p.writes()
        XCTAssertEqual(writes, ["PATCH  archived", "POST /task-status status"])
        XCTAssertEqual(p.store.library.conflicts[p.id.wire], draft, "归档的冲突副本还在")
        XCTAssertEqual(p.store.library.failedIntents.count, 1, "没发出去的完成操作仍可重试")
    }

    func testCompletionWaitsWhenTheServerDoesNotYetKnowItIsATask() async throws {
        let p = try await profile()
        try await p.remote(["type": "idea"])
        p.store.correctKind(p.entry, .task)
        p.store.setReminder(p.entry, status: .completed) // 回执到达前就点了完成
        await p.sync()
        var writes = try await p.writes()
        XCTAssertEqual(writes, ["PATCH  type"])

        p.store.resolve(p.id, useLocal: true)
        await p.sync()

        writes = try await p.writes()
        XCTAssertEqual(writes.suffix(2), ["PATCH  type", "POST /task-status status"])
        let item = try await p.serverItem()
        XCTAssertEqual(item.object("task").string("status"), "done")
        XCTAssertEqual(p.entry.reminder?.status, .completed)
    }

    func testReminderConflictDraftStillRedoes() async throws {
        let p = try await profile(type: "task")
        _ = try await p.store.api!.request("POST", "/_remote", ["id": p.id.wire, "reminder": "2027-01-05T01:00:00Z"])
        let due = Date().addingTimeInterval(86400 * 30)
        p.store.setReminder(p.entry, status: .scheduled, date: due)
        await p.sync()
        XCTAssertNotNil(p.store.library.conflicts[p.id.wire]?.reminderConflict)
        p.store.archive(p.entry) // 提醒冲突不挡记录修改
        await p.sync()
        var item = try await p.serverItem()
        XCTAssertTrue(item.flag("archived"))

        p.store.resolve(p.id, useLocal: true)
        await p.sync()

        item = try await p.serverItem()
        XCTAssertEqual(item.object("task").object("reminder").string("remind_at"), API.timestamp(due))
        XCTAssertTrue(item.flag("archived"))
        XCTAssertTrue(p.store.library.conflicts.isEmpty)
        XCTAssertTrue(p.store.library.intents.isEmpty)
    }

    func testFailedSaveLeavesDraftQueueAndEntry() async throws {
        let p = try await profile()
        try await rejectArchive(p)
        await p.sync()
        p.store.correctKind(p.entry, .idea)
        let files = FileManager.default
        let directory = p.store.directory
        let saved = directory.appendingPathComponent("library.json")
        let before = p.store.library
        let bytes = try Data(contentsOf: saved)

        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        for useLocal in [true, false] {
            p.store.resolve(p.id, useLocal: useLocal)
            XCTAssertEqual(p.store.library, before)
            XCTAssertEqual(try Data(contentsOf: saved), bytes)
        }
        XCTAssertTrue(p.store.notice?.hasPrefix("保存失败。") == true)

        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        p.store.resolve(p.id, useLocal: true)
        await p.sync()
        let item = try await p.serverItem()
        XCTAssertTrue(item.flag("archived"))
        XCTAssertEqual(item.string("type"), "idea")
    }

    func testKeptEditSurvivesRestartAndIsAppliedOnce() async throws {
        let p = try await profile()
        try await rejectArchive(p)
        await p.sync()
        p.store.correctKind(p.entry, .idea)

        let reopened = Store(directory: p.store.directory)
        reopened.credentials = p.store.credentials
        reopened.capabilities = p.store.capabilities
        reopened.resolve(p.id, useLocal: true)
        reopened.resolve(p.id, useLocal: true) // 连点两次
        XCTAssertEqual(reopened.library.intents.count, 2)

        _ = try await p.store.api!.request("POST", "/_fail", ["count": 1])
        await reopened.sync()
        XCTAssertNotNil(reopened.syncStatus)
        XCTAssertEqual(reopened.library.intents.count, 2)
        await reopened.sync()
        await reopened.sync()

        XCTAssertTrue(reopened.library.intents.isEmpty)
        XCTAssertTrue(reopened.library.failedIntents.isEmpty)
        let log = Array(try await p.log().dropFirst()) // 第一条是被拒绝的 A1
        XCTAssertEqual(log.count, 3)
        XCTAssertEqual(log[0].string("operation"), log[1].string("operation"))
        XCTAssertEqual(log[0].object("body") as NSDictionary, log[1].object("body") as NSDictionary)
        let item = try await p.serverItem()
        XCTAssertEqual(item.number("version"), 5, "两项修改各生效一次")
    }

    /// 升级前留下的冲突副本没有记下当时改了哪些字段。
    func testDraftFromOlderBuildNeverUndoesPendingEditsOrBookmark() async throws {
        let p = try await profile()
        try await rejectArchive(p)
        p.store.archive(p.entry) // 移回
        p.store.toggleBookmark(p.entry)
        await p.sync()

        let file = p.store.directory.appendingPathComponent("library.json")
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? JSON)
        fields["conflictPatches"] = nil
        try JSONSerialization.data(withJSONObject: fields).write(to: file)
        let reopened = Store(directory: p.store.directory)
        XCTAssertNil(reopened.storageError)
        reopened.credentials = p.store.credentials
        reopened.capabilities = p.store.capabilities
        reopened.resolve(p.id, useLocal: true)
        await reopened.sync()

        let item = try await p.serverItem()
        XCTAssertFalse(item.flag("archived"))
        XCTAssertTrue(item.flag("bookmarked"))
        XCTAssertTrue(reopened.library.intents.isEmpty)
        XCTAssertTrue(reopened.library.conflicts.isEmpty)
    }
}

/// 只实现这些用例用到的接口。逐字段比较版本，和契约第 5 节一致。
private final class FakeServer {
    let url: String
    private let process = Process()

    init() throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-c", Self.script]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let port = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard UInt16(port) != nil else {
            if process.isRunning { process.terminate() }
            throw ClientFailure(message: "Could not start loopback conflict fixture.")
        }
        url = "http://127.0.0.1:\(port)"
    }

    deinit {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }

    private static let script = """
    import json
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    items, versions, replies, log = {}, {}, {}, []
    fail = 0
    LWW = {"bookmarked", "read"}

    def error(status, code, details=None):
        return status, {"error": {"code": code, "message": code, "retryable": status >= 500, "details": details or {}}}

    def bump(item, fields):
        item["version"] += 1
        for name in fields:
            versions[item["id"]][name] = item["version"]

    def plan(item, remind_at, timezone):
        task = item.setdefault("task", {"status": "open"})
        old = task.get("reminder", {})
        task["reminder"] = {"id": "00000000-0000-4000-8000-000000000001", "item_id": item["id"], "status": "scheduled",
                            "version": old.get("version", 0) + 1, "remind_at": remind_at, "timezone": timezone}
        item["type"] = "task"
        return task["reminder"]

    def write(method, path, body):
        parts = path.split("?")[0].split("/")[2:]
        item = items.get(parts[1])
        action = parts[2] if len(parts) > 2 else ""
        if item is None or item.get("deleted_at"):
            return error(410, "item_deleted")
        if method == "PATCH" and not action:
            base = body.pop("base_version")
            changes = {k: v for k, v in body.items() if v != item.get(k)}
            stale = [k for k in changes if k not in LWW and versions[item["id"]].get(k, 1) > base]
            if stale:
                return error(409, "version_conflict", {"current": item})
            item.update(changes)
            if changes.get("type") == "task":
                item["task"] = {"status": "open"}
            elif "type" in changes:
                item.pop("task", None)
            if changes:
                bump(item, changes)
            return 200, item
        if method == "PUT" and action == "reminder":
            current = item.get("task", {}).get("reminder", {})
            if body["base_version"] != current.get("version", 0):
                return error(409, "version_conflict", {"current": current})
            return 200, plan(item, body["remind_at"], body["timezone"])
        if method == "POST" and action == "task-status":
            if item.get("closed") or item["type"] != "task":
                return error(409, "invalid_state")
            item["task"]["status"] = body["status"]
            return 200, item
        return error(404, "not_found")

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def reply(self, status, value):
            data = json.dumps(value).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            if self.path.startswith("/v1/sync/changes"):
                self.reply(200, {"next_cursor": "c", "changes": [], "has_more": False})
            elif self.path == "/v1/_log":
                self.reply(200, {"log": log})
            else:
                self.reply(200, items[self.path.split("/")[3]])

        def do_write(self):
            global fail
            raw = self.rfile.read(int(self.headers.get("Content-Length", 0)))
            body = json.loads(raw) if raw else {}
            if self.path == "/v1/_seed":
                item = body["item"]
                items[item["id"]], versions[item["id"]] = item, {}
                return self.reply(200, {})
            if self.path == "/v1/_fail":
                fail = body["count"]
                return self.reply(200, {})
            if self.path == "/v1/_remote":
                item = items[body["id"]]
                if body.get("deleted"):
                    item["deleted_at"] = "2026-12-20T02:00:00Z"
                elif "closed" in body:
                    item["closed"] = True
                elif "reminder" in body:
                    plan(item, body["reminder"], "Asia/Shanghai")
                else:
                    item.update(body["fields"])
                    bump(item, body["fields"])
                return self.reply(200, {})
            operation = self.headers.get("Idempotency-Key")
            log.append({"method": self.command, "path": self.path, "operation": operation, "body": dict(body)})
            if fail:
                fail -= 1
                return self.reply(*error(502, "gateway"))
            if operation not in replies:
                replies[operation] = json.loads(json.dumps(write(self.command, self.path, body)))
            self.reply(*replies[operation])

        do_POST = do_PUT = do_PATCH = do_DELETE = do_write

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    print(server.server_port, flush=True)
    server.serve_forever()
    """
}
