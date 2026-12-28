import SQLite3
import XCTest
@testable import Fubiao

final class ConversationTests: XCTestCase {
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

    /// A record made on another device, synced here, with processing agreed unless asked otherwise.
    private func paired(consent: Bool = true, extra: [String: Any] = [:]) async throws -> (SQLiteInboxStore, InboxSyncService) {
        let (store, sync) = try open()
        await server.offer("scope-a")
        let preview = try await sync.previewPairing(address: "https://isolated.invalid", code: "ABCD-1234")
        _ = try await sync.confirmPairing(preview, deviceName: "测试", enableReminders: true)
        _ = try await sync.setAuthorization(.allowStorageOnly)
        await server.seed(record, text: "一个想法", extra: extra)
        _ = try await sync.syncNow()
        if consent {
            let offer = try await sync.status().processingOffer
            _ = try await sync.allowProcessing(try XCTUnwrap(offer))
        }
        return (store, sync)
    }

    private func posts() async throws -> [[String: Any]] {
        let data = await server.postBodies()
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    private func expect<E: Error & Equatable>(_ expected: E, _ work: () async throws -> Void) async {
        do {
            try await work()
            XCTFail("expected \(expected)")
        } catch { XCTAssertEqual(error as? E, expected) }
    }

    func testRefreshBringsOriginalTextAndConversationForOfflineReading() async throws {
        let snapshot = UUID()
        let (store, sync) = try await paired(consent: false, extra: [
            "snapshot": snapshot.uuidString, "conversation": ["message_count": 2],
            "extraction": ["state": "succeeded", "snapshot_id": snapshot.uuidString]
        ])
        let question = UUID(), answer = UUID()
        await server.say(record, question, role: "user", text: "帮我理一下")
        await server.say(record, answer, role: "assistant", text: "结论", extra: [
            "kind": "conclusion", "structured": ["risks": ["时间不够"], "decision": "先做一周", "next_question": "谁复查"],
            "citations": [["paragraph_id": "p1", "item_id": record.uuidString, "title": "想法", "quote": "原文段落"]]
        ])
        try await sync.refresh(record)
        await server.setOffline(true)
        let found = try await store.detail(record)
        XCTAssertEqual(found?.snapshot?.paragraphs.map(\.text), ["原文段落"])
        let messages = try await sync.messages(record)
        XCTAssertEqual(messages.map(\.text), ["帮我理一下", "结论"])
        XCTAssertEqual(messages.last?.conclusion?.risks, ["时间不够"])
        XCTAssertEqual(messages.last?.conclusion?.decision, "先做一周")
        XCTAssertEqual(messages.last?.citations.map(\.paragraphID), ["p1"])
        let hits = try await store.search("结论")
        XCTAssertEqual(hits.first?.field, "message")
    }

    func testMessageWrittenOfflineIsSentOnceAndTheReplyArrivesBySync() async throws {
        let (_, sync) = try await paired()
        await server.setOffline(true)
        let message = OutgoingMessage(itemID: record, text: "接班的是谁")
        try await sync.send(message)
        try await sync.send(message)
        var shown = try await sync.messages(record)
        XCTAssertEqual(shown.map(\.status), ["waiting", "waiting"])
        XCTAssertEqual(shown.map(\.fromUser), [true, false])
        await expect(InboxActionError.replying) { try await sync.send(.init(itemID: self.record, text: "再问")) }

        let (_, restarted) = try open()
        await server.setOffline(false)
        let status = try await restarted.syncNow()
        XCTAssertTrue(status.pending.isEmpty)
        let sent = try await posts()
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?["processing_scope"] as? String, "scope-a")
        XCTAssertEqual(sent.first?["id"] as? String, message.id.uuidString)

        await server.say(record, message.replyID, role: "assistant", text: "夜班班长")
        _ = try await restarted.syncNow()
        shown = try await restarted.messages(record)
        XCTAssertEqual(shown.map(\.text), ["接班的是谁", "夜班班长"])
        XCTAssertEqual(shown.map(\.status), ["succeeded", "succeeded"])
    }

    func testNothingIsSentWithoutConsentOrForAStoredOnlyRecord() async throws {
        let (_, sync) = try await paired(consent: false)
        await expect(ProcessingConsentError.required) { try await sync.send(.init(itemID: self.record, text: "问")) }
        await expect(ProcessingConsentError.required) { try await sync.reprocess(self.record, stage: "analyze") }
        await expect(ProcessingConsentError.required) {
            try await sync.supplementContent(self.record, title: nil, text: "正文", partial: false)
        }
        let offer = try await sync.status().processingOffer
        _ = try await sync.allowProcessing(try XCTUnwrap(offer))
        await server.change(record, ["processing_policy": "storage_only_v1"])
        _ = try await sync.syncNow()
        await expect(InboxActionError.storedOnly) { try await sync.send(.init(itemID: self.record, text: "问")) }
        await expect(InboxActionError.storedOnly) { try await sync.startSkill("think", itemID: self.record) }
        let sent = try await posts()
        XCTAssertTrue(sent.isEmpty)
        let shown = try await sync.messages(record)
        XCTAssertTrue(shown.isEmpty)
    }

