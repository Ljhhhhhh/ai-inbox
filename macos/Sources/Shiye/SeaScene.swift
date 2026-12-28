import AppKit
import SwiftUI

// 「浮标」海景。构图、拉伸和锚定照 openpencil-v1/Mac浮标/src/lib.js 的 seaSVG；
// 坐标系 412×390，y=346 是纸面上沿。海的颜色只在本文件和浮标里用。

extension Color {
    /// 海景自己的颜色，不进 Palette。
    init(rgb: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255, opacity: alpha)
    }
}

/// 天空竖向渐变的四个色标。
struct SeaSky: Hashable {
    var colors: [UInt32]
    var offsets: [Double]

    private static let evening = [0, 0.45, 0.78, 1]
    static let day = SeaSky(colors: [0xD9F1F5, 0xEAF4EE, 0xFFF1D4, 0xFFE4BD], offsets: evening)
    static let golden = SeaSky(colors: [0xEBD3DC, 0xF6C8B8, 0xF8AF8C, 0xF39671], offsets: evening)
    static let early = SeaSky(colors: [0x4E3B68, 0x9C5979, 0xE3857E, 0xF7AE82], offsets: evening)
    static let deep = SeaSky(colors: [0x2C2B54, 0x624670, 0xB86B7D, 0xEA9677], offsets: evening)
    static let night = SeaSky(colors: [0x0A233A, 0x1B4261, 0x525B7C, 0xD3816E], offsets: [0, 0.57, 0.83, 1])

    static func mix(_ a: SeaSky, _ b: SeaSky, _ t: Double) -> SeaSky {
        let t = min(max(t, 0), 1)
        return SeaSky(colors: zip(a.colors, b.colors).map { SeaSky.mix($0, $1, t) },
                      offsets: zip(a.offsets, b.offsets).map { $0 + ($1 - $0) * t })
    }

    static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        [16, 8, 0].reduce(0) { result, shift in
            let from = Double(a >> UInt32(shift) & 0xFF), to = Double(b >> UInt32(shift) & 0xFF)
            return result | UInt32((from + (to - from) * t).rounded()) << UInt32(shift)
        }
    }
}

/// 某个时刻的天空与天体，照安卓选时间页的 `timeSkyLook`。任一时刻只有日或月一个天体。
struct SeaTimeSky: Equatable {
    var sky: SeaSky
    /// 夜色浓度 0...1：星星、海面暗幕和灯塔灯光。
    var night: Double
    var isMoon: Bool
    var sunTop: UInt32 = 0xFFBA86
    var sunBottom: UInt32 = 0xFFE2B8
    var orbAlpha: Double = 1

    static let moon: UInt32 = 0xFFF0C9

    static func at(_ date: Date, calendar: Calendar = .current) -> SeaTimeSky {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return at(hour: Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60)
    }

    static func at(hour: Double) -> SeaTimeSky {
        let h = (hour.truncatingRemainder(dividingBy: 24) + 24).truncatingRemainder(dividingBy: 24)
        let top: UInt32 = 0xFF9366, bottom: UInt32 = 0xFFCC81
        let paleTop: UInt32 = 0xFFBA86, paleBottom: UInt32 = 0xFFE2B8
        func sun(_ sky: SeaSky, night: Double = 0, pale: Double = 0, alpha: Double = 1) -> SeaTimeSky {
            SeaTimeSky(sky: sky, night: night, isMoon: false, sunTop: SeaSky.mix(top, paleTop, pale),
                       sunBottom: SeaSky.mix(bottom, paleBottom, pale), orbAlpha: alpha)
        }
        switch h {
        case ..<4.75, 19.75...:
            return SeaTimeSky(sky: .night, night: 1, isMoon: true)
        case ..<5.5:
            let t = (h - 4.75) / 0.75
            return SeaTimeSky(sky: .mix(.night, .deep, t), night: 1 - 0.35 * t, isMoon: true)
        case ..<6.5:
            let t = h - 5.5
            return sun(.mix(.golden, .day, t), pale: 1 - t)
        case ..<17:
            return sun(.day)
        case ..<18.25:
            let t = (h - 17) / 1.25
            return sun(.mix(.day, .golden, t), pale: t * 0.7)
        case ..<19:
            let t = (h - 18.25) / 0.75
            return sun(.mix(.early, .deep, t), night: 0.25 + 0.4 * t, pale: 0.7 + 0.3 * t, alpha: 0.96 - 0.14 * t)
        default:
            let t = (h - 19) / 0.75
            return SeaTimeSky(sky: .mix(.deep, .night, t), night: 0.65 + 0.35 * t, isMoon: true)
        }
    }

