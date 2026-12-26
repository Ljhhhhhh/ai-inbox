package app.fubiao.mobile.sunset

import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Fill
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import kotlin.math.max
import kotlin.math.roundToInt

/** 设计稿中纸面上沿在海景坐标系（412×390）中的纵坐标；下方 44 单位用于垫在纸面圆角之后。 */
internal const val SeaPaperTopDesignY = 346f
internal const val SeaPaperOverlapDesign = SeaPaths.Height - SeaPaperTopDesignY

/** 根据纸面上沿位置与屏宽算出海景容器高度，使设计稿 y=346 精确贴齐纸面上沿。 */
internal fun seaHeightForPaperTop(paperTop: Dp, screenWidth: Dp): Dp =
    paperTop + screenWidth * (SeaPaperOverlapDesign / SeaPaths.Width)

/** 选时间页单一天体外观（任一时刻只画日或月其一）。 */
internal data class SeaCelestial(
    val isMoon: Boolean,
    val alpha: Float,
    val topColor: Color,
    val bottomColor: Color,
    val radiusScale: Float = 1f,
)

/**
 * 海景逐帧可变参数，全部在绘制阶段读取，避免滚动或动效中触发重组。
 * 供首页头、待办详情头与整屏选时间页共用。
 */
@Stable
internal class SeaLook(
    /** 垂直视差位移（像素，正值表示海景向上移动）。 */
    val parallaxPx: () -> Float = { 0f },
    /** 太阳往海平面下沉的距离（dp，完成今日最后一条提醒时 0 -> 26）。 */
    val sunDropDp: () -> Float = { 0f },
    /** 灯塔灯光强度（0..1）；夜间场景也会自动随 [night] 点亮。 */
    val lamp: () -> Float = { 0f },
    /** 帆船水平位移（dp，冷启动 -14 -> 0）。 */
    val boatOffsetDp: () -> Float = { 0f },
    /** 昼夜混合（0 = 日，1 = 夜）。 */
    val night: () -> Float = { 0f },
    /** 外部指定日/月圆心（画布像素坐标），选时间页沿弧线拖动时使用；为空则按默认海景位置。 */
    val sunCenterPx: (() -> Offset?)? = null,
    /** 外部指定天空垂直渐变色标（0..1 -> Color），选时间页随时刻换天色时使用；为空则用日/夜标准天空。 */
    val skyStops: (() -> List<Pair<Float, Color>>?)? = null,
    /** 日/月半径倍率。 */
    val celestialScale: () -> Float = { 1f },
    /** 外部指定单一天体（选时间页日先落、后出月，避免双圈叠加）；为空则沿用海景默认昼夜绘制。 */
    val celestial: (() -> SeaCelestial?)? = null,
    /** 外部在天体之后、远岬与灯塔之前绘制的选时弧线；为空时不画。 */
    val skyArc: (DrawScope.(originY: Float, scale: Float) -> Unit)? = null,
    /** 是否绘制海鸟；首页默认保留，待办详情页关闭以免压到标题或时间。 */
    val showTerns: Boolean = true,
)

private class CompiledShape(
    val path: Path,
    val color: Color,
    val alpha: Float,
    val stroke: Stroke?,
)

private class SeaGeometry {
    val clouds = compile(SeaPaths.Clouds)
    val terns = compile(SeaPaths.Terns)
    val farHills = compile(SeaPaths.FarHills)
    val ripples = compile(SeaPaths.Ripples)
    val glints = compile(SeaPaths.Glints)
    val headland = compile(SeaPaths.Headland)
    val tower = compile(SeaPaths.Tower)
    val trees = compile(SeaPaths.Trees)
    val boat = compile(SeaPaths.Boat)
    val stars = compile(SeaPaths.Stars)
    val lampBeam = PathParser().parsePathString("M336 149 L254 149 L254 196 L274 196 L336 162 Z").toPath()

    private fun compile(shapes: List<SeaShape>): List<CompiledShape> = shapes.map { s ->
        CompiledShape(
            path = PathParser().parsePathString(s.d).toPath(),
            color = Color(s.color),
            alpha = s.alpha,
            stroke = if (s.stroke > 0f) Stroke(width = s.stroke, cap = StrokeCap.Round, join = StrokeJoin.Round) else null,
        )
    }
}

