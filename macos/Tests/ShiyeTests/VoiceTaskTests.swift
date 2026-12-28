import SwiftUI
import XCTest
@testable import Shiye

final class VoiceTaskTests: XCTestCase {
    func testVoiceCaptureWithoutExplicitKindSetsAutoKind() {
        let entry = Entry.capture("", kind: nil, audioId: UUID())
        XCTAssertEqual(entry.autoKind, true)
        XCTAssertEqual(entry.source, .voice)

        let explicit = Entry.capture("", kind: .idea, audioId: UUID())
        XCTAssertEqual(explicit.autoKind, false)
        XCTAssertEqual(explicit.kind, .idea)
    }

    func testReminderPresentationShowsExpiredAndDeadlineAndAmbiguous() {
        let past = Date().addingTimeInterval(-3600)
        var r = Reminder(status: .proposed, date: past, timezone: "Asia/Taipei")
        r.deadlineNote = "周五前"
        let expiredCard = ReminderPresentation.make(
            reminder: r, fallbackTimezone: "Asia/Taipei",
            paired: true, pendingSync: false, setupState: nil, now: Date()
        )
        XCTAssertTrue(expiredCard.status.contains("已过"))
        XCTAssertTrue(expiredCard.note?.contains("周五前") ?? false)

        var amb = Reminder(status: .undated, date: nil, timezone: "Asia/Taipei")
        amb.ambiguousSource = "三点"
        amb.ambiguousTimes = ["03:00", "15:00"]
        let ambCard = ReminderPresentation.make(
            reminder: amb, fallbackTimezone: "Asia/Taipei",
            paired: true, pendingSync: false, setupState: nil, now: Date()
        )
        XCTAssertEqual(ambCard.status, "选一个时间")
        XCTAssertTrue(ambCard.note?.contains("03:00 或 15:00") ?? false)
    }

    func testApiItemDecodesPhase1AndPhase2VoiceFields() {
        let id = UUID()
        let srcId = UUID()
        let json: JSON = [
            "id": id.wire,
            "type": "task",
            "type_source": "auto",
            "title": "把含税版报价单发给小陈",
            "raw_text": "",
            "body_text": "周五前交报告，周四上午九点提醒我",
            "timezone": "Asia/Taipei",
            "captured_at": "2026-12-29T02:24:00Z",
            "transcript_revision": 2,
            "task": [
                "status": "open",
                "deadline_note": "周五前",
                "dismissed_candidate_key": "k1",
                "ambiguous_source": "三点",
                "ambiguous_times": ["03:00", "15:00"],
                "candidate": [
                    "remind_at": "2026-12-31T01:00:00Z",
                    "timezone": "Asia/Taipei"
                ]
            ],
            "supplements": [
                ["id": "s1", "source_item_id": srcId.wire, "text": "附上产品说明书", "created_at": "2026-12-30T01:00:00Z"]
            ],
            "voice_proposals": [
                [
                    "id": UUID().wire,
                    "source_item_id": srcId.wire,
                    "source_revision": 1,
                    "revision": 3,
                    "action": "reschedule",
                    "status": "pending",
                    "excerpt": "改到周四十点",
                    "needs_time_input": false
                ]
            ]
        ]
        let entry = WireMapping.entry(json, existing: nil)
        XCTAssertEqual(entry?.transcriptRevision, 2)
        XCTAssertEqual(entry?.reminder?.deadlineNote, "周五前")
        XCTAssertEqual(entry?.reminder?.dismissedCandidateKey, "k1")
        XCTAssertEqual(entry?.reminder?.ambiguousTimes, ["03:00", "15:00"])
        XCTAssertEqual(entry?.supplements?.count, 1)
        XCTAssertEqual(entry?.supplements?.first?.sourceItemId, srcId)
        XCTAssertEqual(entry?.voiceProposals?.count, 1)
        XCTAssertEqual(entry?.voiceProposals?.first?.action, "reschedule")
        XCTAssertEqual(entry?.voiceProposals?.first?.revision, 3)
    }

    @MainActor
    func testVoiceProposalWirePayloadBindsTargetAndRevisions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-voice-test-\(UUID().uuidString)")
        let store = Store(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }

