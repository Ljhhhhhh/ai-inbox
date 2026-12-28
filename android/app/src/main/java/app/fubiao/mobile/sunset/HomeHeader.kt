package app.fubiao.mobile.sunset

import android.view.HapticFeedbackConstants
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.PagerState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.fubiao.mobile.R
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneId

/** 有要紧事时纸面上沿基准高度（按状态栏 36 dp 算），无要紧事时缩矮至 206 dp。 */
internal val SeaPaperTopTallDp = 291.dp
internal val SeaPaperTopQuietDp = 206.dp
internal val SeaTopBarHeightDp = 52.dp
internal val SeaPaperRadiusDp = 26.dp

private val SeaQuietBaselineWidthDp = 347.dp
private const val SeaTowerSpireDesignY = 144.5f

/**
 * 矮海面（今天无提醒）纸面上沿基准高度：
 * - 在 347 dp 基准屏宽下严格等于 206 dp（状态栏高于 36 dp 时顺移）；
 * - 在更宽屏幕上按灯塔高度增幅同步补偿，避免灯塔塔顶上移压到顶栏右上角搜索图标。
 */
internal fun quietPaperTopDp(screenWidth: Dp, statusTop: Dp): Dp {
    val widthRise = (screenWidth - SeaQuietBaselineWidthDp).coerceAtLeast(0.dp) *
        ((SeaPaperTopDesignY - SeaTowerSpireDesignY) / SeaPaths.Width)
    return SeaPaperTopQuietDp + widthRise + (statusTop - 36.dp).coerceAtLeast(0.dp)
}

/** 固定顶栏：左「浮标」记号与标题，右搜索、设置；收起后底色渐变回 paper（仅内部订阅过线状态，不连累首页重组）。 */
@Composable
internal fun HomeTopBar(
    collapse: SeaCollapseState,
    enabled: Boolean,
    onOpenSearch: () -> Unit,
    onOpenSettings: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = tones
    val collapsed by remember(collapse) { derivedStateOf { collapse.progress >= 0.85f } }
    val topSafe = WindowInsets.statusBars.union(WindowInsets.displayCutout)
        .only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)
    val contentColor = if (collapsed) c.ink else c.onSky

    Row(
        modifier
            .fillMaxWidth()
            .drawBehind {
                val a = seaTopBarPaperAlpha(collapse.progress)
                if (a > 0.001f) drawRect(c.paper, alpha = a)
            }
            .windowInsetsPadding(topSafe)
            .height(SeaTopBarHeightDp)
            .padding(start = 20.dp, end = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        FubiaoMark(
            line = contentColor,
            body = c.rust,
            modifier = Modifier.size(28.dp),
        )
        Spacer(Modifier.width(8.dp))
        Text(
            text = "浮标",
            modifier = Modifier.weight(1f),
            style = sayStyle(19f, contentColor, line = 26f / 19f).copy(fontWeight = FontWeight.SemiBold),
            maxLines = 1,
        )
        Box(
            Modifier
                .size(48.dp)
                .clip(CircleShape)
                .tideClick(enabled = enabled, action = onOpenSearch)
                .semantics { contentDescription = "搜索与索问" },
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.Outlined.Search, null, Modifier.size(22.dp), tint = contentColor)
        }
        Box(
            Modifier
                .size(48.dp)
                .clip(CircleShape)
                .tideClick(enabled = enabled, action = onOpenSettings)
                .semantics { contentDescription = "设置" },
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.Outlined.Settings, null, Modifier.size(22.dp), tint = contentColor)
        }
    }
}

