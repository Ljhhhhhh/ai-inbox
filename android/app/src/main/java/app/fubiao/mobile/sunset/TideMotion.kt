package app.fubiao.mobile.sunset

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.Easing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.ui.geometry.Offset

/** 「浮标」首页与海景动效规格（docs/android-fubiao.md「动效」）。 */
internal object TideMotion {
    const val BoatEnterMs = 1400
    const val BoatStartOffsetDp = -14f

    const val PressTintMs = 120

    const val VoicePanelInMs = 320
    const val VoicePanelInAlphaMs = 180
    const val VoicePanelScrimInMs = 270
    const val VoiceBarFadeOutMs = 150
    const val VoicePanelOutMs = 280
    const val VoicePanelSlideDp = 230f

    const val FlyTotalMs = 620
    const val FlyLiftEndMs = 230
    const val FlyGlideEndMs = 530
    const val FlyRowsShiftStartMs = 300
    const val FlyRowsShiftDurationMs = 260

    const val CompleteTotalMs = 560
    const val CompleteOldOutMs = 230
    const val CompleteNewInDelayMs = 220
    const val CompleteNewInDurationMs = 340
    const val CompleteCheckStrokeMs = 240
    const val CompleteOldShiftDp = -10f
    const val CompleteNewShiftDp = 13f

    const val SunSetMs = 900
    const val SunDropMaxDp = 26f
    const val UndoSunRiseMs = 460

    const val SeaHeightMs = 320

    const val SheetInMs = 320
    const val SheetOutMs = 260
    const val ReceiptInMs = 210
    const val ReceiptOutMs = 260
    const val ReceiptOffsetDp = 14f

    val shadeIn = TimedMotion(0, 300)
    val shadeOut = TimedMotion(0, 300)
    val sharePaperIn = TimedMotion(0, 420, EaseOut)
    val sharePaperOut = TimedMotion(0, 360, EaseIn)
    val quickPaper = TimedMotion(0, 240)

    val SmoothOut: Easing = CubicBezierEasing(0.22f, 1f, 0.36f, 1f)

    fun boatSpec() = tween<Float>(BoatEnterMs, easing = EaseOut)
    fun seaHeightSpec() = tween<Float>(SeaHeightMs, easing = EaseOut)
    fun sunSetSpec() = tween<Float>(SunSetMs, easing = SmoothOut)
    fun sunUndoSpec() = tween<Float>(UndoSunRiseMs, easing = EaseOut)
    fun pressSpec() = tween<Float>(PressTintMs, easing = LinearEasing)
    fun voiceOutSpec() = tween<Float>(VoicePanelOutMs, easing = EaseIn)
}

internal data class TimedMotion(val start: Int, val end: Int, val curve: Easing = LinearEasing) {
    fun <T> spec(after: Int = 0) = tween<T>(end - start, start - after, curve)

    suspend fun play(value: Animatable<Float, *>, target: Float, after: Int = 0) {
        value.animateTo(target, spec(after))
    }
}

/** 收下飞进第一行：第 [elapsedMs] 毫秒时飞行圆点的中心、缩放与不透明度。 */
internal data class FlyDotFrame(
    val center: Offset,
    val scale: Float,
    val alpha: Float,
)

/**
 * 计算「收下飞进第一行」（0–620 ms）在任意时刻的纯几何状态：
 * - 0–230 ms：从录音键向上抬升并缩到 0.82
 * - 230–530 ms：移向第一行底板中心并放大到 1.05
 * - 530–620 ms：回落到 1.0 同时淡出，露出真实底板
 */
internal fun flyDotFrameAt(
    elapsedMs: Float,
    startCenter: Offset,
    targetCenter: Offset,
    liftPx: Float,
): FlyDotFrame {
    val ms = elapsedMs.coerceIn(0f, TideMotion.FlyTotalMs.toFloat())
    val liftPoint = Offset(
        x = startCenter.x + (targetCenter.x - startCenter.x) * 0.14f,
        y = minOf(startCenter.y, targetCenter.y + liftPx) - liftPx,
    )
    return when {
        ms <= TideMotion.FlyLiftEndMs -> {
            val t = EaseOut.transform(ms / TideMotion.FlyLiftEndMs)
            FlyDotFrame(
                center = Offset(
                    x = startCenter.x + (liftPoint.x - startCenter.x) * t,
                    y = startCenter.y + (liftPoint.y - startCenter.y) * t,
                ),
                scale = 1f + (0.82f - 1f) * t,
                alpha = 1f,
            )
        }
        ms <= TideMotion.FlyGlideEndMs -> {
            val raw = (ms - TideMotion.FlyLiftEndMs) / (TideMotion.FlyGlideEndMs - TideMotion.FlyLiftEndMs)
            val t = EaseOut.transform(raw)
            // 二次贝塞尔让飞行从右上往左上划出柔和弧线
            val ctrl = Offset(
                x = (liftPoint.x + targetCenter.x) * 0.5f,
                y = minOf(liftPoint.y, targetCenter.y) - liftPx * 0.35f,
            )
            val inv = 1f - t
            val x = inv * inv * liftPoint.x + 2f * inv * t * ctrl.x + t * t * targetCenter.x
            val y = inv * inv * liftPoint.y + 2f * inv * t * ctrl.y + t * t * targetCenter.y
            FlyDotFrame(
                center = Offset(x, y),
                scale = 0.82f + (1.05f - 0.82f) * t,
                alpha = 1f,
            )
        }
        else -> {
            val raw = (ms - TideMotion.FlyGlideEndMs) / (TideMotion.FlyTotalMs - TideMotion.FlyGlideEndMs)
            val t = EaseOut.transform(raw)
            FlyDotFrame(
                center = targetCenter,
                scale = 1.05f + (1.00f - 1.05f) * t,
                alpha = (1f - t).coerceIn(0f, 1f),
            )
        }
    }
}
