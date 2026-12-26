package app.fubiao.mobile.sunset

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import androidx.compose.ui.graphics.asAndroidPath
import androidx.compose.ui.graphics.vector.PathParser
import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.sin

/** 和应用图标同形的浮标，1024 网格。小组件的 VectorDrawable 用同一份几何。 */
internal object BuoyShape {
    const val Body = "M332 650L378 430C386 392 416 368 456 368L568 368C608 368 638 392 646 430L692 650Z"
    /** 水线 y 589，以下按浪形裁掉。 */
    const val Water = "M0 -400H1024V589L800 589Q704 561 608 589T416 589T224 589L0 589Z"
    const val Foam = "M250 612Q330 586 416 612T608 612T780 612"
    /** 「高 h」的浮标按 h / Grid 缩放。 */
    const val Grid = 360f
    const val CenterX = 512f
    const val WaterY = 589f
}

/** 某一刻的姿态。[dip] 是网格单位，向下为正；[ring] 是两圈水纹的进度，0 和 1 都看不见。 */
internal data class BuoyPose(val rotation: Float = 0f, val dip: Float = 0f, val ring: Float = 0f, val ring2: Float = 0f)

/** 浮标的两种动作：晃、沉一下。都只做一次，开头和结尾是停住的。时间单位毫秒。 */
internal object BuoyMotion {
    const val SwayMs = 1400f
    const val BobMs = 900f
    const val SinkMs = 780f

    /** 衰减摆，最后 260 毫秒收到 0。 */
    fun sway(t: Float, amp: Float, decay: Float, end: Float = SwayMs, period: Float = 760f): Float =
        if (t <= 0f || t >= end) 0f
        else amp * sin(2f * PI.toFloat() * t / period) * exp(-t / decay) * ((end - t) / 260f).coerceAtMost(1f)

    /** 晃的时候上下起伏一次，先向上，最高 48（身高的 13%）。 */
    fun bob(t: Float): Float =
        if (t <= 0f || t >= BobMs) 0f else -77.5f * sin(2f * PI.toFloat() * t / BobMs) * exp(-t / 420f)

    /** 沉一下：先压下去 148（身高的 40%），再浮起来过头一点。 */
    fun sink(t: Float): Float =
        if (t <= 0f || t >= SinkMs) 0f else 250f * sin(2f * PI.toFloat() * t / SinkMs) * exp(-t / 330f)

    fun progress(t: Float, start: Float, duration: Float): Float = ((t - start) / duration).coerceIn(0f, 1f)

    fun swayPose(t: Float, amp: Float = 9f, decay: Float = 480f) =
        BuoyPose(sway(t, amp, decay), bob(t), progress(t, 120f, 1000f))

    /** 两圈水纹相隔 150 毫秒。 */
    fun sinkPose(t: Float) = BuoyPose(dip = sink(t), ring = progress(t, 0f, 900f), ring2 = progress(t, 150f, 950f))
}

private class BuoyPaths {
    fun parse(d: String): Path = PathParser().parsePathString(d).toPath().asAndroidPath()
    val body = parse(BuoyShape.Body)
    val water = parse(BuoyShape.Water)
    val foam = parse(BuoyShape.Foam)
}

private val paths by lazy { BuoyPaths() }

/** 画浮标用的两支笔。逐帧画的地方留着一份反复用。 */
internal class BuoyBrush {
    val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    val line = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeCap = Paint.Cap.ROUND }
}

internal fun buoyRingColor(night: Boolean): Int = if (night) 0xFFDCE8E2.toInt() else 0xFF204753.toInt()
internal fun buoyFoamColor(night: Boolean): Int = if (night) 0xFFBFE3DA.toInt() else 0xFFF7FFF2.toInt()

/**
 * 画一只浮标：[centerX] 是中轴，[waterY] 是水线，[height] 按网格高度缩放。面板、分享图和首页共用。
 * 首页另传：[chain] 拎高了露出的锚链，[lamp] 环心灯的亮度，[foamPath] 换过形状的浪花。
 */
internal fun drawBuoy(
    canvas: Canvas, centerX: Float, waterY: Float, height: Float, night: Boolean, pose: BuoyPose = BuoyPose(),
    brush: BuoyBrush = BuoyBrush(), chain: Boolean = false, lamp: Float = 0f, foamPath: Path? = null,
) {
    val ring = buoyRingColor(night)
    val foam = buoyFoamColor(night)
    val fill = brush.fill
    val line = brush.line
    val scale = height / BuoyShape.Grid
    canvas.save()
    canvas.translate(centerX - BuoyShape.CenterX * scale, waterY - BuoyShape.WaterY * scale)
    canvas.scale(scale, scale)

    canvas.save()
    canvas.clipPath(paths.water)
    canvas.translate(0f, pose.dip)
    canvas.rotate(pose.rotation, BuoyShape.CenterX, 608f)
    if (chain) {
        fill.color = ring
        canvas.drawRect(486f, 640f, 538f, 684f, fill)
        line.color = ring
        line.strokeWidth = 13f
        for (i in 0..3) {
            val y = 705f + 36f * i
            canvas.drawOval(501f, y - 20f, 523f, y + 20f, line)
        }
    }
    if (lamp > 0f) {
        fill.color = 0xFFFFF2B7.toInt()
        fill.alpha = (lamp.coerceAtMost(1f) * 255).toInt()
        canvas.drawCircle(512f, 282f, 30f, fill)
    }
    line.color = ring
    line.strokeWidth = 32f
    canvas.drawCircle(512f, 282f, 46f, line)
    fill.color = ring
    canvas.drawRoundRect(478f, 328f, 546f, 376f, 14f, 14f, fill)
    canvas.clipPath(paths.body)
    fun block(color: Long, left: Float, top: Float, bottom: Float) {
        fill.color = color.toInt()
        canvas.drawRect(left, top, 704f, bottom, fill)
    }
    block(0xFFE8593A, 320f, 364f, 660f)
    block(0xFFC94A2F, 540f, 364f, 660f)
    block(0xFFFFF9E4, 320f, 476f, 547f)
    block(0xFFDCE8DC, 540f, 476f, 547f)
    canvas.restore()

    line.color = foam
    for (p in floatArrayOf(pose.ring, pose.ring2)) {
        if (p <= 0f || p >= 1f) continue
        val rx = 130f + 300f * p
        val ry = 16f + 40f * p
        line.strokeWidth = 20f - 15f * p
        line.alpha = ((1f - p) * .9f * 255).toInt()
        canvas.drawOval(512f - rx, 622f - ry, 512f + rx, 622f + ry, line)
    }
    line.strokeWidth = 20f
    line.alpha = 230
    canvas.drawPath(foamPath ?: paths.foam, line)
    canvas.restore()
}
