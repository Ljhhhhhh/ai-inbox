import XCTest
@testable import Fubiao

final class VoiceChoiceTests: XCTestCase {
    private var root: URL!
    private let clock = UploadClock()
    private let server = UploadServer()
    private let credentials = UploadCredentials()
    private let recording = UUID(), task = UUID(), proposalID = UUID()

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

    /// A transcribed recording from another device asking to move an existing task, which has its own suggestion.
    private func paired(targeted: Bool = true) async throws -> (SQLiteInboxStore, InboxSyncService) {
        let (store, sync) = try open()
        await server.offer("scope-a")
        let preview = try await sync.previewPairing(address: "https://isolated.invalid", code: "ABCD-1234")
        _ = try await sync.confirmPairing(preview, deviceName: "测试", enableReminders: true)
        _ = try await sync.setAuthorization(.allowStorageOnly)
        await server.seed(task, text: "周四提醒我发报价单", extra: [
            "type": "task", "title": "发报价单",
            "task": ["status": "open", "deadline_note": "周五前", "candidate": [
                "remind_at": "2030-12-31T07:00:00Z", "timezone": "Asia/Taipei", "source_text": "周四",
                "explanation": "按周四下午理解"
            ]]
        ])
        var proposal: [String: Any] = [
            "id": proposalID.uuidString, "source_item_id": recording.uuidString, "source_revision": 1, "revision": 2,
            "action": targeted ? "reschedule" : "select_target", "status": "pending", "excerpt": "改到周四十点",
            "needs_time_input": false, "before_state": ["remind_at": "2030-12-31T07:00:00Z"],
            "after_state": ["status": "open", "remind_at": "2030-12-31T02:00:00Z"],
            "candidate_targets": [["item_id": task.uuidString, "title": "发报价单", "version": 1, "reminder_version": 0]]
        ]
        if targeted { proposal["target_item_id"] = task.uuidString; proposal["target_version"] = 1; proposal["reminder_version"] = 3 }
        await server.seed(recording, text: "改到周四十点", extra: ["voice_proposals": [proposal]])
        _ = try await sync.syncNow()
        return (store, sync)
    }

    private func item(_ store: SQLiteInboxStore, _ id: UUID) async throws -> InboxItem {
        let items = try await store.load().items
        return try XCTUnwrap(items.first { $0.id == id })
    }

    private func proposal(_ store: SQLiteInboxStore) async throws -> InboxVoiceProposal {
        let source = try await item(store, recording)
        return try XCTUnwrap(source.proposals.first)
    }

