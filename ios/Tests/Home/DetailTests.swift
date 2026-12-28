import Foundation
import XCTest
@testable import Fubiao

/// 只做详情页要用的几样改动，记下调用顺序。
private actor RecordStore: InboxStore, InboxRecordsStub {
    enum Failure: Error { case refused }

    private(set) var snapshot: InboxSnapshot
    private(set) var log: [String] = []
    private var failAfter: Int?
    private var undos: [UUID: InboxSnapshot] = [:]

    init(_ items: [InboxItem]) { snapshot = InboxSnapshot(items: items) }

    /// 再成功 `count` 次写入以后开始失败。
    func fail(after count: Int) { failAfter = count }

    func load() async throws -> InboxSnapshot { snapshot }
    func saveDraft(_ draft: InboxDraft) async throws { snapshot.draft = draft }
    func reconcileReminders() async throws -> InboxSnapshot { snapshot }

    func apply(_ change: InboxChange) async throws -> InboxReceipt {
        guard case .edit(let item, let text) = change else { throw Failure.refused }
        return try write(item, "body") { $0 = $0.copy(text: text) }
    }

    func edit(_ item: InboxItem, _ edit: RecordEdit, undoWindow: TimeInterval) async throws -> InboxReceipt {
        try write(item, "\(edit)") { value in
            switch edit {
            case .title(let title): value.title = title
            case .note(let note): value.shareNote = note
            case .archived(let on): value.archived = on
            case .bookmarked(let on): value.bookmarked = on
            case .taskStatus(let status): value.taskStatus = status
            case .kind: break
            }
        }
    }

    func delete(_ item: InboxItem, removeExternalCopies: Bool, undoWindow: TimeInterval) async throws -> InboxReceipt {
        log.append("delete \(removeExternalCopies)")
        let token = UUID()
        undos[token] = snapshot
        snapshot.items.removeAll { $0.id == item.id }
        return InboxReceipt(snapshot: snapshot, undoID: token, undoUntil: Date().addingTimeInterval(4))
    }

    func setRead(_ id: UUID, _ read: Bool) async throws {
        log.append("read \(read)")
        if let index = snapshot.items.firstIndex(where: { $0.id == id }) {
            snapshot.items[index].read = read
            snapshot.items[index].unread = !read
        }
    }

    func undo(_ id: UUID) async throws -> InboxSnapshot {
        guard let before = undos.removeValue(forKey: id) else { throw Failure.refused }
        snapshot = before
        return before
    }

    /// 同真存储：版本对不上就拒绝，归档的挪到 `archived`。
    private func write(_ item: InboxItem, _ name: String, _ change: (inout InboxItem) -> Void) throws -> InboxReceipt {
        if let left = failAfter {
            if left == 0 { throw Failure.refused }
            failAfter = left - 1
        }
        guard let current = (snapshot.items + snapshot.archived).first(where: { $0.id == item.id }),
              current.revision == item.revision else { throw Failure.refused }
        log.append(name)
        let token = UUID()
        undos[token] = snapshot
        var next = current
        change(&next)
        next = next.copy(revision: current.revision + 1)
        snapshot.items.removeAll { $0.id == item.id }
        snapshot.archived.removeAll { $0.id == item.id }
        if next.archived { snapshot.archived.append(next) } else { snapshot.items.append(next) }
        return InboxReceipt(snapshot: snapshot, undoID: token, undoUntil: Date().addingTimeInterval(4))
    }
}

private extension InboxItem {
    func copy(text: String? = nil, revision: Int? = nil) -> InboxItem {
        var next = InboxItem(id: id, createdAt: createdAt, kind: kind, text: text ?? self.text, completedAt: completedAt,
                             reminderAt: reminderAt, reminderState: reminderState, revision: revision ?? self.revision)
        next.title = title
        next.shareNote = shareNote
        next.taskStatus = taskStatus
        next.bookmarked = bookmarked
        next.archived = archived
        next.read = read
        next.unread = unread
        next.attachments = attachments
        return next
    }
}

@MainActor
final class RecordPageTests: XCTestCase {
    private func makeModel(_ store: RecordStore) async -> HomeModel {
        let model = HomeModel(store: store, calendar: HomeFixture.calendar, clock: { HomeFixture.now })
        await model.load()
        return model
    }

