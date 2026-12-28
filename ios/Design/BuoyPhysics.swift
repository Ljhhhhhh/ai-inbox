import Foundation

/// 首页浮标的物理，常数与安卓 BuoyBody.kt 一致。长度是 pt，角度是度，时间是毫秒。
/// 固定 4 毫秒一步积分，不够一步的时间留到下一帧，所以和刷新率无关。
struct BuoyPhysics {
    static let stepMs = 4
    static let stepNanos: Int64 = 4_000_000
    /// 一帧最多补这么久，卡顿不会飞掉。
    static let maxFrameNanos: Int64 = 48_000_000
    /// 没人碰这么久以后开始停稳，再用这么久停下来。
    static let idleSeconds = 30.0
    static let settleSeconds = 1.6
    static let reachLeft = 24.0, reachRight = 46.0, reachUp = 34.0, reachDown = 24.0
    static let maxAngle = 30.0
    static let ringMs = 1100
    static let waveMs = 1350
    static let waveSecondDelayMs = 170
    private static let waveSpeed = 0.17

    struct Ring {
        var born = 0
        var strength = 0.0
        var x = 0.0
        var live = false
    }

    /// 点在水面上推出去的水纹。
    struct Wave {
        var born = 0
        var x = 0.0
        var y = 0.0
        var distance = 0.0
        var hit = false
        var live = false
    }

    private(set) var x = 0.0, y = 0.0, angle = 0.0
    private var vx = 0.0, vy = 0.0, va = 0.0
    private(set) var clockMs = 0
    private var carry: Int64 = 0
    private var idle = 0.0
    /// 漂的幅度，0 是停稳。
    private(set) var energy = 1.0
    /// 刚沉过的余光，0...1。
    private(set) var glow = 0.0
    private(set) var grabbed = false
    private var goalX = 0.0, goalY = 0.0
    private var fading = 0.0

    /// 低电量时不漂，事件动作照常。
    var drifts = true
    /// 纸面收起方向的速度，pt 每秒。
    var paperVelocity = 0.0

    private(set) var rings = [Ring](repeating: Ring(), count: 8)
    private(set) var waves = [Wave](repeating: Wave(), count: 4)
    private var nextRing = 0, nextWave = 0

    var seconds: Double { Double(clockMs) / 1000 }
    /// 画出来的位置和角度：弹簧的位移叠上几道周期不同的慢浪。
    var drawX: Double { x + 1.6 * sin(seconds * 0.61) * energy }
    var drawY: Double { y + (1.5 * sin(seconds * 1.74 + 0.6) + 0.6 * sin(seconds * 2.9)) * energy }
    var drawAngle: Double { angle + (2.9 * sin(seconds * 1.46) + 1.5 * sin(seconds * 2.29 + 1)) * energy }
    var shimmer: Double { sin(seconds * 1.46) * energy }

    mutating func wake() { idle = 0 }

    /// 沉一下。`side` 正数往右歪。
    mutating func dip(side: Double = 0) {
        wake()
        vy += 230
        va += side * 95
        ring(1)
        ring(0.8, delay: 150)
        glow = 1
    }

    /// 晃一下。`direction` 正数往右。
    mutating func nudge(_ direction: Double, strength: Double = 1) {
        wake()
        va += direction * 110 * strength
        vx += direction * 26 * strength
        vy -= 34 * strength
        ring(0.6 * strength)
    }

    mutating func done() {
        nudge(1, strength: 1.15)
        ring(0.7, delay: 520)
    }

    mutating func undone() { nudge(-1, strength: 0.6) }

    mutating func grab() {
        wake()
        grabbed = true
        goalX = x
        goalY = y
    }

    /// 手指相对按下处的位移，向下为正。越远越拽不动。
    mutating func drag(dx: Double, dy: Double) {
        guard grabbed else { return }
        goalX = Self.rubber(dx, limit: dx < 0 ? Self.reachLeft : Self.reachRight)
        goalY = Self.rubber(dy, limit: dy < 0 ? Self.reachUp : Self.reachDown)
    }

    mutating func release() {
        guard grabbed else { return }
        grabbed = false
        va += min(max(-x * 2.6, -110), 110)
    }

    /// 点了水面：水纹推到浮标那儿它才荡。`distance` 是浮标平常位置减圆心。
    mutating func ripple(x atX: Double, y atY: Double, distance: Double) {
        wake()
        waves[nextWave] = Wave(born: clockMs, x: atX, y: atY, distance: distance, hit: false, live: true)
        nextWave = (nextWave + 1) % waves.count
    }

    private static func rubber(_ value: Double, limit: Double) -> Double { limit * value / (abs(value) + limit) }

    private mutating func ring(_ strength: Double, delay: Int = 0, at: Double = 0) {
        rings[nextRing] = Ring(born: clockMs + delay, strength: strength, x: at, live: true)
        nextRing = (nextRing + 1) % rings.count
    }

    mutating func advance(_ elapsed: TimeInterval) {
        guard elapsed > 0 else { return }
        carry += Int64(min(elapsed, Double(Self.maxFrameNanos) / 1e9) * 1e9)
        while carry >= Self.stepNanos {
            step()
            carry -= Self.stepNanos
        }
    }

