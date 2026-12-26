package app.fubiao.mobile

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

}
