package app.fubiao.mobile.sunset

import android.graphics.Bitmap
import android.util.LruCache
import androidx.activity.compose.LocalOnBackPressedDispatcherOwner
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.FirstBaseline
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.layout
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.fubiao.mobile.Kind
import app.fubiao.mobile.MediaImport
import app.fubiao.mobile.Network
import app.fubiao.mobile.R
import app.fubiao.mobile.Store
import app.fubiao.mobile.pressFeedback
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.max
import kotlin.math.sin

/** 页面左右留白。 */
internal val Margin = 28.dp
internal val TopBarEdge = 48.dp
internal val TopBarHeight = 48.dp

/** 一页最多一个实色按钮。 */
@Composable
internal fun Act(
    label: String, modifier: Modifier = Modifier, enabled: Boolean = true, onNear: Boolean = false,
    width: Dp = 100.dp, height: Dp = 46.dp, radius: Dp = height / 2,
    size: Float = 15f, lineHeight: Float = 22f, act: () -> Unit
) {
    val c = tones
    val base = if (!enabled) c.field else if (onNear) c.raised else c.fill
    val ink = if (!enabled) c.sub else if (onNear) c.teal else c.onFill
    Box(modifier.clip(RoundedCornerShape(radius))
        .tideClick(enabled, base, if (enabled && !onNear) c.fillPressed else null, action = act)
        .sizeIn(minWidth = maxOf(width, 48.dp), minHeight = maxOf(height, 48.dp))
        .padding(horizontal = 12.dp, vertical = 8.dp), contentAlignment = Alignment.Center) {
        Say(label, size, color = ink, strong = true, line = lineHeight / size, align = TextAlign.Center)
    }
}

/** 旁边的次要动作：只有字，触控区仍有 48 dp。 */
@Composable
internal fun Quiet(label: String, modifier: Modifier = Modifier, color: Color = tones.teal, enabled: Boolean = true, size: Float = 15f, act: () -> Unit) =
    QuietBox(modifier, enabled, act) { Say(label, size, color = if (enabled) color else color.copy(alpha = .45f), strong = true) }

/** [Quiet] 的点按区，里面的字要用楷体时直接用它。 */
@Composable
internal fun QuietBox(modifier: Modifier = Modifier, enabled: Boolean = true, act: () -> Unit, content: @Composable () -> Unit) =
    Box(
        modifier.clip(RoundedCornerShape(12.dp)).tideClick(enabled, action = act)
            .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp).padding(horizontal = 10.dp, vertical = 8.dp),
        contentAlignment = Alignment.Center
    ) { content() }

/** 提示字叠在输入框上，按首行基线对齐：系统黑体的基线比楷体低，直接叠放，一打字就会往上跳。 */
@Composable
internal fun HintedField(hint: (@Composable () -> Unit)?, modifier: Modifier = Modifier, field: @Composable () -> Unit) =
    Layout({
        Box(propagateMinConstraints = true) { field() }
        if (hint != null) Box { hint() }
    }, modifier) { measurables, constraints ->
        val typed = measurables[0].measure(constraints)
        val placeholder = measurables.getOrNull(1)?.measure(constraints.copy(minWidth = 0, minHeight = 0))
        layout(typed.width, typed.height) {
            placeholder?.place(0, typed[FirstBaseline] - placeholder[FirstBaseline])
            typed.place(0, 0)
        }
    }

/** 文字动作打头时往左收 10 dp，让字和正文左边对齐。 */
internal val Flush = Modifier.offset(x = (-10).dp)

