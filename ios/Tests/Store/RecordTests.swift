import XCTest
@testable import Fubiao

private final class HeldSearch: @unchecked Sendable {
    var released = false  // written by the search before it returns, read after
}

final class RecordTests: XCTestCase {
    private var root: URL!
    private let clock = UploadClock()
    private let server = UploadServer()
    private let credentials = UploadCredentials()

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

    private func paired() async throws -> (SQLiteInboxStore, InboxSyncService) {
        let (store, sync) = try open()
        let preview = try await sync.previewPairing(address: "https://isolated.invalid", code: "ABCD-1234")
        _ = try await sync.confirmPairing(preview, deviceName: "测试", enableReminders: true)
        _ = try await sync.setAuthorization(.allowStorageOnly)
        return (store, sync)
    }

    /// Stored only, so words may be changed without processing consent.
    private func seed(_ id: UUID, _ text: String, _ extra: [String: Any] = [:]) async {
        await server.seed(id, text: text, extra: extra.merging(["processing_policy": "storage_only_v1"]) { old, _ in old })
    }

    private func item(_ store: SQLiteInboxStore, _ id: UUID) async throws -> InboxItem {
        let snapshot = try await store.load()
        return try XCTUnwrap((snapshot.items + snapshot.archived).first { $0.id == id })
    }

    private func patches() async throws -> [[String: Any]] {
        let data = await server.patchBodies()
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    private func capture(_ store: SQLiteInboxStore, _ text: String) async throws -> UUID {
        let id = UUID()
        _ = try await store.apply(.capture(id: id, draft: .init(text: text)))
        return id
    }

    func testDetailShowsWhatTheServerKnowsAndThePosterLeavesPrivateThingsOut() async throws {
        let (store, sync) = try await paired()
        let id = UUID()
        await seed(id, "https://example.com/a", [
            "type": "article", "title": "交接班", "note": "只给自己看", "read": false, "bookmarked": true,
            "source": ["kind": "web", "url": "https://example.com/a", "site_name": "手记", "author": "甲"],
            "processing": ["state": "idle"], "extraction": ["state": "partial", "coverage": "partial", "message": "只取到一部分"],
            "conversation": ["message_count": 2, "active_skill": "grill_me"],
            "capture_notes": [["text": "再存一次时写的"]],
            "analysis": ["coverage": "partial", "one_line": "只交接未闭环事项", "key_points": ["写负责人"],
                         "assessments": [["dimension": "clickbait", "label": "标题党", "level": "low",
                                          "level_label": "相符", "reason": "一致", "higher_is_better": false]],
                         "relations": [], "a_new_field": 1]
        ])
        _ = try await sync.syncNow()
        let found = try await store.detail(id)
        let detail = try XCTUnwrap(found)
        XCTAssertTrue(detail.synced)
        XCTAssertEqual(detail.title, "交接班")
        XCTAssertEqual(detail.source?.url?.absoluteString, "https://example.com/a")
        XCTAssertNil(detail.processing)
        XCTAssertEqual(detail.extraction?.coverage, "partial")
        XCTAssertEqual(detail.analysis?.assessments.map(\.levelLabel), ["相符"])
        XCTAssertEqual(detail.captureNotes, ["再存一次时写的"])
        XCTAssertEqual(detail.activeSkill, "grill_me")
        XCTAssertTrue(detail.item.unread && detail.item.bookmarked)
        XCTAssertEqual(detail.poster.oneLine, "只交接未闭环事项")
        XCTAssertFalse("\(detail.poster)".contains("只给自己看"))
        XCTAssertFalse("\(detail.poster)".contains("标题党"))

        await server.setOffline(true)
        try await store.setRead(id, true)
        try await store.setRead(id, true)
        let offline = try await item(store, id)
        XCTAssertEqual(offline.read, true)
        XCTAssertFalse(offline.unread)
        await server.setOffline(false)
        _ = try await sync.syncNow()
        let sent = try await patches()
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?["read"] as? Bool, true)
        XCTAssertNil(sent.first?["body_text"])
        let after = try await item(store, id)
        XCTAssertEqual(after.read, true)
    }

