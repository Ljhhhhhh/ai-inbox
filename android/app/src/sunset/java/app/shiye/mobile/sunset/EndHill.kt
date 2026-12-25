package app.shiye.mobile.sunset

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.SubcomposeLayout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.compose.ui.util.lerp
import kotlin.math.roundToInt

/*
 * 工具页与只读页的外框：有输入框的页面用贴键盘工具行（RowPage），没有操作的原文页用纯纸面（BarePage），
 * 选时页和桌面语音快收保留底部的近山（EndPage）。
 */

/** 近山的四个高度，dp，从屏幕底边往上量：左端、谷底、日下的峰、右端。 */
internal data class Slope(val left: Float, val valley: Float, val crest: Float, val right: Float)

internal data class HillShape(
    val slope: Slope, val sunSize: Float, val sunCenter: Float,
    /** 正文要让出的底部。 */
    val clearance: Float,
    /** 脚下 48 dp 热区的底边离屏幕底边多远。 */
    val footBottom: Float, val footAlpha: Float
)

internal const val ToolRowHeight = 58f
/** 正文滑到状态栏下面、滑进底部让出部分时的渐隐高度，dp。 */
internal const val TopFade = 12f
internal const val BottomFade = 20f

/** 能完整看清正文的高度，dp：整屏扣掉状态栏、上下渐隐和底部盖住的部分。 */
internal fun readableHeight(screen: Float, status: Float, covered: Float, bottomFade: Float = BottomFade) =
    screen - status - TopFade - covered - bottomFade
/** 脚下折行或字号超过 1.3 时山多抬这么多，最上一行字离山脊（最低处在谷底）不少于 6 dp。 */
private val WrappedPad = 12.dp
private val ReachedSlope = Slope(61f, 56f, 66f, 63f)
private val TalkingSlope = Slope(92f, 78f, 112f, 104f)
/** 只有按钮、没有朱日的选时页。 */
internal val ToolShape = HillShape(Slope(92f, 86f, 104f, 98f), 0f, 0f, 114f, 28f, 1f)

/** 快速收下语音态的山与日尺寸，[talking] 是按住说话的程度（0–1）。 */
internal fun hillShape(talking: Float = 0f): HillShape {
    val held = talking.coerceIn(0f, 1f)
    fun at(reached: Float, talk: Float) = lerp(reached, talk, held)
    return HillShape(
        Slope(at(ReachedSlope.left, TalkingSlope.left), at(ReachedSlope.valley, TalkingSlope.valley),
            at(ReachedSlope.crest, TalkingSlope.crest), at(ReachedSlope.right, TalkingSlope.right)),
        sunSize = at(56f, 84f), sunCenter = at(80f, 142f), clearance = at(112f, 238f),
        footBottom = 20f + held * 8f,
        footAlpha = 1f)
}

/** 日心离右边多远。 */
private val SunInset = 60.dp
private val SunPress = 56.dp

/** 近山的轮廓。[bottom] 是整座山往上让开的像素（导航栏、放大的字）。 */
internal fun Density.endRidge(size: Size, slope: Slope, bottom: Float): Path {
    val w = size.width
    val sx = w - SunInset.toPx()
    fun y(v: Float) = size.height - v * density - bottom
    fun dx(v: Float) = v * density
    return Path().apply {
        moveTo(0f, y(slope.left))
        cubicTo(w * .12f, y(lerp(slope.left, slope.valley, .55f)), w * .2f, y(slope.valley), w * .32f, y(slope.valley))
        cubicTo(w * .5f, y(slope.valley), sx - dx(78f), y(slope.crest), sx, y(slope.crest))
        cubicTo(sx + dx(24f), y(slope.crest), w - dx(14f), y(lerp(slope.crest, slope.right, .6f)), w, y(slope.right))
        lineTo(w, size.height)
        lineTo(0f, size.height)
        close()
    }
}

/**
 * 脚下让给系统的高度：版面按手势导航画，三键导航或手势区更高时整体上移。
 * 在摆放和绘制阶段读。
 */
@Composable
internal fun rememberFootLift(): Density.() -> Float {
    val bars = WindowInsets.navigationBars.union(WindowInsets.displayCutout)
    val gestures = WindowInsets.mandatorySystemGestures
    return remember(bars, gestures) {
        {
            val nav = bars.getBottom(this)
            if (nav > 32.dp.toPx()) nav - 20.dp.toPx() else (gestures.getBottom(this) - 32.dp.toPx()).coerceAtLeast(0f)
        }
    }
}

/**
 * 编辑、搜索、选时、原文、快速收下这些页的外框。
 * [row] 为真时没有山，工具和朱日收成一行贴着键盘；[voice] 挂在那颗朱日外面。
 * 没有朱日、按钮和工具时只有正文。
 */
