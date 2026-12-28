import AppKit
import Observation
import SwiftUI

// 首页浮标：物理、出帧驱动、画法和拖拽热区。漂浮和事件反馈沿用安卓的物理参数。

/// 浮标的物理。长度是 pt，角度是度，时间是毫秒。固定 4 毫秒一步积分，和刷新率无关。
struct BuoyBody {
    static let stepMs = 4
    private static let stepSeconds = Double(stepMs) / 1000
    /// 一帧最多补这么久，卡顿或长时间没出帧也不会飞掉。
    private static let maxFrameSeconds = 0.048
    /// 没人碰这么久以后开始停稳，再用这么久停下来。
    static let idleSeconds = 30.0
    static let settleSeconds = 1.6
    static let reachLeft = 24.0, reachRight = 46.0, reachUp = 34.0, reachDown = 24.0
    static let maxAngle = 30.0
    static let voiceLift = 13.0
    static let ringMs = 1100
    private static let maxReleaseSpeed = 120.0

    struct Ring {
        var born = 0
        var strength = 0.0
        /// 离浮标平常位置的横向距离。
        var x = 0.0
        var live = false
        var awaitsPosition = false
    }

    private struct Grab {
        let x: Double
        let y: Double
        let angle: Double
        var time: TimeInterval
        var vx = 0.0, vy = 0.0
        var stillFor = 0.0
    }

    private(set) var x = 0.0, y = 0.0, angle = 0.0
    private var vx = 0.0, vy = 0.0, va = 0.0
    private(set) var clockMs = 0
    private var carry = 0.0
    private var driftMs = 0
    private var idle = 0.0
    /// 漂的幅度，0 是停稳。
    private(set) var energy = 1.0
    /// 刚沉过的余光，0...1。
    private(set) var glow = 0.0
    private var level = 0.0, presence = 0.0
    private var grip: Grab?
    private var returningFromDrag = false
    private var splashArmed = false
    var grabbed: Bool { grip != nil }

    /// 下面三个由外面写入。`drifts` 为假时（不是主窗口、低电量）漂慢慢停下，事件动作照常。
    var drifts = true
    private var fading = 0.0
    var recording = false
    var volume = 0.0

    private(set) var rings = [Ring](repeating: Ring(), count: 8)
    private var nextRing = 0

    var seconds: Double { Double(driftMs) / 1000 }
    private var time: TimeInterval { Double(clockMs) / 1000 }
    /// 画出来的位置和角度：弹簧的位移叠上几道周期不同的慢浪。
    var drawX: Double { x + 1.6 * sin(seconds * 0.61) * energy }
    var drawY: Double { y + (1.5 * sin(seconds * 1.74 + 0.6) + 0.6 * sin(seconds * 2.9)) * energy }
    var drawAngle: Double { angle + (2.9 * sin(seconds * 1.46) + 1.5 * sin(seconds * 2.29 + 1)) * energy }
    var shimmer: Double { sin(seconds * 1.46) * energy }
    var voice: Double { level * presence }

    mutating func wake() { idle = 0 }

    /// 沉一下。`side` 正数往右歪。
    mutating func dip(side: Double = 0) {
        wake()
        if !grabbed {
            returningFromDrag = false
            vy += 230
        }
        va += side * 95
        ring(1)
        ring(0.8, delay: 150)
        glow = 1
    }

    /// 晃一下。`direction` 正数往右。
    mutating func nudge(_ direction: Double, strength: Double = 1) {
        wake()
        va += direction * 110 * strength
        if !grabbed {
            returningFromDrag = false
            vx += direction * 26 * strength
            vy -= 34 * strength
        }
        ring(0.6 * strength)
    }

    mutating func done() {
        nudge(1, strength: 1.15)
        ring(0.7, delay: 520)
    }

    mutating func undone() { nudge(-1, strength: 0.6) }

    mutating func grab(at timestamp: TimeInterval? = nil) {
        guard !grabbed else { return }
        wake()
        grip = Grab(x: x, y: y, angle: angle, time: timestamp ?? time)
        (vx, vy, va) = (0, 0, 0)
        splashArmed = y < -12
    }

