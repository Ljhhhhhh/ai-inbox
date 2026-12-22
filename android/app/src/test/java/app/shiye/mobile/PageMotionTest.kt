package app.shiye.mobile

import org.junit.Assert.assertEquals
import org.junit.Test

class PageMotionTest {
    @Test fun sectionsShareOneLayerWhileDetailsKeepTheirOwn() {
        for (from in listOf("inbox", "review", "archive", "bookmarks")) {
            for (to in listOf("inbox", "review", "archive", "bookmarks") - from) {
                assertEquals(pageLayer(from), pageLayer(to))
            }
        }
        assertEquals("detail:123", pageLayer("detail:123"))
    }

    @Test fun nestedRouteUsesStackDirection() {
        assertEquals(PageMotion.Forward, pageMotion("detail:a", "snapshot:a/b|c", false))
        assertEquals(PageMotion.Back, pageMotion("snapshot:a/b|c", "detail:a", true))
        assertEquals(PageMotion.Back, pageMotion("detail:a", "archive", true))
    }
}
