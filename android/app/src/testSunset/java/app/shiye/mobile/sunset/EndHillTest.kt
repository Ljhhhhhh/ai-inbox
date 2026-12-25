package app.shiye.mobile.sunset

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** 底部回话条、工具行与固定山页的尺寸和内容占比。 */
class EndHillTest {
    private val reached = hillShape(0f)

    @Test fun quickCaptureHillGrowsWhileTalking() {
        assertShape(reached, crest = 66f, sun = 56f, center = 80f, clearance = 112f)
        assertEquals(20f, reached.footBottom, 0f)
        assertEquals(1f, reached.footAlpha, 0f)

        val talking = hillShape(1f)
        assertShape(talking, crest = 112f, sun = 84f, center = 142f, clearance = 238f)
        assertEquals(28f, talking.footBottom, 0f)
        assertEquals(1f, talking.footAlpha, 0f)
    }

    /** 347×754 dp、状态栏 36 dp：详情页常驻回话条阅读途中 >= 80%，键盘弹出 >= 45%。 */
    @Test fun contentKeepsItsShareOfA347By754Screen() {
        val height = 754f
        val status = 36f
        val replyBarHeight = 66f
        val reading = readableHeight(height, status, replyBarHeight, bottomFade = 0f)
        assertTrue("reading ratio ${reading / height}", reading / height >= .80f)
        val keyboard = readableHeight(height, status, 280f + replyBarHeight, bottomFade = 0f)
        assertTrue("keyboard ratio ${keyboard / height}", keyboard / height >= .45f)
    }

    /** 31 sp 正好两行、34 sp 要三行的标题仍用 31 sp；31 sp 放不下两行才降到 24 sp。 */
    @Test fun titleDropsTo24OnlyWhenItNeedsAThirdLineAt31() {
        assertEquals(31f, titleSize { size -> if (size >= 34f) 3 else 2 }, 0f)
        assertEquals(24f, titleSize { size -> if (size >= 31f) 3 else 2 }, 0f)
    }

    private fun assertShape(shape: HillShape, crest: Float, sun: Float, center: Float, clearance: Float) {
        assertEquals(crest, shape.slope.crest, 0f)
        assertEquals(sun, shape.sunSize, 0f)
        assertEquals(center, shape.sunCenter, 0f)
        assertEquals(clearance, shape.clearance, 0f)
    }
}
