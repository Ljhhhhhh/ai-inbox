package app.shiye.mobile

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.time.LocalDate
import java.time.ZonedDateTime

/** 时盘：大号时间、月历、时分微调和一天的时刻尺。 */
@Composable
internal fun ReminderDial(value: ZonedDateTime, fromText: Boolean, now: ZonedDateTime, set: (ZonedDateTime) -> Unit) {
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Headline(value, fromText, now)
        Month(value, now, set)
        HorizontalDivider(color = ShiyePalette.rule)
        Clock(value, now, set)
        Ruler(value, now, set)
    }
}

@Composable
private fun Headline(value: ZonedDateTime, fromText: Boolean, now: ZonedDateTime) {
    val colors = ShiyePalette
    val past = !value.isAfter(now)
    val at = value.toInstant()
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(colors.composerChip)
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Box(Modifier.size(7.dp).clip(CircleShape).background(colors.orange))
        Column(Modifier.weight(1f)) {
            Text(TodoTime.headline(at, now.toInstant(), value.zone), fontFamily = FontFamily.Serif,
                fontWeight = FontWeight.Bold, fontSize = 24.sp, color = if (past) colors.rust else colors.pine)
            Text(
                if (past) "这个时间已经过去"
                else TodoTime.format(at, value.zone, "M 月 d 日 EEEE") + if (fromText) " · 文字识别" else "",
                fontSize = 12.sp, color = if (past) colors.rust else colors.quiet
            )
        }
        if (!past) Text(TodoTime.relative(at, now.toInstant(), value.zone), fontSize = 12.sp,
            fontWeight = FontWeight.SemiBold, color = colors.pine)
    }
}

