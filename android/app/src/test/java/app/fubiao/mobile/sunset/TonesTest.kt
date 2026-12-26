package app.fubiao.mobile.sunset

import androidx.compose.ui.graphics.Color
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
            check("$name ink", c.ink, listOf(c.paper, c.raised, c.field, c.mint))
            check("$name body", c.body, listOf(c.paper, c.raised, c.field, c.mint))
            check("$name sub", c.sub, listOf(c.paper, c.raised, c.field, c.mint))
            check("$name hint", c.hint, listOf(c.paper, c.raised, c.field))
            check("$name rust", c.rust, listOf(c.paper, c.warn, c.err))
            check("$name good", c.good, listOf(c.paper, c.mint))
            check("$name fair", c.fair, listOf(c.paper, c.field))
            check("$name teal", c.teal, listOf(c.paper, c.raised, c.field, c.mint))
            check("$name primary", c.onFill, listOf(c.fill, c.fillPressed))
            check("$name receipt", c.onFill, listOf(c.toast, c.toastErr))
            check("$name receipt action", c.toastAct, listOf(c.toast))
        }
    }

    @Test fun kindIconColorsMeetContrastOnRealBackgrounds() {
        for (c in listOf(Day, Night)) {
            for (tile in listOf(c.read, c.idea, c.task, c.note, c.due)) {
                val r = ratio(tile.ink, tile.bg)
                assertTrue("${tile.ink} on ${tile.bg}=$r", r >= 3.0f)
            }
        }
    }
}
