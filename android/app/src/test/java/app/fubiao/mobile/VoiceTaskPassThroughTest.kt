package app.fubiao.mobile

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant

class VoiceTaskPassThroughTest {
    @Test
    fun voiceCaptureWithoutChosenTypeKeepsAutoTypeSource() {
        val record = Capture.record("", "", "audio-1", think = false, chosen = null)
        assertEquals("auto", record.str("type_source"))
        val wire = Protocol.create(record, emptyList())
        assertTrue(wire.isNull("type"))
    }

    @Test
    fun quickDraftPlainTextDefaultsAndExplicitChosenWork() {
        val plain = QuickDraft(text = "周五前交报告，周四上午九点提醒我", chosen = null).record(canThink = false)
        assertEquals("idea", plain.str("type"))
        assertEquals("user", plain.str("type_source"))

        val explicit = QuickDraft(text = "随便记一句", chosen = Kind.idea).record(canThink = false)
        assertEquals("user", explicit.str("type_source"))
        assertEquals("idea", Protocol.create(explicit, emptyList()).str("type"))

        val withManualReminder = QuickDraft(
            text = "交报告",
            chosen = Kind.task,
            remindAt = "2026-12-31T01:00:00Z"
        ).record(canThink = false)
        assertEquals("user", withManualReminder.str("type_source"))
        assertEquals("task", withManualReminder.str("type"))
    }

    @Test
    fun voiceCaptureWithContextItemIdPreservesContextInWirePayload() {
        val ctx = "22222222-2222-4222-8222-222222222222"
        val record = Capture.record("", "", "audio-ctx", think = false, chosen = null)
            .put("capture_context_item_id", ctx)
        val wire = Protocol.create(record, emptyList())
        assertTrue(wire.isNull("type"))
        assertEquals(ctx, wire.str("capture_context_item_id"))
    }

    @Test
    fun conflictReasonDetectionIsStrict() {
        assertTrue(isVoiceProposalConflictReason("另一台设备刚改过这条待办。"))
        assertTrue(isVoiceProposalConflictReason("来源转写已更新，旧建议已失效。"))
        assertTrue(isVoiceProposalConflictReason("目标待办已完成或放弃。"))
        assertFalse(isVoiceProposalConflictReason("找到 2 件相关待办，请先选择目标。"))
        assertFalse(isVoiceProposalConflictReason("已更新预览提示"))
    }

    @Test
    fun protocolItemPreservesVoicePhase1AndPhase2Fields() {
        val raw = JSONObject(
            """
            {
              "id": "11111111-1111-4111-8111-111111111111",
              "type": "task",
              "type_source": "auto",
              "title": "把含税版报价单发给小陈",
              "raw_text": "",
              "body_text": "周五前交报告，周四上午九点提醒我",
              "timezone": "Asia/Taipei",
              "captured_at": "2026-12-29T02:24:00Z",
              "task": {
                "status": "open",
                "completed_at": null,
                "deadline_note": "周五前",
                "dismissed_candidate_key": "k1",
                "ambiguous_source": "三点",
                "ambiguous_times": ["03:00", "15:00"],
                "candidate": {
                  "remind_at": "2026-12-31T01:00:00Z",
                  "timezone": "Asia/Taipei",
                  "source_text": "周四上午九点",
                  "needs_confirmation": true,
                  "explanation": "请确认"
                },
                "reminder": null
              },
              "supplements": [{"id": "s1", "text": "附上说明书"}],
              "voice_proposals": [{"id": "p1", "action": "reschedule", "status": "pending"}]
            }
            """.trimIndent()
        )
        val mapped = Protocol.item(raw)
        assertEquals("周五前", mapped.str("deadline_note"))
        assertEquals("k1", mapped.str("dismissed_candidate_key"))
        assertEquals(2, mapped.optJSONArray("ambiguous_times")?.length())
        assertEquals(1, mapped.optJSONArray("supplements")?.length())
        assertEquals(1, mapped.optJSONArray("voice_proposals")?.length())
        assertEquals("proposed", mapped.str("reminder_state"))
    }
}