    /// 入参是相对按下处的位移。平常直接跟手，靠近行程边缘再逐渐收紧。
    mutating func drag(dx: Double, dy: Double, at timestamp: TimeInterval? = nil) {
        guard var grip else { return }
        let oldX = x, oldY = y
        x = grip.x + Self.resisted(dx, room: dx < 0 ? Self.reachLeft + grip.x : Self.reachRight - grip.x)
        y = grip.y + Self.resisted(dy, room: dy < 0 ? Self.reachUp + grip.y : Self.reachDown - grip.y)
        let now = timestamp ?? time
        let elapsed = now - grip.time
        if elapsed > 0 {
            // 速度取自实际位移和事件时间。限制异常尖峰，再滤掉输入抖动。
            let sample = Self.limitedVelocity(x: (x - oldX) / elapsed, y: (y - oldY) / elapsed, limit: 320)
            let weight = 1 - exp(-elapsed / 0.014)
            grip.vx += (sample.x - grip.vx) * weight
            grip.vy += (sample.y - grip.vy) * weight
            grip.time = now
            grip.stillFor = 0
            splash(fromX: oldX, y: oldY, speed: sample.y)
        }
        self.grip = grip
    }

    mutating func release(at timestamp: TimeInterval? = nil, carryingVelocity: Bool = true) {
        guard let grip else { return }
        self.grip = nil
        returningFromDrag = true
        let age = max((timestamp ?? time) - grip.time, 0)
        // 松手前停住了就让速度消散；快速拖动的延续也受控。
        let carry = carryingVelocity && age < 0.12 ? 0.65 * exp(-max(age - 0.024, 0) / 0.025) : 0
        (vx, vy) = Self.limitedVelocity(x: grip.vx * carry, y: grip.vy * carry, limit: Self.maxReleaseSpeed)
        va = min(max(va, -95), 95)
    }

    private static func resisted(_ delta: Double, room: Double) -> Double {
        let free = room / 2
        let excess = abs(delta) - free
        guard excess > 0 else { return delta }
        let distance = free + free * (excess / (free + excess))
        return delta < 0 ? -distance : distance
    }

    private static func limitedVelocity(x: Double, y: Double, limit: Double) -> (x: Double, y: Double) {
        let speed = hypot(x, y)
        guard speed > limit else { return (x, y) }
        let scale = limit / speed
        return (x * scale, y * scale)
    }

    private mutating func ring(_ strength: Double, delay: Int = 0, at: Double? = nil) {
        rings[nextRing] = Ring(born: clockMs + delay, strength: strength, x: at ?? drawX,
                               live: true, awaitsPosition: delay > 0)
        nextRing = (nextRing + 1) % rings.count
    }

    private mutating func splash(fromX oldX: Double, y oldY: Double, speed: Double) {
        if y < -12 { splashArmed = true }
        guard splashArmed, oldY < -9, y >= -9 else { return }
        splashArmed = false
        guard speed > 28 else { return }
        let crossing = oldX + (x - oldX) * ((-9 - oldY) / (y - oldY))
        ring(min(max(speed / 190, 0.4), 1.1), at: crossing + (drawX - x))
    }

    mutating func advance(_ elapsed: TimeInterval) {
        guard elapsed > 0 else { return }
        carry += min(elapsed, Self.maxFrameSeconds)
        // 余数跨帧保留，避免 1/30、1/60 或 1/120 秒反复取整丢掉一个完整步长。
        let steps = Int((carry / Self.stepSeconds + 1e-9).rounded(.down))
        carry = max(carry - Double(steps) * Self.stepSeconds, 0)
        for _ in 0..<steps { step() }
    }

