package app.fubiao.mobile.sunset

import app.fubiao.mobile.Kind
import app.fubiao.mobile.QuickDraft
import app.fubiao.mobile.RecordSync
import app.fubiao.mobile.str
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.time.ZoneId

class ThinkDefaultTest {
    private fun QuickDraft.mode(canThink: Boolean = true, audio: String = "") = sunsetRecord(canThink, audio, 900).str("processing_mode")

    @Test fun everyKindThinksUnlessTurnedOff() {
        Kind.entries.forEach { kind ->
            assertEquals("think", QuickDraft("一句话", kind).mode())
            assertEquals("save", QuickDraft("一句话", kind, thinkOff = true).mode())
        }
        assertEquals("think", QuickDraft("https://example.org/a").mode())
    }

    @Test fun voiceIgnoresTheDraftSwitchAndFollowsTheChoiceMadeAtTheEnd() {
        assertEquals("think", QuickDraft(thinkOff = true).mode(audio = "voice"))
        assertEquals("think", QuickDraft("写到一半", thinkOff = true).mode(audio = "voice"))
        assertEquals("save", QuickDraft().sunsetRecord(true, "voice", 900, voiceThink = false).str("processing_mode"))
        assertEquals("save", QuickDraft().sunsetRecord(false, "voice", 900).str("processing_mode"))
    }

    @Test fun neverConnectedPhoneOnlySaves() = assertEquals("save", QuickDraft("一句话").mode(canThink = false))

    @Test fun draftSavedByAnEarlierBuildIsOnAndTheChoiceSurvives() {
        assertFalse(QuickDraft.decode("""{"text":"","kind":"idea","chosen":false,"think":false,"generation":7}""").thinkOff)
        assertTrue(QuickDraft.decode(QuickDraft("一句话", thinkOff = true, generation = 3).encode()).thinkOff)
    }

    @Test fun hintSaysWhatTheFieldCanDoNow() {
        assertEquals("写一句，或按住说话", composerHint(voiceAvailable = true, writing = false, chosen = Kind.task))
        assertEquals("写一句，或贴个链接", composerHint(voiceAvailable = false, writing = false, chosen = null))
        assertEquals("要做什么，什么时候", composerHint(voiceAvailable = true, writing = true, chosen = Kind.task))
    }

    @Test fun listOnlySaysThinkingOnceTheServerHasIt() {
        fun note(kind: Kind, paired: Boolean, sync: RecordSync) = libraryNote(
            QuickDraft("一句话", kind).sunsetRecord(true), Instant.now(), ZoneId.of("Asia/Shanghai"), paired, sync).text
        for (kind in listOf(Kind.idea, Kind.note)) {
            assertTrue(note(kind, false, RecordSync.Pending).endsWith("连接后可思考"))
            assertFalse(note(kind, true, RecordSync.Pending).contains("思考"))
        }
        assertTrue(note(Kind.note, true, RecordSync.Synced).endsWith("思考中…"))
    }
}
