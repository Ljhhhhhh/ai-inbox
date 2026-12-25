package app.shiye.mobile.sunset

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Easing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween

internal data class TimedMotion(val start: Int, val end: Int, val curve: Easing = LinearEasing) {
    fun <T> spec(after: Int = 0) = tween<T>(end - start, start - after, curve)

    suspend fun play(value: Animatable<Float, *>, target: Float, after: Int = 0) {
        value.animateTo(target, spec(after))
    }
}

internal object HomeMotion {
    val voiceBandIn = TimedMotion(50, 200)
    val voiceLift = TimedMotion(0, 260, EaseOut)
    val voiceScale = TimedMotion(0, 260, EaseOver)
    val voiceHalo = TimedMotion(0, 250, EaseOut)
    val moonWarm = TimedMotion(0, 220)
    val moonFall = TimedMotion(40, 500, EaseIn)
    val moonRise = TimedMotion(1200, 1900, EaseSwing)
    val sunFall = TimedMotion(60, 520, EaseIn)
    val sunRise = TimedMotion(1250, 1920, EaseSwing)
    val bandGreen = TimedMotion(0, 260)
    val bandFall = TimedMotion(0, 550, EaseIn)
    val nearBump = TimedMotion(460, 620, EaseOut)
    val nearSettle = TimedMotion(620, 1250, EaseIO)
    val skyReceipt = TimedMotion(500, 680)
    val moonReceipt = TimedMotion(460, 640)
    val shareReceipt = TimedMotion(560, 740)
    val quickReceipt = TimedMotion(460, 640)
    val paperReturn = TimedMotion(500, 950, EaseIO)
    val failureFall = TimedMotion(40, 300, EaseIn)
    val failureRise = TimedMotion(300, 620, EaseOut)
    val failureOvershoot = TimedMotion(620, 860, EaseIO)
    val failureSettle = TimedMotion(860, 1050, EaseIO)
    val failureText = TimedMotion(600, 860)
    val shadeIn = TimedMotion(0, 300)
    val shadeOut = TimedMotion(0, 300)
    val sharePaperIn = TimedMotion(0, 420, EaseOut)
    val sharePaperOut = TimedMotion(0, 360, EaseIn)
    val sharePress = TimedMotion(0, 100, EaseOut)
    val shareRelease = TimedMotion(100, 250, EaseOut)
    val shareFall = TimedMotion(140, 580, EaseIn)
    val quickPaper = TimedMotion(0, 240)
    val quickNear = TimedMotion(20, 380, EaseOut)
    val quickSun = TimedMotion(80, 580, EaseSwing)
    val quickFall = TimedMotion(60, 500, EaseIn)
    val quickBump = TimedMotion(400, 560, EaseOut)
    val quickSettle = TimedMotion(560, 1160, EaseIO)
}
