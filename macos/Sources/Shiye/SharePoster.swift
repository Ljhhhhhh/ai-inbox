import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

enum PosterStyle: String, CaseIterable {
    case sea, night, plain
    var label: String {
        switch self {
        case .sea: "海面"
        case .night: "夜航"
        case .plain: "素纸"
        }
    }
}

/// 图上放哪几项。标题和想法正文总在。
struct PosterFields: Equatable {
    var summary = true
    var points = true
    var source = true
}

/// 二维码只指向公开网页：本机、内网地址和太密的长网址不出码。
enum PosterLink {
    /// 版本 10。再密的码在手机上就难扫了。
    static let maxModules = 57

    static func isPublic(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, url.password == nil,
              let rawHost = url.host()?.lowercased() else { return false }
        let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
        guard host.contains("."), !host.contains(":") else { return false }
        if ["localhost", "local", "lan", "internal", "home.arpa"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return false
        }
        let labels = host.split(separator: ".")
        guard let last = labels.last else { return false }
        // 浏览器也把 127.1、八进制和十六进制等形式当作 IP 地址。
        guard last.allSatisfy({ $0.isASCII && $0.isNumber }) || last.hasPrefix("0x") else { return true }
        let parts = labels.compactMap { Int($0) }
        guard parts.count == 4, parts.map(String.init).joined(separator: ".") == host,
              parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        return !(parts[0] == 10 || parts[0] == 127 || parts[0] == 0
                 || (parts[0] == 192 && parts[1] == 168) || (parts[0] == 169 && parts[1] == 254)
                 || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 100 && (64...127).contains(parts[1])))
    }

    static func code(for url: URL?) -> CGImage? {
        guard let url, let safe = ShareSource.publicURL(url) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(safe.absoluteString.utf8)
        filter.correctionLevel = "M"
        // 生成的图四周各带一格白边。
        guard let output = filter.outputImage, Int(output.extent.width) - 2 <= maxModules else { return nil }
        let colored = output.transformed(by: .init(scaleX: 8, y: 8))
            .applyingFilter("CIFalseColor", parameters: [
                "inputColor0": CIColor(red: 19 / 255, green: 47 / 255, blue: 55 / 255), "inputColor1": CIColor.white
            ])
        return CIContext().createCGImage(colored, from: colored.extent)
    }
}

/// 分享海报。版面同安卓 `PosterImage.kt`：宽 360 格，按 3 倍导出；颜色随样式，不随应用外观。
struct PosterView: View {
    let parts: ShareParts
    let style: PosterStyle

    static let width: CGFloat = 360
    private var night: Bool { style == .night }
    private var paper: Color { Color(rgb: night ? 0x0F252C : 0xFFFEFB) }
    private var ink: Color { Color(rgb: night ? 0xF2F4EA : 0x132F37) }
    private var text: Color { Color(rgb: night ? 0xD5DFDA : 0x2B454C) }
    private var sub: Color { Color(rgb: night ? 0xA6C4C2 : 0x536A70) }
    private var teal: Color { Color(rgb: night ? 0x9EE0CD : 0x006D6B) }
    private var fair: Color { Color(rgb: night ? 0xEDC189 : 0x8A5A12) }