    func testStoppingBeforeAndAfterSending() async throws {
        let (_, sync) = try await paired()
        await server.setOffline(true)
        let early = OutgoingMessage(itemID: record, text: "先别发")
        try await sync.send(early)
        try await sync.stop(replyID: early.replyID, itemID: record)
        var shown = try await sync.messages(record)
        XCTAssertTrue(shown.isEmpty)

        await server.setOffline(false)
        let late = OutgoingMessage(itemID: record, text: "已经发出")
        try await sync.send(late)
        try await sync.stop(replyID: late.replyID, itemID: record)
        shown = try await sync.messages(record)
        XCTAssertEqual(shown.last?.status, "cancelled")
        let sent = try await posts()
        XCTAssertEqual(sent.map { $0["text"] as? String }, ["已经发出"])

        try await sync.retry(replyID: late.replyID, itemID: record)
        let paths = await server.actionPaths()
        XCTAssertEqual(paths.map { String($0.split(separator: "/").last!) }, ["cancel", "retry"])
    }

    func testRefusedMessageKeepsTheWordsAndDoesNotBlockTheRecord() async throws {
        let (store, sync) = try await paired()
        await server.refuseNextAction(409, "invalid_state")
        let message = OutgoingMessage(itemID: record, text: "别丢了我")
        try await sync.send(message)
        var shown = try await sync.messages(record)
        XCTAssertEqual(shown.map(\.status), ["failed", "failed"])
        XCTAssertEqual(shown.first?.text, "别丢了我")
        XCTAssertNotNil(shown.first?.errorMessage)

        let snapshot = try await store.load()
        let current = try XCTUnwrap(snapshot.items.first)
        _ = try await store.edit(current, .archived(true), undoWindow: 4)
        clock.advance(30)
        _ = try await sync.syncNow()
        let patches = await server.patches.count
        XCTAssertEqual(patches, 1, "a parked message does not hold up the record")

        try await sync.retry(replyID: message.replyID, itemID: record)
        shown = try await sync.messages(record)
        XCTAssertEqual(shown.map(\.status), ["succeeded", "queued"])
    }

    func testChangedProcessingStopsTheMessageUntilItIsAgreedAgain() async throws {
        let (_, sync) = try await paired()
        await server.setOffline(true)
        try await sync.send(.init(itemID: record, text: "问一句"))
        await server.offer("scope-b")
        await server.setOffline(false)
        let status = try await sync.syncNow()
        XCTAssertTrue(status.processingChanged)
        var sent = try await posts()
        XCTAssertTrue(sent.isEmpty)
        let offer = try XCTUnwrap(status.processingOffer)
        _ = try await sync.allowProcessing(offer)
        _ = try await sync.syncNow()
        sent = try await posts()
        XCTAssertEqual(sent.map { $0["processing_scope"] as? String }, ["scope-b"])
    }

    func testAttachedOriginalsUploadBeforeTheMessageCountsAsSent() async throws {
        let (store, sync) = try await paired()
        let media = InboxMediaService(store: store, engine: UnavailableRecordingEngine())
        let file = root.appendingPathComponent("a.txt")
        try Data("0123456789".utf8).write(to: file)
        let attachment = try await media.importFile(file, id: UUID(), kind: .file, filename: "附件.txt", mimeType: nil)
        await server.drop(after: 1)
        let message = OutgoingMessage(itemID: record, text: "", attachments: [attachment])
        try await sync.send(message)
        var status = try await sync.status()
        XCTAssertEqual(status.pending.map(\.intent), ["message"])
        var recoverable = try await media.recoverableMedia()
        XCTAssertTrue(recoverable.isEmpty, "owned by the conversation")

        await server.drop(after: nil)
        status = try await sync.syncNow()
        XCTAssertTrue(status.pending.isEmpty)
        let uploaded = await server.files[attachment.id.uuidString.lowercased()]
        XCTAssertEqual(uploaded, Data("0123456789".utf8))
        let shown = try await sync.messages(record)
        XCTAssertEqual(shown.first?.attachments, [attachment])
        XCTAssertEqual(shown.count, 2)
        recoverable = try await media.recoverableMedia()
        XCTAssertTrue(recoverable.isEmpty)
    }

