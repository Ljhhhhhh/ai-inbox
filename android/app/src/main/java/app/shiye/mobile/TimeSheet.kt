package app.shiye.mobile

import android.content.res.Configuration
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneOffset
import java.time.ZonedDateTime
import java.time.temporal.ChronoUnit
import java.util.Locale

private fun utcMillis(day: LocalDate): Long = day.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()

/** 常用时间点一下即定，其余只选日期和钟点。[confirm] 收到 UTC 时间串。 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun TimeSheet(zone: String, existing: String, confirm: (String) -> Unit, dismiss: () -> Unit) {
    val colors = ShiyePalette
    val zoneId = TodoTime.zone(zone)
    val now = rememberNow().atZone(zoneId)
    val start = remember { TimePick.initial(instantOf(existing), ZonedDateTime.now(zoneId)) }
    var epochDay by rememberSaveable { mutableStateOf(start.toLocalDate().toEpochDay()) }
    var hour by rememberSaveable { mutableStateOf(start.hour) }
    var minute by rememberSaveable { mutableStateOf(start.minute) }
    var pickingDay by rememberSaveable { mutableStateOf(false) }
    var pickingClock by rememberSaveable { mutableStateOf(false) }
    val day = LocalDate.ofEpochDay(epochDay)
    val selected = day.atTime(LocalTime.of(hour, minute)).atZone(zoneId)
    val past = !selected.toInstant().isAfter(now.toInstant())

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
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(if (existing.isBlank()) "定个时间" else "换个时间", Modifier.semantics { heading() },
                    fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold, fontSize = 20.sp, color = colors.pine)
                Text(TodoTime.zoneName(zoneId), Modifier.weight(1f), fontSize = 12.sp, color = colors.quiet)
                IconButton(dismiss) { Icon(Icons.Outlined.Close, "关闭", tint = colors.quiet) }
            }
            TimePick.presets(now.truncatedTo(ChronoUnit.SECONDS)).chunked(2).forEach { pair ->
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    pair.forEach { preset ->
                        val shape = RoundedCornerShape(12.dp)
                        val at = preset.at.toInstant()
                        Column(
                            Modifier.weight(1f).clip(shape).background(colors.composerSurface).border(1.dp, colors.rule, shape)
                                .clickable(role = Role.Button, onClickLabel = "定在这个时间") { confirm(at.toString()) }
                                .heightIn(min = 56.dp).padding(horizontal = 14.dp, vertical = 10.dp),
                            verticalArrangement = Arrangement.spacedBy(2.dp)
                        ) {
                            Text(preset.title, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = colors.ink)
                            Text(
                                if (preset.at.toLocalDate() == now.toLocalDate()) TodoTime.format(at, zoneId, "HH:mm")
                                else TodoTime.short(at, now.toInstant(), zoneId),
                                fontSize = 12.sp, color = colors.quiet
                            )
                        }
                    }
                }
            }
            CardGroup {
                PickRow("日期", TodoTime.format(selected.toInstant(), zoneId,
                    (if (selected.year == now.year) "" else "yyyy 年 ") + "M 月 d 日 EEEE")) { pickingDay = true }
                Line()
                PickRow("钟点", "%02d:%02d".format(hour, minute)) { pickingClock = true }
            }
            if (past) Text("这个时间已经过去，请选一个之后的时间。", fontSize = 12.sp, color = colors.rust)
            Button({ confirm(selected.toInstant().toString()) }, Modifier.fillMaxWidth().heightIn(min = 50.dp), enabled = !past) {
                Text("定在 ${TodoTime.short(selected.toInstant(), now.toInstant(), zoneId)}")
            }
        }
    }

    if (pickingDay) Chinese {
        val today = utcMillis(now.toLocalDate())
        val state = rememberDatePickerState(
            initialSelectedDateMillis = utcMillis(day),
            selectableDates = object : SelectableDates {
                override fun isSelectableDate(utcTimeMillis: Long) = utcTimeMillis >= today
            }
        )
        DatePickerDialog(
            onDismissRequest = { pickingDay = false },
            confirmButton = {
                TextButton({
                    state.selectedDateMillis?.let { epochDay = Math.floorDiv(it, 86_400_000L) }
                    pickingDay = false
                }) { Text("好") }
            },
            dismissButton = { TextButton({ pickingDay = false }) { Text("取消") } }
        ) { Chinese { DatePicker(state, showModeToggle = false) } }
    }
    if (pickingClock) {
        val state = rememberTimePickerState(initialHour = hour, initialMinute = minute, is24Hour = true)
        AlertDialog(
            onDismissRequest = { pickingClock = false },
            text = {
                Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()),
                    horizontalAlignment = Alignment.CenterHorizontally) { TimePicker(state) }
            },
            confirmButton = {
                TextButton({
                    hour = state.hour
                    minute = state.minute
                    pickingClock = false
                }) { Text("好") }
            },
            dismissButton = { TextButton({ pickingClock = false }) { Text("取消") } }
        )
    }
}

/** 系统日期组件跟随手机语言；界面其余部分只有中文，这里保持一致。弹窗内容会重置语言，需要在里面再套一次。 */
@Composable
private fun Chinese(content: @Composable () -> Unit) {
    val context = LocalContext.current
    val configuration = Configuration(LocalConfiguration.current).apply { setLocale(Locale.SIMPLIFIED_CHINESE) }
    CompositionLocalProvider(
        LocalContext provides context.createConfigurationContext(configuration),
        LocalConfiguration provides configuration,
        content = content
    )
}

@Composable
private fun PickRow(label: String, value: String, open: () -> Unit) {
    val colors = ShiyePalette
    Row(
        Modifier.fillMaxWidth().clickable(role = Role.Button, onClickLabel = "选择$label", onClick = open).heightIn(min = 48.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Text(label, Modifier.weight(1f), fontSize = 13.sp, color = colors.quiet)
        Text(value, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = colors.ink)
        Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, Modifier.size(18.dp), tint = colors.quiet)
    }
}
