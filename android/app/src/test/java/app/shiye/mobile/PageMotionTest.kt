package app.shiye.mobile

import org.junit.Assert.assertEquals
import org.junit.Test

class PageMotionTest {
    @Test fun sectionsShareOneLayerWhileDetailsKeepTheirOwn() {
        for (from in listOf("inbox", "review", "archive")) {
            for (to in listOf("inbox", "review", "archive") - from) {
                assertEquals(pageLayer(from), pageLayer(to))
            }
        }
        assertEquals("detail:123", pageLayer("detail:123"))
    }

    @Test fun captureClosesOnBackAndSave() {
        for (route in listOf("capture", "voice")) {
            assertEquals(PageMotion.OpenCapture, pageMotion("inbox", route, false))
            assertEquals(PageMotion.CloseCapture, pageMotion(route, "inbox", true))
            assertEquals(PageMotion.CloseCapture, pageMotion(route, "detail:123", false))
        }
    }

    @Test fun nestedRouteUsesStackDirection() {
        assertEquals(PageMotion.Forward, pageMotion("detail:a", "snapshot:a/b|c", false))
        assertEquals(PageMotion.Back, pageMotion("snapshot:a/b|c", "detail:a", true))
        assertEquals(PageMotion.Back, pageMotion("detail:a", "archive", true))
    }
}