    func testDetailKeepsTheCapturedWordsAndTellsWhenTheSummaryIsOld() async throws {
        let (store, sync) = try await paired()
        await server.setOffline(true)
        let mine = try await capture(store, "原话")
        _ = try await store.apply(.edit(item: try await item(store, mine), text: "改过的正文"), undoWindow: 4)
        let unsent = try await store.detail(mine)
        XCTAssertEqual(unsent?.originalText, "原话")
        XCTAssertEqual(unsent?.item.text, "改过的正文")
        XCTAssertNil(unsent?.reminderHistory)
        XCTAssertNil(unsent?.otherDeviceRings)

        await server.setOffline(false)
        let id = UUID()
        let old = UUID().uuidString, new = UUID().uuidString
        await seed(id, "整理过的正文", ["raw_text": "收下时的原话", "extraction": ["state": "succeeded", "snapshot_id": new],
                                   "analysis": ["snapshot_id": old, "one_line": "旧提炼"]])
        _ = try await sync.syncNow()
        var detail = try await store.detail(id)
        XCTAssertEqual(detail?.originalText, "收下时的原话")
        XCTAssertEqual(detail?.analysisStale, true)
        await server.change(id, ["analysis": ["snapshot_id": new, "one_line": "新提炼"]])
        _ = try await sync.syncNow()
        detail = try await store.detail(id)
        XCTAssertEqual(detail?.analysisStale, false)
    }

    func testReminderHistoryAndOtherDevicesAreUnknownUntilTheServerSays() async throws {
        let (store, sync) = try await paired()
        let id = UUID(), other = UUID().uuidString
        var reminder: [String: Any] = [
            "id": UUID().uuidString, "item_id": id.uuidString, "version": 2, "plan_version": 2, "status": "scheduled",
            "remind_at": "2031-01-02T07:00:00Z"
        ]
        func publish() async throws -> RecordDetail? {
            await server.change(id, ["type": "task", "task": ["status": "open", "reminder": reminder]])
            _ = try await sync.syncNow()
            return try await store.detail(id)
        }
        await seed(id, "发报价单")
        var detail = try await publish()
        XCTAssertNil(detail?.reminderHistory)
        XCTAssertNil(detail?.otherDeviceRings)

        reminder["history"] = [["action": "confirmed", "remind_at": "2031-01-01T07:00:00Z", "device_id": other,
                                "at": "2026-12-20T00:00:00Z"],
                               ["action": "rescheduled", "remind_at": "2031-01-02T07:00:00Z", "device_id": NSNull(),
                                "at": "2026-12-21T00:00:00Z"]]
        // A report about the previous time says nothing about this one.
        reminder["deliveries"] = [["device_id": other, "plan_version": 1, "state": "registered"]]
        detail = try await publish()
        XCTAssertEqual(detail?.reminderHistory?.map(\.action), ["confirmed", "rescheduled"])
        XCTAssertEqual(detail?.reminderHistory?.first?.deviceID?.uuidString, other)
        XCTAssertNil(detail?.otherDeviceRings)

        reminder["deliveries"] = [["device_id": other, "plan_version": 2, "state": "permission_denied"]]
        detail = try await publish()
        XCTAssertEqual(detail?.otherDeviceRings, false)
        reminder["deliveries"] = [["device_id": other, "plan_version": 2, "state": "registered"]]
        detail = try await publish()
        XCTAssertEqual(detail?.otherDeviceRings, true)

        // A time changed here and not sent yet: what others registered is for the old one.
        await server.setOffline(true)
        _ = try await store.apply(.reschedule(item: try await item(store, id), date: clock.read().addingTimeInterval(3600)),
                                  undoWindow: 4)
        let moved = try await store.detail(id)
        XCTAssertNil(moved?.otherDeviceRings)
    }

    func testTitleLengthIsCountedTheWayTheServerCountsIt() async throws {
        let (store, _) = try open()
        let id = try await capture(store, "一条记录")
        let family = "👨‍👩‍👧‍👦"   // one character to Swift, seven to the server
        do {
            _ = try await store.edit(try await item(store, id), .title(String(repeating: family, count: 72)), undoWindow: 4)
            XCTFail("504 scalars must not be accepted")
        } catch {}
        _ = try await store.edit(try await item(store, id), .title(String(repeating: family, count: 71) + "一二三"),
                                 undoWindow: 4)
        let title = try await item(store, id).title
        XCTAssertEqual(title?.unicodeScalars.count, 500)
    }

