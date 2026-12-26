package app.fubiao.mobile.sunset

import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Paint
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.Density
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.drawText
import androidx.compose.ui.unit.dp
import app.fubiao.mobile.Kind

/** 一段实测文字：位置（px）和排版结果。 */
@Stable
internal class SeaTextSlot {
    var x by mutableFloatStateOf(Float.NaN)
    var y by mutableFloatStateOf(Float.NaN)
    var layout by mutableStateOf<TextLayoutResult?>(null)

    val ready: Boolean get() = !x.isNaN() && !y.isNaN() && layout != null

    fun place(offset: Offset) {
        x = offset.x
        y = offset.y
    }

    fun box(dy: Float = 0f): SeaBox {
        val text = layout!!
        return SeaBox(x, y + dy, text.size.width.toFloat(), text.size.height.toFloat(), text.firstBaseline)
    }
}

/** 列表第一行里底板、标题、时间相对行左上角的实测位置。 */
@Stable
internal class SeaRowSlot {
    var root: LayoutCoordinates? = null
    var tileX by mutableFloatStateOf(Float.NaN)
    var tileY by mutableFloatStateOf(Float.NaN)
    var height by mutableFloatStateOf(0f)
    val title = SeaTextSlot()
    val time = SeaTextSlot()

    val ready: Boolean get() = height > 0f && !tileX.isNaN() && title.ready && time.ready

    private fun inRow(coords: LayoutCoordinates): Offset? {
        val base = root?.takeIf { it.isAttached } ?: return null
        return if (coords.isAttached) base.localPositionOf(coords, Offset.Zero) else null
    }

    val rootModifier: Modifier = Modifier.onPlaced { root = it }
    val tileModifier: Modifier = Modifier.onGloballyPositioned { coords ->
        inRow(coords)?.let {
            tileX = it.x + coords.size.width / 2f
            tileY = it.y + coords.size.height / 2f
        }
    }
    val titleModifier: Modifier = Modifier.onGloballyPositioned { coords -> inRow(coords)?.let(title::place) }
    val timeModifier: Modifier = Modifier.onGloballyPositioned { coords -> inRow(coords)?.let(time::place) }
}

/** 海面、列表两端的实测几何。 */
@Stable
internal class SeaAnchors {
    val seaTitle = SeaTextSlot()
    val seaTime = SeaTextSlot()

    /** 海面文字区不带视差位移的锚点，和带位移的内层坐标。 */
    var seaAnchor: LayoutCoordinates? = null
    var seaInner: LayoutCoordinates? = null

    /** 列表（翻页容器）顶边到纸面顶边的距离：类型行加状态条。 */
    var listInPaper by mutableFloatStateOf(0f)

    private val rows = HashMap<LibraryTab, SeaRowSlot>()
    fun row(tab: LibraryTab): SeaRowSlot = rows.getOrPut(tab) { SeaRowSlot() }

    private fun inSea(coords: LayoutCoordinates): Offset? {
        val outer = seaAnchor?.takeIf { it.isAttached } ?: return null
        val inner = seaInner?.takeIf { it.isAttached } ?: return null
        return if (coords.isAttached) outer.positionInRoot() + inner.localPositionOf(coords, Offset.Zero) else null
    }

    val seaTitleModifier: Modifier = Modifier.onGloballyPositioned { coords -> inSea(coords)?.let(seaTitle::place) }
    val seaTimeModifier: Modifier = Modifier.onGloballyPositioned { coords -> inSea(coords)?.let(seaTime::place) }
}

/** 只占位、按需摆放：不摆放的内容不画、点不到、读屏也读不到。读值在摆放阶段，不重组。 */
internal fun Modifier.placedWhen(visible: () -> Boolean): Modifier = layout { measurable, constraints ->
    val placeable = measurable.measure(constraints)
    layout(placeable.width, placeable.height) {
        if (visible()) placeable.place(0, 0)
    }
}

/** 记下手指的起落和速度，只旁听，不吃事件。 */
internal fun Modifier.trackSeaFinger(collapse: SeaCollapseState): Modifier = pointerInput(collapse) {
    val tracker = VelocityTracker()
    collapse.fingerVelocityY = { tracker.calculateVelocity().y }
    awaitEachGesture {
        val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
        tracker.resetTracking()
        tracker.addPosition(down.uptimeMillis, down.position)
        collapse.gestureStart()
        do {
            val event = awaitPointerEvent(PointerEventPass.Initial)
            event.changes.firstOrNull { it.id == down.id }?.let { tracker.addPosition(it.uptimeMillis, it.position) }
        } while (event.changes.any { it.pressed })
        collapse.release(-tracker.calculateVelocity().y)
    }
}

/** 这一帧两端的实测几何，加上列表已经滚过的量。 */
private class SeaMeasure(val input: SeaFlightInput, val row: SeaRowSlot, val listTop: Float, val scrolled: Float, val paperTop: Float)

/**
 * 飞行层：纸面之上、顶栏之下。起点用海面文字的实测位置，终点用第一行的实测位置并实时跟随。
 * 只在布局和绘制阶段读值；不进读屏树。
 */
