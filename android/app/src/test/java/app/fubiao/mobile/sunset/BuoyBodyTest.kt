package app.fubiao.mobile.sunset

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** 首页浮标的物理。漂是叠在画面上的，这里大多看弹簧本身的位移。 */
class BuoyBodyTest {
    /** 按帧长跑 [ms] 毫秒，每帧之后看一眼。 */
    private fun BuoyBody.run(ms: Int, frameNanos: Long = 8_000_000L, each: () -> Unit = {}) {
        var left = ms * 1_000_000L
        while (left > 0) {
            advance(min(frameNanos, left))
            left -= frameNanos
            each()
        }
    }

    private fun still() = BuoyBody().apply { rest() }

    @Test
    fun 静止是平衡态() {
        val body = still()
        assertFalse(body.needsFrames)
        body.run(5000)
        assertEquals(0f, body.x, 0f)
        assertEquals(0f, body.y, 0f)
        assertEquals(0f, body.angle, 0f)
        assertEquals(0f, body.drawX, 0f)
        assertEquals(0f, body.drawY, 0f)
        assertEquals(0f, body.drawAngle, 0f)
    }

    @Test
    fun 点一下沉约18又弹起并停稳() {
        val body = still()
        body.dip(1f)
        var deepest = 0f
        var highest = 0f
        var settledAt = 0
        var firstTilt = 0f
        body.run(8000) {
            deepest = max(deepest, body.y)
            highest = min(highest, body.y)
            if (firstTilt == 0f && abs(body.angle) > 1f) firstTilt = body.angle
            if (abs(body.y) > .4f || abs(body.angle) > .6f) settledAt = body.clockMs
        }
        assertTrue("沉了 $deepest", deepest in 16f..20f)
        assertTrue("弹起 $highest", highest < -5f)
        assertTrue("停稳用时 $settledAt", settledAt in 1000..4000)
        assertTrue("点左边往右歪", firstTilt > 0f)
        assertEquals("两圈水纹", 0, body.rings.count { it.live })
        println("点一下：最深 $deepest dp，弹起 $highest dp，停稳 $settledAt ms")
    }

    @Test
    fun 两圈水纹相隔150毫秒() {
        val body = still()
        body.dip(0f)
        assertEquals(listOf(0, 150), body.rings.filter { it.live }.map { it.born - body.clockMs }.sorted())
    }

    @Test
    fun 拖动出不了范围() {
        val body = still()
        body.grab()
        body.dragTo(1000f, 1000f)
        body.run(1500) {
            assertTrue(body.x <= BuoyReachRight && body.y <= BuoyReachDown && abs(body.angle) <= BuoyMaxAngle)
        }
        assertTrue("往右 ${body.x}", body.x > BuoyReachRight * .85f)
        assertTrue("往下 ${body.y}", body.y > BuoyReachDown * .85f)
        body.dragTo(-1000f, -1000f)
        body.run(1500) {
            assertTrue(body.x >= -BuoyReachLeft && body.y >= -BuoyReachUp && abs(body.angle) <= BuoyMaxAngle)
        }
        assertTrue("往左 ${body.x}", body.x < -BuoyReachLeft * .85f)
        assertTrue("往上 ${body.y}", body.y < -BuoyReachUp * .85f)
    }

    @Test
    fun 松手回到原处() {
        val body = still()
        body.grab()
        body.dragTo(-80f, -90f)
        body.run(800)
        assertTrue(body.y < -15f)
        body.release()
        assertFalse(body.grabbed)
        var splashed = false
        body.run(8000) { if (body.rings.any { it.live }) splashed = true }
        assertTrue("入水起一圈水纹", splashed)
        assertEquals(0f, body.x, .5f)
        assertEquals(0f, body.y, .5f)
        assertEquals(0f, body.angle, 1f)
    }

    @Test
    fun 放开以后再拖不动它() {
        val body = still()
        body.grab()
        body.release()
        body.dragTo(40f, 0f)
        body.run(500)
        assertEquals(0f, body.x, .5f)
    }

    @Test
    fun 和刷新率无关() {
        fun after(frameNanos: Long): BuoyBody = still().apply {
            dip(1f)
            run(400, frameNanos)
            nudge(-1f, 1f)
            run(1600, frameNanos)
        }
        // 帧长是步长整数倍时步数相同，结果逐位一致。
        val exact = listOf(after(32_000_000L), after(16_000_000L), after(8_000_000L))
        for (other in exact.drop(1)) {
            assertEquals(exact[0].clockMs, other.clockMs)
            assertEquals(exact[0].x, other.x, 0f)
            assertEquals(exact[0].y, other.y, 0f)
            assertEquals(exact[0].angle, other.angle, 0f)
        }
        // 30、60、120 Hz：不够一步的时间留到下一帧，最多差一步。
        fun at(hz: Int) = still().apply {
            dip(1f)
            repeat(hz * 2) { advance(1_000_000_000L / hz) }
        }
        val slow = at(30)
        for (other in listOf(at(60), at(120))) {
            assertTrue(abs(slow.clockMs - other.clockMs) <= 4)
            assertEquals(slow.x, other.x, .3f)
            assertEquals(slow.y, other.y, .3f)
            assertEquals(slow.angle, other.angle, .6f)
        }
    }

