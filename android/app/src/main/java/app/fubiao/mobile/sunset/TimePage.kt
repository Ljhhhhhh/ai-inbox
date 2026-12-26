package app.fubiao.mobile.sunset

import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.ClipOp
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.dp
import androidx.compose.ui.layout.layout
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import app.fubiao.mobile.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.temporal.ChronoUnit
import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.sin

/** 选时弧线的正向绘制与逆向命中几何（画板 43I：标准屏 rx=158, ry=226, 基线 y=620）。 */
internal data class TimeArcGeometry(
    val cx: Float,
    val baseY: Float,
    val rx: Float,
    val ry: Float,
) {
    /** 给定时间比例 [fraction] (0..1) 计算日心位置。 */
    fun sunCenter(fraction: Float): Offset {
        val f = fraction.coerceIn(0f, 1f)
        val angle = PI * (1.0 - f)
        return Offset(
            x = (cx + rx * cos(angle)).toFloat(),
            y = (baseY - ry * sin(angle)).toFloat(),
        )
    }

    /** 与 [sunCenter] 互为逆变换：由触点反算时间比例 (0..1)。 */
    fun fractionFor(point: Offset): Float {
        if (rx <= 0f || ry <= 0f) return 0f
        val dx = (point.x - cx) / rx
        val dy = (baseY - point.y) / ry
        // 拖出左右端点外侧且接近地平线时直接吸到最早/最晚，保证能轻松拖到 23:45。
        if (dx >= 1f && dy <= 0.2f) return 1f
        if (dx <= -1f && dy <= 0.2f) return 0f
        val angle = atan2(dy.toDouble(), dx.toDouble())
        // 拖到地平线以下按最近的一头算。
        val clean = if (angle < 0.0) (if (dx < 0f) PI else 0.0) else angle
        return (1.0 - clean / PI).toFloat().coerceIn(0f, 1f)
    }
}

/** 选时弧线在海景坐标系（412×390）中的锚点：左端留出日轮边距，右端收在灯塔与小屋（x=303）左侧且高于远岬（y≈256），让 23:45 月亮完整可见。 */
internal const val TimeArcLeftDesignX = 48f
internal const val TimeArcRightDesignX = 272f
internal const val TimeArcBaseDesignY = 224f
internal const val TimeArcCelestialScale = 0.84f

internal fun timeArcForScene(widthPx: Float, seaHeightPx: Float, topClearancePx: Float): TimeArcGeometry {
    val scale = (widthPx / SeaPaths.Width).coerceAtLeast(0.01f)
    val originY = seaHeightPx - SeaPaths.Height * scale
    val leftX = TimeArcLeftDesignX * scale
    val rightX = TimeArcRightDesignX * scale
    val rx = ((rightX - leftX) * 0.5f).coerceAtLeast(1f)
    val cx = (leftX + rightX) * 0.5f
    val baseY = (originY + TimeArcBaseDesignY * scale).coerceAtLeast(topClearancePx + 24f * scale)
    val maxRy = (baseY - topClearancePx).coerceAtLeast(24f * scale)
    val ry = min(rx * 1.12f, maxRy)
    return TimeArcGeometry(cx = cx, baseY = baseY, rx = rx, ry = ry)
}

/** 选时页进入深色天空（需浅色标题与状态栏）的判定：18:15 暮色至次日 05:30 拂晓前。 */
internal fun isTimeNightSky(hourFloat: Float): Boolean = isDarkSkyColor(timeSkyLook(hourFloat).stops.first().second)

/** 选时页大气夜色强度（控制星点、海面夜幕与灯塔灯光）。 */
internal fun timeNightMix(hour: Float): Float = timeSkyLook(hour).nightAtmosphere

