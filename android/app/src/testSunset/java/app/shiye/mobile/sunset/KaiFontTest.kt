package app.shiye.mobile.sunset

import java.io.File
import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Test

class KaiFontTest {
    /** 读 cmap 里的 format 12 子表（覆盖基本区和扩展区）。 */
    private fun codepoints(file: File): List<IntRange> {
        val data = ByteBuffer.wrap(file.readBytes())
        fun u16(at: Int) = data.getShort(at).toInt() and 0xFFFF
        val cmap = (0 until u16(4)).map { 12 + it * 16 }.first { data.getInt(it) == 0x636D6170 }.let { data.getInt(it + 8) }
        val table = (0 until u16(cmap + 2)).map { cmap + data.getInt(cmap + 8 + it * 8) }.first { u16(it) == 12 }
        return (0 until data.getInt(table + 12)).map { table + 16 + it * 12 }.map { data.getInt(it)..data.getInt(it + 4) }
    }

    @Test fun bothWeightsHaveTheAddedCharacters() {
        for (weight in listOf("regular", "medium")) {
            val ranges = codepoints(File("src/sunset/res/font/shiye_kai_$weight.ttf"))
            val missing = "喆玥祎彧瑄翀昇堃赟犇燚嘅啲佢體裡說這個麵囧嘚卌镕™✓–".filter { c -> ranges.none { c.code in it } }
            assertEquals(weight, "", missing)
        }
    }
}