@Composable
internal fun HillPage(
    app: AppState, sun: SunRole?, actions: List<HillAction>, inHill: Boolean = false,
    state: SunState = remember { SunState() }, tools: (@Composable RowScope.() -> Unit)? = null,
    background: Brush? = null,
    /** 底色会连续变化时用它，在绘制阶段取色，不带着整页重组。 */
    paint: (DrawScope.() -> Unit)? = null,
    row: Boolean = false,
    voice: Modifier = Modifier,
    content: @Composable BoxScope.() -> Unit
) {
    val c = tones
    val deep = inside
    val paper = background ?: if (inHill) Brush.verticalGradient(0f to deep.top, .5f to deep.middle, 1f to deep.low)
        else Brush.verticalGradient(listOf(c.skyTop, c.skyTop))
    val base = Modifier.fillMaxSize().then(if (paint != null) Modifier.drawBehind(paint) else Modifier.background(paper))
    val veil = if (background == null && paint == null && !inHill) Modifier.topVeil(c.skyTop) else Modifier
    val page: @Composable BoxScope.() -> Unit = {
        Box(Modifier.fillMaxSize().graphicsLayer { alpha = state.paperAlpha.value }, content = content)
    }
    when {
        row -> RowPage(app, sun, actions, state, tools, base, veil, voice, if (inHill) deep.ink else c.act, page)
        sun == null && actions.isEmpty() && tools == null -> BarePage(app, base, veil, page)
        else -> EndPage(app, sun, actions, state, tools, inHill, base, veil, page)
    }
}

private val topInsets: WindowInsets
    @Composable get() = WindowInsets.statusBars.union(WindowInsets.displayCutout)

/** 正文滑到状态栏下面时淡掉。 */
internal fun Modifier.topVeil(color: Color) = drawWithContent {
    drawContent()
    val soft = TopFade.dp.toPx()
    drawRect(Brush.verticalGradient(0f to color, 1f to color.copy(alpha = 0f), startY = 0f, endY = soft), size = Size(size.width, soft))
}

/** 没有操作就没有山。 */
@Composable
private fun BarePage(app: AppState, modifier: Modifier, veil: Modifier, content: @Composable BoxScope.() -> Unit) = Box(modifier) {
    val room = 24.dp + WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val color = tones.skyTop
    val under = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    BoxWithConstraints(Modifier.fillMaxSize().windowInsetsPadding(topInsets.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))
        .clipToBounds().then(veil).drawWithContent {
            // 正文滑到系统手势条下面时也淡掉。
            drawContent()
            val line = size.height - under.toPx()
            drawRect(Brush.verticalGradient(0f to color.copy(alpha = 0f), 1f to color, startY = line - 16.dp.toPx(), endY = line),
                Offset(0f, line - 16.dp.toPx()), Size(size.width, size.height - line + 16.dp.toPx()))
        }) {
        CompositionLocalProvider(LocalHillViewport provides HillViewport(maxHeight, 0.dp, room = room)) {
            Box(Modifier.fillMaxSize(), content = content)
        }
    }
    ReceiptPill(app, Modifier.align(androidx.compose.ui.Alignment.BottomCenter))
}