    func testSuppliedTextWaitsOfflineAndGoesUnderTheAgreedScope() async throws {
        let (store, sync) = try await paired()
        await server.setOffline(true)
        try await sync.supplementContent(record, title: "标题", text: "我补的正文", partial: true)
        let waiting = try await store.detail(record)
        XCTAssertEqual(waiting?.processing?.state, "waiting")
        await server.setOffline(false)
        let status = try await sync.syncNow()
        XCTAssertTrue(status.pending.isEmpty)
        let data = await server.manualBodies()
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(sent.map { $0["text"] as? String }, ["我补的正文"])
        XCTAssertEqual(sent.first?["coverage"] as? String, "partial")
        let header = await server.policies.last { $0.0.hasSuffix("/manual-content") }
        XCTAssertEqual(header?.2, "scope-a")

        try await sync.cancelProcessing(record)
        try await sync.endSkill(itemID: record)
        let skills = try await sync.skills()
        XCTAssertEqual(skills.map(\.interactive), [false])
        let paths = await server.actionPaths()
        XCTAssertEqual(paths.count, 2)
    }

    // MARK: - 对话草稿

    private func stage(_ media: InboxMediaService, _ name: String, kind: InboxAttachmentKind = .file) async throws -> InboxAttachment {
        let file = root.appendingPathComponent(UUID().uuidString)
        try Data(name.utf8).write(to: file)
        return try await media.importFile(file, id: UUID(), kind: kind, filename: name, mimeType: nil)
    }

    private func media(_ store: SQLiteInboxStore) -> InboxMediaService {
        InboxMediaService(store: store, engine: UnavailableRecordingEngine())
    }

    private func outgoing(_ draft: TalkDraft, to item: UUID) -> OutgoingMessage {
        OutgoingMessage(itemID: item, text: draft.text, attachments: draft.attachments, id: draft.id, replyID: draft.replyID)
    }

