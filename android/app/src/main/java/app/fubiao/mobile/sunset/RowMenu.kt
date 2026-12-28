package app.fubiao.mobile.sunset

import android.view.HapticFeedbackConstants
import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.EaseIn
import androidx.compose.animation.core.EaseOut
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import app.fubiao.mobile.Kind
import app.fubiao.mobile.R
import app.fubiao.mobile.TodoTime
import app.fubiao.mobile.active
import app.fubiao.mobile.json
import app.fubiao.mobile.openTask
import app.fubiao.mobile.recordZone
import app.fubiao.mobile.rememberNow
import app.fubiao.mobile.str
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.time.Instant
import kotlin.math.abs

/** 长按了哪条记录。[anchor] 是它在根视图坐标里的位置；首页传 [complete]，做完时照页面上原来的动效走。 */
internal class RowMenuTarget(
    val id: String,
    val anchor: Rect? = null,
    val complete: (() -> Unit)? = null,
)

/** 列表里长按一条记录能做的事。只放做完即走的几项，细改仍进详情。 */
internal enum class RowAction { Done, Time, CancelReminder, Retry, ToTask, ToIdea, Archive, Share, Delete }

/** 处理失败时能重跑的环节；没有失败返回 null。 */
internal fun retryStage(record: JSONObject): String? = when {
    record.str("audio_id").isNotBlank() &&
        record.str("transcript_state") in setOf("failed", "unavailable", "cancelled") -> "transcribe"
    record.str("processing_state") == "failed" ->
        record.optJSONObject("processing")?.str("stage")?.takeIf(String::isNotBlank)
    else -> null
}

internal fun rowActions(record: JSONObject, paired: Boolean, retryQueued: Boolean, canShare: Boolean): List<RowAction> =
    buildList {
        val open = record.openTask()
        if (open) {
            add(RowAction.Done)
            add(RowAction.Time)
            if (record.active()) add(RowAction.CancelReminder)
        }
        if (paired && !retryQueued && retryStage(record) != null) add(RowAction.Retry)
        // 带着提醒的待办先取消提醒才给改成想法，免得提醒跟着悄悄没了。
        if (open && !record.active()) add(RowAction.ToIdea)
        if (Kind.from(record.str("type")).let { it == Kind.idea || it == Kind.note }) add(RowAction.ToTask)
        add(RowAction.Archive)
        if (canShare) add(RowAction.Share)
        add(RowAction.Delete)
    }

/** 方案 B 浮起记录卡 + 就地气泡的位置计算（纯函数，供单测验证）。 */
internal data class RowMenuPlacement(
    val startCardY: Float,
    val cardY: Float,
    val menuY: Float,
    val menuX: Float,
    val flipped: Boolean,
    val maxMenuHeight: Float,
)

