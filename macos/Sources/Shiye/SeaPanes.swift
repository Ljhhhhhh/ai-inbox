import SwiftUI

// MARK: - 右页要纸升起还是放下

/// 右页向主窗口说明自己怎么摆：纸升到顶盖住海面，或放下露出海面、并把标题写在海上。
struct RightPage {
    /// true 是纸到顶、直角；false 是纸从海面高度开始。
    let up: Bool
    /// 纸放下时写在海面上的内容，画在右栏顶部这块海上。
    let header: AnyView?
    let content: AnyView

    static func up(@ViewBuilder _ content: () -> some View) -> RightPage {
        RightPage(up: true, header: nil, content: AnyView(content()))
    }

    static func down(@ViewBuilder content: () -> some View) -> RightPage {
        RightPage(up: false, header: nil, content: AnyView(content()))
    }

    static func down(@ViewBuilder header: () -> some View, @ViewBuilder content: () -> some View) -> RightPage {
        RightPage(up: false, header: AnyView(header()), content: AnyView(content()))
    }
}

// MARK: - 一片海

enum Paper {
    /// 纸面移动，320 毫秒 SmoothOut；新的目标会从当前位置接着走。
    static let motion = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.32)
}

/// 整个窗口后面的那一片海。高度变化时只把画好的画面缩放平移，静态层不逐帧重画。
struct SeaBackdrop: View, Animatable {
    let config: SeaConfig
    let driver: BuoyDriver
    /// 当前显示的高度；动画中间值由它给出。
    var height: CGFloat

    var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }

    var body: some View {
        let ratio = SeaPlan.scale(height: height) / config.scale
        SeaScene(config: config, driver: driver, followsDivider: true)
            .scaleEffect(ratio, anchor: UnitPoint(x: config.anchor / max(config.width, 1),
                                                  y: config.height / max(config.totalHeight, 1)))
            .offset(y: height - config.height)
            // 缩小时两侧和顶上露出的地方接天色
            .background(alignment: .top) {
                let sky = config.resolvedSky
                LinearGradient(stops: zip(sky.colors, sky.offsets).map { .init(color: Color(rgb: $0), location: $1) },
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: height + 26)
                    // 不能挡住后面的拖窗区
                    .allowsHitTesting(false)
            }
    }
}

// MARK: - 没打开记录时的右页

struct CalmPane: View {
    let today: Int
    let yesterday: Int
    let hotKey: String?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            Canvas { base, _ in
                // 四周留出灯光散开的地方
                var context = base
                context.translateBy(x: 20, y: 30)
                var still = BuoyBody()
                still.rest()
                BuoyArt.draw(context, body: still, spot: SeaBuoy(x: 40, height: 44, up: 0),
                             waterline: 46, horizon: 0, night: colorScheme == .dark ? 1 : 0, sunset: 0, onPaper: true)
                for (y, inset, alpha) in [(47.0, 16.0, 1.0), (54.0, 24.0, 0.5)] {
                    var wave = Path()
                    wave.move(to: CGPoint(x: inset, y: y))
                    var x = inset
                    while x < 80 - inset {
                        wave.addQuadCurve(to: CGPoint(x: x + 8, y: y), control: CGPoint(x: x + 4, y: y - 3))
                        wave.addQuadCurve(to: CGPoint(x: x + 16, y: y), control: CGPoint(x: x + 12, y: y + 3))
                        x += 16
                    }
                    context.stroke(wave, with: .color(Palette.teal.opacity(alpha)),
                                   style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                }
            }
            .frame(width: 120, height: 90)
            .padding(.top, -30)
            .accessibilityHidden(true)
            Text("选一条看，或者直接记")
                .font(.ui(18, .semibold))
                .foregroundStyle(Palette.ink)
                .padding(.top, 10)
            Text("今天收下 \(today) 条，昨天 \(yesterday) 条")
                .font(.ui(13))
                .foregroundStyle(Palette.sub)
                .padding(.top, 6)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { keys }
                VStack(spacing: 8) { keys }
            }
            .padding(.top, 22)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var keys: some View {
        hint("随手记", "⌘N")
        hint("索问", "⌘F")
        if let hotKey { hint("在别的应用里记", hotKey) }
    }

    private func hint(_ text: String, _ key: String) -> some View {
        HStack(spacing: 8) {
            Text(text).font(.ui(12)).foregroundStyle(Palette.sub).fixedSize()
            KeyCap(key)
        }
    }
}
