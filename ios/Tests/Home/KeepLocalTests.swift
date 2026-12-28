#if os(iOS)  // 要真资料库
import Foundation
import XCTest
@testable import Fubiao

/// 假服务器建记录时一律当笔记，也不存标题和备注，改待办状态只回个确认；这里照真服务器补上。
private actor KeepsFields: SyncTransport {
    private let server: UploadServer
    init(_ server: UploadServer) { self.server = server }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        var (data, status) = try await server.send(request)
        if request.httpMethod == "POST", request.url?.path.hasSuffix("/items") == true, status == 201,
           let sent = request.httpBody.flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any],
           let id = (sent["id"] as? String).flatMap(UUID.init) {
            var fields: [String: Any] = ["type": sent["type"] as? String ?? "note"]
            fields["title"] = sent["title"]
            fields["note"] = sent["note"]
            if sent["type"] as? String == "task" { fields["task"] = ["status": "open"] }
            await server.change(id, fields)
            var answer = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            var item = try XCTUnwrap(answer["item"] as? [String: Any])
            item.merge(fields) { _, new in new }
            item["version"] = 2
            answer["item"] = item
            data = try JSONSerialization.data(withJSONObject: answer)
        }
        // 真服务器改待办状态回整条记录。
        if let url = request.url, url.path.hasSuffix("/task-status"), status == 200,
           let id = UUID(uuidString: url.deletingLastPathComponent().lastPathComponent), let item = await server.item(id) {
            data = try JSONSerialization.data(withJSONObject: item)
        }
        return (data, status)
    }
}

/// 别处删了记录、用户选保留本机版本：新记录带上所有没传的本机修改。真资料库，假服务器。
final class KeepLocalTests: XCTestCase {
    private var root: URL!
    private let clock = UploadClock()
    private let server = UploadServer()
    private let credentials = UploadCredentials()
    private let reminders = ShelfReminders()
    private lazy var transport = KeepsFields(server)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    // MARK: 搭台

    /// 一条已经同步到本机的记录，之后断网，让本机的修改都传不出去。
    private func offline(_ extra: [String: Any] = [:],
                         text: String = "原正文") async throws -> (SQLiteInboxStore, InboxSyncService, UUID) {
        let clock = clock
        let store = try SQLiteInboxStore(file: root.appendingPathComponent("inbox.sqlite"), reminders: reminders,
                                         notificationPrefix: "isolated.", now: { clock.read() })
        addTeardownBlock { await store.close() }  // 先关库，再删目录
        let sync = InboxSyncService(store: store, credential: credentials, transport: transport)
        let preview = try await sync.previewPairing(address: "https://isolated.invalid", code: "ABCD-1234")
        _ = try await sync.confirmPairing(preview, deviceName: "测试", enableReminders: true)
        _ = try await sync.setAuthorization(.allowStorageOnly)
        let id = UUID()
        await server.seed(id, text: text,
                          extra: extra.merging(["processing_policy": "storage_only_v1"]) { old, _ in old })
        _ = try await sync.syncNow()
        await server.setOffline(true)
        return (store, sync, id)
    }

    private func item(_ store: SQLiteInboxStore, _ id: UUID) async throws -> InboxItem {
        let detail = try await store.detail(id)
        return try XCTUnwrap(detail).item
    }

    private func edit(_ store: SQLiteInboxStore, _ id: UUID, _ edit: RecordEdit) async throws {
        _ = try await store.edit(try await item(store, id), edit, undoWindow: 4)
        clock.advance(30)
    }

    private func body(_ store: SQLiteInboxStore, _ id: UUID, _ text: String) async throws {
        _ = try await store.apply(.edit(item: try await item(store, id), text: text), undoWindow: 4)
        clock.advance(30)
    }

    /// 别处删掉，本机同步后选一种处理办法，返回新记录。
    private func keep(_ store: SQLiteInboxStore, _ sync: InboxSyncService, _ id: UUID,
                      _ choice: SyncConflictChoice = .keepLocal) async throws -> InboxItem {
        await server.delete(id)
        await server.setOffline(false)
        let conflicted = try await sync.syncNow()
        await server.setOffline(true)
        _ = try await sync.resolve(try XCTUnwrap(conflicted.conflicts.first), choosing: choice)
        let snapshot = try await store.load()
        let all = snapshot.items + snapshot.archived
        XCTAssertEqual(all.count, 1)
        let copy = try XCTUnwrap(all.first)
        XCTAssertNotEqual(copy.id, id)
        return copy
    }