internal fun computeRowMenuPlacement(
    anchorTopPx: Float?,
    anchorHeightPx: Float,
    viewportWidthPx: Float,
    viewportHeightPx: Float,
    safeTopPx: Float,
    safeBottomPx: Float,
    cardHeightPx: Float,
    menuHeightPx: Float,
    menuWidthPx: Float,
    gapPx: Float,
    edgeInsetPx: Float,
): RowMenuPlacement {
    val topBound = safeTopPx + edgeInsetPx * 0.85f
    val bottomBound = (viewportHeightPx - safeBottomPx - edgeInsetPx).coerceAtLeast(topBound + 120f)
    val availableHeight = bottomBound - topBound
    val clampedMenuMax = (availableHeight - cardHeightPx - gapPx).coerceAtLeast(140f)
    val effectiveMenuH = menuHeightPx.coerceAtMost(clampedMenuMax)
    val totalHeight = cardHeightPx + gapPx + effectiveMenuH

    val naturalCardY = if (anchorTopPx != null && anchorHeightPx > 0f) {
        val inset = if (anchorHeightPx > cardHeightPx + gapPx * 3.5f) {
            ((anchorHeightPx - cardHeightPx) * 0.25f).coerceAtMost(gapPx * 1.4f)
        } else 0f
        anchorTopPx + inset
    } else {
        topBound + ((availableHeight - totalHeight).coerceAtLeast(0f)) * 0.42f
    }

    val roomBelow = bottomBound - (naturalCardY + cardHeightPx + gapPx)
    val roomAbove = (naturalCardY - gapPx) - topBound
    val flipped = roomBelow < effectiveMenuH && roomAbove > roomBelow

    val cardY: Float
    val menuY: Float
    if (flipped) {
        val minCardY = topBound + effectiveMenuH + gapPx
        val maxCardY = (bottomBound - cardHeightPx).coerceAtLeast(minCardY)
        cardY = naturalCardY.coerceIn(minCardY, maxCardY)
        menuY = (cardY - gapPx - effectiveMenuH).coerceAtLeast(topBound)
    } else {
        val maxCardY = (bottomBound - totalHeight).coerceAtLeast(topBound)
        cardY = naturalCardY.coerceIn(topBound, maxCardY)
        menuY = cardY + cardHeightPx + gapPx
    }

    val startCardY = anchorTopPx ?: cardY
    val menuX = edgeInsetPx.coerceAtMost((viewportWidthPx - menuWidthPx - edgeInsetPx).coerceAtLeast(0f))
    return RowMenuPlacement(
        startCardY = startCardY,
        cardY = cardY,
        menuY = menuY,
        menuX = menuX,
        flipped = flipped,
        maxMenuHeight = clampedMenuMax,
    )
}

/** 整个应用只放一份，首页和查找页长按都开它。 */
@Composable
internal fun RowMenuHost(app: AppState) {
    // 换了页面（比如点通知进来）就收起。
    LaunchedEffect(app.route) { app.rowMenu = null }
    app.rowMenu?.let { target ->
        app.data.records.firstOrNull { it.str("id") == target.id && it.str("deleted_at").isBlank() }?.let { record ->
            RowMenuOverlay(app, record, target) { app.rowMenu = null }
        }
    }
}

@Composable
private fun Modifier.menuSpringPress(
    shape: Shape,
    base: Color,
    pressed: Color? = null,
    pressedScale: Float = 0.955f,
    reduceMotion: Boolean = false,
    enabled: Boolean = true,
    onClick: () -> Unit,
): Modifier {
    val source = remember { MutableInteractionSource() }
    val down by source.collectIsPressedAsState()
    val inkOverlay = tones.ink.copy(alpha = 0.06f)
    val targetColor = if (down) pressed ?: inkOverlay.compositeOver(base) else base
    val bg by animateColorAsState(targetColor, tween(if (reduceMotion) 0 else 120, easing = LinearEasing), label = "menu-bg")
    val scale by animateFloatAsState(
        targetValue = if (down && !reduceMotion) pressedScale else 1f,
        animationSpec = if (reduceMotion) tween(0) else spring(dampingRatio = 0.74f, stiffness = 650f),
        label = "menu-scale",
    )
    return this
        .graphicsLayer {
            scaleX = scale
            scaleY = scale
        }
        .clip(shape)
        .clickable(source, indication = null, enabled = enabled, role = Role.Button, onClick = onClick)
        .drawBehind { drawRect(bg) }
}