    func testCapturingDoesNotWaitForASearchOfALargeLibrary() async throws {
        let (store, _) = try open()
        for index in 0..<500 {
            try await store.acceptShare(id: UUID(), draft: .init(text: "合成记录 \(index)"), capturedAt: clock.read())
        }
        let (held, holding) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let outcome = HeldSearch()
        await store.searcher.onFirstRecord {
            holding.yield()
            outcome.released = release.wait(timeout: .now() + 20) == .success
        }
        let search = Task { try await store.search("合成记录") }
        for await _ in held { break }
        // The search is stopped half way with its read open.
        let added = try await capture(store, "合成记录 检索中收下")
        try await store.saveDraft(.init(text: "检索中写的草稿"))
        let after = try await store.load()
        release.signal()
        let hits = try await search.value
        XCTAssertTrue(outcome.released, "capture waited for the search")
        XCTAssertEqual(after.items.count, 501)
        XCTAssertEqual(after.draft.text, "检索中写的草稿")
        XCTAssertEqual(hits.count, 500)
        XCTAssertFalse(hits.contains { $0.itemID == added })
        let again = try await store.search("检索中收下")
        XCTAssertEqual(again.map(\.itemID), [added])
    }

    func testChineseWordsAndAccentedWordsAreStillFound() async throws {
        let (store, _) = try open()
        let id = try await capture(store, "交接单只留未闭环的事项，Café Meeting ＡＢＣ")
        for query in ["未闭环", "闭环 交接单", "cafe", "MEETING 事项", "事项，Café"] {
            let hits = try await store.search(query)
            XCTAssertEqual(hits.map(\.itemID), [id], query)
        }
        for query in ["未闭合", "交接单 不存在", "闭 环未"] {
            let hits = try await store.search(query)
            XCTAssertTrue(hits.isEmpty, query)
        }
    }

    func testAChangedRecordIsReadAgainAndADeletedOneIsForgotten() async throws {
        let (store, _) = try open()
        let id = try await capture(store, "第一版")
        let first = try await item(store, id)
        _ = try await store.apply(.edit(item: first, text: "第二版"), undoWindow: 4)
        let edited = try await item(store, id)
        XCTAssertEqual(edited.text, "第二版")
        _ = try await store.delete(edited, removeExternalCopies: false, undoWindow: 4)
        let after = try await store.load()
        XCTAssertTrue(after.items.isEmpty)
    }

    func testAServerWithoutReadStateIsNeverSentOne() async throws {
        let (store, sync) = try await paired()
        let id = UUID()
        await seed(id, "旧服务端", ["type": "article"])
        _ = try await sync.syncNow()
        try await store.setRead(id, false)
        try await store.saveReadPosition(id, paragraph: "p1")
        _ = try await sync.syncNow()
        let value = try await item(store, id)
        XCTAssertNil(value.read)
        XCTAssertFalse(value.unread)
        let sent = try await patches()
        XCTAssertTrue(sent.isEmpty)
    }

    func testOfflineEditsShowAtOnceSurviveARestartAndAreSentOnce() async throws {
        let (store, sync) = try await paired()
        let id = UUID()
        await seed(id, "原文", ["type": "idea", "title": "旧标题", "bookmarked": false])
        _ = try await sync.syncNow()
        await server.setOffline(true)
        for edit in [RecordEdit.title("新标题"), .note("补一句"), .bookmarked(true), .archived(true)] {
            let current = try await item(store, id)
            _ = try await store.edit(current, edit, undoWindow: 4)
        }
        clock.advance(30)
        let (reopened, next) = try open()
        _ = try await next.syncNow()
        var value = try await item(reopened, id)
        XCTAssertEqual(value.title, "新标题")
        XCTAssertEqual(value.shareNote, "补一句")
        XCTAssertTrue(value.bookmarked && value.archived)
        let snapshot = try await reopened.load()
        XCTAssertTrue(snapshot.items.isEmpty)
        XCTAssertEqual(snapshot.archived.map(\.id), [id])

        await server.setOffline(false)
        let status = try await next.syncNow()
        XCTAssertTrue(status.pending.isEmpty && status.conflicts.isEmpty)
        let sent = try await patches()
        XCTAssertEqual(sent.map { Set($0.keys).subtracting(["base_version"]) },
                       [["title"], ["note"], ["bookmarked"], ["archived"]])
        value = try await item(reopened, id)
        XCTAssertEqual(value.title, "新标题")
        XCTAssertTrue(value.archived)
    }

