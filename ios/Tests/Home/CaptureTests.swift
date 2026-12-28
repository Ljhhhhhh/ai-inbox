import Foundation
import XCTest
@testable import Fubiao

final class VoiceGestureTests: XCTestCase {
    func testLeftHysteresisAndCancelNeedsMostlyUpward() {
        var gesture = VoiceGesture()
        XCTAssertFalse(gesture.drag(left: 59, up: 0))
        XCTAssertTrue(gesture.drag(left: 60, up: 0))
        XCTAssertFalse(gesture.drag(left: 41, up: 0), "退到 40 以内才离开只存着")
        XCTAssertEqual(gesture.released, .saveOnly)
        XCTAssertTrue(gesture.drag(left: 40, up: 0))
        XCTAssertEqual(gesture.released, .think)

        _ = gesture.drag(left: 120, up: 90)
        XCTAssertEqual(gesture.released, .saveOnly, "斜着偏左算只存着，不丢录音")
        _ = gesture.drag(left: 80, up: 90)
        XCTAssertEqual(gesture.released, .cancel)
        XCTAssertEqual(gesture.kept, .saveOnly, "被打断时照当时的选择收下")
        _ = gesture.drag(left: 0, up: 83)
        XCTAssertNotEqual(gesture.released, .cancel)
    }

    func testWithoutChoiceLeftDoesNothing() {
        var gesture = VoiceGesture(offersChoice: false)
        XCTAssertFalse(gesture.drag(left: 200, up: 0))
        XCTAssertTrue(gesture.drag(left: 0, up: 100))
        XCTAssertEqual(gesture.released, .cancel)
    }

    func testReflectionNeedsCurrentConsent() {
        var status = SyncStatus()
        XCTAssertEqual(ReflectionAccess.of(nil), .unconnected)
        XCTAssertEqual(ReflectionAccess.of(status), .unconnected)
        status.connection = SyncConnection(address: URL(string: "https://example.invalid")!, serverID: UUID(), deviceID: UUID(),
                                           platform: "ios", enablesReminders: false)
        status.authorization = .allowStorageOnly
        guard case .storageOnly = ReflectionAccess.of(status) else { return XCTFail("没同意处理时只存着") }
        status.processingAllowed = true
        XCTAssertEqual(ReflectionAccess.of(status), .available)
        status.processingChanged = true
        guard case .storageOnly = ReflectionAccess.of(status) else { return XCTFail("方式变了要重新核对") }
    }
}

@MainActor
final class CaptureTests: XCTestCase {
    private var store: MemoryInboxStore!
    private var media: FakeMedia!
    private var model: HomeModel!
    private var recorder: VoiceRecorder!

    private func make(access: Microphone.Access = .granted, reflection: ReflectionAccess = .available,
                      items: [InboxItem] = []) async {
        store = MemoryInboxStore(items: items)
        media = FakeMedia(store: store)
        model = HomeModel(store: store, media: media, calendar: HomeFixture.calendar, clock: { HomeFixture.now })
        model.reflectionAccess = reflection
        await model.load()
        recorder = VoiceRecorder(model: model, microphone: Microphone(declared: true, access: { access }, request: { true }),
                                 interval: .milliseconds(5))
    }