@Composable
private fun Month(value: ZonedDateTime, now: ZonedDateTime, set: (ZonedDateTime) -> Unit) {
    val colors = ShiyePalette
    val today = now.toLocalDate()
    val chosen = value.toLocalDate()
    // 时间换到别的月份时月历跟过去，翻页本身不改时间。
    var shown by rememberSaveable(chosen) { mutableStateOf(chosen.withDayOfMonth(1).toEpochDay()) }
    val month = LocalDate.ofEpochDay(shown)
    val first = month.minusDays((month.dayOfWeek.value - 1).toLong())
    val weeks = (month.dayOfWeek.value - 1 + month.lengthOfMonth() + 6) / 7

    Column(Modifier.fillMaxWidth()) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("${month.year} 年 ${month.monthValue} 月", Modifier.weight(1f), fontSize = 14.sp,
                fontWeight = FontWeight.SemiBold, color = colors.ink)
            IconButton({ shown = month.minusMonths(1).toEpochDay() }, enabled = month.isAfter(today.withDayOfMonth(1))) {
                Icon(Icons.AutoMirrored.Outlined.KeyboardArrowLeft, "上个月")
            }
            IconButton({ shown = month.plusMonths(1).toEpochDay() }) {
                Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, "下个月")
            }
        }
        Row {
            listOf("一", "二", "三", "四", "五", "六", "日").forEach {
                Text(it, Modifier.weight(1f), textAlign = TextAlign.Center, fontSize = 12.sp, color = colors.quiet)
            }
        }
        repeat(weeks) { week ->
            Row {
                repeat(7) { index ->
                    val date = first.plusDays((week * 7 + index).toLong())
                    val inMonth = date.month == month.month
                    val gone = date.isBefore(today)
                    val on = inMonth && date == chosen
                    Column(
                        Modifier.weight(1f).height(40.dp)
                            .clickable(enabled = !gone, role = Role.Button) { set(TimePick.on(date, value, now)) }
                            .semantics {
                                selected = on
                                contentDescription = "${date.monthValue} 月 ${date.dayOfMonth} 日"
                            },
                        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center
                    ) {
                        Box(
                            Modifier.size(34.dp).clip(CircleShape).background(if (on) colors.pine else colors.paper),
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                date.dayOfMonth.toString(), fontSize = 14.sp,
                                fontWeight = if (on || date == today) FontWeight.SemiBold else FontWeight.Normal,
                                color = when {
                                    on -> colors.onPine
                                    gone -> colors.quiet.copy(alpha = 0.4f)
                                    !inMonth -> colors.quiet
                                    else -> colors.ink
                                }
                            )
                            if (date == today) Box(
                                Modifier.align(Alignment.BottomCenter).padding(bottom = 3.dp).size(4.dp)
                                    .clip(CircleShape).background(colors.orange)
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun Clock(value: ZonedDateTime, now: ZonedDateTime, set: (ZonedDateTime) -> Unit) {
    val colors = ShiyePalette
    val shape = RoundedCornerShape(24.dp)
    Row(
        Modifier.border(1.dp, colors.rule, shape).padding(horizontal = 4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Step("−", "提前 5 分钟") { set(TimePick.nudge(value, -1, now)) }
        Digits("时", value.hour, 23, { set(value.withHour(it)) }) { set(TimePick.bump(value, now)) }
        Text(":", fontSize = 18.sp, fontWeight = FontWeight.SemiBold, color = colors.quiet)
        Digits("分", value.minute, 59, { set(value.withMinute(it)) }) { set(TimePick.bump(value, now)) }
        Step("+", "推后 5 分钟") { set(TimePick.nudge(value, 1, now)) }
    }
}

@Composable
private fun Step(sign: String, label: String, action: () -> Unit) {
    Box(
        Modifier.size(44.dp).clip(CircleShape).clickable(role = Role.Button, onClick = action)
            .semantics { contentDescription = label },
        contentAlignment = Alignment.Center
    ) { Text(sign, fontSize = 20.sp, color = ShiyePalette.quiet) }
}

/** 两位数字，可直接键入；输入过程中原样接收，离开时才把过去的时间挪到之后。 */
@Composable
private fun Digits(label: String, number: Int, max: Int, type: (Int) -> Unit, done: () -> Unit) {
    val colors = ShiyePalette
    val focus = LocalFocusManager.current
    var focused by remember { mutableStateOf(false) }
    var text by remember { mutableStateOf("") }
    BasicTextField(
        value = if (focused) text else "%02d".format(number),
        onValueChange = { next ->
            text = next.filter(Char::isDigit).takeLast(2)
            text.toIntOrNull()?.takeIf { it <= max }?.let(type)
        },
        modifier = Modifier.width(34.dp).semantics { contentDescription = label }.onFocusChanged {
            if (it.isFocused == focused) return@onFocusChanged
            focused = it.isFocused
            if (focused) text = "" else done()
        },
        singleLine = true,
        textStyle = TextStyle(fontSize = 19.sp, fontWeight = FontWeight.SemiBold, color = colors.ink, textAlign = TextAlign.Center),
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number, imeAction = ImeAction.Done),
        keyboardActions = KeyboardActions(onDone = { focus.clearFocus() })
    )
}

@Composable
private fun Ruler(value: ZonedDateTime, now: ZonedDateTime, set: (ZonedDateTime) -> Unit) {
    val colors = ShiyePalette
    val day = value.toLocalDate()
    val today = day == now.toLocalDate()
    // 手势协程不随重组重启，取最新的值。
    val pick by rememberUpdatedState { x: Float, width: Float, inset: Float ->
        set(TimePick.ruler((x - inset) / (width - inset * 2), day, now))
    }
    Column {
        Canvas(
            Modifier.fillMaxWidth().height(44.dp)
                .pointerInput(Unit) { detectTapGestures { pick(it.x, size.width.toFloat(), 10.dp.toPx()) } }
                .pointerInput(Unit) {
                    detectHorizontalDragGestures { change, _ -> pick(change.position.x, size.width.toFloat(), 10.dp.toPx()) }
                }
                .semantics {
                    contentDescription = "时刻尺"
                    progressBarRangeInfo = ProgressBarRangeInfo(TimePick.fraction(value), 0f..1f)
                    setProgress { set(TimePick.ruler(it, day, now)); true }
                }
        ) {
            val inset = 10.dp.toPx()
            val span = size.width - inset * 2
            val radius = CornerRadius(12.dp.toPx())
            drawRoundRect(colors.composerChip, cornerRadius = radius)
            if (today) drawRoundRect(colors.rule.copy(alpha = 0.55f),
                size = Size(inset + span * TimePick.fraction(now), size.height), cornerRadius = radius)
            for (index in 0..18) {
                val x = inset + span * index / 18
                val tick = if (index % 6 == 0) 16.dp.toPx() else 8.dp.toPx()
                drawLine(colors.quiet.copy(alpha = 0.45f), Offset(x, size.height - 5.dp.toPx() - tick),
                    Offset(x, size.height - 5.dp.toPx()), 1.dp.toPx())
            }
            if (today) {
                val x = inset + span * TimePick.fraction(now)
                drawLine(colors.orange, Offset(x, 0f), Offset(x, size.height), 2.dp.toPx())
            }
            val handle = Size(12.dp.toPx(), 34.dp.toPx())
            drawRoundRect(colors.pine,
                topLeft = Offset(inset + span * TimePick.fraction(value) - handle.width / 2, (size.height - handle.height) / 2),
                size = handle, cornerRadius = CornerRadius(handle.width / 2))
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            listOf("06:00", "12:00", "18:00", "24:00").forEach { Text(it, fontSize = 11.sp, color = colors.quiet) }
        }
    }
}
