package app.fubiao.mobile.sunset

import kotlin.math.abs
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

private const val StepNanos = 4_000_000L
private const val MaxFrameNanos = 48_000_000L
private const val StepMs = 4
private const val Dt = StepMs / 1000f

/** 没人碰这么久以后开始停稳，再用这么久停下来。 */
internal const val BuoyIdleSeconds = 30f
internal const val BuoySettleSeconds = 1.6f

/** 平常位置周围能走多远（dp），和最大歪角（度）。 */
internal const val BuoyReachLeft = 24f
internal const val BuoyReachRight = 46f
internal const val BuoyReachUp = 34f
internal const val BuoyReachDown = 24f
internal const val BuoyMaxAngle = 30f

/** 声音最大时抬起多少 dp。 */
private const val VoiceLift = 13f

internal const val BuoyRingMs = 1100
/** 水纹每毫秒走的 dp。 */
private const val WaveSpeed = .17f
private const val WaveSecondMs = 170
internal const val BuoyWaveMs = 1350
private const val WaveLifeMs = WaveSecondMs + BuoyWaveMs

/** 脚下的一圈水纹。[born] 可以在将来，到点才出现。 */
internal class BuoyRing {
    var born = 0
    var strength = 0f
    /** 离浮标平常位置的横向距离。 */
    var x = 0f
    var live = false
}

/** 点在水面上推出去的水纹。 */
internal class BuoyWave {
    var born = 0
    var x = 0f
    var y = 0f
    /** 浮标平常位置减水纹圆心。 */
    var distance = 0f
    var hit = false
    var live = false
}

private fun spring(stiffness: Float, ratio: Float) = 2f * ratio * sqrt(stiffness)

/** 越远越拽不动，最多到 [limit]。 */
private fun rubber(value: Float, limit: Float) = limit * value / (abs(value) + limit)

/**
 * 首页浮标的物理。长度是 dp，角度是度，时间是毫秒。
 * 固定 4 毫秒一步积分，不够一步的时间留到下一帧，所以和刷新率无关。
 */
internal class BuoyBody {
    var x = 0f
        private set
    var y = 0f
        private set
    var angle = 0f
        private set
    private var vx = 0f
    private var vy = 0f
    private var va = 0f

    var clockMs = 0
        private set
    private var carry = 0L
    private var idle = 0f
    /** 漂的幅度，0 是停稳。 */
    var energy = 1f
        private set
    /** 刚沉过的余光，0..1。 */
    var glow = 0f
        private set
    private var level = 0f
    private var presence = 0f

    var grabbed = false
        private set
    private var goalX = 0f
    private var goalY = 0f

    /** 下面三个由外面每帧写入。[volume] 0..1；[paperVelocity] dp 每秒，收起方向为正。 */
    var recording = false
    var volume = 0f
    var paperVelocity = 0f

    val rings = Array(8) { BuoyRing() }
    val waves = Array(4) { BuoyWave() }
    private var nextRing = 0
    private var nextWave = 0

    val seconds get() = clockMs / 1000f

    /** 画出来的位置和角度：弹簧的位移叠上几道周期不同的慢浪。 */
    val drawX get() = x + 1.6f * sin(seconds * .61f) * energy
    val drawY get() = y + (1.5f * sin(seconds * 1.74f + .6f) + .6f * sin(seconds * 2.9f)) * energy
    val drawAngle get() = angle + (2.9f * sin(seconds * 1.46f) + 1.5f * sin(seconds * 2.29f + 1f)) * energy
    /** 灯光跟着浪的明暗。 */
    val shimmer get() = sin(seconds * 1.46f) * energy
    /** 这一刻的声音强弱，0..1。 */
    val voice get() = level * presence

    fun wake() {
        idle = 0f
    }

    /** 沉一下。[side] 正数往右歪。 */
    fun dip(side: Float) {
        wake()
        vy += 230f
        va += side * 95f
        ring(1f)
        ring(.8f, delay = 150)
        glow = 1f
    }

    /** 晃一下。[direction] 正数往右。 */
    fun nudge(direction: Float, strength: Float) {
        wake()
        va += direction * 110f * strength
        vx += direction * 26f * strength
        vy -= 34f * strength
        ring(.6f * strength)
    }

    fun done() {
        nudge(1f, 1.15f)
        ring(.7f, delay = 520)
    }

    fun undone() = nudge(-1f, .6f)

    fun grab() {
        wake()
        grabbed = true
        goalX = x
        goalY = y
    }

