package app.fubiao.mobile.sunset

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class P0VisualRolesTest {
    @Test fun designColorsUseTheirOwnSurfaces() {
        assertEquals(Color(0xFF006D6B), Day.teal)
        assertEquals(Color(0xFF9EE0CD), Night.teal)
        for (palette in listOf(Day, Night)) {
            assertReadable(palette.teal, palette.paper)
            assertReadable(palette.hint, palette.field)
            assertReadable(palette.rust, palette.err)
            assertReadable(palette.onFill, palette.fill)
            assertReadable(palette.onFill, palette.fillPressed)
            assertReadable(palette.toastAct, palette.toast)
        }
    }

    private fun assertReadable(ink: Color, surface: Color) {
        val (lighter, darker) = listOf(ink.luminance(), surface.luminance()).sortedDescending()
        assertTrue((lighter + .05f) / (darker + .05f) >= 4.5f)
    }
}
