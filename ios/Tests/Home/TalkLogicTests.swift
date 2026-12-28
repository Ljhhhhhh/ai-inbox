import XCTest
@testable import Fubiao

final class TalkTextTests: XCTestCase {
    private func said(_ text: String, fromUser: Bool = true, kind: String = "text", status: String = "succeeded",
                      attachments: [InboxAttachment] = []) -> RecordMessage {
        RecordMessage(id: UUID(), fromUser: fromUser, kind: kind, text: text, status: status,
                      attachments: attachments, createdAt: Date(timeIntervalSince1970: 0))
    }

    func testQuickRepliesAreNotShownAsTheUsersWords() {
        let lines = TalkText.lines([
            said("给谁用？", fromUser: false, kind: "question"), said(TalkText.pass),
            said("多久用一次？", fromUser: false, kind: "question"), said(TalkText.rephrase),
            said("换个说法：一周几次？", fromUser: false, kind: "question"), said("两三次"),
        ])
        XCTAssertEqual(lines.map(\.message.text), ["给谁用？", "多久用一次？", "换个说法：一周几次？", "两三次"])
        XCTAssertEqual(lines.map(\.note), ["这题没答，换了一题", "这题没答，换了个问法", "", ""])
    }

    /// 没发出去的要留着，好让人撤回；前面没有问题可挂时也原样留着。
    func testUnsentOrOrphanQuickReplyStays() {
        let waiting = TalkText.lines([said("给谁用？", fromUser: false, kind: "question"),
                                      said(TalkText.pass, status: "waiting")])
        XCTAssertEqual(waiting.count, 2)
        XCTAssertEqual(TalkText.lines([said(TalkText.pass)]).count, 1)
    }

    func testAskIsSplitFromTheLeadIn() {
        XCTAssertEqual(TalkText.splitAsk("明白了。\n那给谁用？").lead, "明白了。")
        XCTAssertEqual(TalkText.splitAsk("明白了。\n那给谁用？").ask, "那给谁用？")
        XCTAssertEqual(TalkText.splitAsk("先记下。\n就这样。").lead, "")
    }

    func testEveryBlockedStateSaysWhy() {
        for gate in [ServerGate.unpaired, .reconnect, .blocked, .notAuthorized, .noConsent] {
            XCTAssertNotNil(TalkText.notice(gate, storedOnly: false))
            XCTAssertFalse(TalkText.canSend(gate, storedOnly: false))
        }
        XCTAssertNotNil(TalkText.notice(.ready, storedOnly: true))
        XCTAssertFalse(TalkText.canSend(.ready, storedOnly: true))
        XCTAssertNotNil(TalkText.notice(.offline, storedOnly: false))
        XCTAssertTrue(TalkText.canSend(.offline, storedOnly: false))
        XCTAssertNil(TalkText.notice(.ready, storedOnly: false))
    }

    func testSkillsFollowTheRecordKind() {
        let all = [RecordSkill(id: "think", name: "主动思考", detail: "", interactive: false, appliesTo: ["idea"]),
                   RecordSkill(id: "grill_me", name: "追问", detail: "", interactive: true, appliesTo: ["idea"])]
        XCTAssertEqual(TalkText.skills(all, kind: .idea).map(\.id), ["grill_me"])
        XCTAssertTrue(TalkText.skills(all, kind: .task).isEmpty)
    }
}

