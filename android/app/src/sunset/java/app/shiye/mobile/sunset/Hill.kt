package app.shiye.mobile.sunset

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.SubcomposeLayout
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.shiye.mobile.R
import app.shiye.mobile.formatVoiceDuration
import kotlinx.coroutines.delay
import kotlin.math.roundToInt

/** 近山上的一个入口。[anchor] 是挂在这个字上的菜单。 */
internal class HillAction(
    val label: String, val on: Boolean = false, val description: String? = null,
    val anchor: (@Composable () -> Unit)? = null, val act: () -> Unit
)

private val ReferenceClearance = 236.dp
private val FootHeight = 48.dp
private val FootBottom = 37.dp
private val FootDragTop = 49.dp

/** 山脚测量完成后的正文视口。单位 dp，从当前边到边容器的顶边起算。 */
internal data class HillViewport(
    val height: Dp, val bottomClearance: Dp,
    /** 只避开山脊、不避开朱日的高度，和朱日左边能用的宽度。 */
    val aboveRidge: Dp = height, val leftOfSun: Dp = 0.dp,
    /** 滚动内容末尾要留的空。 */
    val room: Dp = 12.dp
)

/** 提示那一行清掉多少，0–1。听着时全清；松手后跟着纸面淡回。 */
internal fun hintClearing(recording: Boolean, paperAlpha: Float): Float =
    if (recording) 1f else ((1f - paperAlpha) / (1f - PaperHush) * 2f).coerceIn(0f, 1f)

/** 提示的上沿：下沿离底边 [rise]；最高到 [floor]，也就是顶栏那一行，不钻进状态栏。 */
internal fun listeningTop(height: Int, rise: Float, hint: Int, floor: Int): Int =
    (height - rise - hint).roundToInt().coerceAtLeast(floor)

/**
 * 正文给正在听的提示让路：提示那一行的字上下渐隐到无，[blocked] 时点不到、滑不动。
 * [clearBelow] 为 true 时，从提示上沿一直清空到山脚（用于首屏列表，避免波纹和朱日周围透出文字）。
 * 位置和深浅只在图层和绘制阶段读。
 */
internal fun Modifier.yieldToHint(
    app: AppState,
    state: SunState,
    blocked: Boolean,
    top: () -> Float = { 0f },
    clearBelow: Boolean = false,
): Modifier {
    fun clearing() = hintClearing(app.recorder.recording, state.paperAlpha.value)
    val touch = if (!blocked) this else pointerInput(Unit) {
        awaitPointerEventScope { while (true) awaitPointerEvent(PointerEventPass.Initial).changes.forEach { it.consume() } }
    }
    return touch
        .graphicsLayer { compositingStrategy = if (clearing() > 0f) CompositingStrategy.Offscreen else CompositingStrategy.Auto }
        .drawWithContent {
            drawContent()
            val clear = clearing()
            if (clear > 0f) {
                val pad = 6.dp.toPx()
                val soft = 20.dp.toPx()
                val gone = Color.Black.copy(alpha = 1f - clear)
                if (clearBelow) {
                    val hintY = if (state.hintTop > 0f) state.hintTop - top() else size.height - 230.dp.toPx()
                    val clearStart = (hintY - pad).coerceIn(1f, size.height)
                    val fadeTop = (clearStart - soft).coerceAtLeast(0f)
                    if (clearStart > fadeTop) {
                        drawRect(
                            Brush.verticalGradient(0f to Color.Black, 1f to gone, startY = fadeTop, endY = clearStart),
                            Offset(0f, fadeTop),
                            Size(size.width, clearStart - fadeTop),
                            blendMode = BlendMode.DstIn,
                        )
                    }
                    if (clearStart < size.height) {
                        drawRect(
                            gone,
                            Offset(0f, clearStart),
                            Size(size.width, size.height - clearStart),
                            blendMode = BlendMode.DstIn,
                        )
                    }
                } else {
                    val from = state.hintTop - top() - pad - soft
                    val to = state.hintBottom - top() + pad + soft
                    val span = (to - from).coerceAtLeast(1f)
                    val edge = (soft / span).coerceIn(0f, 0.49f)
                    drawRect(Brush.verticalGradient(0f to Color.Black, edge to gone, 1f - edge to gone, 1f to Color.Black,
                        startY = from, endY = to), blendMode = BlendMode.DstIn)
                }
            }
        }
}

