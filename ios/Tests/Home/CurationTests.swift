import XCTest
@testable import Fubiao

/// 照服务端的规矩记草稿：版本对不上拒绝，预览给哈希，确认带的哈希对不上拒绝，只有确认才算写。
private actor FakeKnowledge: InboxAssistantStub {
    private(set) var log: [String] = []
    private(set) var stored: [UUID: KnowledgeDraft] = [:]
    private var offline = false
    private var loseReply = false
    private var revision = 0

    func disconnect(_ value: Bool) { offline = value }
    func loseNextReply() { loseReply = true }
    func changeTargetFile() { revision += 1 }
    func set(_ id: UUID, status: String, writes: [KnowledgeDraft.Write]) {
        stored[id]?.status = status
        stored[id]?.writes = writes
    }

    private func reach() throws {
        if offline { throw InboxActionError.notSyncing }
    }
    private func reply(_ draft: KnowledgeDraft) throws -> KnowledgeDraft {
        stored[draft.id] = draft
        if loseReply {
            loseReply = false
            throw URLError(.networkConnectionLost)
        }
        return draft
    }
    private func previewed(_ draft: KnowledgeDraft) -> KnowledgeDraft {
        var draft = draft
        draft.previews = draft.targets.map {
            .init(target: $0, mode: "create", path: "拾页/\(draft.title).md", diff: "+" + draft.text,
                  contentHash: "\(revision)|\(draft.title)|\(draft.text)")
        }
        return draft
    }

    func knowledgeTargets() async throws -> [KnowledgeTargetInfo] {
        try reach()
        return [KnowledgeTargetInfo(target: "obsidian", label: "Obsidian", location: "拾页", writable: true),
                KnowledgeTargetInfo(target: "basic_memory", label: "Basic Memory", writable: false, reason: "未配置项目。")]
    }
    func drafts(itemID: UUID?) async throws -> [KnowledgeDraft] { Array(stored.values) }
    func createDraft(_ id: UUID, itemID: UUID?, messageID: UUID?, questionID: UUID?, paragraphIDs: [String],
                     targets: [String]) async throws -> KnowledgeDraft {
        try reach()
        log.append("create")
        if let existing = stored[id] { return existing }
        return try reply(KnowledgeDraft(id: id, title: "夜班交接", text: "只留未闭环事项。", targets: targets,
                                        writes: targets.map { .init(target: $0, status: "pending") }, updatedAt: Date()))
    }
    func refreshDraft(_ id: UUID) async throws -> KnowledgeDraft {
        try reach()
        guard let draft = stored[id] else { throw InboxActionError.changed }
        return draft.status == "draft" ? previewed(draft) : draft
    }
    func updateDraft(_ draft: KnowledgeDraft, title: String, text: String, targets: [String]) async throws -> KnowledgeDraft {
        try reach()
        log.append("update")
        guard var current = stored[draft.id], current.version == draft.version else { throw InboxActionError.changed }
        (current.title, current.text, current.targets) = (title, text, targets)
        current.version += 1
        return try reply(current)
    }
    func confirmDraft(_ draft: KnowledgeDraft) async throws -> KnowledgeDraft {
        try reach()
        log.append("confirm")
        guard var current = stored[draft.id], current.version == draft.version, current.status == "draft",
              previewed(current).previews.map(\.contentHash) == draft.previews.map(\.contentHash)
        else { throw InboxActionError.changed }
        current.status = "writing"
        current.version += 1
        return try reply(current)
    }
    func cancelDraft(_ id: UUID) async throws -> KnowledgeDraft {
        try reach()
        log.append("cancel")
        stored[id]?.status = "cancelled"
        return stored[id]!
    }
    func retryDraft(_ id: UUID) async throws -> KnowledgeDraft {
        try reach()
        log.append("retry")
        stored[id]?.status = "writing"
        return stored[id]!
    }
    func withdrawDraft(_ id: UUID) async throws -> KnowledgeDraft {
        try reach()
        log.append("withdraw")
        stored[id]?.status = "withdrawing"
        return stored[id]!
    }
}

@MainActor
final class CurationTests: XCTestCase {
    private var defaults: UserDefaults!
    private let server = FakeKnowledge()
    private let source = CurationSource.record(UUID())

    override func setUp() async throws {
        let suite = "curate-" + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
    }

    private func page(_ source: CurationSource? = nil) async -> CurationSession {
        let session = CurationSession(source: source ?? self.source, assistant: server, defaults: defaults)
        await session.load()
        return session
    }

    func testPreviewWritesNothingAndOnlyConfirmWrites() async {
        let session = await page()
        XCTAssertEqual(session.selected, ["obsidian"], "只有一处能写时替他选上")
        await session.confirm()
        await session.preview()
        XCTAssertTrue(session.previewed)
        var log = await server.log
        XCTAssertEqual(log, ["create"])

        await session.confirm()
        log = await server.log
        XCTAssertEqual(log, ["create", "confirm"])
        XCTAssertEqual(session.draft?.status, "writing")
    }

