package app.shiye.mobile.sunset

import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.unit.Density
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.sin

/** 设计稿画布。横向按屏宽缩放，纵向从屏幕底边往上量。 */
internal const val CanvasWidth = 412f
internal const val CanvasHeight = 915f

/** 山脊上的一个点。手柄短则峰尖，手柄长则坡缓。 */
internal class Knot(val x: Float, val y: Float, val left: Float = 30f, val right: Float = 30f, val slope: Float = 0f)

internal val NearRidge = listOf(Knot(-24f, 804f, right = 44f, slope = .2f), Knot(112f, 826f, 58f, 66f), Knot(324f, 775f, 92f, 44f),
    Knot(436f, 796f, 44f, slope = .24f))

internal const val SunX = 316f
internal const val SunY = 742f
internal const val SunRadius = 42f

/** 首屏矮山高（离底部有效底边，dp）。左峰约 98 dp，朱日处落到约 48 dp。 */
internal const val LowHillHeightDp = 98f
internal const val LowHillSunCenterDp = 72f
internal const val LowHillSunRightDp = 39f
internal const val LowHillSunSizeDp = 60f

/** 首屏矮山轮廓（画板 49A–49E）：左峰 98 dp、朱日处落至 48 dp，下沿铺满至屏幕底边。 */
internal fun Density.lowHillPath(size: Size, liftPx: Float): Path {
    val sx = size.width / 347f
    val top = size.height - LowHillHeightDp * density - liftPx
    fun x(v: Float) = v * sx
    fun y(v: Float) = top + v * density
    return Path().apply {
        moveTo(x(0f), y(12f))
        cubicTo(x(45f), y(3f), x(95f), y(0f), x(150f), y(0f))
        cubicTo(x(212f), y(0f), x(236f), y(14f), x(262f), y(30f))
        cubicTo(x(284f), y(44f), x(300f), y(50f), x(316f), y(50f))
        cubicTo(x(330f), y(50f), x(340f), y(47f), x(347f), y(43f))
        lineTo(size.width, size.height)
        lineTo(0f, size.height)
        close()
    }
}

/** 山脊线。[floor] 是填充到的纵坐标（设计稿坐标）；为空只要线。 */
internal fun Density.ridgePath(knots: List<Knot>, size: Size, floor: Float? = null): Path {
    val sx = size.width / CanvasWidth
    val top = size.height - CanvasHeight * density
    fun x(v: Float) = v * sx
    fun y(v: Float) = top + v * density
    return Path().apply {
        moveTo(x(knots.first().x), y(knots.first().y))
        knots.zipWithNext { a, b ->
            cubicTo(x(a.x + a.right), y(a.y + a.slope * a.right), x(b.x - b.left), y(b.y - b.slope * b.left), x(b.x), y(b.y))
        }
        if (floor != null) {
            lineTo(x(knots.last().x), y(floor))
            lineTo(x(knots.first().x), y(floor))
            close()
        }
    }
}

/** 声音连成的一道山脊。[levels] 旧的在前，最新的一个紧挨着日。[green] 收下后转成松绿。 */
internal fun DrawScope.voiceRidge(levels: List<Float>, ink: Color, green: Color, turn: Float, alpha: Float, fall: Float,
                                 /** 线接到哪里为止，紧挨着朱日左边。 */ right: Float) {
    if (alpha <= 0f || levels.size < 2) return
    val top = size.height - CanvasHeight * density
    val step = 7f * density
    val base = top + (694f + fall) * density
    val count = minOf(levels.size, (right / step).toInt() + 2)
    val points = List(count) { i ->
        val x = right - (count - 1 - i) * step
        // 两端收平，尾巴慢慢低下去。
        val edge = minOf(1f, (count - 1 - i) / 5f, max(0f, x / (40f * density)))
        Offset(x, base - 4f * density - levels[levels.size - count + i].coerceIn(0f, 1f).pow(.85f) * 84f * density * edge)
    }
    val line = Path().apply {
        moveTo(points[0].x, points[0].y)
        for (i in 0 until points.lastIndex) {
            val a = points[max(0, i - 1)]; val b = points[i]; val c = points[i + 1]; val d = points[minOf(points.lastIndex, i + 2)]
            cubicTo(b.x + (c.x - a.x) / 6, b.y + (c.y - a.y) / 6, c.x - (d.x - b.x) / 6, c.y - (d.y - b.y) / 6, c.x, c.y)
        }
    }
    if (turn < 1f) drawPath(line, ink, alpha * (1f - turn), Stroke(2.5f * density, cap = StrokeCap.Round, join = StrokeJoin.Round))
    if (turn > 0f) {
        val fill = Path().apply {
            addPath(line)
            // 两头收成坡，不留竖直的硬边。
            quadraticTo(points.last().x - 6f * density, base + 40f * density, points.last().x - 70f * density, base + 40f * density)
            lineTo(points.first().x + 70f * density, base + 40f * density)
            quadraticTo(points.first().x + 6f * density, base + 40f * density, points.first().x, points.first().y)
            close()
        }
        drawPath(fill, Brush.verticalGradient(0f to green, .5f to green.copy(alpha = .5f), 1f to green.copy(alpha = 0f),
            startY = base - 88f * density, endY = base + 40f * density), alpha * turn)
    }
}

/** 朱笔画出来的一道线：划掉、选中、认出的时间。[progress] 0–1；[reverse] 为真时从右往左长。 */
internal fun DrawScope.brushStroke(
    color: Color,
    from: Offset,
    width: Float,
    thickness: Float,
    progress: Float = 1f,
    wobble: Float = 1.6f,
    reverse: Boolean = false,
) {
    if (progress <= 0f || width <= 0f) return
    val unit = density
    val startX = if (reverse) from.x + width else from.x
    val dir = if (reverse) -1f else 1f
    val path = Path().apply {
        moveTo(startX, from.y)
        val steps = max(2, (width / (22f * unit)).toInt())
        for (i in 1..steps) {
            val x = startX + dir * width * i / steps
            val before = startX + dir * width * (i - .5f) / steps
            quadraticTo(before, from.y + sin(i * 1.9f) * wobble * unit, x, from.y + sin(i * 1.3f + .6f) * wobble * unit * .7f)
        }
    }
    val drawn = if (progress >= 1f) path else Path().also {
        val measure = PathMeasure().apply { setPath(path, false) }
        measure.getSegment(0f, measure.length * progress, it, true)
    }
    drawPath(drawn, color, style = Stroke(thickness * unit, cap = StrokeCap.Round, join = StrokeJoin.Round))
}

internal fun DrawScope.softRect(color: Color, topLeft: Offset, size: Size, radius: Float) =
    drawRoundRect(color, topLeft, size, CornerRadius(radius * density))
