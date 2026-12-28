import SwiftUI

// 「浮标」海景，照安卓 SeaScene.kt。坐标系 412×390，按宽度等比缩放并贴容器底边（很宽的画布见
// `SeaGeometry.artWidth`）；y=346 是纸面上沿。矢量路径来自 SeaPaths，不用整张截图缩放。

/// 天空竖向渐变与单一天体。选时间页按时刻换天色时传进来。
struct SeaSkyOverride: Equatable {
    var colors: [UInt32]
    var offsets: [Double]
    var isMoon: Bool
    var sunTop: UInt32
    var sunBottom: UInt32
    var orbAlpha: Double
    /// 日或月的圆心（412×390 坐标）。
    var orbCenter: CGPoint
}

private struct CompiledShape {
    let path: Path
    let color: UInt32
    let alpha: Double
    let stroke: CGFloat
}

private enum SeaCompiled {
    static func compile(_ shapes: [SeaShape]) -> [CompiledShape] {
        shapes.map { CompiledShape(path: SVGPath.path($0.d), color: $0.rgb, alpha: $0.alpha, stroke: CGFloat($0.stroke)) }
    }

    static let clouds = compile(SeaPaths.clouds)
    static let terns = compile(SeaPaths.terns)
    static let farHills = compile(SeaPaths.farHills)
    static let ripples = compile(SeaPaths.ripples)
    static let glints = compile(SeaPaths.glints)
    static let coast = compile(SeaPaths.headland + SeaPaths.tower + SeaPaths.trees)
    /// 画右边还要接一截时用，不带灯塔。
    static let shore = compile(SeaPaths.headland + SeaPaths.trees)
    static let boat = compile(SeaPaths.boat)
    static let stars = compile(SeaPaths.stars)
    static let lampBeam = SVGPath.path("M336 149L254 149L254 196L274 196L336 162Z")
}

private extension GraphicsContext {
    /// 画左边还空着 `gap`（设计稿单位）时，一幅一幅地接过去；隔一幅翻个面，接缝两边是同一条边。
    func drawLeft(gap: CGFloat, _ content: (GraphicsContext) -> Void) {
        var copy: CGFloat = 1
        while 412 * (copy - 1) < gap {
            var context = self
            if Int(copy) % 2 == 1 {
                context.translateBy(x: -412 * (copy - 1), y: 0)
                context.scaleBy(x: -1, y: 1)
            } else {
                context.translateBy(x: -412 * copy, y: 0)
            }
            content(context)
            copy += 1
        }
    }

    /// 画让开右侧一条以后，从右边缘翻个面接出去。
    func drawRight(_ content: (GraphicsContext) -> Void) {
        var context = self
        context.translateBy(x: 824, y: 0)
        context.scaleBy(x: -1, y: 1)
        content(context)
    }

    func draw(_ shapes: [CompiledShape], alpha scale: Double = 1) {
        guard scale > 0.001 else { return }
        for shape in shapes {
            let shading = GraphicsContext.Shading.color(Color(tideRGB: shape.color, alpha: min(shape.alpha * scale, 1)))
            if shape.stroke > 0 {
                stroke(shape.path, with: shading, style: StrokeStyle(lineWidth: shape.stroke, lineCap: .round, lineJoin: .round))
            } else {
                fill(shape.path, with: shading)
            }
        }
    }
}

struct SeaScene: View, Animatable {
    var width: CGFloat
    var height: CGFloat
    /// 0 是日，1 是夜。
    var night: Double
    /// 日头往海面落多少 pt；做完最后一条时是 26。
    var sunDrop: CGFloat = 0
    var lamp: Double = 0
    /// 帆船水平位移（pt）；很负时停在屏幕左边外面。
    var boatOffset: CGFloat = 0
    var showTerns = true
    var sky: SeaSkyOverride?
    /// 这条线以上不许画灯塔和日月（顶栏下沿）；nil 按原画。
    var clearTop: CGFloat?
    /// 系统在右侧比左侧多占的宽度，只有很宽的画布用得上。
    var side: CGFloat = 0

