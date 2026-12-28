import SwiftUI

/// 缩小的首页：上面是海，下面是一张纸。尺寸照 docs/android-fubiao.md「桌面小组件」的 4×2 和 2×2。
/// 只画固定内容，不读任何记录。
struct WidgetMetrics {
    let size: CGSize
    let small: Bool

    var paperTop: CGFloat { size.height - (small ? 56 : 62) }
    var horizon: CGFloat { paperTop - (small ? 40 : 38) }
    var keySize: CGFloat { small ? 46 : 54 }
    /// 声波键连同 4 pt 纸色外圈。
    var keyFrame: CGRect {
        let outer = keySize + 8
        return CGRect(x: size.width - (small ? 12 : 16) - keySize - 4, y: size.height - (small ? 11 : 14) - keySize - 4,
                      width: outer, height: outer)
    }
}

struct WidgetFace: View {
    let small: Bool
    let night: Bool
    /// 着色和透明外观下系统把画面压成单色：只留浮标、水线、纸和按键的轮廓。
    var fullColor = true
    /// 小尺寸只有一个点击目标，按键和文字跟着它走；中尺寸固定是写字和录音两处。
    var tap = WidgetAction.write

    private var prompt: String {
        guard small else { return "记一句，或贴链接" }
        switch tap {
        case .write: return "记一句"
        case .record: return "录一段"
        case .home: return "打开浮标"
        }
    }

    private var keyGlyph: String? {
        switch small ? tap : .record {
        case .record: "M4 10v4M8 7v10M12 4.5v15M16 8v8M20 10.5v3"
        case .write: "M5 19l1-4L16 5l3 3L9 18zM13.5 7.5l3 3"
        case .home: nil
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let metrics = WidgetMetrics(size: proxy.size, small: small)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    if fullColor { sea(context, metrics) }
                    buoy(context, metrics)
                    paper(context, metrics)
                }
                Text(prompt)
                    .font(.system(size: small ? 14.5 : 15))
                    .foregroundStyle(fullColor ? Tide.hint : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: max(0, metrics.keyFrame.minX - (small ? 16 : 20)), height: proxy.size.height - metrics.paperTop,
                           alignment: .leading)
                    .offset(x: small ? 16 : 20, y: metrics.paperTop + 2)
                if let keyGlyph {
                    key(metrics, glyph: keyGlyph)
                        .frame(width: metrics.keyFrame.width, height: metrics.keyFrame.height)
                        .offset(x: metrics.keyFrame.minX, y: metrics.keyFrame.minY)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func key(_ metrics: WidgetMetrics, glyph: String) -> some View {
        ZStack {
            if fullColor {
                Circle().fill(Tide.raised)
                Circle().fill(Tide.fill).padding(4)
            } else {
                Circle().fill(Color.primary.opacity(0.22)).padding(4)
            }
            SVGPath.path(glyph)
                .stroke(fullColor ? Tide.onFill : Color.primary,
                        style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                .frame(width: 24, height: 24)
                .scaleEffect(metrics.small ? 0.92 : 1)
        }
    }

    private func sea(_ context: GraphicsContext, _ metrics: WidgetMetrics) {
        let size = metrics.size, horizon = metrics.horizon
        let colors: [UInt32] = night ? [0x0A233A, 0x1B4261, 0x525B7C, 0xD3816E] : [0xD9F1F5, 0xEAF4EE, 0xFFF1D4, 0xFFE4BD]
        let offsets: [Double] = night ? [0, 0.57, 0.83, 1] : [0, 0.45, 0.78, 1]
        context.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: horizon)), with: .linearGradient(
            Gradient(stops: zip(colors, offsets).map { .init(color: Color(tideRGB: $0), location: $1) }),
            startPoint: .zero, endPoint: CGPoint(x: 0, y: horizon)))

        // 日月。
        let radius: CGFloat = metrics.small ? 17 : 23
        let sun = CGPoint(x: size.width - (metrics.small ? 34 : 112), y: horizon - (metrics.small ? 17 : 14))
        let r = night ? radius * 0.68 : radius
        context.fill(Path(ellipseIn: CGRect(x: sun.x - r, y: sun.y - r, width: r * 2, height: r * 2)),
                     with: .linearGradient(Gradient(colors: night ? [Color(tideRGB: 0xFFF0C9), Color(tideRGB: 0xFFF0C9)]
                                                               : [Color(tideRGB: 0xFF9366), Color(tideRGB: 0xFFCC81)]),
                                           startPoint: CGPoint(x: sun.x, y: sun.y - r), endPoint: CGPoint(x: sun.x, y: sun.y + r)))

        if night { draw(SeaPaths.stars, context, scale: size.width / 412 * 1.1, anchor: .zero, at: .zero) }
        if !metrics.small {
            draw(SeaPaths.terns, context, scale: 0.5, anchor: CGPoint(x: 228, y: 135),
                 at: CGPoint(x: size.width * 0.45, y: horizon * 0.36), alpha: night ? 0.3 : 1)
        }
        // 远山、岬角和灯塔按同一比例贴右下；矮的尺寸再缩一点，灯塔不出画。
        let land = min(0.47, horizon / 136)
        let shore = CGPoint(x: size.width, y: horizon)
        draw(SeaPaths.farHills, context, scale: metrics.small ? size.width / 412 * 1.2 : land,
             anchor: CGPoint(x: 412, y: 282), at: shore)

        context.fill(Path(CGRect(x: 0, y: horizon, width: size.width, height: size.height - horizon)), with: .linearGradient(
            Gradient(stops: [.init(color: Color(tideRGB: 0xA3D4C9), location: 0),
                             .init(color: Color(tideRGB: 0x78C6BF), location: 0.23),
                             .init(color: Color(tideRGB: 0x359FA6), location: 0.64),
                             .init(color: Color(tideRGB: 0x168291), location: 1)]),
            startPoint: CGPoint(x: 0, y: horizon), endPoint: CGPoint(x: 0, y: horizon + 115)))
        draw(SeaPaths.ripples, context, scale: size.width / 412, anchor: CGPoint(x: 0, y: 282), at: CGPoint(x: 0, y: horizon))
        if !metrics.small { draw(SeaPaths.headland + SeaPaths.tower + SeaPaths.trees, context, scale: land,
                                 anchor: CGPoint(x: 412, y: 282), at: shore) }
        guard night else { return }
        context.fill(Path(CGRect(x: 0, y: horizon - 18, width: size.width, height: size.height - horizon + 18)),
                     with: .linearGradient(Gradient(colors: [Color(tideRGB: 0x071C3A, alpha: 0), Color(tideRGB: 0x012A41, alpha: 0.68)]),
                                           startPoint: CGPoint(x: 0, y: horizon - 18), endPoint: CGPoint(x: 0, y: horizon + 26)))
        guard !metrics.small else { return }
        var lamp = context
        lamp.translateBy(x: shore.x - 412 * land, y: shore.y - 282 * land)
        lamp.scaleBy(x: land, y: land)
        let beam = Color(tideRGB: 0xFFE7A4)
        lamp.fill(SVGPath.path("M336 149L254 149L254 196L274 196L336 162Z"), with: .linearGradient(
            Gradient(colors: [beam.opacity(0), beam.opacity(0.22)]), startPoint: CGPoint(x: 254, y: 0), endPoint: CGPoint(x: 336, y: 0)))
        lamp.fill(Path(ellipseIn: CGRect(x: 331, y: 161, width: 10, height: 10)), with: .color(Color(tideRGB: 0xFFF2B7)))
    }