    /// 海景一格对应图上几点。
    private static let unit = width / 412

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            top
            VStack(alignment: .leading, spacing: 0) {
                if !parts.body.isEmpty { paragraph(parts.body).padding(.bottom, 16) }
                if !parts.partialNotice.isEmpty {
                    Text(parts.partialNotice).font(.ui(12)).lineSpacing(3).foregroundStyle(fair).padding(.bottom, 10)
                }
                if !parts.summary.isEmpty { paragraph(parts.summary).padding(.bottom, 16) }
                ForEach(Array(parts.points.enumerated()), id: \.offset) { index, point in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text("\(index + 1)").font(.ui(14, .semibold)).foregroundStyle(teal)
                            .frame(width: 22, alignment: .leading)
                        paragraph(point)
                    }
                    .padding(.bottom, 10)
                }
                footer.padding(.top, 10)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(paper)
        .environment(\.colorScheme, night ? .dark : .light)
    }

    private func paragraph(_ value: String) -> some View {
        Text(value).font(.ui(15)).lineSpacing(8).foregroundStyle(text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var title: some View {
        Text(parts.title)
            .font(.ui(27, .semibold))
            .lineSpacing(6)
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity, minHeight: 39, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 24)
    }

    @ViewBuilder private var top: some View {
        if style == .plain {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: 116)
                if !parts.title.isEmpty { title.padding(.bottom, 18) }
            }
            .background(alignment: .top) {
                Canvas { context, _ in
                    context.stroke(SVGPath.path("M0 88Q30 79 60 88T120 88T180 88T240 88T300 88T360 88"),
                                   with: .color(Color(rgb: 0x78C6BF)), lineWidth: 2.5)
                    drawBuoy(context, x: 54, waterline: 88, height: 58, horizon: 0)
                }
            }
        } else {
            // 天空给标题让位：标题多高，海景整体下移多少。
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: 28)
                if parts.title.isEmpty { Color.clear.frame(height: 39) } else { title }
                Color.clear.frame(height: 6 + 198 * Self.unit + 26)
            }
            .background { Canvas { context, size in drawSea(context, size: size) } }
        }
    }

    private func drawBuoy(_ context: GraphicsContext, x: CGFloat, waterline: CGFloat, height: CGFloat, horizon: CGFloat) {
        var still = BuoyBody()
        still.rest()
        var tilted = context
        tilted.translateBy(x: x, y: waterline)
        tilted.rotate(by: .degrees(7))
        tilted.translateBy(x: -x, y: -waterline)
        BuoyArt.draw(tilted, body: still, spot: SeaBuoy(x: x, height: height, up: 0), waterline: waterline,
                     horizon: horizon, night: night ? 1 : 0, sunset: 0)
    }

    /// 天、日月、远山、海、浮标和灯塔。图形同首页海景。
    private func drawSea(_ canvas: GraphicsContext, size: CGSize) {
        // 水面画得比这块深，裁在纸面以内免得盖住下面的字；离底边留几点，缩小导出时接缝不露蓝线。
        var context = canvas
        context.clip(to: Path(CGRect(x: 0, y: 0, width: size.width, height: size.height - 4)))
        let unit = Self.unit
        // 纸的浪沿在底边往上 26。
        let waterline = size.height - 26
        let top = waterline - 330 * unit
        let horizon = top + 284 * unit

        func band(_ from: CGFloat, _ to: CGFloat, _ stops: [(Double, UInt32)]) {
            context.fill(Path(CGRect(x: 0, y: from, width: size.width, height: to - from)), with: .linearGradient(
                Gradient(stops: stops.map { .init(color: Color(rgb: $0.1), location: $0.0) }),
                startPoint: CGPoint(x: 0, y: from), endPoint: CGPoint(x: 0, y: to)))
        }
        let sky: SeaSky = night ? .night : .day
        band(0, horizon + 2, zip(sky.offsets, sky.colors).map { ($0, $1) })

        var scene = context
        scene.translateBy(x: 0, y: top)
        scene.scaleBy(x: unit, y: unit)
        func draw(_ shapes: [SeaShape], in target: GraphicsContext, alpha: Double = 1) {
            for shape in shapes {
                let path = SVGPath.path(shape.d), color = Color(rgb: shape.rgb, alpha: shape.alpha * alpha)
                if shape.stroke > 0 {
                    target.stroke(path, with: .color(color),
                                  style: StrokeStyle(lineWidth: shape.stroke, lineCap: .round, lineJoin: .round))
                } else {
                    target.fill(path, with: .color(color))
                }
            }
        }

        if night { draw(SeaPaths.stars, in: scene) }
        let center = night ? CGPoint(x: 288, y: 197) : CGPoint(x: 281, y: 209)
        let radius: CGFloat = night ? 28 : 41
        scene.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)),
                   with: .linearGradient(Gradient(colors: night ? [Color(rgb: SeaTimeSky.moon), Color(rgb: SeaTimeSky.moon)]
                                                  : [Color(rgb: 0xFF9366), Color(rgb: 0xFFCC81)]),
                                         startPoint: CGPoint(x: 0, y: center.y - radius),
                                         endPoint: CGPoint(x: 0, y: center.y + radius)))
        draw(SeaPaths.clouds, in: scene, alpha: night ? 0.1 : 1)
        // 燕鸥往下挪一点，最高那只才不碰标题末行。
        var low = scene
        low.translateBy(x: 0, y: 14)
        draw(SeaPaths.terns, in: low, alpha: night ? 0.2 : 1)
        draw(SeaPaths.farHills, in: scene, alpha: night ? 0.35 : 1)

        band(horizon, horizon + 90, night
             ? [(0, 0x42707A), (0.23, 0x2A5C6C), (0.64, 0x14465A), (1, 0x012A41)]
             : [(0, 0xA3D4C9), (0.23, 0x78C6BF), (0.64, 0x359FA6), (1, 0x168291)])

        draw(SeaPaths.ripples, in: scene, alpha: night ? 0.35 : 1)
        if night {
            let beam = Color(rgb: 0xFFE7A4)
            scene.fill(SVGPath.path("M336 150L176 122L176 204L336 162Z"), with: .linearGradient(
                Gradient(colors: [beam.opacity(0.5), beam.opacity(0)]),
                startPoint: CGPoint(x: 336, y: 0), endPoint: CGPoint(x: 176, y: 0)))
        }
        draw(SeaPaths.headland, in: scene)
        draw(SeaPaths.tower, in: scene)
        draw(SeaPaths.trees, in: scene)
        if night { scene.fill(Path(CGRect(x: 333, y: 160, width: 6, height: 12)), with: .color(Color(rgb: 0xFFF2B7))) }

        drawBuoy(context, x: 96, waterline: horizon + 30, height: 74, horizon: horizon)

        // 纸的上沿是一道浪。
        var wave = Path()
        wave.move(to: CGPoint(x: 0, y: size.height))
        for x in stride(from: 0, through: size.width + 4, by: 4) {
            wave.addLine(to: CGPoint(x: x, y: waterline + 4.5 + 4.5 * sin(0.9 + 2 * .pi * x / 150)))
        }
        wave.addLine(to: CGPoint(x: size.width + 4, y: size.height))
        wave.closeSubpath()
        canvas.fill(wave, with: .color(paper))
    }

    private var footer: some View {
        let code = PosterLink.code(for: parts.source)
        let host = parts.source.flatMap(ShareSource.publicURL)?.host()
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("浮标").font(.ui(14, .semibold)).foregroundStyle(ink)
                HStack(spacing: 12) {
                    if let host {
                        Text("原文 " + (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)).lineLimit(1)
                    } else {
                        Text("先收下，再决定下一步")
                    }
                    if code != nil { Text("扫码看原文").fixedSize() }
                }
                .font(.ui(12))
                .foregroundStyle(sub)
            }
            Spacer(minLength: 0)
            if let code {
                Image(decorative: code, scale: 1).interpolation(.none).resizable().frame(width: 60, height: 60)
                    .padding(6)
                    .background(.white, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .frame(minHeight: 72)
    }
}

@MainActor
enum SharePoster {
    static func render(_ parts: ShareParts, style: PosterStyle) -> CGImage? {
        let renderer = ImageRenderer(content: PosterView(parts: parts, style: style))
        var height: CGFloat = 0
        renderer.render { size, _ in height = size.height }
        // 很长的内容降低倍率，整篇照样画完，不让位图过大。
        renderer.scale = min(3, 12000 / max(height, 1))
        return renderer.cgImage
    }

    /// 弹窗和右键菜单里点完就关了，预览作为主窗口的面板打开。
    static func preview(_ entry: Entry) {
        DispatchQueue.main.async {
            guard let window = NSApp.mainWindow, window.attachedSheet == nil else { return }
            let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            sheet.contentViewController = NSHostingController(
                rootView: PosterPanel(parts: entry.shareParts) { window.endSheet(sheet) })
            window.beginSheet(sheet)
        }
    }
}
