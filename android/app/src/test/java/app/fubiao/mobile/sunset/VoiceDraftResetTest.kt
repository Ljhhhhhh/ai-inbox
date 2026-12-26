package app.fubiao.mobile.sunset

import app.fubiao.mobile.Kind
import app.fubiao.mobile.QuickDraft
import org.junit.Assert.assertEquals
import org.junit.Test

class VoiceDraftResetTest {
    @Test fun pickedTypeDoesNotCarryToNextVoice() {
        val next = QuickDraft(chosen = Kind.article, thinkOff = true, remindAt = "2030-01-01T00:00:00Z", generation = 3).afterVoice()
        assertEquals(QuickDraft(generation = 3), next)
    }

    @Test fun unfinishedTextKeepsItsType() {
        val writing = QuickDraft("写到一半", chosen = Kind.task, thinkOff = true)
        assertEquals(writing, writing.afterVoice())
    }
}