    /** 手指相对按下处的位移。 */
    fun dragTo(dx: Float, dy: Float) {
        if (!grabbed) return
        goalX = rubber(dx, if (dx < 0f) BuoyReachLeft else BuoyReachRight)
        goalY = rubber(dy, if (dy < 0f) BuoyReachUp else BuoyReachDown)
    }

    fun release() {
        if (!grabbed) return
        grabbed = false
        va += (-x * 2.6f).coerceIn(-110f, 110f)
    }

    /** 点了水面：水纹推到浮标那儿它才荡。[distance] 是浮标平常位置减圆心。 */
    fun ripple(atX: Float, atY: Float, distance: Float) {
        wake()
        val wave = waves[nextWave]
        nextWave = (nextWave + 1) % waves.size
        wave.born = clockMs
        wave.x = atX
        wave.y = atY
        wave.distance = distance
        wave.hit = false
        wave.live = true
    }

    private fun ring(strength: Float, delay: Int = 0, at: Float = 0f) {
        val ring = rings[nextRing]
        nextRing = (nextRing + 1) % rings.size
        ring.born = clockMs + delay
        ring.strength = strength
        ring.x = at
        ring.live = true
    }

    fun advance(frameNanos: Long) {
        carry += min(frameNanos, MaxFrameNanos)
        while (carry >= StepNanos) {
            step()
            carry -= StepNanos
        }
    }

    private fun step() {
        clockMs += StepMs
        for (r in rings) if (r.live && clockMs - r.born >= BuoyRingMs) r.live = false
        for (w in waves) {
            if (!w.live) continue
            val age = clockMs - w.born
            if (!w.hit && age * WaveSpeed >= abs(w.distance) - 18f) {
                w.hit = true
                nudge(if (w.distance >= 0f) 1f else -1f, (1.15f - abs(w.distance) / 260f).coerceIn(.35f, 1f))
            }
            if (age >= WaveLifeMs) w.live = false
        }

        if (recording || grabbed) wake()
        idle += Dt
        energy = if (idle <= BuoyIdleSeconds) energy + (1f - energy) * Dt / .5f else {
            val left = (1f - (idle - BuoyIdleSeconds) / BuoySettleSeconds).coerceIn(0f, 1f)
            min(energy, left * left * (3f - 2f * left))
        }
        glow = (glow - Dt / .9f).coerceAtLeast(0f)
        presence += ((if (recording) 1f else 0f) - presence) * Dt * 9f
        level += if (recording) (volume - level) * Dt * 14f else -level * Dt * 8f

        if (grabbed) {
            val damping = spring(620f, .82f)
            vx += ((goalX - x) * 620f - vx * damping) * Dt
            vy += ((goalY - y) * 620f - vy * damping) * Dt
            val tilt = (-vx * .055f - x * .12f).coerceIn(-26f, 26f)
            va += ((tilt - angle) * 190f - va * 13.8f) * Dt
        } else {
            vx += (-x * 46f - vx * spring(46f, .34f)) * Dt
            val high = y < -9f
            vy += ((-VoiceLift * voice - y) * 88f - vy * spring(88f, .21f)) * Dt
            va += (-angle * 60f - va * spring(60f, .13f)) * Dt
            va -= paperVelocity.coerceIn(-900f, 900f) * .55f * Dt
            // 从高处落回水里，溅一圈。
            if (high && y + vy * Dt >= -9f && vy > 60f) ring((vy / 190f).coerceIn(.4f, 1.1f), at = x)
        }
        x = (x + vx * Dt).coerceIn(-BuoyReachLeft, BuoyReachRight)
        y = (y + vy * Dt).coerceIn(-BuoyReachUp, BuoyReachDown)
        angle = (angle + va * Dt).coerceIn(-BuoyMaxAngle, BuoyMaxAngle)
    }

    /** 还要不要出下一帧。 */
    val needsFrames: Boolean
        get() = idle < BuoyIdleSeconds + BuoySettleSeconds || grabbed || recording || presence > .01f ||
            glow > 0f || paperVelocity != 0f ||
            abs(x) > .05f || abs(y) > .05f || abs(angle) > .1f || abs(vx) > 1f || abs(vy) > 1f || abs(va) > 1f ||
            rings.any { it.live } || waves.any { it.live }

    /** 直接摆正停住。 */
    fun rest() {
        x = 0f
        y = 0f
        angle = 0f
        vx = 0f
        vy = 0f
        va = 0f
        carry = 0L
        energy = 0f
        glow = 0f
        level = 0f
        presence = 0f
        paperVelocity = 0f
        recording = false
        grabbed = false
        idle = BuoyIdleSeconds + BuoySettleSeconds
        for (r in rings) r.live = false
        for (w in waves) w.live = false
    }
}
