package app.fubiao.mobile

import org.junit.Assert.assertEquals
import org.junit.Test

class AssessmentToneTest {
    @Test
    fun toneFollowsServerDirection() {
        assertEquals(-1, assessmentTone("custom_ai", "high", false))
        assertEquals(1, assessmentTone("custom_ai", "low", false))
        assertEquals(1, assessmentTone("timeliness", "high", true))
        assertEquals(0, assessmentTone("timeliness", "medium", true))
    }

    @Test
    fun legacyAnalysesFallBackToBuiltInDimensions() {
        assertEquals(-1, assessmentTone("clickbait", "high"))
        assertEquals(1, assessmentTone("knowledge", "high"))
        assertEquals(0, assessmentTone("unknown", "high"))
    }
}
