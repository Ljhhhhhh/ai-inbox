package app.fubiao.mobile.sunset

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ListeningHintTest {
    @Test fun voiceGestureUsesDocumentedThresholds() {
        assertEquals(220L, VoiceHoldMillis)
        assertEquals(84f, CancelDistance, 0f)
    }

    @Test fun voiceSheetFitsBelowContentAtReferenceSize() {
        assertTrue(VoicePanelHeightDp < 754f / 2)
        assertTrue(VoicePanelHeightDp >= 260f)
    }

    @Test fun waveformHasRoomForTheLatestLevels() {
        assertTrue(TideVoiceBars in 38..44)
    }
}