    func testUndoneEditIsNeverSent() async throws {
        let (store, sync) = try await paired()
        let id = UUID()
        await seed(id, "原文", ["title": "旧标题"])
        _ = try await sync.syncNow()
        let current = try await item(store, id)
        let receipt = try await store.edit(current, .title("手滑"), undoWindow: 4)
        do {
            _ = try await store.edit(current, .note("旧页面"), undoWindow: 4)
            XCTFail("that page is out of date")
        } catch {}
        let undone = try await store.undo(try XCTUnwrap(receipt.undoID))
        XCTAssertEqual(undone.items.first?.title, "旧标题")
        clock.advance(30)
        _ = try await sync.syncNow()
        let sent = try await patches()
        XCTAssertTrue(sent.isEmpty)
    }

    func testDroppingATaskRemovesItsReminderHere() async throws {
        let (store, sync) = try await paired()
        let id = UUID()
        await seed(id, "发报价单", ["type": "task", "task": ["status": "open", "reminder": [
            "id": UUID().uuidString, "item_id": id.uuidString, "version": 1, "plan_version": 1, "status": "scheduled",
            "remind_at": "2031-01-02T07:00:00Z"
        ]]])
        _ = try await sync.syncNow()
        var current = try await item(store, id)
        XCTAssertNotNil(current.reminderAt)
        _ = try await store.edit(current, .taskStatus("dropped"), undoWindow: 4)
        current = try await item(store, id)
        XCTAssertEqual(current.taskStatus, "dropped")
        XCTAssertNil(current.reminderAt)
        clock.advance(30)
        _ = try await sync.syncNow()
        let paths = await server.actionPaths()
        XCTAssertEqual(paths.last, "/v1/items/\(id.uuidString.lowercased())/task-status")
    }

    func testDeletingWaitsForTheUndoTimeAndCanBeTakenBack() async throws {
        let (store, sync) = try await paired()
        let id = UUID()
        await seed(id, "要删的")
        _ = try await sync.syncNow()
        var current = try await item(store, id)
        var receipt = try await store.delete(current, removeExternalCopies: false, undoWindow: 4)
        XCTAssertTrue(receipt.snapshot.items.isEmpty)
        let hidden = try await store.detail(id)
        XCTAssertNil(hidden)
        _ = try await sync.syncNow()
        var removals = await server.removals
        XCTAssertTrue(removals.isEmpty, "nothing is sent while it can be undone")
        await server.change(id, ["title": "别处改了标题"])
        _ = try await sync.syncNow()
        let stillHidden = try await store.load()
        XCTAssertTrue(stillHidden.items.isEmpty, "a pull does not bring it back")
        let restored = try await store.undo(try XCTUnwrap(receipt.undoID))
        XCTAssertEqual(restored.items.map(\.id), [id])

        current = try await item(store, id)
        receipt = try await store.delete(current, removeExternalCopies: true, undoWindow: 4)
        clock.advance(30)
        let status = try await sync.syncNow()
        XCTAssertTrue(status.pending.isEmpty && status.conflicts.isEmpty)
        removals = await server.removals
        XCTAssertEqual(removals, [id.uuidString.lowercased() + "?remove_external_copies=true"])
        let gone = try await store.load()
        XCTAssertTrue(gone.items.isEmpty)
    }

    func testDeletingBeforeTheFirstUploadSendsNothing() async throws {
        let (store, sync) = try await paired()
        let id = try await capture(store, "刚记下就删")
        let current = try await item(store, id)
        _ = try await store.delete(current, removeExternalCopies: false, undoWindow: 4)
        clock.advance(30)
        let status = try await sync.syncNow()
        XCTAssertTrue(status.pending.isEmpty)
        let captures = await server.captures
        let removals = await server.removals
        XCTAssertTrue(captures.isEmpty && removals.isEmpty)
    }