/// 只记草稿，别的沿用内存存储。交出去和撤回时怎么动草稿照真存储；真存储的事务另在 Tests/Store 里验。
private actor DraftStore: InboxStore, InboxRecordsStub {
    let inner: MemoryInboxStore
    private var drafts: [UUID: TalkDraft] = [:]
    private var failing = false

    init(_ inner: MemoryInboxStore) { self.inner = inner }

    func fail(_ value: Bool) { failing = value }
    func load() async throws -> InboxSnapshot { try await inner.load() }
    func saveDraft(_ draft: InboxDraft) async throws { try await inner.saveDraft(draft) }
    func apply(_ change: InboxChange) async throws -> InboxReceipt { try await inner.apply(change) }
    func undo(_ id: UUID) async throws -> InboxSnapshot { try await inner.undo(id) }
    func reconcileReminders() async throws -> InboxSnapshot { try await inner.reconcileReminders() }

    func chatDraft(_ itemID: UUID) async throws -> TalkDraft { drafts[itemID] ?? TalkDraft() }

    func editChatDraft(_ itemID: UUID, _ change: TalkDraft.Change) async throws -> TalkDraft {
        if failing { throw MemoryInboxStore.Failure.refused }
        var draft = drafts[itemID] ?? TalkDraft()
        draft.apply(change)
        drafts[itemID] = draft
        return draft
    }

    func sent(_ message: OutgoingMessage) {
        if drafts[message.itemID]?.id == message.id { drafts[message.itemID] = nil }
    }

    func withdrawn(_ words: String, _ files: [InboxAttachment], of itemID: UUID) {
        guard words != TalkDraft.pass, words != TalkDraft.rephrase else { return }
        var draft = drafts[itemID] ?? TalkDraft()
        draft.prepend(words, files)
        drafts[itemID] = draft
    }
}