internal val LocalHillViewport = staticCompositionLocalOf<HillViewport?> { null }
internal val hillViewport: HillViewport? @Composable get() = LocalHillViewport.current
internal val LocalEditorPaperHeight = staticCompositionLocalOf<((Int) -> Unit)?> { null }

/** 旧的页尾留白。已经量过安全视口时，滚动容器只需要给最后一行留一点间距。 */
internal val HillClearance: Dp @Composable get() = hillViewport?.room ?: ReferenceClearance

/** 键盘和三键导航共用同一个底边，脚下的热区留在系统区域之外。 */
@Composable
internal fun rememberLift(): () -> Float {
    val density = LocalDensity.current
    val bottom = WindowInsets.ime.union(WindowInsets.navigationBars).union(WindowInsets.displayCutout)
    val footMargin = with(density) { 32.dp.toPx() }
    return remember(density, bottom, footMargin) {
        { (bottom.getBottom(density) - footMargin).coerceAtLeast(0f) }
    }
}

internal fun Density.editorHillLift(inset: Float): Float =
    if (inset > 80.dp.toPx()) inset - 15.dp.toPx() else inset

/** 近山、脚下操作和朱日共用这一份测量（供分享浮层使用）。 */
@Composable
internal fun NearHill(
    app: AppState, sun: SunRole?, state: SunState, actions: List<HillAction>, lift: () -> Float,
    modifier: Modifier = Modifier,
    tools: (@Composable RowScope.() -> Unit)? = null,
    editing: Boolean = state.editor,
    idleLabel: Boolean = true,
    underlay: @Composable BoxScope.() -> Unit = {},
    content: (@Composable BoxScope.() -> Unit)? = null
) {
    val c = tones
    val listening = app.recorder.recording && sun is SunRole.Speak
    val blocked = app.recorder.recording && !state.quick
    val dragTop = if (editing) 0.dp else FootDragTop
    SubcomposeLayout(modifier.fillMaxSize()) { constraints ->
        val width = constraints.maxWidth
        val height = constraints.maxHeight
        val full = Constraints.fixed(width, height)
        val centerX = (SunX * width / CanvasWidth).roundToInt()
        val foot = subcompose("foot") {
            Box(Modifier.fillMaxWidth()) {
                HillFoot(app, state, sun, listening, actions, tools, null, centerX,
                    Modifier.padding(top = dragTop, bottom = FootBottom),
                    idleLabel = idleLabel)
            }
        }.single().measure(full.copy(minHeight = 0))
        val extra = (foot.height - (dragTop + FootHeight + FootBottom).roundToPx()).coerceAtLeast(0)
        val bottomLift = lift().roundToInt()
        val editingAtKeyboard = editing && bottomLift > 80.dp.roundToPx()
        val nearLift = extra + if (editing) editorHillLift(bottomLift.toFloat()).roundToInt() else bottomLift
        val footLiftPx = bottomLift - if (editingAtKeyboard) 5.dp.roundToPx() else 0
        val crest = 140f
        val sunTop = if (sun == null) 0f else CanvasHeight - SunY + SunRadius
        val clearance = (maxOf(crest, sunTop).dp + 10.dp).roundToPx() + nearLift
        val safeHeight = (height - clearance).coerceAtLeast(0)
        val ridgeSafeHeight = height - (crest.dp + 10.dp).roundToPx() - nearLift
        val sideWidth = centerX - (SunRadius.dp + 8.dp).roundToPx()
        val viewport = HillViewport(safeHeight.toDp(), clearance.toDp(),
            ridgeSafeHeight.coerceAtLeast(safeHeight).toDp(), sideWidth.coerceAtLeast(0).toDp())
        val page = content?.let { drawPage ->
            subcompose("page") {
                CompositionLocalProvider(LocalHillViewport provides viewport) {
                    Box(Modifier.fillMaxSize().consumeWindowInsets(PaddingValues(bottom = (height - safeHeight).toDp()))
                        .yieldToHint(app, state, blocked).clipToBounds(), content = drawPage)
                }
            }.single().measure(Constraints.fixed(width, safeHeight))
        }
        val sunBottom = (CanvasHeight - SunY).dp.roundToPx()
        val beneath = subcompose("underlay") { Box(Modifier.fillMaxSize(), content = underlay) }.single().measure(full)
        val disk = sun?.let {
            subcompose("sun") { Sun(it, state, app.recorder, recordingScope = app.scope) }
                .single().measure(full.copy(minWidth = 0, minHeight = 0))
        }
        val ridge = subcompose("ridge") {
            NearSlope(state, nearLift.toFloat(), listOf(c.near, c.nearLow))
        }.single().measure(full)
        layout(width, height) {
            page?.place(0, 0)
            beneath.place(0, 0, 0f)
            disk?.placeWithLayer(centerX - disk.width / 2, height - sunBottom - nearLift - disk.height / 2, 0.4f) {
                translationY = (state.drop.value + state.entranceDisk.value).dp.toPx()
            }
            ridge.place(0, 0, 0.6f)
            foot.place(0, height - foot.height - footLiftPx, 0.8f)
        }
    }
}