/** 待办改时间的整页（画板 43I）。 */
@Composable
internal fun TimePage(app: AppState, record: JSONObject) {
    val id = record.str("id")
    val zone = recordZone(record)
    val phoneZone = ZoneId.systemDefault()
    val existing = record.str("remind_at").ifBlank { record.str("proposed_at") }
    TimeChooserContent(
        app = app,
        title = record.str("title"),
        zone = zone,
        existing = existing,
        close = app::back,
        ) { value ->
        val change = if (record.active()) TaskChange.Reschedule else TaskChange.Confirm
        val committed = app.changeTask(id, change, value, zone.id)
        committed.fold(
            onSuccess = { token ->
                val (freshRecord, freshPending, freshEnv) = withContext(Dispatchers.IO) {
                    val r = app.store.record(id)
                    val p = app.store.pending().filter { it.target == id }
                    val e = readReminderEnvBlocking(app.store, id, value)
                    Triple(r, p, e)
                }
                val fact = freshRecord?.let {
                    reminderFact(
                        record = it,
                        paired = app.data.paired,
                        isPrimaryReminder = freshEnv.isPrimaryReminder,
                        canNotify = Reminders.canNotify(app.context),
                        canExactAlarm = Reminders.canExact(app.context),
                        alarmRegistration = freshEnv.alarmRegistration,
                        pending = freshPending,
                        online = app.online,
                        now = Instant.now(),
                        phoneZone = phoneZone,
                        currentPlan = value,
                        locallyDelivered = freshEnv.locallyDelivered,
                    )
                }
                val receiptLine = fact?.receiptLine
                    ?: "定好了，${TodoTime.headline(instantOf(value) ?: Instant.now(), Instant.now(), zone)}"
                val offerPrimer = fact?.needsNotificationPermission == true &&
                    withContext(Dispatchers.IO) { needsNotifyPrimer(app.context, app.store) }
                ConfirmCommitted(
                    receiptText = receiptLine,
                    onUndo = {
                        app.scope.launch {
                            app.undoTask(id, token)
                                .onSuccess { app.say("已撤销", act = null) }
                                .onFailure { err ->
                                    app.warn(err.message.orEmpty().ifBlank { "没能撤销。" })
                                }
                        }
                    },
                    afterBack = {
                        if (offerPrimer) app.primer = value
                    },
                )
            },
            onFailure = { err ->
                app.warn(err.message ?: "没能改时间，请再试一次。")
                null
            },
        )
    }
}

/** 从写字页打开的同一张选择页（保持调用签名不变）。 */
@Composable
internal fun TimeDialog(app: AppState, title: String, zone: ZoneId, existing: String, close: () -> Unit, set: (String) -> Unit) =
    Dialog(close, DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        TimeChooser(app, title, zone, existing, close, set)
    }

/** 拖着日沿天空走（保持调用签名不变）。 */
@Composable
internal fun TimeChooser(app: AppState, title: String, zone: ZoneId, existing: String, close: () -> Unit, set: (String) -> Unit) {
    TimeChooserContent(
        app = app,
        title = title,
        zone = zone,
        existing = existing,
        close = close,
        inDialog = true,
    ) { value ->
        set(value)
        null
    }
}

