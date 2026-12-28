import Observation
import XCTest
@testable import Fubiao

@MainActor
final class HomeModelTests: XCTestCase {
    private func makeModel(_ store: MemoryInboxStore, undoWindow: TimeInterval = 4) async -> HomeModel {
        let model = HomeModel(store: store, calendar: HomeFixture.calendar, undoWindow: { undoWindow },
                              clock: { HomeFixture.now })
        await model.load()
        return model
    }

    func testReceiptAppearsBeforeTheListIsRebuilt() async throws {
        let model = await makeModel(MemoryInboxStore())
        model.setText("先给回执")
        @MainActor final class Seen { var listed: Int? }
        let seen = Seen()
        // onChange 在回执写入那一刻、同一条线程上调用。
        withObservationTracking { _ = model.toast } onChange: {
            MainActor.assumeIsolated { seen.listed = model.items.count }
        }
        let id = await model.capture()
        XCTAssertEqual(seen.listed, 0, "回执出来时列表还没换")
        XCTAssertEqual(model.items.map(\.id), [try XCTUnwrap(id)], "返回时列表已经换好")
    }

    func testCaptureClearsDraftOnlyAfterStoreSucceeds() async {
        let store = MemoryInboxStore()
        let model = await makeModel(store)
        model.setText("先记一句")
        let id = await model.capture()
        XCTAssertNotNil(id)
        XCTAssertEqual(model.draft, InboxDraft())
        XCTAssertEqual(model.items.map(\.text), ["先记一句"])
        XCTAssertEqual(model.toast?.action, .captured)
        XCTAssertNotNil(model.toast?.undoID)
    }

    func testReceiptStaysOnItsPageAndKeepsUndo() async throws {
        let model = await makeModel(MemoryInboxStore(), undoWindow: 60)
        model.setText("先记一句")
        let captured = await model.capture()
        let id = try XCTUnwrap(captured)
        _ = await model.complete(id)
        let receipt = try XCTUnwrap(model.visibleToast)
        XCTAssertNotNil(receipt.undoID)

        model.moved(toDepth: 1)
        XCTAssertNil(model.visibleToast, "进了别的页面不露面")
        model.moved(toDepth: 0)
        XCTAssertEqual(model.visibleToast?.id, receipt.id, "退回来还能撤销")
        XCTAssertEqual(model.visibleToast?.undoID, receipt.undoID)

        // 在详情页删掉或做完后退回首页，回执跟着回去，再往里走就收着。
        model.moved(toDepth: 1)
        model.announce("在里层说的话")
        model.moved(toDepth: 0)
        XCTAssertEqual(model.visibleToast?.title, "在里层说的话")
        model.moved(toDepth: 1)
        XCTAssertNil(model.toast, "没有可撤销的内容，换页就收掉")
    }

    func testHiddenReceiptIsDroppedWhenUndoExpires() async throws {
        let model = HomeModel(store: MemoryInboxStore(), undoWindow: { 0.6 })
        await model.load()
        model.setText("先记一句")
        _ = await model.capture()
        XCTAssertNotNil(model.visibleToast?.undoID)
        model.moved(toDepth: 1)
        try await Task.sleep(for: .seconds(1.2))
        XCTAssertNil(model.toast)
    }

    func testFailedCaptureKeepsTextAndRetryReusesID() async {
        let store = MemoryInboxStore()
        let model = await makeModel(store)
        model.setText("别丢了这句")
        await store.failNextApply()
        let failed = await model.capture()
        XCTAssertNil(failed)
        XCTAssertEqual(model.draft.text, "别丢了这句")
        XCTAssertNotNil(model.panelError)
        XCTAssertNil(model.toast)
        await model.drain()
        let kept = await store.snapshot
        XCTAssertEqual(kept.draft.text, "别丢了这句")

        let retried = await model.capture()
        let ids = await store.captureIDs
        XCTAssertNotNil(retried)
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(ids[0], ids[1])
    }

    func testQuickTypingNeverLeavesAnOlderDraftOnDisk() async {
        let store = MemoryInboxStore()
        let model = await makeModel(store)
        for text in ["一", "一二", "一二三"] { model.setText(text) }
        await model.drain()
        let saved = await store.savedDrafts
        XCTAssertEqual(saved.last?.text, "一二三")
    }

    func testSubmittedDraftIsNotOverwrittenByTypingSave() async {
        let store = MemoryInboxStore()
        let model = await makeModel(store)
        model.setText("马上收下")
        _ = await model.capture()
        await model.drain()
        let snapshot = await store.snapshot
        XCTAssertEqual(snapshot.draft, InboxDraft())
    }

