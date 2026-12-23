package app.shiye.mobile

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CaptureWidgetTest {
    @Test
    fun picksLayoutByWidth() {
        assertTrue(isNarrowWidget(130))
        assertFalse(isNarrowWidget(300))
        // 桌面还没给尺寸时按默认的 4×1。
        assertFalse(isNarrowWidget(0))
    }

    @Test
    fun savedMessageFollowsConnection() {
        assertEquals("已保存到拾页", captureMessage(duplicate = false, connected = true))
        assertEquals("已存本机", captureMessage(duplicate = false, connected = false))
        assertEquals("已有这条记录，已合并到原记录", captureMessage(duplicate = true, connected = false))
    }
}