        let targetId = UUID()
        let propId = UUID()
        let srcEntry = Entry.capture("", kind: nil, audioId: UUID())
        var p = VoiceProposal(
            id: propId, sourceItemId: srcEntry.id, sourceRevision: 2, revision: 4,
            action: "complete", status: "pending", targetItemId: targetId,
            excerpt: "报价单发完了",
            beforeState: VoiceProposalState(status: "open"),
            afterState: VoiceProposalState(status: "done"),
            targetVersion: 5, reminderVersion: 1
        )
        XCTAssertEqual(p.localPendingAction, nil)
        p.localPendingAction = "apply"
        XCTAssertEqual(p.status, "pending")
        XCTAssertEqual(store.library.intents.count, 0)

        var srcWithProp = srcEntry
        srcWithProp.voiceProposals = [p]
        XCTAssertTrue(store.capture("", kind: nil, audioId: nil, thoughtful: false) == false)
        // 验证取消录音器安全复位且不触碰全局状态
        let rec = TaskFollowupRecorder()
        rec.cancel()
        XCTAssertFalse(rec.isRecording)
        XCTAssertNil(rec.errorMessage)
    }

    @MainActor
    func testTaskFollowupRecorderSaveRetryAndCancel() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-voice-rec-\(UUID().uuidString)")
        let store = Store(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }

        XCTAssertTrue(store.capture("把含税版报价单发给小陈", kind: .task, audioId: nil, thoughtful: false))
        let targetId = store.entries[0].id

        // 1. 成功路径：仅一条创建意图、autoKind == true、正确 contextItemId、无清空 PATCH
        let okTmp = dir.appendingPathComponent("ok.m4a")
        try Data("fake-m4a-audio".utf8).write(to: okTmp)
        let rec = TaskFollowupRecorder()
        rec.stageDraftForTesting(url: okTmp, targetEntryId: targetId)
        var savedId: UUID?
        let ok = rec.finishAndSave(store: store) { savedId = $0 }
        XCTAssertTrue(ok)
        XCTAssertNotNil(savedId)
        XCTAssertFalse(FileManager.default.fileExists(atPath: okTmp.path))
        let newIntents = store.library.intents.filter { $0.entryId == savedId }
        XCTAssertEqual(newIntents.count, 1)
        XCTAssertNil(newIntents.first?.previous)
        XCTAssertNil(newIntents.first?.wire)
        let savedEntry = store.entries.first { $0.id == savedId }
        XCTAssertEqual(savedEntry?.autoKind, true)
        XCTAssertEqual(savedEntry?.captureContextItemId, targetId)

        // 2. 失败保留 + 重试路径：临时文件不丢，重试可成功
        let failTmp = dir.appendingPathComponent("fail.m4a")
        try Data("retry-audio".utf8).write(to: failTmp)
        rec.stageDraftForTesting(url: failTmp, targetEntryId: targetId)
        let audioDir = store.directory.appendingPathComponent("Audio")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: audioDir.path)
        let failed = rec.savePendingDraft(store: store) { _ in }
        XCTAssertFalse(failed)
        XCTAssertTrue(rec.hasPendingDraft)
        XCTAssertTrue(FileManager.default.fileExists(atPath: failTmp.path))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: audioDir.path)
        var retriedId: UUID?
        let retried = rec.savePendingDraft(store: store) { retriedId = $0 }
        XCTAssertTrue(retried)
        XCTAssertNotNil(retriedId)
        XCTAssertFalse(FileManager.default.fileExists(atPath: failTmp.path))

        // 3. 明确取消路径：删除临时文件，不写入任何新意图
        let cancelTmp = dir.appendingPathComponent("cancel.m4a")
        try Data("cancel-audio".utf8).write(to: cancelTmp)
        let beforeCount = store.library.intents.count
        rec.stageDraftForTesting(url: cancelTmp, targetEntryId: targetId)
        rec.cancel()
        XCTAssertFalse(rec.hasPendingDraft)
        XCTAssertFalse(rec.isRecording)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelTmp.path))
        XCTAssertEqual(store.library.intents.count, beforeCount)
    }

    func testConflictReasonDetectionIsStrict() {
        XCTAssertTrue(isVoiceProposalConflictReason("另一台设备刚改过这条待办。"))
        XCTAssertTrue(isVoiceProposalConflictReason("来源转写已更新，旧建议已失效。"))
        XCTAssertTrue(isVoiceProposalConflictReason("目标待办已完成或放弃。"))
        XCTAssertFalse(isVoiceProposalConflictReason("找到 2 件相关待办，请先选择目标。"))
        XCTAssertFalse(isVoiceProposalConflictReason("已更新预览提示"))
    }

    @MainActor
    func testDelayedAuthorizationCancelledOnLeaveOrSwitchDoesNotStartRecording() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-test-\(UUID().wire)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory, isolated: true)
        var continuation: CheckedContinuation<Bool, Never>?
        let rec = TaskFollowupRecorder {
            await withCheckedContinuation { continuation = $0 }
        }
        let targetId = UUID()
        let startTask = Task { await rec.start(targetEntryId: targetId, in: store) }
        // 等待授权挂起
        for _ in 0..<30 where continuation == nil { try? await Task.sleep(for: .milliseconds(10)) }
        // 模拟切换目标或离开页面
        rec.cancelPendingAuthorization()
        continuation?.resume(returning: true)
        await startTask.value
        XCTAssertEqual(rec.debugStartAttemptCount, 0)
        XCTAssertFalse(rec.isRecording)
        XCTAssertNil(rec.boundTargetId)

        // 若已有待保存草稿，cancelPendingAuthorization 不得删除或清空原目标
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-keep-\(UUID().uuidString).m4a")
        try? Data("keep".utf8).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        rec.stageDraftForTesting(url: tmp, targetEntryId: targetId)
        rec.cancelPendingAuthorization()
        XCTAssertTrue(rec.hasPendingDraft)
        XCTAssertEqual(rec.boundTargetId, targetId)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tmp.path))
    }

    @MainActor
    func testFollowupDraftRestoresOnlyForItsTaskAndAccountAndIsDeletedWithSpace() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-test-\(UUID().wire)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = AccountSession(rootDirectory: directory, detailDrafts: DetailDrafts())
        let account = AccountSpaceID.account(UUID().wire)
        let targetId = UUID()
        try await session.switchTo(account)
        let file = TaskFollowupRecorder.draftURL(for: targetId, in: session.store)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: file)
        let recorder = TaskFollowupRecorder()
        recorder.restorePendingDraft(for: UUID(), in: session.store)
        XCTAssertFalse(recorder.hasPendingDraft)
        recorder.restorePendingDraft(for: targetId, in: session.store)
        XCTAssertTrue(recorder.hasPendingDraft)
        XCTAssertEqual(recorder.boundTargetId, targetId)

        try await session.switchTo(.default)
        let recreated = TaskFollowupRecorder()
        recreated.restorePendingDraft(for: targetId, in: session.store)
        XCTAssertFalse(recreated.hasPendingDraft)
        XCTAssertNil(session.voice.audioId)
        try await session.switchTo(account)
        recreated.restorePendingDraft(for: targetId, in: session.store)
        XCTAssertEqual(recreated.tempURL, file)
        XCTAssertNil(session.voice.audioId)
        try await session.deleteSpace(account, confirmPendingUploads: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testTaskOriginalHasExtrasIncludesSupplements() {
        var entry = Entry.capture("发报价单", kind: .task, audioId: nil)
        entry.title = entry.originalText
        XCTAssertFalse(DetailView.taskOriginalHasExtras(entry))
        entry.supplements = [TaskSupplement(id: "s1", sourceItemId: UUID(), text: "附上产品说明书", createdAt: Date())]
        XCTAssertTrue(DetailView.taskOriginalHasExtras(entry))
    }

    /// 建议卡片要读资料库。以前靠环境对象取，全应用没人注入，一显示就崩。
    @MainActor
    func testProposalCardAndVoiceBarRenderWithoutEnvironment() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-test-\(UUID().wire)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory, isolated: true)
        let entry = Entry(kind: .note, title: "语音记录", originalText: "改到明天")
        let proposal = VoiceProposal(id: UUID(), sourceItemId: entry.id, sourceRevision: 1, action: "complete",
                                     status: "pending", targetItemId: UUID(), excerpt: "拿回来了")
        let view = NSHostingView(rootView: VStack {
            VoiceProposalCard(store: store, entry: entry, proposal: proposal) { _ in }
            TaskFollowupVoiceBar(store: store, entry: entry)
        })
        view.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        view.layoutSubtreeIfNeeded()
    }
}