    func testWrittenClockTimeIsShownThenApplied() async {
        let store = MemoryInboxStore()
        let model = await makeModel(store)
        model.setText("提醒我明天9点交材料")
        XCTAssertEqual(model.panelTime, .written(HomeFixture.date(27, 9)))
        XCTAssertNil(model.draft.reminderAt, "收下前不把识别出的时间写进草稿")
        let id = await model.capture()
        XCTAssertEqual(id.flatMap(model.item)?.reminderAt, HomeFixture.date(27, 9))
    }

    func testCaptureParsesWrittenTimeOnTheDayItIsSubmitted() async throws {
        var time = HomeFixture.date(26, 23, 59)
        let model = HomeModel(store: MemoryInboxStore(), calendar: HomeFixture.calendar, clock: { time })
        await model.load()
        model.setText("提醒我明天9点交材料")
        XCTAssertEqual(model.panelTime, .written(HomeFixture.date(27, 9)))

        time = HomeFixture.date(27, 0, 1)
        let captured = await model.capture()
        let id = try XCTUnwrap(captured)
        XCTAssertEqual(model.item(id)?.reminderAt, HomeFixture.date(28, 9))
        XCTAssertEqual(model.toast?.detail, "明天 09:00，本机提醒待登记")
    }

    func testCaptureChecksChosenTimeAgainstTheCurrentMinute() async {
        var time = HomeFixture.date(26, 10)
        let model = HomeModel(store: MemoryInboxStore(), calendar: HomeFixture.calendar, clock: { time })
        await model.load()
        model.setText("交材料")
        model.chooseTime(HomeFixture.date(26, 10, 1))

        time = HomeFixture.date(26, 10, 1)
        let captured = await model.capture()
        XCTAssertNil(captured)
        XCTAssertEqual(model.draft.text, "交材料")
        XCTAssertEqual(model.panelError, "这个提醒时间已经过去了，请换一个时间。")
    }

    func testCaptureDoesNotKeepAnExpiredTimeInferredFromText() async throws {
        var time = HomeFixture.date(26, 10)
        let model = HomeModel(store: MemoryInboxStore(), calendar: HomeFixture.calendar, clock: { time })
        await model.load()
        model.setText("提醒我今天10点01分交材料")
        XCTAssertEqual(model.panelTime, .written(HomeFixture.date(26, 10, 1)))

        time = HomeFixture.date(26, 10, 1)
        let captured = await model.capture()
        let id = try XCTUnwrap(captured)
        XCTAssertNil(model.item(id)?.reminderAt)
        XCTAssertNil(model.toast?.detail)
    }

    func testVagueTimeNeedsATapAndCanBeDeclined() async {
        let model = await makeModel(MemoryInboxStore())
        model.setText("提醒我明天下午交材料")
        XCTAssertEqual(model.panelTime, .suggested(HomeFixture.date(27, 15)))
        model.removeReminder()
        XCTAssertEqual(model.panelTime, .off)
        let id = await model.capture()
        XCTAssertNotNil(id)
        XCTAssertNil(id.flatMap(model.item)?.reminderAt)
    }

    func testDecliningAReminderSurvivesARestart() async {
        let store = MemoryInboxStore()
        let first = await makeModel(store)
        first.setText("提醒我明天9点交材料")
        first.removeReminder()
        await first.drain()

        let restored = await makeModel(store)
        XCTAssertEqual(restored.panelTime, .off)
        let id = await restored.capture()
        XCTAssertNotNil(id)
        XCTAssertNil(id.flatMap(restored.item)?.reminderAt)

        restored.setText("提醒我明天9点再交一次")
        XCTAssertEqual(restored.panelTime, .written(HomeFixture.date(27, 9)), "只对那一条生效")
    }

    func testEveryWriteAsksForTheSameUndoWindow() async {
        let item = HomeFixture.item("交材料", kind: .task, remind: HomeFixture.date(26, 15))
        let store = MemoryInboxStore(items: [item])
        let model = await makeModel(store, undoWindow: 20)
        model.setText("一条")
        _ = await model.capture()
        _ = await model.reschedule(item.id, to: HomeFixture.date(27, 9))
        model.beginEdit(item.id)
        model.setEditingText(item.id, "改过")
        _ = await model.commitEdit(item.id)
        _ = await model.complete(item.id)
        let windows = await store.undoWindows
        XCTAssertEqual(windows, [20, 20, 20, 20])
    }

    func testPickingAnotherKindDropsTheReminder() async {
        let model = await makeModel(MemoryInboxStore())
        model.setText("交材料")
        model.chooseTime(HomeFixture.date(27, 9))
        model.chooseKind(.note)
        XCTAssertNil(model.draft.reminderAt)
        XCTAssertEqual(model.panelTime, .hidden)
    }

    func testPastTimeIsRefused() async {
        let model = await makeModel(MemoryInboxStore())
        model.setText("过去的事")
        model.chooseTime(HomeFixture.date(25, 9))
        let id = await model.capture()
        XCTAssertNil(id)
        XCTAssertNotNil(model.panelError)
    }