    private mutating func step() {
        let dt = Self.stepSeconds
        func damping(_ stiffness: Double, _ ratio: Double) -> Double { 2 * ratio * stiffness.squareRoot() }
        clockMs += Self.stepMs

        if recording { wake() }
        idle += dt
        // 停下的原因有两个：没人碰够久了，或者不许漂了。都用同一段时间收到 0。
        fading = drifts ? 0 : fading + dt
        let stopping = max(idle - Self.idleSeconds, fading)
        // 按住时把慢浪停在当前相位，水纹和灯光仍可以继续。
        if grabbed {
            wake()
        } else if stopping <= 0 {
            energy += (1 - energy) * dt / 0.5
        } else {
            let left = min(max(1 - stopping / Self.settleSeconds, 0), 1)
            energy = min(energy, left * left * (3 - 2 * left))
        }
        glow = max(glow - dt / 0.9, 0)
        presence += ((recording ? 1 : 0) - presence) * dt * 9
        level += recording ? (volume - level) * dt * 14 : -level * dt * 8

        if var grip {
            grip.stillFor += dt
            let pull = -grip.vx * exp(-max(grip.stillFor - 0.024, 0) / 0.04) * 0.045 - (x - grip.x) * 0.12
            let tilt = min(max(grip.angle + pull, -Self.maxAngle), Self.maxAngle)
            va += ((tilt - angle) * 190 - va * 13.8) * dt
            self.grip = grip
        } else {
            driftMs += Self.stepMs
            let oldX = x, oldY = y
            vx += (-x * 46 - vx * damping(46, returningFromDrag ? 0.76 : 0.34)) * dt
            vy += ((-Self.voiceLift * voice - y) * 88 - vy * damping(88, returningFromDrag ? 0.62 : 0.21)) * dt
            va += (-angle * 60 - va * damping(60, returningFromDrag ? 0.57 : 0.13)) * dt
            let nextX = x + vx * dt, nextY = y + vy * dt
            x = min(max(nextX, -Self.reachLeft), Self.reachRight)
            y = min(max(nextY, -Self.reachUp), Self.reachDown)
            if x != nextX { vx = 0 }
            let landingSpeed = vy
            if y != nextY { vy = 0 }
            if returningFromDrag {
                splash(fromX: oldX, y: oldY, speed: landingSpeed)
            } else if oldY < -9 && y >= -9 && landingSpeed > 60 {
                ring(min(max(landingSpeed / 190, 0.4), 1.1))
            }
        }
        angle = min(max(angle + va * dt, -Self.maxAngle), Self.maxAngle)
        if !hasSpringMotion { returningFromDrag = false }
        for i in rings.indices where rings[i].live {
            let age = clockMs - rings[i].born
            if age >= Self.ringMs {
                rings[i].live = false
            } else if age >= 0 && rings[i].awaitsPosition {
                // 延迟的水纹在真正出现时才记下浮标所在的位置。
                rings[i].x = drawX
                rings[i].awaitsPosition = false
            }
        }
    }

    /// 还要不要出下一帧。
    var needsFrames: Bool {
        (drifts && idle < Self.idleSeconds + Self.settleSeconds) || energy > 0 || isActing
    }

    /// 除了漂以外还有东西在动。
    var isActing: Bool {
        grabbed || recording || presence > 0.01 || glow > 0 || hasSpringMotion || rings.contains { $0.live }
    }

    private var hasSpringMotion: Bool {
        abs(x) > 0.05 || abs(y) > 0.05 || abs(angle) > 0.1 || abs(vx) > 1 || abs(vy) > 1 || abs(va) > 1
    }

    /// 直接摆正停住。
    mutating func rest() {
        (x, y, angle) = (0, 0, 0)
        (vx, vy, va) = (0, 0, 0)
        carry = 0
        (energy, glow, level, presence) = (0, 0, 0, 0)
        (recording, returningFromDrag, splashArmed) = (false, false, false)
        grip = nil
        idle = Self.idleSeconds + Self.settleSeconds
        for i in rings.indices { rings[i].live = false }
    }
}

/// 出帧的来源；正式环境是显示链接。
@MainActor
protocol BuoyFrameSource: AnyObject {
    var framesPerSecond: Float { get set }
    func invalidate()
}

/// 浮标的可观察驱动。只有看得见、允许动、且还有东西在动时才持有出帧源；其余时间一个定时器也不留。
/// 主窗口且不是低电量时才漂；看得见但不是主窗口时漂慢慢停下，事件动作照常。
@MainActor @Observable
final class BuoyDriver {
    private(set) var body: BuoyBody
    private(set) var grabbing = false
    var isRunning: Bool { source != nil }

    init() {
        var still = BuoyBody()
        still.rest()
        still.drifts = false
        body = still
    }

    /// 由场景视图提供：建一个出帧源，每帧带着时间间隔回调。
    @ObservationIgnored var makeSource: ((@escaping (TimeInterval) -> Void) -> BuoyFrameSource?)? {
        didSet { stop(); resume() }
    }
    @ObservationIgnored private var source: BuoyFrameSource?
    @ObservationIgnored private var pressIsDown: (() -> Bool)?
    @ObservationIgnored private var missingPressSeconds: TimeInterval?

    /// 窗口在屏幕上：没被挡住、没最小化、视图还在窗口里。看不见就立刻摆正停住，过后不补播。
    @ObservationIgnored var windowVisible = false {
        didSet {
            guard windowVisible != oldValue else { return }
            if windowVisible { resumeDrift() } else { halt() }
        }
    }
    @ObservationIgnored var windowKey = false {
        didSet {
            guard windowKey != oldValue else { return }
            if !windowKey { cancelGrab() }
            updateDrift()
        }
    }
    /// 减弱动态效果：浮标静止，事件动作不播。
    @ObservationIgnored var reduceMotion = false {
        didSet {
            guard reduceMotion != oldValue else { return }
            if reduceMotion { halt() } else { resumeDrift() }
        }
    }
    @ObservationIgnored var lowPower = false {
        didSet {
            guard lowPower != oldValue else { return }
            updateDrift()
        }
    }