    private func sql(_ statement: String) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(root.appendingPathComponent("inbox.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, statement, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
    }

    /// 撤回在事务提交前、后各被杀一次：话和原件总在一处，而且只在一处。
    func testWithdrawnWordsSurviveAKillBeforeAndAfterTheCommit() async throws {
        let (store, sync) = try await paired()
        let file = try await stage(media(store), "a.txt")
        try await store.editChatDraft(record, .text("撤回我"))
        try await store.editChatDraft(record, .attach(file))
        await server.setOffline(true)
        let message = outgoing(try await store.chatDraft(record), to: record)
        try await sync.send(message)
        var draft = try await store.chatDraft(record)
        XCTAssertTrue(draft.isEmpty, "交出去了，草稿在同一个事务里清掉")
        try await store.editChatDraft(record, .text("后写的"))

        // 提交前被杀：事务最后一步删待发时失败，整个回滚。
        try sql("CREATE TRIGGER killed BEFORE DELETE ON outbox BEGIN SELECT RAISE(ABORT,'killed'); END")
        do {
            try await sync.stop(replyID: message.replyID, itemID: record)
            XCTFail("应当失败")
        } catch {}
        await store.close()
        try sql("DROP TRIGGER killed")
        var (reopened, again) = try open()
        var shown = try await again.messages(record)
        XCTAssertEqual(shown.first?.text, "撤回我")
        XCTAssertEqual(shown.first?.attachments, [file])
        draft = try await reopened.chatDraft(record)
        XCTAssertEqual(draft.text, "后写的")
        XCTAssertEqual(draft.attachments, [])

        // 提交后立刻被杀。
        try await again.stop(replyID: message.replyID, itemID: record)
        await reopened.close()
        (reopened, again) = try open()
        draft = try await reopened.chatDraft(record)
        XCTAssertEqual(draft.text, "撤回我\n后写的")
        XCTAssertEqual(draft.attachments, [file])
        shown = try await again.messages(record)
        XCTAssertTrue(shown.isEmpty)

        // 放回来的原件归草稿：过了清理期还在，不进待找回，还能发出去。
        clock.advance(8 * 24 * 3600)
        let recoverable = try await reopened.recoverableMediaRecords()
        XCTAssertEqual(recoverable.map(\.id), [])
        _ = try await reopened.localMediaFile(file)
        try await again.send(outgoing(draft, to: record))
    }

    /// 草稿里的照片、文件和录音过了清理期还在，也不进待找回；拿掉的录音仍留给首页找回。
    func testDraftOriginalsAreNeitherCleanedNorOfferedForRecovery() async throws {
        let (store, sync) = try await paired()
        let media = media(store)
        let photo = try await stage(media, "p.jpg", kind: .image)
        let source = root.appendingPathComponent("voice.m4a")
        try Data("voice".utf8).write(to: source)
        let voice = try await store.registerMedia(store.mediaFiles.stage(source, id: UUID(), kind: .audio, filename: "录音.m4a",
                                                                       mimeType: "audio/mp4", origin: .recording)).attachment
        try await store.editChatDraft(record, .attach(photo))
        try await store.editChatDraft(record, .attach(voice))
        var recoverable = try await store.recoverableMediaRecords()
        XCTAssertEqual(recoverable.map(\.id), [], "草稿里的录音不该同时出现在待找回")
        do {
            try await store.discardMedia(voice.id)
            XCTFail("草稿的原件不能从别处删掉")
        } catch { XCTAssertEqual(error as? CaptureMediaError, .inUse) }

        clock.advance(8 * 24 * 3600)
        _ = try await store.recoverableMediaRecords()
        _ = try await store.localMediaFile(photo)
        _ = try await store.localMediaFile(voice)

        try await store.editChatDraft(record, .detach(voice.id))
        recoverable = try await store.recoverableMediaRecords()
        XCTAssertEqual(recoverable.map(\.id), [voice.id])
        await server.setOffline(true)
        let draft = try await store.chatDraft(record)
        try await sync.send(outgoing(draft, to: record))
    }

    func testDraftComesBackWhenADeletionIsUndoneAndLeavesWithTheRecord() async throws {
        let (store, sync) = try await paired()
        let file = try await stage(media(store), "a.txt")
        try await store.editChatDraft(record, .text("还没发"))
        try await store.editChatDraft(record, .attach(file))
        var items = try await store.load().items
        let deleted = try await store.delete(try XCTUnwrap(items.first), removeExternalCopies: false, undoWindow: 4)
        _ = try await store.undo(try XCTUnwrap(deleted.undoID))
        var draft = try await store.chatDraft(record)
        XCTAssertEqual(draft.text, "还没发")
        XCTAssertEqual(draft.attachments, [file])

        items = try await store.load().items
        _ = try await store.delete(try XCTUnwrap(items.first), removeExternalCopies: false, undoWindow: 4)
        clock.advance(60)
        _ = try await sync.syncNow()
        draft = try await store.chatDraft(record)
        XCTAssertTrue(draft.isEmpty)
        clock.advance(8 * 24 * 3600)
        let recoverable = try await store.recoverableMediaRecords()
        XCTAssertEqual(recoverable.map(\.id), [])
        XCTAssertFalse(try store.mediaFiles.availableIDs().contains(file.id), "不留孤儿")
    }

    /// 别处删掉了记录：草稿的原件只在本机，留给首页找回。
    func testDraftOriginalsSurviveADeletionMadeElsewhere() async throws {
        let (store, sync) = try await paired()
        let file = try await stage(media(store), "a.txt")
        try await store.editChatDraft(record, .attach(file))
        await server.delete(record)
        _ = try await sync.syncNow()
        clock.advance(8 * 24 * 3600)
        // 等用户在冲突页决定：原件还在，也不进「未收进」。
        let recoverable = try await store.recoverableMediaRecords()
        XCTAssertEqual(recoverable.map(\.id), [])
        _ = try await store.localMediaFile(file)
        let conflicts = try await sync.status().conflicts
        XCTAssertEqual(conflicts.map(\.typedFiles), [[file]])
        let draft = try await store.chatDraft(record)
        XCTAssertTrue(draft.isEmpty)
    }

    func testDraftFollowsTheRecordIntoTheServersNumber() async throws {
        let (store, sync) = try await paired()
        let target = UUID()
        await server.seed(target, text: "老的那条")
        _ = try await sync.syncNow()
        let file = try await stage(media(store), "a.txt")
        try await store.editChatDraft(target, .text("老记录上写的"))
        try await store.editChatDraft(record, .text("新记录上写的"))
        try await store.editChatDraft(record, .attach(file))
        await server.merge(record, into: target)
        // The fake server's merged record is a stored-only one; the draft below has to be sendable.
        await server.change(target, ["processing_policy": NSNull()])
        _ = try await sync.syncNow()

        let resolved = try await store.syncTarget(record)
        XCTAssertEqual(resolved, target)
        let draft = try await store.chatDraft(record)
        XCTAssertEqual(draft.text, "新记录上写的\n老记录上写的")
        XCTAssertEqual(draft.attachments, [file])
        clock.advance(8 * 24 * 3600)
        let recoverable = try await store.recoverableMediaRecords()
        XCTAssertEqual(recoverable.map(\.id), [])
        await server.setOffline(true)
        try await sync.send(outgoing(draft, to: target))
        let after = try await store.chatDraft(target)
        XCTAssertTrue(after.isEmpty)
    }
}
