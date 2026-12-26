package app.fubiao.mobile.sunset

import java.io.File
import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Test

class TideNumFontTest {
    private fun codepoints(file: File): List<IntRange> {
        val data = ByteBuffer.wrap(file.readBytes())
        fun u16(at: Int) = data.getShort(at).toInt() and 0xFFFF
        val cmap = (0 until u16(4)).map { 12 + it * 16 }.first { data.getInt(it) == 0x636D6170 }.let { data.getInt(it + 8) }
        val table = (0 until u16(cmap + 2)).map { cmap + data.getInt(cmap + 8 + it * 8) }.first { u16(it) == 4 }
        val count = u16(table + 6) / 2
        return (0 until count).map { u16(table + 16 + count * 2 + it * 2)..u16(table + 14 + it * 2) }
    }

    @Test fun bothWeightsCoverTheNumericAlphabet() {
        for (weight in listOf("medium", "semibold")) {
            val ranges = codepoints(File("src/main/res/font/tide_num_$weight.ttf"))
            val missing = "0123456789:.,-–/+%×".filter { c -> ranges.none { c.code in it } }
            assertEquals(weight, "", missing)
        }
    }
}
