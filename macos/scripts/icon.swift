import AppKit

let args = CommandLine.arguments
guard args.count == 3, let mark = NSImage(contentsOfFile: args[1]) else {
    fatalError("Missing brand SVG or iconset directory")
}
let directory = URL(fileURLWithPath: args[2], isDirectory: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let image = NSImage(size: NSSize(width: pixels, height: pixels), flipped: false) { rect in
            let padding = rect.width * 0.075
            NSColor(red: 252/255, green: 251/255, blue: 246/255, alpha: 1).setFill()
            let paper = rect.insetBy(dx: padding, dy: padding)
            NSBezierPath(roundedRect: paper, xRadius: rect.width * 0.19, yRadius: rect.width * 0.19).fill()
            let inset = rect.width * 0.22
            mark.draw(in: rect.insetBy(dx: inset, dy: inset))
            return true
        }
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { fatalError("Unable to render icon") }
        let suffix = scale == 2 ? "@2x" : ""
        try png.write(to: directory.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
