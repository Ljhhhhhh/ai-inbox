package app.shiye.mobile.sunset

import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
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
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import app.shiye.mobile.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.ZonedDateTime
import java.time.temporal.ChronoUnit
import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.sin

private val DayHorizonInk = Color(0xFF3F544A)
private val DuskStops = listOf(
    0f to Color(0xFFF4F3EC),
    0.42f to Color(0xFFF7EADB),
    0.70f to Color(0xFFF8D3B4),
    0.86f to Color(0xFFF3BD98),
    1f to Color(0xFFF3BD98),
)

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
        val angle = atan2(dy.toDouble(), dx.toDouble())
        // 拖到地平线以下按最近的一头算。
        val clean = if (angle < 0.0) (if (dx < 0f) PI else 0.0) else angle
        return (1.0 - clean / PI).toFloat().coerceIn(0f, 1f)
    }
}

/** 判断圆（日/月轮）是否压到标签矩形，用于 R15 按真实位置避让。 */
internal fun circleOverlapsRect(
    center: Offset,
    radius: Float,
    left: Float,
    top: Float,
    right: Float,
    bottom: Float,
): Boolean {
    val closestX = center.x.coerceIn(left, right)
    val closestY = center.y.coerceIn(top, bottom)
    val dx = center.x - closestX
    val dy = center.y - closestY
    return dx * dx + dy * dy <= radius * radius
}