    private mutating func step() {
        let dt = Double(Self.stepMs) / 1000
        func damping(_ stiffness: Double, _ ratio: Double) -> Double { 2 * ratio * stiffness.squareRoot() }
        clockMs += Self.stepMs
        for i in rings.indices where rings[i].live && clockMs - rings[i].born >= Self.ringMs { rings[i].live = false }
        for i in waves.indices where waves[i].live {
            let age = clockMs - waves[i].born
            if !waves[i].hit && Double(age) * Self.waveSpeed >= abs(waves[i].distance) - 18 {
                waves[i].hit = true
                nudge(waves[i].distance >= 0 ? 1 : -1, strength: min(max(1.15 - abs(waves[i].distance) / 260, 0.35), 1))
            }
            if age >= Self.waveSecondDelayMs + Self.waveMs { waves[i].live = false }
        }

        if grabbed { wake() }
        idle += dt
        fading = drifts ? 0 : fading + dt
        let stopping = max(idle - Self.idleSeconds, fading)
        if stopping <= 0 {
            energy += (1 - energy) * dt / 0.5
        } else {
            let left = min(max(1 - stopping / Self.settleSeconds, 0), 1)
            energy = min(energy, left * left * (3 - 2 * left))
        }
        glow = max(glow - dt / 0.9, 0)

        if grabbed {
            let c = damping(620, 0.82)
            vx += ((goalX - x) * 620 - vx * c) * dt
            vy += ((goalY - y) * 620 - vy * c) * dt
            let tilt = min(max(-vx * 0.055 - x * 0.12, -26), 26)
            va += ((tilt - angle) * 190 - va * 13.8) * dt
        } else {
            vx += (-x * 46 - vx * damping(46, 0.34)) * dt
            let high = y < -9
            vy += (-y * 88 - vy * damping(88, 0.21)) * dt
            va += (-angle * 60 - va * damping(60, 0.13)) * dt
            va -= min(max(paperVelocity, -900), 900) * 0.55 * dt
            // 从高处落回水里，溅一圈。
            if high && y + vy * dt >= -9 && vy > 60 { ring(min(max(vy / 190, 0.4), 1.1), at: x) }
        }
        x = min(max(x + vx * dt, -Self.reachLeft), Self.reachRight)
        y = min(max(y + vy * dt, -Self.reachUp), Self.reachDown)
        angle = min(max(angle + va * dt, -Self.maxAngle), Self.maxAngle)
    }

    /// 还要不要出下一帧。
    var needsFrames: Bool {
        (drifts && idle < Self.idleSeconds + Self.settleSeconds) || energy > 0 || grabbed || glow > 0 || paperVelocity != 0 ||
            abs(x) > 0.05 || abs(y) > 0.05 || abs(angle) > 0.1 || abs(vx) > 1 || abs(vy) > 1 || abs(va) > 1 ||
            rings.contains { $0.live } || waves.contains { $0.live }
    }

    /// 直接摆正停住。
    mutating func rest() {
        (x, y, angle) = (0, 0, 0)
        (vx, vy, va) = (0, 0, 0)
        carry = 0
        (energy, glow, paperVelocity) = (0, 0, 0)
        grabbed = false
        idle = Self.idleSeconds + Self.settleSeconds
        for i in rings.indices { rings[i].live = false }
        for i in waves.indices { waves[i].live = false }
    }
}

/// 浮标摆放：高、矮两档海面。横向按 347 设计宽度等比。
struct BuoySpot: Equatable {
    var x: CGFloat
    var height: CGFloat
    /// 水线离纸面上沿。
    var up: CGFloat

    /// `side` 见 `SeaGeometry.artOrigin`：很宽的画布上浮标跟着画走，和帆船的相对位置同手机。
    static func at(quiet: CGFloat, width: CGFloat, largeText: Bool, side: CGFloat = 0) -> BuoySpot {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * quiet }
        let x = mix(226, largeText ? 226 : 189) * SeaGeometry.artWidth(width) / 347
        return BuoySpot(x: SeaGeometry.artOrigin(width, side: side) + x, height: mix(54, 46), up: mix(19, 10))
    }

    /// 可碰区 60×68，中心在浮标身上。
    func hits(_ point: CGPoint, waterline: CGFloat, body: BuoyPhysics) -> Bool {
        let middle = waterline - 0.45 * height + body.y
        return abs(point.x - (x + body.x)) <= 30 && abs(point.y - middle) <= 34
    }
}

/// 按下之后是点、横着拨，还是别人的手势（竖滑归海景）。
enum SeaPress: Equatable {
    case undecided, grab, vertical

    static let slop: CGFloat = 8

    static func classify(dx: CGFloat, dy: CGFloat, onBuoy: Bool) -> SeaPress {
        guard hypot(dx, dy) > slop else { return .undecided }
        if abs(dx) > abs(dy) { return onBuoy ? .grab : .undecided }
        return .vertical
    }
}
