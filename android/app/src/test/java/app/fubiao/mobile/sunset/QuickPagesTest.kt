package app.fubiao.mobile.sunset

import app.fubiao.mobile.ShareIntake
import org.junit.Assert.assertEquals
import org.junit.Test

class QuickPagesTest {
    private fun shared(text: String = "", uris: Int = 0, type: String? = "text/plain") =
        sharedFrom(ShareIntake.sourceBadge(text, uris, type), text.startsWith("http"))

    @Test
    fun 分享来源说成一句话() {
        assertEquals("链接，来自 X", shared("https://x.com/a/status/1"))
        assertEquals("图片，3 项", shared(uris = 3, type = "image/*"))
        assertEquals("网页", shared("https://example.com/a"))
        assertEquals("PDF", shared(uris = 1, type = "application/pdf"))
        assertEquals("文字", shared("明天给老周打电话"))
    }
}
