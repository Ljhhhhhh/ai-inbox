package app.shiye.mobile

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.KeyboardArrowDown
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import org.json.JSONObject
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

private val cardShape = RoundedCornerShape(18.dp)

@Composable
private fun toneColor(tone: Tone): Color = when (tone) {
    Tone.Green -> ShiyePalette.pine
    Tone.Orange -> ShiyePalette.orangeText
    Tone.Muted -> ShiyePalette.quiet
}

/** 淡彩远山：只画在卡片右下角，内容之下、描边之内。 */
@Composable
internal fun DistantHills(sun: Boolean, modifier: Modifier) {
    val dark = ShiyePalette.paper == DarkShiyeColors.paper
    val tones = if (dark) listOf(Color(0xFF1F2F29), Color(0xFF24362F), Color(0xFF2B4038), Color(0xFF4D352B))
    else listOf(Color(0xFFEDF4EE), Color(0xFFE1EDE4), Color(0xFFD3E4D8), Color(0xFFFAE3D6))
    Canvas(modifier) {
        val w = 190.dp.toPx()
        val h = 56.dp.toPx()
        val left = size.width - w
        val top = size.height - h
        fun x(v: Float) = left + v / 260f * w
        fun y(v: Float) = top + v / 66f * h
        if (sun) drawCircle(tones[3], 11.dp.toPx(), Offset(size.width - 46.dp.toPx(), size.height - 64.dp.toPx()))
        fun layer(color: Color, start: Offset, curves: List<FloatArray>) {
            val path = Path().apply {
                moveTo(x(start.x), y(start.y))
                curves.forEach { c -> cubicTo(x(c[0]), y(c[1]), x(c[2]), y(c[3]), x(c[4]), y(c[5])) }
                lineTo(x(260f), y(66f))
                close()
            }
            drawPath(path, color)
        }
        layer(tones[0], Offset(0f, 66f), listOf(
            floatArrayOf(34f, 58f, 58f, 28f, 92f, 24f), floatArrayOf(122f, 21f, 138f, 44f, 164f, 32f),
            floatArrayOf(196f, 17f, 220f, 0f, 260f, 6f)))
        layer(tones[1], Offset(44f, 66f), listOf(
            floatArrayOf(78f, 62f, 104f, 42f, 134f, 44f), floatArrayOf(166f, 46f, 184f, 54f, 208f, 40f),
            floatArrayOf(228f, 29f, 244f, 26f, 260f, 28f)))
        layer(tones[2], Offset(104f, 66f), listOf(
            floatArrayOf(140f, 64f, 164f, 56f, 192f, 58f), floatArrayOf(218f, 60f, 240f, 52f, 260f, 48f)))
    }
}

/** 整圈同色描边的卡片；告警态整体换暖底。 */
@Composable
private fun TodoSurface(warm: Boolean, hills: Boolean, sun: Boolean = true, content: @Composable ColumnScope.() -> Unit) {
    val colors = ShiyePalette
    Box(
        Modifier.fillMaxWidth().clip(cardShape)
            .background(if (warm) colors.warm else colors.composerSurface)
            .border(1.dp, if (warm) colors.warmRule else colors.rule, cardShape)
    ) {
        // 系统字体放大后文字会伸进右下角，这时整个装饰都不画。
        if (hills && !warm && LocalDensity.current.fontScale <= 1.15f) DistantHills(sun, Modifier.matchParentSize().padding(1.dp))
        Column(Modifier.fillMaxWidth().padding(start = 18.dp, end = 18.dp, top = 18.dp, bottom = 20.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp), content = content)
    }
}