    /// 联网把新记录传上去，不能有冲突或留在队列里的。
    private func upload(_ sync: InboxSyncService) async throws {
        await server.setOffline(false)
        clock.advance(60)
        _ = try await sync.syncNow()
        let status = try await sync.syncNow()
        XCTAssertEqual(status.conflicts, [])
        XCTAssertEqual(status.pending.map { "\($0.intent) \($0.state)" }, [])
    }

    private func reopen() throws -> (SQLiteInboxStore, InboxSyncService) {
        let clock = clock
        let store = try SQLiteInboxStore(file: root.appendingPathComponent("inbox.sqlite"), reminders: reminders,
                                         notificationPrefix: "isolated.", now: { clock.read() })
        addTeardownBlock { await store.close() }
        return (store, InboxSyncService(store: store, credential: credentials, transport: transport))
    }

    /// 别处删掉，本机同步收到，停在让用户选的那一步。
    private func deletedElsewhere(_ sync: InboxSyncService, _ id: UUID) async throws -> SyncStatus {
        await server.delete(id)
        await server.setOffline(false)
        let status = try await sync.syncNow()
        await server.setOffline(true)
        return status
    }

    private func attachment(_ store: SQLiteInboxStore) async throws -> InboxAttachment {
        let file = root.appendingPathComponent("来源.txt")
        try Data("附件内容".utf8).write(to: file)
        let media = InboxMediaService(store: store, engine: UnavailableRecordingEngine())
        return try await media.importFile(file, id: UUID(), kind: .file, filename: "附件.txt", mimeType: nil)
    }

    private func objects(_ data: Data) throws -> [[String: Any]] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    private func sent() async throws -> (posts: [[String: Any]], patches: [[String: Any]]) {
        let captures = await server.captureBodies, patches = await server.patchBodies()
        let posts = try captures.map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
        return (posts, try objects(patches))
    }

    // MARK: 文字字段

    func testTitleAndNoteChangedAfterTheBodyComeAlong() async throws {
        let (store, sync, id) = try await offline()
        try await body(store, id, "先改正文")
        try await edit(store, id, .title("后改标题"))
        try await edit(store, id, .note("后写备注"))
        let copy = try await keep(store, sync, id)
        XCTAssertEqual(copy.text, "先改正文")
        XCTAssertEqual(copy.title, "后改标题")
        XCTAssertEqual(copy.shareNote, "后写备注")

        try await upload(sync)
        let wire = try await sent()
        XCTAssertEqual(wire.posts.last?["text"] as? String, "先改正文")
        XCTAssertEqual(wire.posts.last?["note"] as? String, "后写备注")
        XCTAssertEqual(wire.patches.last?["title"] as? String, "后改标题")
        let after = try await item(store, copy.id)
        XCTAssertEqual([after.text, after.title, after.shareNote], ["先改正文", "后改标题", "后写备注"])
    }

    func testTitleChangedBeforeTheBodyComesAlong() async throws {
        let (store, sync, id) = try await offline()
        try await edit(store, id, .title("先改标题"))
        try await body(store, id, "后改正文")
        let copy = try await keep(store, sync, id)
        XCTAssertEqual([copy.text, copy.title], ["后改正文", "先改标题"])
    }

    func testTheLaterChangeOfAFieldWins() async throws {
        let (store, sync, id) = try await offline()
        try await edit(store, id, .title("第一版标题"))
        try await body(store, id, "第一版")
        try await edit(store, id, .note("第一版备注"))
        try await edit(store, id, .title("第二版标题"))
        try await body(store, id, "第二版")
        try await edit(store, id, .note("第二版备注"))
        let copy = try await keep(store, sync, id)
        XCTAssertEqual([copy.text, copy.title, copy.shareNote], ["第二版", "第二版标题", "第二版备注"])
    }

    func testAClearedNoteStaysCleared() async throws {
        let (store, sync, id) = try await offline(["note": "服务器上的旧备注", "title": "服务器上的标题"])
        try await body(store, id, "改过的正文")
        try await edit(store, id, .note(""))
        let copy = try await keep(store, sync, id)
        XCTAssertNil(copy.shareNote)
        XCTAssertEqual(copy.title, "服务器上的标题", "别处起的标题也带上")
        try await upload(sync)
        let wire = try await sent()
        XCTAssertNil(wire.posts.last?["note"])
    }