    /// 天空顶部偏暗时，上面的字用浅色。两个字色取设计稿的 `--sky`。
    var needsLightText: Bool {
        func luminance(_ rgb: UInt32) -> Double {
            let c = [16, 8, 0].map { shift -> Double in
                let v = Double(rgb >> UInt32(shift) & 0xFF) / 255
                return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
        }
        func contrast(_ a: UInt32, _ b: UInt32) -> Double {
            let (x, y) = (luminance(a), luminance(b))
            return (max(x, y) + 0.05) / (min(x, y) + 0.05)
        }
        return contrast(0xF2F4EA, sky.colors[0]) > contrast(0x132F37, sky.colors[0])
    }
}

/// 一幅海景长什么样。
struct SeaConfig: Equatable {
    var width: CGFloat
    /// 露出的海面高度，也是纸面上沿。
    var height: CGFloat
    /// 场景缩放；日头、灯塔、浮标不随窗口拉伸。
    var scale: CGFloat = 0.854
    /// 水平锚点：两栏的分隔线。
    var anchor: CGFloat = 352
    /// 海在纸面以下继续时（选时间、首次使用）的总高度。
    var fullHeight: CGFloat?
    /// 0 是日，1 是夜；黄昏取中间值。
    var night: Double = 0
    /// 不给就按 `night` 在日夜两套天色之间取。
    var sky: SeaSky?
    /// 日头往海面落多少 pt；做完最后一条时是 26。
    var sunDrop: CGFloat = 0
    var lampOn = false
    /// 选时间页自己画日月时关掉。
    var showsSun = true
    /// 选时间页的天色随拖动连续变化，单独画；静态层里不带天空。
    var showsSky = true
    /// 帆船桅杆的横坐标；nil 是没有船。
    var boat: CGFloat?
    var buoy: SeaBuoy?

    static let sunSet: CGFloat = 26

    var totalHeight: CGFloat { fullHeight ?? height + 26 }
    var origin: CGPoint { CGPoint(x: anchor - 412 * scale, y: height - 346 * scale) }
    var horizon: CGFloat { origin.y + 283 * scale }
    var resolvedSky: SeaSky { sky ?? .mix(.day, .night, night) }
    var lamp: Double { max(night, lampOn ? 1 : 0, min(Double(sunDrop / Self.sunSet), 1)) }
}

/// 静态层只认这些；浮标、日头、帆船怎么变都不重画。
struct SeaStaticKey: Hashable {
    private static let dividerMin: CGFloat = 300, dividerMax: CGFloat = 430
    // 左右各留 1 pt，分栏在半个像素之间也不会采到图片外。
    private static let fixedAnchor = dividerMax + 1
    private static let horizontalReserve = dividerMax - dividerMin + 2
    /// 宽度按 256 一档向上取整，拖动窗口时每 256 pt 才重画一次。
    let width: CGFloat
    let height: CGFloat
    let totalHeight: CGFloat
    let fullHeight: CGFloat
    let scale: CGFloat
    let anchor: CGFloat
    let night: Double
    let sky: SeaSky
    let showsSky: Bool
    let followsDivider: Bool
    let displayScale: CGFloat

    static func bucketWidth(_ width: CGFloat) -> CGFloat { max(256, (width / 256).rounded(.up) * 256) }

