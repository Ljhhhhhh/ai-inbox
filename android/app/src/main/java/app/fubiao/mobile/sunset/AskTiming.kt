package app.fubiao.mobile.sunset

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

internal object AskTiming {
    const val Tab = 340
    const val Stagger = 50
    const val CitationStart = 80
    const val CitationDuration = 340
    const val CitationFade = 200
    const val PriorTurn = 500
    const val PriorFade = 300
    const val NextTurnStart = 400
    const val Section = 420
    const val SectionStagger = 320
    const val ResultFade = 200
}


@Composable
internal fun askReveal(change: Any, offset: Int, duration: Int, fade: Int, delay: Int = 0): Modifier {
    val shift = with(LocalDensity.current) { offset.dp.toPx() }
    val position = remember(change) { Animatable(shift) }
    val opacity = remember(change) { Animatable(0f) }
    LaunchedEffect(change) {
        if (motionOff()) {
            position.snapTo(0f)
            opacity.snapTo(1f)
        } else {
            launch { position.animateTo(0f, tween(duration, delay, EaseOut)) }
            launch { opacity.animateTo(1f, tween(fade, delay, LinearEasing)) }
        }
    }
    return Modifier.graphicsLayer { translationY = position.value; alpha = opacity.value }
}
