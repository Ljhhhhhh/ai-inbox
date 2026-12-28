import CoreImage.CIFilterBuiltins
import CoreText
import SwiftUI
import UIKit

// 分享海报。照安卓 PosterImage.kt：版面按 360 格排，整体放大到输出倍数，
// 所以预览和发出去的图换行完全一样。

struct Poster {
    let image: UIImage
    /// 标题超过四行收了尾。
    let shortened: Bool
    /// 内容长过一张图能装下的高度，图上和界面都要说。
    let cut: Bool
}

/// 二维码指向哪里：网址能用就指向原文，否则指向项目主页，说明文字跟着换。
struct PosterLink {
    static let project = "https://github.com/Ljhhhhhh/ai-inbox"
    /// 版本 10。再密的码在手机上就难扫了。
    static let maxModules = 57

    let url: String
    let caption: String
    let modules: [[Bool]]

    static func make(_ source: String) -> PosterLink? {
        if let url = URL(string: source), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
           url.host?.isEmpty == false, let modules = qr(url.absoluteString), modules.count <= maxModules {
            return PosterLink(url: url.absoluteString, caption: "扫码看原文", modules: modules)
        }
        return qr(project).map { PosterLink(url: project, caption: "先收下，再决定下一步", modules: $0) }
    }

    /// 生成器输出一像素一格并带白边，这里裁掉白边。
    private static func qr(_ text: String) -> [[Bool]]? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "L"
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 255, count: width * height)
        pixels.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let dark = (0..<height).flatMap { y in (0..<width).compactMap { pixels[y * width + $0] < 128 ? ($0, y) : nil } }
        guard let left = dark.map(\.0).min(), let right = dark.map(\.0).max(),
              let top = dark.map(\.1).min(), let bottom = dark.map(\.1).max() else { return nil }
        return (top...bottom).map { y in (left...right).map { pixels[y * width + $0] < 128 } }
    }
}

@MainActor
enum PosterImage {
    private static let width: CGFloat = 360, maxHeight: CGFloat = 5000, textWidth: CGFloat = 312
    private nonisolated static let side: CGFloat = 24
    /// 图尾署名、二维码、段间距，加上「放不下了」那一行；留够了整图才不超过 `maxHeight`。
    private static let footerRoom: CGFloat = 160
    /// 远超一张图装得下的字数，免得为画不进去的字排版。
    private static let maxChars = 20_000

    /// 样式不跟系统夜间走，颜色写死。
    private struct Palette {
        let paper, ink, body, sub, teal, fair: UInt32
        static let day = Palette(paper: 0xFFFEFB, ink: 0x132F37, body: 0x2B454C, sub: 0x536A70, teal: 0x006D6B, fair: 0x8F5A1E)
        static let night = Palette(paper: 0x0F252C, ink: 0xF2F4EA, body: 0xD5DFDA, sub: 0xA6C4C2, teal: 0x9EE0CD, fair: 0xEDC189)
    }

