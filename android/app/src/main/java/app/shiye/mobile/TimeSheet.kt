package app.shiye.mobile

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.snapping.rememberSnapFlingBehavior
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
import java.time.LocalDate
import java.time.LocalTime
import java.time.YearMonth
import java.time.ZonedDateTime
import java.time.temporal.ChronoUnit

/** 一个底部面板选完日期和时间。[confirm] 收到 UTC 时间串。 */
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
    var monthText by rememberSaveable { mutableStateOf(YearMonth.from(start).toString()) }
    val day = LocalDate.ofEpochDay(epochDay)
    val month = YearMonth.parse(monthText)
    val selected = day.atTime(LocalTime.of(hour, minute)).atZone(zoneId)
    val past = !selected.toInstant().isAfter(now.toInstant())
    fun select(value: ZonedDateTime) {
        epochDay = value.toLocalDate().toEpochDay()
        hour = value.hour
        minute = value.minute
        monthText = YearMonth.from(value).toString()
    }

    ModalBottomSheet(
        onDismissRequest = dismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = colors.paper
    ) {
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("确认提醒时间", Modifier.weight(1f).semantics { heading() }, fontFamily = FontFamily.Serif,
                    fontWeight = FontWeight.Bold, fontSize = 20.sp, color = colors.pine)
                Text(TodoTime.zoneName(zoneId), fontSize = 12.sp, color = colors.quiet)
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TimePick.presets(now.truncatedTo(ChronoUnit.SECONDS)).forEach { preset ->
                    val on = preset.at.toInstant() == selected.toInstant()
                    val shape = RoundedCornerShape(12.dp)
                    Column(
                        Modifier.weight(1f).clip(shape).background(if (on) colors.moss else colors.composerSurface)
                            .border(1.dp, if (on) colors.pine else colors.rule, shape)
                            .clickable(role = Role.Button) { select(preset.at) }
                            .semantics { this.selected = on }
                            .heightIn(min = 52.dp).padding(vertical = 6.dp),
                        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center
                    ) {
                        Text(preset.title, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = if (on) colors.pine else colors.ink)
                        Text(TodoTime.format(preset.at.toInstant(), zoneId, "HH:mm"), fontSize = 11.sp, color = colors.quiet)
                    }
                }
            }
            MonthGrid(month, day, now.toLocalDate(), { monthText = it.toString() }) {
                epochDay = it.toEpochDay()
                monthText = YearMonth.from(it).toString()
            }
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Wheel(hour, 24, "小时") { hour = it }
                Text(":", Modifier.padding(horizontal = 6.dp), fontSize = 20.sp, color = colors.pine, fontWeight = FontWeight.SemiBold)
                Wheel(minute, 60, "分钟") { minute = it }
                Spacer(Modifier.weight(1f))
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    for (value in listOf(9, 14, 20)) {
                        val on = hour == value && minute == 0
                        Box(
                            Modifier.width(92.dp).clip(CircleShape).background(if (on) colors.moss else Color.Transparent)
                                .border(1.dp, if (on) Color.Transparent else colors.rule, CircleShape)
                                .clickable(role = Role.Button) { hour = value; minute = 0 }
                                .semantics { this.selected = on }
                                .heightIn(min = 32.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Text("%02d:00".format(value), fontSize = 13.sp, color = if (on) colors.pine else colors.quiet,
                                fontWeight = FontWeight.Medium)
                        }
                    }
                }
            }
            Column(
                Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(if (past) colors.warm else colors.moss)
                    .padding(horizontal = 14.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(TodoTime.format(selected.toInstant(), zoneId,
                        (if (selected.year == now.year) "" else "yyyy年") + "M月d日 EEE HH:mm"), Modifier.weight(1f), fontSize = 14.sp,
                        fontWeight = FontWeight.SemiBold, color = if (past) colors.rust else colors.pine)
                    if (!past) Text(TodoTime.relative(selected.toInstant(), now.toInstant(), zoneId), fontSize = 12.sp, color = colors.quiet)
                }
                if (past) Text("这个时间已经过去，请选一个之后的时间。", fontSize = 12.sp, color = colors.rust)
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedButton(dismiss, Modifier.weight(1f).heightIn(min = 48.dp), border = BorderStroke(1.dp, colors.rule)) { Text("取消") }
                Button({ confirm(selected.toInstant().toString()) }, Modifier.weight(2f).heightIn(min = 48.dp), enabled = !past) {
                    Text("确认时间")
                }
            }
        }
    }
}