private data class ConfirmCommitted(
    val receiptText: String,
    val onUndo: () -> Unit,
    val afterBack: () -> Unit = {},
)

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TimeChooserContent(
    app: AppState,
    title: String,
    zone: ZoneId,
    existing: String,
    close: () -> Unit,
    inDialog: Boolean = false,
    onCommit: suspend (String) -> ConfirmCommitted?,
) {
    val scope = rememberCoroutineScope()
    val now = rememberNow().atZone(zone)
    var epoch by rememberSaveable { mutableLongStateOf(TimePick.initial(instantOf(existing), ZonedDateTime.now(zone)).toEpochSecond()) }
    val picked = Instant.ofEpochSecond(epoch).atZone(zone)
    var calendar by rememberSaveable { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    val c = tones
    val hour = picked.hour + picked.minute / 60f
    val skyTarget = timeSkyLook(hour)
    val skyAnim = tween<Color>(280, easing = LinearEasing)
    val stop0 = animateColorAsState(skyTarget.stops[0].second, skyAnim, label = "sky-0")
    val stop1 = animateColorAsState(skyTarget.stops[1].second, skyAnim, label = "sky-1")
    val stop2 = animateColorAsState(skyTarget.stops[2].second, skyAnim, label = "sky-2")
    val stop3 = animateColorAsState(skyTarget.stops[3].second, skyAnim, label = "sky-3")
    val night = animateFloatAsState(skyTarget.nightAtmosphere, tween(280, easing = LinearEasing), label = "time-sky")
    // 负值只画日头，正值只画月亮；跨过 0 时先隐去日头再显出月亮，任一帧都不出现双圈。
    val celestialPhase = animateFloatAsState(
        if (skyTarget.isMoon) skyTarget.celestialAlpha else -skyTarget.celestialAlpha,
        tween(260, easing = LinearEasing), label = "time-orb",
    )
    val sunTop = animateColorAsState(skyTarget.sunTop, skyAnim, label = "sun-top")
    val sunBottom = animateColorAsState(skyTarget.sunBottom, skyAnim, label = "sun-bottom")
    val stopPositions = remember(skyTarget) { skyTarget.stops.map { it.first } }
    val darkSky by remember { derivedStateOf { isDarkSkyColor(stop0.value) } }
    TideBars(darkSky, c.dark)
    BackHandler(enabled = saving || inDialog) { if (!saving && !calendar) close() }

    fun choose(value: ZonedDateTime) { if (!saving) epoch = value.toEpochSecond() }
    fun confirmSelection() {
        if (saving || !picked.toInstant().isAfter(Instant.now())) return
        saving = true
        scope.launch {
            val committed = onCommit(picked.toInstant().toString())
            if (committed == null) {
                saving = false
                return@launch
            }
            app.say(committed.receiptText, act = committed.onUndo)
            close()
            committed.afterBack()
        }
    }

    val phoneZone = ZoneId.systemDefault()
    val zoneDiffers = zone.rules.getOffset(picked.toInstant()) != phoneZone.rules.getOffset(picked.toInstant())
    val relativeText = buildString {
        append(TodoTime.relative(picked.toInstant(), now.toInstant(), zone))
        if (zoneDiffers) {
            append("，按${shortZoneName(zone)}（本机 ")
            append(TodoTime.headline(picked.toInstant(), now.toInstant(), phoneZone))
            append("）")
        }
    }
    val days = (0L..2L).map { now.toLocalDate().plusDays(it) }
    val density = LocalDensity.current
    val paper = remember { Animatable(0f) }
    LaunchedEffect(Unit) {
        if (motionOff()) paper.snapTo(1f) else paper.animateTo(1f, tween(320, easing = EaseOut))
    }
    BoxWithConstraints(Modifier.fillMaxSize().background(c.paper)) {
        val paperLimit = maxHeight * if (density.fontScale > 1.3f) .57f else .50f
        Column(Modifier.fillMaxSize()) {
            TimeArcStage(
                picked, now, ::choose,
                night = { night.value },
                skyStops = {
                    listOf(
                        stopPositions[0] to stop0.value,
                        stopPositions[1] to stop1.value,
                        stopPositions[2] to stop2.value,
                        stopPositions[3] to stop3.value,
                    )
                },
                celestial = {
                    val phase = celestialPhase.value
                    if (phase >= 0f) {
                        SeaCelestial(isMoon = true, alpha = phase, topColor = MoonDiscColor, bottomColor = MoonDiscColor)
                    } else {
                        SeaCelestial(isMoon = false, alpha = -phase, topColor = sunTop.value, bottomColor = sunBottom.value)
                    }
                },
                darkSky = darkSky, interactive = !saving,
                title = title, close = close, modifier = Modifier.weight(1f).fillMaxWidth(),
            )
            Column(Modifier.fillMaxWidth().graphicsLayer { translationY = (1f - paper.value) * 28.dp.toPx() }
                .offset(y = (-20).dp).clip(RoundedCornerShape(topStart = 26.dp, topEnd = 26.dp))
                .background(c.paper).navigationBarsPadding().heightIn(max = paperLimit)
                .verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(top = 14.dp),
                verticalArrangement = Arrangement.spacedBy(5.dp)) {
                TideLink(dayWord(picked.toLocalDate(), now.toLocalDate()), TideLinkFlush, arrow = true, enabled = !saving) { calendar = true }
                Num(TodoTime.format(picked.toInstant(), zone, "HH:mm"), 52f, Modifier.semantics {
                    heading()
                    liveRegion = LiveRegionMode.Polite
                }, lineHeight = 72f)
                Say(relativeText, 13.5f, color = c.sub, line = 20f / 13.5f)
                TideChips(days, picked.toLocalDate(), { dayWord(it, now.toLocalDate()) }, enabled = !saving) {
                    choose(TimePick.on(it, picked, now))
                }
                FlowRow(TideLinkFlush, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TideLink("早 5 分", enabled = !saving) { choose(TimePick.nudge(picked, -1, now)) }
                    TideLink("晚 5 分", enabled = !saving) { choose(TimePick.nudge(picked, 1, now)) }
                    TideLink("选日期", enabled = !saving) { calendar = true }
                }
                TidePrimary("就这个时间", Modifier.fillMaxWidth(), enabled = !saving && picked.isAfter(now), act = ::confirmSelection)
            }
        }
        PageToast(app, Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(14.dp))
    }

    if (calendar) TimeDateSheet(picked.toLocalDate(), now.toLocalDate(), darkSky, { calendar = false }) {
        choose(TimePick.on(it, picked, now))
        calendar = false
    }
}

@Composable
private fun TimeDateSheet(selected: LocalDate, today: LocalDate, darkSky: Boolean, close: () -> Unit, choose: (LocalDate) -> Unit) {
    var monthEpoch by rememberSaveable { mutableLongStateOf(selected.withDayOfMonth(1).toEpochDay()) }
    var selectionEpoch by rememberSaveable { mutableLongStateOf(selected.toEpochDay()) }
    val month = LocalDate.ofEpochDay(monthEpoch)
    val selection = LocalDate.ofEpochDay(selectionEpoch)
    val lastYear = maxOf(2100, selected.year)
    val previous = month.isAfter(today.withDayOfMonth(1))
    TideSheet("选日期", close) {
        TideBars(darkSky, tones.dark)
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
            TideLink("上个月", TideLinkFlush, enabled = previous) { monthEpoch = month.minusMonths(1).toEpochDay() }
            Say("${month.year} 年 ${month.monthValue} 月", 15f, Modifier.weight(1f), strong = true, align = TextAlign.Center)
            TideLink("下个月", Modifier.offset(x = 8.dp), enabled = month.year < lastYear || month.monthValue < 12) { monthEpoch = month.plusMonths(1).toEpochDay() }
        }
        // 纸边各有 20 dp 留白，日历向两侧各借 1 dp，七列在 347 dp 宽的屏上每格都有 44 dp。
        Column(Modifier.fillMaxWidth().layout { measurable, constraints ->
            val bleed = 2.dp.roundToPx()
            val width = maxOf(constraints.maxWidth + bleed, 308.dp.roundToPx())
            val placed = measurable.measure(constraints.copy(minWidth = width, maxWidth = width))
            layout(constraints.maxWidth, placed.height) { placed.place(-bleed / 2, 0) }
        }) {
            val offset = month.dayOfWeek.value - 1
            val weeks = (offset + month.lengthOfMonth() + 6) / 7
            Row(Modifier.fillMaxWidth()) {
                "一二三四五六日".forEach { Say("$it", 12.5f, Modifier.weight(1f), color = tones.sub, align = TextAlign.Center) }
            }
            repeat(weeks) { week ->
                Row(Modifier.fillMaxWidth()) {
                    repeat(7) { weekday ->
                        val day = week * 7 + weekday - offset + 1
                        if (day !in 1..month.lengthOfMonth()) Spacer(Modifier.weight(1f).height(48.dp))
                        else {
                            val date = month.withDayOfMonth(day)
                            val enabled = !date.isBefore(today)
                            val checked = date == selection
                            val c = tones
                            Box(Modifier.weight(1f).heightIn(min = 48.dp)
                                .clip(CircleShape).then(if (enabled) Modifier.tideClick(base = if (checked) c.mint else Color.Transparent) {
                                    selectionEpoch = date.toEpochDay()
                                } else Modifier).clearAndSetSemantics {
                                    contentDescription = "${date.year} 年 ${date.monthValue} 月 $day 日，星期${"一二三四五六日"[weekday]}"
                                    this.selected = checked
                                    role = Role.Button
                                    if (!enabled) disabled() else onClick { selectionEpoch = date.toEpochDay(); true }
                                }, contentAlignment = Alignment.Center) {
                                Num(day.toString(), 14f, color = if (!enabled) c.hint else if (checked) c.teal else c.ink)
                            }
                        }
                    }
                }
            }
        }
        TidePair("算了", "就这天", close, { choose(selection) }, enabled = !selection.isBefore(today))
    }
}

