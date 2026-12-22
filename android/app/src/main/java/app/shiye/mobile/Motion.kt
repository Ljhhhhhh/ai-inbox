package app.shiye.mobile

import androidx.compose.animation.*
import androidx.compose.animation.core.*
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.MotionDurationScale
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onPlaced
import androidx.compose.ui.layout.positionInParent
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.launch

internal const val SectionLayer = "sections"
internal fun String.isSection() = this == "inbox" || this == "review" || this == "archive"
internal fun pageLayer(route: String) = if (route.isSection()) SectionLayer else route

// All top-level destinations share one AnimatedContent slot. Disposing the previous
// section before drawing its replacement also handles a second tap mid-animation.
@Composable
internal fun PageSurface(route: String, active: Boolean, content: @Composable () -> Unit) {
    val section = route.isSection()
    var previous by remember { mutableStateOf(route) }
    val progress = remember(route) { Animatable(if (section && previous != route) 0f else 1f) }
    LaunchedEffect(route) {
        previous = route
        if (progress.value < 1f) progress.animateTo(1f, tween(FeedbackMillis, easing = LinearOutSlowInEasing))
    }
    key(route) {
        Box(Modifier.fillMaxSize().pageInput(active).graphicsLayer {
            alpha = .76f + .24f * progress.value
            translationY = (1f - progress.value) * 8.dp.toPx()
        }) { content() }
    }
}

internal const val FeedbackMillis = 160
internal const val ExpandMillis = 220
internal const val FoldMillis = 200

internal enum class PageMotion { OpenCapture, CloseCapture, Forward, Back }

internal fun pageMotion(from: String, to: String, back: Boolean): PageMotion = when {
    to == "capture" || to == "voice" -> PageMotion.OpenCapture
    from == "capture" || from == "voice" -> PageMotion.CloseCapture
    back -> PageMotion.Back
    else -> PageMotion.Forward
}

internal fun pageTransition(motion: PageMotion): ContentTransform {
    val enter = fadeIn(tween(170, delayMillis = 65, easing = LinearOutSlowInEasing))
    val exit = fadeOut(tween(95, easing = FastOutLinearInEasing))
    val (incoming, outgoing) = when (motion) {
        PageMotion.OpenCapture -> (enter + slideInVertically(tween(280, easing = LinearOutSlowInEasing)) { it / 9 }) to exit
        PageMotion.CloseCapture -> enter to (fadeOut(tween(160)) + slideOutVertically(tween(180)) { it / 10 })
        PageMotion.Forward, PageMotion.Back -> {
            val sign = if (motion == PageMotion.Forward) 1 else -1
            (enter + slideInHorizontally(tween(260, easing = LinearOutSlowInEasing)) { sign * it / 8 }) to
                (exit + slideOutHorizontally(tween(160)) { -sign * it / 14 })
        }
    }
    return ContentTransform(incoming, outgoing, sizeTransform = null)
}

// AnimatedContent keeps the outgoing page composed until its exit finishes.
internal fun Modifier.pageInput(active: Boolean): Modifier = if (active) this else
    clearAndSetSemantics {}.pointerInput(Unit) {
        awaitPointerEventScope {
            while (true) awaitPointerEvent(PointerEventPass.Initial).changes.forEach { it.consume() }
        }
    }

@Composable
internal fun Modifier.pressFeedback(source: MutableInteractionSource, enabled: Boolean): Modifier {
    val pressed by source.collectIsPressedAsState()
    val scale by animateFloatAsState(
        if (enabled && pressed) .978f else 1f,
        if (pressed) tween(80, easing = LinearOutSlowInEasing) else spring(dampingRatio = .85f, stiffness = 650f),
        label = "press"
    )
    return graphicsLayer { scaleX = scale; scaleY = scale }
}

@Composable
internal fun PressScale(modifier: Modifier = Modifier, action: () -> Unit, content: @Composable () -> Unit) {
    val source = remember { MutableInteractionSource() }
    Box(modifier.pressFeedback(source, true)
        .clickable(source, LocalIndication.current, role = Role.Button, onClick = action)) { content() }
}