    private func body(_ index: Int) async throws -> [String: Any] {
        let data = await server.actionBody(index)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testSyncedRecordsShowSuggestionAndPreview() async throws {
        let (store, _) = try await paired()
        let target = try await item(store, task)
        XCTAssertEqual(target.title, "发报价单")
        XCTAssertEqual(target.taskStatus, "open")
        XCTAssertEqual(target.deadlineNote, "周五前")
        XCTAssertEqual(target.reminderSuggestion?.sourceText, "周四")
        XCTAssertNil(target.reminderAt, "a suggestion is not a reminder")
        let preview = try await proposal(store)
        XCTAssertEqual(preview.targets.map(\.id), [task])
        XCTAssertNotNil(preview.proposedReminderAt)
        XCTAssertFalse(preview.pending)
    }

    func testOfflineApplyWaitsAndSendsExactlyThePreviewOnce() async throws {
        let (store, sync) = try await paired()
        let preview = try await proposal(store)
        await server.setOffline(true)
        try await sync.applyVoiceProposal(preview, remindAt: nil)
        try await sync.applyVoiceProposal(preview, remindAt: nil)
        let waiting = try await item(store, recording)
        XCTAssertTrue(waiting.actionQueued)
        XCTAssertEqual(waiting.proposals.map(\.pending), [true], "nothing is claimed before the server answers")
        do {
            try await sync.rejectVoiceProposal(preview)
            XCTFail("one choice at a time")
        } catch { XCTAssertEqual(error as? InboxActionError, .changed) }

        await server.setOffline(false)
        let (restartedStore, restarted) = try open()
        let status = try await restarted.syncNow()
        XCTAssertTrue(status.pending.isEmpty)
        let paths = await server.actionPaths()
        XCTAssertEqual(paths, ["/v1/voice-proposals/\(proposalID.uuidString.lowercased())/apply"])
        let sent = try await body(0)
        XCTAssertEqual(sent["proposal_revision"] as? Int, 2)
        XCTAssertEqual(sent["source_revision"] as? Int, 1)
        XCTAssertEqual(sent["base_target_version"] as? Int, 1)
        XCTAssertEqual(sent["base_reminder_version"] as? Int, 3)
        let done = try await item(restartedStore, recording)
        XCTAssertTrue(done.proposals.isEmpty)
        XCTAssertFalse(done.actionQueued)
    }

    func testRefusedChoiceKeepsTheRecordAndSaysWhy() async throws {
        let (store, sync) = try await paired()
        let preview = try await proposal(store)
        await server.refuseNextAction(409, "version_conflict")
        try await sync.applyVoiceProposal(preview, remindAt: nil)
        let after = try await item(store, recording)
        XCTAssertFalse(after.actionQueued)
        XCTAssertEqual(after.actionNotice, InboxActionError.changed.errorDescription)
        XCTAssertEqual(after.proposals.map(\.pending), [false])
        let status = try await sync.status()
        XCTAssertTrue(status.pending.isEmpty && status.conflicts.isEmpty)

        try await sync.rejectVoiceProposal(preview)
        let rejected = try await item(store, recording)
        XCTAssertTrue(rejected.proposals.isEmpty)
        XCTAssertNil(rejected.actionNotice)
    }

    func testTargetIsChosenBeforeApplying() async throws {
        let (store, sync) = try await paired(targeted: false)
        let open = try await proposal(store)
        XCTAssertNil(open.targetID)
        do {
            try await sync.applyVoiceProposal(open, remindAt: nil)
            XCTFail("no target yet")
        } catch { XCTAssertEqual(error as? InboxActionError, .changed) }
        try await sync.selectVoiceTarget(open, target: task)
        let chosen = try await proposal(store)
        XCTAssertEqual(chosen.targetID, task)
        XCTAssertEqual(chosen.revision, 3)
    }

    func testDecliningASuggestionKeepsTheTaskAndNeverAnswersANewerOne() async throws {
        let (store, sync) = try await paired()
        await server.setOffline(true)
        try await sync.dismissReminderSuggestion(itemID: task)
        var target = try await item(store, task)
        XCTAssertNil(target.reminderSuggestion)
        XCTAssertTrue(target.actionQueued)
        await server.change(task, ["task": ["status": "open", "candidate": [
            "remind_at": "2031-01-02T07:00:00Z", "timezone": "Asia/Taipei", "source_text": "下周四", "explanation": "新的时间"
        ]]])
        await server.setOffline(false)
        _ = try await sync.syncNow()
        target = try await item(store, task)
        XCTAssertEqual(target.reminderSuggestion?.sourceText, "下周四")
        XCTAssertNotNil(target.actionNotice)
        var paths = await server.actionPaths()
        XCTAssertTrue(paths.isEmpty)

        try await sync.dismissReminderSuggestion(itemID: task)
        target = try await item(store, task)
        XCTAssertNil(target.reminderSuggestion)
        XCTAssertEqual(target.taskStatus, "open")
        paths = await server.actionPaths()
        XCTAssertEqual(paths.count, 1)
    }

    func testTranscriptionRetryNeedsProcessingConsent() async throws {
        let (store, sync) = try await paired()
        do {
            try await sync.retryTranscription(itemID: recording)
            XCTFail("sends the recording out")
        } catch { XCTAssertEqual(error as? ProcessingConsentError, .required) }
        let offered = try await sync.status().processingOffer
        _ = try await sync.allowProcessing(try XCTUnwrap(offered))
        try await sync.retryTranscription(itemID: recording)
        let header = await server.policies.last { $0.0.hasSuffix("/reprocess") }
        XCTAssertEqual(header?.2, "scope-a")
        XCTAssertNil(header?.1)
        let source = try await item(store, recording)
        XCTAssertEqual(source.transcript?.state, .pending)
    }
}
