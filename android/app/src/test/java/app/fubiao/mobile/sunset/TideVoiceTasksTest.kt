package app.fubiao.mobile.sunset

import app.fubiao.mobile.*
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant
import java.time.ZoneId

class TideVoiceTasksTest {
    private val zone = ZoneId.of("Asia/Shanghai")
    private val now = Instant.parse("2026-12-29T04:00:00Z")

    @Test
    fun sunsetVoiceRecordPreservesAutoKindUnlessExplicitlyChosenOrScheduled() {
        val autoVoice = QuickDraft().sunsetRecord(canThink = false, audioId = "audio-auto", duration = 3200L)
        assertEquals("auto", autoVoice.str("type_source"))
        assertTrue(Protocol.create(autoVoice, emptyList()).isNull("type"))

        val explicitIdea = QuickDraft(chosen = Kind.idea).sunsetRecord(canThink = false, audioId = "audio-idea", duration = 2000L)
        assertEquals("user", explicitIdea.str("type_source"))
        assertEquals("idea", Protocol.create(explicitIdea, emptyList()).str("type"))

        val manualReminder = QuickDraft(remindAt = "2026-12-31T01:00:00Z")
            .sunsetRecord(canThink = false, audioId = "audio-task", duration = 2000L)
        assertEquals("user", manualReminder.str("type_source"))
        assertEquals("task", Protocol.create(manualReminder, emptyList()).str("type"))

        val ctx = "22222222-2222-4222-8222-222222222222"
        val followup = QuickDraft().sunsetRecord(canThink = false, audioId = "audio-ctx", duration = 1800L, contextItemId = ctx)
        assertEquals("auto", followup.str("type_source"))
        assertEquals(ctx, Protocol.create(followup, emptyList()).str("capture_context_item_id"))
    }

    @Test
    fun voiceProposalConflictReviewAndConfirmGuardsWork() {
        val futureProposal = json(
            "id" to "p1",
            "action" to "reschedule",
            "status" to "pending",
            "revision" to 2L,
            "target_item_id" to "t1",
            "target_version" to 3L,
            "before_state" to json("remind_at" to "2026-12-31T07:00:00Z"),
            "after_state" to json("remind_at" to "2026-12-31T02:00:00Z"),
            "reason" to "另一台设备刚改过这条待办。",
        )
        // 冲突态未核对前：处于冲突态，主按钮可用（仅“重新核对”展示预览，不提交）
        assertTrue(voiceProposalConflictActive(futureProposal, reviewedRevision = null))
        assertTrue(voiceProposalConfirmEnabled(futureProposal, now, reviewedRevision = null))

        // 核对同一 revision 后退出冲突态，且未过期/有预览时允许真正确认
        assertFalse(voiceProposalConflictActive(futureProposal, reviewedRevision = 2L))
        assertTrue(voiceProposalConfirmEnabled(futureProposal, now, reviewedRevision = 2L))

        // 服务端推进到更高 revision 时再次触发冲突核对
        val newerConflict = futureProposal.copy().put("revision", 3L)
        assertTrue(voiceProposalConflictActive(newerConflict, reviewedRevision = 2L))

        // 同步中或缺少服务端预览时禁止确认；时间已过也禁止确认
        val pendingSync = futureProposal.copy().put("reason", "").put("local_pending_action", "apply")
        assertFalse(voiceProposalConfirmEnabled(pendingSync, now, reviewedRevision = null))

        val noPreview = futureProposal.copy().put("reason", "").put("target_version", 0L)
        assertFalse(voiceProposalConfirmEnabled(noPreview, now, reviewedRevision = null))

        val expired = futureProposal.copy().put("reason", "")
            .put("after_state", json("remind_at" to "2026-12-28T02:00:00Z"))
        assertFalse(voiceProposalConfirmEnabled(expired, now, reviewedRevision = null))
    }

    @Test
    fun followupRecordingRouteDoesNotCollideWithTalkVoiceRecovery() {
        val taskId = "task-123"
        val followup = KeptRecording("aud-1", 4000L, followupVoiceRoute(taskId))
        val talk = KeptRecording("aud-2", 4000L, "detail:$taskId")

        assertTrue(followup.isFollowupFor(taskId))
        assertFalse(followup.targetsRecord(taskId))

        assertFalse(talk.isFollowupFor(taskId))
        assertTrue(talk.targetsRecord(taskId))
    }

