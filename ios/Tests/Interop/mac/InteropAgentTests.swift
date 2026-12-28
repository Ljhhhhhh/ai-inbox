import CryptoKit
import XCTest
@testable import Shiye

/// 三端互通里的 Mac 一端：只用客户端的资料库和同步代码，资料放临时目录，不启动应用、不建窗口。
/// 由 `ios/acceptance.py interop` 复制进 `macos/` 的临时副本里编译和驱动。
final class InteropAgentTests: XCTestCase {
    @MainActor
    func testFollowCommands() async throws {
        let env = ProcessInfo.processInfo.environment
        let folder = URL(fileURLWithPath: try XCTUnwrap(env["FUBIAO_AGENT_DIR"]))
        let root = folder.appendingPathComponent("library", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = Store(directory: root, isolated: true)
        XCTAssertNil(store.storageError)

        var step = 1
        var waited = Date()
        while Date().timeIntervalSince(waited) < 600 {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("\(step).json")) else {
                try await Task.sleep(for: .milliseconds(100))
                continue
            }
            let command = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let op = try XCTUnwrap(command["op"] as? String)
            var reply: [String: Any]
            do {
                if op == "quit" {
                    reply = [:]
                } else {
                    try await perform(op, command, on: store)
                    reply = try await report(store)
                }
            } catch {
                reply = ["error": "\(op): \(error)"]
            }
            try JSONSerialization.data(withJSONObject: reply)
                .write(to: folder.appendingPathComponent("\(step).out"), options: .atomic)
            if op == "quit" { return }
            step += 1
            waited = Date()
        }
        XCTFail("十分钟没等到下一条指令")
    }

    private struct Failed: Error { let why: String }

    @MainActor
    private func settle(_ store: Store) async throws {
        for _ in 0..<300 where store.syncing { try await Task.sleep(for: .milliseconds(100)) }
    }

    @MainActor
    private func perform(_ op: String, _ command: [String: Any], on store: Store) async throws {
        func string(_ key: String) throws -> String { try XCTUnwrap(command[key] as? String) }
        func entry() throws -> Entry {
            let id = try XCTUnwrap(UUID(uuidString: string("id")))
            return try XCTUnwrap(store.entries.first { $0.id == id }, "本机没有这条记录")
        }
        try await settle(store)
        switch op {
        case "pair":
            await store.pair(server: try string("url"), code: try string("code"), deviceName: "互通 Mac")
            if let error = store.pairingError { throw Failed(why: error) }
            try await settle(store)
        case "sync":
            await store.sync()
            try await settle(store)
        case "delete":
            store.delete(try entry())
        default:
            throw Failed(why: "不认识的指令")
        }
    }

    @MainActor
    private func report(_ store: Store) async throws -> [String: Any] {
        try await settle(store)
        var records: [[String: Any]] = []
        for entry in store.entries {
            var files: [[String: Any]] = []
            for attachment in entry.attachments ?? [] {
                let bytes = try Data(contentsOf: await store.downloadAttachment(attachment))
                files.append(["id": attachment.id.uuidString.lowercased(),
                              "sha256": SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()])
            }
            records.append(["id": entry.id.uuidString.lowercased(), "body": entry.bodyText ?? entry.originalText,
                            "done": entry.reminder?.status == .completed || entry.taskStatus == "done",
                            "attachments": files])
        }
        return ["records": records, "pending": store.library.intents.count + store.library.failedIntents.count,
                "conflicts": store.library.conflicts.keys.map { ["id": $0.lowercased()] }]
    }
}