    /// `anchor`（412×390 坐标）落在画面上的 `point`。
    private func draw(_ shapes: [SeaShape], _ context: GraphicsContext, scale: CGFloat, anchor: CGPoint, at point: CGPoint,
                      alpha: Double = 1) {
        var layer = context
        layer.translateBy(x: point.x - anchor.x * scale, y: point.y - anchor.y * scale)
        layer.scaleBy(x: scale, y: scale)
        for shape in shapes {
            let shading = GraphicsContext.Shading.color(Color(tideRGB: shape.rgb, alpha: shape.alpha * alpha))
            if shape.stroke > 0 {
                layer.stroke(SVGPath.path(shape.d), with: shading,
                             style: StrokeStyle(lineWidth: shape.stroke, lineCap: .round, lineJoin: .round))
            } else {
                layer.fill(SVGPath.path(shape.d), with: shading)
            }
        }
    }

    private func buoy(_ context: GraphicsContext, _ metrics: WidgetMetrics) {
        BuoyArt.draw(context, body: BuoyPhysics(), spot: BuoySpot(x: metrics.small ? 52 : 86, height: metrics.small ? 70 : 66, up: 0),
                     waterline: metrics.horizon + 25, horizon: metrics.horizon, night: night ? 1 : 0, sunset: 0)
    }

    /// 浪形上沿的纸。
    private func paper(_ context: GraphicsContext, _ metrics: WidgetMetrics) {
        let size = metrics.size
        var path = Path()
        path.move(to: CGPoint(x: 0, y: size.height))
        var x: CGFloat = 0
        while x < size.width + 4 {
            path.addLine(to: CGPoint(x: x, y: metrics.paperTop + 3 * sin(2 * .pi * x / 92)))
            x += 4
        }
        path.addLine(to: CGPoint(x: x, y: size.height))
        path.closeSubpath()
        context.fill(path, with: .color(fullColor ? Tide.raised : Color.primary.opacity(0.1)))
    }
}
