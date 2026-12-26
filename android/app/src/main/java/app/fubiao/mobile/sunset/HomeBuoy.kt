package app.fubiao.mobile.sunset

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.Shader
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Spacer
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.AwaitPointerEventScope
import androidx.compose.ui.input.pointer.PointerInputChange
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.fubiao.mobile.VoiceCaptureController
import kotlinx.coroutines.flow.drop
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.sin

/** 海面高、矮两档：中轴（347 dp 宽时）、身高、水线离纸面上沿。 */
private const val TallX = 226f
private const val QuietX = 189f
private const val TallHeight = 54f
private const val QuietHeight = 46f
private const val TallUp = 19f
private const val QuietUp = 10f
private const val DesignWidth = 347f
/** 海景坐标里海平线到纸面上沿。 */
private const val HorizonAbove = SeaPaperTopDesignY - 282f

private var buoyArrived = false

/** 首页浮标：物理、唤醒帧循环的信号、绘制时记下的位置。事件只在看得见时收，过后不补播。 */
@Stable
internal class HomeBuoyState {
    val body = BuoyBody()
    /** 每出一帧加一，只在绘制阶段读。 */
    var frame by mutableIntStateOf(0)
        private set
    var signal by mutableIntStateOf(0)
        private set
    /** 系统关了动画。 */
    var still = false
    var visible: () -> Boolean = { true }

    // 相对首页左上角的像素，绘制时写，手势读。
    var centerX = 0f
    var waterY = 0f
    var height = 0f
    var horizonY = 0f

    fun redraw() {
        frame++
    }

    fun poke() {
        if (still) return
        body.wake()
        signal++
    }

    private fun event(act: BuoyBody.() -> Unit) {
        if (still || !visible()) return
        body.act()
        signal++
    }

    fun saved() = event { dip(0f) }
    fun done() = event { done() }
    fun undone() = event { undone() }

    /** 只在有东西在动时出帧；停稳就挂起，等下一次唤醒。 */
    suspend fun run(collapse: SeaCollapseState, recorder: VoiceCaptureController, density: Float) {
        snapshotFlow { signal }.collect {
            var last = 0L
            var paper = collapse.collapsePx
            while (body.needsFrames) withFrameNanos { now ->
                val elapsed = if (last == 0L) 16_000_000L else now - last
                last = now
                val moved = collapse.collapsePx - paper
                paper += moved
                val speed = (body.paperVelocity + moved / density / (elapsed.coerceAtLeast(1L) / 1e9f)) / 2f
                body.paperVelocity = if (abs(speed) < 1f) 0f else speed
                body.recording = recorder.recording
                body.volume = if (body.recording) (((recorder.levels.lastOrNull() ?: .14f) - .14f) / .86f) else 0f
                body.advance(elapsed)
                redraw()
            }
            body.rest()
            redraw()
        }
    }
}

/**
 * 海景之上、海面文字和纸面之下的独立图层。[active] 为假（写字面板、浮层）、不在当前页、
 * 被纸盖住、窗口失焦或退到后台时停帧。逐帧的值都在绘制和图层阶段读。
 */
@Composable
internal fun HomeBuoyLayer(
    state: HomeBuoyState,
    collapse: SeaCollapseState,
    recorder: VoiceCaptureController,
    active: Boolean,
    quiet: State<Float>,
    largeFont: Boolean,
    paperTop: Dp,
    seaExtra: Dp,
    night: Boolean,
    sunset: () -> Float,
    modifier: Modifier = Modifier,
) {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val focused = LocalWindowInfo.current.isWindowFocused
    val current = LocalTideBarsActive.current
    val covered by remember(collapse) { derivedStateOf { collapse.collapsed && collapse.idle } }
    val density = LocalDensity.current.density
    val running = active && current && focused && !covered
    LaunchedEffect(running, covered, lifecycle) {
        if (!running) {
            state.body.release()
            if (covered) {
                state.body.rest()
                state.redraw()
            }
            return@LaunchedEffect
        }
        lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            state.still = motionOff()
            if (state.still) {
                state.body.rest()
                state.redraw()
                return@repeatOnLifecycle
            }
            if (buoyArrived) state.body.wake() else state.body.nudge(1f, .9f)
            buoyArrived = true
            try {
                state.run(collapse, recorder, density)
            } finally {
                state.body.release()
            }
        }
    }
    LaunchedEffect(collapse) { snapshotFlow { collapse.collapsePx }.drop(1).collect { state.poke() } }
    LaunchedEffect(recorder.recording) {
        if (recorder.recording) {
            state.body.release()
            state.poke()
        }
    }

    val scene = remember { HomeBuoyScene() }
    Spacer(
        modifier
            .clearAndSetSemantics {}
            .graphicsLayer { translationY = -collapse.collapsePx * .5f }
            .drawBehind {
                state.frame
                val q = quiet.value
                val width = size.width / density
                val x = mix(TallX, if (largeFont) TallX else QuietX, q) * width / DesignWidth
                val height = mix(TallHeight, QuietHeight, q)
                val water = paperTop.toPx() / density - mix(TallUp, QuietUp, q)
                val horizon = (paperTop.toPx() + seaExtra.toPx() - HorizonAbove * size.width / SeaPaths.Width) / density
                state.centerX = x * density
                state.waterY = water * density
                state.height = height * density
                state.horizonY = horizon * density
                drawIntoCanvas {
                    val canvas = it.nativeCanvas
                    canvas.save()
                    canvas.scale(density, density)
                    scene.draw(canvas, state.body, x, water, height, horizon, width, night, sunset())
                    canvas.restore()
                }
            },
    )
}