    func testMergedWordsReplaceOnlyTheBody() async throws {
        let (store, sync, id) = try await offline()
        try await body(store, id, "本机正文")
        try await edit(store, id, .title("本机标题"))
        let copy = try await keep(store, sync, id, .merge("合并后的正文"))
        XCTAssertEqual([copy.text, copy.title], ["合并后的正文", "本机标题"])
    }

    // MARK: 类型和状态

    func testKindBookmarkArchiveAndReadComeAlongEvenThoughTheirOperationsAreDropped() async throws {
        let (store, sync, id) = try await offline(["read": false])
        try await body(store, id, "改过的正文")
        try await store.setRead(id, true)
        try await edit(store, id, .kind(.idea))
        try await edit(store, id, .bookmarked(true))
        try await edit(store, id, .archived(true))
        let copy = try await keep(store, sync, id)
        XCTAssertEqual(copy.kind, .idea)
        XCTAssertTrue(copy.bookmarked)
        XCTAssertTrue(copy.archived)
        try await upload(sync)
        let wire = try await sent()
        XCTAssertEqual(wire.posts.last?["type"] as? String, "idea")
        XCTAssertEqual(wire.patches.last?["bookmarked"] as? Bool, true)
        XCTAssertEqual(wire.patches.last?["archived"] as? Bool, true)
        XCTAssertEqual(wire.patches.last?["read"] as? Bool, true)
    }

    func testAChangedReminderIsRegisteredOnce() async throws {
        let (store, sync, id) = try await offline(["type": "task", "task": ["status": "open"]])
        try await body(store, id, "改过的正文")
        let first = Date(timeIntervalSince1970: clock.read().timeIntervalSince1970.rounded() + 3600)
        _ = try await store.apply(.reschedule(item: try await item(store, id), date: first), undoWindow: 4)
        clock.advance(30)
        let later = first.addingTimeInterval(3600)
        _ = try await store.apply(.reschedule(item: try await item(store, id), date: later), undoWindow: 4)
        clock.advance(30)
        let copy = try await keep(store, sync, id)
        XCTAssertEqual(copy.reminderAt, later)

        try await upload(sync)
        let writes = await server.writes
        XCTAssertEqual(writes.filter { $0.hasSuffix("/reminder") }, ["PUT /v1/items/\(copy.id.uuidString.lowercased())/reminder"])
        _ = try await store.reconcileReminders()
        let pending = await reminders.pending
        XCTAssertEqual(pending.count, 1)
        let after = try await item(store, copy.id)
        XCTAssertEqual(after.reminderAt, later)
    }

    func testDoneStaysDone() async throws {
        let (store, sync, id) = try await offline(["type": "task", "task": ["status": "open"]])
        try await body(store, id, "改过的正文")
        _ = try await store.apply(.complete(item: try await item(store, id)), undoWindow: 4)
        clock.advance(30)
        let copy = try await keep(store, sync, id)
        XCTAssertNotNil(copy.completedAt)
        try await upload(sync)
        let status = await server.item(copy.id).flatMap { ($0["task"] as? [String: Any])?["status"] as? String }
        XCTAssertEqual(status, "done")
        let after = try await item(store, copy.id)
        XCTAssertNotNil(after.completedAt)
    }

    func testPausedStaysPaused() async throws {
        let (store, sync, id) = try await offline(["type": "task", "task": ["status": "open"]])
        try await body(store, id, "改过的正文")
        try await edit(store, id, .taskStatus("paused"))
        let copy = try await keep(store, sync, id)
        XCTAssertEqual(copy.taskStatus, "paused")
        try await upload(sync)
        let status = await server.item(copy.id).flatMap { ($0["task"] as? [String: Any])?["status"] as? String }
        XCTAssertEqual(status, "paused")
    }

    func testAReminderThatHasPassedDoesNotStopKeeping() async throws {
        let (store, sync, id) = try await offline(["type": "task", "task": ["status": "open"]])
        try await body(store, id, "改过的正文")
        let soon = clock.read().addingTimeInterval(120)
        _ = try await store.apply(.reschedule(item: try await item(store, id), date: soon), undoWindow: 4)
        clock.advance(600)
        let copy = try await keep(store, sync, id)
        XCTAssertEqual([copy.text, copy.kind.rawValue], ["改过的正文", "task"])
        XCTAssertNil(copy.reminderAt)
    }

