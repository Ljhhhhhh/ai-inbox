package app.fubiao.mobile

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader

/** 从一帧灰度数据里找二维码；找不到返回 null。 */
internal fun decodeLuminance(data: ByteArray, width: Int, height: Int): String? {
    val source = PlanarYUVLuminanceSource(data, width, height, 0, 0, width, height, false)
    // 浅色终端里打印的二维码黑白相反，原样读不出时反色再试一次。
    return sequenceOf(source, source.invert()).firstNotNullOfOrNull { candidate ->
        runCatching {
            QRCodeReader().decode(BinaryBitmap(HybridBinarizer(candidate)), mapOf(DecodeHintType.TRY_HARDER to true)).text
        }.getOrNull()
    }
}