@Composable
private fun MonthGrid(month: YearMonth, day: LocalDate, today: LocalDate, show: (YearMonth) -> Unit, pick: (LocalDate) -> Unit) {
    val colors = ShiyePalette
    Column {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text("${month.year} 年 ${month.monthValue} 月", Modifier.weight(1f), fontSize = 14.sp, fontWeight = FontWeight.SemiBold,
                color = colors.ink)
            val first = !month.isAfter(YearMonth.from(today))
            IconButton({ show(month.minusMonths(1)) }, enabled = !first) {
                Icon(Icons.AutoMirrored.Outlined.KeyboardArrowLeft, "上个月", tint = if (first) colors.rule else colors.pine)
            }
            IconButton({ show(month.plusMonths(1)) }) {
                Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, "下个月", tint = colors.pine)
            }
        }
        Row(Modifier.fillMaxWidth()) {
            for (name in listOf("一", "二", "三", "四", "五", "六", "日")) {
                Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                    Text(name, fontSize = 11.sp, color = colors.quiet, fontWeight = FontWeight.Medium)
                }
            }
        }
        TimePick.weeks(month).forEach { week ->
            Row(Modifier.fillMaxWidth()) {
                week.forEach { date ->
                    val past = date.isBefore(today)
                    val inMonth = YearMonth.from(date) == month
                    val on = inMonth && date == day
                    Box(
                        Modifier.weight(1f).height(40.dp)
                            .clickable(enabled = !past, role = Role.Button) { pick(date) }
                            .semantics {
                                contentDescription = "${date.monthValue} 月 ${date.dayOfMonth} 日"
                                selected = on
                            },
                        contentAlignment = Alignment.Center
                    ) {
                        Box(
                            Modifier.size(34.dp).clip(CircleShape).background(if (on) colors.pine else Color.Transparent)
                                .border(1.dp, if (date == today && !on) colors.pine else Color.Transparent, CircleShape),
                            contentAlignment = Alignment.Center
                        ) {
                            Text("${date.dayOfMonth}", Modifier.alpha(if (on) 1f else if (past) 0.3f else if (inMonth) 1f else 0.6f),
                                fontSize = 13.sp, color = if (on) colors.onPine else colors.ink,
                                fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal)
                        }
                    }
                }
            }
        }
    }
}

/** 三行可见、首尾相接的滚轮，中间一行为当前值。 */
@Composable
private fun Wheel(value: Int, count: Int, label: String, change: (Int) -> Unit) {
    val colors = ShiyePalette
    val rowHeight = 36.dp
    val rowPx = with(LocalDensity.current) { rowHeight.toPx() }
    val middle = count * 500
    val state = rememberLazyListState(initialFirstVisibleItemIndex = middle + value - 1)
    val scope = rememberCoroutineScope()
    val current by rememberUpdatedState(change)
    fun centered() = state.firstVisibleItemIndex + if (state.firstVisibleItemScrollOffset > rowPx / 2) 2 else 1
    LaunchedEffect(state) {
        snapshotFlow { centered() % count }.distinctUntilChanged().drop(1).collect { current(it) }
    }
    // 快捷时间等外部改值时，让滚轮跟过去。
    LaunchedEffect(value) {
        if (!state.isScrollInProgress && centered() % count != value) state.scrollToItem(middle + value - 1)
    }
    LazyColumn(
        state = state,
        flingBehavior = rememberSnapFlingBehavior(state),
        modifier = Modifier.width(68.dp).height(rowHeight * 3).semantics {
            contentDescription = "$label $value"
            customActions = listOf(
                CustomAccessibilityAction("${label}加一") { current((value + 1) % count); true },
                CustomAccessibilityAction("${label}减一") { current((value + count - 1) % count); true }
            )
        }
    ) {
        items(count * 1000, key = { it }) { index ->
            val on = index % count == value
            Box(
                Modifier.fillMaxWidth().height(rowHeight).clip(RoundedCornerShape(10.dp))
                    .background(if (on) colors.moss else Color.Transparent)
                    .clickable { scope.launch { state.animateScrollToItem((index - 1).coerceAtLeast(0)) } },
                contentAlignment = Alignment.Center
            ) {
                Text("%02d".format(index % count), fontSize = if (on) 22.sp else 15.sp,
                    fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal,
                    color = if (on) colors.pine else colors.quiet.copy(alpha = 0.7f))
            }
        }
    }
}