    // MARK: 只有没发出的话

    func testAnUnsentMessageGoesToTheChatDraftAndTheBodyStays() async throws {
        let (store, sync, id) = try await offline()
        try await store.queueUnsentMessage(id, "这句还没发出去")  // 正常发消息要处理授权，这里直接放进队列
        try await store.editChatDraft(id, .text("这句还在打"))
        let copy = try await keep(store, sync, id)
        XCTAssertEqual(copy.text, "原正文")
        let draft = try await store.chatDraft(copy.id)
        XCTAssertEqual(draft.text, "这句还没发出去\n\n这句还在打")
    }

    func testAnUnsentSupplementFollowsTheBody() async throws {
        let (store, sync, id) = try await offline()
        var request = try SyncRequest("PUT", "/items/" + id.uuidString.lowercased() + "/manual-content",
                                      ["text": "补的正文", "coverage": "full"])
        request.agreed = "scope"
        try await store.queueContent(itemID: id, text: "补的正文", request: request)
        let copy = try await keep(store, sync, id)
        XCTAssertEqual(copy.text, "原正文\n\n补的正文")
    }

    // MARK: 只打了半句话

    func testHalfASentenceAloneIsAChoiceAndCanBeKept() async throws {
        let (store, sync, id) = try await offline()
        try await store.editChatDraft(id, .text("打了一半"))
        let writes = await server.writes
        let status = try await deletedElsewhere(sync, id)

        let conflict = try XCTUnwrap(status.conflicts.first)
        XCTAssertEqual(status.conflicts.count, 1)
        XCTAssertTrue(conflict.serverDeleted)
        XCTAssertEqual([conflict.localText, conflict.typed], ["原正文", "打了一半"])
        XCTAssertEqual(status.pending.map { "\($0.intent) \($0.state)" }, ["draft conflict"])
        let sentSoFar = await server.writes
        XCTAssertEqual(sentSoFar, writes, "承载选择的那条待办不往服务器发")

        _ = try await sync.resolve(conflict, choosing: .keepLocal)
        let snapshot = try await store.load()
        let copy = try XCTUnwrap(snapshot.items.first)
        XCTAssertEqual([snapshot.items.count, snapshot.archived.count], [1, 0])
        XCTAssertNotEqual(copy.id, id)
        XCTAssertEqual(copy.text, "原正文")
        let draft = try await store.chatDraft(copy.id)
        XCTAssertEqual(draft.text, "打了一半")

        try await upload(sync)
        let posts = try objects(await server.postBodies())
        XCTAssertTrue(posts.isEmpty, "打了一半的话不会自己发出去")
    }

    func testTheSameDeletionArrivingTwiceKeepsTheWords() async throws {
        let (store, sync, id) = try await offline()
        try await store.editChatDraft(id, .text("打了一半"))
        _ = try await deletedElsewhere(sync, id)
        let status = try await deletedElsewhere(sync, id)

        XCTAssertEqual(status.conflicts.map(\.typed), ["打了一半"])
        XCTAssertEqual(status.pending.count, 1)
        let copy = try await keep(store, sync, id)
        let draft = try await store.chatDraft(copy.id)
        XCTAssertEqual(draft.text, "打了一半")
    }

    func testChoosingDeleteDropsTheWords() async throws {
        let (store, sync, id) = try await offline()
        try await store.editChatDraft(id, .text("打了一半"))
        let status = try await deletedElsewhere(sync, id)

        let after = try await sync.resolve(try XCTUnwrap(status.conflicts.first), choosing: .keepServer)
        XCTAssertEqual(after.conflicts, [])
        XCTAssertEqual(after.pending.count, 0)
        let snapshot = try await store.load()
        XCTAssertEqual(snapshot.items.count + snapshot.archived.count, 0)
        let draft = try await store.chatDraft(id)
        XCTAssertTrue(draft.isEmpty)
    }

    func testTheChoiceSurvivesReopening() async throws {
        var (store, sync, id) = try await offline()
        try await store.editChatDraft(id, .text("打了一半"))
        _ = try await deletedElsewhere(sync, id)
        await store.close()

        (store, sync) = try reopen()
        let status = try await sync.status()
        XCTAssertEqual(status.conflicts.map(\.typed), ["打了一半"])
        _ = try await sync.resolve(try XCTUnwrap(status.conflicts.first), choosing: .keepLocal)
        let snapshot = try await store.load()
        let copy = try XCTUnwrap(snapshot.items.first)
        let draft = try await store.chatDraft(copy.id)
        XCTAssertEqual(draft.text, "打了一半")
    }