    /// 海面高矮变化时整幅画跟着过渡。
    var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }

    private var coast: CGFloat {
        clearTop.map { SeaGeometry.coastScale(height: height, width: width, clearTop: $0) } ?? 1
    }
    private var scale: CGFloat { SeaGeometry.artWidth(width) / 412 }
    private var originX: CGFloat { SeaGeometry.artOrigin(width, side: side) }
    private var originY: CGFloat { height - 390 * scale }

    var body: some View {
        ZStack(alignment: .topLeading) {
            SeaSkyLayer(originX: originX, originY: originY, scale: scale, night: night, sky: sky)
            orb
            SeaWaterLayer(originX: originX, originY: originY, scale: scale, night: night, showTerns: showTerns,
                          coast: coast).equatable()
            SeaCoastLayer(originX: originX, originY: originY, scale: scale, coast: coast).equatable()
            SeaBoatLayer(originX: originX, originY: originY, scale: scale).equatable()
                .offset(x: boatOffset)
            SeaVeilLayer(originY: originY, scale: scale, night: night)
            SeaLampLayer(originX: originX, originY: originY, scale: scale, coast: coast)
                .opacity(max(night, lamp))
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: originX + x * scale, y: originY + y * scale)
    }

    @ViewBuilder private var orb: some View {
        if let sky {
            disc(center: sky.orbCenter, radius: sky.isMoon ? 28 : 41, top: sky.sunTop, bottom: sky.sunBottom, moon: sky.isMoon)
                .opacity(sky.orbAlpha)
        } else {
            if night < 0.999 {
                disc(center: onCoast(SeaGeometry.sunCenter), radius: 41 * coast, top: 0xFF9366, bottom: 0xFFCC81, moon: false)
                    .offset(y: sunDrop)
                    .opacity(1 - night)
            }
            if night > 0.001 {
                disc(center: onCoast(SeaGeometry.moonCenter), radius: 28 * coast, top: 0xFFF0C9, bottom: 0xFFF0C9, moon: true)
                    .offset(y: sunDrop)
                    .opacity(night)
            }
        }
    }

    private func onCoast(_ point: CGPoint) -> CGPoint {
        let anchor = SeaGeometry.coastAnchor
        return CGPoint(x: anchor.x + (point.x - anchor.x) * coast, y: anchor.y + (point.y - anchor.y) * coast)
    }

    private func disc(center: CGPoint, radius: CGFloat, top: UInt32, bottom: UInt32, moon: Bool) -> some View {
        let at = point(center.x, center.y)
        return Circle()
            .fill(LinearGradient(colors: [Color(tideRGB: moon ? 0xFFF0C9 : top), Color(tideRGB: moon ? 0xFFF0C9 : bottom)],
                                 startPoint: .top, endPoint: .bottom))
            .frame(width: radius * 2 * scale, height: radius * 2 * scale)
            .position(at)
            .frame(width: width, height: height)
    }
}

private struct SeaSkyLayer: View, Equatable {
    let originX: CGFloat
    let originY: CGFloat
    let scale: CGFloat
    let night: Double
    let sky: SeaSkyOverride?

