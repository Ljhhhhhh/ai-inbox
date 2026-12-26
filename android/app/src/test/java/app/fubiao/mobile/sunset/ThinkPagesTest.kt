package app.fubiao.mobile.sunset

import app.fubiao.mobile.Pending
import app.fubiao.mobile.json
import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Test

class ThinkPagesTest {
    @Test fun voiceTextSeparatesLocalWaitingFailureAndEmpty() {
        assertEquals(VoiceText.Local, voiceTextState("", false, paired = false))
        assertEquals(VoiceText.Waiting, voiceTextState("", false, paired = true))
        assertEquals(VoiceText.Transcribing, voiceTextState("queued", false, paired = true))
        assertEquals(VoiceText.Failed, voiceTextState("failed", true, paired = true))
        assertEquals(VoiceText.Empty, voiceTextState("succeeded", false, paired = true))
        assertEquals(VoiceText.Ready, voiceTextState("succeeded", true, paired = true))
    }

    @Test fun pendingTurnBlocksAnotherSendButFailedModelReplyDoesNot() {
        val failed = json("role" to "assistant", "status" to "failed")
        val running = json("role" to "assistant", "status" to "running")
        assertFalse(talkBusy(listOf(failed), emptyList()))
        assertTrue(talkBusy(listOf(running, json("role" to "user")), emptyList()))
        assertTrue(talkBusy(listOf(failed), listOf(Pending("op", "record", "message_retry", json(), ""))))
        assertFalse(talkBusy(emptyList(), listOf(Pending("op", "record", "processing", json(), ""))))
    }

    @Test fun conclusionReadsOnlyStringsFromStructuredLists() {
        val detail = json("risks" to JSONArray().put(" 噪声 ").put(1).put(json("text" to "未知结构")).put(""))
        assertEquals(listOf("噪声"), structuredLines(detail, "risks"))
        assertEquals(emptyList<String>(), structuredLines(detail, "assumptions"))
    }

    @Test fun localAnswerStaysAboveQueuedReplyFromTheSameSecond() {
        val remote = json("role" to "assistant", "seq" to 4, "created_at" to "same second")
        val queued = json("role" to "assistant", "status" to "queued", "created_at" to "same second")
        val user = json("role" to "user", "created_at" to "same second")
        assertEquals(listOf(remote, user, queued), orderTalk(listOf(queued, user, remote)))
    }

    @Test fun approvalAppliesToReviewedTextAndTarget() {
        assertTrue(memoryPreviewMatches(" 摘录\n", "obsidian", "摘录", "obsidian"))
        assertFalse(memoryPreviewMatches("修改过", "obsidian", "摘录", "obsidian"))
        assertFalse(memoryPreviewMatches("摘录", "basic_memory", "摘录", "obsidian"))
        assertEquals("等连上网再继续", memoryStatus("draft", listOf("/knowledge/drafts/id/confirm"), false))
        assertEquals("等待写入结果", memoryStatus("draft", listOf("/knowledge/drafts/id/confirm"), true))
    }
}