    func testAnAttachmentAloneIsKeptWithItsOriginal() async throws {
        let (store, sync, id) = try await offline()
        let file = try await attachment(store)
        try await store.editChatDraft(id, .attach(file))
        let status = try await deletedElsewhere(sync, id)

        let conflict = try XCTUnwrap(status.conflicts.first)
        XCTAssertEqual(conflict.typedFiles, [file])
        _ = try await store.localMediaFile(file)  // 还没做决定，原件不能删

        _ = try await sync.resolve(conflict, choosing: .keepLocal)
        let snapshot = try await store.load()
        let copy = try XCTUnwrap(snapshot.items.first)
        let draft = try await store.chatDraft(copy.id)
        XCTAssertEqual(draft.attachments, [file])
        let original = try await store.localMediaFile(file)
        XCTAssertEqual(try Data(contentsOf: original), Data("附件内容".utf8))
    }

    /// 原记录只有附件、正文是空的：附件随删除走了，也不能让话留不下来。
    func testHalfASentenceOnARecordWithoutWordsCanStillBeKept() async throws {
        let (store, sync, id) = try await offline(text: "")
        try await store.editChatDraft(id, .text("打了一半"))
        let copy = try await keep(store, sync, id)
        XCTAssertEqual(copy.text, "打了一半")
        let draft = try await store.chatDraft(copy.id)
        XCTAssertEqual(draft.text, "打了一半")
    }

    // MARK: 附件原件

    private func file(_ store: SQLiteInboxStore, _ name: String) async throws -> InboxAttachment {
        let source = root.appendingPathComponent(UUID().uuidString)
        try Data(name.utf8).write(to: source)
        let media = InboxMediaService(store: store, engine: UnavailableRecordingEngine())
        return try await media.importFile(source, id: UUID(), kind: .file, filename: name + ".txt", mimeType: nil)
    }