@Composable
private fun StatusLabel(text: String, color: Color, done: Boolean = false, dot: Color = color) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
        if (done) Icon(Icons.Outlined.Check, null, Modifier.size(16.dp), tint = color)
        else Box(Modifier.size(7.dp).clip(CircleShape).background(dot))
        Text(text, color = color, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
internal fun ReminderCardView(card: ReminderCardModel, enableNotifications: () -> Unit) {
    val colors = ShiyePalette
    val tone = toneColor(card.tone)
    // 只有一行状态的矮卡片放不下装饰，会压到文字。
    // 带日期的写法更长：缩小字号，并且不画暖日。
    val long = (card.headline?.length ?: 0) > 9
    TodoSurface(card.warm, hills = card.headline != null || card.title != null, sun = !long) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
            Box(Modifier.weight(1f)) { StatusLabel(card.status, tone, card.done, if (card.tone == Tone.Orange) colors.orange else tone) }
            card.relative?.let {
                Text(it, color = if (card.warm) colors.orangeText else colors.quiet, fontSize = 12.sp, fontWeight = FontWeight.Medium)
            }
        }
        if (card.headline != null) Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(card.headline, fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold,
                fontSize = if (long) 28.sp else 36.sp, lineHeight = if (long) 38.sp else 46.sp,
                color = if (card.done) colors.quiet else if (card.warm) colors.orangeText else colors.pine)
            card.dateLine?.let { Text(it, fontSize = 13.sp, color = colors.quiet) }
        }
        if (card.title != null) Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(card.title, fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold, fontSize = 22.sp, color = colors.ink)
            card.hint?.let { Text(it, fontSize = 13.sp, color = colors.quiet) }
        }
        card.note?.let {
            Text(it, fontSize = 13.sp, lineHeight = 19.sp, color = colors.quiet)
        }
        if (card.offerNotifications) OutlinedButton(enableNotifications, Modifier.heightIn(min = 48.dp)) { Text("开启系统通知") }
    }
}

/** 提醒记录时间线，最新一条在最上。 */
@Composable
internal fun ReminderTimeline(record: JSONObject) {
    val history = record.objects("reminder_history").asReversed()
    val now = rememberNow()
    if (history.isEmpty()) return
    val colors = ShiyePalette
    val zone = record.str("timezone")
    fun planned(value: String) = instantOf(value)?.let { TodoTime.headline(it, now, TodoTime.zone(zone)) }.orEmpty()
    Column(Modifier.padding(horizontal = 6.dp)) {
        Text("提醒记录", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = colors.quiet)
        Spacer(Modifier.height(8.dp))
        history.forEachIndexed { index, entry ->
            Row(Modifier.height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Column(Modifier.width(8.dp).fillMaxHeight(), horizontalAlignment = Alignment.CenterHorizontally) {
                    Box(Modifier.width(1.dp).height(6.dp).background(if (index > 0) colors.rule else Color.Transparent))
                    Box(Modifier.size(8.dp).clip(CircleShape).background(if (index == 0) colors.pine else colors.rule))
                    if (index < history.lastIndex) Box(Modifier.width(1.dp).weight(1f).background(colors.rule))
                }
                Column(Modifier.padding(bottom = 12.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        historyLabel(entry.str("action"), planned(entry.str("remind_at")),
                            dropped = index == 0 && record.str("reminder_state") == "cancelled"),
                        fontSize = 14.sp, color = if (index == 0) colors.ink else colors.quiet,
                        fontWeight = if (index == 0) FontWeight.SemiBold else FontWeight.Normal
                    )
                    Text(displayTime(entry.str("at"), zone), fontSize = 12.sp, color = colors.quiet)
                }
            }
        }
    }
}

internal data class TodoChoice(val label: String, val enabled: Boolean = true, val action: () -> Unit)

/** 详情页底部操作区：一个实心主按钮，其下两个并排次按钮，最后一个文字按钮。 */
@Composable
internal fun TodoActionBar(primary: TodoChoice?, secondary: List<TodoChoice>, tertiary: TodoChoice?, soft: TodoChoice? = null) {
    val colors = ShiyePalette
    Column(
        Modifier.fillMaxWidth().background(colors.paper).navigationBarsPadding()
            .padding(start = 20.dp, end = 20.dp, top = 10.dp, bottom = 10.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        primary?.let { choice ->
            val source = remember { MutableInteractionSource() }
            Button(choice.action, Modifier.fillMaxWidth().heightIn(min = 50.dp).pressFeedback(source, choice.enabled),
                enabled = choice.enabled, interactionSource = source) { Text(choice.label, fontSize = 15.sp) }
        }
        soft?.let { choice ->
            FilledTonalButton(choice.action, Modifier.fillMaxWidth().heightIn(min = 50.dp)) { Text(choice.label, fontSize = 15.sp) }
        }
        if (secondary.isNotEmpty()) Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            secondary.forEachIndexed { index, choice ->
                val modifier = Modifier.weight(1f).heightIn(min = 48.dp)
                if (index == 0 && secondary.size > 1) FilledTonalButton(choice.action, modifier) { Text(choice.label) }
                else OutlinedButton(choice.action, modifier, border = BorderStroke(1.dp, colors.rule)) { Text(choice.label) }
            }
        }
        tertiary?.let { TextButton(it.action, Modifier.heightIn(min = 48.dp)) { Text(it.label, color = colors.quiet) } }
    }
}