/// 只记下收到了什么；按消息编号去重，同真存储。
private actor FakeTalk: InboxAssistantStub {
    private let drafts: DraftStore
    init(_ drafts: DraftStore) { self.drafts = drafts }
    private(set) var sent: [OutgoingMessage] = []
    private var rows: [RecordMessage] = []
    private var refuses = false
    private var slow = false

    func refuse(_ value: Bool) { refuses = value }
    func holdSync() { slow = true }
    func release() { slow = false }

    func messages(_ itemID: UUID) async throws -> [RecordMessage] { rows }

    func send(_ message: OutgoingMessage) async throws {
        if refuses { throw InboxActionError.storedOnly }
        if !rows.contains(where: { $0.id == message.id }) {
            await drafts.sent(message)
            sent.append(message)
            rows.append(RecordMessage(id: message.id, fromUser: true, text: message.text, status: "waiting",
                                      attachments: message.attachments, createdAt: Date()))
            rows.append(RecordMessage(id: message.replyID, fromUser: false, status: "waiting", replyTo: message.id,
                                      createdAt: Date()))
        }
        while slow { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// 同真存储：没发出去的直接撤掉。
    func stop(replyID: UUID, itemID: UUID) async throws {
        guard let asked = rows.first(where: { $0.id == replyID })?.replyTo,
              let said = rows.first(where: { $0.id == asked }) else { return }
        await drafts.withdrawn(said.text, said.attachments, of: itemID)
        rows.removeAll { $0.id == replyID || $0.id == asked }
    }
}

@MainActor
final class TalkSessionTests: XCTestCase {
    private var model: HomeModel!
    private var assistant: FakeTalk!
    private var defaults: UserDefaults!
    private var drafts: DraftStore!
    private let item = UUID()

    override func setUp() async throws {
        let suite = "talk-" + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let store = MemoryInboxStore()
        drafts = DraftStore(store)
        model = HomeModel(store: drafts, media: FakeMedia(store: store), local: defaults,
                          calendar: HomeFixture.calendar, clock: { HomeFixture.now })
        await model.load()
        assistant = FakeTalk(drafts)
    }

    /// 和进页面一样：建好就读一遍。
    private func session() async -> TalkSession {
        let talk = TalkSession(model: model, assistant: assistant, id: item)
        await talk.load()
        return talk
    }

    private func waitFor(_ condition: @escaping @MainActor () async -> Bool) async {
        for _ in 0..<400 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("没等到")
    }

    func testDraftSurvivesLeavingAndRefusalAndKeepsItsIdentity() async {
        let first = await session()
        first.type("先收着")
        await first.flush()
        let id = first.draft.id
        await assistant.refuse(true)
        await first.send()
        XCTAssertEqual(first.draft.text, "先收着")
        XCTAssertNotNil(first.problem)

        let back = await session()
        XCTAssertEqual(back.draft.text, "先收着")
        XCTAssertEqual(back.draft.id, id)
        back.type("改过了")
        await back.flush()
        XCTAssertNotEqual(back.draft.id, id)
    }

    /// 字没存进本机时留在框里、不发；存上了才能发。
    func testWordsThatWereNotSavedStayAndAreNotSent() async {
        let talk = await session()
        await drafts.fail(true)
        talk.type("存不上")
        await talk.load()
        XCTAssertEqual(talk.draft.text, "存不上")
        XCTAssertNotNil(talk.problem)
        await talk.send()
        var count = await assistant.sent.count
        XCTAssertEqual(count, 0)

        await drafts.fail(false)
        talk.type("存上了")
        await talk.send()
        count = await assistant.sent.count
        XCTAssertEqual(count, 1)
        XCTAssertTrue(talk.draft.isEmpty)
    }

    /// 同步还没回来时离开又进来：话已经在本机，草稿清掉，不会发第二遍。
    func testComingBackWhileSyncingDoesNotSendTwice() async {
        await assistant.holdSync()
        let first = await session()
        first.type("只说一次")
        let sending = Task { await first.send() }
        await waitFor { first.draft.isEmpty }
        await waitFor { !first.sending }

        let back = await session()
        XCTAssertTrue(back.draft.isEmpty)
        await back.send()
        let count = await assistant.sent.count
        XCTAssertEqual(count, 1)
        await assistant.release()
        await sending.value
    }

    func testWithdrawingPutsTheWordsBack() async throws {
        let talk = await session()
        talk.type("撤回我")
        await talk.send()
        talk.type("后写的")
        await talk.flush()
        let reply = try XCTUnwrap(talk.messages?.last)
        await talk.stop(reply)
        XCTAssertEqual(talk.draft.text, "撤回我\n后写的")
    }

    func testQuickReplyLeavesDraftAlone() async {
        let talk = await session()
        talk.type("写到一半")
        await talk.quick(TalkText.pass)
        XCTAssertEqual(talk.draft.text, "写到一半")
        let words = await assistant.sent.map(\.text)
        XCTAssertEqual(words, [TalkText.pass])
    }

    func testInterruptedRecordingIsNotSent() async {
        let talk = await session()
        await talk.voice(FakeMedia.attachment(), released: false)
        let count = await assistant.sent.count
        XCTAssertEqual(count, 0)
        XCTAssertEqual(talk.draft.attachments.count, 1)

        await assistant.refuse(true)
        await talk.voice(FakeMedia.attachment(), released: true)
        XCTAssertEqual(talk.draft.attachments.count, 2)

        await assistant.refuse(false)
        await talk.voice(FakeMedia.attachment(), released: true)
        let sent = await assistant.sent
        XCTAssertEqual(sent.map(\.attachments.count), [1])
        XCTAssertEqual(talk.draft.attachments.count, 2)
    }

    /// 相册和文件的副本拿掉就删；录音只从这句话里拿掉，原件留给首页找回。
    func testRemovingAttachmentsKeepsRecordings() async throws {
        let talk = await session()
        await talk.stage(URL(fileURLWithPath: "/tmp/a.pdf"), kind: .file, filename: "a.pdf", mimeType: nil, location: nil)
        await talk.voice(FakeMedia.attachment(), released: false)
        let reopened = await session()
        XCTAssertEqual(reopened.draft.attachments.map(\.kind), [.file, .audio])

        let media = try XCTUnwrap(model.media as? FakeMedia)
        let file = talk.draft.attachments[0].id
        await talk.remove(file)
        await talk.remove(talk.draft.attachments[0].id)
        let discarded = await media.discarded
        XCTAssertEqual(discarded, [file])
        let emptied = await session()
        XCTAssertTrue(emptied.draft.isEmpty)
    }

    func testRecorderHandsOverInsteadOfMakingARecord() async {
        var handed: [Bool] = []
        let recorder = VoiceRecorder(model: model, microphone: Microphone(declared: true, access: { .granted },
                                                                          request: { true }),
                                     interval: .milliseconds(5)) { _, released in handed.append(released) }
        XCTAssertTrue(recorder.start(.tap))
        XCTAssertEqual(recorder.session?.gesture.offersChoice, false)
        await waitFor { recorder.session?.elapsed == 3 }
        recorder.end(.saveOnly)
        await recorder.settle()
        XCTAssertTrue(recorder.start(.tap))
        await waitFor { recorder.session?.elapsed == 3 }
        recorder.keep()
        await recorder.settle()
        await model.drain()
        XCTAssertEqual(handed, [true, false])
        XCTAssertTrue(model.items.isEmpty)
    }
}
