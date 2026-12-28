import AppKit

/// 用 `Resources/` 里的矢量出应用图标的各个尺寸。16 和 32 像素用简化版。
let args = CommandLine.arguments
guard args.count == 3 else {
    fatalError("Usage: icon.swift <resources-dir> <iconset-dir>")
}
let resources = URL(fileURLWithPath: args[1], isDirectory: true)
let directory = URL(fileURLWithPath: args[2], isDirectory: true)

func load(_ name: String) -> NSImage {
    guard let image = NSImage(contentsOf: resources.appendingPathComponent(name)) else { fatalError("Unable to read \(name)") }
    return image
}

let full = load("AppIcon.svg")
let small = load("AppIcon-small.svg")

func render(pixels: Int) -> Data {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { fatalError("Unable to create bitmap") }
    let side = CGFloat(pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    // 程序坞里的投影。小尺寸不加，免得糊。
    if pixels > 32 {
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -side * 0.012)
        shadow.shadowBlurRadius = side * 0.024
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.26)
        shadow.set()
    }
    context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
    (pixels > 32 ? full : small).draw(in: NSRect(x: 0, y: 0, width: side, height: side))
    context.cgContext.endTransparencyLayer()
    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else { fatalError("Unable to encode PNG") }
    return png
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        try render(pixels: size * scale).write(to: directory.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