/** 选时页进入夜色的判定：18:45 起过渡到夜色，次日 05:30 回到白天。 */
internal fun isTimeNightSky(hourFloat: Float): Boolean = hourFloat >= 18.75f || hourFloat < 5.5f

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
        animateConfirm = true,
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
        animateConfirm = false,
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

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun TimeChooserContent(
    app: AppState,
    title: String,
    zone: ZoneId,
    existing: String,
    close: () -> Unit,
    animateConfirm: Boolean,
    onCommit: suspend (String) -> ConfirmCommitted?,
) {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val density = LocalDensity.current
    val phoneZone = ZoneId.systemDefault()
    val now = rememberNow().atZone(zone)
    var epoch by rememberSaveable { mutableLongStateOf(TimePick.initial(instantOf(existing), ZonedDateTime.now(zone)).toEpochSecond()) }
    val picked = Instant.ofEpochSecond(epoch).atZone(zone)
    var calendar by rememberSaveable { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }

    val hour = picked.hour + picked.minute / 60f
    val systemDark = tones.dark
    val darkSky = systemDark || isTimeNightSky(hour)
    val animationsOff = remember(context, darkSky) {
        runCatching {
            Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
        }.getOrDefault(false)
    }

    // 确认落日与近山微弹状态（画板 43I：+100~700 In 落日，+200 弹山，+600 回执）。
    val hillState = remember { SunState() }
    val sunDrop = remember { Animatable(0f) }
    val arcAlpha = remember { Animatable(0.55f) }
    val toolsAlpha = remember { Animatable(1f) }
    val textExitAlpha = remember { Animatable(1f) }

    // 18:45 起平滑过渡：文字/天空 300ms 线性，日月 500ms 线性。
    val nightMix by animateFloatAsState(
        targetValue = if (darkSky) 1f else 0f,
        animationSpec = tween(if (animationsOff) 0 else 300, easing = LinearEasing),
        label = "nightMix",
    )
    val moonMix by animateFloatAsState(
        targetValue = if (darkSky) 1f else 0f,
        animationSpec = tween(if (animationsOff) 0 else 500, easing = LinearEasing),
        label = "moonMix",
    )
    // 18:45 过线时保持 duskMix=1，只由 nightMix 做纯 300ms 线性过渡，避免两者叠加扭曲亮度曲线。
    val dusk = animateFloatAsState(
        targetValue = ((hour - 16f) / 2f).coerceIn(0f, 1f),
        animationSpec = tween(if (animationsOff) 0 else 200, easing = LinearEasing),
        label = "duskMix",
    )

    // R15：状态栏图标严格跟随当前真实天空深浅。
    SunsetTimeBars(app, darkSky)
    if (animateConfirm) BackHandler(enabled = saving) {} else BackHandler { if (!saving) close() }

    val ink = lerp(Day.ink, Night.ink, nightMix)
    val quiet = lerp(Day.quiet, Night.quiet, nightMix)
    val rust = lerp(Day.rust, Night.rust, nightMix)
    val tabStroke = lerp(Day.sun, Night.editCursor, nightMix)
    val horizonInk = lerp(DayHorizonInk, Night.quiet, nightMix)
    val arcColor = lerp(Day.mid, Night.mid, nightMix)
    val activeTones = if (darkSky) Night else Day

    // 傍晚拖日时天色一直在变，放到绘制阶段取色。
    val sky: DrawScope.() -> Unit = {
        val duskMix = dusk.value
        drawRect(Brush.verticalGradient(
        0f to lerp(lerp(Day.skyTop, DuskStops[0].second, duskMix), Night.skyTop, nightMix),
        0.42f to lerp(lerp(lerp(Day.skyTop, Day.skyLow, 0.42f), DuskStops[1].second, duskMix), lerp(Night.skyTop, Night.skyLow, 0.52f), nightMix),
        0.70f to lerp(lerp(lerp(Day.skyTop, Day.skyLow, 0.70f), DuskStops[2].second, duskMix), lerp(Night.skyTop, Night.skyLow, 0.88f), nightMix),
        0.86f to lerp(lerp(Day.skyLow, DuskStops[3].second, duskMix), Night.skyLow, nightMix),
        1f to lerp(lerp(Day.skyLow, DuskStops[4].second, duskMix), Night.skyLow, nightMix),
        ))
    }

    fun choose(value: ZonedDateTime) {
        if (!saving) epoch = value.toEpochSecond()
    }

    fun confirmSelection() {
        if (saving || !picked.isAfter(now)) return
        saving = true
        scope.launch {
            val committed = onCommit(picked.toInstant().toString())
            if (committed == null) {
                saving = false
                return@launch
            }
            if (!animateConfirm || motionOff() || animationsOff) {
                app.say(committed.receiptText, act = committed.onUndo)
                close()
                committed.afterBack()
                return@launch
            }
            coroutineScope {
                launch {
                    delay(50)
                    toolsAlpha.animateTo(0f, tween(140, easing = LinearEasing))
                }
                launch {
                    arcAlpha.animateTo(0f, tween(200, easing = LinearEasing))
                }
                launch {
                    delay(100)
                    sunDrop.animateTo(330f, tween(600, easing = EaseIn))
                }
                launch {
                    delay(200)
                    textExitAlpha.animateTo(0f, tween(200, easing = LinearEasing))
                }
                launch {
                    // 与画板 43I 一致：日落至山脊后 +600~760ms 微微隆起 9dp，再平滑回落并在 +900ms 淡回原页。
                    delay(600)
                    hillState.swell.animateTo(1f, tween(160, easing = EaseOut))
                    hillState.swell.animateTo(0f, tween(140, easing = EaseIO))
                }
                launch {
                    delay(600)
                    app.say(committed.receiptText, act = committed.onUndo)
                }
            }
            close()
            committed.afterBack()
        }
    }

    val zoneDiffers = zone.rules.getOffset(picked.toInstant()) != phoneZone.rules.getOffset(picked.toInstant())
    val relativeText = buildString {
        append(dayWord(picked.toLocalDate(), now.toLocalDate()))
        append("，")
        append(TodoTime.relative(picked.toInstant(), now.toInstant(), zone))
        if (zoneDiffers) {
            append("，")
            append(shortZoneName(zone))
            append("（本机 ")
            append(TodoTime.headline(picked.toInstant(), now.toInstant(), phoneZone))
            append("）")
        }
    }

    val largeScale = density.fontScale > 1.15f

    CompositionLocalProvider(LocalTones provides activeTones) {
        HillPage(
            app = app,
            sun = null,
            actions = emptyList(),
            paint = sky,
            state = hillState,
            tools = {
                val toolDrop = if (largeScale) 0.dp else 4.dp
                Act(
                    label = "定在这个时间",
                    modifier = Modifier.padding(start = 6.dp).offset(y = toolDrop).graphicsLayer { alpha = toolsAlpha.value },
                    enabled = picked.isAfter(now) && !saving,
                    onNear = true,
                    width = 124.dp,
                    height = 44.dp,
                    radius = 22.dp,
                    act = ::confirmSelection,
                )
                HillWord(
                    text = "早 5 分",
                    modifier = Modifier.padding(start = if (largeScale) 8.dp else 16.dp).offset(y = toolDrop)
                        .graphicsLayer { alpha = toolsAlpha.value },
                ) { choose(TimePick.nudge(picked, -1, now)) }
                HillWord(
                    text = "晚 5 分",
                    modifier = Modifier.padding(start = if (largeScale) 4.dp else 13.dp).offset(y = toolDrop)
                        .graphicsLayer { alpha = toolsAlpha.value },
                ) { choose(TimePick.nudge(picked, 1, now)) }
            },
        ) {
                BoxWithConstraints(Modifier.fillMaxSize()) {
                    val viewportHeight = maxHeight
                    val minArcSectionHeight = 200.dp
                    val compactScroll = largeScale || viewportHeight < 520.dp
                    Column(
                        Modifier.fillMaxSize()
                            .then(if (compactScroll) Modifier.verticalScroll(rememberScrollState()) else Modifier),
                    ) {
                        Column(
                            Modifier.padding(horizontal = Margin)
                                .graphicsLayer { alpha = textExitAlpha.value },
                        ) {
                            BackArrow(Modifier.offset(x = -BackInset), tint = ink)
                            Kai(
                                text = title.lineSequence().firstOrNull().orEmpty().ifBlank { "这件事" },
                                size = 22f,
                                color = ink,
                                lines = 1,
                                line = 32f / 22f,
                            )
                            Text(
                                text = TodoTime.format(picked.toInstant(), zone, "HH:mm"),
                                modifier = Modifier.padding(top = 11.dp).offset(x = (-3).dp).semantics {
                                    heading()
                                    liveRegion = LiveRegionMode.Polite
                                },
                                style = sayStyle(72f, ink, strong = true, line = 88f / 72f)
                                    .copy(fontFeatureSettings = "tnum", fontWeight = FontWeight.Medium),
                                maxLines = 1,
                            )
                            Say(
                                text = relativeText,
                                size = 16f,
                                modifier = Modifier.padding(top = 8.dp),
                                color = quiet,
                                line = 24f / 16f,
                            )
                        }
                        Row(
                            modifier = Modifier.fillMaxWidth()
                                .horizontalScroll(rememberScrollState())
                                .padding(start = Margin - 8.dp, end = 12.dp, top = 22.dp)
                                .graphicsLayer { alpha = textExitAlpha.value },
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            val today = now.toLocalDate()
                            val days = (0L..2L).map { today.plusDays(it) }
                            days.forEach { day ->
                                BrushTab(
                                    label = dayWord(day, today),
                                    selected = picked.toLocalDate() == day,
                                    color = quiet,
                                    selectedColor = rust,
                                    stroke = tabStroke,
                                    size = 16f,
                                ) { choose(TimePick.on(day, picked, now)) }
                            }
                            BrushTab(
                                label = if (picked.toLocalDate() in days) "选日期" else dayWord(picked.toLocalDate(), today),
                                selected = picked.toLocalDate() !in days,
                                color = quiet,
                                selectedColor = rust,
                                stroke = tabStroke,
                                size = 16f,
                            ) { if (!saving) calendar = true }
                        }

                        val arcModifier = if (compactScroll) {
                            Modifier.fillMaxWidth().height(maxOf(minArcSectionHeight, viewportHeight - 356.dp))
                        } else {
                            Modifier.weight(1f).fillMaxWidth()
                        }
                        TimeArcStage(
                            picked = picked,
                            now = now,
                            choose = ::choose,
                            arcColor = arcColor,
                            arcAlpha = { arcAlpha.value },
                            moonMix = moonMix,
                            sunDropDp = { sunDrop.value },
                            horizonInk = horizonInk,
                            labelsAlpha = { textExitAlpha.value },
                            interactive = !saving,
                            modifier = arcModifier,
                        )
                    }
                }
        }
        if (calendar) {
            val state = rememberDatePickerState(
                picked.toLocalDate().atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli(),
                selectableDates = object : SelectableDates {
                    override fun isSelectableDate(utcTimeMillis: Long) =
                        !Instant.ofEpochMilli(utcTimeMillis).atZone(ZoneOffset.UTC).toLocalDate().isBefore(now.toLocalDate())
                },
            )
            DatePickerDialog(
                onDismissRequest = { calendar = false },
                confirmButton = {
                    TextButton({
                        calendar = false
                        state.selectedDateMillis?.let {
                            choose(TimePick.on(Instant.ofEpochMilli(it).atZone(ZoneOffset.UTC).toLocalDate(), picked, now))
                        }
                    }) { Say("就这天", 14f, color = LocalContentColor.current, strong = true) }
                },
                dismissButton = { TextButton({ calendar = false }) { Say("算了", 14f, color = LocalContentColor.current, strong = true) } },
            ) { DatePicker(state, showModeToggle = false) }
        }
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
    picked: ZonedDateTime,
    now: ZonedDateTime,
    choose: (ZonedDateTime) -> Unit,
    arcColor: Color,
    arcAlpha: () -> Float,
    moonMix: Float,
    sunDropDp: () -> Float,
    horizonInk: Color,
    labelsAlpha: () -> Float,
    interactive: Boolean,
    modifier: Modifier,
) {
    val current by rememberUpdatedState(picked)
    val clock by rememberUpdatedState(now)
    val change by rememberUpdatedState(choose)
    val canDrag by rememberUpdatedState(interactive)
    val density = LocalDensity.current

    fun at(fraction: Float) = TimePick.ruler(fraction.coerceIn(0f, 1f), current.toLocalDate(), clock)

    var held by remember { mutableStateOf<Float?>(null) }

    BoxWithConstraints(modifier) {
        val widthPx = with(density) { maxWidth.toPx() }
        val heightPx = with(density) { maxHeight.toPx() }
        val sidePadPx = with(density) { 48.dp.toPx() }
        val rx = ((widthPx - sidePadPx * 2f) / 2f).coerceAtLeast(with(density) { 60.dp.toPx() })
        val desiredRy = min(rx * (226f / 158f), with(density) { 226.dp.toPx() })
        val topPadPx = with(density) { 62.dp.toPx() }
        val labelGapPx = with(density) { 16.dp.toPx() }
        val labelReservePx = with(density) { (44f * density.fontScale).dp.toPx() }
        val maxBaseY = (heightPx - labelReservePx).coerceAtLeast(topPadPx + with(density) { 44.dp.toPx() })
        val baseY = min(topPadPx + desiredRy, maxBaseY)
        val ry = (baseY - topPadPx).coerceAtLeast(with(density) { 44.dp.toPx() })
        val geometry = TimeArcGeometry(cx = widthPx / 2f, baseY = baseY, rx = rx, ry = ry)
        val latestGeometry by rememberUpdatedState(geometry)

        val fraction = TimePick.fraction(picked)
        val restingAt = remember { Animatable(fraction) }
        // 手指按着时日贴着手指走，时间仍按刻度取整；松手再轻轻落到刻度上。
        val mark by rememberUpdatedState(fraction)
        LaunchedEffect(Unit) {
            snapshotFlow { held to mark }.collectLatest { (finger, at) ->
                if (finger != null) restingAt.snapTo(finger)
                else if (restingAt.value != at) {
                    if (motionOff()) restingAt.snapTo(at)
                    else restingAt.animateTo(at, tween(160, easing = EaseOut))
                }
            }
        }
        val sunCenterPx: () -> Offset = {
            val at = latestGeometry.sunCenter(held ?: restingAt.value)
            Offset(at.x, at.y + with(density) { sunDropDp().dp.toPx() })
        }
        val sunRadiusPx = with(density) { SunRadius.dp.toPx() }
        val avoidRadiusPx = sunRadiusPx + with(density) { 8.dp.toPx() }
        val labelTopDp = with(density) { (baseY + labelGapPx).toDp() }
        val labelTopPx = baseY + labelGapPx

        var labelBoxes by remember { mutableStateOf(mapOf<String, Pair<Float, Float>>()) }
        var rowHeightPx by remember { mutableFloatStateOf(with(density) { 22.dp.toPx() }) }

        Canvas(
            Modifier.fillMaxSize()
                .semantics {
                    contentDescription = "提醒时间，左右拖动日来调"
                    stateDescription = TodoTime.format(picked.toInstant(), picked.zone, "HH:mm")
                    progressBarRangeInfo = ProgressBarRangeInfo(fraction, 0f..1f, 71)
                    setProgress { change(at(it)); true }
                }
                .pointerInput(Unit) {
                    awaitEachGesture {
                        val down = awaitFirstDown()
                        if (!canDrag) return@awaitEachGesture
                        down.consume()
                        fun follow(position: Offset) {
                            val finger = latestGeometry.fractionFor(position).coerceIn(0f, 1f)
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
                        } finally {
                            held = null
                        }
                    }
                },
        ) {
            val g = latestGeometry
            val center = sunCenterPx()
            val line = arcAlpha()
            if (line > 0.01f) {
                drawArc(
                    color = arcColor.copy(alpha = line),
                    startAngle = 180f,
                    sweepAngle = 180f,
                    useCenter = false,
                    topLeft = Offset(g.cx - g.rx, g.baseY - g.ry),
                    size = Size(g.rx * 2f, g.ry * 2f),
                    style = Stroke(width = 2.dp.toPx(), cap = StrokeCap.Round),
                )
            }
            // 画板 43I 日轮/月轮外无光晕；按 500ms 线性淡换，不生硬瞬切。
            val sunAlpha = (1f - moonMix).coerceIn(0f, 1f)
            if (sunAlpha > 0.01f) {
                drawCircle(
                    brush = Brush.verticalGradient(
                        0f to Day.sunHigh.copy(alpha = sunAlpha),
                        0.72f to Day.sun.copy(alpha = sunAlpha),
                        startY = center.y - sunRadiusPx,
                        endY = center.y + sunRadiusPx,
                    ),
                    radius = sunRadiusPx,
                    center = center,
                )
            }
            val moonAlpha = moonMix.coerceIn(0f, 1f)
            if (moonAlpha > 0.01f) {
                drawCircle(
                    brush = Brush.verticalGradient(
                        0f to Night.sunHigh.copy(alpha = moonAlpha),
                        0.80f to Night.sun.copy(alpha = moonAlpha),
                        startY = center.y - sunRadiusPx,
                        endY = center.y + sunRadiusPx,
                    ),
                    radius = sunRadiusPx,
                    center = center,
                )
            }
        }

        // 地平标记按日轮真实几何位置避让（R15：00:30 在左侧隐藏「清早」，不误藏「深夜」）。
        Row(
            modifier = Modifier.fillMaxWidth()
                .padding(top = labelTopDp, start = 26.dp, end = 26.dp)
                .graphicsLayer { alpha = labelsAlpha() }
                .onGloballyPositioned { coords -> rowHeightPx = coords.size.height.toFloat().coerceAtLeast(1f) },
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            val rowStartPx = with(density) { 26.dp.toPx() }
            listOf("清早", "午后", "深夜").forEachIndexed { index, word ->
                val measured = labelBoxes[word]
                val leftPx = measured?.first ?: when (index) {
                    0 -> rowStartPx
                    1 -> widthPx / 2f - with(density) { 16.dp.toPx() }
                    else -> widthPx - rowStartPx - with(density) { 32.dp.toPx() }
                }
                val rightPx = measured?.second ?: (leftPx + with(density) { 32.dp.toPx() })
                fun covered() = circleOverlapsRect(
                    center = sunCenterPx(),
                    radius = avoidRadiusPx,
                    left = leftPx,
                    top = labelTopPx,
                    right = rightPx,
                    bottom = labelTopPx + rowHeightPx,
                )
                Say(
                    text = word,
                    size = 13.5f,
                    modifier = Modifier.graphicsLayer { alpha = if (covered()) 0f else 1f }.onGloballyPositioned { coords ->
                        val l = rowStartPx + coords.positionInParent().x
                        val r = l + coords.size.width
                        if (labelBoxes[word] != (l to r)) {
                            labelBoxes = labelBoxes + (word to (l to r))
                        }
                    },
                    color = horizonInk,
                    line = 20f / 13.5f,
                )
            }
        }
    }
}
