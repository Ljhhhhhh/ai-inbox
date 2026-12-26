package app.fubiao.mobile.sunset

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.AnimationVector1D
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.layer.GraphicsLayer
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.dp
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

internal val SurfBandHeight = 78.dp
/** 浮标身子露在面板外的高度，面板上面要给它留出来。 */
internal val SurfPeek = 64.dp

private const val RiseMs = 1500f
private const val SavedMs = 1700f

/**
 * 「收进浮标」面板的两条时间轴（毫秒）：[rise] 从涨潮起算，[saved] 从存好起算，0 是还没存。
 * 两个值只在绘制、图层和摆放阶段读，动起来不重组。[card] 是纸条卡的画面，抛出去时从它取。
 */
@Stable
internal class Surf(val card: GraphicsLayer) {
    val rise = Animatable(0f)
    val saved = Animatable(0f)
    var sheet: LayoutCoordinates? = null
    var cardAt = Rect.Zero
    var formHeight = 0

    suspend fun rise(still: Boolean) = play(rise, RiseMs, still)
    suspend fun settle(still: Boolean) = play(saved, SavedMs, still)

    private suspend fun play(clock: Animatable<Float, AnimationVector1D>, until: Float, still: Boolean) {
        if (still) clock.snapTo(until)
        else clock.animateTo(until, tween((until - clock.value).toInt().coerceAtLeast(0), easing = LinearEasing))
    }
}

@Composable
internal fun rememberSurf(): Surf {
    val card = rememberGraphicsLayer()
    return remember { Surf(card) }
}

private fun lin(t: Float, from: Float, to: Float) = ((t - from) / (to - from)).coerceIn(0f, 1f)
private fun easeOut(t: Float, from: Float, to: Float): Float {
    val left = 1f - lin(t, from, to)
    return 1f - left * left * left
}
private fun mix(from: Float, to: Float, part: Float) = from + (to - from) * part

/** 欠阻尼弹簧的阶跃响应，参数同 Compose 的 dampingRatio / stiffness。 */
internal fun springAt(ms: Float, damping: Float, stiffness: Float): Float {
    if (ms <= 0f) return 0f
    val t = ms / 1000f
    val natural = sqrt(stiffness)
    val ringing = natural * sqrt(1f - damping * damping)
    return 1f - exp(-damping * natural * t) * (cos(ringing * t) + damping * natural / ringing * sin(ringing * t))
}

/** 一条横向的浪：[base] 是波心线，从它往下铺到 [bottom]。 */
private fun wave(width: Float, bottom: Float, amp: Float, length: Float, phase: Float, base: Float, step: Float) = Path().apply {
    moveTo(0f, bottom)
    var x = 0f
    while (x <= width + step) {
        lineTo(x, base + amp * sin(phase + 2f * PI.toFloat() * x / length))
        x += step
    }
    lineTo(x - step, bottom)
    close()
}

private val BackWaveDay = Color(0xFFA9DCD5)
private val BackWaveNight = Color(0xFF2F6170)
private val FrontWaveDay = listOf(Color(0xFF5DB8B6), Color(0xFF1F8A97))
private val FrontWaveNight = listOf(Color(0xFF2A5C6C), Color(0xFF14465A))

/** 抛出去的纸条在第 [t] 毫秒走到哪一步（0..1）；过了最高点（[CardDives]）就钻到前浪后面。 */
private fun flight(t: Float) = lin(t, 0f, 520f)
private const val CardDives = .6f

private fun DrawScope.drawFlyingCard(surf: Surf, slip: Float) {
    if (slip <= 0f || slip >= .96f || surf.cardAt.isEmpty) return
    val eased = slip * slip * (3f - 2f * slip)
    val from = surf.cardAt.center
    val to = Offset(size.width - 138.dp.toPx(), 58.dp.toPx())
    val center = Offset(
        mix(from.x, to.x, eased),
        from.y + (to.y - from.y) * slip * slip - 128.dp.toPx() * sin(PI.toFloat() * slip),
    )
    val scale = mix(1f, .16f, eased)
    surf.card.shadowElevation = 8.dp.toPx()
    withTransform({
        translate(center.x - surf.cardAt.width / 2, center.y - surf.cardAt.height / 2)
        rotate(16f * slip, Offset(surf.cardAt.width / 2, surf.cardAt.height / 2))
        scale(scale, scale, Offset(surf.cardAt.width / 2, surf.cardAt.height / 2))
    }) { drawLayer(surf.card) }
}