    private func updateDrift() {
        body.drifts = windowKey && !lowPower
        resumeDrift()
    }

    /// 能漂的时候从当前姿态接着漂；不能漂时什么都不叫醒。
    private func resumeDrift() {
        if body.drifts { wake() }
    }

    /// 录音音量 0...1；nil 表示没在录。
    var level: Double? {
        get { body.recording ? body.volume : nil }
        set {
            guard allowed, newValue != nil || body.recording else { return }
            if newValue != nil && !body.recording { cancelGrab() }
            body.recording = newValue != nil
            body.volume = min(max(newValue ?? 0, 0), 1)
            body.wake()
            resume()
        }
    }

    private var allowed: Bool { windowVisible && !reduceMotion }

    func wake() { act { $0.wake() } }
    func dip(side: Double = 0) { act { $0.dip(side: side) } }
    func nudge(_ direction: Double, strength: Double = 1) { act { $0.nudge(direction, strength: strength) } }
    func done() { act { $0.done() } }
    func undone() { act { $0.undone() } }

    func grab(at timestamp: TimeInterval? = nil, pressIsDown: (() -> Bool)? = nil) {
        guard allowed, !grabbing else { return }
        self.pressIsDown = pressIsDown
        body.grab(at: timestamp)
        grabbing = true
        resume()
    }

    func drag(dx: Double, dy: Double, at timestamp: TimeInterval? = nil) {
        guard grabbing else { return }
        act { $0.drag(dx: dx, dy: dy, at: timestamp) }
    }

    func release(at timestamp: TimeInterval? = nil) { endGrab(at: timestamp, carryingVelocity: true) }

    func cancelGrab() { endGrab(at: nil, carryingVelocity: false) }

    private func endGrab(at timestamp: TimeInterval?, carryingVelocity: Bool) {
        guard grabbing else { return }
        clearPress()
        act { $0.release(at: timestamp, carryingVelocity: carryingVelocity) }
    }

    private func clearPress() {
        grabbing = false
        pressIsDown = nil
        missingPressSeconds = nil
    }

    private func act(_ change: (inout BuoyBody) -> Void) {
        guard allowed else { return }
        change(&body)
        resume()
    }

    func tick(_ elapsed: TimeInterval) {
        guard allowed else { return }
        if let pressIsDown {
            // 鼠标状态可能先于 mouseUp 到达，给窗口事件一次正常结束的机会。
            if pressIsDown() {
                missingPressSeconds = nil
            } else {
                let missing = missingPressSeconds.map { $0 + elapsed } ?? 0
                missingPressSeconds = missing
                if missing >= 0.032 { cancelGrab() }
            }
        }
        body.advance(elapsed)
        if body.needsFrames { pace() } else { halt() }
    }

    private func resume() {
        guard allowed, body.needsFrames else { return }
        if source == nil { source = makeSource? { [weak self] in self?.tick($0) } }
        pace()
    }

    /// 只剩慢浪在漂时 30 帧就够，有动作时 60。
    private func pace() {
        let rate: Float = body.isActing ? 60 : 30
        if source?.framesPerSecond != rate { source?.framesPerSecond = rate }
    }

    private func stop() {
        source?.invalidate()
        source = nil
    }

    private func halt() {
        stop()
        clearPress()
        body.rest()
    }
}

/// 浮标摆在哪里：`x` 是中轴，`height` 是按网格高度缩放的身高，`up` 是水线离纸面上沿的距离。
struct SeaBuoy: Equatable {
    var x: CGFloat
    var height: CGFloat
    var up: CGFloat

    /// 主窗口高海面（272、200）。`anchor` 是分隔线。
    static func tall(anchor: CGFloat) -> SeaBuoy { SeaBuoy(x: 234 * anchor / 352, height: 54, up: 19) }
    /// 主窗口矮海面（164）。
    static func quiet(anchor: CGFloat) -> SeaBuoy { SeaBuoy(x: 262 * anchor / 352 - 14, height: 44, up: 11) }
}