    init(_ config: SeaConfig, displayScale: CGFloat, followsDivider: Bool = false) {
        width = Self.bucketWidth(config.width) + (followsDivider ? Self.horizontalReserve : 0)
        height = config.height
        totalHeight = config.totalHeight
        fullHeight = config.fullHeight ?? 0
        scale = config.scale
        anchor = followsDivider ? Self.fixedAnchor : config.anchor
        night = (min(max(config.night, 0), 1) * 100).rounded() / 100
        sky = config.resolvedSky
        showsSky = config.showsSky
        self.followsDivider = followsDivider
        self.displayScale = displayScale
    }
}

/// 静态层缓存。日头夹在天空和远山之间，所以分前后两张。
@MainActor
final class SeaCache {
    struct Layers { let back: CGImage; let front: CGImage; let offsetX: CGFloat }

    private var key: SeaStaticKey?
    private var images: (back: CGImage, front: CGImage)?
    private(set) var renderCount = 0

    func layers(for config: SeaConfig, displayScale: CGFloat, followsDivider: Bool = false) -> Layers? {
        let next = SeaStaticKey(config, displayScale: displayScale, followsDivider: followsDivider)
        if next != key {
            key = next
            renderCount += 1
            if let back = SeaPainter.image(next, SeaPainter.back), let front = SeaPainter.image(next, SeaPainter.front) {
                images = (back, front)
            } else {
                images = nil
            }
        }
        return images.map { Layers(back: $0.back, front: $0.front, offsetX: config.anchor - next.anchor) }
    }
}

/// 用 CoreGraphics 画静态层，坐标原点在左上。
private enum SeaPainter {
    private static let compiled: [String: CGPath] = {
        let groups = [SeaPaths.clouds, SeaPaths.terns, SeaPaths.farHills, SeaPaths.ripples, SeaPaths.glints,
                      SeaPaths.headland, SeaPaths.tower, SeaPaths.trees, SeaPaths.stars]
        return Dictionary(groups.joined().map { ($0.d, SVGPath.path($0.d).cgPath) }, uniquingKeysWith: { a, _ in a })
    }()

    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    private static func color(_ rgb: UInt32, _ alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255, alpha: alpha)
    }