private fun mix(from: Float, to: Float, t: Float) = from + (to - from) * t

/** 倒影三道短线：离水线、长短、浓淡。 */
private val ReflectionDrop = floatArrayOf(6.5f, 10f, 13.5f)
private val ReflectionSpan = floatArrayOf(1f, .72f, .42f)
private val ReflectionAlpha = floatArrayOf(.42f, .3f, .2f)

/** 一帧的画法，单位 dp。笔、路径和光晕只建一次。 */
private class HomeBuoyScene {
    private val brush = BuoyBrush()
    private val foam = Path()
    private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
    private val halo = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = RadialGradient(
            0f, 0f, 25f,
            intArrayOf(0xD9FFE7A4.toInt(), 0x47FFE7A4, 0x00FFE7A4),
            floatArrayOf(0f, .35f, 1f), Shader.TileMode.CLAMP,
        )
    }

    fun draw(
        canvas: Canvas, body: BuoyBody, x: Float, water: Float, height: Float, horizon: Float,
        width: Float, night: Boolean, sunset: Float,
    ) {
        val scale = height / BuoyShape.Grid
        val angle = body.drawAngle
        val lift = body.drawY
        val center = x + body.drawX
        ripples(canvas, body, x, water, horizon, width, night)

        line.color = if (night) 0xFF7E3B33.toInt() else 0xFFB9523B.toInt()
        line.strokeWidth = 2f
        val fade = (1f + lift / 26f).coerceIn(.25f, 1f)
        for (i in 0..2) {
            val shift = sin(body.seconds * 1.9f + i * 1.3f) * 1.8f * body.energy - angle * .12f * (i + 1)
            val half = scale * 150f * ReflectionSpan[i] * fade
            line.alpha = (ReflectionAlpha[i] * fade * 255).toInt()
            canvas.drawLine(center - half + shift, water + ReflectionDrop[i], center + half + shift, water + ReflectionDrop[i], line)
        }

        // 夜里或落日以后，环心亮一点灯。
        val lit = if (night) 1f else sunset
        val light = lit * (.72f + .16f * body.shimmer + .5f * body.glow + .5f * body.voice)
        if (light > 0f) {
            val radians = angle * PI.toFloat() / 180f
            canvas.save()
            canvas.translate(center + sin(radians) * 326f * scale, water + 19f * scale + lift - cos(radians) * 326f * scale)
            halo.alpha = ((light * if (night) 1f else .55f).coerceIn(0f, 1f) * 255).toInt()
            canvas.drawCircle(0f, 0f, 25f, halo)
            canvas.restore()
        }

        // 拎离水面后浪花收窄。
        val rise = ((-lift - 7f) / 7f).coerceIn(0f, 1f)
        val from = mix(250f, 392f, rise)
        val first = mix(330f, 430f, rise)
        val middle = mix(416f, 470f, rise)
        val later = mix(608f, 556f, rise)
        val end = mix(780f, 632f, rise)
        val crest = 586f + (lift - body.y) * 4f
        foam.rewind()
        foam.moveTo(from, 612f)
        foam.quadTo(first, crest, middle, 612f)
        foam.quadTo(2 * middle - first, 1224f - crest, later, 612f)
        foam.quadTo(2 * later - 2 * middle + first, crest, end, 612f)

        drawBuoy(
            canvas, center, water, height, night, BuoyPose(rotation = angle, dip = lift / scale),
            brush = brush, chain = true, lamp = light * 1.2f, foamPath = foam,
        )
    }

    private fun ripples(canvas: Canvas, body: BuoyBody, x: Float, water: Float, horizon: Float, width: Float, night: Boolean) {
        canvas.save()
        canvas.clipRect(0f, horizon, width, water + 200f)
        line.color = buoyFoamColor(night)
        val drift = body.drawX - body.x
        for (ring in body.rings) {
            val age = body.clockMs - ring.born
            if (!ring.live || age < 0) continue
            val t = (age.toFloat() / BuoyRingMs).coerceIn(0f, 1f)
            val spread = 1f - (1f - t) * (1f - t) * (1f - t)
            val size = .6f + .4f * ring.strength
            line.strokeWidth = mix(2.8f, .7f, spread)
            line.alpha = ((1f - t) * .9f * min(1f, ring.strength) * 255).toInt()
            oval(canvas, x + ring.x + drift, water + 5f, mix(20f, 74f, spread) * size, mix(2.5f, 10.5f, spread) * size)
        }
        for (wave in body.waves) {
            if (!wave.live) continue
            for (i in 0..1) {
                val age = body.clockMs - wave.born - i * 170
                if (age <= 0 || age > BuoyWaveMs) continue
                val t = age.toFloat() / BuoyWaveMs
                val radius = age * .17f
                line.strokeWidth = mix(2.2f, .6f, t)
                line.alpha = ((1f - t) * (if (i == 0) .8f else .5f) * 255).toInt()
                oval(canvas, wave.x, wave.y, radius, radius * .15f)
            }
        }
        canvas.restore()
    }

    private fun oval(canvas: Canvas, x: Float, y: Float, rx: Float, ry: Float) =
        canvas.drawOval(x - rx, y - ry, x + rx, y + ry, line)
}