@Composable
internal fun ReminderConflictCard(local: String, server: String, message: String, serverChoice: () -> Unit,
                                  localLabel: String, localChoice: () -> Unit) {
    val colors = ShiyePalette
    TodoSurface(warm = true, hills = false) {
        StatusLabel("两台设备改得不一样", colors.rust, dot = colors.orange)
        for ((label, value) in listOf("本机离线修改" to local, "服务器当前" to server)) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(label, fontSize = 13.sp, color = colors.quiet)
                Text(value, Modifier.weight(1f), fontSize = 13.sp, color = colors.ink, fontWeight = FontWeight.SemiBold,
                    textAlign = androidx.compose.ui.text.style.TextAlign.End)
            }
        }
        if (message.isNotBlank()) Text(message, fontSize = 13.sp, color = colors.quiet)
        Text("闹钟已按服务器状态更新。", fontSize = 12.sp, color = colors.quiet)
        val server: @Composable (Modifier) -> Unit = { modifier ->
            Button(serverChoice, modifier.heightIn(min = 48.dp)) { Text("采用服务器版本") }
        }
        val mine: @Composable (Modifier) -> Unit = { modifier ->
            OutlinedButton(localChoice, modifier.heightIn(min = 48.dp), border = BorderStroke(1.dp, colors.warmRule)) {
                Text(localLabel)
            }
        }
        // 「重新打开并采用本机修改」并排放不下，改为上下排。
        if (localLabel.length > 8) Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            server(Modifier.fillMaxWidth())
            mine(Modifier.fillMaxWidth())
        } else Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            server(Modifier.weight(1f))
            mine(Modifier.weight(1f))
        }
    }
}