/** 面板上沿：后浪、浮标、前浪、纸边。浮标身子露在面板外。 */
@Composable
internal fun SurfBand(surf: Surf) {
    val night = tones.dark
    val paper = tones.raised
    Box(Modifier.fillMaxWidth().height(SurfBandHeight).clearAndSetSemantics {}.drawBehind {
        val t = surf.rise.value
        val s = surf.saved.value
        val unit = 1.dp.toPx()
        val amp = (mix(15f, 5f, easeOut(t, 0f, 900f)) + 7f * sin(PI.toFloat() * lin(s, 520f, 1220f))) * unit
        val phase = 5.8f * easeOut(t, 0f, RiseMs) + 3f * easeOut(s, 520f, 1620f)
        val step = 4f * unit
        drawPath(wave(size.width, size.height, amp * .9f, 210f * unit, 1.9f + phase * .8f, 6f * unit + amp, step),
            if (night) BackWaveNight else BackWaveDay)

        val pose = if (s > 520f) BuoyMotion.sinkPose(s - 520f) else BuoyPose(
            rotation = BuoyMotion.sway(t - 160f, 13f, 520f), dip = BuoyMotion.bob(t - 200f),
            ring = BuoyMotion.progress(t, 420f, 880f))
        drawIntoCanvas { drawBuoy(it.nativeCanvas, size.width - 76.dp.toPx(), 31.dp.toPx(), 92.dp.toPx(), night, pose) }

        val slip = flight(s)
        if (slip > CardDives) drawFlyingCard(surf, slip)

        val front = 22.dp.toPx()
        drawPath(wave(size.width, size.height, amp, 168f * unit, .4f + phase, front + amp, step),
            Brush.verticalGradient(if (night) FrontWaveNight else FrontWaveDay, startY = front, endY = front + 118.dp.toPx()))
        // 波心固定在 65：浪最高 12 时波谷是 77，不会低过这一层被下面的纸面切平。
        drawPath(wave(size.width, size.height, amp * .8f, 236f * unit, 2.6f + phase * .7f, 65f * unit, step), paper)
    })
}

/** 整块面板：记下自己的位置；纸条抛到最高点以前画在所有东西上面；弹簧过冲时纸面往下多铺一截。 */
internal fun Modifier.surfSheet(surf: Surf, paper: Color) = onGloballyPositioned { surf.sheet = it }
    .drawWithContent {
        drawRect(paper, Offset(0f, size.height - 1f), size.copy(height = 48.dp.toPx()))
        drawContent()
        val slip = flight(surf.saved.value)
        if (slip <= CardDives) drawFlyingCard(surf, slip)
    }

/** 纸条卡：比面板晚 150 毫秒跟上来，歪 5° 摆正；存好以后原地不再画，交给抛出去的那一份。 */
@Composable
internal fun Modifier.surfCard(surf: Surf): Modifier {
    val gone by remember { derivedStateOf { surf.saved.value > 0f } }
    return onGloballyPositioned { at -> surf.sheet?.takeIf { it.isAttached }?.let { surf.cardAt = it.localBoundingBoxOf(at, false) } }
        .graphicsLayer {
            val t = surf.rise.value
            val left = 1f - springAt(t - 150f, .72f, 320f)
            translationY = left * 70.dp.toPx()
            rotationZ = left * -5f
            alpha = lin(t, 150f, 330f)
        }
        .drawWithContent {
            surf.card.record { this@drawWithContent.drawContent() }
            if (!gone) drawLayer(surf.card)
        }
}

/** 下面几行相隔 45 毫秒浮上来。 */
internal fun Modifier.surfRow(surf: Surf, index: Int) = graphicsLayer {
    val part = easeOut(surf.rise.value, 210f + index * 45f, 520f + index * 45f)
    alpha = part
    translationY = (1f - part) * 14.dp.toPx()
}

/** 存好以后：表单淡出，面板收矮到 [receipt] 的高度，回执浮上来。回执一出现就能点。 */
@Composable
internal fun SurfSettle(surf: Surf, receipt: (@Composable () -> Unit)?, form: @Composable () -> Unit) {
    val formGone by remember { derivedStateOf { surf.saved.value >= 600f } }
    Layout(listOf<@Composable () -> Unit>(
        { if (!formGone || receipt == null) Box(Modifier.graphicsLayer { alpha = 1f - easeOut(surf.saved.value, 170f, 350f) }) { form() } },
        {
            if (receipt != null) Box(Modifier.graphicsLayer {
                val part = easeOut(surf.saved.value, 560f, 820f)
                alpha = part
                translationY = (1f - part) * 12.dp.toPx()
            }) { receipt() }
        },
    )) { (forms, receipts), constraints ->
        val shown = forms.firstOrNull()?.measure(constraints)
        val done = receipts.firstOrNull()?.measure(constraints.copy(minHeight = 0))
        if (shown != null) surf.formHeight = shown.height
        val height = if (done == null) shown?.height ?: 0
            else mix(surf.formHeight.toFloat(), done.height.toFloat(), springAt(surf.saved.value - 400f, .86f, 360f)).roundToInt()
        layout(constraints.maxWidth, height) {
            shown?.place(0, 0)
            done?.place(0, 0)
        }
    }
}

/** 短边够用就行；特别长的图再按长边压一压，免得撑爆内存。 */
private fun sampleFor(width: Int, height: Int, side: Int) = maxOf(minOf(width, height) / side, maxOf(width, height) / (side * 6), 1)

/** 分享来的图按显示尺寸采样解一张小图；读不出返回 null，界面改用类型图标。 */
internal fun decodeShareThumb(context: Context, uri: Uri, side: Int): Bitmap? = try {
    if (Build.VERSION.SDK_INT >= 28) {
        ImageDecoder.decodeBitmap(ImageDecoder.createSource(context.contentResolver, uri)) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            decoder.setTargetSampleSize(sampleFor(info.size.width, info.size.height, side))
        }
    } else {
        fun <T> open(read: (java.io.InputStream) -> T) = context.contentResolver.openInputStream(uri)?.use(read)
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        open { BitmapFactory.decodeStream(it, null, bounds) }
        val options = BitmapFactory.Options().apply { inSampleSize = sampleFor(bounds.outWidth, bounds.outHeight, side) }
        open { BitmapFactory.decodeStream(it, null, options) }
    }
} catch (_: Exception) {
    null
} catch (_: OutOfMemoryError) {
    null
}
