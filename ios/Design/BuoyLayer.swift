import Observation
import QuartzCore
import SwiftUI

/// 浮标的出帧驱动。只有看得见、允许动、且还有东西在动时才挂显示链接，其余时间一个定时器也不留。
@MainActor
@Observable
final class BuoyDriver {
    private(set) var frame = 0
    @ObservationIgnored private(set) var body = BuoyPhysics()
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var proxy: DisplayLinkProxy?
    @ObservationIgnored private var lastTime: CFTimeInterval = 0
    @ObservationIgnored private var lastCollapse: CGFloat = 0
    @ObservationIgnored private var collapse: CGFloat = 0
    @ObservationIgnored private var arrived = false

    /// 画出来时记下的位置，手势读。
    @ObservationIgnored var spot = BuoySpot(x: 0, height: 54, up: 19)
    @ObservationIgnored var waterline: CGFloat = 0
    @ObservationIgnored var horizon: CGFloat = 0

    /// 海面看得见、应用在前台、没开写字面板和浮层。
    @ObservationIgnored private(set) var visible = false
    @ObservationIgnored private(set) var reduceMotion = false

    func configure(visible: Bool, reduceMotion: Bool, lowPower: Bool) {
        self.reduceMotion = reduceMotion
        body.drifts = !lowPower
        let was = self.visible
        self.visible = visible && !reduceMotion
        if !self.visible {
            stop()
            body.release()
            body.rest()
            redraw()
        } else if !was {
            if arrived { body.wake() } else { body.nudge(1, strength: 0.9) }
            arrived = true
            start()
        } else {
            start()
        }
    }

    private func redraw() { frame &+= 1 }

    /// 事件只在看得见时收，过后不补播。
    private func act(_ change: (inout BuoyPhysics) -> Void) {
        guard visible else { return }
        change(&body)
        start()
    }

    func wake() { act { $0.wake() } }
    func saved() { act { $0.dip() } }
    func dip(side: Double) { act { $0.dip(side: side) } }
    func done() { act { $0.done() } }
    func undone() { act { $0.undone() } }
    func ripple(x: Double, y: Double, distance: Double) { act { $0.ripple(x: x, y: y, distance: distance) } }
    func grab() { act { $0.grab() } }
    func drag(dx: Double, dy: Double) { act { $0.drag(dx: dx, dy: dy) } }
    func release() { act { $0.release() } }

    /// 收放海面时按纸面速度歪一下。
    func paperMoved(to value: CGFloat) {
        collapse = value
        wake()
    }

    private func start() {
        guard visible, link == nil, body.needsFrames else { return }
        let proxy = DisplayLinkProxy { [weak self] time in
            guard let self else { return false }
            self.tick(time)
            return true
        }
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.proxy = proxy
        self.link = link
        lastTime = 0
        lastCollapse = collapse
    }

    private func stop() {
        link?.invalidate()
        link = nil
        proxy = nil
    }

    private func tick(_ time: CFTimeInterval) {
        let elapsed = lastTime == 0 ? 1.0 / 60 : time - lastTime
        lastTime = time
        let moved = collapse - lastCollapse
        lastCollapse = collapse
        let speed = (body.paperVelocity + Double(moved) / max(elapsed, 0.001)) / 2
        body.paperVelocity = abs(speed) < 1 ? 0 : speed
        body.advance(elapsed)
        if !body.needsFrames {
            stop()
            body.rest()
        }
        redraw()
    }
}

/// 显示链接持有目标，用代理避免和驱动互相持有；驱动没了就自己停掉。
private final class DisplayLinkProxy: NSObject {
    private let onFrame: @MainActor (CFTimeInterval) -> Bool
    init(_ onFrame: @escaping @MainActor (CFTimeInterval) -> Bool) { self.onFrame = onFrame }

    @objc func step(_ link: CADisplayLink) {
        let time = link.timestamp
        if !MainActor.assumeIsolated({ onFrame(time) }) { link.invalidate() }
    }
}