    private func waitFor(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition())
    }

    private func finishRecording() async {
        await recorder.settle()
        await model.drain()
    }

    func testVoiceCaptureKeepsWrittenDraftAndUndoBringsRecordingBack() async throws {
        await make()
        model.setText("写到一半")
        XCTAssertTrue(recorder.start(.tap))
        await waitFor { self.recorder.session?.elapsed == 3 }
        recorder.end(.think)
        await finishRecording()

        let voice = try XCTUnwrap(model.items.first)
        XCTAssertEqual(voice.text, "")
        XCTAssertEqual(voice.reflection, .requestReflection)
        XCTAssertEqual(model.draft.text, "写到一半")
        XCTAssertEqual(HomeList.title(of: voice), "录音 0:12")
        XCTAssertEqual(model.toast?.title, "收下了，会主动思考")

        // 撤销前又打了字：两样都要在。
        let receipt = try XCTUnwrap(model.toast)
        model.setText("写到一半，又加了一句")
        let undone = await model.undo(receipt)
        await model.drain()
        XCTAssertTrue(undone)
        XCTAssertEqual(model.draft.text, "写到一半，又加了一句")
        XCTAssertEqual(model.draft.attachments.map(\.id), voice.attachments.map(\.id))
        let saved = await store.savedDrafts.last
        XCTAssertEqual(saved?.attachments.count, 1, "并回来的录音要存进草稿")
    }

    func testReceiptSwitchesChoiceAndTellsTheTruthWhenTooLate() async throws {
        await make()
        recorder.start(.tap)
        await waitFor { self.recorder.session?.elapsed == 3 }
        recorder.end(.think)
        await finishRecording()

        await model.changeReflection(try XCTUnwrap(model.toast))
        XCTAssertEqual(model.items.first?.reflection, .saveOnly)
        XCTAssertEqual(model.toast?.title, "收下了，只存着")
        XCTAssertNotNil(model.toast?.undoID)

        await media.expireChoice()
        await model.changeReflection(try XCTUnwrap(model.toast))
        XCTAssertEqual(model.toast?.action, .error)
        XCTAssertTrue(model.toast?.title.hasPrefix("这次没改成") == true)
        XCTAssertEqual(model.items.first?.reflection, .saveOnly)
    }

    func testWithoutConsentNothingAsksForReflection() async throws {
        await make(reflection: .unconnected)
        recorder.start(.hold)
        XCTAssertEqual(recorder.session?.gesture.offersChoice, false)
        await waitFor { self.recorder.session?.elapsed == 3 }
        recorder.release()
        await finishRecording()
        let finished = await media.finished
        XCTAssertEqual(finished.map(\.reflection), [.saveOnly])
        XCTAssertNil(model.items.first?.reflection)
        XCTAssertNil(model.toast?.reflection)
        XCTAssertEqual(model.toast?.title, "收下了")
    }

    func testSlideUpCancelsAndOnlyCancelDeletes() async {
        await make()
        recorder.start(.hold)
        await waitFor { self.recorder.session?.elapsed == 3 }
        XCTAssertTrue(recorder.drag(left: 0, up: 100))
        recorder.release()
        await finishRecording()
        let cancelled = await media.cancelled
        let captures = await store.captured
        XCTAssertEqual(cancelled.count, 1)
        XCTAssertTrue(captures.isEmpty)
        XCTAssertEqual(model.toast?.title, "没有留下录音")
    }

    func testSystemInterruptionKeepsTheRecording() async {
        await make()
        recorder.start(.tap)
        await waitFor { self.recorder.session?.elapsed == 3 }
        await media.interrupt()
        await waitFor { self.recorder.session == nil }
        await finishRecording()
        XCTAssertEqual(model.items.count, 1)
        let cancelled = await media.cancelled
        XCTAssertTrue(cancelled.isEmpty)
    }

    func testReleaseBeforeMicrophoneOpensStillEndsTheRecording() async {
        await make()
        let gate = Gate()
        await media.holdStart { await gate.wait() }
        recorder.start(.hold)
        recorder.release()
        XCTAssertNil(recorder.session)
        XCTAssertFalse(recorder.start(.hold), "上一次还没开起来，不能再开一个")
        gate.open()
        await finishRecording()
        let finished = await media.finished
        let active = await media.active
        XCTAssertEqual(finished.count, 1)
        XCTAssertNil(active)
    }

    func testTooShortSaysSoAndCapturesNothing() async {
        await make()
        await media.failShort()
        recorder.start(.tap)
        await waitFor { self.recorder.session?.elapsed == 3 }
        recorder.end(.think)
        await finishRecording()
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertEqual(model.toast?.title, "录音太短，没有存下。")
    }

    func testPermissionIsExplainedBeforeAsking() async {
        await make(access: .undetermined)
        XCTAssertFalse(recorder.start(.tap))
        XCTAssertEqual(recorder.prompt, .explain)
        XCTAssertNil(recorder.session)
        await make(access: .denied)
        XCTAssertFalse(recorder.start(.hold))
        XCTAssertEqual(recorder.prompt, .denied)
    }

    func testNoMediaOrNoUsageTextMeansNoRecordingEntry() async {
        await make()
        let undeclared = VoiceRecorder(model: model, microphone: Microphone(declared: false, access: { .granted }, request: { true }))
        XCTAssertFalse(undeclared.isAvailable)
        let bare = HomeModel(store: MemoryInboxStore())
        await bare.load()
        XCTAssertFalse(VoiceRecorder(model: bare, microphone: recorder.microphone).isAvailable)
    }

    func testAttachmentOnlyCaptureAndRemoval() async throws {
        await make()
        await model.attach(URL(fileURLWithPath: "/tmp/周报.pdf"), kind: .file)
        await model.attach(URL(fileURLWithPath: "/tmp/现场.jpg"), kind: .image)
        XCTAssertTrue(model.draftReady)
        let second = try XCTUnwrap(model.draft.attachments.last?.id)
        model.removeAttachment(second)
        await model.drain()
        let discarded = await media.discarded
        let saved = await store.savedDrafts.last
        XCTAssertEqual(discarded, [second])
        XCTAssertEqual(saved?.attachments.map(\.filename), ["周报.pdf"], "先存不再引用的草稿，再删原件")

        let id = await model.capture()
        XCTAssertNotNil(id)
        XCTAssertEqual(model.items.first?.attachments.count, 1)
        XCTAssertTrue(model.draft.attachments.isEmpty)
    }

    func testRecoveryListsWhatNeedsAttentionAndCanCaptureOrDiscard() async throws {
        await make()
        func left(_ attachment: InboxAttachment, _ origin: CaptureRecovery.Origin, _ reflection: CaptureReflection? = nil,
                  attention: Bool = true) -> CaptureRecovery {
            CaptureRecovery(attachment: attachment, origin: origin, reflection: reflection, needsAttention: attention)
        }
        let spoken = left(FakeMedia.attachment(), .interruptedRecording, .saveOnly)
        let other = left(FakeMedia.attachment(), .recording)
        let kept = left(FakeMedia.attachment("合同.pdf", kind: .file), .importFile)
        let sharing = left(FakeMedia.attachment("a.pdf", kind: .file), .importFile, attention: false)
        await media.leave([spoken, other, kept, sharing])
        await model.refreshRecovery()
        XCTAssertEqual(model.recovery.map(\.id), [spoken.id, other.id, kept.id])

        await media.leave([other, kept, sharing])
        await model.recover(spoken)
        XCTAssertEqual(model.items.first?.attachments.map(\.id), [spoken.id])
        XCTAssertEqual(model.items.first?.reflection, .saveOnly, "重试沿用当时的选择")

        await media.leave([other, sharing])
        await model.recover(kept)
        XCTAssertEqual(model.draft.attachments.map(\.id), [kept.id], "文件放回草稿，不自动成记录")
        XCTAssertEqual(model.items.count, 1)

        await model.discardRecovery(other)
        XCTAssertTrue(model.recovery.isEmpty)
        let discarded = await media.discarded
        XCTAssertEqual(discarded, [other.id], "分享交接中的原件不动")
    }

    func testSnoozedNotificationOffersUndoOnlyInsideWindow() async throws {
        let item = HomeFixture.item("交水电费", kind: .task, remind: HomeFixture.date(26, 11))
        await make(items: [item])
        model.showSnoozed(item.id, undoID: UUID(), until: Date().addingTimeInterval(20))
        XCTAssertNotNil(model.toast?.undoID)
        XCTAssertTrue(model.toast?.title.hasPrefix("已推迟到") == true)
        model.showSnoozed(item.id, undoID: UUID(), until: Date().addingTimeInterval(-1))
        XCTAssertNil(model.toast?.undoID)
        model.showSnoozed(UUID(), undoID: UUID(), until: Date().addingTimeInterval(20))
        XCTAssertEqual(model.toast?.title, "这条记录已经不在了")
    }
}