    func testEditingAfterThePreviewRequiresAnotherPreview() async {
        let session = await page()
        await session.preview()
        session.edit(text: "改过的内容")
        XCTAssertFalse(session.previewed)
        await session.confirm()
        var log = await server.log
        XCTAssertEqual(log, ["create"], "没核对过的内容不能写")

        let back = await page()
        XCTAssertEqual(back.text, "改过的内容", "离开再回来改动还在")
        await back.preview()
        XCTAssertTrue(back.previewed)
        XCTAssertEqual(back.draft?.text, "改过的内容")
        log = await server.log
        XCTAssertEqual(log, ["create", "update"])
    }

    func testTargetFileChangedAfterThePreviewIsNotOverwritten() async {
        let session = await page()
        await session.preview()
        await server.changeTargetFile()
        await session.confirm()
        XCTAssertEqual(session.draft?.status, "draft")
        XCTAssertNotNil(session.problem)
        XCTAssertTrue(session.previewed, "换上了新预览，看过再点")
        await session.confirm()
        XCTAssertEqual(session.draft?.status, "writing")
    }

    /// 回应丢了：再点一次还是同一份草稿，不会多建，也不会写两遍。
    func testLostRepliesDoNotCreateOrWriteTwice() async {
        let session = await page()
        await server.loseNextReply()
        await session.preview()
        XCTAssertNotNil(session.problem)
        let again = await page()
        await again.preview()
        var count = await server.stored.count
        XCTAssertEqual(count, 1)

        await server.loseNextReply()
        await again.confirm()
        XCTAssertEqual(again.draft?.status, "writing", "以服务器上的实际状态为准")
        await again.confirm()
        let log = await server.log
        XCTAssertEqual(log.filter { $0 == "confirm" }.count, 1)
        count = await server.stored.count
        XCTAssertEqual(count, 1)
    }

    func testDroppingNeverWrites() async {
        let fresh = await page()
        await fresh.drop()
        var log = await server.log
        XCTAssertEqual(log, [])

        let session = await page()
        await session.preview()
        await session.drop()
        log = await server.log
        XCTAssertEqual(log, ["create", "cancel"])
        XCTAssertNil(session.draft)
        XCTAssertNil(defaults.data(forKey: source.key))
    }

    func testOfflineNothingIsSentAndTheDraftIsStillThereLater() async {
        let session = await page()
        await session.preview()
        session.edit(title: "新标题")
        await server.disconnect(true)
        await session.preview()
        XCTAssertNotNil(session.problem)
        XCTAssertEqual(session.title, "新标题")
        await session.drop()
        await server.disconnect(false)
        let back = await page()
        XCTAssertEqual(back.title, "新标题", "取消不成的草稿留着接着看")
        let log = await server.log
        XCTAssertFalse(log.contains("confirm"))
    }

    func testPartialWritesRetryAndWrittenCopiesCanBeWithdrawn() async throws {
        let session = await page()
        await session.preview()
        await session.retry()
        await session.withdraw()
        await session.confirm()
        let id = try XCTUnwrap(session.draft?.id)
        await server.set(id, status: "partial", writes: [
            .init(target: "obsidian", status: "written", reference: "拾页/夜班交接.md"),
            .init(target: "basic_memory", status: "failed", errorMessage: "写入目标位置失败。"),
        ])
        await session.refresh()
        XCTAssertFalse(session.changeable)
        await session.retry()
        XCTAssertEqual(session.draft?.status, "writing")
        await session.withdraw()
        var log = await server.log
        XCTAssertEqual(log, ["create", "confirm", "retry"], "写入中不能撤回，写好和失败以外不能重试")

        await server.set(id, status: "synced", writes: [.init(target: "obsidian", status: "written")])
        await session.refresh()
        await session.withdraw()
        log = await server.log
        XCTAssertEqual(log.last, "withdraw")

        await server.set(id, status: "withdrawn", writes: [.init(target: "obsidian", status: "withdrawn")])
        await session.refresh()
        session.startOver()
        XCTAssertNil(session.draft)
        XCTAssertEqual(session.selected, ["obsidian"])
    }

    func testEachSourceKeepsItsOwnDraft() async {
        let item = UUID(), message = UUID()
        let sources: [CurationSource] = [.record(item), .message(item: item, message: message), .answer(UUID())]
        for source in sources { await page(source).preview() }
        let count = await server.stored.count
        XCTAssertEqual(count, 3)
        XCTAssertEqual(Set(sources.map(\.key)).count, 3)
    }

    func testEveryBlockedStateSaysWhyAndThatNothingIsWritten() {
        for gate in [ServerGate.unpaired, .reconnect, .blocked, .notAuthorized, .offline] {
            XCTAssertNotNil(CurationText.notice(gate, storedOnly: false))
        }
        XCTAssertNil(CurationText.notice(.ready, storedOnly: false))
        XCTAssertNil(CurationText.notice(.noConsent, storedOnly: false))
        XCTAssertNotNil(CurationText.notice(.ready, storedOnly: true))
    }
}