@Composable
internal fun SeaFlightLayer(
    collapse: SeaCollapseState,
    geometry: SeaAnchors,
    currentTab: () -> LibraryTab,
    listState: (LibraryTab) -> LazyListState,
    paperTopPx: () -> Float,
    due: Boolean,
    modifier: Modifier = Modifier,
) {
    val c = tones
    val paint = remember { Paint() }

    fun Density.measure(screenWidth: Float): SeaMeasure? {
        if (!collapse.active) return null
        val tab = currentTab()
        val row = geometry.row(tab)
        if (!row.ready || !geometry.seaTime.ready || !geometry.seaTitle.ready) return null
        val list = listState(tab)
        // 第一行整行滚出后拿不到确切距离，按滚到类型行上面处理，反正会被裁掉。
        val scrolled = if (list.firstVisibleItemIndex == 0) list.firstVisibleItemScrollOffset.toFloat() else row.height + 48.dp.toPx()
        val paperTop = paperTopPx()
        val listTop = paperTop + geometry.listInPaper
        val parallax = -collapse.collapsePx * 0.16f
        val input = SeaFlightInput(
            screenWidth = screenWidth,
            dp = density,
            seaTime = geometry.seaTime.box(parallax),
            seaTitle = geometry.seaTitle.box(parallax),
            rowTop = listTop + 2.dp.roundToPx() - scrolled,
            rowHeight = row.height,
            rowTitle = row.title.box(),
            rowTime = row.time.box(),
            rowTileCenterX = row.tileX,
            rowTileCenterY = row.tileY,
        )
        return SeaMeasure(input, row, listTop, scrolled, paperTop)
    }

    Box(
        modifier
            .fillMaxSize()
            .clearAndSetSemantics {}
            .drawWithContent {
                val now = measure(size.width) ?: return@drawWithContent
                val pose = collapse.pose()
                val leg = collapse.leg
                var frame = seaFlightFrame(now.input, pose, leg?.shrink(collapse.legMs) ?: 0f)
                if (leg != null) {
                    // 展开时行卡一离开纸面就开始淡掉。
                    if (!leg.collapsing && leg.leftPaperMs.isNaN() && frame.cardBottom <= now.paperTop) leg.leftPaperMs = collapse.legMs
                    val squash = leg.squash(collapse.legMs)
                    if (squash != 1f) {
                        val mid = (frame.cardTop + frame.cardBottom) / 2f
                        val half = (frame.cardBottom - frame.cardTop) / 2f * squash
                        frame = frame.copy(cardTop = mid - half, cardBottom = mid + half)
                    }
                }
                clipRect(top = seaClipTop(now.listTop, now.scrolled, now.row.height)) {
                    val alpha = pose[SeaCh.CARD].coerceIn(0f, 1f)
                    if (alpha > 0.002f) {
                        paint.color = c.paper.copy(alpha = alpha)
                        paint.asFrameworkPaint().setShadowLayer(
                            14.dp.toPx(), 0f, 4.dp.toPx(),
                            Color.Black.copy(alpha = (if (c.dark) 0.45f else 0.13f) * alpha).toArgb(),
                        )
                        val radius = 16.dp.toPx()
                        drawIntoCanvas {
                            it.drawRoundRect(frame.cardLeft, frame.cardTop, frame.cardRight, frame.cardBottom, radius, radius, paint)
                        }
                    }
                    this@drawWithContent.drawContent()
                    flightText(
                        geometry.seaTitle.layout!!, now.row.title.layout!!,
                        color = lerp(c.onSky, c.ink, pose[SeaCh.TITLE].coerceIn(0f, 1f)),
                        x = frame.titleX, baseline = frame.titleBaseline,
                        scale = frame.titleScale, rowRatio = SeaTitleRatio, blend = frame.titleBlend,
                    )
                    flightText(
                        geometry.seaTime.layout!!, now.row.time.layout!!,
                        color = lerp(c.onSky, c.sub, pose[SeaCh.TIME].coerceIn(0f, 1f)),
                        x = frame.timeX, baseline = frame.timeBaseline,
                        scale = frame.timeScale, rowRatio = now.input.timeRatio, blend = frame.timeBlend,
                    )
                }
            },
    ) {
        KindTile(
            kind = Kind.task,
            due = due,
            size = 44.dp,
            modifier = Modifier
                .size(44.dp)
                .graphicsLayer {
                    // 位置和不透明度都在图层阶段读，飞行途中不重组。
                    val now = measure(0f)
                    if (now == null) {
                        alpha = 0f
                        return@graphicsLayer
                    }
                    val pose = collapse.pose()
                    val frame = seaFlightFrame(now.input, pose)
                    translationX = frame.tileCenterX - size.width / 2f
                    translationY = frame.tileCenterY - size.height / 2f
                    val badge = pose[SeaCh.BADGE]
                    val scale = 0.7f + 0.3f * badge
                    scaleX = scale
                    scaleY = scale
                    alpha = (badge * 1.5f).coerceIn(0f, 1f) * frame.tileGate
                },
        )
    }
}

/** 海面排版和行内排版叠着画，[blend] 在两者间过渡；两层按基线对齐。 */
private fun DrawScope.flightText(
    sea: TextLayoutResult,
    row: TextLayoutResult,
    color: Color,
    x: Float,
    baseline: Float,
    scale: Float,
    rowRatio: Float,
    blend: Float,
) {
    fun layer(text: TextLayoutResult, factor: Float, alpha: Float) {
        if (alpha <= 0.002f) return
        withTransform({
            translate(x, baseline - text.firstBaseline * factor)
            scale(factor, factor, pivot = Offset.Zero)
        }) {
            drawText(text, color = color, alpha = alpha)
        }
    }
    layer(sea, scale, 1f - blend)
    layer(row, scale / rowRatio, blend)
}