private enum class Press { Tap, Slide, Other }

/** 按下之后是点、横着拨，还是别人的手势（竖滑、被子控件拿走、取消）。[claim] 为真时横拨归浮标。 */
private suspend fun AwaitPointerEventScope.classify(down: PointerInputChange, claim: Boolean): Press {
    while (true) {
        val change = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: return Press.Other
        if (change.isConsumed) return Press.Other
        val moved = change.position - down.position
        if (!change.pressed) {
            change.consume()
            return Press.Tap
        }
        if (moved.getDistance() > viewConfiguration.touchSlop) {
            if (abs(moved.x) <= abs(moved.y)) return Press.Other
            if (claim) change.consume()
            return Press.Slide
        }
    }
}

/**
 * 挂在海面文字那一层上：按钮先拿手势，剩下的里面浮标只抢点按、横拨和长按拖，竖滑照旧给海景。
 * [top] 是这一层离首页顶的距离。
 */
internal fun Modifier.homeBuoyTouch(
    state: HomeBuoyState,
    collapse: SeaCollapseState,
    top: Dp,
    enabled: Boolean,
    onTap: () -> Unit,
): Modifier = pointerInput(state, collapse, top, enabled) {
    awaitEachGesture {
        val down = awaitFirstDown()
        if (!enabled || state.still || collapse.collapsePx >= 30.dp.toPx()) return@awaitEachGesture
        val at = down.position + Offset(0f, top.toPx())
        val middle = state.waterY - .45f * state.height + state.body.y * density - collapse.collapsePx * .5f
        val buoyX = state.centerX + state.body.x * density
        if (abs(at.x - buoyX) > 30.dp.toPx() || abs(at.y - middle) > 34.dp.toPx()) {
            // 点水面。
            if (at.y < state.horizonY || collapse.collapsePx >= 5.dp.toPx()) return@awaitEachGesture
            if (withTimeoutOrNull(viewConfiguration.longPressTimeoutMillis) { classify(down, claim = false) } != Press.Tap) return@awaitEachGesture
            state.body.ripple(at.x / density, at.y / density, (state.centerX - at.x) / density)
            state.poke()
            return@awaitEachGesture
        }
        when (withTimeoutOrNull(VoiceHoldMillis) { classify(down, claim = true) }) {
            Press.Tap -> {
                // 点左边往右歪，点右边往左歪。
                state.body.dip(((state.centerX - at.x) / 14.dp.toPx()).coerceIn(-1f, 1f))
                state.poke()
                onTap()
            }
            Press.Other -> Unit
            Press.Slide, null -> {
                state.body.grab()
                state.poke()
                try {
                    while (true) {
                        val change = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: break
                        change.consume()
                        if (!change.pressed) break
                        val moved = change.position - down.position
                        state.body.dragTo(moved.x / density, moved.y / density)
                    }
                } finally {
                    state.body.release()
                }
            }
        }
    }
}