    @Test
    fun taskHintsAndRevertEligibilityMatchVoiceFields() {
        val record = json(
            "id" to "t1",
            "type" to "task",
            "type_source" to "auto",
            "audio_id" to "aud-1",
            "deadline_note" to "周五前",
            "ambiguous_source" to "三点",
            "ambiguous_times" to JSONArray(listOf("03:00", "15:00")),
            "multiple_count" to 2,
        )
        val hints = taskVoiceHints(record)
        assertTrue(hints.hasAny)
        assertEquals("周五前", hints.deadlineNote)
        assertEquals("三点", hints.ambiguousSource)
        assertEquals(listOf("03:00", "15:00"), hints.ambiguousTimes)
        assertEquals(2, hints.multipleCount)

        assertTrue(shouldOfferRevertToIdea(record, ReminderOutcome.Proposed))
        assertTrue(shouldOfferRevertToIdea(record, ReminderOutcome.Unscheduled))
        assertFalse(shouldOfferRevertToIdea(record, ReminderOutcome.ThisPhoneWillRing))
        assertFalse(shouldOfferRevertToIdea(record.copy().put("type_source", "user"), ReminderOutcome.Unscheduled))
    }

    @Test
    fun listRowExposesPendingVoiceProposalAndExpiredProposedCopy() {
        val sourceVoice = json(
            "id" to "v1",
            "type" to "idea",
            "title" to "改成周四上午十点提醒",
            "audio_id" to "aud-v1",
            "captured_at" to now.toString(),
            "voice_proposals" to JSONArray().put(json("id" to "p1", "status" to "pending", "action" to "reschedule")),
        )
        val row = buildRowModel(sourceVoice, now, zone, paired = true, sync = RecordSync.Synced)
        assertEquals(1, row.pendingVoiceProposalCount)
        assertTrue(row.accessibility.contains("有一处改动待确认"))

        val expiredTask = json(
            "id" to "t-exp",
            "type" to "task",
            "title" to "交报告",
            "reminder_state" to "proposed",
            "proposed_at" to "2026-12-28T01:00:00Z",
            "proposed_timezone" to zone.id,
            "captured_at" to "2026-12-27T01:00:00Z",
        )
        val expNote = libraryNote(expiredTask, now, zone, paired = true, sync = RecordSync.Synced)
        assertEquals("建议时间已过，换个时间", expNote.text)

        val ambiguousTask = json(
            "id" to "t-amb",
            "type" to "task",
            "title" to "打电话",
            "reminder_state" to "unscheduled",
            "ambiguous_source" to "三点",
            "ambiguous_times" to JSONArray(listOf("03:00", "15:00")),
            "captured_at" to now.toString(),
        )
        val ambNote = libraryNote(ambiguousTask, now, zone, paired = true, sync = RecordSync.Synced)
        assertEquals("待确认时段", ambNote.text)
    }

    @Test
    fun pendingQueueExplainsVoiceProposalAndCandidateDismissOps() {
        val op1 = Pending("o1", "item-1", "candidate_dismiss", json(), "")
        val op2 = Pending("o2", "item-1", "proposal_select", json(), "")
        val op3 = Pending("o3", "item-1", "proposal_apply", json(), "")
        val op4 = Pending("o4", "item-1", "proposal_reject", json(), "")
        assertTrue(pendingLine(op1, now, zone).contains("提醒建议"))
        assertTrue(pendingLine(op2, now, zone).contains("预览"))
        assertTrue(pendingLine(op3, now, zone).contains("语音改动"))
        assertTrue(pendingLine(op4, now, zone).contains("语音改动"))

        val alive = json("id" to "item-1", "deleted_at" to "")
        assertEquals("detail:item-1", pendingRecovery(op3, "needs_action", alive))
        assertEquals("detail:item-1", pendingRecovery(op1, "needs_action", alive))
    }
}