    func testArchiveLeavesHomeButStaysReachableAndCanBeUndone() async {
        let item = HomeFixture.item("一篇想法")
        let model = await makeModel(RecordStore([item]))
        let done = await model.setArchived(item.id, true)
        XCTAssertTrue(done)
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertEqual(model.item(item.id)?.archived, true)
        XCTAssertEqual(model.toast?.title, "归档了，搜索里还能找到")
        let found = HomeList.search(model.items + model.archived, query: "想法", dates: model.dates)
        XCTAssertEqual(found.first?.excerpt.hasPrefix("已归档"), true)

        let undone = await model.undo(model.toast!)
        XCTAssertTrue(undone)
        XCTAssertEqual(model.items.map(\.id), [item.id])
    }

    func testDeleteCommitsTheOpenEditFirstSoUndoBringsItBack() async {
        let item = HomeFixture.item("原来的字")
        let store = RecordStore([item])
        let model = await makeModel(store)
        model.beginEdit(item.id)
        model.setEditingText(item.id, "改过的字")
        let done = await model.delete(item.id, removeExternalCopies: false)
        XCTAssertTrue(done)
        let log = await store.log
        XCTAssertEqual(log, ["body", "delete false"])
        XCTAssertNil(model.item(item.id))
        _ = await model.undo(model.toast!)
        XCTAssertEqual(model.item(item.id)?.text, "改过的字")
    }

    func testSavingSeveralFieldsUsesTheNewRevisionEachTime() async {
        let item = HomeFixture.item("正文")
        let store = RecordStore([item])
        let model = await makeModel(store)
        let saved = await model.save(item.id, RecordChanges(title: "标题", note: "备注", text: "新正文"))
        XCTAssertTrue(saved)
        XCTAssertEqual(model.item(item.id)?.title, "标题")
        XCTAssertEqual(model.item(item.id)?.shareNote, "备注")
        XCTAssertEqual(model.item(item.id)?.text, "新正文")
        XCTAssertEqual(model.toast?.title, "改好了，已存本机")
    }

    func testHalfSavedEditSaysSo() async {
        let item = HomeFixture.item("正文")
        let store = RecordStore([item])
        let model = await makeModel(store)
        await store.fail(after: 1)
        let saved = await model.save(item.id, RecordChanges(title: "标题", text: "新正文"))
        XCTAssertFalse(saved)
        XCTAssertEqual(model.toast?.title, "只存上了一部分，草稿还在，再点一次保存。")
        XCTAssertEqual(model.item(item.id)?.text, "正文")
    }

    func testReadMarksOnlyWhereTheServerReportsThem() async {
        var item = HomeFixture.item("文章", kind: .article)
        let store = RecordStore([item])
        let model = await makeModel(store)
        let ignored = await model.setRead(item.id, true)
        XCTAssertFalse(ignored)

        item.read = false
        item.unread = true
        let known = RecordStore([item])
        let second = await makeModel(known)
        let marked = await second.setRead(item.id, true, announcing: false)
        XCTAssertTrue(marked)
        XCTAssertEqual(second.item(item.id)?.unread, false)
        XCTAssertNil(second.toast)
    }
}

final class ReadingTests: XCTestCase {
    private func detail(_ processing: InboxProcessing? = nil,
                        _ change: (inout RecordDetail) -> Void = { _ in }) -> RecordDetail {
        var item = HomeFixture.item("https://example.com/a", kind: .article)
        item.read = false
        item.processing = processing
        var detail = RecordDetail(item: item, title: "一篇", poster: PosterContent(title: "一篇", text: item.text,
                                                                                   capturedAt: item.createdAt))
        detail.source = RecordSource(kind: "web", url: URL(string: "https://example.com/a"))
        detail.synced = true
        change(&detail)
        return detail
    }

    private let summary = RecordAnalysis(summary: "提炼的话")

    func testStatesFollowWhatIsOnThisPhone() {
        XCTAssertEqual(Reading(detail: detail(), paired: false).state, .local)
        XCTAssertEqual(Reading(detail: detail { $0.extraction = ContentExtraction(state: "pending") }, paired: true).state,
                       .fetching)
        XCTAssertEqual(Reading(detail: detail { $0.processing = ProcessingProgress(stage: "analyze", state: "running") },
                               paired: true).state, .analyzing)
        XCTAssertEqual(Reading(detail: detail { $0.extraction = ContentExtraction(state: "failed") }, paired: true).state,
                       .noBody)
        XCTAssertEqual(Reading(detail: detail { $0.analysis = summary }, paired: true).state, .ready)
        XCTAssertEqual(Reading(detail: detail {
            $0.analysis = summary
            $0.analysisStale = true
        }, paired: true).state, .stale)
    }