/// 海景之上、海面文字和纸面之下的独立图层；逐帧只重画自己。
struct BuoyLayer: View {
    let driver: BuoyDriver
    var width: CGFloat
    var height: CGFloat
    var paperTop: CGFloat
    var seaExtra: CGFloat
    var quiet: Bool
    var largeText: Bool
    var night: Double
    /// 做完最后一条时日头落下的进度 0...1。
    var sunset: Double
    /// 同 `SeaScene.side`。
    var side: CGFloat = 0

    var body: some View {
        BuoyCanvas(driver: driver, paperTop: paperTop, seaExtra: seaExtra, quiet: quiet ? 1 : 0,
                   largeText: largeText, night: night, sunset: sunset, side: side)
            .frame(width: width, height: height)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

/// `quiet` 可动画，海面高矮变化时浮标跟着过渡。
private struct BuoyCanvas: View, Animatable {
    let driver: BuoyDriver
    var paperTop: CGFloat
    var seaExtra: CGFloat
    var quiet: Double
    let largeText: Bool
    let night: Double
    var sunset: Double
    let side: CGFloat

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, AnimatablePair<Double, Double>>> {
        get { .init(paperTop, .init(seaExtra, .init(quiet, sunset))) }
        set {
            paperTop = newValue.first
            seaExtra = newValue.second.first
            quiet = newValue.second.second.first
            sunset = newValue.second.second.second
        }
    }

    var body: some View {
        let frame = driver.frame
        Canvas { context, size in
            _ = frame
            let spot = BuoySpot.at(quiet: quiet, width: size.width, largeText: largeText, side: side)
            let waterline = paperTop - spot.up
            let horizon = paperTop + seaExtra - (SeaGeometry.paperTopDesignY - SeaGeometry.horizonDesignY) * SeaGeometry.artWidth(size.width) / 412
            driver.spot = spot
            driver.waterline = waterline
            driver.horizon = horizon
            BuoyArt.draw(context, body: driver.body, spot: spot, waterline: waterline, horizon: horizon,
                         night: night, sunset: sunset)
        }
    }
}

/// 浮标、倒影和脚下水纹的画法，按一份物理状态画一帧。同 Mac 版 BuoyArt。
enum BuoyArt {
    private static let grid = 360.0
    private static let hull = SVGPath.path("M332 650L378 430C386 392 416 368 456 368L568 368C608 368 638 392 646 430L692 650Z")
    /// 水线 y 589，以下按浪形裁掉。
    private static let water = SVGPath.path("M-900 -1400H1924V589L992 589T800 589Q704 561 608 589T416 589T224 589L-900 589Z")

    static func draw(_ context: GraphicsContext, body: BuoyPhysics, spot: BuoySpot, waterline: CGFloat,
                     horizon: CGFloat, night: Double, sunset: Double) {
        let scale = spot.height / grid
        let lift = body.drawY, angle = body.drawAngle
        let center = spot.x + body.drawX
        let dark = night >= 0.5

        ripples(context, body: body, x: spot.x, water: waterline, horizon: horizon, dark: dark)

        let fade = min(max(1 + lift / 26, 0.25), 1)
        let reflection: UInt32 = dark ? 0x7E3B33 : 0xB9523B
        for (i, (drop, span, alpha)) in [(6.5, 1.0, 0.42), (10.0, 0.72, 0.3), (13.5, 0.42, 0.2)].enumerated() {
            let shift = sin(body.seconds * 1.9 + Double(i) * 1.3) * 1.8 * body.energy - angle * 0.12 * Double(i + 1)
            let half = scale * 150 * span * fade
            var line = Path()
            line.move(to: CGPoint(x: center - half + shift, y: waterline + drop))
            line.addLine(to: CGPoint(x: center + half + shift, y: waterline + drop))
            context.stroke(line, with: .color(Color(tideRGB: reflection, alpha: alpha * fade)),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }

        // 夜里或落日以后，环心亮一点灯。
        let lit = max(night, sunset)
        let light = lit * (0.72 + 0.16 * body.shimmer + 0.5 * body.glow)
        if light > 0 {
            let radians = angle * .pi / 180
            let at = CGPoint(x: center + sin(radians) * 326 * scale,
                             y: waterline + 19 * scale + lift - cos(radians) * 326 * scale)
            let strength = min(max(light * (0.55 + 0.45 * night), 0), 1)
            let glow = Color(tideRGB: 0xFFE7A4)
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
        let ring = Color(tideRGB: dark ? 0xDCE8E2 : 0x204753)
        // 拎高了露出的锚链。
        floating.fill(Path(CGRect(x: 486, y: 640, width: 52, height: 44)), with: .color(ring))
        for i in 0..<4 {
            floating.stroke(Path(ellipseIn: CGRect(x: 501, y: 685 + 36 * Double(i), width: 22, height: 40)),
                            with: .color(ring), lineWidth: 13)
        }
        if light > 0 {
            floating.fill(Path(ellipseIn: CGRect(x: 482, y: 252, width: 60, height: 60)),
                          with: .color(Color(tideRGB: 0xFFF2B7, alpha: min(light * 1.2, 1))))
        }
        floating.stroke(Path(ellipseIn: CGRect(x: 466, y: 236, width: 92, height: 92)), with: .color(ring), lineWidth: 32)
        floating.fill(Path(roundedRect: CGRect(x: 478, y: 328, width: 68, height: 48), cornerRadius: 14), with: .color(ring))
        floating.clip(to: hull)
        let blocks: [(UInt32, CGRect)] = [
            (0xE8593A, CGRect(x: 320, y: 364, width: 384, height: 296)),
            (0xC94A2F, CGRect(x: 540, y: 364, width: 164, height: 296)),
            (0xFFF9E4, CGRect(x: 320, y: 476, width: 384, height: 71)),
            (0xDCE8DC, CGRect(x: 540, y: 476, width: 164, height: 71)),
        ]
        for (rgb, rect) in blocks {
            floating.fill(Path(rect), with: .color(Color(tideRGB: rgb)))
        }

        model.stroke(foam(lift: lift, spring: body.y), with: .color(Color(tideRGB: dark ? 0xBFE3DA : 0xF7FFF2, alpha: 0.9)),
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

    private static func ripples(_ context: GraphicsContext, body: BuoyPhysics, x: CGFloat, water: CGFloat,
                                horizon: CGFloat, dark: Bool) {
        var clipped = context
        clipped.clip(to: Path(CGRect(x: -10_000, y: horizon, width: 30_000, height: max(0, water + 200 - horizon))))
        let color: UInt32 = dark ? 0xBFE3DA : 0xF7FFF2
        let drift = body.drawX - body.x
        func oval(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, alpha: Double, width: CGFloat) {
            clipped.stroke(Path(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: 2 * rx, height: 2 * ry)),
                           with: .color(Color(tideRGB: color, alpha: alpha)), lineWidth: width)
        }
        for ring in body.rings where ring.live && body.clockMs >= ring.born {
            let t = min(Double(body.clockMs - ring.born) / Double(BuoyPhysics.ringMs), 1)
            let spread = 1 - pow(1 - t, 3)
            let size = 0.6 + 0.4 * ring.strength
            oval(x + ring.x + drift, water + 5, (20 + 54 * spread) * size, (2.5 + 8 * spread) * size,
                 alpha: (1 - t) * 0.9 * min(1, ring.strength), width: 2.8 - 2.1 * spread)
        }
        for wave in body.waves where wave.live {
            for i in 0..<2 {
                let age = body.clockMs - wave.born - i * BuoyPhysics.waveSecondDelayMs
                if age <= 0 || age > BuoyPhysics.waveMs { continue }
                let t = Double(age) / Double(BuoyPhysics.waveMs)
                let radius = Double(age) * 0.17
                oval(wave.x, wave.y, radius, radius * 0.15, alpha: (1 - t) * (i == 0 ? 0.8 : 0.5), width: 2.2 - 1.6 * t)
            }
        }
    }
}
