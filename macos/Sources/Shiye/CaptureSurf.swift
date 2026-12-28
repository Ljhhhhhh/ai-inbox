import SwiftUI

// 全局浮窗上沿的浪和浮标，照 openpencil-v1/Mac浮标/src/4-capture.html 的 drawSurf。

/// 一层或两层浪。`rise` 是出现以来的毫秒（涨潮），`sink` 是收下以来的毫秒（浪头鼓一下）。
private struct SurfWaves: View, Animatable {
    var rise: Double
    var sink: Double
    let front: Bool
    let night: Bool

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(rise, sink) }
        set { (rise, sink) = (newValue.first, newValue.second) }
    }

    private static func ease(_ t: Double) -> Double { 1 - pow(1 - min(max(t, 0), 1), 3) }
    private static func span(_ v: Double, _ from: Double, _ to: Double) -> Double { min(max((v - from) / (to - from), 0), 1) }

    var body: some View {
        let amp = 13 + (4.5 - 13) * Self.ease(rise / 900) + 6 * sin(.pi * Self.span(sink, 520, 1220))
        let phase = 5.8 * Self.ease(rise / 1500) + 3 * Self.ease(Self.span(sink, 520, 1620))
        Canvas { context, size in
            func wave(_ amp: Double, _ length: Double, _ phase: Double, _ base: Double) -> Path {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for x in stride(from: 0.0, through: size.width, by: 4) {
                    path.addLine(to: CGPoint(x: x, y: base + amp * sin(phase + 2 * .pi * x / length)))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.closeSubpath()
                return path
            }
            if front {
                context.fill(wave(amp, 168, 0.4 + phase, 64), with: .linearGradient(
                    Gradient(colors: [Color(rgb: night ? 0x2A5C6C : 0x5DB8B6), Color(rgb: night ? 0x14465A : 0x1F8A97)]),
                    startPoint: CGPoint(x: 0, y: 64 - amp), endPoint: CGPoint(x: 0, y: size.height)))
                context.fill(wave(amp * 0.8, 236, 2.6 + phase * 0.7, 88), with: .color(Palette.raised))
            } else {
                context.fill(wave(amp * 0.9, 210, 1.9 + phase * 0.8, 44), with: .color(Color(rgb: night ? 0x2F6170 : 0xA9DCD5)))
            }
        }
    }
}

/// 浮窗上沿：浪静态画好，只有浮标那一层跟着出帧重画。
struct CaptureSurf: View {
    static let height: CGFloat = 104
    /// 浮标顶上超出浪带的余量。
    private static let headroom = CaptureView.panelMargin.top

    let driver: BuoyDriver
    let rise: Double
    let sink: Double

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let night = scheme == .dark
        SurfWaves(rise: rise, sink: sink, front: false, night: night)
            .frame(height: Self.height)
            .overlay(alignment: .topLeading) { buoy(night: night) }
            .overlay { SurfWaves(rise: rise, sink: sink, front: true, night: night) }
            .overlay(alignment: .topLeading) {
                SeaWindowProbe(driver: driver, reduceMotion: reduceMotion)
                    .frame(width: 1, height: 1)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func buoy(night: Bool) -> some View {
        let pose = driver.body
        return Canvas { context, size in
            context.translateBy(x: 0, y: Self.headroom)
            BuoyArt.draw(context, body: pose, spot: SeaBuoy(x: size.width - 84, height: 78, up: 0),
                         waterline: 72, horizon: 0, night: night ? 1 : 0, sunset: 0)
        }
        .frame(height: Self.height + Self.headroom)
        .offset(y: -Self.headroom)
    }
}