    @Test
    fun 掉帧时一帧最多补48毫秒() {
        val body = still()
        body.advance(500_000_000L)
        assertEquals(48, body.clockMs)
    }

    @Test
    fun 水纹越远到得越晚也越轻() {
        fun arrive(distance: Float): Pair<Int, Float> {
            val body = still()
            body.ripple(0f, 0f, distance)
            var at = 0
            var peak = 0f
            body.run(4000) {
                if (at == 0 && body.angle != 0f) at = body.clockMs
                peak = max(peak, abs(body.angle))
            }
            return at to peak
        }
        val near = arrive(50f)
        val far = arrive(160f)
        assertEquals(((50 - 18) / .17f), near.first.toFloat(), 16f)
        assertEquals(((160 - 18) / .17f), far.first.toFloat(), 16f)
        assertTrue("远的更轻 ${near.second} ${far.second}", far.second < near.second * .8f)
        // 水纹在左边时往右推。
        val body = still()
        body.ripple(0f, 0f, -60f)
        var first = 0f
        body.run(1000) { if (first == 0f) first = body.angle }
        assertTrue(first < 0f)
    }

    @Test
    fun 做完晃约13度撤销反向轻晃() {
        fun swing(act: BuoyBody.() -> Unit): Float {
            val body = still()
            body.act()
            var peak = 0f
            body.run(2000) { if (abs(body.angle) > abs(peak)) peak = body.angle }
            return peak
        }
        val done = swing { done() }
        val undone = swing { undone() }
        assertEquals(13f, done, 2f)
        assertTrue(undone < 0f && abs(undone) < done)
    }

    @Test
    fun 声音最高抬约13停了落回() {
        val body = still()
        body.recording = true
        body.volume = 1f
        body.run(3000)
        assertEquals(-13f, body.y, 1f)
        body.recording = false
        body.volume = 0f
        body.run(6000)
        assertEquals(0f, body.y, .3f)
    }

    @Test
    fun 没存上不沉() {
        // 取消或没存成的录音只有声音起伏：没有余光，落回时的回弹远小于沉一下的 18。
        val body = still()
        body.recording = true
        body.volume = 1f
        body.run(1000)
        body.recording = false
        var deepest = 0f
        body.run(3000) {
            deepest = max(deepest, body.y)
            assertEquals(0f, body.glow, 0f)
        }
        assertTrue("回弹 $deepest", deepest < 8f)
    }

    @Test
    fun 看不见或关了动画时事件不收也不补() {
        var shown = false
        val state = HomeBuoyState().apply { body.rest(); visible = { shown } }
        state.saved()
        state.done()
        state.undone()
        shown = true
        assertFalse(state.body.needsFrames)
        state.still = true
        state.saved()
        state.poke()
        assertFalse(state.body.needsFrames)
        state.still = false
        state.saved()
        assertTrue(state.body.needsFrames)
        var deepest = 0f
        state.body.run(600) { deepest = max(deepest, state.body.y) }
        assertTrue(deepest > 15f)
    }

    @Test
    fun 收放海面按纸面速度歪() {
        val body = still()
        body.paperVelocity = 600f
        body.run(200)
        assertTrue(body.angle < -1f)
        body.rest()
        body.paperVelocity = -600f
        body.run(200)
        assertTrue(body.angle > 1f)
    }

    @Test
    fun 三十秒没人碰就停稳不再要帧() {
        val body = BuoyBody()
        body.nudge(1f, .9f)
        var widest = 0f
        body.run(29_000, 16_000_000L) {
            assertTrue(body.needsFrames)
            if (body.clockMs > 10_000) widest = max(widest, abs(body.drawAngle))
        }
        assertTrue("平常漂 ±4° 上下，实际 $widest", widest in 2.5f..4.5f)
        var stoppedAt = 0
        body.run(5000, 16_000_000L) { if (stoppedAt == 0 && !body.needsFrames) stoppedAt = body.clockMs }
        assertTrue("停在 $stoppedAt", stoppedAt in 31_000..32_200)
        assertEquals(0f, body.energy, 0f)
        assertEquals(0f, body.drawAngle, .1f)
        body.wake()
        assertTrue(body.needsFrames)
        println("停稳：$stoppedAt ms")
    }
}