    /// 手机上还在的原件目录。
    private func onDisk() -> Set<UUID> {
        let ready = root.appendingPathComponent("CaptureMedia-v1/ready")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: ready.path)) ?? []
        return Set(names.compactMap(UUID.init(uuidString:)))
    }

    /// 没有归属的原件：既没收进记录，也没人等着决定。
    private func loose(_ store: SQLiteInboxStore) async throws -> [CaptureRecovery] {
        try await InboxMediaService(store: store, engine: UnavailableRecordingEngine()).recoverableMedia()
    }

    private func words(_ store: SQLiteInboxStore, _ attachments: [InboxAttachment]) async throws -> [String] {
        var result: [String] = []
        for one in attachments {
            result.append(String(decoding: try Data(contentsOf: try await store.localMediaFile(one)), as: UTF8.self))
        }
        return result
    }

    /// 一条在本机收下、附件已经传完的记录；之后断网改正文、排一条带附件的消息、打半句话再带一个附件。
    private func everything() async throws -> (store: SQLiteInboxStore, sync: InboxSyncService, id: UUID,
                                               record: InboxAttachment, queued: InboxAttachment, typed: InboxAttachment) {
        let (store, sync, _) = try await offline()
        await server.setOffline(false)
        let id = UUID()
        let record = try await file(store, "记录附件")
        _ = try await store.apply(.capture(id: id, draft: InboxDraft(text: "带附件的记录", attachments: [record])))
        clock.advance(30)
        _ = try await sync.syncNow()
        await server.setOffline(true)
        try await body(store, id, "改过的正文")
        // 聊天里早先发出去的附件：带不进新记录，别处一删就该清掉。
        try await store.holdAsSent(try await file(store, "发过的附件"), in: id)
        let queued = try await file(store, "排着的附件"), typed = try await file(store, "打字时的附件")
        try await store.queueUnsentMessage(id, "排着的话", [queued])
        try await store.editChatDraft(id, .text("打了一半"))
        try await store.editChatDraft(id, .attach(typed))
        return (store, sync, id, record, queued, typed)
    }

    func testKeepingCarriesEveryOriginalToTheNewRecord() async throws {
        let (store, sync, id, record, queued, typed) = try await everything()
        let status = try await deletedElsewhere(sync, id)
        let conflict = try XCTUnwrap(status.conflicts.first)
        XCTAssertEqual(conflict.files, [record])
        XCTAssertEqual(conflict.missingFiles, [])
        XCTAssertEqual(conflict.typedFiles, [queued, typed])
        var left = try await loose(store)
        XCTAssertEqual(left, [], "等着决定的原件不进「未收进」")

        _ = try await sync.resolve(conflict, choosing: .keepLocal)
        let snapshot = try await store.load()
        let copy = try XCTUnwrap(snapshot.items.first { $0.id != id && $0.text == "改过的正文" })
        let draft = try await store.chatDraft(copy.id)
        XCTAssertEqual(draft.text, "排着的话\n\n打了一半")
        XCTAssertNotEqual(copy.attachments.map(\.id), [record.id], "服务器还记着删掉的那份，新记录换编号")
        var found = try await words(store, copy.attachments)
        XCTAssertEqual(found, ["记录附件"])
        found = try await words(store, draft.attachments)
        XCTAssertEqual(found, ["排着的附件", "打字时的附件"])
        XCTAssertEqual(onDisk(), Set((copy.attachments + draft.attachments).map(\.id)), "不多不少")
        left = try await loose(store)
        XCTAssertEqual(left, [])

        try await upload(sync)
        let uploaded = await server.files
        XCTAssertEqual(uploaded[copy.attachments[0].id.uuidString.lowercased()], Data("记录附件".utf8))
        let messages = await server.writes.filter { $0.hasSuffix("/messages") }
        XCTAssertEqual(messages, [], "没发出的话不会自己发出去")
    }

    func testChoosingDeleteRemovesEveryOriginal() async throws {
        let (store, sync, id, _, _, _) = try await everything()
        let status = try await deletedElsewhere(sync, id)
        _ = try await sync.resolve(try XCTUnwrap(status.conflicts.first), choosing: .keepServer)
        XCTAssertEqual(onDisk(), [])
        clock.advance(30 * 24 * 3600)
        let left = try await loose(store)
        XCTAssertEqual(left, [])
    }

    func testAnOriginalThatNeverArrivedIsNamedBeforeChoosing() async throws {
        let (store, sync, _) = try await offline()
        await server.setOffline(false)
        let id = UUID(), here = UUID(), there = UUID()
        await server.seed(id, attachments: [(here, Data("下载过的".utf8)), (there, Data("没下载过的".utf8))])
        _ = try await sync.syncNow()
        var row = try await item(store, id)
        _ = try await sync.attachmentFile(try XCTUnwrap(row.attachments.first { $0.id == here }))
        row = try await item(store, id)
        await server.setOffline(true)
        try await body(store, id, "改过的正文")

        let status = try await deletedElsewhere(sync, id)
        let conflict = try XCTUnwrap(status.conflicts.first)
        XCTAssertEqual(conflict.files.map(\.id), [here])
        XCTAssertEqual(conflict.missingFiles.map(\.id), [there])
        _ = try await sync.resolve(conflict, choosing: .keepLocal)
        let snapshot = try await store.load()
        let copy = try XCTUnwrap(snapshot.items.first { $0.text == "改过的正文" })
        let found = try await words(store, copy.attachments)
        XCTAssertEqual(found, ["下载过的"])
        XCTAssertEqual(onDisk(), Set(copy.attachments.map(\.id)))
    }

    func testOriginalsSurviveReopeningAndTheDeletionArrivingAgain() async throws {
        var (store, sync, id, record, queued, typed) = try await everything()
        _ = try await deletedElsewhere(sync, id)
        _ = try await deletedElsewhere(sync, id)
        await store.close()

        (store, sync) = try reopen()
        clock.advance(30 * 24 * 3600)
        var left = try await loose(store)
        XCTAssertEqual(left, [])
        XCTAssertEqual(onDisk(), [record.id, queued.id, typed.id])
        let status = try await sync.status()
        let conflict = try XCTUnwrap(status.conflicts.first)
        XCTAssertEqual(status.conflicts.count, 1)
        XCTAssertEqual(conflict.files + conflict.typedFiles, [record, queued, typed])
        // 默认空间移进账号时搬的是记录和没有归属的原件，这些两样都不是。
        let moving = try await store.looseMedia()
        XCTAssertEqual(moving.count, 0)
        let records = try await store.movableItems()
        XCTAssertFalse(records.contains(id))

        _ = try await sync.resolve(conflict, choosing: .keepLocal)
        left = try await loose(store)
        XCTAssertEqual(left, [])
        XCTAssertEqual(onDisk().count, 3)
        XCTAssertFalse(onDisk().contains(record.id))
    }

    /// 复制到一半被杀：副本已经记了行、复制了文件，新记录还没建。重开后要能接着做，或整个清掉。
    private func killedWhileCopying(_ choice: SyncConflictChoice) async throws {
        var (store, sync, id, record, _, _) = try await everything()
        let status = try await deletedElsewhere(sync, id)
        let conflict = try XCTUnwrap(status.conflicts.first)
        try await store.copyAsIfKilled(record, for: conflict.id, item: id)
        XCTAssertEqual(onDisk().count, 4)
        await store.close()

        (store, sync) = try reopen()
        var left = try await loose(store)
        XCTAssertEqual(left, [], "半路留下的副本不算没有归属")
        let again = try await sync.status()
        XCTAssertEqual(again.conflicts, [conflict])
        _ = try await sync.resolve(conflict, choosing: choice)
        left = try await loose(store)
        XCTAssertEqual(left, [])
        if case .keepLocal = choice { XCTAssertEqual(onDisk().count, 3) } else { XCTAssertEqual(onDisk(), []) }
    }

    func testKilledWhileCopyingThenKeepingUsesTheSameCopy() async throws { try await killedWhileCopying(.keepLocal) }

    func testKilledWhileCopyingThenDeletingRemovesTheCopyToo() async throws { try await killedWhileCopying(.keepServer) }

    func testAMessageCannotBeWithdrawnOnceTheRecordIsGone() async throws {
        let (store, sync, id, _, queued, _) = try await everything()
        let shown = try await store.messages(of: id)
        let reply = try XCTUnwrap(shown.first { !$0.fromUser })
        let status = try await deletedElsewhere(sync, id)
        do {
            _ = try await store.withdrawMessage(replyID: reply.id, itemID: id)
            XCTFail("撤回会连冲突页的选择一起删掉")
        } catch {}
        let after = try await sync.status()
        XCTAssertEqual(after.conflicts, status.conflicts)
        _ = try await store.localMediaFile(queued)
    }

    // MARK: 升级前就在的冲突

    func testAConflictSavedBeforeTheUpgradeKeepsTheLastWords() async throws {
        let (store, sync, id) = try await offline()
        try await body(store, id, "先改正文")
        try await edit(store, id, .title("后改标题"))
        try await body(store, id, "最后的正文")
        let status = try await deletedElsewhere(sync, id)
        try await store.forgetWhatTheRowLookedLike()  // 老版本存的冲突没有这一项

        _ = try await sync.resolve(try XCTUnwrap(status.conflicts.first), choosing: .keepLocal)
        let snapshot = try await store.load()
        let copy = try XCTUnwrap(snapshot.items.first)
        XCTAssertEqual([copy.text, copy.title], ["最后的正文", "后改标题"])
    }
}