/** 浮标记号，形状同启动图标；圆环和水波跟着天色/纸面换色。坐标是图标的 1024 网格，取中间 660。 */
@Composable
internal fun FubiaoMark(
    line: Color,
    body: Color,
    modifier: Modifier = Modifier,
) = Canvas(modifier) {
    fun path(data: String) = PathParser().parsePathString(data).toPath()
    scale(size.minDimension / 660f, pivot = Offset.Zero) {
        translate(-182f, -165f) {
            clipPath(path("M0,0 L1024,0 L1024,589 L800,589 Q704,561 608,589 T416,589 T224,589 L0,589 Z")) {
                rotate(8f, pivot = Offset(512f, 608f)) {
                    drawCircle(line, radius = 46f, center = Offset(512f, 282f), style = Stroke(32f))
                    drawRoundRect(line, Offset(478f, 328f), Size(68f, 48f), CornerRadius(14f))
                    clipPath(path("M332,650 L378,430 C386,392 416,368 456,368 L568,368 C608,368 638,392 646,430 L692,650 Z")) {
                        drawRect(body, Offset(320f, 364f), Size(384f, 296f))
                        drawRect(Color.White, Offset(320f, 476f), Size(384f, 71f))
                    }
                }
            }
            drawPath(path("M224,640 Q320,612 416,640 T608,640 T800,640"), line, style = Stroke(62f, cap = StrokeCap.Round))
            drawPath(path("M322,746 Q417,724 512,746 T702,746"), line, style = Stroke(48f, cap = StrokeCap.Round))
        }
    }
}

/**
 * 海面上的文字与动作区：左边距 20 dp，最宽不碰日头（右沿 ≤ 屏宽 55%）。
 * 收起时时间和标题落进列表第一行（落不进时整块在前 60% 行程淡完）；完成/撤销按 560 ms 规格过渡。
 */