@Composable
private fun NearSlope(state: SunState, nearLift: Float, colors: List<Color>) {
    Box(Modifier.fillMaxSize().drawWithCache {
        val path = ridgePath(NearRidge, size, CanvasHeight * 2)
        val top = size.height - CanvasHeight * density
        val brush = Brush.verticalGradient(colors, top + 775 * density, top + 915 * density)
        onDrawBehind {
            val ridgeOffset = -nearLift + (state.entranceHill.value - 9f * state.swell.value) * density
            translate(top = ridgeOffset) { drawPath(path, brush) }
        }
    })
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun HillFoot(
    app: AppState, state: SunState, sun: SunRole?, listening: Boolean, actions: List<HillAction>,
    tools: (@Composable RowScope.() -> Unit)?, actionColor: Color?, centerX: Int, modifier: Modifier,
    /** 内容页的脚下按版面标准排得更紧。 */
    compact: Boolean = false,
    /** 不在朱日下面写操作名时，工具一直排到离右边 [idleEnd]。 */
    idleLabel: Boolean = true, idleEnd: Dp = 16.dp
) {
    val c = tones
    val live = app.receipt
    var visible by remember { mutableStateOf<Receipt?>(null) }
    LaunchedEffect(live, state.receiptDelay) {
        if (live != null && live.good && state.receiptDelay > 0 && !motionOff()) delay(state.receiptDelay.toLong())
        visible = live
    }
    val mode = when {
        listening -> "listening"
        visible != null && visible == live -> "receipt"
        else -> "actions"
    }
    AnimatedContent(mode to visible, modifier.fillMaxWidth(),
        transitionSpec = {
            (fadeIn(HomeMotion.skyReceipt.spec(after = HomeMotion.skyReceipt.start)) + slideInVertically(tween(220, easing = EaseOut)) { it / 6 }) togetherWith fadeOut(tween(90))
        }, contentKey = { if (it.first == "receipt") it.second else it.first }, label = "hill"
    ) { (shown, receipt) ->
        if (shown == "receipt" && receipt != null) {
            ReceiptLine(receipt, c.onNear) { app.receipt = null; receipt.act?.invoke() }
        } else {
            val speak = sun as? SunRole.Speak
            val label = when {
                shown != "listening" -> sun?.label.takeIf { idleLabel }
                state.toggled -> speak?.tapFinishLabel ?: "点一下收下"
                app.recorder.cancelling -> speak?.cancelLabel ?: "不收了"
                else -> speak?.releaseLabel ?: "松手收下"
            }
            val words = actions.sumOf { it.label.length }
            Layout(content = {
                FlowRow(
                    Modifier.padding(start = if (compact) { if (words > 8) 16.dp else 22.dp }
                        else if (tools == null) Margin - 10.dp else 18.dp),
                    horizontalArrangement = Arrangement.spacedBy(0.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                    itemVerticalAlignment = Alignment.CenterVertically
                ) {
                    when {
                        shown == "listening" && state.toggled -> HillWord("不要了") {
                            app.recorder.finishOrCancel(true); state.toggled = false
                        }
                        shown == "listening" -> Say(if (app.recorder.cancelling) "松手就取消" else "上滑取消",
                            15f, Modifier.padding(start = if (compact) 6.dp else 10.dp), color = c.onNear)
                        tools != null -> tools()
                        else -> actions.forEachIndexed { index, action ->
                            val gap = if (!compact) 14.dp else if (words > 8) 0.dp else 4.dp
                            Box {
                                HillWord(action.label, Modifier.padding(start = if (index == 0) 0.dp else gap)
                                    .then(if (action.description == null) Modifier else
                                        Modifier.semantics { contentDescription = action.description }),
                                    color = actionColor ?: if (action.on) c.accentOnNear else c.onNear,
                                    pad = if (compact) 6.dp else 10.dp, act = action.act)
                                action.anchor?.invoke()
                            }
                        }
                    }
                }
                // 朱日按钮已经提供可读的操作名。
                if (label != null) Say(label, 13f, Modifier.semantics { hideFromAccessibility() },
                    color = c.onNear, line = 22f / 13f, align = TextAlign.Center)
            }) { measurables, constraints ->
                val width = constraints.maxWidth
                // 内容页的字放大后给够宽度，别折成两行把山顶高。
                val widest = if (compact) width * 11 / 20 else 128.dp.roundToPx().coerceAtMost(width)
                val hint = measurables.getOrNull(1)?.measure(Constraints(maxWidth = widest))
                // 字对着日心写，放大后也不贴右边。
                val left = if (hint == null) 0
                    else (centerX - hint.width / 2).coerceIn(0, (width - 12.dp.roundToPx() - hint.width).coerceAtLeast(0))
                val actionWidth = if (hint == null) width - idleEnd.roundToPx() else left - 4.dp.roundToPx()
                val buttons = measurables.first().measure(Constraints(maxWidth = actionWidth.coerceAtLeast(0), maxHeight = constraints.maxHeight))
                val height = maxOf(FootHeight.roundToPx(), buttons.height, hint?.height ?: 0).coerceAtMost(constraints.maxHeight)
                layout(width, height) {
                    buttons.place(0, (height - buttons.height) / 2)
                    hint?.place(left, (height - hint.height) / 2)
                }
            }
        }
    }
}

@Composable
internal fun ReceiptLine(receipt: Receipt, color: Color, act: () -> Unit) = Row(
    Modifier.fillMaxWidth().heightIn(min = FootHeight).padding(start = 24.dp, end = 16.dp)
        .semantics { liveRegion = LiveRegionMode.Polite }, verticalAlignment = Alignment.CenterVertically
) {
    if (receipt.good) Icon(painterResource(R.drawable.sunset_tick), null, Modifier.padding(end = 8.dp).size(22.dp), tint = tones.accentOnNear)
    Say(receipt.text, 15f, Modifier.weight(1f, fill = false), color = color, strong = true, line = 1.3f)
    if (receipt.act != null) HillWord(receipt.label, Modifier.padding(start = 6.dp), tones.accentOnNear, act = act)
}

@Composable
internal fun HillWord(text: String, modifier: Modifier = Modifier, color: Color = tones.onNear, pad: Dp = 10.dp,
                      act: () -> Unit) = Box(
    modifier.clip(RoundedCornerShape(12.dp)).clickable(role = Role.Button, onClick = act).sizeIn(minWidth = 48.dp, minHeight = FootHeight)
        .padding(horizontal = pad),
    contentAlignment = Alignment.Center
) { Say(text, 15f, color = color, strong = true, line = 24f / 15f) }

/** 正在听的提示，浮在正文之上、声音之上。下沿离底边 [rise] 像素，摆放时才读；最高停在顶栏那一行。
 *  [inHill] 是背后铺着山色：朱日版的锈红在浅色模式的山上看不清，换成山里提醒用的浅橙。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun Listening(app: AppState, state: SunState, rise: Density.() -> Float, cancelWords: String = "不收了",
                       inHill: Boolean = false) {
    if (!app.recorder.recording) return
    val color = if (inHill && !tones.dark) inside.accent else tones.rust
    val safe = WindowInsets.statusBars.union(WindowInsets.displayCutout)
    FlowRow(Modifier.layout { measurable, constraints ->
        val hint = measurable.measure(constraints.copy(minHeight = 0))
        val floor = maxOf(safe.getTop(this), TopBarEdge.roundToPx()) +
            ((TopBarHeight.roundToPx() - hint.height) / 2).coerceAtLeast(0)
        val scope: Density = this
        layout(constraints.maxWidth, constraints.maxHeight) {
            val y = listeningTop(constraints.maxHeight, scope.rise(), hint.height, floor)
            state.hintTop = y.toFloat()
            state.hintBottom = (y + hint.height).toFloat()
            hint.placeWithLayer(0, y) {
                translationY = -state.cancelPull.value.dp.toPx() * .75f
            }
        }
    }.fillMaxWidth().padding(horizontal = Margin),
        horizontalArrangement = Arrangement.spacedBy(9.dp), itemVerticalAlignment = Alignment.CenterVertically) {
        Say(if (app.recorder.cancelling) "松手就$cancelWords" else "正在听", 21f, color = color, line = 30f / 21f)
        Say(formatVoiceDuration(app.recorder.elapsedMs), 17f, color = color, strong = true, line = 26f / 17f)
    }
}

internal fun DrawScope.drawVoice(state: SunState, c: Tones, right: Float = (SunX - 30f) * size.width / CanvasWidth) =
    voiceRidge(state.levels, if (c.dark) Day.sunHigh else c.sun, c.mid, state.turn.value, state.band.value, state.fall.value, right)

/** 没有山的页面（设置、扫码、确认）。回执从底部浮出一条。 */
@Composable
internal fun PlainPage(app: AppState, color: Color = tones.skyTop, content: @Composable BoxScope.() -> Unit) =
    Box(Modifier.fillMaxSize().background(color)) {
        content()
        ReceiptPill(app, Modifier.align(Alignment.BottomCenter))
    }

/** 脚下没有近山时，回执从底部浮出来。 */
@Composable
internal fun ReceiptPill(app: AppState, modifier: Modifier = Modifier) {
    val receipt = app.receipt ?: return
    Box(modifier.navigationBarsPadding().imePadding().padding(16.dp).fillMaxWidth().clip(RoundedCornerShape(20.dp))
        .background(tones.near).heightIn(min = 56.dp)) { ReceiptLine(receipt, tones.onNear) { app.receipt = null; receipt.act?.invoke() } }
}

@Composable
internal fun Modifier.pageScrollPadding(): Modifier {
    val measured = LocalEditorPaperHeight.current
    return padding(bottom = HillClearance)
        .then(if (measured == null) Modifier else Modifier.onSizeChanged { measured(it.height) })
}

@Composable
internal fun Modifier.hillEditorViewport(): Modifier =
    if (hillViewport != null) this else imePadding().padding(bottom = ReferenceClearance)