    func testRetryAsksForTheStepThatFailed() {
        let noBody = Reading(detail: detail { $0.extraction = ContentExtraction(state: "failed") }, paired: true)
        XCTAssertEqual(noBody.retryStage, "extract")
        XCTAssertTrue(noBody.needsAttention)
        let failed = Reading(detail: detail {
            $0.extraction = ContentExtraction(state: "succeeded")
            $0.processing = ProcessingProgress(stage: "analyze", state: "failed", message: "模型超时")
        }, paired: true)
        XCTAssertEqual(failed.retryStage, "analyze")
        XCTAssertEqual(failed.statusMessage, "模型超时")
        let manual = Reading(detail: detail {
            $0.extraction = ContentExtraction(state: "succeeded", manual: true)
        }, paired: true)
        XCTAssertNil(manual.retryStage)
    }

    func testNoRetryUntilServerMayProcess() {
        func stage(_ processing: InboxProcessing) -> String? {
            Reading(detail: detail(processing), paired: true).retryStage
        }
        XCTAssertNil(stage(.storageOnly))
        XCTAssertNil(stage(.needsConfirmation))
        XCTAssertEqual(stage(.allowed), "extract")
    }

    func testKeepsAskingOnlyWhileTheServerHasWork() {
        func awaits(_ processing: InboxProcessing? = .allowed, _ change: @escaping (inout RecordDetail) -> Void) -> Bool {
            Reading(detail: detail(processing) { $0.synced = true; $0.extraction = nil; $0.processing = nil; change(&$0) },
                    paired: true).awaitsServer
        }
        XCTAssertTrue(awaits { $0.extraction = ContentExtraction(state: "pending") }, "刚允许，任务还没建")
        XCTAssertTrue(awaits { $0.processing = ProcessingProgress(state: "running") })
        XCTAssertFalse(awaits(.storageOnly) { $0.extraction = ContentExtraction(state: "pending") })
        XCTAssertFalse(awaits { $0.extraction = ContentExtraction(state: "failed") })
        XCTAssertFalse(awaits { $0.synced = false; $0.processing = ProcessingProgress(state: "waiting") }, "还没传上去")
    }

    func testQueuedRequestSaysItIsOnlyOnThisPhone() {
        let queued = detail { $0.processing = ProcessingProgress(state: "waiting") }
        XCTAssertEqual(Reading(detail: queued, paired: true, online: false).statusTitle, "已排队，等联网")
        XCTAssertEqual(Reading(detail: queued, paired: false).statusTitle, "已存本机，连接后处理")
        XCTAssertFalse(Reading(detail: queued, paired: true).canAct)
    }

    func testPartialBodyIsSaidOut() {
        let partial = Reading(detail: detail {
            $0.analysis = RecordAnalysis(coverage: "partial", summary: "提炼")
        }, paired: true)
        XCTAssertEqual(partial.statusTitle, "只读到部分正文")
        XCTAssertEqual(partial.statusMessage, Reading.partialDefault)
    }

    func testSourceAndCaptureWords() {
        XCTAssertEqual(Reading.sourceLine(RecordSource(kind: "wechat", author: "某某")), "某某，来自公众号")
        XCTAssertEqual(Reading.sourceLine(RecordSource(kind: "github", siteName: "GitHub")), "GitHub")
        let dates = HomeFixture.dates
        XCTAssertEqual(Reading.capturedWords(HomeFixture.date(26, 9, 55), dates: dates), "刚刚收下")
        XCTAssertEqual(Reading.capturedWords(HomeFixture.date(26, 9, 30), dates: dates), "30 分钟前收下")
        XCTAssertEqual(Reading.capturedWords(HomeFixture.date(25, 8), dates: dates), "昨天 08:00 收下")
    }

    func testAssessmentToneAndReadToggle() {
        let bait = RecordAnalysis.Assessment(dimension: "clickbait", label: "标题党", level: "high", levelLabel: "高",
                                             reason: "")
        XCTAssertEqual(Reading.tone(bait), -1)
        let ready = detail { $0.analysis = summary }
        XCTAssertTrue(Reading.canToggleRead(ready.item, detail: ready))
        XCTAssertFalse(Reading.canToggleRead(ready.item, detail: detail()))
    }

