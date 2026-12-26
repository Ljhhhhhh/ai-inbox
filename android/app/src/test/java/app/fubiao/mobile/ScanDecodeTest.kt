package app.fubiao.mobile

import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ScanDecodeTest {
    private val link = "shiye://pair?base_url=https%3A%2F%2Fexample.com&code=K7QF-9M2X"

    private fun frame(inverted: Boolean): ByteArray {
        val matrix = QRCodeWriter().encode(link, BarcodeFormat.QR_CODE, SIZE, SIZE)
        return ByteArray(SIZE * SIZE) { if (matrix[it % SIZE, it / SIZE] != inverted) 0 else -1 }
    }

    @Test
    fun readsDarkOnLightAndLightOnDarkCodes() {
        assertEquals(link, decodeLuminance(frame(false), SIZE, SIZE))
        assertEquals(link, decodeLuminance(frame(true), SIZE, SIZE))
    }

    @Test
    fun blankFrameHasNoCode() {
        assertNull(decodeLuminance(ByteArray(SIZE * SIZE) { -1 }, SIZE, SIZE))
    }

    private companion object {
        const val SIZE = 320
    }
}
