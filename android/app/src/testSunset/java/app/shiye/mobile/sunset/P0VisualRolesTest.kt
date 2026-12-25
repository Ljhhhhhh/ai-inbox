package app.shiye.mobile.sunset

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class P0VisualRolesTest {
    @Test fun designColorsUseTheirOwnSurfaces() {
        assertEquals(Color(0xFF2F7A5F), Day.goodOnPaper)
        assertReadable(Day.goodOnPaper, Day.skyTop)
        assertReadable(Day.good, Day.soft)
        assertEquals(Color(0xFFB4CCC1), InsideDay.dimOnGround)
        assertReadable(InsideDay.dimOnGround, InsideDay.top)
        assertEquals(Color(0x1FFFFFFF), InsideDay.field)
        assertEquals(Color(0x17FFFFFF), InsideDay.prompt)
        assertReadable(InsideDay.dim, InsideDay.field.compositeOver(InsideDay.top))
        assertEquals(Color(0xFFF0B48E), Night.offline)
        assertEquals(Color(0xFF8CA198), Night.hint)
        assertEquals(Color(0xFFEB6F49), Night.editCursor)
        assertReadable(Night.offline, Night.skyTop)
        assertReadable(Night.hint, Night.skyLow)
        for (palette in listOf(Day, Night)) {
            assertReadable(Night.onNear, palette.inactiveOnNear)
            assertReadable(palette.quiet, palette.soft)
        }
    }

    private fun assertReadable(ink: Color, surface: Color) {
        val (lighter, darker) = listOf(ink.luminance(), surface.luminance()).sortedDescending()
        assertTrue((lighter + .05f) / (darker + .05f) >= 4.5f)
    }
}
