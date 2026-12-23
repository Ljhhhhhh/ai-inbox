package app.shiye.mobile

import androidx.compose.animation.*
import androidx.compose.animation.core.*
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.MotionDurationScale
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.currentCoroutineContext

internal const val SectionLayer = "sections"
internal fun String.isSection() = this == "inbox" || this == "review" || this == "archive" || this == "bookmarks"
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

internal enum class PageMotion { Forward, Back }

internal fun pageMotion(from: String, to: String, back: Boolean): PageMotion =
    if (back) PageMotion.Back else PageMotion.Forward

internal fun pageTransition(motion: PageMotion): ContentTransform {
    val enter = fadeIn(tween(170, delayMillis = 65, easing = LinearOutSlowInEasing))
    val exit = fadeOut(tween(95, easing = FastOutLinearInEasing))
    val sign = if (motion == PageMotion.Forward) 1 else -1
    val incoming = enter + slideInHorizontally(tween(260, easing = LinearOutSlowInEasing)) { sign * it / 8 }
    val outgoing = exit + slideOutHorizontally(tween(160)) { -sign * it / 14 }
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
internal fun PressScale(modifier: Modifier = Modifier, action: () -> Unit,
                        more: (() -> Unit)? = null, content: @Composable () -> Unit) {
    val source = remember { MutableInteractionSource() }
    Box(modifier.pressFeedback(source, true)
        .combinedClickable(source, LocalIndication.current, role = Role.Button, onClick = action,
            onLongClickLabel = if (more != null) "显示记录操作" else null, onLongClick = more)) { content() }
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