/** 有键盘就没有山：一行工具和主操作贴着键盘，键盘收起时落在导航栏上。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun RowPage(
    app: AppState, sun: SunRole?, actions: List<HillAction>, state: SunState,
    tools: (@Composable RowScope.() -> Unit)?, modifier: Modifier, veil: Modifier, voice: Modifier, ink: Color,
    content: @Composable BoxScope.() -> Unit
) = Column(modifier.windowInsetsPadding(topInsets.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))) {
    BoxWithConstraints(Modifier.weight(1f).fillMaxWidth().clipToBounds().then(veil)) {
        CompositionLocalProvider(LocalHillViewport provides HillViewport(maxHeight, 0.dp)) {
            Box(Modifier.fillMaxSize(), content = content)
        }
    }
    app.receipt?.let { receipt ->
        Box(Modifier.padding(horizontal = 16.dp).fillMaxWidth().clip(RoundedCornerShape(20.dp)).background(tones.near)) {
            ReceiptLine(receipt, tones.onNear) { app.receipt = null; receipt.act?.invoke() }
        }
    }
    Row(Modifier.fillMaxWidth()
        .windowInsetsPadding(WindowInsets.ime.union(WindowInsets.navigationBars).only(WindowInsetsSides.Bottom))
        .heightIn(min = ToolRowHeight.dp).padding(end = 16.dp),
        verticalAlignment = androidx.compose.ui.Alignment.CenterVertically
    ) {
        FlowRow(Modifier.weight(1f), itemVerticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
            tools?.invoke(this)
            // 前面没有图标时，字和正文左边对齐。
            actions.forEachIndexed { index, action ->
                HillWord(action.label, if (index == 0 && tools == null) Modifier.padding(start = 18.dp) else Modifier,
                    color = ink, act = action.act)
            }
        }
        // 存好了，这颗朱日照样落下去。
        if (sun != null) Box(voice.size(SunPress).graphicsLayer { translationY = state.drop.value.dp.toPx() }
            .wrapContentSize(unbounded = true)) {
            val look = remember { SunLook(size = { 46f }) }
            Sun(sun, state, app.recorder, recordingScope = app.scope, look = look)
        }
    }
}

/** 带固定近山的页面（选时页与桌面语音快速收下）。 */
@Composable
private fun EndPage(
    app: AppState, sun: SunRole?, actions: List<HillAction>, state: SunState, tools: (@Composable RowScope.() -> Unit)?,
    inHill: Boolean, modifier: Modifier, veil: Modifier,
    content: @Composable BoxScope.() -> Unit
) {
    val c = tones
    val deep = inside
    val density = LocalDensity.current
    val lift = rememberFootLift()
    val safe = topInsets
    val gestures = WindowInsets.mandatorySystemGestures
    val talking = remember { Animatable(0f) }
    val listening by remember(app) { derivedStateOf { app.recorder.recording } }
    val isTalking = listening && sun is SunRole.Speak
    LaunchedEffect(isTalking) {
        if (motionOff()) talking.snapTo(if (isTalking) 1f else 0f)
        else talking.animateTo(if (isTalking) 1f else 0f, tween(220, easing = EaseOut))
    }
    val fixed = sun == null
    var bottomPx by remember { mutableFloatStateOf(0f) }
    val restExtra = remember { IntArray(1) }
    val resting = hillShape(0f)
    val look = remember(density) {
        SunLook(
            size = { hillShape(talking.value).sunSize },
            rise = { (hillShape(talking.value).sunCenter - resting.sunCenter) * density.density },
            pressLift = {
                with(density) {
                    (gestures.getBottom(this) + SunPress.toPx() / 2 - resting.sunCenter * density.density - bottomPx).coerceAtLeast(0f)
                }
            },
        )
    }

    SubcomposeLayout(modifier) { constraints ->
        val width = constraints.maxWidth
        val height = constraints.maxHeight
        val full = Constraints.fixed(width, height)
        val top = safe.getTop(this)
        val footLift = lift().roundToInt()
        val centerX = width - SunInset.roundToPx()
        val foot = subcompose("foot") {
            HillFoot(app, state, sun, isTalking, actions, tools, null, centerX, Modifier, compact = true)
        }.single().measure(full.copy(minHeight = 0))
        if (!isTalking) restExtra[0] = (foot.height - 48.dp.roundToPx()).coerceAtLeast(0).let {
            if (it > 0 || density.fontScale > 1.3f) it + WrappedPad.roundToPx() else 0
        }
        val extra = restExtra[0]
        val bottom = footLift + extra
        bottomPx = bottom.toFloat()
        val pageHeight = (height - top - (if (fixed) ToolShape.clearance else 112f).dp.roundToPx() - bottom)
            .coerceAtLeast(0)
        val viewport = HillViewport(pageHeight.toDp(), 0.dp, room = 12.dp)
        val page = subcompose("page") {
            CompositionLocalProvider(LocalHillViewport provides viewport) {
                Box(Modifier.fillMaxSize().clipToBounds().then(veil), content = content)
            }
        }.single().measure(Constraints.fixed(width, pageHeight))
        val beneath = subcompose("underlay") {
            Box(Modifier.fillMaxSize()) {
                if (listening && !state.quick) Box(Modifier.fillMaxSize().clickable(remember { MutableInteractionSource() }, null) {})
                Box(Modifier.fillMaxSize().drawWithCache {
                    val from = (915f - 694f - 106f) * this.density - bottom
                    onDrawBehind { translate(top = from) { drawVoice(state, c, size.width - 112.dp.toPx()) } }
                })
                Listening(app, state, { 200.dp.toPx() + bottom }, (sun as? SunRole.Speak)?.cancelLabel ?: "不收了", inHill)
            }
        }.single().measure(full)
        val disk = sun?.let {
            subcompose("sun") { Sun(it, state, app.recorder, recordingScope = app.scope, look = look) }
                .single().measure(full.copy(minWidth = 0, minHeight = 0))
        }
        val ridge = subcompose("ridge") {
            val colors = if (inHill) listOf(deep.ridge, deep.ridgeLow) else listOf(c.near, c.nearLow)
            Box(Modifier.fillMaxSize().drawBehind {
                val slope = if (fixed) ToolShape.slope else hillShape(talking.value).slope
                val offset = (state.entranceHill.value - 9f * state.swell.value) * this.density
                val crest = size.height - slope.crest * this.density - bottom
                translate(top = offset) {
                    drawPath(endRidge(size, slope, bottom.toFloat()),
                        Brush.verticalGradient(colors, crest, crest + (slope.crest + 60f) * .7f * this.density))
                }
            })
        }.single().measure(full)
        layout(width, height) {
            page.place(0, top)
            beneath.place(0, 0)
            disk?.let {
                val center = resting.sunCenter.dp.roundToPx()
                it.placeWithLayer(centerX - it.width / 2, height - bottom - center - it.height / 2) {
                    translationY = (state.drop.value + state.entranceDisk.value).dp.toPx()
                }
            }
            ridge.place(0, 0)
            val shape = if (fixed) ToolShape else hillShape(talking.value)
            foot.placeWithLayer(0, height - foot.height - footLift - shape.footBottom.dp.roundToPx()) {
                alpha = shape.footAlpha
            }
        }
    }
}
