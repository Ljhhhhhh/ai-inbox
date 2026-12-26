package app.fubiao.mobile.sunset

import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.Easing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.runtime.MonotonicFrameClock
import androidx.compose.ui.MotionDurationScale
import kotlinx.coroutines.currentCoroutineContext

internal class SettingMotionSpan(
    val start: Int, val end: Int, private val from: Float, private val to: Float,
    private val easing: Easing = LinearEasing,
) {
    fun at(ms: Float): Float {
        if (ms <= start) return from
        if (ms >= end) return to
        return from + (to - from) * easing.transform((ms - start) / (end - start))
    }
}

internal object SettingMotion {
    private val io = CubicBezierEasing(.45f, 0f, .2f, 1f)
    private val over = CubicBezierEasing(.3f, 1.45f, .5f, 1f)

    val scanContract = SettingMotionSpan(0, 140, 1.05f, .95f, EaseOut)
    val scanRelease = SettingMotionSpan(140, 400, .95f, 1f, EaseOut)
    val scanLight = SettingMotionSpan(0, 120, .55f, 1f)
    val scanPaper = SettingMotionSpan(350, 800, 1f, 0f, EaseOut)
    val manualPaper = SettingMotionSpan(0, 450, 1f, 0f, EaseOut)
    val inviteFade = SettingMotionSpan(0, 250, 1f, .05f)
    val inviteShrink = SettingMotionSpan(0, 300, 1f, .94f, io)
    val inviteMark = SettingMotionSpan(300, 700, .5f, 1f, over)
    val confirmedTick = SettingMotionSpan(0, 100, 0f, 1f)
    val confirmedSlide = SettingMotionSpan(220, 500, 0f, 60f, EaseIn)
    val confirmedFade = SettingMotionSpan(220, 420, 1f, 0f)
    val selected = SettingMotionSpan(0, 120, 0f, 1f)
    val oldConflict = SettingMotionSpan(100, 340, 1f, 0f)
    val survivingConflict = SettingMotionSpan(300, 750, 0f, -150f, io)
}

// 同一帧时钟驱动一组元素。协程等待不会在每段起点额外插入一帧。
internal suspend fun playSettingMotion(end: Int, frame: (Float) -> Unit) {
    val context = currentCoroutineContext()
    val clock = checkNotNull(context[MonotonicFrameClock])
    val scale = context[MotionDurationScale]?.scaleFactor ?: 1f
    if (scale == 0f) {
        frame(end.toFloat())
        return
    }
    val start = clock.withFrameNanos { it }
    var ms = 0f
    while (ms < end) {
        ms = clock.withFrameNanos { ((it - start) / 1_000_000f / scale).coerceAtMost(end.toFloat()) }
        frame(ms)
    }
}
