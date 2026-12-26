package app.fubiao.mobile.sunset

import androidx.compose.runtime.MonotonicFrameClock
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.*
import org.junit.Test
import kotlin.math.abs

class P4MotionTest {
    private data class Reference(
        val name: String, val actual: SettingMotionSpan, val start: Int, val end: Int,
        val first: Float, val last: Float, val curve: List<Float> = listOf(0f, 0f, 1f, 1f),
    )

    private val out = listOf(.2f, 0f, 0f, 1f)
    private val inside = listOf(.5f, 0f, .9f, .4f)
    private val io = listOf(.45f, 0f, .2f, 1f)
    private val over = listOf(.3f, 1.45f, .5f, 1f)

    @Test fun p4MotionAtStartQuartersAndEnd() = runBlocking {
        val motion = SettingMotion
        val refs = listOf(
            Reference("45B ring contract", motion.scanContract, 0, 140, 1.05f, .95f, out),
            Reference("45B ring release", motion.scanRelease, 140, 400, .95f, 1f, out),
            Reference("45B ring brightness", motion.scanLight, 0, 120, .55f, 1f),
            Reference("45B scan paper", motion.scanPaper, 350, 800, 1f, 0f, out),
            Reference("45B manual paper", motion.manualPaper, 0, 450, 1f, 0f, out),
            Reference("45C old paper alpha", motion.inviteFade, 0, 250, 1f, .05f),
            Reference("45C old paper scale", motion.inviteShrink, 0, 300, 1f, .94f, io),
            Reference("45C mark scale", motion.inviteMark, 300, 700, .5f, 1f, over),
            Reference("45D mark alpha", motion.confirmedTick, 0, 100, 0f, 1f),
            Reference("45D row horizontal dp", motion.confirmedSlide, 220, 500, 0f, 60f, inside),
            Reference("45D row alpha", motion.confirmedFade, 220, 420, 1f, 0f),
            Reference("45E outline alpha", motion.selected, 0, 120, 0f, 1f),
            Reference("45E old card alpha", motion.oldConflict, 100, 340, 1f, 0f),
            Reference("45E retained card y dp", motion.survivingConflict, 300, 750, 0f, -150f, io),
        )
        for (r in refs) {
            val duration = r.end - r.start
            val msTolerance = maxOf(50f, duration / 10f)
            assertTrue(r.name, abs(r.start - r.actual.start) <= msTolerance)
            assertTrue(r.name, abs(r.end - r.actual.end) <= msTolerance)
            val samples = listOf(0f, .25f, .5f, .75f, 1f)
            val points = samples.map { r.start + duration * it }
            val frames = (points + listOf(0f, r.end.toFloat())).distinct().sorted()
            val clock = TestClock(frames.iterator())
            val observed = mutableMapOf(0f to r.actual.at(0f))
            withContext(clock) { playSettingMotion(r.end) { observed[it] = r.actual.at(it) } }
            val available = points.map { at -> observed.entries.minBy { abs(it.key - at) }.value }
            val expected = samples.map { r.first + (r.last - r.first) * curve(it, r.curve) }
            val positional = abs(r.last - r.first) * .05f
            val tolerance = if (r.name.endsWith("dp")) maxOf(4f, positional) else positional
            expected.zip(available).forEach { (want, got) -> assertEquals(r.name, want, got, tolerance) }
            println("P4 MOTION|${r.name}|${r.start}→${r.end}|${r.actual.start}→${r.actual.end}|" +
                expected.joinToString(",") { "%.4f".format(java.util.Locale.ROOT, it) } + "|" +
                available.joinToString(",") { "%.4f".format(java.util.Locale.ROOT, it) })
        }
    }

    private class TestClock(private val frames: Iterator<Float>) : MonotonicFrameClock {
        override suspend fun <R> withFrameNanos(onFrame: (Long) -> R): R =
            onFrame((frames.next() * 1_000_000).toLong())
    }

    // 独立读取稿的控制点并二分求曲线，避免以实现的 Easing 计算预期。
    private fun curve(x: Float, c: List<Float>): Float {
        fun axis(t: Float, a: Float, b: Float): Float {
            val u = 1 - t
            return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
        }
        var low = 0f
        var high = 1f
        repeat(24) {
            val t = (low + high) / 2
            if (axis(t, c[0], c[2]) < x) low = t else high = t
        }
        return axis((low + high) / 2, c[1], c[3])
    }
}