    var body: some View {
        Canvas { context, size in
            func band(_ colors: [UInt32], _ offsets: [Double], bottom designY: CGFloat, alpha: Double) {
                let bottomY = originY + designY * scale
                if originY > 0 {
                    context.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: originY + 1)),
                                 with: .color(Color(tideRGB: colors[0], alpha: alpha)))
                }
                let stops = zip(colors, offsets).map { Gradient.Stop(color: Color(tideRGB: $0, alpha: alpha), location: $1) }
                context.fill(Path(CGRect(x: 0, y: originY, width: size.width, height: max(0, bottomY - originY))),
                             with: .linearGradient(Gradient(stops: stops), startPoint: CGPoint(x: 0, y: originY),
                                                   endPoint: CGPoint(x: 0, y: bottomY)))
            }
            if let sky {
                band(sky.colors, sky.offsets, bottom: 318, alpha: 1)
            } else {
                if night < 0.999 {
                    let alpha = 1 - night
                    band([0xD9F1F5, 0xEAF4EE, 0xFFF1D4, 0xFFE4BD], [0, 0.45, 0.78, 1], bottom: 306, alpha: alpha)
                    let top = min(originY, 0)
                    let bottomY = originY + 306 * scale
                    context.fill(Path(CGRect(x: 0, y: top, width: size.width, height: max(0, bottomY - top))),
                                 with: .linearGradient(
                                    Gradient(colors: [Color(tideRGB: 0xFFFDF5, alpha: 0.8 * alpha), Color(tideRGB: 0xFFF0D9, alpha: 0)]),
                                    startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: size.width, y: bottomY)))
                }
                if night > 0.001 {
                    band([0x0A233A, 0x1B4261, 0x525B7C, 0xD3816E], [0, 0.57, 0.83, 1], bottom: 318, alpha: night)
                }
            }
            if night > 0.001 {
                var scene = context
                scene.translateBy(x: originX, y: originY)
                scene.scaleBy(x: scale, y: scale)
                scene.draw(SeaCompiled.stars, alpha: night)
                scene.drawLeft(gap: originX / scale) { $0.draw(SeaCompiled.stars, alpha: night) }
                if originX > 0 { scene.drawRight { $0.draw(SeaCompiled.stars, alpha: night) } }
            }
        }
    }
}

private extension GraphicsContext {
    /// 之后画的东西绕右岸水线缩放。
    mutating func scaleCoast(_ coast: CGFloat) {
        let anchor = SeaGeometry.coastAnchor
        translateBy(x: anchor.x, y: anchor.y)
        scaleBy(x: coast, y: coast)
        translateBy(x: -anchor.x, y: -anchor.y)
    }
}

/// 静态层：云、燕鸥、远岬、海水、波纹、浮光。视差只移动整层，不重画。
private struct SeaWaterLayer: View, Equatable {
    let originX: CGFloat
    let originY: CGFloat
    let scale: CGFloat
    let night: Double
    let showTerns: Bool
    let coast: CGFloat

    var body: some View {
        Canvas { context, size in
            var scene = context
            scene.translateBy(x: originX, y: originY)
            scene.scaleBy(x: scale, y: scale)
            let gap = originX / scale
            // 宽屏上画右边空出来的设计稿单位。
            let trail = originX > 0 ? max(0, (size.width - originX) / scale - 412) : 0
            scene.draw(SeaCompiled.clouds, alpha: 1 - 0.9 * night)
            scene.drawLeft(gap: gap) { $0.draw(SeaCompiled.clouds, alpha: 1 - 0.9 * night) }
            if trail > 0 { scene.drawRight { $0.draw(SeaCompiled.clouds, alpha: 1 - 0.9 * night) } }
            if showTerns { scene.draw(SeaCompiled.terns, alpha: 1 - 0.8 * night) }
            scene.draw(SeaCompiled.farHills)
            scene.drawLeft(gap: gap) { $0.draw(SeaCompiled.farHills) }
            if trail > 0 { scene.drawRight { $0.draw(SeaCompiled.farHills) } }
            scene.fill(Path(CGRect(x: -gap, y: 282, width: 412 + gap + trail, height: 108)),
                       with: .linearGradient(Gradient(stops: [
                           .init(color: Color(tideRGB: 0xA3D4C9), location: 0),
                           .init(color: Color(tideRGB: 0x78C6BF), location: 0.23),
                           .init(color: Color(tideRGB: 0x359FA6), location: 0.64),
                           .init(color: Color(tideRGB: 0x168291), location: 1),
                       ]), startPoint: CGPoint(x: 0, y: 282), endPoint: CGPoint(x: 0, y: 397)))
            scene.draw(SeaCompiled.ripples)
            scene.drawLeft(gap: gap) { $0.draw(SeaCompiled.ripples) }
            if trail > 0 { scene.drawRight { $0.draw(SeaCompiled.ripples) } }
            // 浮光跟着日头横移。
            scene.translateBy(x: (SeaGeometry.coastAnchor.x - SeaGeometry.sunCenter.x) * (1 - coast), y: 0)
            scene.draw(SeaCompiled.glints, alpha: 1 - 0.4 * night)
        }
    }
}