    static func image(_ key: SeaStaticKey, _ paint: (CGContext, SeaStaticKey) -> Void) -> CGImage? {
        let width = Int((key.width * key.displayScale).rounded(.up))
        let height = Int((key.totalHeight * key.displayScale).rounded(.up))
        guard width > 0, height > 0, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: key.displayScale, y: -key.displayScale)
        paint(context, key)
        return context.makeImage()
    }

    private static func gradient(_ context: CGContext, _ rect: CGRect, _ stops: [(Double, CGColor)],
                                 from: CGPoint? = nil, to: CGPoint? = nil) {
        guard rect.width > 0, rect.height > 0, let gradient = CGGradient(
            colorsSpace: space, colors: stops.map(\.1) as CFArray, locations: stops.map { CGFloat($0.0) }) else { return }
        context.saveGState()
        context.clip(to: rect)
        context.drawLinearGradient(gradient, start: from ?? rect.origin, end: to ?? CGPoint(x: rect.minX, y: rect.maxY),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.restoreGState()
    }

    private static func draw(_ context: CGContext, _ shapes: [SeaShape]) {
        for shape in shapes {
            guard let path = compiled[shape.d] else { continue }
            context.addPath(path)
            if shape.stroke > 0 {
                context.setStrokeColor(color(shape.rgb, shape.alpha))
                context.setLineWidth(shape.stroke)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.strokePath()
            } else {
                context.setFillColor(color(shape.rgb, shape.alpha))
                context.fillPath()
            }
        }
    }

    /// 整组一起变淡，和 SVG 的 group opacity 一样。
    private static func group(_ context: CGContext, alpha: Double = 1, _ transform: CGAffineTransform = .identity,
                              _ paint: () -> Void) {
        context.saveGState()
        context.concatenate(transform)
        context.setAlpha(alpha)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        paint()
        context.endTransparencyLayer()
        context.restoreGState()
    }

    private static func move(_ x: CGFloat, _ y: CGFloat = 0, scale sx: CGFloat = 1, _ sy: CGFloat? = nil) -> CGAffineTransform {
        CGAffineTransform(translationX: x, y: y).scaledBy(x: sx, y: sy ?? abs(sx))
    }

    /// 场景坐标里画面的左右边。
    private static func edges(_ key: SeaStaticKey) -> (left: CGFloat, right: CGFloat, origin: CGPoint) {
        let origin = CGPoint(x: key.anchor - 412 * key.scale, y: key.height - 346 * key.scale)
        return (-origin.x / key.scale, (key.width - origin.x) / key.scale, origin)
    }

    /// 把场景横坐标挪到最近的设备像素上。拼接边落在半个像素里，两边各自抗锯齿会露出一条缝。
    private static func snap(_ x: CGFloat, _ key: SeaStaticKey) -> CGFloat {
        let origin = key.anchor - 412 * key.scale
        return (((origin + x * key.scale) * key.displayScale).rounded() / key.displayScale - origin) / key.scale
    }

    /// 0...412 的一块铺到第 `i` 格，两边对齐像素。
    private static func tile(_ i: Int, mirrored: Bool, _ key: SeaStaticKey) -> CGAffineTransform {
        let from = snap(CGFloat(i) * 412, key), to = snap(CGFloat(i + 1) * 412, key)
        return move(mirrored ? to : from, scale: (mirrored ? from - to : to - from) / 412, 1)
    }

    /// 412 一块横着铺，隔块镜像，接缝处连得上。
    private static func repeated(_ context: CGContext, _ shapes: [SeaShape], _ key: SeaStaticKey) {
        let (left, right, _) = edges(key)
        for i in Int((left / 412).rounded(.down))..<Int((right / 412).rounded(.up)) {
            group(context, tile(i, mirrored: i % 2 != 0, key)) { draw(context, shapes) }
        }
    }

    static func back(_ context: CGContext, _ key: SeaStaticKey) {
        let (left, right, origin) = edges(key)
        let sky = key.sky
        if key.showsSky {
            context.setFillColor(color(sky.colors[0]))
            context.fill(CGRect(x: 0, y: 0, width: key.width, height: max(0, origin.y) + 2))
        }
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: key.scale, y: key.scale)
        if key.showsSky {
            gradient(context, CGRect(x: left, y: 0, width: right - left, height: 306 + 12 * key.night),
                     zip(sky.offsets, sky.colors).map { ($0, color($1)) })
        }
        if key.night > 0 {
            group(context, alpha: key.night) { repeated(context, SeaPaths.stars, key) }
        }
        if !key.followsDivider && key.night < 1 && key.showsSky {
            skyLight(context, in: CGRect(x: left, y: 0, width: right - left, height: 306), night: key.night)
        }
    }

    /// 逆光跟窗口的外框对齐。传入的矩形可以是场景坐标，也可以是窗口坐标。
    static func skyLight(_ context: CGContext, in rect: CGRect, night: Double) {
        let w = rect.width, h = rect.height, d = w * w + h * h
        gradient(context, rect,
                 [(0, color(0xFFFDF5, 0.8 * (1 - night))), (1, color(0xFFF0D9, 0))],
                 from: rect.origin, to: CGPoint(x: rect.minX + 2 * w * h * h / d, y: rect.minY + 2 * w * w * h / d))
    }

    static func front(_ context: CGContext, _ key: SeaStaticKey) {
        let (left, right, origin) = edges(key)
        let night = key.night
        func fade(_ to: Double) -> Double { 1 + (to - 1) * night }
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: key.scale, y: key.scale)

        group(context, alpha: fade(0.1)) {
            draw(context, SeaPaths.clouds)
            group(context, move(620, -22, scale: 0.86)) { draw(context, SeaPaths.clouds) }
            group(context, move(1720, 24, scale: -1.05, 0.95)) { draw(context, SeaPaths.clouds) }
        }
        // 矮海面上不放海鸟，免得压到文字。
        if key.height >= 230 {
            group(context, alpha: fade(0.2)) {
                draw(context, SeaPaths.terns)
                group(context, move(1010, 30, scale: 0.8)) { draw(context, SeaPaths.terns) }
            }
        }
        group(context, alpha: fade(0.55)) {
            group(context, tile(0, mirrored: false, key)) { draw(context, SeaPaths.farHills) }
            group(context, tile(1, mirrored: true, key)) { draw(context, SeaPaths.farHills) }
            let start = snap(0, key), end = snap(824, key)
            for (rgb, y) in [(0xE6D5B4, 277), (0xB2C9BF, 274), (0x82B1AD, 283)] as [(UInt32, CGFloat)] {
                context.setFillColor(color(rgb))
                context.addPath(SVGPath.path("M\(end) \(y)Q960 \(y + 1) 1130 285V292H\(end)Z M\(start) \(y)Q-90 \(y + 1) -240 285V292H\(start)Z").cgPath)
                context.fillPath()
            }
        }
        let water = max(116, (key.fullHeight - origin.y) / key.scale - 282)
        gradient(context, CGRect(x: left, y: 282, width: right - left, height: water),
                 [(0, color(0xA3D4C9)), (0.23, color(0x78C6BF)), (0.64, color(0x359FA6)), (1, color(0x168291))])
        repeated(context, SeaPaths.ripples, key)
        group(context, alpha: fade(0.6)) { repeated(context, SeaPaths.glints, key) }
        // 灯塔左边补一座镜像的海岬和树。
        group(context, move(412).scaledBy(x: -0.74, y: 1).translatedBy(x: -412, y: 0)) { draw(context, SeaPaths.headland) }
        group(context, move(486, 7).scaledBy(x: -0.74, y: 1).translatedBy(x: -374, y: 0)) { draw(context, SeaPaths.trees) }
        draw(context, SeaPaths.headland)
        draw(context, SeaPaths.tower)
        draw(context, SeaPaths.trees)
    }
}