    func testCompletingTheLastReminderFromSeaThenUndo() async {
        let item = HomeFixture.item("交材料", kind: .task, remind: HomeFixture.date(26, 15))
        let model = await makeModel(MemoryInboxStore(items: [item]))
        XCTAssertEqual(model.headline.kind, .today)
        let done = await model.complete(item.id, fromSea: true)
        XCTAssertTrue(done)
        XCTAssertEqual(model.headline.kind, .justDone)
        guard let undo = model.justDoneUndo else { return XCTFail("应当能撤销") }
        let undone = await model.undo(undo)
        XCTAssertTrue(undone)
        XCTAssertEqual(model.headline.kind, .today)
    }

    func testUndoEntryPointsDisappearWhenTheTokenExpires() async throws {
        let item = HomeFixture.item("交材料", kind: .task, remind: HomeFixture.date(26, 15))
        let store = MemoryInboxStore(items: [item])
        await store.expireUndoAfter(0.3)
        let model = await makeModel(store)
        _ = await model.complete(item.id, fromSea: true)
        XCTAssertNotNil(model.justDoneUndo)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(model.justDoneUndo)
        XCTAssertNil(model.toast?.undoID)
        XCTAssertEqual(model.headline.kind, .justDone, "只收起撤销入口")
    }

    func testEditStaysInBufferWhenSaveFails() async {
        let store = MemoryInboxStore(items: [HomeFixture.item("原文")])
        let model = await makeModel(store)
        let id = model.items[0].id
        model.beginEdit(id)
        model.setEditingText(id, "改过的正文")
        await store.failNextApply()
        let saved = await model.commitEdit(id)
        XCTAssertFalse(saved)
        XCTAssertEqual(model.editingText(id), "改过的正文")
        XCTAssertEqual(model.items[0].text, "原文")
        await model.commitAllEdits()
        XCTAssertEqual(model.items[0].text, "改过的正文")
        XCTAssertFalse(model.isEditing(id))
    }

    func testEmptyEditKeepsTheOriginalText() async {
        let model = await makeModel(MemoryInboxStore(items: [HomeFixture.item("原文")]))
        let id = model.items[0].id
        model.beginEdit(id)
        model.setEditingText(id, "  \n ")
        let saved = await model.commitEdit(id)
        XCTAssertTrue(saved)
        XCTAssertEqual(model.items[0].text, "原文")
    }
}

/// 通知系统迟迟不回时，写入和回执不能跟着卡住。
@MainActor
final class SlowReminderTests: XCTestCase {
    /// 卡住的话在这里超时失败，不让整套测试挂死。
    private func finishes(_ name: String, _ work: @escaping @MainActor () async -> Void) async {
        let done = expectation(description: name)
        Task {
            await work()
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 2)
    }

    func testWritesAndReceiptsDoNotWaitForReminderReconcile() async throws {
        let store = MemoryInboxStore()
        let gate = Gate()
        await store.holdReconcile { await gate.wait() }
        let model = HomeModel(store: store)
        await finishes("读出记录") { await model.load() }
        XCTAssertEqual(model.phase, .ready)

        model.setText("交水电费")
        model.chooseTime(Date().addingTimeInterval(3600))
        var captured: UUID?
        await finishes("收下") { captured = await model.capture() }
        let id = try XCTUnwrap(captured)
        XCTAssertFalse(model.saving)
        XCTAssertEqual(model.toast?.action, .captured)
        XCTAssertNotNil(model.toast?.undoID)

        model.setText("下一句草稿")
        model.flushDraft()
        await finishes("存草稿") { await model.drain() }
        let draft = await store.snapshot.draft
        XCTAssertEqual(draft.text, "下一句草稿")

        await finishes("完成") { _ = await model.complete(id) }
        XCTAssertEqual(model.toast?.action, .completed)
        XCTAssertNotNil(model.item(id)?.completedAt)

        let completed = try XCTUnwrap(model.toast)
        var undone = false
        await finishes("撤销") { undone = await model.undo(completed) }
        XCTAssertTrue(undone)
        XCTAssertNil(model.item(id)?.completedAt)

        let later = Date().addingTimeInterval(7200)
        var moved = false
        await finishes("改期") { moved = await model.reschedule(id, to: later) }
        XCTAssertTrue(moved)
        XCTAssertEqual(model.toast?.action, .rescheduled)

        model.setText("核对卡着时又记一句")
        await finishes("再收下") { _ = await model.capture() }
        XCTAssertEqual(model.items.count, 2)

        // 迟到的核对带着旧快照回来，新内容和新时间都要留着。
        gate.open()
        try await Task.sleep(for: .milliseconds(100))
        await finishes("队列清空") { await model.drain() }
        XCTAssertEqual(model.items.count, 2)
        XCTAssertEqual(model.item(id)?.reminderAt, later)
    }
}

@MainActor
final class Gate {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var opened = false

    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        opened = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}