    func testOtherDeviceRingsOnlyWithLiveReminder() {
        var rings = detail { $0.otherDeviceRings = true }
        func words(remind: Date? = HomeFixture.date(27, 9), done: Date? = nil, status: String? = nil) -> [String] {
            var item = HomeFixture.item("交房租", kind: .task, done: done, remind: remind)
            item.taskStatus = status
            return Reading.placement(item, detail: rings, now: HomeFixture.now)
        }
        XCTAssertEqual(words(), ["另一台设备也会响"])
        XCTAssertEqual(words(remind: nil), [], "没有提醒就不会响")
        XCTAssertEqual(words(remind: HomeFixture.now), [], "到点以后不再说会响")
        XCTAssertEqual(words(status: "dropped"), [], "取消了的事不会响")
        XCTAssertEqual(words(done: HomeFixture.date(26, 20)), [])
        rings.otherDeviceRings = nil
        XCTAssertEqual(words(), [], "未知时不写")
    }

    func testReminderHistorySkipsUnknownActions() {
        let at = HomeFixture.date(26, 20)
        XCTAssertEqual(HomeText.historyWord(ReminderChange(action: "rescheduled", remindAt: at, at: at),
                                            dates: HomeFixture.dates), "改到 今天 20:00")
        XCTAssertNil(HomeText.historyWord(ReminderChange(action: "later-version", at: at), dates: HomeFixture.dates))
        let cancelled = ReminderChange(action: "cancelled", at: at)
        XCTAssertEqual(HomeText.historyWord(cancelled, dates: HomeFixture.dates), "取消了提醒")
        XCTAssertEqual(HomeText.historyWord(cancelled, dates: HomeFixture.dates, dropped: true), "取消了这件事")
    }
}

final class EditDraftTests: XCTestCase {
    private func item(title: String? = "原标题", text: String = "正文") -> InboxItem {
        var item = HomeFixture.item(text)
        item.title = title
        return item
    }

    func testOnlyChangedFieldsAreWritten() throws {
        let original = item()
        var draft = EditDraft()
        draft.set(.title, "  新标题  ", of: original)
        draft.set(.body, "正文", of: original)
        XCTAssertEqual(try draft.changes(to: original), RecordChanges(title: "新标题"))
    }

    func testRefusesEmptyTitleAndEmptyBody() {
        let original = item()
        var draft = EditDraft()
        draft.set(.title, " ", of: original)
        XCTAssertThrowsError(try draft.changes(to: original)) { XCTAssertEqual($0 as? EditDraft.Problem, .emptyTitle) }
        var body = EditDraft()
        body.set(.body, "\n", of: original)
        XCTAssertThrowsError(try body.changes(to: original)) { XCTAssertEqual($0 as? EditDraft.Problem, .emptyBody) }
    }

    func testDeleteWarningSaysWhatReallyHappensAfterUndo() {
        let local = Reading.deleteWarning(item(), copies: 0, onServer: false)
        XCTAssertEqual(local, "过了撤销时间就找不回来。")
        let synced = Reading.deleteWarning(item(), copies: 2, onServer: true)
        XCTAssertTrue(synced.contains("在 App 里就找不回来"))
        XCTAssertTrue(synced.contains("暂存"))
        XCTAssertTrue(synced.contains("知识库 2 处"))
    }

    func testLengthIsCountedTheWayStorageCounts() {
        let original = item()
        // 一家三口的表情是 1 个显示字符、5 个标量。
        let family = "👨‍👩‍👧"
        var fits = EditDraft()
        fits.set(.title, String(repeating: family, count: 100), of: original)
        XCTAssertNoThrow(try fits.changes(to: original))
        var long = EditDraft()
        long.set(.title, String(repeating: family, count: 101), of: original)
        XCTAssertThrowsError(try long.changes(to: original)) { XCTAssertEqual($0 as? EditDraft.Problem, .longTitle) }
    }

    func testChangeElsewhereIsAConflictOnlyForTheSameField() {
        var draft = EditDraft()
        draft.set(.title, "我的标题", of: item())
        XCTAssertEqual(draft.conflicts(with: item(text: "别处改了正文")), [])
        XCTAssertEqual(draft.conflicts(with: item(title: "别处的标题")), [.title])
        XCTAssertEqual(draft.conflicts(with: item(title: "我的标题")), [])
    }

    func testDraftSurvivesRestartAndClears() {
        let defaults = UserDefaults(suiteName: "fubiao.edit.test")!
        defer { defaults.removePersistentDomain(forName: "fubiao.edit.test") }
        let original = item()
        var draft = EditDraft()
        draft.set(.note, "写到一半", of: original)
        draft.store(original.id, in: defaults)
        XCTAssertEqual(EditDraft.load(original.id, from: defaults), draft)
        EditDraft.clear(original.id, in: defaults)
        XCTAssertEqual(EditDraft.load(original.id, from: defaults), EditDraft())
    }
}