/** 方案 B：长按记录就地浮起为实体卡片，紧邻展开浮标风格紧凑气泡菜单。 */
@Composable
private fun RowMenuOverlay(
    app: AppState,
    record: JSONObject,
    target: RowMenuTarget,
    close: () -> Unit,
) {
    val c = tones
    val id = record.str("id")
    val archived = record.optBoolean("archived")
    val kind = Kind.from(record.str("type"))
    val done = kind == Kind.task && (record.str("reminder_state") == "completed" || record.str("completed_at").isNotBlank())
    val openTodo = record.openTask()
    val hasVoice = record.str("audio_id").isNotBlank()
    val now = rememberNow()
    val zone = remember(record) { recordZone(record) }
    val choices = remember(now.epochSecond / 60L, zone) { rescheduleChoices(now, zone) }
    val actions = remember(record, app.data.paired, app.data.pendingOf(id)) {
        rowActions(
            record,
            paired = app.data.paired,
            retryQueued = app.data.pendingOf(id).any { it.kind == "processing" },
            canShare = canShareSunsetRecord(record),
        )
    }
    val quickActions = remember(actions) {
        actions.filter { it in setOf(RowAction.Done, RowAction.ToTask, RowAction.Archive, RowAction.Share) }
    }
    val secondaryActions = remember(actions) {
        actions.filter { it in setOf(RowAction.Retry, RowAction.CancelReminder, RowAction.ToIdea) }
    }
    val showsQuickTime = RowAction.Time in actions
    val showsDelete = RowAction.Delete in actions

    val view = LocalView.current
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val reduceMotion by produceState(false) { value = motionOff() }
    val largeFont = density.fontScale > 1.35f

    val backdropAlpha = remember(id) { Animatable(if (reduceMotion) 1f else 0f) }
    val cardProgress = remember(id) { Animatable(if (reduceMotion) 1f else 0f) }
    val menuProgress = remember(id) { Animatable(if (reduceMotion) 1f else 0f) }
    val dragOffsetPx = remember(id) { Animatable(0f) }
    var closing by remember(id) { mutableStateOf(false) }

    var cardHeightPx by remember(id) { mutableIntStateOf(with(density) { 74.dp.roundToPx() }) }
    var menuHeightPx by remember(id) { mutableIntStateOf(with(density) { 240.dp.roundToPx() }) }

    LaunchedEffect(id, reduceMotion) {
        view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
        if (reduceMotion) {
            backdropAlpha.snapTo(1f)
            cardProgress.snapTo(1f)
            menuProgress.snapTo(1f)
        } else {
            launch { backdropAlpha.animateTo(1f, tween(210, easing = EaseOut)) }
            launch { cardProgress.animateTo(1f, spring(dampingRatio = 0.74f, stiffness = 460f)) }
            launch {
                delay(24)
                if (!closing) menuProgress.animateTo(1f, spring(dampingRatio = 0.76f, stiffness = 480f))
            }
        }
    }

    fun dismiss(then: (() -> Unit)? = null) {
        if (closing) return
        closing = true
        if (reduceMotion) {
            close()
            then?.invoke()
            return
        }
        scope.launch {
            launch { menuProgress.animateTo(0f, tween(145, easing = EaseIn)) }
            launch { cardProgress.animateTo(0f, tween(175, easing = EaseOut)) }
            launch { dragOffsetPx.animateTo(0f, tween(175, easing = EaseOut)) }
            backdropAlpha.animateTo(0f, tween(160, easing = EaseOut))
            close()
            then?.invoke()
        }
    }

    fun applyQuickTime(choice: RescheduleChoice) {
        view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
        dismiss {
            if (!choice.time.isAfter(Instant.now())) {
                app.warn("这个时间已经过去了，请换一个时间。")
                return@dismiss
            }
            app.scope.launch {
                val change = if (record.active()) TaskChange.Reschedule else TaskChange.Confirm
                val time = choice.time.toString()
                app.changeTask(id, change, time, zone.id).onSuccess { token ->
                    val at = TodoTime.headline(choice.time, Instant.now(), zone)
                    app.say("已在本机改为$at") {
                        app.scope.launch {
                            app.undoTask(id, token)
                                .onSuccess { app.say("已撤销", act = null) }
                                .onFailure { app.warn(it.message ?: "没能撤销。") }
                        }
                    }
                    app.offerPrimer(time)
                }.onFailure { error ->
                    app.warn(error.message ?: "没能改时间，请再试一次。")
                }
            }
        }
    }

    fun runAction(action: RowAction) {
        view.performHapticFeedback(
            if (action == RowAction.Delete) HapticFeedbackConstants.LONG_PRESS else HapticFeedbackConstants.CLOCK_TICK
        )
        dismiss {
            when (action) {
                RowAction.Done -> target.complete?.invoke() ?: app.complete(id)
                RowAction.Time -> app.go("time:$id")
                RowAction.CancelReminder -> app.cancelReminder(id)
                RowAction.Retry -> retryStage(record)?.let { stage ->
                    app.scope.launch {
                        app.write { app.network.queue("POST", "/items/$id/reprocess", json("stage" to stage), id, "processing") }
                            .onSuccess { app.say("已排队，等服务器处理", act = null) }
                            .onFailure { app.warn("没能排队，请再试一次。") }
                    }
                }
                RowAction.ToTask -> app.changeKind(id, Kind.task)
                RowAction.ToIdea -> app.changeKind(id, Kind.idea)
                RowAction.Archive -> if (!archived) app.archive(id) else if (app.setArchived(id, false)) {
                    app.say("移回来了") { app.setArchived(id, true) }
                }
                RowAction.Share -> if (kind == Kind.article) app.go("share:$id") else openSunsetShare(app, record)
                RowAction.Delete -> app.deleteWithUndo(id)
            }
        }
    }

    BackHandler(enabled = !closing) { dismiss() }

    val safeTopPx = WindowInsets.statusBars.getTop(density).toFloat()
    val safeBottomPx = WindowInsets.navigationBars.getBottom(density).toFloat()
    val edgeInsetPx = with(density) { 14.dp.toPx() }
    val gapPx = with(density) { 10.dp.toPx() }

    BoxWithConstraints(Modifier.fillMaxSize()) {
        val viewportWidthPx = constraints.maxWidth.toFloat()
        val viewportHeightPx = constraints.maxHeight.toFloat()
        val cardWidthDp = (maxWidth - 28.dp).coerceAtLeast(200.dp)
        val menuWidthDp = if (largeFont) cardWidthDp else 276.dp.coerceAtMost(cardWidthDp)
        val menuWidthPx = with(density) { menuWidthDp.toPx() }

        val placement = computeRowMenuPlacement(
            anchorTopPx = target.anchor?.top,
            anchorHeightPx = target.anchor?.height ?: 0f,
            viewportWidthPx = viewportWidthPx,
            viewportHeightPx = viewportHeightPx,
            safeTopPx = safeTopPx,
            safeBottomPx = safeBottomPx,
            cardHeightPx = cardHeightPx.toFloat(),
            menuHeightPx = menuHeightPx.toFloat(),
            menuWidthPx = menuWidthPx,
            gapPx = gapPx,
            edgeInsetPx = edgeInsetPx,
        )

        val dragThresholdPx = with(density) { 52.dp.toPx() }

        // 背景压暗：点击空白收起。
        Box(
            Modifier
                .fillMaxSize()
                .graphicsLayer { alpha = backdropAlpha.value }
                .background(c.scrim)
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null,
                    onClickLabel = "关闭菜单",
                ) { dismiss() }
        )

        // 浮起记录卡：从原行精确位置弹性浮起，可轻拖收起。
        val cardShape = RoundedCornerShape(18.dp)
        val remindInstant = remember(record) {
            record.str("remind_at").takeIf(String::isNotBlank)?.let { runCatching { Instant.parse(it) }.getOrNull() }
        }
        val overdue = openTodo && remindInstant != null && !remindInstant.isAfter(now)
        val failStage = retryStage(record)
        val cardSubtitleText: String = when {
            failStage == "transcribe" -> "语音转写没成功"
            failStage != null -> "处理没成功"
            openTodo && remindInstant != null -> "${TodoTime.headline(remindInstant, now, zone)} 提醒"
            openTodo -> "待办 · 没定提醒时间"
            else -> record.str("excerpt").takeIf(String::isNotBlank)
                ?: record.str("text").lineSequence().firstOrNull { it.isNotBlank() }?.trim()
                ?: "${kind.label} · ${homeRowShortTime(record, now, zone)}"
        }
        val cardSubtitleColor = when {
            failStage != null || overdue -> c.rust
            openTodo && remindInstant != null -> c.teal
            else -> c.sub
        }

        Box(
            Modifier
                .width(cardWidthDp)
                .onSizeChanged { if (it.height > 0) cardHeightPx = it.height }
                .graphicsLayer {
                    val p = cardProgress.value
                    translationX = edgeInsetPx
                    translationY = placement.startCardY + (placement.cardY - placement.startCardY) * p + dragOffsetPx.value
                    val s = if (reduceMotion) 1f else 0.965f + 0.05f * p
                    scaleX = s
                    scaleY = s
                    alpha = (p * 1.8f).coerceIn(0f, 1f)
                }
                .pointerInput(id) {
                    detectVerticalDragGestures(
                        onDragEnd = {
                            if (abs(dragOffsetPx.value) > dragThresholdPx) {
                                dismiss()
                            } else {
                                scope.launch {
                                    dragOffsetPx.animateTo(0f, spring(dampingRatio = 0.78f, stiffness = 520f))
                                }
                            }
                        },
                        onDragCancel = {
                            scope.launch {
                                dragOffsetPx.animateTo(0f, spring(dampingRatio = 0.78f, stiffness = 520f))
                            }
                        },
                        onVerticalDrag = { _, delta ->
                            if (!closing) {
                                scope.launch { dragOffsetPx.snapTo(dragOffsetPx.value + delta * 0.42f) }
                            }
                        },
                    )
                }
                .shadow(elevation = (16f * cardProgress.value.coerceIn(0f, 1f)).dp, shape = cardShape, clip = false)
                .clip(cardShape)
                .background(c.raised)
                .border(BorderStroke(1.dp, c.stroke), cardShape)
                .padding(horizontal = 14.dp, vertical = 12.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                KindTile(
                    kind = kind,
                    done = done,
                    due = overdue,
                    voice = hasVoice,
                    size = 40.dp,
                )
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Words(
                        text = rowTitle(record),
                        size = 15.5f,
                        color = if (done) c.sub else c.ink,
                        medium = !done,
                        lines = 2,
                        line = 21f / 15.5f,
                        struck = done,
                    )
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        if (openTodo && remindInstant != null && failStage == null) {
                            Icon(painterResource(R.drawable.fubiao_bell), null, Modifier.size(12.5.dp), tint = cardSubtitleColor)
                        }
                        Say(
                            text = cardSubtitleText,
                            size = 12.5f,
                            color = cardSubtitleColor,
                            strong = failStage != null || (openTodo && remindInstant != null),
                            lines = 1,
                            line = 17f / 12.5f,
                        )
                    }
                }
            }
        }

        // 就地气泡菜单：从浮起卡片边缘定向弹性展开。
        val popoverShape = RoundedCornerShape(22.dp)
        val maxMenuHeightDp = with(density) { placement.maxMenuHeight.toDp() }
        val menuShiftPx = with(density) { 10.dp.toPx() }

        Box(
            Modifier
                .width(menuWidthDp)
                .heightIn(max = maxMenuHeightDp)
                .onSizeChanged { if (it.height > 0) menuHeightPx = it.height }
                .graphicsLayer {
                    val p = menuProgress.value
                    translationX = placement.menuX
                    val shiftY = if (reduceMotion) 0f else (if (placement.flipped) menuShiftPx else -menuShiftPx) * (1f - p)
                    translationY = placement.menuY + shiftY + dragOffsetPx.value * 0.65f
                    val s = if (reduceMotion) 1f else 0.86f + 0.14f * p
                    scaleX = s
                    scaleY = s
                    transformOrigin = TransformOrigin(0.22f, if (placement.flipped) 1f else 0f)
                    alpha = (p * 1.4f).coerceIn(0f, 1f)
                }
                .shadow(elevation = (18f * menuProgress.value.coerceIn(0f, 1f)).dp, shape = popoverShape, clip = false)
                .clip(popoverShape)
                .background(c.raised)
                .border(BorderStroke(1.dp, c.stroke), popoverShape)
        ) {
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState())) {
                // 顶部快捷动作砖
                if (quickActions.isNotEmpty()) {
                    Row(
                        Modifier.fillMaxWidth().padding(10.dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        quickActions.forEach { action ->
                            val isPrimary = action == RowAction.Done
                            val isPromote = action == RowAction.ToTask
                            val tileBg = when {
                                isPrimary -> c.fill
                                isPromote -> c.mint
                                else -> c.field
                            }
                            val tilePressed = if (isPrimary) c.fillPressed else null
                            val tileInk = when {
                                isPrimary -> c.onFill
                                isPromote -> c.teal
                                else -> c.ink
                            }
                            val (label, icon) = actionSpec(action, record, archived)
                            Column(
                                Modifier
                                    .weight(1f)
                                    .menuSpringPress(RoundedCornerShape(14.dp), tileBg, tilePressed, 0.95f, reduceMotion) { runAction(action) }
                                    .heightIn(min = 54.dp)
                                    .padding(horizontal = 4.dp, vertical = 7.dp),
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterVertically),
                            ) {
                                Icon(painterResource(icon), null, Modifier.size(19.dp), tint = tileInk)
                                Say(
                                    text = label,
                                    size = 12.5f,
                                    color = tileInk,
                                    strong = isPrimary || isPromote,
                                    lines = 2,
                                    line = 16f / 12.5f,
                                    align = TextAlign.Center,
                                )
                            }
                        }
                    }
                    Spacer(Modifier.fillMaxWidth().height(1.dp).background(c.line))
                }

                // 待办内嵌快捷时间条（一击改期免二次弹层）
                if (showsQuickTime) {
                    Column(
                        Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 10.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Row(
                            Modifier.fillMaxWidth().padding(horizontal = 2.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                        ) {
                            Icon(painterResource(R.drawable.fubiao_bell), null, Modifier.size(13.dp), tint = c.sub)
                            Say(
                                text = if (remindInstant == null) "定个提醒时间" else "改时间",
                                size = 12f,
                                color = c.sub,
                                strong = true,
                                lines = 1,
                                line = 16f / 12f,
                            )
                            Spacer(Modifier.weight(1f))
                            if (remindInstant != null) {
                                Say(
                                    text = TodoTime.headline(remindInstant, now, zone),
                                    size = 12f,
                                    color = c.teal,
                                    strong = true,
                                    lines = 1,
                                    line = 16f / 12f,
                                )
                            }
                        }

                        val chipRows = if (largeFont) {
                            (choices.map { it to false } + (null to true)).chunked(2)
                        } else {
                            listOf(choices.map { it to false } + (null to true))
                        }
                        chipRows.forEach { rowItems ->
                            Row(
                                Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(5.dp),
                            ) {
                                rowItems.forEach { (choice, isCustom) ->
                                    if (isCustom) {
                                        Column(
                                            Modifier
                                                .weight(1f)
                                                .menuSpringPress(RoundedCornerShape(11.dp), c.mint, c.mint, 0.94f, reduceMotion) {
                                                    runAction(RowAction.Time)
                                                }
                                                .heightIn(min = 44.dp)
                                                .padding(horizontal = 2.dp, vertical = 5.dp),
                                            horizontalAlignment = Alignment.CenterHorizontally,
                                            verticalArrangement = Arrangement.spacedBy(1.dp, Alignment.CenterVertically),
                                        ) {
                                            Say("自定", 12f, color = c.teal, strong = true, lines = 1, line = 15f / 12f)
                                            Say("选时间", 10.5f, color = c.teal, lines = 1, line = 14f / 10.5f)
                                        }
                                    } else if (choice != null) {
                                        val shortLabel = if (choice.label == "一小时后") "1小时" else choice.label
                                        val clock = TodoTime.format(choice.time, zone, "HH:mm")
                                        Column(
                                            Modifier
                                                .weight(1f)
                                                .semantics { contentDescription = "${choice.label}，$clock" }
                                                .menuSpringPress(RoundedCornerShape(11.dp), c.field, c.mint, 0.94f, reduceMotion) {
                                                    applyQuickTime(choice)
                                                }
                                                .heightIn(min = 44.dp)
                                                .padding(horizontal = 2.dp, vertical = 5.dp),
                                            horizontalAlignment = Alignment.CenterHorizontally,
                                            verticalArrangement = Arrangement.spacedBy(1.dp, Alignment.CenterVertically),
                                        ) {
                                            Say(shortLabel, 12f, color = c.ink, strong = true, lines = 1, line = 15f / 12f)
                                            Num(clock, 11f, color = c.sub, weight = FontWeight.Medium, lineHeight = 14f)
                                        }
                                    }
                                }
                                if (largeFont && rowItems.size == 1) Spacer(Modifier.weight(1f))
                            }
                        }
                    }
                    Spacer(Modifier.fillMaxWidth().height(1.dp).background(c.line))
                }

                // 次级紧凑操作行（无误导性右箭头）
                secondaryActions.forEachIndexed { index, action ->
                    if (index > 0) {
                        Spacer(Modifier.fillMaxWidth().padding(start = 14.dp).height(1.dp).background(c.line))
                    }
                    val (label, icon) = actionSpec(action, record, archived)
                    val isRetry = action == RowAction.Retry
                    PopoverActionRow(
                        label = label,
                        icon = icon,
                        textColor = if (isRetry) c.rust else c.ink,
                        iconColor = if (isRetry) c.rust else c.sub,
                        strong = isRetry,
                        pressedColor = if (isRetry) c.err else null,
                        reduceMotion = reduceMotion,
                    ) { runAction(action) }
                }

                // 危险操作：删掉（无二次确认，删后 4 秒撤销）
                if (showsDelete) {
                    if (secondaryActions.isNotEmpty()) {
                        Spacer(Modifier.fillMaxWidth().height(1.dp).background(c.line))
                    }
                    PopoverActionRow(
                        label = "删掉",
                        icon = R.drawable.sunset_delete,
                        textColor = c.rust,
                        iconColor = c.rust,
                        strong = true,
                        pressedColor = c.err,
                        reduceMotion = reduceMotion,
                    ) { runAction(RowAction.Delete) }
                }
            }
        }
    }
}