/** 一个实色按钮加几个文字动作，放不下就换行。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ActRow(modifier: Modifier = Modifier, content: @Composable FlowRowScope.() -> Unit) = FlowRow(
    modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp),
    itemVerticalAlignment = Alignment.CenterVertically, content = content)

/** 四边一致的浅底卡片，左右比正文各宽出 8 dp。 */
@Composable
internal fun SoftCard(
    modifier: Modifier = Modifier, color: Color = tones.mint, act: (() -> Unit)? = null,
    radius: Dp = 20.dp, minHeight: Dp = 0.dp,
    padding: PaddingValues = PaddingValues(horizontal = 18.dp, vertical = 14.dp),
    stroke: Color = Color.Transparent, strokeWidth: Dp = 0.dp,
    content: @Composable ColumnScope.() -> Unit
) {
    val shape = RoundedCornerShape(radius)
    Column(modifier.fillMaxWidth().clip(shape)
        .then(if (strokeWidth > 0.dp) Modifier.border(strokeWidth, stroke, shape) else Modifier)
        .then(if (act == null) Modifier.background(color) else Modifier.tideClick(base = color, action = act))
        .heightIn(min = if (act == null) minHeight else maxOf(minHeight, 48.dp))
        .padding(padding), content = content)
}

/** 看得出能点的文字入口：文字带方向箭头（应用内右箭头，外部斜上箭头）。 */
@Composable
internal fun ActionLink(
    label: String,
    modifier: Modifier = Modifier,
    external: Boolean = false,
    color: Color = tones.teal,
    size: Float = 14f,
    compact: Boolean = false,
    act: () -> Unit,
) {
    val base = if (!compact) modifier else modifier.layout { measurable, constraints ->
        val placed = measurable.measure(constraints)
        val height = minOf(placed.height, 22.sp.roundToPx())
        layout(placed.width, height) { placed.place(0, (height - placed.height) / 2) }
    }
    Row(
        base
            .clip(RoundedCornerShape(12.dp))
            .tideClick(action = act)
            .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
            .padding(horizontal = 10.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterHorizontally),
    ) {
        Say(label, size, color = color, strong = true)
        Icon(
            painterResource(if (external) R.drawable.sunset_arrow_up_right else R.drawable.sunset_arrow_right),
            null,
            Modifier.size(16.dp),
            tint = color,
        )
    }
}

/** 展开/收起类文字入口：文字带上下方向小箭头。 */
@Composable
internal fun ExpandLink(
    label: String,
    expanded: Boolean,
    modifier: Modifier = Modifier,
    color: Color = tones.teal,
    size: Float = 15f,
    act: () -> Unit,
) {
    Row(
        modifier
            .clip(RoundedCornerShape(12.dp))
            .tideClick(action = act)
            .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
            .padding(horizontal = 10.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterHorizontally),
    ) {
        Say(label, size, color = color, strong = true)
        Icon(
            painterResource(R.drawable.fubiao_down),
            null,
            Modifier.size(14.dp).graphicsLayer { rotationZ = if (expanded) 180f else 0f },
            tint = color,
        )
    }
}

/** 小标题：「要点」「内容判断」。 */
@Composable
internal fun Heading(text: String, modifier: Modifier = Modifier, color: Color = tones.sub,
                     size: Float = 13.5f, lineHeight: Float = 20f) =
    Say(text, size, modifier.semantics { heading() }, color = color, line = lineHeight / size)

@Composable
internal fun IconAct(icon: ImageVector, label: String, modifier: Modifier = Modifier, tint: Color = tones.sub, act: () -> Unit) =
    TideIconBox(modifier, label, act) { Icon(icon, null, Modifier.size(24.dp), tint = tint) }

@Composable
internal fun IconAct(icon: Painter, label: String, modifier: Modifier = Modifier, tint: Color = tones.sub, act: () -> Unit) =
    TideIconBox(modifier, label, act) { Icon(icon, null, Modifier.size(23.dp), tint = tint) }

@Composable
private fun TideIconBox(modifier: Modifier, label: String, act: () -> Unit, icon: @Composable () -> Unit) =
    Box(modifier.sizeIn(minWidth = 48.dp, minHeight = 48.dp).clip(CircleShape)
        .tideClick(action = act).semantics { contentDescription = label },
        contentAlignment = Alignment.Center) { icon() }

/** 自绘顶栏也共用此安全区。标准屏幕留 48 dp，大刘海时整体下移。 */
@Composable
internal fun Modifier.topBar(start: Dp = 12.dp, end: Dp = 16.dp): Modifier {
    val safe = WindowInsets.statusBars.union(WindowInsets.displayCutout)
        .only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)
    return fillMaxWidth().windowInsetsPadding(safe.union(WindowInsets(top = TopBarEdge)))
        .padding(start = start, end = end).heightIn(min = TopBarHeight)
}