/// 逆光留在窗口坐标里，只在窗口尺寸或天色变化时更新。
private struct SeaWindowLight: View, Equatable {
    let width: CGFloat
    let height: CGFloat
    let originY: CGFloat
    let scale: CGFloat
    let night: Double

    var body: some View {
        Canvas { context, _ in
            let rect = CGRect(x: 0, y: originY, width: SeaStaticKey.bucketWidth(width), height: 306 * scale)
            context.withCGContext { SeaPainter.skyLight($0, in: rect, night: night) }
        }
        .frame(width: width, height: height)
    }
}

/// 只管画，不碰窗口和鼠标；`SeaScene` 在它上面加出帧和拖拽。也用于离屏出图。
struct SeaArtwork: View {
    let config: SeaConfig
    var driver: BuoyDriver?
    var followsDivider = false

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cache = SeaCache()

    var body: some View {
        let layers = cache.layers(for: config, displayScale: displayScale, followsDivider: followsDivider)
        ZStack(alignment: .topLeading) {
            if let layers { Image(decorative: layers.back, scale: displayScale).offset(x: layers.offsetX) }
            if followsDivider && config.showsSky && config.night < 1 {
                SeaWindowLight(width: config.width, height: config.totalHeight, originY: config.origin.y,
                               scale: config.scale, night: (max(config.night, 0) * 100).rounded() / 100)
                    .equatable()
            }
            if config.showsSun { sun }
            if let layers { Image(decorative: layers.front, scale: displayScale).offset(x: layers.offsetX) }
            boat
            veil
            lamp
            if let buoy = config.buoy {
                BuoyLayer(config: config, spot: buoy, driver: driver, sunset: Double(config.sunDrop / SeaConfig.sunSet))
                    .animation(sunAnimation, value: config.sunDrop)
            }
        }
        .frame(width: config.width, height: config.totalHeight, alignment: .topLeading)
        .clipped()
        .accessibilityHidden(true)
    }

    /// 落下 900 毫秒，撤销升回 460 毫秒；曲线同安卓 `TideMotion`。
    private var sunAnimation: Animation? {
        if reduceMotion { return nil }
        return config.sunDrop > 0 ? .timingCurve(0.22, 1, 0.36, 1, duration: 0.9) : .timingCurve(0.2, 0, 0, 1, duration: 0.46)
    }

    private func disc(x: CGFloat, y: CGFloat, radius: CGFloat, _ style: some ShapeStyle) -> some View {
        let k = config.scale, origin = config.origin
        return Circle().fill(style)
            .frame(width: 2 * radius * k, height: 2 * radius * k)
            .offset(x: origin.x + (x - radius) * k, y: origin.y + (y - radius) * k)
    }