/// 海岬、灯塔、柏树。
private struct SeaCoastLayer: View, Equatable {
    let originX: CGFloat
    let originY: CGFloat
    let scale: CGFloat
    let coast: CGFloat

    var body: some View {
        Canvas { context, _ in
            context.translateBy(x: originX, y: originY)
            context.scaleBy(x: scale, y: scale)
            context.scaleCoast(coast)
            context.draw(SeaCompiled.coast)
            // 缩放不动点就在右边缘上，翻过去的那一截和岬角接得上。
            if originX > 0 { context.drawRight { $0.draw(SeaCompiled.shore) } }
        }
    }
}

private struct SeaBoatLayer: View, Equatable {
    let originX: CGFloat
    let originY: CGFloat
    let scale: CGFloat

    var body: some View {
        Canvas { context, _ in
            context.translateBy(x: originX, y: originY)
            context.scaleBy(x: scale, y: scale)
            context.draw(SeaCompiled.boat)
        }
    }
}

/// 夜色海水暗幕，叠在海水、海岬、帆船之上。
private struct SeaVeilLayer: View, Equatable {
    let originY: CGFloat
    let scale: CGFloat
    let night: Double

    var body: some View {
        Canvas { context, size in
            guard night > 0.001 else { return }
            let top = originY + 220 * scale, bottom = originY + 362 * scale
            context.fill(Path(CGRect(x: 0, y: top, width: size.width, height: max(0, bottom - top))),
                         with: .linearGradient(Gradient(stops: [
                             .init(color: Color(tideRGB: 0x071C3A, alpha: 0), location: 0),
                             .init(color: Color(tideRGB: 0x022B4F, alpha: 0.6 * night), location: 0.55),
                             .init(color: Color(tideRGB: 0x012A41, alpha: 0.7 * night), location: 1),
                         ]), startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: bottom)))
            if bottom < size.height {
                context.fill(Path(CGRect(x: 0, y: bottom - 0.5, width: size.width, height: size.height - bottom + 1)),
                             with: .color(Color(tideRGB: 0x012A41, alpha: 0.7 * night)))
            }
        }
    }
}

/// 灯塔窗口光点与向外渐淡的光束。
private struct SeaLampLayer: View, Equatable {
    let originX: CGFloat
    let originY: CGFloat
    let scale: CGFloat
    let coast: CGFloat

    var body: some View {
        Canvas { context, _ in
            context.translateBy(x: originX, y: originY)
            context.scaleBy(x: scale, y: scale)
            context.scaleCoast(coast)
            let beam = Color(tideRGB: 0xFFE7A4)
            context.fill(SeaCompiled.lampBeam, with: .linearGradient(Gradient(stops: [
                .init(color: beam.opacity(0), location: 0),
                .init(color: beam.opacity(0.19 * 0.45), location: 0.45),
                .init(color: beam.opacity(0.19), location: 1),
            ]), startPoint: CGPoint(x: 254, y: 0), endPoint: CGPoint(x: 336, y: 0)))
            context.fill(Path(ellipseIn: CGRect(x: 332.5, y: 162.5, width: 7, height: 7)),
                         with: .color(Color(tideRGB: 0xFFF2B7, alpha: 0.65)))
        }
    }
}

// iPhone Duo 外屏的状态栏在右侧，左右也有安全区：海景画到屏幕两边，文字和按钮仍按安全区排。
extension GeometryProxy {
    var seaWidth: CGFloat { size.width + safeAreaInsets.leading + safeAreaInsets.trailing }
}

extension View {
    /// 画面比版面宽出左右安全区；版面仍按 `width` 占位。普通 iPhone 竖屏两边是 0，什么都不变。
    func seaBleed(width: CGFloat, _ insets: EdgeInsets) -> some View {
        frame(width: width, alignment: .topLeading).offset(x: -insets.leading)
    }
}