/** [BackArrow] 点按区左缘到箭头图形左缘的距离，用来和正文左边对齐。 */
internal val BackInset = 16.dp

/** 看得见的返回。和系统返回走同一条路，各页的 BackHandler 照常生效。 */
@Composable
internal fun BackArrow(modifier: Modifier = Modifier, tint: Color = tones.ink) {
    val back = LocalOnBackPressedDispatcherOwner.current
    IconAct(Icons.AutoMirrored.Outlined.ArrowBack, "返回", modifier.size(48.dp), tint) { back?.onBackPressedDispatcher?.onBackPressed() }
}

/** 页首一行：返回、可选的标题、右侧动作。 */
@Composable
internal fun TopRow(back: (() -> Unit)?, modifier: Modifier = Modifier, tint: Color = tones.ink, icon: ImageVector = Icons.AutoMirrored.Outlined.ArrowBack,
                    label: String = "返回", title: @Composable () -> Unit = {}, actions: @Composable RowScope.() -> Unit = {}) = Row(
    modifier.topBar(), verticalAlignment = Alignment.CenterVertically
) {
    if (back != null) IconAct(icon, label, tint = tint, act = back) else Spacer(Modifier.width(16.dp))
    Box(Modifier.weight(1f)) { title() }
    actions()
}

/** 用朱笔在下面画一道线来表示选中，不用色块和圆角标签。 */
@Composable
internal fun BrushTab(label: String, selected: Boolean, modifier: Modifier = Modifier, color: Color = tones.sub,
                      selectedColor: Color = tones.ink, stroke: Color = Day.fill, size: Float = 15f, act: () -> Unit) {
    val drawn = remember { Animatable(if (selected) 1f else 0f) }
    LaunchedEffect(selected) { drawn.animateTo(if (selected) 1f else 0f, tween(if (selected) 220 else 90)) }
    Box(modifier.selectable(selected, role = Role.Tab, onClick = act).defaultMinSize(minWidth = 48.dp, minHeight = 48.dp), contentAlignment = Alignment.Center) {
        Say(label, size, Modifier.drawBehind {
            brushStroke(stroke, Offset(-3.dp.toPx(), this.size.height + 3.dp.toPx()), this.size.width + 6.dp.toPx(), 2.6f, drawn.value)
        }, color = if (selected) selectedColor else color, strong = selected)
    }
}

/** 过渡中的下划线手绘线。 */
private fun DrawScope.brushStroke(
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

/** 判断用的小圆点加文字。 */
@Composable
internal fun Mark(label: String, color: Color, modifier: Modifier = Modifier, size: Float = 14f,
                  onPaper: Boolean = true, lineHeight: Float = 22f) = Row(
    modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)
) {
    val ink = color
    Box(Modifier.size(8.dp).clip(CircleShape).background(ink))
    Say(label, size, color = ink, strong = true, line = lineHeight / size)
}

/** 从下面升起的一张纸：确认删除、解释通知。 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun Paper(
    close: () -> Unit, visibleHeight: Dp = 355.dp, radius: Dp = 32.dp,
    scrim: Color = tones.scrim,
    padding: PaddingValues = PaddingValues(start = Margin, top = 32.dp, end = Margin, bottom = 28.dp),
    spacing: Dp = 14.dp, content: @Composable ColumnScope.() -> Unit
) {
    val bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    ModalBottomSheet(
        onDismissRequest = close, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        scrimColor = scrim, containerColor = tones.raised, dragHandle = null,
        shape = RoundedCornerShape(topStart = radius, topEnd = radius)
    ) {
        Column(Modifier.fillMaxWidth().heightIn(min = (visibleHeight - bottom).coerceAtLeast(0.dp))
            .verticalScroll(rememberScrollState()).padding(padding),
            verticalArrangement = Arrangement.spacedBy(spacing), content = content)
    }
}

@Composable
internal fun Gap(height: Dp) = Spacer(Modifier.height(height))

/** 列表与搜索行的记录类型实心矿物色图标（18 dp，对应画板 50—51：翻开的书/灯泡/空圈/实心圈打勾/折角纸）。
 *  [knockout] 为实底背景色时直接绘制镂空细节（零离屏开销）；为 null 时使用真实透明镂空（适配渐变深绿底）。 */