/// 浮标、倒影和脚下水纹的画法，纯函数式地按一份 `BuoyBody` 画一帧。
enum BuoyArt {
    static let grid = 360.0
    private static let bodyPath = SVGPath.path("M332 650L378 430C386 392 416 368 456 368L568 368C608 368 638 392 646 430L692 650Z")
    /// 水线 y 589，以下按浪形裁掉。
    private static let water = SVGPath.path("M-900 -1400H1924V589L992 589T800 589Q704 561 608 589T416 589T224 589L-900 589Z")

    static func draw(_ context: GraphicsContext, body: BuoyBody, spot: SeaBuoy, waterline: CGFloat,
                     horizon: CGFloat, night: Double, sunset: Double,
                     onPaper: Bool = false) {
        let scale = spot.height / grid
        let lift = body.drawY, angle = body.drawAngle
        let center = spot.x + body.drawX
        let dark = night >= 0.5

        ripples(context, body: body, x: spot.x, water: waterline, horizon: horizon, dark: dark)

        // 倒影三道短线；水线太贴纸沿时下面几道不画。
        let fade = min(max(1 + lift / 26, 0.25), 1)
        let reflection = Color(rgb: dark ? 0x7E3B33 : 0xB9523B)
        for (i, (drop, span, alpha)) in [(6.5, 1, 0.42), (10, 0.72, 0.3), (13.5, 0.42, 0.2)].enumerated() where drop < spot.up - 1.5 {
            let shift = sin(body.seconds * 1.9 + Double(i) * 1.3) * 1.8 * body.energy - angle * 0.12 * Double(i + 1)
            let half = scale * 150 * span * fade
            var line = Path()
            line.move(to: CGPoint(x: center - half + shift, y: waterline + drop))
            line.addLine(to: CGPoint(x: center + half + shift, y: waterline + drop))
            context.stroke(line, with: .color(reflection.opacity(alpha * fade)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }

        // 夜里或落日以后，环心亮一点灯。
        let lit = max(night, sunset)
        let light = lit * (0.72 + 0.16 * body.shimmer + 0.5 * body.glow + 0.5 * body.voice)
        if light > 0 {
            let radians = angle * .pi / 180
            let at = CGPoint(x: center + sin(radians) * 326 * scale,
                             y: waterline + 19 * scale + lift - cos(radians) * 326 * scale)
            let strength = min(max(light * (0.55 + 0.45 * night), 0), 1)
            let glow = Color(rgb: 0xFFE7A4)
            context.fill(Path(ellipseIn: CGRect(x: at.x - 25, y: at.y - 25, width: 50, height: 50)), with: .radialGradient(
                Gradient(stops: [.init(color: glow.opacity(0.85 * strength), location: 0),
                                 .init(color: glow.opacity(0.28 * strength), location: 0.35),
                                 .init(color: glow.opacity(0), location: 1)]),
                center: at, startRadius: 0, endRadius: 25))
        }

        var model = context
        model.translateBy(x: center - 512 * scale, y: waterline - 589 * scale)
        model.scaleBy(x: scale, y: scale)

        var floating = model
        floating.clip(to: water)
        floating.translateBy(x: 0, y: lift / scale)
        floating.translateBy(x: 512, y: 608)
        floating.rotate(by: .degrees(angle))
        floating.translateBy(x: -512, y: -608)
        let ring = Color(rgb: dark ? 0xDCE8E2 : 0x204753)
        // 拎高了露出的锚链。
        floating.fill(Path(CGRect(x: 486, y: 640, width: 52, height: 44)), with: .color(ring))
        for i in 0..<4 {
            floating.stroke(Path(ellipseIn: CGRect(x: 501, y: 685 + 36 * Double(i), width: 22, height: 40)),
                            with: .color(ring), lineWidth: 13)
        }
        if light > 0 {
            floating.fill(Path(ellipseIn: CGRect(x: 482, y: 252, width: 60, height: 60)),
                          with: .color(Color(rgb: 0xFFF2B7).opacity(min(light * 1.2, 1))))
        }
        floating.stroke(Path(ellipseIn: CGRect(x: 466, y: 236, width: 92, height: 92)), with: .color(ring), lineWidth: 32)
        floating.fill(Path(roundedRect: CGRect(x: 478, y: 328, width: 68, height: 48), cornerRadius: 14, style: .circular),
                      with: .color(ring))
        floating.clip(to: bodyPath)
        for (rgb, rect) in [(0xE8593A, CGRect(x: 320, y: 364, width: 384, height: 296)),
                            (0xC94A2F, CGRect(x: 540, y: 364, width: 164, height: 296)),
                            (0xFFF9E4, CGRect(x: 320, y: 476, width: 384, height: 71)),
                            (0xDCE8DC, CGRect(x: 540, y: 476, width: 164, height: 71))] as [(UInt32, CGRect)] {
            floating.fill(Path(rect), with: .color(Color(rgb: rgb)))
        }

        // 画在纸上时由画的人自己配波纹，白浪花在纸上看着是多出来的一条
        if onPaper { return }
        model.stroke(foam(lift: lift, spring: body.y), with: .color(Color(rgb: dark ? 0xBFE3DA : 0xF7FFF2).opacity(0.9)),
                     style: StrokeStyle(lineWidth: 20, lineCap: .round))
    }

    /// 脚下的浪花；拎离水面后收窄。
    private static func foam(lift: Double, spring: Double) -> Path {
        let rise = min(max((-lift - 7) / 7, 0), 1)
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * rise }
        let from = mix(250, 392), first = mix(330, 430), middle = mix(416, 470), later = mix(608, 556), end = mix(780, 632)
        let crest = 586 + (lift - spring) * 4
        var path = Path()
        path.move(to: CGPoint(x: from, y: 612))
        path.addQuadCurve(to: CGPoint(x: middle, y: 612), control: CGPoint(x: first, y: crest))
        path.addQuadCurve(to: CGPoint(x: later, y: 612), control: CGPoint(x: 2 * middle - first, y: 1224 - crest))
        path.addQuadCurve(to: CGPoint(x: end, y: 612), control: CGPoint(x: 2 * later - 2 * middle + first, y: crest))
        return path
    }

    private static func ripples(_ context: GraphicsContext, body: BuoyBody, x: CGFloat, water: CGFloat,
                                horizon: CGFloat, dark: Bool) {
        var clipped = context
        clipped.clip(to: Path(CGRect(x: -10_000, y: horizon, width: 30_000, height: max(0, water + 200 - horizon))))
        let color = Color(rgb: dark ? 0xBFE3DA : 0xF7FFF2)
        for ring in body.rings where ring.live && body.clockMs >= ring.born {
            let t = min(Double(body.clockMs - ring.born) / Double(BuoyBody.ringMs), 1)
            let spread = 1 - pow(1 - t, 3)
            let size = 0.6 + 0.4 * ring.strength
            let rx = (20 + 54 * spread) * size, ry = (2.5 + 8 * spread) * size
            clipped.stroke(
                Path(ellipseIn: CGRect(x: x + ring.x - rx, y: water + 5 - ry, width: 2 * rx, height: 2 * ry)),
                with: .color(color.opacity((1 - t) * 0.9 * min(1, ring.strength))),
                lineWidth: 2.8 - 2.1 * spread)
        }
    }
}

/// 浮标的拖拽热区：自己接鼠标，不让窗口跟着拖走。
struct BuoyHandle: NSViewRepresentable {
    let driver: BuoyDriver

    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ view: HandleView, context: Context) { view.driver = driver }

