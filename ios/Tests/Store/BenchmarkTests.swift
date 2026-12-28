import XCTest
@testable import Fubiao

/// Timings on a synthetic library. Run with ios/Tests/bench.sh; skipped in the ordinary suite.
final class BenchmarkTests: XCTestCase {
    private var root: URL!
    private var file: URL { root.appendingPathComponent("inbox.sqlite") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func open() throws -> SQLiteInboxStore {
        let store = try SQLiteInboxStore(file: file, reminders: UploadReminders(), notificationPrefix: "bench.")
        addTeardownBlock { await store.close() }
        return store
    }

    private static let text = String(repeating: "交接单只留未闭环的事项，写清负责人和下一步。", count: 12)

    private static func remote(_ index: Int, _ id: UUID) throws -> RemoteItem {
        let json: [String: Any] = [
            "id": id.uuidString, "version": 1, "type": "article", "title": "合成记录 \(index)",
            "body_text": text, "raw_text": text, "captured_at": "2026-12-20T02:00:00Z", "archived": index % 10 == 0,
            "bookmarked": false, "read": index % 3 != 0, "processing_policy": "storage_only_v1",
            "source": ["kind": "web", "url": "https://example.com/\(index)", "site_name": "手记"],
            "extraction": ["state": "succeeded", "coverage": "full"],
            "analysis": ["one_line": "只交接未闭环事项", "summary": String(text.prefix(200)),
                         "key_points": ["写负责人", "写下一步", "隔天复查"]]
        ]
        return try SyncWire.decoder().decode(RemoteItem.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// Written straight into the tables: seeding through the store would take longer than the measurements.
    private func seed(_ count: Int) throws {
        _ = try open()  // creates the schema
        let db = try SQLite(file: file)
        let encoder = JSONEncoder()
        let paragraphs = (0..<8).map {
            ["id": "p\($0)", "index": $0, "section_index": 0, "kind": "text", "text": Self.text] as [String: Any]
        }
        try db.transaction {
            for index in 0..<count {
                let id = UUID(), at = 1_700_000_000.0 + Double(index)
                let value = try Self.remote(index, id)
                let row = StoredItem(id: id, createdAt: Date(timeIntervalSince1970: at), kind: .article, text: Self.text,
                                     reminderState: .none, revision: 1, remote: value.details)
                try db.exec("INSERT INTO items VALUES(?,?,?)", [
                    .text(id.uuidString), .number(at), .blob(try encoder.encode(row))
                ])
                try db.exec("INSERT INTO sync_items VALUES(?,?,0)", [.text(id.uuidString), .blob(try encoder.encode(value))])
                if index % 5 == 0 {  // records whose original text was opened
                    let snapshot: [String: Any] = ["id": UUID().uuidString, "item_id": id.uuidString, "coverage": "full",
                                                   "paragraphs": paragraphs]
                    let decoded = try SyncWire.decoder().decode(RemoteSnapshot.self,
                                                                from: JSONSerialization.data(withJSONObject: snapshot))
                    try db.exec("INSERT INTO cache VALUES('snapshot',?,?,0,?)", [
                        .text(UUID().uuidString), .text(id.uuidString), .blob(try encoder.encode(decoded))
                    ])
                }
            }
        }
    }

    private static func page(_ count: Int) throws -> RemotePage {
        let changes: [[String: Any]] = try (0..<count).map { index in
            let id = UUID()
            let data = try JSONSerialization.data(withJSONObject: [
                "id": id.uuidString, "version": 1, "type": "article", "body_text": text, "captured_at": "2026-12-21T02:00:00Z",
                "processing_policy": "storage_only_v1"
            ])
            return ["entity_type": "item", "entity_id": id.uuidString, "op": "upsert",
                    "data": try JSONSerialization.jsonObject(with: data)]
        }
        let body: [String: Any] = ["changes": changes, "next_cursor": "next", "has_more": false]
        return try SyncWire.decoder().decode(RemotePage.self, from: JSONSerialization.data(withJSONObject: body))
    }

    private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return Double(info.phys_footprint) / 1_048_576
    }

    /// Median of `runs`, in milliseconds.
    private func time(_ runs: Int = 5, _ body: () async throws -> Void) async rethrows -> Double {
        var values: [Double] = []
        for _ in 0..<runs {
            let start = DispatchTime.now().uptimeNanoseconds
            try await body()
            values.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        return values.sorted()[values.count / 2]
    }

    func testMeasure() async throws {
        guard let count = ProcessInfo.processInfo.environment["FUBIAO_BENCH"].flatMap(Int.init) else {
            throw XCTSkip("run ios/Tests/bench.sh")
        }
        try seed(count)
        let before = Self.footprint()
        let opening = try await time { _ = try await open().load() }
        let store = try open()
        var held = try await store.load()
        let memory = Self.footprint() - before
        let snapshot = try await time { held = try await store.snapshot() }
        XCTAssertEqual(held.items.count + held.archived.count, count)
        let rare = try await time { _ = try await store.search("合成记录 \(count - 1)") }
        let common = try await time { _ = try await store.search("负责人") }
        let missing = try await time { _ = try await store.search("不存在的词") }
        var index = 0
        let draft = try await time { index += 1; try await store.saveDraft(.init(text: "草稿 \(index)")) }
        let capture = try await time { _ = try await store.apply(.capture(id: UUID(), draft: .init(text: "收下"))) }
        var pages = try (0..<3).map { _ in try Self.page(100) }
        let apply = try await time(3) { try await store.applySyncPage(pages.removeFirst()) }
        let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int ?? 0
        print(String(format: "BENCH %6d | open %7.1f | snapshot %7.1f | search rare %7.1f common %7.1f none %7.1f | " +
                     "draft %5.1f | capture %7.1f | page100 %7.1f | memory %6.1f MB | file %5.1f MB",
                     count, opening, snapshot, rare, common, missing, draft, capture, apply, memory,
                     Double(size) / 1_048_576))
    }
}
