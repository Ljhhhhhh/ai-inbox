package app.shiye.mobile

import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.time.Instant

/**
 * 底部时盘面板。[confirm] 收到 UTC 时间串。
 * [fromText] 表示当前时间来自文字识别；[clear] 非空时显示「不提醒」或「取消提醒」。
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun TimeSheet(
    zone: String,
    existing: String,
    confirm: (String) -> Unit,
    dismiss: () -> Unit,
    title: String = if (existing.isBlank()) "定个时间" else "调整提醒时间",
    fromText: Boolean = false,
    clearLabel: String = "取消提醒",
    clear: (() -> Unit)? = null
) {
    val colors = ShiyePalette
    val zoneId = TodoTime.zone(zone)
    val now = rememberNow().atZone(zoneId)
    var epoch by rememberSaveable {
        mutableStateOf(TimePick.initial(instantOf(existing), java.time.ZonedDateTime.now(zoneId)).toEpochSecond())
    }
    var touched by rememberSaveable { mutableStateOf(false) }
    val selected = Instant.ofEpochSecond(epoch).atZone(zoneId)
    val past = !selected.isAfter(now)

    ModalBottomSheet(
        onDismissRequest = dismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = colors.paper,
        dragHandle = null
    ) {
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp)
                .padding(top = 14.dp, bottom = 20.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(title, Modifier.weight(1f).semantics { heading() },
                    fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold, fontSize = 20.sp, color = colors.pine)
                if (clear != null) TextButton(clear) { Text(clearLabel, color = colors.quiet) }
                IconButton(dismiss) { Icon(Icons.Outlined.Close, "关闭", tint = colors.quiet) }
            }
            ReminderDial(selected, fromText && !touched, now) {
                epoch = it.toEpochSecond()
                touched = true
            }
            Button({ confirm(selected.toInstant().toString()) }, Modifier.fillMaxWidth().heightIn(min = 50.dp), enabled = !past) {
                Text("定在 ${TodoTime.headline(selected.toInstant(), now.toInstant(), zoneId)}")
            }
        }
    }
}
