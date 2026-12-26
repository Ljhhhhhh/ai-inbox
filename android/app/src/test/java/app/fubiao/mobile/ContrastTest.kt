package app.fubiao.mobile

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import org.junit.Assert.assertTrue
import org.junit.Test

class ContrastTest {
    private fun ratio(a: Color, b: Color): Float {
        val (high, low) = listOf(a.luminance(), b.luminance()).sortedDescending()
        return (high + .05f) / (low + .05f)
    }

    private fun check(name: String, text: Color, surfaces: List<Color>) = surfaces.forEach {
        assertTrue("$name ${ratio(text, it)}", ratio(text, it) >= 4.5f)
    }

    @Test fun smallColouredTextIsReadableInBothThemes() {
        for (colors in listOf(LightFubiaoColors, DarkFubiaoColors)) {
            check("orangeText", colors.orangeText, listOf(colors.paper, colors.composerSurface, colors.warm))
            check("rust", colors.rust, listOf(colors.paper, colors.composerSurface, colors.warm))
            check("quiet", colors.quiet, listOf(colors.paper, colors.composerSurface, colors.moss, colors.composerChip))
            Kind.entries.forEach { check(it.name, it.tint(colors), listOf(colors.paper, colors.composerSurface, colors.moss)) }
        }
    }
}