internal fun dayWord(day: LocalDate, today: LocalDate): String = when (val gap = ChronoUnit.DAYS.between(today, day)) {
    0L -> "今天"
    1L -> "明天"
    in 2L..6L -> "周" + "一二三四五六日"[day.dayOfWeek.value - 1]
    else -> if (gap > 0 && day.year == today.year) "${day.monthValue} 月 ${day.dayOfMonth} 日" else "${day.year} 年 ${day.monthValue} 月 ${day.dayOfMonth} 日"
}

@Composable
private fun TimeArcStage(
    picked: ZonedDateTime, now: ZonedDateTime, choose: (ZonedDateTime) -> Unit,
    night: () -> Float, skyStops: () -> List<Pair<Float, Color>>, celestial: () -> SeaCelestial,
    darkSky: Boolean, interactive: Boolean, title: String, close: () -> Unit, modifier: Modifier,
) {
    val current by rememberUpdatedState(picked)
    val clock by rememberUpdatedState(now)
    val change by rememberUpdatedState(choose)
    val canDrag by rememberUpdatedState(interactive)
    val fraction = TimePick.fraction(picked)
    val resting = animateFloatAsState(fraction, tween(160, easing = EaseOut), label = "time-position")
    var held by remember { mutableStateOf<Float?>(null) }
    val density = LocalDensity.current
    fun at(value: Float) = TimePick.ruler(value.coerceIn(0f, 1f), current.toLocalDate(), clock)

    BoxWithConstraints(modifier) {
        val width = with(density) { maxWidth.toPx() }
        val overlap = (SeaPaperOverlapDesign / SeaPaths.Width) * maxWidth.value
        val seaHeightDp = maxHeight + overlap.dp - 20.dp
        val seaHeightPx = with(density) { seaHeightDp.toPx() }
        val statusTop = WindowInsets.statusBars.getTop(density).toFloat()
        val titleReserve = with(density) { (if (density.fontScale > 1.3f) 84.dp else 56.dp).toPx() }
        val topClearance = statusTop + titleReserve + 30f * (width / SeaPaths.Width)
        val arc = timeArcForScene(width, seaHeightPx, topClearance)
        val geometry by rememberUpdatedState(arc)
        val sky = if (darkSky) Night else Day
        val arcColor by rememberUpdatedState(sky.onSky.copy(alpha = .47f))
        val rim = remember { Path() }
        val showTerns by remember { derivedStateOf { !celestial().isMoon } }
        val sea = SeaLook(
            night = night,
            sunCenterPx = { geometry.sunCenter(held ?: resting.value) },
            skyStops = skyStops,
            celestialScale = { TimeArcCelestialScale },
            celestial = celestial,
            showTerns = showTerns,
            skyArc = { _, scale ->
                val g = geometry
                val orb = celestial()
                val radius = (if (orb.isMoon) 28f else 41f) * TimeArcCelestialScale * scale
                rim.reset()
                rim.addOval(Rect(g.sunCenter(held ?: resting.value), radius + 1.dp.toPx()))
                clipPath(rim, ClipOp.Difference) {
                    drawArc(
                        arcColor, 180f, 180f, false,
                        Offset(g.cx - g.rx, g.baseY - g.ry), Size(g.rx * 2f, g.ry * 2f),
                        style = Stroke(width = 1.5.dp.toPx(), cap = StrokeCap.Round),
                    )
                }
            },
        )
        SeaScene(Modifier.fillMaxWidth().wrapContentHeight(Alignment.Top, unbounded = true).height(seaHeightDp), sea)
        Box(Modifier.fillMaxSize().semantics {
            contentDescription = "提醒时间，左右拖动日来调"
            stateDescription = TodoTime.format(picked.toInstant(), picked.zone, "HH:mm")
            progressBarRangeInfo = ProgressBarRangeInfo(fraction, 0f..1f, 71)
            setProgress { if (canDrag) { change(at(it)); true } else false }
        }.pointerInput(Unit) {
            awaitEachGesture {
                val down = awaitFirstDown()
                if (!canDrag) return@awaitEachGesture
                down.consume()
                fun follow(position: Offset) {
                    val finger = geometry.fractionFor(position)
                    held = finger
                    change(at(finger))
                }
                try {
                    follow(down.position)
                    while (true) {
                        val next = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: break
                        if (!next.pressed) break
                        next.consume()
                        follow(next.position)
                    }
                } finally { held = null }
            }
        })
        Row(Modifier.statusBarsPadding().fillMaxWidth().padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically) {
            IconAct(Icons.AutoMirrored.Outlined.ArrowBack, "返回", tint = sky.onSky) { if (interactive) close() }
            Words(title.lineSequence().firstOrNull().orEmpty().ifBlank { "这件事" }, 17f, Modifier.weight(1f),
                color = sky.onSky, medium = true, line = 25f / 17f, lines = 2)
        }
    }
}