    final class HandleView: NSView {
        var driver: BuoyDriver?
        private var start: NSPoint?
        private var lastLocation = NSPoint.zero
        private var moved = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            start = nil
            guard let driver else { return }
            driver.cancelGrab()
            let pressedWindow = window
            driver.grab(at: event.timestamp, pressIsDown: { [weak self, weak pressedWindow] in
                pressedWindow != nil && self?.window === pressedWindow && NSApp.isActive && NSEvent.pressedMouseButtons & 1 != 0
            })
            guard driver.grabbing else { return }
            start = event.locationInWindow
            lastLocation = event.locationInWindow
            moved = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start, let driver, driver.grabbing else { return }
            lastLocation = event.locationInWindow
            let dx = event.locationInWindow.x - start.x, dy = start.y - event.locationInWindow.y
            moved = moved || hypot(dx, dy) > 4
            driver.drag(dx: dx, dy: dy, at: event.timestamp)
        }

        override func mouseUp(with event: NSEvent) {
            guard start != nil else { return }
            defer { start = nil }
            guard let driver, driver.grabbing else { return }
            // 有的设备会把最后一点位移合并到 mouseUp。
            if event.locationInWindow != lastLocation { mouseDragged(with: event) }
            if moved {
                driver.release(at: event.timestamp)
            } else {
                driver.cancelGrab()
                // 点左边往右歪，点右边往左歪。
                let x = convert(event.locationInWindow, from: nil).x
                driver.dip(side: min(max((bounds.midX - x) / 14, -1), 1))
            }
        }
    }
}