    private var sun: some View {
        ZStack(alignment: .topLeading) {
            disc(x: 281, y: 209, radius: 41, LinearGradient(colors: [Color(rgb: 0xFF9366), Color(rgb: 0xFFCC81)],
                                                          startPoint: .top, endPoint: .bottom))
                .opacity(1 - config.night)
            disc(x: 288, y: 197, radius: 28, Color(rgb: SeaTimeSky.moon)).opacity(config.night)
        }
        .offset(y: config.sunDrop)
        .animation(sunAnimation, value: config.sunDrop)
    }

    private var boat: some View {
        let k = config.scale
        let present = config.boat != nil
        return Canvas { context, _ in
            context.scaleBy(x: k, y: k)
            context.translateBy(x: -108, y: -270)
            for shape in SeaPaths.boat {
                let path = SVGPath.path(shape.d), color = Color(rgb: shape.rgb, alpha: shape.alpha)
                if shape.stroke > 0 {
                    context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: shape.stroke, lineCap: .round, lineJoin: .round))
                } else {
                    context.fill(path, with: .color(color))
                }
            }
        }
        .frame(width: 50 * k, height: 52 * k)
        // 桅杆在场景坐标 x=131。
        // 驶进来：从左 14 pt 滑到位并淡入，1.4 秒。
        .offset(x: present ? 0 : -14)
        .opacity(present ? 1 : 0)
        .animation(reduceMotion ? nil : .timingCurve(0.2, 0, 0, 1, duration: 1.4), value: present)
        .offset(x: (config.boat ?? config.width - 130) - 23 * k, y: config.origin.y + 270 * k)
    }

    @ViewBuilder private var veil: some View {
        if config.night > 0 {
            let k = config.scale
            let height = max(190, ((config.fullHeight ?? 0) - config.origin.y) / k - 220) * k
            LinearGradient(stops: [.init(color: Color(rgb: 0x071C3A, alpha: 0), location: 0),
                                   .init(color: Color(rgb: 0x022B4F, alpha: 0.6), location: 0.55),
                                   .init(color: Color(rgb: 0x012A41, alpha: 0.7), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(width: config.width, height: height)
                .offset(y: config.origin.y + 220 * k)
                .opacity(config.night)
        }
    }

    private var lamp: some View {
        let k = config.scale, origin = config.origin
        return Canvas { context, _ in
            context.scaleBy(x: k, y: k)
            context.translateBy(x: -254, y: -149)
            let glow = Color(rgb: 0xFFE7A4)
            context.fill(SVGPath.path("M336 149L254 149L254 196L274 196L336 162Z"), with: .linearGradient(
                Gradient(stops: [.init(color: glow.opacity(0), location: 0), .init(color: glow.opacity(0.09), location: 0.45),
                                 .init(color: glow.opacity(0.19), location: 1)]),
                startPoint: CGPoint(x: 254, y: 0), endPoint: CGPoint(x: 336, y: 0)))
            context.fill(Path(ellipseIn: CGRect(x: 332.5, y: 162.5, width: 7, height: 7)),
                         with: .color(Color(rgb: 0xFFF2B7, alpha: 0.85)))
        }
        .frame(width: 86 * k, height: 50 * k)
        .offset(x: origin.x + 254 * k, y: origin.y + 149 * k)
        .opacity(config.lamp)
        .animation(sunAnimation, value: config.sunDrop)
        .animation(reduceMotion ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: 0.9), value: config.lampOn)
    }
}

/// 浮标单独一层：出帧时只有它重画。
private struct BuoyLayer: View, Animatable {
    let config: SeaConfig
    let spot: SeaBuoy
    let driver: BuoyDriver?
    var sunset: Double

    var animatableData: Double {
        get { sunset }
        set { sunset = newValue }
    }

    var body: some View {
        let pose = driver?.body ?? {
            var still = BuoyBody()
            still.rest()
            return still
        }()
        // 只开浮标周围这一块：拖动、水纹和光晕都出不去，逐帧重画的面积和窗口大小无关。
        let water = config.height - spot.up
        let area = CGRect(x: spot.x - 150, y: water - 140, width: 300, height: 180)
        Canvas { context, _ in
            context.translateBy(x: -area.minX, y: -area.minY)
            BuoyArt.draw(context, body: pose, spot: spot, waterline: water,
                         horizon: config.horizon, night: config.night, sunset: min(max(sunset, 0), 1))
        }
        .frame(width: area.width, height: area.height)
        .offset(x: area.minX, y: area.minY)
    }
}

/// 海景加可以拖的浮标。不给 `driver` 时浮标静止。
struct SeaScene: View {
    let config: SeaConfig
    var driver: BuoyDriver?
    var followsDivider = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SeaArtwork(config: config, driver: driver, followsDivider: followsDivider)
            .allowsHitTesting(false)
            .overlay(alignment: .topLeading) {
                if let driver, let buoy = config.buoy {
                    SeaWindowProbe(driver: driver, reduceMotion: reduceMotion)
                        .frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                    BuoyHandle(driver: driver)
                        .frame(width: 60, height: 68)
                        .cursor(driver.grabbing ? .closedHand : .openHand)
                        .offset(x: buoy.x - 30, y: config.height - buoy.up - 0.45 * buoy.height - 34)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// 看着所在窗口：是不是主窗口、看不看得见、有没有最小化、是否低电量；并提供显示链接。
struct SeaWindowProbe: NSViewRepresentable {
    let driver: BuoyDriver
    let reduceMotion: Bool

    func makeNSView(context: Context) -> ProbeView { ProbeView() }

    func updateNSView(_ view: ProbeView, context: Context) {
        let driver = driver, reduceMotion = reduceMotion
        view.driver = driver
        // 改可观察状态要让开这一次视图更新。
        DispatchQueue.main.async { [weak view] in
            driver.reduceMotion = reduceMotion
            view?.connect()
        }
    }

    static func dismantleNSView(_ view: ProbeView, coordinator: ()) { view.disconnect() }

    final class ProbeView: NSView {
        var driver: BuoyDriver?
        private var observers: [NSObjectProtocol] = []
        private weak var connected: BuoyDriver?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return disconnect() }
            let windowNames: [Notification.Name] = [
                NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification
            ]
            let observe = { [weak self] (name: Notification.Name, object: Any?) -> NSObjectProtocol in
                NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
            }
            observers = windowNames.map { observe($0, window) } + [observe(.NSProcessInfoPowerStateDidChange, nil)]
            DispatchQueue.main.async { [weak self] in self?.connect() }
        }

        func connect() {
            guard window != nil, let driver else { return }
            if connected !== driver {
                connected?.windowVisible = false
                connected = driver
                driver.makeSource = { [weak self] tick in self.map { DisplayLinkSource(view: $0, tick: tick) } }
            }
            refresh()
        }

        func disconnect() {
            connected?.windowVisible = false
            connected?.makeSource = nil
            connected = nil
        }

        private func refresh() {
            guard let window, let driver = connected else { return }
            driver.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            driver.windowKey = window.isKeyWindow
            driver.windowVisible = window.occlusionState.contains(.visible) && !window.isMiniaturized
        }
    }
}

/// 跟着所在屏幕刷新的出帧源。
@MainActor
final class DisplayLinkSource: NSObject, BuoyFrameSource {
    private var link: CADisplayLink?
    private var last: CFTimeInterval?
    private let tick: (TimeInterval) -> Void
    var framesPerSecond: Float = 60 {
        didSet {
            link?.preferredFrameRateRange = CAFrameRateRange(
                minimum: framesPerSecond * 0.8, maximum: framesPerSecond, preferred: framesPerSecond)
        }
    }

    init(view: NSView, tick: @escaping (TimeInterval) -> Void) {
        self.tick = tick
        super.init()
        link = view.displayLink(target: self, selector: #selector(step))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func step(_ link: CADisplayLink) {
        tick(last.map { link.timestamp - $0 } ?? 1.0 / 60)
        last = link.timestamp
    }

    func invalidate() {
        link?.invalidate()
        link = nil
    }
}
