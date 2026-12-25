package app.shiye.mobile.sunset

import org.junit.Assert.assertEquals
import org.junit.Test

class ListeningHintTest {
    @Test fun lineStaysClearWhileRecordingEvenBeforePaperFades() {
        assertEquals(1f, hintClearing(recording = true, paperAlpha = 1f), 0f)
        assertEquals(1f, hintClearing(recording = true, paperAlpha = PaperHush), 0f)
    }

    @Test fun lineReturnsWithPaperAfterRelease() {
        // 纸面还淡着时保持清空，回到一半以后才跟着淡回来。
        assertEquals(1f, hintClearing(false, PaperHush), 0f)
        assertEquals(1f, hintClearing(false, (1f + PaperHush) / 2), .001f)
        assertEquals(.5f, hintClearing(false, 1f - (1f - PaperHush) / 4), .001f)
        assertEquals(0f, hintClearing(false, 1f), 0f)
    }

    @Test fun hintNeverGoesAboveTheFloorOnShortScreens() {
        assertEquals(179, listeningTop(height = 2400, rise = 2141f, hint = 80, floor = 150))
        assertEquals(150, listeningTop(height = 1920, rise = 1883f, hint = 80, floor = 150))
    }
}