private fun todoMeta(group: TodoGroup, record: JSONObject, now: Instant): String {
    val zone = recordZone(record)
    val at = instantOf(record.str("remind_at"))
    val proposed = instantOf(record.str("proposed_at"))
    return when (group) {
        TodoGroup.Overdue, TodoGroup.Tomorrow -> dueOf(record, now).text
        TodoGroup.Today -> at?.let { "${TodoTime.format(it, zone, "HH:mm")} · ${TodoTime.relative(it, now, zone)}" }.orEmpty()
        TodoGroup.Later -> at?.let { TodoTime.headline(it, now, zone) }.orEmpty()
        TodoGroup.Proposed -> record.str("proposed_note").ifBlank {
            proposed?.let { "建议 ${TodoTime.short(it, now, zone)}，还没有确认" } ?: "时间待确认"
        }
        TodoGroup.Undated -> "点开可补时间"
        TodoGroup.Done -> "已完成"
        TodoGroup.Cancelled -> "已取消"
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TodoRow(group: TodoGroup, record: JSONObject, sync: RecordSync, now: Instant,
                    complete: () -> Unit, confirm: () -> Unit, retime: () -> Unit,
                    more: (() -> Unit)?, open: () -> Unit) {
    val colors = ShiyePalette
    val warm = group == TodoGroup.Overdue
    val closed = group == TodoGroup.Done || group == TodoGroup.Cancelled
    val proposed = group == TodoGroup.Proposed
    val shape = RoundedCornerShape(14.dp)
    Row(
        Modifier.fillMaxWidth().clip(shape).background(if (warm) colors.warm else colors.composerSurface)
            .border(1.dp, if (warm) colors.warmRule else colors.rule, shape)
            .combinedClickable(role = Role.Button, onClick = open,
                onLongClickLabel = "显示记录操作", onLongClick = more)
            .padding(end = 14.dp, top = 4.dp, bottom = 4.dp),
        verticalAlignment = if (proposed) Alignment.Top else Alignment.CenterVertically
    ) {
        val ring = if (warm || proposed) colors.orange else colors.quiet
        Box(
            Modifier.size(48.dp).clip(CircleShape)
                .then(if (closed) Modifier else Modifier.clickable(role = Role.Checkbox, onClick = complete)
                    .semantics { contentDescription = "标为完成：" + record.str("title") }),
            contentAlignment = Alignment.Center
        ) {
            if (group == TodoGroup.Done) {
                Icon(painterResource(R.drawable.shiye_task_done), "已完成", Modifier.size(24.dp), tint = colors.quiet)
                Icon(painterResource(R.drawable.shiye_task_check), null, Modifier.size(24.dp), tint = colors.paper)
            } else Box(Modifier.size(22.dp).border(1.6.dp, ring, CircleShape))
        }
        Column(Modifier.weight(1f).padding(vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(record.str("title"), fontSize = 15.sp, fontWeight = FontWeight.Medium, maxLines = 2,
                overflow = TextOverflow.Ellipsis, color = if (closed) colors.quiet else colors.ink)
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(todoMeta(group, record, now), Modifier.weight(1f, fill = false), fontSize = 12.sp, lineHeight = 17.sp,
                    color = when (group) {
                        TodoGroup.Overdue -> colors.orangeText
                        TodoGroup.Proposed -> colors.orangeText
                        else -> colors.quiet
                    })
                BookmarkMark(record)
                SyncNotice(sync)
            }
            if (proposed) {
                // 建议时间还没过去时，列表里就能直接拍板。
                val suggested = instantOf(record.str("proposed_at"))?.takeIf { it.isAfter(now) }
                FlowRow(Modifier.padding(top = 6.dp), horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (suggested != null) Button(confirm, Modifier.heightIn(min = 40.dp)) {
                        Text("就按 ${TodoTime.short(suggested, now, recordZone(record))}", fontSize = 13.sp)
                    }
                    OutlinedButton(retime, Modifier.heightIn(min = 40.dp), border = BorderStroke(1.dp, colors.rule)) {
                        Text(if (suggested != null) "换个时间" else "补时间", fontSize = 13.sp)
                    }
                }
            }
        }
    }
}

/** 「待办」标签下的分组列表。 */
internal fun LazyListScope.todoList(
    sections: List<Pair<TodoGroup, List<JSONObject>>>,
    now: Instant,
    expanded: Set<String>,
    toggle: (TodoGroup) -> Unit,
    sync: (JSONObject) -> RecordSync,
    complete: (JSONObject) -> Unit,
    onRowAction: (JSONObject, RecordRowAction) -> Unit,
    confirm: (JSONObject) -> Unit,
    retime: (JSONObject) -> Unit,
    open: (JSONObject) -> Unit
) {
    for ((group, rows) in sections) {
        val shown = !group.collapsed || group.name in expanded
        item(key = "group-${group.name}") {
            val colors = ShiyePalette
            val color = when (group) {
                TodoGroup.Overdue, TodoGroup.Proposed -> colors.orangeText
                TodoGroup.Today, TodoGroup.Tomorrow, TodoGroup.Later -> colors.pine
                else -> colors.quiet
            }
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 20.dp)
                    .then(if (group.collapsed) Modifier.clickable(role = Role.Button) { toggle(group) }.heightIn(min = 48.dp)
                    else Modifier.padding(top = 14.dp, bottom = 8.dp))
                    .padding(horizontal = 4.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                if (group.collapsed) {
                    Text("${group.label} ${rows.size}", Modifier.weight(1f), fontSize = 13.sp, color = color, fontWeight = FontWeight.Medium)
                    Icon(if (shown) Icons.Outlined.KeyboardArrowDown else Icons.AutoMirrored.Outlined.KeyboardArrowRight,
                        if (shown) "收起" else "展开", Modifier.size(18.dp), tint = color)
                } else {
                    Box(Modifier.size(6.dp).clip(CircleShape).background(color))
                    Spacer(Modifier.width(7.dp))
                    Text(group.label, fontSize = 13.sp, color = color, fontWeight = FontWeight.SemiBold)
                }
            }
        }
        if (shown) items(rows, key = { it.str("id") }) { record ->
            Box(Modifier.padding(horizontal = 20.dp, vertical = 4.dp)) {
                RecordRowMenu(record, { onRowAction(record, it) }) { more ->
                    TodoRow(group, record, sync(record), now, { complete(record) }, { confirm(record) },
                        { retime(record) }, more) { open(record) }
                }
            }
        }
    }
}