final class AttachmentTitleTests: XCTestCase {
    private func item(_ text: String, _ attachments: [InboxAttachment]) -> InboxItem {
        var item = HomeFixture.item(text, kind: .note)
        item.attachments = attachments
        return item
    }

    func testAttachmentOnlyRecordsAreNamedByWhatTheyHold() {
        let file = FakeMedia.attachment("合同.pdf", kind: .file)
        XCTAssertEqual(HomeList.title(of: item("", [file])), "合同.pdf")
        XCTAssertEqual(HomeList.title(of: item("", [file, FakeMedia.attachment()])), "合同.pdf 等 2 件")
        XCTAssertEqual(HomeList.title(of: item("", [FakeMedia.attachment(milliseconds: 65_400)])), "录音 1:05")
        XCTAssertEqual(HomeList.title(of: item("有正文", [file])), "有正文")
        let row = HomeList.row(item("有正文", [file]), dates: HomeFixture.dates)
        XCTAssertEqual(row.excerpt, "合同.pdf")
        XCTAssertNil(row.audio)
        XCTAssertEqual(HomeList.row(item("", [file]), dates: HomeFixture.dates).excerpt, "", "标题已经是文件名")
    }

    func testSearchReachesFilenamesTranscriptsAndShareNotes() {
        var voice = item("", [FakeMedia.attachment()])
        voice.transcript = InboxTranscript(state: .succeeded, text: "明天去取快递", message: nil)
        var shared = item("", [FakeMedia.attachment("合同.pdf", kind: .file)])
        shared.shareNote = "给财务看"
        func found(_ query: String) -> Int { HomeList.search([voice, shared], query: query, dates: HomeFixture.dates).count }
        XCTAssertEqual(found("快递"), 1)
        XCTAssertEqual(found("合同"), 1)
        XCTAssertEqual(found("财务"), 1)
    }
}