internal val DaySkyStops = arrayOf(
    0.00f to Color(0xFFD9F1F5),
    0.45f to Color(0xFFEAF4EE),
    0.78f to Color(0xFFFFF1D4),
    1.00f to Color(0xFFFFE4BD),
)
private val DayBacklightStart = Color(0xCCFFFDF5)
private val DayBacklightEnd = Color(0x00FFF0D9)
internal val NightSkyStops = arrayOf(
    0.00f to Color(0xFF0A233A),
    0.57f to Color(0xFF1B4261),
    0.83f to Color(0xFF525B7C),
    1.00f to Color(0xFFD3816E),
)
internal val SeaWaterStops = arrayOf(
    0.00f to Color(0xFFA3D4C9),
    0.23f to Color(0xFF78C6BF),
    0.64f to Color(0xFF359FA6),
    1.00f to Color(0xFF168291),
)
internal val SunTopColor = Color(0xFFFF9366)
internal val SunBottomColor = Color(0xFFFFCC81)
internal val MoonColor = Color(0xFFFFF0C9)
private val NightVeilTop = Color(0x00071C3A)
private val NightVeilMid = Color(0xFF022B4F)
private val NightVeilBottom = Color(0xFF012A41)
internal val LampBeamColor = Color(0xFFFFE7A4)
internal val LampWindowColor = Color(0xFFFFF2B7)

private const val DaySkyBottomY = 306f
private const val NightSkyBottomY = 318f
private const val WaterTopY = 282f
private const val WaterBottomY = 397f
private const val NightVeilTopY = 220f
private const val NightVeilBottomY = 362f
private const val SeaSunDefaultX = 281f
private const val SeaSunDefaultY = 209f
private const val SeaSunRadius = 41f
private const val SeaMoonDefaultX = 288f
private const val SeaMoonDefaultY = 197f
private const val SeaMoonRadius = 28f
private const val LampWindowX = 336f
private const val LampWindowY = 166f
private const val LampWindowRadius = 3.5f
private const val LampBeamBaseAlpha = 0.19f

private class StaticCacheKey {
    var widthPx: Int = -1
    var heightPx: Int = -1
    var nightBucket: Int = -1
    var showTerns: Boolean = true
}

private fun DrawScope.drawShapes(shapes: List<CompiledShape>, alphaScale: Float = 1f) {
    if (alphaScale <= 0.001f) return
    for (i in shapes.indices) {
        val shape = shapes[i]
        val a = (shape.alpha * alphaScale).coerceIn(0f, 1f)
        if (a <= 0.001f) continue
        drawPath(
            path = shape.path,
            color = shape.color,
            alpha = a,
            style = shape.stroke ?: Fill,
        )
    }
}

private fun lerpFloat(a: Float, b: Float, t: Float): Float = a + (b - a) * t

/**
 * 「浮标」海景。
 * 坐标系 412×390，按宽度等比缩放并贴齐容器底边（即纸面上沿加圆角重叠区）；
 * 天空不够高时向上延伸顶部天色。静态矢量层缓存在独立 [GraphicsLayer] 中，
 * 尺寸与昼夜不变时不重录，拖动视差、落日、亮灯、帆船滑动只在绘制阶段读值。
 */
