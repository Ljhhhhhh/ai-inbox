package app.fubiao.mobile.sunset

import androidx.compose.ui.graphics.toArgb
import app.fubiao.mobile.Edition
import app.fubiao.mobile.R
import com.google.zxing.BinaryBitmap
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.math.abs
import kotlin.math.roundToInt

/** 浮标动作、小组件选版、分享图的二维码和分享回执。画图本身靠模拟器验。 */
class FubiaoShareTest {
    @Test fun buoyMotionStartsAndEndsAtRest() {
        for (t in listOf(0f, BuoyMotion.SwayMs, 5000f)) {
            assertEquals(0f, BuoyMotion.sway(t, 9f, 480f), 0f)
            assertEquals(0f, BuoyMotion.bob(t), 0f)
            assertEquals(0f, BuoyMotion.sink(t), 0f)
            for (pose in listOf(BuoyMotion.swayPose(t), BuoyMotion.sinkPose(t))) {
                assertEquals(0f, pose.rotation, 0f)
                assertEquals(0f, pose.dip, 0f)
                // 水纹在 0 和 1 都不画。
                assertTrue(pose.ring == 0f || pose.ring == 1f)
                assertTrue(pose.ring2 == 0f || pose.ring2 == 1f)
            }
        }
    }

    @Test fun buoySinksFortyPercentAndBobsThirteen() {
        val times = (0..1400).map(Int::toFloat)
        assertEquals(.40f, times.maxOf { BuoyMotion.sink(it) } / BuoyShape.Grid, .02f)
        assertEquals(.13f, times.maxOf { -BuoyMotion.bob(it) } / BuoyShape.Grid, .01f)
        assertTrue(times.maxOf { abs(BuoyMotion.sway(it, 9f, 480f)) } in 5f..9f)
    }

    @Test fun widgetPicksLayoutBySize() {
        assertEquals(R.layout.capture_widget, Edition.widgetLayout(320, 164))
        assertEquals(R.layout.capture_widget_square, Edition.widgetLayout(152, 164))
        assertEquals(R.layout.capture_widget_row, Edition.widgetLayout(320, 72))
        assertEquals(R.layout.capture_widget_small, Edition.widgetLayout(152, 72))
        // 桌面还没给尺寸时用大版；边界值各落一边。
        assertEquals(R.layout.capture_widget, Edition.widgetLayout(0, 0))
        assertEquals(R.layout.capture_widget_square, Edition.widgetLayout(219, 130))
        assertEquals(R.layout.capture_widget_row, Edition.widgetLayout(220, 129))
    }

    @Test fun widgetHintShortensWithWidth() {
        assertEquals("记一句，或贴链接", Edition.widgetHint(320, 164))
        assertEquals("记一句", Edition.widgetHint(254, 164))
        assertEquals("记一句", Edition.widgetHint(152, 72))
        assertEquals("", Edition.widgetHint(121, 72))
        assertEquals("记一句", Edition.widgetHint(121, 164))
    }

    @Test fun widgetDrawsTheSameBuoy() {
        for (name in listOf("widget_buoy_back", "widget_buoy_saved")) {
            val xml = File("src/main/res/drawable/$name.xml").readText()
            assertTrue(name, BuoyShape.Body in xml)
        }
    }

    @Test fun qrPointsAtTheSourceOnlyWhenUsable() {
        val own = posterLink("https://mp.weixin.qq.com/s/abcdef123456")
        assertEquals("https://mp.weixin.qq.com/s/abcdef123456", own.url)
        assertEquals("扫码看原文", own.caption)
        assertEquals("https://example.com/%E6%B5%B7", posterLink("https://example.com/海").url)
        val long = "https://example.com/?q=" + "a".repeat(400)
        for (source in listOf("", "ftp://example.com/a", "javascript:alert(1)", "只是一句话", "https://a b", long)) {
            val link = posterLink(source)
            assertEquals(source, "https://github.com/Ljhhhhhh/ai-inbox", link.url)
            assertEquals("先收下，再决定下一步", link.caption)
        }
    }

    @Test fun qrDecodesOnEveryStyle() {
        val box = 216
        val frame = box + 48
        for (source in listOf("https://mp.weixin.qq.com/s/abcdef123456", "https://example.com/" + "a".repeat(230), "")) {
            val link = posterLink(source)
            val cell = qrCell(box.toFloat(), link.modules.width)
            val left = 24 + ((box - cell * link.modules.width) / 2f).roundToInt()
            for (style in PosterStyle.entries) {
                val paper = (if (style == PosterStyle.Night) Night else Day).paper.toArgb()
                val pixels = IntArray(frame * frame) { paper }
                fun fill(x: Int, y: Int, side: Int, color: Int) {
                    for (row in y until y + side) pixels.fill(color, row * frame + x, row * frame + x + side)
                }
                fill(24, 24, box, -1)
                for (row in 0 until link.modules.height) for (column in 0 until link.modules.width) {
                    if (link.modules[column, row]) fill(left + column * cell, left + row * cell, cell, Day.ink.toArgb())
                }
                val image = BinaryBitmap(HybridBinarizer(RGBLuminanceSource(frame, frame, pixels)))
                assertEquals("${style.label} $source", link.url, QRCodeReader().decode(image).text)
            }
        }
    }

    @Test fun shareReceiptKeepsTheOldWording() {
        assertEquals("收下了" to "已存本机", shareReceipt(false, false, 1, 0))
        assertEquals("这一页收过了" to "", shareReceipt(false, true, 1, 0))
        assertEquals("原文留在本机了，要改一下才能传" to "", shareReceipt(true, true, 1, 1))
        assertEquals("收下了" to "已存本机，收下 3 件，跳过 1 件", shareReceipt(false, false, 3, 1))
    }

    @Test fun shareCardShowsOneTitleAndOneSource() {
        assertEquals("标题" to "公众号", shareCardText("标题", "正文", "", "公众号", emptyList()))
        val link = "https://example.com/a"
        assertEquals(link to "example.com", shareCardText("", link, link, "网页", emptyList()))
        assertEquals("a.png、b.png" to "图片，2 项", shareCardText("", "", "", "图片 · 2 项", listOf("a.png", "b.png")))
    }
}