@Composable
internal fun Reveal(visible: Boolean, content: @Composable ColumnScope.() -> Unit) {
    AnimatedVisibility(visible,
        enter = expandVertically(tween(ExpandMillis), expandFrom = Alignment.Top) + fadeIn(tween(FeedbackMillis)),
        exit = shrinkVertically(tween(FeedbackMillis), shrinkTowards = Alignment.Top) + fadeOut(tween(100))
    ) {
        Column(Modifier.pageInput(visible), verticalArrangement = Arrangement.spacedBy(12.dp), content = content)
    }
}

@Composable
internal fun BusyIndicator(visible: Boolean) {
    AnimatedVisibility(visible, enter = fadeIn(tween(120)) + expandHorizontally(tween(FeedbackMillis)),
        exit = fadeOut(tween(90)) + shrinkHorizontally(tween(120))) {
        CircularProgressIndicator(Modifier.padding(end = 8.dp).size(16.dp), strokeWidth = 2.dp)
    }
}

/** 收录成功时 logo 折角翻一次，约 200 ms。系统关闭动画时直接跳过。 */
internal suspend fun foldOnce(fold: Animatable<Float, AnimationVector1D>) {
    if (currentCoroutineContext()[MotionDurationScale]?.scaleFactor == 0f) return
    fold.snapTo(0f)
    fold.animateTo(1f, tween(FoldMillis * 2 / 5, easing = LinearOutSlowInEasing))
    fold.animateTo(0f, tween(FoldMillis * 3 / 5, easing = FastOutSlowInEasing))
}

internal data class FilterTab(val key: String, val label: String, val kind: Kind? = null)

/** 一行筛选标签，选中项下方的松绿短线会滑到新位置。 */
@Composable
internal fun FilterTabs(entries: List<FilterTab>, selected: String, select: (String) -> Unit) {
    val colors = ShiyePalette
    val indicator = colors.pine
    // 每个标签在行内的左边界和宽度，布局后才知道。
    val spans = remember { mutableStateMapOf<String, Pair<Float, Float>>() }
    val center = remember { Animatable(0f) }
    val width = remember { Animatable(0f) }
    val target = spans[selected]
    val snug = cramped()
    val inset = if (snug) 3.dp else 7.dp
    val slack = with(LocalDensity.current) { (inset * 2).toPx() }
    LaunchedEffect(selected, target, slack) {
        val (left, span) = target ?: return@LaunchedEffect
        val middle = left + span / 2f
        val length = span - slack
        if (width.value == 0f) {
            center.snapTo(middle)
            width.snapTo(length)
        } else coroutineScope {
            launch { center.animateTo(middle, tween(ExpandMillis)) }
            launch { width.animateTo(length, tween(ExpandMillis)) }
        }
    }
    Row(
        Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState())
            .drawBehind {
                val height = 3.dp.toPx()
                if (width.value > 0f) drawRoundRect(indicator, Offset(center.value - width.value / 2f, size.height - height),
                    Size(width.value, height), CornerRadius(height / 2f))
            }
            .selectableGroup(),
        horizontalArrangement = Arrangement.spacedBy(if (snug) 0.dp else 4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        entries.forEach { tab ->
            val active = tab.key == selected
            val tint by animateColorAsState(if (active) colors.pine else colors.quiet, tween(FeedbackMillis), label = "tab-color")
            Row(
                Modifier
                    .onPlaced { spans[tab.key] = it.positionInParent().x to it.size.width.toFloat() }
                    .clip(RoundedCornerShape(10.dp))
                    .selectable(active, role = Role.Tab) { if (!active) select(tab.key) }
                    .padding(horizontal = inset)
                    .padding(bottom = 3.dp)
                    .heightIn(min = 48.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(3.dp)
            ) {
                tab.kind?.let { Icon(painterResource(it.icon), null, Modifier.size(14.dp), tint = it.tint(colors)) }
                Text(tab.label, color = tint, fontSize = 14.sp, fontWeight = if (active) FontWeight.Bold else FontWeight.Normal,
                    maxLines = 1, softWrap = false)
            }
        }
    }
}
