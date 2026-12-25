package app.shiye.mobile.sunset

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import org.junit.Assert.assertTrue
import org.junit.Test

class TonesTest {
    private fun ratio(a: Color, b: Color): Float {
        val (high, low) = listOf(a.luminance(), b.luminance()).sortedDescending()
        return (high + .05f) / (low + .05f)
    }
    private fun check(name: String, text: Color, surfaces: List<Color>) = surfaces.forEach {
        assertTrue("$name ${ratio(text, it)}", ratio(text, it) >= 4.5f)
    }

    @Test fun smallTextIsReadable() {
        for (c in listOf(Day, Night)) {
            val name = if (c.dark) "夜" else "日"
            check("$name ink", c.ink, listOf(c.skyTop, c.skyLow, c.soft))
            check("$name quiet", c.quiet, listOf(c.skyTop, c.skyLow, c.soft))
            check("$name hint", c.hint, listOf(c.skyTop, c.skyLow))
            check("$name rust", c.rust, listOf(c.skyTop, c.skyLow))
            check("$name good", c.good, listOf(c.skyTop, c.soft))
            check("$name fair", c.fair, listOf(c.skyTop, c.soft))
            check("$name act", c.act, listOf(c.skyTop, c.soft))
            check("$name onAct", c.onAct, listOf(c.act))
            check("$name onNear", c.onNear, listOf(c.near, c.nearLow))
            check("$name accent", c.accentOnNear, listOf(c.near, c.nearLow))
        }
        // 暖色纸面与夜间纸条占位字（≥ 4.5:1）
        check("日纸条提示", Day.slipHint, listOf(Day.slipBg))
        check("夜纸条提示", Night.slipHint, listOf(Night.slipBg))
        check("日提要", Day.excerpt, listOf(Day.skyTop))
        check("夜提要", Night.excerpt, listOf(Night.skyTop))
        check("日已读标题", Day.readInk, listOf(Day.skyTop))
        check("夜已读标题", Night.readInk, listOf(Night.skyTop))
        check("日已读提要", Day.readExcerpt, listOf(Day.skyTop))
        check("夜已读提要", Night.readExcerpt, listOf(Night.skyTop))
        check("日微囊文字", Day.chipInk, listOf(Day.chipBg))
        check("夜微囊文字", Night.chipInk, listOf(Night.chipBg))
        for (c in listOf(InsideDay, InsideNight)) {
            check("山里字", c.ink, listOf(c.top, c.middle, c.low, c.ridge, c.card, c.field.compositeOver(c.top)))
            check("山里灰字", c.dim, listOf(c.top, c.middle, c.low, c.card, c.field.compositeOver(c.top)))
            check("山里朱", c.accent, listOf(c.top, c.middle, c.low, c.card))
        }
    }

    @Test fun kindIconColorsMeetContrastOnRealBackgrounds() {
        // 白天 49F 类型色在白天纸面至少 3:1
        for ((name, color) in listOf(
            "日 全部" to Day.kindAll,
            "日 阅读" to Day.kindArticle,
            "日 想法" to Day.kindIdea,
            "日 待办" to Day.kindTask,
            "日 笔记" to Day.kindNote,
        )) {
            val r = ratio(color, Day.skyTop)
            assertTrue("$name on Day.skyTop=$r", r >= 3.0f)
        }
        // 夜间 49F 类型色在夜间纸面及山里深绿页（搜索结果）至少 3:1
        val darkSurfaces = listOf(
            Night.skyTop,
            InsideDay.top, InsideDay.middle, InsideDay.low,
            InsideNight.top, InsideNight.middle, InsideNight.low,
        )
        for ((name, color) in listOf(
            "夜 全部" to Night.kindAll,
            "夜 阅读" to Night.kindArticle,
            "夜 想法" to Night.kindIdea,
            "夜 待办" to Night.kindTask,
            "夜 笔记" to Night.kindNote,
        )) {
            for (bg in darkSurfaces) {
                val r = ratio(color, bg)
                assertTrue("$name on $bg=$r", r >= 3.0f)
            }
        }
    }
}