@Composable
internal fun HomeSeaHeadline(
    headline: SeaHeadline,
    welcomeMode: Boolean,
    now: Instant,
    zone: ZoneId,
    collapse: SeaCollapseState,
    listening: Boolean,
    maxContentWidth: Dp,
    busy: Boolean,
    reduceMotion: Boolean,
    onOpenDetail: (String) -> Unit,
    onOpenTodos: () -> Unit,
    onComplete: (JSONObject) -> Unit,
    onConfirmProposed: (JSONObject, String, String) -> Unit,
    onReschedule: (JSONObject) -> Unit,
    onUndoJustDone: () -> Unit,
    geometry: SeaAnchors,
    modifier: Modifier = Modifier,
    onMore: (String, Rect?) -> Unit = { _, _ -> },
) {
    val c = tones
    val density = LocalDensity.current
    val interactive by remember(collapse, listening) {
        derivedStateOf { !collapse.collapsed && collapse.progress < 0.5f && !listening }
    }
    // 能落进列表时各部分各自进出；否则整块在前 60% 行程淡完。只在图层阶段读。
    fun part(channel: Int, rise: Boolean = false) = Modifier.graphicsLayer {
        if (!collapse.shared) return@graphicsLayer
        val value = collapse.pose()[channel].coerceIn(0f, 1f)
        alpha = value
        if (rise && collapse.leg?.collapsing == false) translationY = (1f - value) * 6.dp.toPx()
    }
    // 时间和标题飞行时由飞行层画，停在列表里时不画。
    val words = Modifier.graphicsLayer {
        alpha = if (collapse.seaWordsShown) 1f else 0f
    }
    val oldShiftPx = with(density) { TideMotion.CompleteOldShiftDp.dp.toPx().toInt() }
    val newShiftPx = with(density) { TideMotion.CompleteNewShiftDp.dp.toPx().toInt() }

    val stateKey = if (welcomeMode) "welcome" else "${headline.kind}:${headline.recordId}:${headline.label}:${headline.timeText}"

    Box(
        modifier
            .onGloballyPositioned { geometry.seaAnchor = it }
            .widthIn(max = maxContentWidth)
            .fillMaxWidth()
            .graphicsLayer {
                alpha = if (collapse.shared) 1f else seaHeadlineAlpha(collapse.progress)
                translationY = -collapse.collapsePx * 0.16f
            }
            .onGloballyPositioned { geometry.seaInner = it }
            // 收起停稳后海面这份不画、点不到、读屏也读不到，只剩列表那一份。
            .placedWhen { collapse.seaPlaced }
    ) {
        AnimatedContent(
            targetState = stateKey to (welcomeMode to headline),
            contentKey = { it.first },
            transitionSpec = {
                val tx = if (reduceMotion) {
                    fadeIn(tween(0)) togetherWith fadeOut(tween(0))
                } else {
                    (fadeIn(tween(TideMotion.CompleteNewInDurationMs, delayMillis = TideMotion.CompleteNewInDelayMs, easing = EaseOut)) +
                        slideInVertically(tween(TideMotion.CompleteNewInDurationMs, delayMillis = TideMotion.CompleteNewInDelayMs, easing = EaseOut)) { newShiftPx }) togetherWith
                        (fadeOut(tween(TideMotion.CompleteOldOutMs, easing = EaseOut)) +
                            slideOutVertically(tween(TideMotion.CompleteOldOutMs, easing = EaseOut)) { oldShiftPx })
                }
                tx using SizeTransform(clip = false)
            },
            label = "sea-headline",
        ) { (_, pair) ->
            val (isWelcome, shown) = pair
            when {
                isWelcome -> {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Say(seaDateLabel(now, zone), 12.5f, color = c.onSkyTeal, strong = true, lines = 1, line = 18f / 12.5f)
                        Text(
                            text = "你好，\n欢迎用浮标",
                            modifier = Modifier.semantics { heading() },
                            style = sayStyle(23f, c.onSky, line = 33f / 23f).copy(fontWeight = FontWeight.SemiBold),
                        )
                    }
                }
                shown.kind == SeaHeadlineKind.Quiet -> {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Say(shown.label, 12.5f, color = c.onSkyTeal, strong = true, lines = 1, line = 18f / 12.5f)
                        Text(
                            text = "今天没有\n要提醒的事",
                            modifier = Modifier.semantics { heading() },
                            style = sayStyle(23f, c.onSky, line = 33f / 23f).copy(fontWeight = FontWeight.SemiBold),
                        )
                    }
                }
                shown.kind == SeaHeadlineKind.JustDone -> {
                    val checkProgress = remember(shown.recordId) { Animatable(if (reduceMotion) 1f else 0f) }
                    LaunchedEffect(shown.recordId, reduceMotion) {
                        if (reduceMotion) checkProgress.snapTo(1f)
                        else {
                            checkProgress.snapTo(0f)
                            delay(TideMotion.CompleteNewInDelayMs.toLong())
                            checkProgress.animateTo(1f, tween(TideMotion.CompleteCheckStrokeMs, easing = EaseOut))
                        }
                    }
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Box(
                                Modifier
                                    .size(22.dp)
                                    .clip(CircleShape)
                                    .background(c.fill),
                                contentAlignment = Alignment.Center,
                            ) {
                                Canvas(Modifier.size(13.dp)) {
                                    val p = checkProgress.value.coerceIn(0f, 1f)
                                    val p0 = Offset(size.width * 0.14f, size.height * 0.52f)
                                    val p1 = Offset(size.width * 0.42f, size.height * 0.80f)
                                    val p2 = Offset(size.width * 0.86f, size.height * 0.24f)
                                    val stroke = Stroke(width = 2.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round)
                                    val path = Path().apply {
                                        moveTo(p0.x, p0.y)
                                        if (p <= 0.45f) {
                                            val t = p / 0.45f
                                            lineTo(p0.x + (p1.x - p0.x) * t, p0.y + (p1.y - p0.y) * t)
                                        } else {
                                            lineTo(p1.x, p1.y)
                                            val t = (p - 0.45f) / 0.55f
                                            lineTo(p1.x + (p2.x - p1.x) * t, p1.y + (p2.y - p1.y) * t)
                                        }
                                    }
                                    drawPath(path, c.onFill, style = stroke)
                                }
                            }
                            Say(shown.label, 13.5f, color = c.onSkyTeal, strong = true, lines = 1, line = 20f / 13.5f)
                        }
                        Text(
                            text = "今天的提醒\n都完成了",
                            modifier = Modifier.semantics { heading() },
                            style = sayStyle(23f, c.onSky, line = 33f / 23f).copy(fontWeight = FontWeight.SemiBold),
                        )
                        Row(
                            Modifier
                                .offset(x = (-8).dp)
                                .clip(RoundedCornerShape(12.dp))
                                .tideClick(enabled = interactive && !busy, action = onUndoJustDone)
                                .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                                .padding(horizontal = 8.dp, vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Icon(painterResource(R.drawable.fubiao_history), null, Modifier.size(16.dp), tint = c.onSkyTeal)
                            Say("撤销完成", 15f, color = if (interactive && !busy) c.onSkyTeal else c.sub, strong = true, line = 22f / 15f)
                        }
                    }
                }
                else -> {
                    val rec = shown.record
                    val labelColor = if (shown.due) c.onSkyDue else c.onSkyTeal
                    Column(verticalArrangement = Arrangement.spacedBy(0.dp)) {
                        // 小标签 + 「还有 N 条」：1.0 字号下 48 dp 热区底齐不碰鸟；大字号下自动折行，首行无需顶部空白
                        val largeFont = LocalDensity.current.fontScale > 1.25f
                        @OptIn(ExperimentalLayoutApi::class)
                        FlowRow(
                            modifier = part(SeaCh.LABEL).heightIn(min = if (shown.moreCount > 0 && !largeFont) 48.dp else 24.dp),
                            horizontalArrangement = Arrangement.spacedBy(2.dp),
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                            itemVerticalAlignment = if (largeFont) Alignment.CenterVertically else Alignment.Bottom,
                        ) {
                            Row(
                                Modifier.padding(bottom = if (shown.moreCount > 0 && !largeFont) 6.dp else 0.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                            ) {
                                Icon(painterResource(R.drawable.fubiao_bell), null, Modifier.size(13.5.dp), tint = labelColor)
                                Say(shown.label, 12.5f, color = labelColor, strong = true, lines = 1, line = 18f / 12.5f)
                            }
                            if (shown.moreCount > 0) {
                                Box(
                                    Modifier
                                        .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                                        .clip(RoundedCornerShape(10.dp))
                                        .tideClick(enabled = interactive, action = onOpenTodos)
                                        .padding(start = 4.dp, end = 4.dp, bottom = if (largeFont) 0.dp else 6.dp),
                                    contentAlignment = if (largeFont) Alignment.CenterStart else Alignment.BottomStart,
                                ) {
                                    Say(
                                        "还有 ${shown.moreCount} 条",
                                        12.5f,
                                        color = c.onSkyLink,
                                        strong = true,
                                        lines = 1,
                                        line = 18f / 12.5f,
                                    )
                                }
                            }
                        }

                        // 整块时间 + 标题可点，进待办详情；按住就地浮起长按菜单
                        val heroAnchorRef = remember { arrayOfNulls<Rect>(1) }
                        Column(
                            Modifier
                                .fillMaxWidth()
                                .onGloballyPositioned { heroAnchorRef[0] = it.boundsInRoot() }
                                .clip(RoundedCornerShape(4.dp)) // 再大会裁到标题首字的左下角
                                .tideClick(
                                    enabled = interactive && shown.recordId.isNotBlank(),
                                    onLong = { onMore(shown.recordId, heroAnchorRef[0]) },
                                ) {
                                    onOpenDetail(shown.recordId)
                                },
                        ) {
                            if (shown.timeText.isNotBlank()) {
                                Num(
                                    text = shown.timeText,
                                    size = 48f,
                                    modifier = geometry.seaTimeModifier.then(words),
                                    color = c.onSky,
                                    weight = FontWeight.Medium,
                                    letterSpacing = -1.4f,
                                    lineHeight = 48f,
                                    onLayout = { geometry.seaTime.layout = it },
                                )
                            }
                            Text(
                                text = shown.title,
                                modifier = geometry.seaTitleModifier.then(words),
                                style = sayStyle(17f, c.onSky, line = 24f / 17f).copy(fontWeight = FontWeight.SemiBold),
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                                onTextLayout = { geometry.seaTitle.layout = it },
                            )
                        }

                        // 操作行：主胶囊 + 「改时间」
                        if (rec != null) {
                            @OptIn(ExperimentalLayoutApi::class)
                            FlowRow(
                                modifier = Modifier.padding(top = 2.dp),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalArrangement = Arrangement.spacedBy(2.dp),
                                itemVerticalAlignment = Alignment.CenterVertically,
                            ) {
                                if (SeaHeadlineAction.ConfirmProposed in shown.actions) {
                                    Box(part(SeaCh.PILL, rise = true)) {
                                        SeaPrimaryPill(
                                            label = "按这个时间提醒",
                                            icon = R.drawable.sunset_tick,
                                            enabled = interactive && !busy,
                                            onClick = { onConfirmProposed(rec, shown.proposedAt, shown.proposedZone) },
                                        )
                                    }
                                } else if (SeaHeadlineAction.Complete in shown.actions) {
                                    Box(part(SeaCh.PILL, rise = true)) {
                                        SeaPrimaryPill(
                                            label = "完成",
                                            icon = R.drawable.sunset_tick,
                                            enabled = interactive && !busy,
                                            onClick = { onComplete(rec) },
                                        )
                                    }
                                }
                                if (SeaHeadlineAction.Reschedule in shown.actions) {
                                    Box(part(SeaCh.GHOST, rise = true)) {
                                        SeaGhostAction(
                                            label = "改时间",
                                            enabled = interactive && !busy,
                                            onClick = { onReschedule(rec) },
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SeaPrimaryPill(
    label: String,
    icon: Int,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    val c = tones
    Row(
        Modifier
            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
            .padding(vertical = 4.dp)
            .clip(CircleShape)
            .tideClick(
                enabled = enabled,
                base = if (enabled) c.fill else c.field,
                pressed = if (enabled) c.fillPressed else null,
                action = onClick,
            )
            .heightIn(min = 40.dp)
            .padding(horizontal = 14.dp, vertical = 7.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(painterResource(icon), null, Modifier.size(16.dp), tint = if (enabled) c.onFill else c.sub)
        Say(label, 14.5f, color = if (enabled) c.onFill else c.sub, strong = true, lines = 1, line = 20f / 14.5f)
    }
}

@Composable
private fun SeaGhostAction(
    label: String,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    val c = tones
    Row(
        Modifier
            .clip(CircleShape)
            .tideClick(enabled = enabled, action = onClick)
            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
            .padding(horizontal = 8.dp, vertical = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(5.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        SeaClockIcon(color = c.onSkyLink, modifier = Modifier.size(15.dp))
        Say(label, 14f, color = c.onSkyLink, strong = true, lines = 1, line = 20f / 14f)
    }
}

/** 普通表盘时钟图标（用于「改时间」，与「撤销完成」的回转箭头区分开）。 */
@Composable
private fun SeaClockIcon(color: Color, modifier: Modifier = Modifier) = Canvas(modifier) {
    val stroke = Stroke(width = 1.4.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round)
    val r = size.minDimension * 0.42f
    drawCircle(color = color, radius = r, center = center, style = stroke)
    drawLine(color = color, start = center, end = Offset(center.x, center.y - r * 0.56f), strokeWidth = stroke.width, cap = StrokeCap.Round)
    drawLine(color = color, start = center, end = Offset(center.x + r * 0.46f, center.y + r * 0.14f), strokeWidth = stroke.width, cap = StrokeCap.Round)
}

/**
 * 纸面顶部的类型行：「最近收下、阅读、想法、待办、笔记」，17 sp。
 * 当前项 ink SemiBold，下面一道 20×5 dp 的两折波浪小潮线（teal，线宽 2.5），只在绘制阶段读翻页偏移。
 */
@Composable
internal fun HomeTypeTabs(
    pagerState: PagerState,
    tabsScroll: ScrollState,
    enabled: Boolean,
    modifier: Modifier = Modifier,
) {
    val c = tones
    val scope = rememberCoroutineScope()
    val tabs = LibraryTab.entries
    val tabCenters = remember { FloatArray(tabs.size) }
    val tabWidths = remember { FloatArray(tabs.size) }
    val wavePath = remember { Path() }

    LaunchedEffect(pagerState.settledPage) {
        val viewport = snapshotFlow { tabsScroll.viewportSize }.first { it > 0 }
        val idx = pagerState.settledPage.coerceIn(0, tabs.lastIndex)
        val cx = tabCenters[idx]
        val w = tabWidths[idx]
        if (w > 0f) {
            val left = (cx - w / 2f).toInt()
            val right = (cx + w / 2f).toInt()
            if (left < tabsScroll.value) tabsScroll.animateScrollTo(left.coerceAtLeast(0))
            else if (right > tabsScroll.value + viewport) tabsScroll.animateScrollTo((right - viewport).coerceAtLeast(0))
        }
    }

    Box(
        modifier
            .fillMaxWidth()
            .drawWithContent {
                drawContent()
                if (tabsScroll.canScrollForward) {
                    val fadeW = 18.dp.toPx()
                    drawRect(
                        Brush.horizontalGradient(
                            0f to c.paper.copy(alpha = 0f),
                            1f to c.paper,
                            startX = size.width - fadeW,
                            endX = size.width,
                        ),
                        topLeft = Offset(size.width - fadeW, 0f),
                        size = Size(fadeW, size.height),
                    )
                }
            }
    ) {
        Box(
            Modifier
                .fillMaxWidth()
                .horizontalScroll(tabsScroll)
                .padding(horizontal = 12.dp)
                .drawBehind {
                    val pos = (pagerState.currentPage + pagerState.currentPageOffsetFraction)
                        .coerceIn(0f, (tabs.lastIndex).toFloat())
                    val leftIdx = pos.toInt().coerceIn(0, tabs.lastIndex)
                    val rightIdx = (leftIdx + 1).coerceIn(0, tabs.lastIndex)
                    val frac = pos - leftIdx
                    val cx = tabCenters[leftIdx] + (tabCenters[rightIdx] - tabCenters[leftIdx]) * frac
                    if (cx <= 0f) return@drawBehind
                    val waveW = 20.dp.toPx()
                    val waveH = 5.dp.toPx()
                    val startX = cx - waveW / 2f
                    val midY = size.height - 6.dp.toPx()
                    wavePath.reset()
                    wavePath.moveTo(startX, midY)
                    wavePath.quadraticTo(startX + waveW * 0.25f, midY - waveH, startX + waveW * 0.5f, midY)
                    wavePath.quadraticTo(startX + waveW * 0.75f, midY + waveH, startX + waveW, midY)
                    drawPath(
                        path = wavePath,
                        color = c.teal,
                        style = Stroke(width = 2.5.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round),
                    )
                }
        ) {
            Row(
                Modifier.selectableGroup(),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                tabs.forEachIndexed { index, tab ->
                    val selected = pagerState.settledPage == index
                    val displayLabel = if (tab == LibraryTab.All) "最近收下" else tab.label
                    Box(
                        Modifier
                            .onGloballyPositioned { coords ->
                                tabWidths[index] = coords.size.width.toFloat()
                                tabCenters[index] = coords.positionInParent().x + coords.size.width / 2f
                            }
                            .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                            .clip(RoundedCornerShape(12.dp))
                            .selectable(
                                selected = selected,
                                enabled = enabled,
                                role = Role.Tab,
                            ) {
                                scope.launch {
                                    if (motionOff()) pagerState.scrollToPage(index)
                                    else pagerState.animateScrollToPage(index)
                                }
                            }
                            .padding(horizontal = 8.dp, vertical = 8.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = displayLabel,
                            style = sayStyle(
                                size = 17f,
                                color = if (selected) c.ink else c.sub,
                                line = 24f / 17f,
                            ).copy(fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal),
                            maxLines = 1,
                        )
                    }
                }
            }
        }
    }
}

/** 数据未读完时的冷启动占位：先画海景与空纸面，超过 300 ms 再出三行骨架，不闪白。 */
@Composable
internal fun HomeLoadingPlaceholder() {
    val c = tones
    var showSkeleton by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        delay(300)
        showSkeleton = true
    }
    BoxWithConstraints(Modifier.fillMaxSize().background(c.paper)) {
        val statusTop = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
        val paperTop = SeaPaperTopTallDp + (statusTop - 36.dp).coerceAtLeast(0.dp)
        val nightVal = if (c.dark) 1f else 0f
        SeaScene(
            modifier = Modifier
                .fillMaxWidth()
                .height(seaHeightForPaperTop(paperTop, maxWidth)),
            look = remember(nightVal) { SeaLook(night = { nightVal }) },
        )
        Column(
            Modifier
                .fillMaxSize()
                .padding(top = paperTop)
                .clip(RoundedCornerShape(topStart = SeaPaperRadiusDp, topEnd = SeaPaperRadiusDp))
                .background(c.paper)
                .padding(horizontal = 20.dp, vertical = 22.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp),
        ) {
            if (showSkeleton) {
                val widths = listOf(0.58f to 0.36f, 0.48f to 0.28f, 0.34f to 0.50f)
                widths.forEach { (titleFrac, subFrac) ->
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(Modifier.size(44.dp).clip(RoundedCornerShape(14.dp)).background(c.field))
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(Modifier.fillMaxWidth(titleFrac).height(14.dp).clip(RoundedCornerShape(7.dp)).background(c.field))
                            Box(Modifier.fillMaxWidth(subFrac).height(10.dp).clip(RoundedCornerShape(5.dp)).background(c.line))
                        }
                    }
                }
            }
        }
    }
}
