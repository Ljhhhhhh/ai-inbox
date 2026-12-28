package app.fubiao.mobile

import app.fubiao.mobile.VoiceZone.Cancel
import app.fubiao.mobile.VoiceZone.SaveOnly
import app.fubiao.mobile.VoiceZone.Think
import app.fubiao.mobile.sunset.KeptRecording
import app.fubiao.mobile.sunset.voiceKindNote
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class VoiceChoiceTest {
    private fun zone(left: Float, up: Float, from: VoiceZone = Think) = voiceZone(left, up, from, choice = true)

    @Test fun leftEntersAtSixtyAndLeavesOnlyWithinForty() {
        assertEquals(Think, zone(59f, 0f))
        assertEquals(SaveOnly, zone(60f, 0f))
        assertEquals(SaveOnly, zone(40f, 0f, SaveOnly))
        assertEquals(Think, zone(39f, 0f, SaveOnly))
        assertEquals(Think, zone(50f, 0f, Think))
        assertEquals(Think, zone(-200f, 0f, SaveOnly))
    }

    @Test fun cancelNeedsEnoughUpAndAtLeastAsMuchUpAsLeft() {
        assertEquals(Think, zone(0f, 83f))
        assertEquals(Cancel, zone(0f, 84f))
        assertEquals(Cancel, zone(84f, 84f, SaveOnly))
        assertEquals(Cancel, zone(-120f, 90f))
        // 斜着滑偏左的算只存着，宁可多留一条。
        assertEquals(SaveOnly, zone(100f, 90f))
        assertEquals(SaveOnly, zone(100f, 90f, Cancel))
        assertEquals(Think, zone(0f, 20f, Cancel))
    }

    @Test fun recordingsWithoutAChoiceOnlyKeepOrCancel() {
        assertEquals(Think, voiceZone(200f, 0f, Think, choice = false))
        assertEquals(Cancel, voiceZone(200f, 84f, Think, choice = false))
    }

    @Test fun keptRecordingRemembersTheChoiceAndOldEntriesThink() {
        val kept = KeptRecording("a", 900, "home", think = false)
        assertEquals(kept, KeptRecording.decode(kept.encode()))
        assertTrue(KeptRecording.decode(json("audio" to "a", "duration" to 900, "route" to "home")).think)
    }

    @Test fun holdExpiresAndSurvivesAClockSetBack() {
        val now = 1_000_000_000L
        fun held(until: Long) = uploadHoldActive(until.toString(), now)
        assertTrue(held(now + 1))
        assertTrue(held(now + MaxUploadHoldMillis))
        assertFalse(held(now))
        assertFalse(held(now - 1))
        // 剩得比任何一次暂缓都长，只能是时钟被往回拨了。
        assertFalse(held(now + MaxUploadHoldMillis + 1))
        assertFalse(uploadHoldActive("", now))
    }

    @Test fun panelOnlyNamesAKindTheUserPicked() {
        assertEquals("", voiceKindNote(QuickDraft("明天交报告")))
        assertEquals("存为笔记", voiceKindNote(QuickDraft(chosen = Kind.note)))
        assertEquals("存为待办", voiceKindNote(QuickDraft(remindAt = "2030-01-01T00:00:00Z")))
    }
}