private extension SQLiteInboxStore {
    func holdAsSent(_ attachment: InboxAttachment, in item: UUID) throws {
        try moveMedia([attachment], to: chatMediaOwner(item), from: [])
    }

    /// 停在复制之后、建新记录之前的那一刻。
    func copyAsIfKilled(_ original: InboxAttachment, for choice: UUID, item: UUID) throws {
        try stageKeptCopy(of: original, as: Self.keptCopy(of: original, for: choice), owner: keptCopyOwner(item))
    }

    func forgetWhatTheRowLookedLike() throws {
        for intent in try queuedIntents() {
            guard var issue = intent.issue else { continue }
            issue.local = nil
            issue.typed = nil
            try setSyncIssue(intent.id, issue)
        }
    }

    func queueUnsentMessage(_ id: UUID, _ text: String, _ files: [InboxAttachment] = []) throws {
        let row = try XCTUnwrap(record(id))
        try moveMedia(files, to: chatMediaOwner(id), from: [])
        let op = try enqueue(row, intent: "message", kind: nil, available: now())
        var payload = PendingIntent(item: row, explicitKind: nil, timeZone: "Asia/Shanghai")
        payload.message = LocalMessage(id: UUID(), replyID: UUID(), text: text, attachments: files, at: now())
        try db.exec("UPDATE outbox SET payload=? WHERE operation_id=?",
                    [.blob(try JSONEncoder().encode(payload)), .text(op.uuidString)])
    }
}
#endif
