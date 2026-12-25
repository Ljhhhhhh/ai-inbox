package app.shiye.mobile.sunset

import androidx.compose.animation.core.Animatable
import androidx.compose.runtime.MonotonicFrameClock
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.assertFalse
import org.junit.Test
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

class P2MotionTest {
    private class Clock : MonotonicFrameClock {
        var ms = -1
        override suspend fun <R> withFrameNanos(onFrame: (Long) -> R): R = onFrame(++ms * 1_000_000L)
    }

    private data class Case(val board: String, val name: String, val motion: TimedMotion, val start: Int, val end: Int,
                            val from: Float, val to: Float, val curve: String)

    @Test fun timingsWithTestClock() {
        val m = HomeMotion
        val cases = listOf(
            Case("b2", "声线", m.voiceBandIn, 50, 200, 0f, 1f, "L"),
            Case("b2", "日心", m.voiceLift, 0, 260, 0f, -10f, "Out"),
            Case("b2", "日半径", m.voiceScale, 0, 260, 42f, 49f, "Over"),
            Case("b2", "声晕", m.voiceHalo, 0, 250, 0f, 1f, "Out"),
            Case("b9", "月心", m.voiceLift, 0, 260, 0f, -8f, "Out"),
            Case("b9", "月半径", m.voiceScale, 0, 260, 42f, 47.88f, "Over"),
            Case("b9", "月转朱", m.moonWarm, 0, 220, 0f, 1f, "L"),
            Case("b9", "月落", m.moonFall, 40, 500, -8f, 106f, "In"),
            Case("b9", "月回", m.moonRise, 1200, 1900, 106f, 0f, "Swing"),
            Case("b3", "日落", m.sunFall, 60, 520, -10f, 110f, "In"),
            Case("b3", "山隆", m.nearBump, 460, 620, 0f, -9f, "Out"),
            Case("b3", "山回", m.nearSettle, 620, 1250, -9f, 0f, "IO"),
            Case("b3", "日回", m.sunRise, 1250, 1920, 110f, 0f, "Swing"),
            Case("b3", "声线转绿", m.bandGreen, 0, 260, 0f, 1f, "L"),
            Case("b3", "声线下沉", m.bandFall, 0, 550, 0f, 108f, "In"),
            Case("b3", "成功回执", m.skyReceipt, 500, 680, 0f, 1f, "L"),
            Case("b9", "夜间回执", m.moonReceipt, 460, 640, 0f, 1f, "L"),
            Case("b3", "正文亮度", m.paperReturn, 500, 950, .22f, 1f, "IO"),
            Case("b4", "下沉", m.failureFall, 40, 300, -10f, 34f, "In"),
            Case("b4", "弹起", m.failureRise, 300, 620, 34f, -9f, "Out"),
            Case("b4", "回摆", m.failureOvershoot, 620, 860, -9f, 3f, "IO"),
            Case("b4", "落定", m.failureSettle, 860, 1050, 3f, 0f, "IO"),
            Case("b4", "失败文字", m.failureText, 600, 860, 0f, 1f, "L"),
            Case("44G", "遮罩入场", m.shadeIn, 0, 300, 0f, 1f, "L"),
            Case("44G", "纸入场", m.sharePaperIn, 0, 420, 915f, 404f, "Out"),
            Case("44G", "按下缩放", m.sharePress, 0, 100, 1f, .94f, "Out"),
            Case("44G", "触碰回弹", m.shareRelease, 100, 250, .94f, 1f, "Out"),
            Case("44G", "实际保存后朱日", m.shareFall, 140, 580, 0f, 110f, "In"),
            Case("44G", "保存回执", m.shareReceipt, 560, 740, 0f, 1f, "L"),
            Case("44G", "纸退出", m.sharePaperOut, 0, 360, 404f, 915f, "In"),
            Case("44G", "遮罩退出", m.shadeOut, 0, 300, 1f, 0f, "L"),
            Case("44H", "薄纸", m.quickPaper, 0, 240, 0f, 1f, "L"),
            Case("44H", "保存回执", m.quickReceipt, 460, 640, 0f, 1f, "L"),
            Case("44H", "近山", m.quickNear, 20, 380, 150f, 0f, "Out"),
            Case("44H", "朱日", m.quickSun, 80, 580, 130f, 0f, "Swing"),
            Case("44H", "收下后朱日", m.quickFall, 60, 500, 0f, 110f, "In"),
            Case("44H", "收下后近山", m.quickBump, 400, 560, 0f, -9f, "Out"),
            Case("44H", "收下后山回", m.quickSettle, 560, 1160, -9f, 0f, "IO")
        )
        val failures = cases.filterNot(::sample)
        assertTrue(failures.map { it.name }.toString(), failures.isEmpty())
    }

    private fun sample(case: Case): Boolean {
        val clock = Clock()
        val samples = mutableMapOf<Int, Float>()
        val value = Animatable(case.from)
        runBlocking(clock) { value.animateTo(case.to, case.motion.spec()) { samples[clock.ms] = this.value } }
        val start = samples.entries.firstOrNull { abs(it.value - case.from) > abs(case.to - case.from) * .0001f }?.key ?: -1
        val end = clock.ms
        val wanted = listOf(.25f, .5f, .75f).map { case.from + (case.to - case.from) * bezier(case.curve, it) }
        val seen = listOf(.25f, .5f, .75f).map {
            samples[case.start + ((case.end - case.start) * it).roundToInt()] ?: Float.NaN
        }
        val dt = maxOf(50f, (case.end - case.start) * .1f)
        val range = abs(case.to - case.from)
        val dy = if (range <= 1f) range * .05f else maxOf(4f, range * .05f)
        val pass = abs(start - case.start) <= dt && abs(end - case.end) <= dt &&
            seen.zip(wanted).all { (a, b) -> abs(a - b) <= dy }
        fun List<Float>.render() = joinToString("/") { "%.3f".format(Locale.ROOT, it) }
        println(listOf("P2_MOTION", case.board, case.name, "${case.start}–${case.end} ms ${wanted.render()}",
            "$start–$end ms ${seen.render()}", if (pass) "通过" else "不通过").joinToString("\t"))
        return pass
    }

    private fun bezier(name: String, x: Float): Float {
        val (x1, y1, x2, y2) = when (name) {
            "Out" -> listOf(.2f, 0f, 0f, 1f)
            "In" -> listOf(.5f, 0f, .9f, .4f)
            "IO" -> listOf(.45f, 0f, .2f, 1f)
            "Over" -> listOf(.3f, 1.45f, .5f, 1f)
            "Swing" -> listOf(.25f, 1.2f, .45f, 1f)
            "Pull" -> listOf(.3f, 0f, .1f, 1f)
            else -> return x
        }
        fun at(t: Float, a: Float, b: Float): Float {
            val u = 1f - t
            return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
        }
        var low = 0f
        var high = 1f
        repeat(20) {
            val mid = (low + high) / 2f
            if (at(mid, x1, x2) < x) low = mid else high = mid
        }
        return at((low + high) / 2f, y1, y2)
    }
}
