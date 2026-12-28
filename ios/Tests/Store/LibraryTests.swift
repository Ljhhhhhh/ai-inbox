import XCTest
@testable import Fubiao

final class LibraryTests: XCTestCase {
    private var root: URL!
    private let clock = UploadClock()
    private let server = UploadServer()
    private let credentials = UploadCredentials()
    private let record = UUID()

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

    private func paired(consent: Bool) async throws -> (SQLiteInboxStore, InboxSyncService) {
        let (store, sync) = try open()
        await server.offer("scope-a")
        let preview = try await sync.previewPairing(address: "https://isolated.invalid", code: "ABCD-1234")
        _ = try await sync.confirmPairing(preview, deviceName: "测试", enableReminders: true)
        _ = try await sync.setAuthorization(.allowStorageOnly)
        await server.seed(record, text: "一条记录")
        _ = try await sync.syncNow()
        if consent {
            let offer = try await sync.status().processingOffer
            _ = try await sync.allowProcessing(try XCTUnwrap(offer))
        }
        return (store, sync)
    }

    private func objects(_ data: Data) throws -> [[String: Any]] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    func testOnlineSearchKeepsTheQueryFromEmbeddingUntilProcessingIsAgreed() async throws {
        let (_, sync) = try await paired(consent: false)
        let hits = try await sync.searchOnline("夜班 C++")
        XCTAssertEqual(hits.map(\.itemID), [record])
        let offer = try await sync.status().processingOffer
        _ = try await sync.allowProcessing(try XCTUnwrap(offer))
        _ = try await sync.searchOnline("夜班")
        let queries = await server.searches
        XCTAssertTrue(queries[0].contains("mode=fulltext"))
        XCTAssertTrue(queries[0].contains("C%2B%2B"))
        XCTAssertTrue(queries[1].contains("mode=hybrid"))

        _ = try await sync.setAuthorization(.declined)
        do {
            _ = try await sync.searchOnline("夜班")
            XCTFail("nothing leaves after authorization is withdrawn")
        } catch { XCTAssertEqual(error as? InboxActionError, .notSyncing) }
        let after = await server.searches
        XCTAssertEqual(after.count, 2)
    }

    func testQuestionAskedOfflineWaitsIsSentOnceAndKeptForReading() async throws {
        let (store, sync) = try await paired(consent: true)
        await server.setOffline(true)
        let id = UUID()
        try await sync.ask(id, question: " 交接要核对什么 ", itemIDs: [record], includeKnowledge: false)
        try await sync.ask(id, question: "交接要核对什么", itemIDs: [record], includeKnowledge: false)
        var history = try await sync.questions()
        XCTAssertEqual(history.map(\.status), ["waiting"])

        let (_, restarted) = try open()
        await server.setOffline(false)
        var status = try await restarted.syncNow()
        XCTAssertTrue(status.pending.isEmpty)
        let data = await server.askedBodies()
        let sent = try objects(data)
        XCTAssertEqual(sent.first?["question"] as? String, "交接要核对什么")
        XCTAssertEqual(sent.first?["processing_scope"] as? String, "scope-a")
        XCTAssertEqual(sent.first?["item_ids"] as? [String], [record.uuidString])

        await server.answer(id, [
            "status": "succeeded", "grounded": true, "answer": "三件事[1]",
            "points": [["text": "三件事", "kind": "inference", "citations": [1]]],
            "citations": [["n": 1, "origin": "item", "item_id": record.uuidString, "title": "一条记录", "quote": "原话"]],
            "read_scope": ["note": "仅读取列出的片段"]
        ])
        _ = try await restarted.syncNow()
        history = try await store.questions()
        XCTAssertEqual(history.first?.answer, "三件事[1]")
        XCTAssertEqual(history.first?.points.map(\.isInference), [true])
        XCTAssertEqual(history.first?.citations.first?.itemID, record)

        try await restarted.retryQuestion(id)
        await server.setOffline(true)
        try await restarted.deleteQuestion(id)
        history = try await restarted.questions()
        XCTAssertTrue(history.isEmpty, "gone from view at once")
        await server.setOffline(false)
        status = try await restarted.syncNow()
        XCTAssertTrue(status.pending.isEmpty)
        let left = await server.asked.count
        XCTAssertEqual(left, 0)
    }