@Composable
internal fun KindIcon(
    kind: Kind,
    done: Boolean,
    tint: Color,
    knockout: Color? = null,
    modifier: Modifier = Modifier,
    size: Dp = 18.dp,
) {
    val needsOffscreen = knockout == null && (kind == Kind.note || (kind == Kind.task && done))
    val canvasModifier = modifier
        .size(size)
        .then(if (needsOffscreen) Modifier.graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen } else Modifier)
    Canvas(canvasModifier) {
        val m = this.size.minDimension / 24f
        val cutColor = knockout ?: Color.Black
        val cutBlend = if (knockout != null) BlendMode.SrcOver else BlendMode.Clear
        when (kind) {
            Kind.article -> {
                val left = Path().apply {
                    moveTo(11.2f * m, 6.0f * m)
                    cubicTo(8.6f * m, 4.3f * m, 5.4f * m, 3.7f * m, 3.0f * m, 4.1f * m)
                    cubicTo(2.4f * m, 4.2f * m, 2.0f * m, 4.7f * m, 2.0f * m, 5.3f * m)
                    lineTo(2.0f * m, 17.2f * m)
                    cubicTo(2.0f * m, 18.0f * m, 2.6f * m, 18.5f * m, 3.4f * m, 18.4f * m)
                    cubicTo(6.0f * m, 18.1f * m, 8.8f * m, 18.6f * m, 11.2f * m, 20.0f * m)
                    close()
                }
                val right = Path().apply {
                    moveTo(12.8f * m, 6.0f * m)
                    cubicTo(15.4f * m, 4.3f * m, 18.6f * m, 3.7f * m, 21.0f * m, 4.1f * m)
                    cubicTo(21.6f * m, 4.2f * m, 22.0f * m, 4.7f * m, 22.0f * m, 5.3f * m)
                    lineTo(22.0f * m, 17.2f * m)
                    cubicTo(22.0f * m, 18.0f * m, 21.4f * m, 18.5f * m, 20.6f * m, 18.4f * m)
                    cubicTo(18.0f * m, 18.1f * m, 15.2f * m, 18.6f * m, 12.8f * m, 20.0f * m)
                    close()
                }
                drawPath(left, tint)
                drawPath(right, tint)
            }
            Kind.idea -> {
                val bulb = Path().apply {
                    moveTo(8.6f * m, 16.2f * m)
                    cubicTo(8.4f * m, 13.6f * m, 5.0f * m, 12.6f * m, 5.0f * m, 8.7f * m)
                    cubicTo(5.0f * m, 4.9f * m, 8.1f * m, 1.8f * m, 12.0f * m, 1.8f * m)
                    cubicTo(15.9f * m, 1.8f * m, 19.0f * m, 4.9f * m, 19.0f * m, 8.7f * m)
                    cubicTo(19.0f * m, 12.6f * m, 15.6f * m, 13.6f * m, 15.4f * m, 16.2f * m)
                    close()
                }
                drawPath(bulb, tint)
                val base = Path().apply {
                    moveTo(9.5f * m, 18.6f * m)
                    lineTo(14.5f * m, 18.6f * m)
                    moveTo(10.7f * m, 21.7f * m)
                    lineTo(13.3f * m, 21.7f * m)
                }
                drawPath(base, tint, style = Stroke(2.0f * m, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }
            Kind.task -> {
                if (done) {
                    drawCircle(color = tint, radius = 10.0f * m)
                    val tick = Path().apply {
                        moveTo(7.5f * m, 12.3f * m)
                        lineTo(10.9f * m, 15.7f * m)
                        lineTo(16.5f * m, 8.7f * m)
                    }
                    drawPath(
                        tick,
                        cutColor,
                        style = Stroke(2.4f * m, cap = StrokeCap.Round, join = StrokeJoin.Round),
                        blendMode = cutBlend,
                    )
                } else {
                    drawCircle(color = tint, radius = 8.8f * m, style = Stroke(2.5f * m))
                }
            }
            Kind.note -> {
                val page = Path().apply {
                    moveTo(6.4f * m, 2.0f * m)
                    lineTo(14.0f * m, 2.0f * m)
                    lineTo(20.0f * m, 8.0f * m)
                    lineTo(20.0f * m, 19.6f * m)
                    cubicTo(20.0f * m, 20.9f * m, 18.9f * m, 22.0f * m, 17.6f * m, 22.0f * m)
                    lineTo(6.4f * m, 22.0f * m)
                    cubicTo(5.1f * m, 22.0f * m, 4.0f * m, 20.9f * m, 4.0f * m, 19.6f * m)
                    lineTo(4.0f * m, 4.4f * m)
                    cubicTo(4.0f * m, 3.1f * m, 5.1f * m, 2.0f * m, 6.4f * m, 2.0f * m)
                    close()
                }
                drawPath(page, tint)
                val lines = Path().apply {
                    moveTo(8.0f * m, 13.0f * m)
                    lineTo(16.0f * m, 13.0f * m)
                    moveTo(8.0f * m, 17.0f * m)
                    lineTo(13.0f * m, 17.0f * m)
                }
                drawPath(
                    lines,
                    cutColor,
                    style = Stroke(1.9f * m, cap = StrokeCap.Round, join = StrokeJoin.Round),
                    blendMode = cutBlend,
                )
                val fold = Path().apply {
                    moveTo(13.6f * m, 3.2f * m)
                    lineTo(13.6f * m, 8.2f * m)
                    lineTo(18.6f * m, 8.2f * m)
                }
                drawPath(
                    fold,
                    cutColor,
                    style = Stroke(1.5f * m, cap = StrokeCap.Round, join = StrokeJoin.Round),
                    blendMode = cutBlend,
                )
            }
        }
    }
}

/** 列表条间极淡细分割线（标题左齐，不侵入左列图标呼吸区）。 */
@Composable
internal fun ListRowDivider(color: Color, startIndent: Dp = 52.dp, endIndent: Dp = Margin) {
    Box(
        Modifier
            .fillMaxWidth()
            .padding(start = startIndent, end = endIndent)
            .height(1.dp)
            .background(color),
    )
}

/** 方案二（画板 50C / 50F）：六维微尺 + 关键摘要。
 *  左起按存储顺序画 3.5×10 dp 竖向刻条保留全维度成色，右侧只给出 1–2 个影响决策的关键结论词。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun JudgementMeterRow(
    marks: List<JudgementMark>,
    summary: List<JudgementMark>,
    goodBarColor: Color,
    fairBarColor: Color,
    warnBarColor: Color,
    positiveTextColor: Color,
    fairTextColor: Color,
    warnTextColor: Color,
    dotColor: Color,
    dimmed: Boolean = false,
    modifier: Modifier = Modifier,
) {
    if (marks.isEmpty()) return
    val barAlpha = if (dimmed) 0.72f else 1f
    val textAlpha = if (dimmed) 0.85f else 1f
    FlowRow(
        modifier = modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
        itemVerticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            horizontalArrangement = Arrangement.spacedBy(3.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            marks.forEach { mark ->
                val color = when {
                    mark.tone > 0 -> goodBarColor
                    mark.tone < 0 -> warnBarColor
                    else -> fairBarColor
                }.copy(alpha = barAlpha)
                Box(
                    Modifier
                        .width(3.5.dp)
                        .height(10.dp)
                        .clip(RoundedCornerShape(1.5.dp))
                        .background(color),
                )
            }
        }
        if (summary.isNotEmpty()) {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(5.dp),
                verticalArrangement = Arrangement.spacedBy(2.dp),
                itemVerticalAlignment = Alignment.CenterVertically,
            ) {
                summary.forEachIndexed { idx, mark ->
                    if (idx > 0) {
                        Say("·", 12f, color = dotColor, line = 18f / 12f)
                    }
                    val color = when {
                        mark.tone < 0 -> warnTextColor
                        mark.tone == 0 -> fairTextColor
                        else -> positiveTextColor
                    }.copy(alpha = textAlpha)
                    Say(mark.text, 12f, color = color, line = 18f / 12f, lines = 1)
                }
            }
        }
    }
}

/** 列表与搜索行的安静元信息行（画板 50—51）：分类去蓝、与时间同行用中点相连，按类型承载未读/提醒图标/语音/对话轮次/思考态。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun QuietMetaRow(
    meta: RowNote,
    category: String,
    dateColor: Color,
    attentionColor: Color,
    fairColor: Color,
    goodColor: Color,
    dotColor: Color,
    unread: Boolean = false,
    taskState: TaskVisualState? = null,
    voiceDurationLabel: String = "",
    discussionRounds: Int = 0,
    isThinking: Boolean = false,
    imageCount: Int = 0,
    localOnly: Boolean = false,
    modifier: Modifier = Modifier,
) {
    val hasAny = unread || category.isNotBlank() || meta.text.isNotBlank() ||
        voiceDurationLabel.isNotBlank() || discussionRounds > 0 || isThinking || imageCount > 0 || localOnly
    if (!hasAny) return

    val metaColor = when {
        meta.attention -> attentionColor
        taskState == TaskVisualState.Proposed -> fairColor
        taskState == TaskVisualState.Scheduled -> goodColor
        else -> dateColor
    }
    val leadingIconRes: Int? = when (taskState) {
        TaskVisualState.Overdue -> R.drawable.fubiao_history
        TaskVisualState.Scheduled, TaskVisualState.Proposed -> R.drawable.fubiao_bell
        else -> null
    }

    var emitted = false
    @Composable
    fun Sep() {
        if (emitted) Say("·", 12f, color = dotColor, line = 18f / 12f)
        emitted = true
    }

    FlowRow(
        modifier = modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(5.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
        itemVerticalAlignment = Alignment.CenterVertically,
    ) {
        if (unread) {
            Sep()
            Say("未读", 12f, color = goodColor, strong = true, line = 18f / 12f, lines = 1)
        }
        if (category.isNotBlank()) {
            Sep()
            Say(category, 12f, color = dateColor, line = 18f / 12f, lines = 1)
        }
        if (voiceDurationLabel.isNotBlank() && taskState == null) {
            Sep()
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                Icon(painterResource(R.drawable.sunset_mic), null, Modifier.size(11.5.dp), tint = dateColor)
                Say(voiceDurationLabel, 12f, color = dateColor, line = 18f / 12f, lines = 1)
            }
        }
        if (meta.text.isNotBlank()) {
            Sep()
            if (leadingIconRes != null) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Icon(painterResource(leadingIconRes), null, Modifier.size(12.dp), tint = metaColor)
                    Say(meta.text, 12f, color = metaColor, line = 18f / 12f)
                }
            } else {
                Say(meta.text, 12f, color = metaColor, line = 18f / 12f)
            }
        }
        if (discussionRounds > 0 && taskState == null) {
            Sep()
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                Icon(painterResource(R.drawable.sunset_chat), null, Modifier.size(11.5.dp), tint = goodColor)
                Say("聊过 $discussionRounds 轮", 12f, color = goodColor, line = 18f / 12f, lines = 1)
            }
        }
        if (isThinking) {
            Sep()
            Say("思考中…", 12f, color = fairColor, line = 18f / 12f, lines = 1)
        }
        if (imageCount > 0) {
            Sep()
            Say("$imageCount 张图", 12f, color = dateColor, line = 18f / 12f, lines = 1)
        }
        if (localOnly && "仅存本机" !in meta.text) {
            Sep()
            Say("仅本机", 12f, color = dateColor, line = 18f / 12f, lines = 1)
        }
    }
}

/** 笔记带 PDF/文件附件时的素墨微囊（无描边，仅柔和纸底，严格遵循无单边圆角边框规范）。 */
@Composable
internal fun FileAttachmentChip(
    filename: String,
    fileCount: Int,
    bgColor: Color,
    inkColor: Color,
    modifier: Modifier = Modifier,
) {
    if (filename.isBlank()) return
    val label = if (fileCount > 1) "$filename +${fileCount - 1}" else filename
    Row(
        modifier
            .clip(RoundedCornerShape(6.dp))
            .background(bgColor)
            .padding(horizontal = 7.dp, vertical = 2.5.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Icon(painterResource(R.drawable.fubiao_attach), null, Modifier.size(11.dp), tint = inkColor)
        Say(label, 11.5f, Modifier.widthIn(max = 190.dp), color = inkColor, line = 16f / 11.5f, lines = 1)
    }
}

/** 待办建议时间行右侧的就地「确认」微动作（无单边边框，保留 48 dp 最小触控高度）。 */
@Composable
internal fun InlineConfirmChip(
    enabled: Boolean,
    bgColor: Color,
    inkColor: Color,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val source = remember { MutableInteractionSource() }
    Box(
        modifier
            .pressFeedback(source, enabled)
            .defaultMinSize(minWidth = 48.dp, minHeight = 36.dp)
            .clickable(source, null, enabled = enabled, role = Role.Button, onClickLabel = "确认提醒时间", onClick = onClick),
        contentAlignment = Alignment.CenterEnd,
    ) {
        Box(
            Modifier
                .clip(RoundedCornerShape(10.dp))
                .background(bgColor)
                .padding(horizontal = 10.dp, vertical = 3.dp),
            contentAlignment = Alignment.Center,
        ) {
            Say("确认", 12f, color = if (enabled) inkColor else inkColor.copy(alpha = 0.45f), strong = true, line = 16f / 12f, lines = 1)
        }
    }
}

private val RowThumbCache = LruCache<String, Bitmap>(48)

/** 笔记右侧 46 dp 圆角缩略图（多图右下角轻标张数，后台异步解码加内存缓存，滚动零卡顿）。 */
@Composable
internal fun NoteThumbBox(
    attachmentId: String,
    imageCount: Int,
    store: Store,
    network: Network,
    canFetchRemote: Boolean,
    bgColor: Color,
    strokeColor: Color,
    iconTint: Color,
    badgeBg: Color,
    badgeInk: Color,
    modifier: Modifier = Modifier,
    size: Dp = 46.dp,
) {
    if (attachmentId.isBlank()) return
    val cached = remember(attachmentId) { RowThumbCache.get(attachmentId) }
    val bitmap by produceState(initialValue = cached, attachmentId, canFetchRemote) {
        if (value != null) return@produceState
        val decoded = withContext(Dispatchers.IO) {
            val local = store.attachment(attachmentId)
            val target = when {
                local.isFile -> local
                canFetchRemote -> runCatching { network.downloadThumbnail(attachmentId) }.getOrNull()
                else -> null
            }
            target?.let { MediaImport.decodeThumb(it, 160) }
        }
        if (decoded != null) {
            RowThumbCache.put(attachmentId, decoded)
            value = decoded
        }
    }
    val shape = RoundedCornerShape(8.dp)
    Box(
        modifier
            .size(size)
            .clip(shape)
            .background(bgColor)
            .border(1.dp, strokeColor, shape),
        contentAlignment = Alignment.Center,
    ) {
        val bmp = bitmap
        if (bmp != null) {
            Image(
                bitmap = bmp.asImageBitmap(),
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
            )
        } else {
            Icon(painterResource(R.drawable.fubiao_image), null, Modifier.size(18.dp), tint = iconTint)
        }
        if (imageCount > 1) {
            Box(
                Modifier
                    .align(Alignment.BottomEnd)
                    .padding(3.dp)
                    .clip(RoundedCornerShape(4.dp))
                    .background(badgeBg)
                    .padding(horizontal = 4.dp, vertical = 0.5.dp),
                contentAlignment = Alignment.Center,
            ) {
                Say(imageCount.toString(), 9.5f, color = badgeInk, strong = true, line = 12f / 9.5f, lines = 1)
            }
        }
    }
}
