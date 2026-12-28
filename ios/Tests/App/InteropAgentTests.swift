#if os(iOS)
import CryptoKit
import UserNotifications
import XCTest
@testable import Fubiao

/// 三端互通里的 iPhone 一端：用应用自己的存储、同步和系统通知，照 `FUBIAO_AGENT_DIR` 里的指令一步步做，
/// 每步回报它看到的记录。不带环境变量时跳过。
///
///   python3 ios/acceptance.py interop
final class InteropAgentTests: XCTestCase {
    private final class Token: SyncCredentials, @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        func read(server: UUID, device: UUID) throws -> String? { lock.withLock { value } }
        func save(_ token: String, server: UUID, device: UUID) throws { lock.withLock { value = token } }
        func remove(server: UUID, device: UUID) throws { lock.withLock { value = nil } }
    }

    private actor ReportingTransport: SyncTransport {
        private let http = HTTPSyncTransport()
        private(set) var recentWrites: [String] = []

        func send(_ request: URLRequest) async throws -> (Data, Int) {
            let reply = try await exchange(request)
            return (reply.data, reply.status)
        }

        func exchange(_ request: URLRequest) async throws -> (data: Data, status: Int, retryAfter: Int?) {
            let reply = try await http.exchange(request)
            if let method = request.httpMethod, method != "GET" {
                let body = reply.status >= 400 ? (try? JSONSerialization.jsonObject(with: reply.data)) as? [String: Any] : nil
                let code = (body?["error"] as? [String: Any])?["code"] as? String
                recentWrites = Array((recentWrites + ["\(method) \(reply.status) " + (code ?? "")]).suffix(10))
            }
            return reply
        }

        func download(_ request: URLRequest, to destination: URL) async throws -> Int {
            try await http.download(request, to: destination)
        }
    }

    private struct Phone {
        let store: SQLiteInboxStore
        let sync: InboxSyncService
        let media: InboxMediaService
        let transport: ReportingTransport
        static let prefix = "interop."
    }

    func testFollowCommands() async throws {
        guard let folder = ProcessInfo.processInfo.environment["FUBIAO_AGENT_DIR"] else {
            throw XCTSkip("由 ios/acceptance.py interop 驱动")
        }
        let commands = URL(fileURLWithPath: folder)
        let root = commands.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        // 临时授权不弹窗，待发通知照样能登记和查看。
        _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .provisional])
        let store = try SQLiteInboxStore(file: root.appendingPathComponent("inbox.sqlite"),
                                         reminders: AppleReminderCenter(), notificationPrefix: Phone.prefix)
        addTeardownBlock {
            UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
            await store.close()
        }
        let transport = ReportingTransport()
        let phone = Phone(store: store,
                          sync: InboxSyncService(store: store, credential: Token(), transport: transport,
                                                 allowLoopback: true),
                          media: InboxMediaService(store: store, engine: UnavailableRecordingEngine()), transport: transport)

        var step = 1
        var waited = Date()
        while Date().timeIntervalSince(waited) < 600 {
            guard let data = try? Data(contentsOf: commands.appendingPathComponent("\(step).json")) else {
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
                    try await perform(op, command, on: phone)
                    reply = try await report(phone)
                }
            } catch {
                reply = ["error": "\(op): \(error)"]
            }
            try JSONSerialization.data(withJSONObject: reply)
                .write(to: commands.appendingPathComponent("\(step).out"), options: .atomic)
            if op == "quit" { return }
            step += 1
            waited = Date()
        }
        XCTFail("十分钟没等到下一条指令")
    }

    private func perform(_ op: String, _ command: [String: Any], on phone: Phone) async throws {
        func string(_ key: String) throws -> String { try XCTUnwrap(command[key] as? String) }
        func item() async throws -> InboxItem {
            let id = try XCTUnwrap(UUID(uuidString: string("id")))
            let snapshot = try await phone.store.load()
            return try XCTUnwrap((snapshot.items + snapshot.archived).first { $0.id == id }, "本机没有这条记录")
        }
        switch op {
        case "pair":
            let preview = try await phone.sync.previewPairing(address: string("url"), code: string("code"))
            _ = try await phone.sync.confirmPairing(preview, deviceName: "互通 iPhone", enableReminders: true)
            _ = try await phone.sync.setAuthorization(.allowStorageOnly)
        case "sync":
            _ = try await phone.sync.syncNow()
        case "capture":
            var attachments: [InboxAttachment] = []
            for path in command["files"] as? [String] ?? [] {
                let url = URL(fileURLWithPath: path)
                let kind: InboxAttachmentKind = url.pathExtension == "png" ? .image : .file
                attachments.append(try await phone.media.importFile(url, id: UUID(), kind: kind,
                                                                    filename: nil, mimeType: nil))
            }
            _ = try await phone.store.apply(.capture(id: XCTUnwrap(UUID(uuidString: string("id"))),
                                                     draft: .init(text: string("text"), attachments: attachments)),
                                            undoWindow: 0)
        case "edit":
            _ = try await phone.store.apply(.edit(item: item(), text: string("text")), undoWindow: 0)
        case "delete":
            _ = try await phone.store.delete(item(), removeExternalCopies: false, undoWindow: 0)
        case "resolve":
            let id = try XCTUnwrap(UUID(uuidString: string("id")))
            let status = try await phone.sync.status()
            let conflict = try XCTUnwrap(status.conflicts.first { $0.itemID == id }, "没有这条的冲突")
            _ = try await phone.sync.resolve(conflict, choosing: command["mine"] as? Bool == true ? .keepLocal : .keepServer)
        default:
            throw NSError(domain: "不认识的指令", code: 1)
        }
    }

    private func report(_ phone: Phone) async throws -> [String: Any] {
        // 提醒登记在存储自己的任务里做，先让它跑完再看系统里实际挂着什么。
        let snapshot = try await phone.store.reconcileReminders()
        let status = try await phone.sync.status()
        var records: [[String: Any]] = []
        for item in snapshot.items + snapshot.archived {
            var files: [[String: Any]] = []
            for attachment in item.attachments {
                let bytes = try Data(contentsOf: await phone.sync.attachmentFile(attachment))
                files.append(["id": attachment.id.uuidString.lowercased(),
                              "sha256": SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()])
            }
            records.append(["id": item.id.uuidString.lowercased(), "body": item.text,
                            "done": item.completedAt != nil || item.taskStatus == "done", "attachments": files])
        }
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
        return ["records": records, "pending": status.pending.count,
                "pendingStates": status.pending.map {
                    ["id": $0.itemID.uuidString.lowercased(), "intent": $0.intent, "state": String(describing: $0.state)]
                },
                "block": status.block.map { String(describing: $0) } ?? "",
                "writes": await phone.transport.recentWrites,
                "conflicts": status.conflicts.map { ["id": $0.itemID.uuidString.lowercased(), "local": $0.localText,
                                                     "server": $0.serverText ?? "", "deleted": $0.serverDeleted] },
                "reminders": pending.map(\.identifier).filter { $0.hasPrefix(Phone.prefix) }]
    }
}
#endif