@Composable
private fun PopoverActionRow(
    label: String,
    icon: Int,
    textColor: Color,
    iconColor: Color,
    strong: Boolean,
    pressedColor: Color? = null,
    reduceMotion: Boolean = false,
    onClick: () -> Unit,
) {
    Row(
        Modifier
            .fillMaxWidth()
            .menuSpringPress(RoundedCornerShape(0.dp), Color.Transparent, pressedColor, 0.985f, reduceMotion, onClick = onClick)
            .heightIn(min = 48.dp)
            .padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(painterResource(icon), null, Modifier.size(18.dp), tint = iconColor)
        Say(label, 14.5f, Modifier.weight(1f), color = textColor, strong = strong, line = 20f / 14.5f)
    }
}

private fun actionSpec(action: RowAction, record: JSONObject, archived: Boolean): Pair<String, Int> = when (action) {
    RowAction.Done -> "做完了" to R.drawable.sunset_tick
    RowAction.Time -> (if (record.str("remind_at").isBlank()) "定个提醒时间" else "改时间") to R.drawable.fubiao_bell
    RowAction.CancelReminder -> "取消提醒" to R.drawable.sunset_cancel
    RowAction.Retry -> "重试" to R.drawable.sunset_retry
    RowAction.ToTask -> "改为待办" to R.drawable.fubiao_task
    RowAction.ToIdea -> "改为想法" to R.drawable.fubiao_idea
    RowAction.Archive -> (if (archived) "移回来" else "归档") to R.drawable.fubiao_archive
    RowAction.Share -> "分享" to R.drawable.fubiao_share
    RowAction.Delete -> "删掉" to R.drawable.sunset_delete
}
