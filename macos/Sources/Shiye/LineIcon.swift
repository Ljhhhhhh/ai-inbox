import SwiftUI

/// `openpencil-v1/Mac浮标/src/lib.js` 里的整套图标：24 网格、圆头描边。
enum Icon: String, CaseIterable {
    case search, gear, bell, tick, clock, plus, wave, book, bulb, ring, undo, pen, mark, markFilled, more, copy,
         share, archive, trash, ext, down, up, left, right, close, img, file, stop, play, pause, sync, warn, tray,
         phone, mac, server, lib, send, sun, moon, auto, cal, link, lock, eye, folder, chat, review,
         judge, merge, mail

    struct Part {
        let path: Path
        var fill = false
        /// 设计稿单独指定的线宽（按默认 1.8 计）。
        var width: CGFloat?
    }

    var parts: [Part] { Self.table[self] ?? [] }

    private static func p(_ data: String, fill: Bool = false, width: CGFloat? = nil) -> Part {
        Part(path: SVGPath.path(data), fill: fill, width: width)
    }

    private static func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Part {
        p("M\(x - r) \(y)a\(r) \(r) 0 1 0 \(2 * r) 0a\(r) \(r) 0 1 0 \(-2 * r) 0z")
    }

    private static func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, fill: Bool = false) -> Part {
        Part(path: Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r, style: .circular), fill: fill)
    }

    private static let table: [Icon: [Part]] = [
        .search: [circle(10.5, 10.5, 6), p("M15 15l5 5")],
        .gear: [circle(12, 12, 2.75), p("M12.19 3.4h-0.38a1.72 1.72 0 0 0 -1.72 1.72v0.15a1.72 1.72 0 0 1 -0.86 1.49l-0.37 0.21a1.72 1.72 0 0 1 -1.72 0l-0.13 -0.07a1.72 1.72 0 0 0 -2.35 0.63l-0.19 0.33a1.72 1.72 0 0 0 0.63 2.35l0.13 0.09a1.72 1.72 0 0 1 0.86 1.48v0.44a1.72 1.72 0 0 1 -0.86 1.5l-0.13 0.08a1.72 1.72 0 0 0 -0.63 2.35l0.19 0.33a1.72 1.72 0 0 0 2.35 0.63l0.13 -0.07a1.72 1.72 0 0 1 1.72 0l0.37 0.21a1.72 1.72 0 0 1 0.86 1.49V18.88a1.72 1.72 0 0 0 1.72 1.72h0.38a1.72 1.72 0 0 0 1.72 -1.72v-0.15a1.72 1.72 0 0 1 0.86 -1.49l0.37 -0.21a1.72 1.72 0 0 1 1.72 0l0.13 0.07a1.72 1.72 0 0 0 2.35 -0.63l0.19 -0.34a1.72 1.72 0 0 0 -0.63 -2.35l-0.13 -0.07a1.72 1.72 0 0 1 -0.86 -1.5v-0.43a1.72 1.72 0 0 1 0.86 -1.5l0.13 -0.08a1.72 1.72 0 0 0 0.63 -2.35l-0.19 -0.33a1.72 1.72 0 0 0 -2.35 -0.63l-0.13 0.07a1.72 1.72 0 0 1 -1.72 0l-0.37 -0.21a1.72 1.72 0 0 1 -0.86 -1.49V5.12a1.72 1.72 0 0 0 -1.72 -1.72z")],
        .bell: [p("M6 17v-6c0-3.5 2.5-6 6-6s6 2.5 6 6v6l2 1.5H4zM10 21h4")],
        .tick: [p("M5.5 12.5l4.3 4.3 9-9.2")],
        .clock: [circle(12, 12, 8.5), p("M12 7.5V12l3 1.5")],
        .plus: [p("M12 5v14M5 12h14")],
        .wave: [p("M4 10v4M8 7v10M12 4.5v15M16 8v8M20 10.5v3")],
        .book: [p("M12 6.5C10 5 7 4.6 3.5 5v13c3.5-.4 6.5 0 8.5 1.5 2-1.5 5-1.9 8.5-1.5V5C17 4.6 14 5 12 6.5zM12 6.5v13")],
        .bulb: [p("M9 17h6M10 20h4M8.5 14.5C6.8 13.3 6 11.7 6 10a6 6 0 0112 0c0 1.7-.8 3.3-2.5 4.5V17h-7z")],
        .ring: [circle(12, 12, 7.5)],
        .undo: [p("M5 9h9a5 5 0 010 10H9M5 9l4-4M5 9l4 4")],
        .pen: [p("M5 19l1-4L16 5l3 3L9 18zM13.5 7.5l3 3")],
        .mark: [p("M7 4.5h10v15l-5-3.8-5 3.8z")],
        .markFilled: [p("M7 4.5h10v15l-5-3.8-5 3.8z", fill: true)],
        .more: [p("M6 12h.01M12 12h.01M18 12h.01", width: 2.8)],
        .copy: [rect(8.5, 8.5, 11, 11, 2.5), p("M15.5 5.5a1.5 1.5 0 00-1.5-1H6.5a2 2 0 00-2 2V14a1.5 1.5 0 001 1.5")],
        .share: [p("M12 15V4M8 7.5L12 3.5l4 4M6 11.5v7a1.5 1.5 0 001.5 1.5h9a1.5 1.5 0 001.5-1.5v-7")],
        .archive: [p("M4 5h16v4H4zM5.5 9v9A1.5 1.5 0 007 19.5h10a1.5 1.5 0 001.5-1.5V9M10 13h4")],
        .trash: [p("M5 7h14M9.5 7V4.5h5V7M7 7l.8 12.5h8.4L17 7M10.5 10.5v5.5M13.5 10.5v5.5")],
        .ext: [p("M13.5 5H19v5.5M19 5l-8 8M17 14v4a1.5 1.5 0 01-1.5 1.5h-9A1.5 1.5 0 015 18V9a1.5 1.5 0 011.5-1.5H10")],
        .down: [p("M7 10l5 5 5-5")],
        .up: [p("M7 14l5-5 5 5")],
        .left: [p("M14.5 6l-6 6 6 6")],
        .right: [p("M9.5 6l6 6-6 6")],
        .close: [p("M6.5 6.5l11 11M17.5 6.5l-11 11")],
        .img: [rect(4, 5, 16, 14, 2.5), circle(9, 10, 1.5), p("M5 17l4.5-4 3 2.5L16 12l4 4")],
        .file: [p("M7 3.5h7l4 4v13H7zM14 3.5v4h4M10 12.5h5M10 16h5")],
        .stop: [rect(7, 7, 10, 10, 2, fill: true)],
        .play: [p("M8.5 6v12l9.5-6z", fill: true)],
        .pause: [p("M9 6.5v11M15 6.5v11", width: 3)],
        .sync: [p("M5 11a7 7 0 0112-4l2 2M19 13a7 7 0 01-12 4l-2-2M19 5v4h-4M5 19v-4h4")],
        .warn: [circle(12, 12, 8.5), p("M12 7.5v5.5M12 16.2v.1")],
        .tray: [p("M4.5 13.5L7 5.5h10l2.5 8v5h-15zM4.5 13.5h4.2c.4 1.8 1.6 2.7 3.3 2.7s2.9-.9 3.3-2.7h4.2")],
        .phone: [rect(7, 3.5, 10, 17, 2.5), p("M11 17.5h2")],
        .mac: [rect(4, 5, 16, 11, 2), p("M2.5 19h19")],
        .server: [rect(4.5, 4.5, 15, 6, 2), rect(4.5, 13.5, 15, 6, 2), p("M8 7.5h.01M8 16.5h.01", width: 2.6)],
        .lib: [p("M5 5h4v14H5zM9 5h4v14H9zM14.2 6l3.6-.9 3 13-3.6.9z")],
        .send: [p("M12 19V5.5M6.5 11L12 5.5l5.5 5.5")],
        .sun: [circle(12, 12, 4), p("M12 3.5v2M12 18.5v2M3.5 12h2M18.5 12h2M6 6l1.4 1.4M16.6 16.6L18 18M18 6l-1.4 1.4M7.4 16.6L6 18")],
        .moon: [p("M19 14.5A7.5 7.5 0 019.5 5a7.5 7.5 0 109.5 9.5z")],
        .auto: [circle(12, 12, 8), p("M12 4a8 8 0 010 16z", fill: true)],
        .cal: [rect(4.5, 5.5, 15, 14, 3), p("M4.5 10h15M8.5 3.5v3.5M15.5 3.5v3.5")],
        .link: [p("M10 14a3.5 3.5 0 005 0l3-3a3.5 3.5 0 00-5-5l-1 1M14 10a3.5 3.5 0 00-5 0l-3 3a3.5 3.5 0 005 5l1-1")],
        .lock: [rect(6, 10.5, 12, 9, 2.5), p("M8.5 10.5V8a3.5 3.5 0 017 0v2.5")],
        .eye: [p("M3 12s3.3-6 9-6 9 6 9 6-3.3 6-9 6-9-6-9-6z"), circle(12, 12, 2.6)],
        .folder: [p("M4 7a1.5 1.5 0 011.5-1.5H10l2 2.5h6.5A1.5 1.5 0 0120 9.5V17a1.5 1.5 0 01-1.5 1.5h-13A1.5 1.5 0 014 17z")],
        .chat: [p("M5 6.5A1.5 1.5 0 016.5 5h11A1.5 1.5 0 0119 6.5v8a1.5 1.5 0 01-1.5 1.5H11l-4 3.5V16h-.5A1.5 1.5 0 015 14.5z")],
        .review: [p("M5 8a8 8 0 0114 2M19 5v5h-5M19 16a8 8 0 01-14-2M5 19v-5h5")],
        .judge: [p("M5 18.5V13M10 18.5V9M15 18.5v-7M20 18.5V5.5")],
        .merge: [p("M7 4v5c0 3 5 3 5 6v5M17 4v5c0 3-5 3-5 6")],
        .mail: [rect(3.5, 5.5, 17, 13, 2.5), p("M4.5 7l7.5 6 7.5-6")],
    ]
}

/// 图标取当前前景色。装饰用途，默认不进读屏；只有图标的控件由外层给中文说明。
struct LineIcon: View {
    let icon: Icon
    var size: CGFloat
    var weight: CGFloat

    init(_ icon: Icon, size: CGFloat = 18, weight: CGFloat = 1.8) {
        self.icon = icon
        self.size = size
        self.weight = weight
    }

    var body: some View {
        Canvas { context, canvas in
            context.scaleBy(x: canvas.width / 24, y: canvas.height / 24)
            for part in icon.parts {
                if part.fill { context.fill(part.path, with: .foreground) }
                context.stroke(part.path, with: .foreground,
                               style: StrokeStyle(lineWidth: part.width.map { $0 * weight / 1.8 } ?? weight,
                                                  lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