@Composable
internal fun SeaScene(
    modifier: Modifier = Modifier,
    look: SeaLook = remember { SeaLook() },
) {
    val geometry = remember { SeaGeometry() }
    val staticLayer = rememberGraphicsLayer()
    val cacheKey = remember { StaticCacheKey() }

    Box(
        modifier
            .clearAndSetSemantics {}
            .drawBehind {
                if (size.width <= 0f || size.height <= 0f) return@drawBehind
                val scale = size.width / SeaPaths.Width
                val sceneHeightPx = SeaPaths.Height * scale
                val baseTopY = size.height - sceneHeightPx
                val originY = baseTopY - look.parallaxPx()
                val night = look.night().coerceIn(0f, 1f)
                val lamp = max(night, look.lamp().coerceIn(0f, 1f))
                val celestialScale = look.celestialScale().coerceAtLeast(0.1f)
                val extSky = look.skyStops?.invoke()?.takeIf { it.size >= 2 }
                val extSunCenter = look.sunCenterPx?.invoke()

                val widthInt = size.width.roundToInt().coerceAtLeast(1)
                val sceneHeightInt = sceneHeightPx.roundToInt().coerceAtLeast(1)
                val nightBucket = (night * 100f).roundToInt()
                if (cacheKey.widthPx != widthInt || cacheKey.heightPx != sceneHeightInt || cacheKey.nightBucket != nightBucket || cacheKey.showTerns != look.showTerns) {
                    staticLayer.record(size = IntSize(widthInt, sceneHeightInt)) {
                        withTransform({ scale(scale, scale, pivot = Offset.Zero) }) {
                            drawShapes(geometry.clouds, lerpFloat(1f, 0.1f, night))
                            if (look.showTerns) drawShapes(geometry.terns, lerpFloat(1f, 0.2f, night))
                            drawShapes(geometry.farHills)
                            drawRect(
                                brush = Brush.verticalGradient(
                                    colorStops = SeaWaterStops,
                                    startY = WaterTopY,
                                    endY = WaterBottomY,
                                ),
                                topLeft = Offset(0f, WaterTopY),
                                size = Size(SeaPaths.Width, SeaPaths.Height - WaterTopY),
                            )
                            drawShapes(geometry.ripples)
                            drawShapes(geometry.glints, lerpFloat(1f, 0.6f, night))
                            drawShapes(geometry.headland)
                            drawShapes(geometry.tower)
                            drawShapes(geometry.trees)
                        }
                    }
                    cacheKey.widthPx = widthInt
                    cacheKey.heightPx = sceneHeightInt
                    cacheKey.nightBucket = nightBucket
                    cacheKey.showTerns = look.showTerns
                }

                clipRect {
                    // 1. 天空（高出 390 等比高度时向上延伸顶部天色）
                    if (extSky != null) {
                        val skyBottom = originY + NightSkyBottomY * scale
                        if (originY > 0f) {
                            drawRect(
                                color = extSky.first().second,
                                topLeft = Offset.Zero,
                                size = Size(size.width, originY + 1f),
                            )
                        }
                        drawRect(
                            brush = Brush.verticalGradient(
                                colorStops = extSky.toTypedArray(),
                                startY = originY,
                                endY = skyBottom,
                            ),
                            topLeft = Offset(0f, originY),
                            size = Size(size.width, max(0f, skyBottom - originY)),
                        )
                    } else {
                        if (night < 0.999f) {
                            val dayAlpha = 1f - night
                            val daySkyBottom = originY + DaySkyBottomY * scale
                            if (originY > 0f) {
                                drawRect(
                                    color = DaySkyStops[0].second,
                                    topLeft = Offset.Zero,
                                    size = Size(size.width, originY + 1f),
                                    alpha = dayAlpha,
                                )
                            }
                            drawRect(
                                brush = Brush.verticalGradient(
                                    colorStops = DaySkyStops,
                                    startY = originY,
                                    endY = daySkyBottom,
                                ),
                                topLeft = Offset(0f, originY),
                                size = Size(size.width, max(0f, daySkyBottom - originY)),
                                alpha = dayAlpha,
                            )
                            val backlightTop = if (originY > 0f) 0f else originY
                            drawRect(
                                brush = Brush.linearGradient(
                                    colors = listOf(DayBacklightStart, DayBacklightEnd),
                                    start = Offset(0f, backlightTop),
                                    end = Offset(size.width, daySkyBottom),
                                ),
                                topLeft = Offset(0f, backlightTop),
                                size = Size(size.width, max(0f, daySkyBottom - backlightTop)),
                                alpha = dayAlpha,
                            )
                        }
                        if (night > 0.001f) {
                            val nightSkyBottom = originY + NightSkyBottomY * scale
                            if (originY > 0f) {
                                drawRect(
                                    color = NightSkyStops[0].second,
                                    topLeft = Offset.Zero,
                                    size = Size(size.width, originY + 1f),
                                    alpha = night,
                                )
                            }
                            drawRect(
                                brush = Brush.verticalGradient(
                                    colorStops = NightSkyStops,
                                    startY = originY,
                                    endY = nightSkyBottom,
                                ),
                                topLeft = Offset(0f, originY),
                                size = Size(size.width, max(0f, nightSkyBottom - originY)),
                                alpha = night,
                            )
                        }
                    }

                    // 2. 星、选时弧线、日/月（位于云、远岬、海水与灯塔之后，落日自然沉入海面）
                    val sunDropScene = (look.sunDropDp().dp.toPx()) / scale
                    if (night > 0.001f) {
                        withTransform({
                            translate(left = 0f, top = originY)
                            scale(scale, scale, pivot = Offset.Zero)
                        }) {
                            drawShapes(geometry.stars, night)
                        }
                    }
                    look.skyArc?.invoke(this, originY, scale)
                    withTransform({
                        translate(left = 0f, top = originY)
                        scale(scale, scale, pivot = Offset.Zero)
                    }) {
                        val extCelestial = look.celestial?.invoke()
                        if (extCelestial != null) {
                            val a = extCelestial.alpha.coerceIn(0f, 1f)
                            if (a > 0.001f) {
                                val center = if (extSunCenter != null) {
                                    Offset(extSunCenter.x / scale, (extSunCenter.y - originY) / scale)
                                } else if (extCelestial.isMoon) {
                                    Offset(SeaMoonDefaultX, SeaMoonDefaultY + sunDropScene)
                                } else {
                                    Offset(SeaSunDefaultX, SeaSunDefaultY + sunDropScene)
                                }
                                val baseRadius = if (extCelestial.isMoon) SeaMoonRadius else SeaSunRadius
                                val r = baseRadius * celestialScale * extCelestial.radiusScale
                                if (extCelestial.isMoon || extCelestial.topColor == extCelestial.bottomColor) {
                                    drawCircle(
                                        color = extCelestial.topColor,
                                        radius = r,
                                        center = center,
                                        alpha = a,
                                    )
                                } else {
                                    drawCircle(
                                        brush = Brush.verticalGradient(
                                            colors = listOf(extCelestial.topColor, extCelestial.bottomColor),
                                            startY = center.y - r,
                                            endY = center.y + r,
                                        ),
                                        radius = r,
                                        center = center,
                                        alpha = a,
                                    )
                                }
                            }
                        } else {
                            if (night < 0.999f) {
                                val sunCenter = if (extSunCenter != null) {
                                    Offset(extSunCenter.x / scale, (extSunCenter.y - originY) / scale)
                                } else {
                                    Offset(SeaSunDefaultX, SeaSunDefaultY + sunDropScene)
                                }
                                val r = SeaSunRadius * celestialScale
                                drawCircle(
                                    brush = Brush.verticalGradient(
                                        colors = listOf(SunTopColor, SunBottomColor),
                                        startY = sunCenter.y - r,
                                        endY = sunCenter.y + r,
                                    ),
                                    radius = r,
                                    center = sunCenter,
                                    alpha = 1f - night,
                                )
                            }
                            if (night > 0.001f) {
                                val moonCenter = if (extSunCenter != null) {
                                    Offset(extSunCenter.x / scale, (extSunCenter.y - originY) / scale)
                                } else {
                                    Offset(SeaMoonDefaultX, SeaMoonDefaultY + sunDropScene)
                                }
                                drawCircle(
                                    color = MoonColor,
                                    radius = SeaMoonRadius * celestialScale,
                                    center = moonCenter,
                                    alpha = night,
                                )
                            }
                        }
                    }

                    // 3. 缓存的静态前景层（云、燕鸥、远岬、海水、波纹、浮光、海岬、灯塔、柏树）
                    withTransform({ translate(left = 0f, top = originY) }) {
                        drawLayer(staticLayer)
                    }
                    val sceneBottomY = originY + sceneHeightPx
                    if (sceneBottomY < size.height) {
                        drawRect(
                            color = SeaWaterStops.last().second,
                            topLeft = Offset(0f, sceneBottomY - 1f),
                            size = Size(size.width, size.height - sceneBottomY + 2f),
                        )
                    }

                    // 4. 帆船（冷启动从左滑进 14 dp）
                    val boatShiftPx = look.boatOffsetDp().dp.toPx()
                    withTransform({
                        translate(left = boatShiftPx, top = originY)
                        scale(scale, scale, pivot = Offset.Zero)
                    }) {
                        drawShapes(geometry.boat)
                    }

                    // 5. 夜色海水暗幕（叠在海水、海岬、帆船之上，灯塔上部保持清亮）
                    if (night > 0.001f) {
                        val veilTop = originY + NightVeilTopY * scale
                        val veilBottom = originY + NightVeilBottomY * scale
                        drawRect(
                            brush = Brush.verticalGradient(
                                colorStops = arrayOf(
                                    0.00f to NightVeilTop,
                                    0.55f to NightVeilMid.copy(alpha = 0.60f * night),
                                    1.00f to NightVeilBottom.copy(alpha = 0.70f * night),
                                ),
                                startY = veilTop,
                                endY = veilBottom,
                            ),
                            topLeft = Offset(0f, veilTop),
                            size = Size(size.width, max(0f, veilBottom - veilTop)),
                        )
                        val lowerBottom = max(size.height, originY + WaterBottomY * scale)
                        if (veilBottom < lowerBottom) {
                            drawRect(
                                color = NightVeilBottom.copy(alpha = 0.70f * night),
                                topLeft = Offset(0f, veilBottom - 0.5f),
                                size = Size(size.width, lowerBottom - veilBottom + 1f),
                            )
                        }
                    }

                    // 6. 灯塔远灯（窗口光点与向外渐淡的光束）
                    if (lamp > 0.001f) {
                        withTransform({
                            translate(left = 0f, top = originY)
                            scale(scale, scale, pivot = Offset.Zero)
                        }) {
                            drawPath(
                                path = geometry.lampBeam,
                                brush = Brush.horizontalGradient(
                                    0.0f to LampBeamColor.copy(alpha = 0f),
                                    0.45f to LampBeamColor.copy(alpha = LampBeamBaseAlpha * 0.45f * lamp),
                                    1.0f to LampBeamColor.copy(alpha = LampBeamBaseAlpha * lamp),
                                    startX = 254f,
                                    endX = 336f,
                                ),
                            )
                            drawCircle(
                                color = LampWindowColor,
                                radius = LampWindowRadius,
                                center = Offset(LampWindowX, LampWindowY),
                                alpha = 0.65f * lamp,
                            )
                        }
                    }
                }
            }
    )
}