    func testDeletedElsewhereKeepsOnlyWhatWasWrittenHere() async throws {
        let (store, sync) = try await paired()
        let read = UUID(), titled = UUID()
        await seed(read, "只看过", ["read": false])
        await seed(titled, "改过标题")
        _ = try await sync.syncNow()
        await server.setOffline(true)
        try await store.setRead(read, true)
        let current = try await item(store, titled)
        _ = try await store.edit(current, .title("我写的标题"), undoWindow: 4)
        clock.advance(30)
        await server.delete(read)
        await server.delete(titled)
        await server.setOffline(false)
        // The deletion is learned before anything is pushed again.
        _ = try await sync.syncNow()
        let status = try await sync.syncNow()
        XCTAssertEqual(status.conflicts.map(\.itemID), [titled])
        XCTAssertEqual(status.pending.map(\.itemID), [titled])
        _ = try await sync.resolve(try XCTUnwrap(status.conflicts.first), choosing: .keepLocal)
        let snapshot = try await store.load()
        XCTAssertEqual(snapshot.items.map(\.title), ["我写的标题"])
    }

    func testTitleChangedInTwoPlacesIsDecidedByTheUser() async throws {
        let (store, sync) = try await paired()
        let id = UUID()
        await seed(id, "原文", ["title": "旧标题"])
        _ = try await sync.syncNow()
        let current = try await item(store, id)
        _ = try await store.edit(current, .title("本机标题"), undoWindow: 4)
        clock.advance(30)
        await server.change(id, ["title": "电脑上的标题"])
        await server.refuseNextAction(409, "version_conflict")
        let status = try await sync.syncNow()
        let conflict = try XCTUnwrap(status.conflicts.first)
        XCTAssertEqual(conflict.field, "title")
        XCTAssertEqual(conflict.localText, "本机标题")
        XCTAssertEqual(conflict.serverText, "电脑上的标题")
        let shown = try await item(store, id)
        XCTAssertEqual(shown.title, "本机标题")

        let resolved = try await sync.resolve(conflict, choosing: .keepLocal)
        XCTAssertTrue(resolved.conflicts.isEmpty && resolved.pending.isEmpty)
        let sent = try await patches()
        XCTAssertEqual(sent.last?["title"] as? String, "本机标题")
        XCTAssertEqual(sent.last?["base_version"] as? Int, 2)
    }

    func testRefusedArchiveIsDroppedAndSaysWhy() async throws {
        let (store, sync) = try await paired()
        let id = UUID()
        await seed(id, "原文")
        _ = try await sync.syncNow()
        let current = try await item(store, id)
        _ = try await store.edit(current, .archived(true), undoWindow: 4)
        clock.advance(30)
        await server.refuseNextAction(409, "version_conflict")
        let status = try await sync.syncNow()
        XCTAssertTrue(status.pending.isEmpty && status.conflicts.isEmpty)
        let after = try await item(store, id)
        XCTAssertFalse(after.archived)
        XCTAssertNotNil(after.actionNotice)
    }

    func testSearchReadsEverythingKeptHereAndRemembersQueries() async throws {
        let (store, sync) = try await paired()
        let id = UUID()
        await seed(id, "夜班交接表", [
            "title": "交接", "archived": true, "analysis": ["one_line": "只写未闭环事项", "key_points": ["写明复查人"]]
        ])
        _ = try await sync.syncNow()
        _ = try await capture(store, "供应商打样反馈")
        var hits = try await store.search("夜班 复查")
        XCTAssertEqual(hits.map(\.itemID), [id])
        XCTAssertEqual(hits.first?.archived, true)
        hits = try await store.search("复查")
        XCTAssertEqual(hits.first?.field, "analysis")
        hits = try await store.search("打样")
        XCTAssertEqual(hits.first?.field, "body", "nothing has given it a title yet")
        hits = try await store.search("夜班 打样")
        XCTAssertTrue(hits.isEmpty)

        try await store.addRecentSearch("夜班")
        try await store.addRecentSearch("打样")
        try await store.addRecentSearch("夜班")
        var recent = try await store.recentSearches()
        XCTAssertEqual(recent, ["夜班", "打样"])
        try await store.clearRecentSearches()
        recent = try await store.recentSearches()
        XCTAssertTrue(recent.isEmpty)
    }
}