    func testAskingNeedsConsent() async throws {
        let (_, sync) = try await paired(consent: false)
        do {
            try await sync.ask(UUID(), question: "问", itemIDs: nil, includeKnowledge: true)
            XCTFail("a model would read the records")
        } catch { XCTAssertEqual(error as? ProcessingConsentError, .required) }
        let count = await server.asked.count
        XCTAssertEqual(count, 0)
    }

    func testKnowledgeIsWrittenOnlyFromThePreviewTheUserSaw() async throws {
        let (store, sync) = try await paired(consent: false)
        let targets = try await sync.knowledgeTargets()
        XCTAssertEqual(targets.map(\.writable), [true])
        var draft = try await sync.createDraft(UUID(), itemID: record, messageID: nil, questionID: nil, paragraphIDs: [],
                                               targets: ["obsidian"])
        XCTAssertEqual(draft.previews.map(\.contentHash), ["h1"])
        var confirmed = await server.confirmed.count
        XCTAssertEqual(confirmed, 0, "a draft writes nothing")
        draft = try await sync.updateDraft(draft, title: "改过", text: "改过的文字", targets: ["obsidian"])
        XCTAssertEqual(draft.version, 2)

        await server.makePreviewStale()
        do {
            _ = try await sync.confirmDraft(draft)
            XCTFail("the file changed since")
        } catch { XCTAssertEqual(error as? InboxActionError, .changed) }
        let data = await server.confirmedBodies()
        let sent = try objects(data)
        XCTAssertEqual(sent.first?["base_version"] as? Int, 2)
        XCTAssertEqual(sent.first?["content_hashes"] as? [String: String], ["obsidian": "h1"])

        await server.setOffline(true)
        let cached = try await sync.drafts(itemID: record)
        XCTAssertEqual(cached.map(\.text), ["改过的文字"])
        do {
            _ = try await sync.confirmDraft(draft)
            XCTFail("knowledge writes are never queued")
        } catch is URLError {}
        let status = try await sync.status()
        XCTAssertTrue(status.pending.isEmpty)
        confirmed = await server.confirmed.count
        XCTAssertEqual(confirmed, 1)

        let detail = try await store.detail(record)
        XCTAssertEqual(detail?.externalCopies, [])
    }

    func testWrittenCopiesAreListedBeforeDeleting() async throws {
        let (store, sync) = try await paired(consent: false)
        var draft = try await sync.createDraft(UUID(), itemID: record, messageID: nil, questionID: nil, paragraphIDs: [],
                                               targets: ["obsidian"])
        draft = try await sync.confirmDraft(draft)
        XCTAssertEqual(draft.status, "synced")
        var detail = try await store.detail(record)
        XCTAssertEqual(detail?.externalCopies.map(\.reference), ["核对项.md"])
        _ = try await sync.withdrawDraft(draft.id)
        detail = try await store.detail(record)
        XCTAssertEqual(detail?.externalCopies, [])
        let found = try await sync.lookupKnowledge("旧")
        XCTAssertEqual(found.map(\.title), ["旧笔记"])
        _ = try await sync.refreshDraft(draft.id)
        _ = try await sync.retryDraft(draft.id)
        let cancelled = try await sync.cancelDraft(draft.id)
        XCTAssertEqual(cancelled.status, "cancelled")
    }

    func testStoredOnlyRecordsStayOutOfQuestionsAndKnowledge() async throws {
        let (_, sync) = try await paired(consent: true)
        await server.change(record, ["processing_policy": "storage_only_v1"])
        _ = try await sync.syncNow()
        for work in [
            { try await sync.ask(UUID(), question: "问", itemIDs: [self.record], includeKnowledge: false) },
            { _ = try await sync.createDraft(UUID(), itemID: self.record, messageID: nil, questionID: nil,
                                             paragraphIDs: [], targets: ["obsidian"]) }
        ] as [() async throws -> Void] {
            do {
                try await work()
                XCTFail("stored only")
            } catch { XCTAssertEqual(error as? InboxActionError, .storedOnly) }
        }
        let asked = await server.asked.count
        let drafts = await server.drafts.count
        XCTAssertEqual(asked + drafts, 0)
    }
}
