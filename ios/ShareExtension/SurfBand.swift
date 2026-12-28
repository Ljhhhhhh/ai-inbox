import SwiftUI

/// 面板上沿：后浪、浮标、前浪、纸边。浮标身子露在面板外。参数照安卓 ShareSurf.kt。
/// 浮标只动两种，都是一次：出现时晃一下，真的存好以后沉一下。
struct SurfBand: View {
    static let peek: CGFloat = 64
    static let band: CGFloat = 78
    let saved: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var driver = BuoyDriver()
    @State private var rise: Double = 0
    @State private var surge: Double = 0

    var body: some View {
        SurfWaves(driver: driver, rise: rise, surge: surge, night: scheme == .dark)
            .frame(height: Self.peek + Self.band)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            .onAppear {
                // 不漂：出现时的一晃和之后的一沉做完就停。
                driver.configure(visible: true, reduceMotion: reduceMotion, lowPower: true)
                withAnimation(reduceMotion ? nil : .linear(duration: 1.5)) { rise = 1 }
            }
            .onChange(of: saved) { _, saved in
                guard saved else { return }
                withAnimation(reduceMotion ? nil : .linear(duration: 1.7)) { surge = 1 }
                Task {
                    // 纸条落水的那一刻浮标沉。
                    try? await Task.sleep(for: .milliseconds(520))
                    driver.saved()
                }
            }
            .onDisappear { driver.configure(visible: false, reduceMotion: reduceMotion, lowPower: true) }
    }
}

/// 海带上方的天。分享扩展的面板由系统给一整张纸片，透明背景只会露出空灰底，所以把天色铺满。
struct SurfSky: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // 和首页海景同一组天色；暖色落在纸面上沿附近，往下被纸面盖住。
        let colors: [UInt32] = scheme == .dark ? [0x0A233A, 0x1B4261, 0x525B7C, 0xD3816E]
            : [0xD9F1F5, 0xEAF4EE, 0xFFF1D4, 0xFFE4BD]
        LinearGradient(stops: zip(colors, [0, 0.3, 0.48, 0.6]).map { .init(color: Color(tideRGB: $0), location: $1) },
                       startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

private struct SurfWaves: View, Animatable {
    let driver: BuoyDriver
    var rise: Double
    var surge: Double
    let night: Bool

    var animatableData: AnimatablePair<Double, Double> {
        get { .init(rise, surge) }
        set { (rise, surge) = (newValue.first, newValue.second) }
    }

    var body: some View {
        let frame = driver.frame
        Canvas { context, size in
            _ = frame
            let t = rise * 1500, s = surge * 1700
            let top = SurfBand.peek
            let amp = 15 + (5 - 15) * ease(t, 0, 900) + 7 * sin(.pi * linear(s, 520, 1220))
            let phase = 5.8 * ease(t, 0, 1500) + 3 * ease(s, 520, 1620)
            context.fill(wave(size, amp: amp * 0.9, length: 210, phase: 1.9 + phase * 0.8, base: top + 6 + amp),
                         with: .color(Color(tideRGB: night ? 0x2F6170 : 0xA9DCD5)))

            let waterline = top + 31
            BuoyArt.draw(context, body: driver.body, spot: BuoySpot(x: size.width - 76, height: 92, up: 0),
                         waterline: waterline, horizon: top + 14, night: night ? 1 : 0, sunset: 0)
            let flight = linear(s, 0, 520)
            if flight > 0.6 { slip(context, size: size, at: flight) }

            let front = top + 22
            context.fill(wave(size, amp: amp, length: 168, phase: 0.4 + phase, base: front + amp),
                         with: .linearGradient(Gradient(colors: night ? [Color(tideRGB: 0x2A5C6C), Color(tideRGB: 0x14465A)]
                                                                      : [Color(tideRGB: 0x5DB8B6), Color(tideRGB: 0x1F8A97)]),
                                               startPoint: CGPoint(x: 0, y: front), endPoint: CGPoint(x: 0, y: front + 118)))
            // 波心固定在 65：浪最高时波谷也不会被下面的纸面切平。
            context.fill(wave(size, amp: amp * 0.8, length: 236, phase: 2.6 + phase * 0.7, base: top + 65),
                         with: .color(Tide.raised))
            if flight > 0, flight <= 0.6 { slip(context, size: size, at: flight) }
        }
    }

    /// 存好以后抛进海里的小纸条：过了最高点钻到前浪后面，落在浮标左边。
    private func slip(_ context: GraphicsContext, size: CGSize, at progress: Double) {
        guard progress < 0.96 else { return }
        let eased = progress * progress * (3 - 2 * progress)
        let from = CGPoint(x: size.width / 2, y: size.height - 8), to = CGPoint(x: size.width - 138, y: SurfBand.peek + 58)
        let center = CGPoint(x: from.x + (to.x - from.x) * eased,
                             y: from.y + (to.y - from.y) * progress * progress - 96 * sin(.pi * progress))
        let scale = 1 - 0.7 * eased
        var card = context
        card.translateBy(x: center.x, y: center.y)
        card.rotate(by: .degrees(16 * progress))
        card.scaleBy(x: scale, y: scale)
        card.fill(Path(roundedRect: CGRect(x: -36, y: -22, width: 72, height: 44), cornerRadius: 10), with: .color(Tide.field))
        for (width, y) in [(44.0, -8.0), (30.0, 4.0)] {
            card.fill(Path(roundedRect: CGRect(x: -26, y: y, width: width, height: 5), cornerRadius: 2.5),
                      with: .color(Tide.sub.opacity(0.5)))
        }
    }

    private func wave(_ size: CGSize, amp: Double, length: Double, phase: Double, base: Double) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: size.height))
        var x = 0.0
        while x <= size.width + 4 {
            path.addLine(to: CGPoint(x: x, y: base + amp * sin(phase + 2 * .pi * x / length)))
            x += 4
        }
        path.addLine(to: CGPoint(x: x - 4, y: size.height))
        path.closeSubpath()
        return path
    }

    private func linear(_ t: Double, _ from: Double, _ to: Double) -> Double { min(max((t - from) / (to - from), 0), 1) }
    private func ease(_ t: Double, _ from: Double, _ to: Double) -> Double {
        let left = 1 - linear(t, from, to)
        return 1 - left * left * left
    }
}
