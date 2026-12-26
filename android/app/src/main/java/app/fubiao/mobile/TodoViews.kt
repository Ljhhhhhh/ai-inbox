package app.fubiao.mobile

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import kotlinx.coroutines.delay
import java.time.Instant

/** 半分钟走一次的当前时间，相对时间与到期状态跟着更新。 */
@Composable
internal fun rememberNow(): Instant {
    var now by remember { mutableStateOf(Instant.now()) }
    LaunchedEffect(Unit) {
        while (true) {
            now = Instant.now()
            delay(30_000 - System.currentTimeMillis() % 30_000)
        }
    }
    return now
}
