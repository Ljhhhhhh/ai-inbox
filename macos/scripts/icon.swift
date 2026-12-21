import AppKit
import CoreGraphics

let args = CommandLine.arguments
guard args.count == 3 else {
    fatalError("Usage: icon.swift <mark-svg-path> <iconset-dir>")
}
let directory = URL(fileURLWithPath: args[2], isDirectory: true)

// Fluid minimalist 240x240 brand geometry (y-down coordinate space)
func makeFlapPath() -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 118, y: 28))
    p.addCurve(to: CGPoint(x: 202, y: 112), control1: CGPoint(x: 158, y: 28), control2: CGPoint(x: 202, y: 72))
    p.addCurve(to: CGPoint(x: 132, y: 98), control1: CGPoint(x: 180, y: 113), control2: CGPoint(x: 148, y: 114))
    p.addCurve(to: CGPoint(x: 118, y: 28), control1: CGPoint(x: 116, y: 82), control2: CGPoint(x: 117, y: 50))
    p.closeSubpath()
    return p
}

func makeContourPath() -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 38, y: 158))
    p.addLine(to: CGPoint(x: 38, y: 68))
    p.addCurve(to: CGPoint(x: 78, y: 28), control1: CGPoint(x: 38, y: 44), control2: CGPoint(x: 54, y: 28))
    p.addLine(to: CGPoint(x: 118, y: 28))
    p.addCurve(to: CGPoint(x: 202, y: 112), control1: CGPoint(x: 158, y: 28), control2: CGPoint(x: 202, y: 72))
    p.addLine(to: CGPoint(x: 202, y: 172))
    p.addCurve(to: CGPoint(x: 162, y: 212), control1: CGPoint(x: 202, y: 196), control2: CGPoint(x: 186, y: 212))
    p.addLine(to: CGPoint(x: 92, y: 212))
    return p
}

let flapPath = makeFlapPath()
let contourPath = makeContourPath()

func renderIcon(pixels: Int) -> Data {
    let w = CGFloat(pixels)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { fatalError("Unable to create bitmap context") }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let rect = CGRect(x: 0, y: 0, width: w, height: w)
    let pad = w * 0.098
    let box = rect.insetBy(dx: pad, dy: pad)
    let corner = box.width * 0.2237
    let sqPath = CGPath(roundedRect: box, cornerWidth: corner, cornerHeight: corner, transform: nil)

    // Soft macOS Dock drop shadow
    ctx.saveGState()
    if pixels >= 32 {
        ctx.setShadow(
            offset: CGSize(width: 0, height: -w * 0.018),
            blur: w * 0.036,
            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.28)
        )
    }
    ctx.setFillColor(CGColor(srgbRed: 20/255, green: 62/255, blue: 53/255, alpha: 1))
    ctx.addPath(sqPath)
    ctx.fillPath()
    ctx.restoreGState()

    // Clipped squircle interior
    ctx.saveGState()
    ctx.addPath(sqPath)
    ctx.clip()

    // Deep Pine vertical gradient
    let gradColors = [
        CGColor(srgbRed: 27/255, green: 82/255, blue: 70/255, alpha: 1),
        CGColor(srgbRed: 14/255, green: 47/255, blue: 40/255, alpha: 1)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: gradColors, locations: [0, 1]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: box.midX, y: box.maxY), end: CGPoint(x: box.midX, y: box.minY), options: [])
    }

    // Subtle top ambient sheen
    let glowColors = [
        CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.08),
        CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.0)
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0, 1]) {
        ctx.drawRadialGradient(glow, startCenter: CGPoint(x: box.midX, y: box.maxY), startRadius: 0, endCenter: CGPoint(x: box.midX, y: box.maxY), endRadius: box.width * 0.72, options: [])
    }

    // Crisp inner specular hairline
    if pixels >= 64 {
        let inset = max(0.5, w * 0.003)
        let borderPath = CGPath(roundedRect: box.insetBy(dx: inset, dy: inset), cornerWidth: corner - inset, cornerHeight: corner - inset, transform: nil)
        ctx.addPath(borderPath)
        ctx.setLineWidth(max(1.0, w * 0.005))
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14))
        ctx.strokePath()
    }

    // Centered fluid mark in warm ivory + vermilion curl
    let markRect = box.insetBy(dx: box.width * 0.165, dy: box.height * 0.165)

    ctx.saveGState()
    if pixels >= 64 {
        ctx.setShadow(
            offset: CGSize(width: 0, height: -w * 0.012),
            blur: w * 0.024,
            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.24)
        )
    }
    ctx.translateBy(x: markRect.minX, y: markRect.maxY)
    ctx.scaleBy(x: markRect.width / 240.0, y: -markRect.height / 240.0)

    ctx.setFillColor(CGColor(srgbRed: 234/255, green: 92/255, blue: 48/255, alpha: 1))
    ctx.addPath(flapPath)
    ctx.fillPath()

    ctx.setStrokeColor(CGColor(srgbRed: 252/255, green: 251/255, blue: 246/255, alpha: 1))
    ctx.setLineWidth(22)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.addPath(contourPath)
    ctx.strokePath()
    ctx.restoreGState()

    ctx.restoreGState()

    guard let cgImage = ctx.makeImage() else { fatalError("Unable to snapshot icon") }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("Unable to encode PNG") }
    return png
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let png = renderIcon(pixels: size * scale)
        let suffix = scale == 2 ? "@2x" : ""
        try png.write(to: directory.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