    static func render(_ content: ShareContent, style: PosterStyle, scale: CGFloat) -> Poster? {
        guard let link = PosterLink.make(content.source) else { return nil }
        let colors = style == .night ? Palette.night : Palette.day
        var draws: [(CGContext) -> Void] = []
        var cut = false, shortened = false
        var y: CGFloat = 0

        func text(_ value: String, _ font: UIFont, _ color: UInt32, x: CGFloat, top: CGFloat, height: CGFloat) {
            let line = CTLineCreateWithAttributedString(attributed(value, font, color))
            draws.append { draw(line, in: $0, x: x, top: top, height: height, font: font) }
        }

        /// `gap` 是段后留白，没画出来的段落不占地方。
        func block(_ value: String, size: CGFloat = 15, height: CGFloat = 26, color: UInt32, x: CGFloat = side,
                   gap: CGFloat = 0) {
            let room = Int((maxHeight - footerRoom - y) / height)
            guard !cut, room >= 1 else {
                cut = true
                return
            }
            let shown = String(value.prefix(maxChars))
            let font = UIFont.systemFont(ofSize: size)
            let (lines, truncated) = wrap(shown, font, color, width: side + textWidth - x, limit: room)
            if truncated || shown.count < value.count { cut = true }
            for (index, line) in lines.enumerated() {
                let top = y + CGFloat(index) * height
                draws.append { draw(line, in: $0, x: x, top: top, height: height, font: font) }
            }
            y += CGFloat(lines.count) * height + gap
        }

        // 标题最多四行；开头的书名号向左悬出；两行时在最靠近中间的停顿后断。
        var titleHeight: CGFloat = 0
        let titleTop: CGFloat = style == .plain ? 116 : 28
        if !content.posterTitle.isEmpty {
            let title = content.posterTitle
            let font = UIFont.systemFont(ofSize: 27, weight: .semibold)
            let hang: CGFloat = title.first.map { "《“「『【（".contains($0) } == true ? 13 : 0
            func lay(_ value: String) -> (lines: [CTLine], truncated: Bool) {
                wrap(value, font, colors.ink, width: textWidth, limit: 4, firstExtra: hang)
            }
            var laid = lay(title)
            if laid.lines.count == 2 {
                let characters = Array(title)
                let pause = characters.indices.dropLast().filter { "，、：；？！。".contains(characters[$0]) }
                    .min { abs($0 + 1 - characters.count / 2) < abs($1 + 1 - characters.count / 2) }
                if let pause {
                    let split = lay(String(characters[...pause]) + "\n" + String(characters[(pause + 1)...]))
                    if split.lines.count == 2 && !split.truncated { laid = split }
                }
            }
            shortened = laid.truncated
            for (index, line) in laid.lines.enumerated() {
                let top = titleTop + CGFloat(index) * 39
                draws.append { draw(line, in: $0, x: index == 0 ? side - hang : side, top: top, height: 39, font: font) }
            }
            titleHeight = CGFloat(laid.lines.count) * 39
        }

        // 天空给标题让位，海景整体跟着下移；没有标题也留一行的天。
        let unit = width / 412
        var waterline: CGFloat = 0
        var art: UIImage?
        if style == .plain {
            y = titleHeight == 0 ? 116 : 116 + titleHeight + 18
            art = plainArt(scale: scale)
        } else {
            let skyText = 28 + max(titleHeight, 39) + 6
            waterline = skyText + (330 - 132) * unit
            y = waterline + 26
            art = seaArt(height: skyText + (390 - 132) * unit, night: style == .night, scale: scale)
        }
        guard let art else { return nil }

        if !content.body.isEmpty { block(content.body, color: colors.body, gap: 16) }
        if !content.partialNotice.isEmpty {
            block(content.partialNotice, size: 12, height: 18, color: colors.fair, gap: 10)
        }
        if !content.summary.isEmpty { block(content.summary, color: colors.body, gap: 16) }
        for (index, point) in content.points.enumerated() {
            let top = y
            block(point, color: colors.body, x: 46, gap: 10)
            if y == top { break }
            text("\(index + 1)", .systemFont(ofSize: 14, weight: .semibold), colors.teal, x: side, top: top, height: 26)
        }
        if cut {
            text("后面的内容图上放不下了", .systemFont(ofSize: 12), colors.sub, x: side, top: y, height: 18)
            y += 28
        }

        // 图尾：署名、原文网站和二维码。
        let code = y + 10
        let height = code + 72 + 24
        let brand = UIFont.systemFont(ofSize: 14, weight: .semibold), small = UIFont.systemFont(ofSize: 12)
        /// 二维码左边这一栏宽 232；返回实际用掉的宽度。
        @discardableResult
        func label(_ value: String, _ font: UIFont, _ color: UInt32, center: CGFloat, right: Bool = false) -> CGFloat {
            var shown = value
            while measure(shown, font) > 232 && shown.count > 1 { shown = String(shown.dropLast(2)) + "…" }
            let used = measure(shown, font)
            text(shown, font, color, x: right ? 256 - used : side, top: center - 9, height: 18)
            return used
        }
        label("浮标", brand, colors.ink, center: code + 21)
        var used: CGFloat = 0
        if !content.source.isEmpty {
            used = label("原文 \(URL(string: content.source)?.host ?? content.source)", small, colors.sub, center: code + 43)
        }
        // 说明和原文网站同一行，放不下才换到下一行。
        label(link.caption, small, colors.sub,
              center: code + (used + 12 + measure(link.caption, small) <= 232 ? 43 : 61), right: true)

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        format.preferredRange = .standard
        let size = CGSize(width: width, height: height.rounded(.up))
        let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            context.setFillColor(UIColor(tideRGB: colors.paper).cgColor)
            context.fill(CGRect(origin: .zero, size: size))
            art.draw(at: .zero)
            if style != .plain {
                // 纸的上沿是一道浪。
                context.move(to: CGPoint(x: 0, y: size.height))
                for x in stride(from: CGFloat(0), through: width + 4, by: 4) {
                    context.addLine(to: CGPoint(x: x, y: waterline + 4.5 + 4.5 * sin(0.9 + 2 * .pi * x / 150)))
                }
                context.addLine(to: CGPoint(x: width + 4, y: size.height))
                context.closePath()
                context.setFillColor(UIColor(tideRGB: colors.paper).cgColor)
                context.fillPath()
            }
            for item in draws { item(context) }
            context.setFillColor(UIColor.white.cgColor)
            context.addPath(CGPath(roundedRect: CGRect(x: 264, y: code, width: 72, height: 72),
                                   cornerWidth: 8, cornerHeight: 8, transform: nil))
            context.fillPath()
            drawCode(link.modules, in: context, x: 264, y: code, scale: scale)
        }
        return Poster(image: image, shortened: shortened, cut: cut)
    }

    /// 二维码按整像素画，格子边缘才不发虚；四周各留两格白边。
    private static func drawCode(_ modules: [[Bool]], in context: CGContext, x: CGFloat, y: CGFloat, scale: CGFloat) {
        let box = 72 * scale
        let cell = max((box / CGFloat(modules.count + 4)).rounded(.down), 1)
        let inset = (box - cell * CGFloat(modules.count)) / 2
        let left = (x * scale + inset).rounded(), top = (y * scale + inset).rounded()
        context.setShouldAntialias(false)
        context.setFillColor(UIColor(tideRGB: Palette.day.ink).cgColor)
        for (row, line) in modules.enumerated() {
            for (column, dark) in line.enumerated() where dark {
                context.fill(CGRect(x: (left + CGFloat(column) * cell) / scale, y: (top + CGFloat(row) * cell) / scale,
                                    width: cell / scale, height: cell / scale))
            }
        }
    }

    // MARK: - 排字

    private static func attributed(_ value: String, _ font: UIFont, _ color: UInt32) -> NSAttributedString {
        NSAttributedString(string: value, attributes: [
            .font: font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): UIColor(tideRGB: color).cgColor,
        ])
    }

    private static func measure(_ value: String, _ font: UIFont) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed(value, font, 0)), nil, nil, nil))
    }

    /// 断成不超过 `limit` 行；放不下时最后一行收成省略号。
    private static func wrap(_ value: String, _ font: UIFont, _ color: UInt32, width: CGFloat, limit: Int,
                             firstExtra: CGFloat = 0) -> (lines: [CTLine], truncated: Bool) {
        let string = attributed(value, font, color)
        let setter = CTTypesetterCreateWithAttributedString(string)
        var lines: [CTLine] = []
        var start = 0
        while start < string.length {
            let room = width + (lines.isEmpty ? firstExtra : 0)
            let count = max(CTTypesetterSuggestLineBreak(setter, start, Double(room)), 1)
            if lines.count == limit - 1 && start + count < string.length {
                var last = (string.string as NSString).substring(with: NSRange(location: start, length: count))
                    .trimmingCharacters(in: .newlines)
                while !last.isEmpty && measure(last + "…", font) > room { last.removeLast() }
                lines.append(CTLineCreateWithAttributedString(attributed(last + "…", font, color)))
                return (lines, true)
            }
            lines.append(CTTypesetterCreateLine(setter, CFRange(location: start, length: count)))
            start += count
        }
        return (lines, false)
    }

    /// 行高按整行算，字在行里居中。
    private static func draw(_ line: CTLine, in context: CGContext, x: CGFloat, top: CGFloat, height: CGFloat, font: UIFont) {
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: x, y: top + height / 2 + (font.ascender + font.descender) / 2)
        CTLineDraw(line, context)
    }

    // MARK: - 海景

    /// 海面和夜航：首页那片海，帆船不进图，加一只浮标。
    private static func seaArt(height: CGFloat, night: Bool, scale: CGFloat) -> UIImage? {
        let unit = width / 412
        let horizon = height - (390 - SeaGeometry.horizonDesignY) * unit
        let view = ZStack(alignment: .topLeading) {
            SeaScene(width: width, height: height, night: night ? 1 : 0, lamp: night ? 1 : 0, boatOffset: -2000)
            Canvas { context, _ in
                BuoyArt.draw(context, body: BuoyPhysics(), spot: BuoySpot(x: 96, height: 74, up: 0),
                             waterline: horizon + 30, horizon: horizon, night: night ? 1 : 0, sunset: 0)
            }
        }
        .frame(width: width, height: height)
        return image(view, scale: scale)
    }

    /// 素纸：一条水线和一只小浮标。
    private static func plainArt(scale: CGFloat) -> UIImage? {
        let view = Canvas { context, _ in
            context.stroke(SVGPath.path("M0 88Q30 79 60 88T120 88T180 88T240 88T300 88T360 88"),
                           with: .color(Color(tideRGB: 0x78C6BF)), lineWidth: 2.5)
            BuoyArt.draw(context, body: BuoyPhysics(), spot: BuoySpot(x: 54, height: 58, up: 0),
                         waterline: 88, horizon: 60, night: 0, sunset: 0)
        }
        .frame(width: width, height: 116)
        return image(view, scale: scale)
    }

    private static func image(_ view: some View, scale: CGFloat) -> UIImage? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        return renderer.uiImage
    }
}
