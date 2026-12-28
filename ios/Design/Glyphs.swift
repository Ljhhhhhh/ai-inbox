import SwiftUI

/// 24 网格的圆头描边图标，路径取自安卓 `res/drawable/fubiao_*.xml`。
enum TideGlyph: String {
    case search, gear, bell, tick, clock, history, book, idea, task, note, link, down, up, inbox, close, pen, left
    case plus, voice, mic, spark, image, clip, camera, file, cancel, archive, bookmark, trash, share

    fileprivate var strokes: [String] {
        switch self {
        case .search: ["M4.5 10.5a6 6 0 1 0 12 0a6 6 0 1 0 -12 0z", "M15 15l5 5"]
        // 八齿齿轮：安卓这里用 Material 的设置图标；原来的辐条画法看着像太阳。
        case .gear: ["M9 12a3 3 0 1 0 6 0a3 3 0 1 0 -6 0z",
                     "M18.76 10.19L21.1 10.64V13.36L18.76 13.81L18.06 15.5L19.4 17.47L17.47 19.4L15.5 18.06L13.81 18.76L13.36 21.1H10.64L10.19 18.76L8.5 18.06L6.53 19.4L4.6 17.47L5.94 15.5L5.24 13.81L2.9 13.36V10.64L5.24 10.19L5.94 8.5L4.6 6.53L6.53 4.6L8.5 5.94L10.19 5.24L10.64 2.9H13.36L13.81 5.24L15.5 5.94L17.47 4.6L19.4 6.53L18.06 8.5Z"]
        case .bell: ["M6 17V11C6 7.5 8.5 5 12 5C15.5 5 18 7.5 18 11V17L20 18.5H4L6 17Z", "M10 21H14"]
        case .tick: ["M5.5 12.5l4.3 4.3L18.8 7.6"]
        case .clock: ["M3.5 12a8.5 8.5 0 1 0 17 0a8.5 8.5 0 1 0 -17 0z", "M12 7.5V12l3 1.5"]
        case .history: ["M4.5 12C4.5 7.9 7.9 4.5 12 4.5C16.1 4.5 19.5 7.9 19.5 12C19.5 16.1 16.1 19.5 12 19.5C9.5 19.5 7.3 18.3 6 16.4",
                        "M4.5 12L3 10.5M4.5 12L6.2 10.6M12 8.5V12L14.5 13.8"]
        case .book: ["M12 6.5C9.8 4.9 6.6 4.4 3.5 5.2V18.2C6.6 17.4 9.8 17.9 12 19.5Z",
                     "M12 6.5C14.2 4.9 17.4 4.4 20.5 5.2V18.2C17.4 17.4 14.2 17.9 12 19.5"]
        case .idea: ["M9 16C8.8 13.8 6 12.8 6 9.2C6 5.9 8.7 3.4 12 3.4C15.3 3.4 18 5.9 18 9.2C18 12.8 15.2 13.8 15 16Z", "M10 20.6H14"]
        case .task: ["M3.4 12a8.6 8.6 0 1 0 17.2 0a8.6 8.6 0 1 0 -17.2 0Z"]
        case .note: ["M15.2 4.3L19.2 8.3L9 18.5L4.2 19.5L5.2 14.3Z", "M13.5 20H20"]
        case .link: ["M9 15L15 9M13 6L15 4A4 4 0 0 1 21 10L18 13M6 11L3 14A4 4 0 0 0 9 20L11 18"]
        case .down: ["M6 9L12 15L18 9"]
        case .up: ["M12 20V4", "M5 11L12 4L19 11"]
        case .inbox: ["M2 13L6 4H18L22 13V20H2Z", "M2 13H8L10 16H14L16 13H22"]
        case .close: ["M6.5 6.5l11 11M17.5 6.5l-11 11"]
        case .pen: ["M5 19l1-4L16 5l3 3L9 18zM13.5 7.5l3 3"]
        case .left: ["M14.5 6l-6 6 6 6"]
        case .plus: ["M12 5v14M5 12h14"]
        // 五根声波，同安卓声波键。
        case .voice: ["M2.4 10v4M7.2 7v10M12 2.6v18.8M16.8 7v10M21.6 10v4"]
        case .mic: ["M12 14.5a3.2 3.2 0 0 0 3.2 -3.2V5.7a3.2 3.2 0 0 0 -6.4 0v5.6A3.2 3.2 0 0 0 12 14.5z",
                    "M6.2 11.2a5.8 5.8 0 0 0 11.6 0M12 17v3.6"]
        case .spark: ["M12 3L14.2 9.8L21 12L14.2 14.2L12 21L9.8 14.2L3 12L9.8 9.8Z"]
        case .image: ["M5 4H19Q21 4 21 6V18Q21 20 19 20H5Q3 20 3 18V6Q3 4 5 4Z",
                      "M7.3 9.5a1.2 1.2 0 1 0 2.4 0a1.2 1.2 0 1 0 -2.4 0z", "M21 15L16 10L5 20"]
        case .clip: ["M21.44 11.05L12.25 20.24A6 6 0 0 1 3.76 11.75L12.95 2.56A4 4 0 0 1 18.61 8.22L9.41 17.41A2 2 0 0 1 6.59 14.59L15.07 6.1"]
        case .camera: ["M4 7.5H7.5L9 5H15L16.5 7.5H20Q21 7.5 21 8.5V18Q21 19 20 19H4Q3 19 3 18V8.5Q3 7.5 4 7.5Z",
                       "M8.5 13a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0 -7 0z"]
        case .file: ["M6 3H14L19 8V21H6Z", "M14 3V8H19"]
        case .cancel: ["M12 4a8 8 0 1 0 0 16a8 8 0 1 0 0 -16z", "M6.4 6.4L17.6 17.6"]
        case .archive: ["M3 4H21V9H3Z", "M5 9V20H19V9", "M10 13H14"]
        case .bookmark: ["M5 21V5Q5 3 7 3H17Q19 3 19 5V21L12 16.5Z"]
        case .share: ["M12 15V4", "M8 7.5L12 3.5L16 7.5", "M7 11H5V20H19V11H17"]
        case .trash: ["M4 7H20", "M9 7V4.5C9 4.2 9.2 4 9.5 4H14.5C14.8 4 15 4.2 15 4.5V7",
                      "M6.5 7L7.4 19.5C7.4 19.8 7.7 20 8 20H16C16.3 20 16.6 19.8 16.6 19.5L17.5 7", "M10 11V16M14 11V16"]
        }
    }

    /// 淡淡铺一层同色的部分。
    fileprivate var fills: [String] {
        switch self {
        case .book: ["M12 6.5C9.8 4.9 6.6 4.4 3.5 5.2V18.2C6.6 17.4 9.8 17.9 12 19.5Z"]
        case .spark: ["M12 3L14.2 9.8L21 12L14.2 14.2L12 21L9.8 14.2L3 12L9.8 9.8Z"]
        case .idea: ["M9 16C8.8 13.8 6 12.8 6 9.2C6 5.9 8.7 3.4 12 3.4C15.3 3.4 18 5.9 18 9.2C18 12.8 15.2 13.8 15 16Z"]
        case .note: ["M15.2 4.3L19.2 8.3L9 18.5L4.2 19.5L5.2 14.3Z"]
        default: []
        }
    }
}

struct TideIcon: View {
    let glyph: TideGlyph
    var size: CGFloat = 22
    var weight: CGFloat = 1.9

    init(_ glyph: TideGlyph, size: CGFloat = 22, weight: CGFloat = 1.9) {
        self.glyph = glyph
        self.size = size
        self.weight = weight
    }

    var body: some View {
        Canvas { context, canvas in
            context.scaleBy(x: canvas.width / 24, y: canvas.height / 24)
            for data in glyph.fills {
                context.fill(SVGPath.path(data), with: .style(.foreground.opacity(0.22)))
            }
            let style = StrokeStyle(lineWidth: weight, lineCap: .round, lineJoin: .round)
            for data in glyph.strokes {
                context.stroke(SVGPath.path(data), with: .foreground, style: style)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// 浮标记号，形状同启动图标；圆环和水波跟着天色换色。1024 网格取中间 660。
struct FubiaoMark: View {
    let line: Color
    let body_: Color

    init(line: Color, body: Color) {
        self.line = line
        body_ = body
    }

    private static let clip = SVGPath.path("M0 0H1024V589L800 589Q704 561 608 589T416 589T224 589L0 589Z")
    private static let hull = SVGPath.path("M332 650L378 430C386 392 416 368 456 368L568 368C608 368 638 392 646 430L692 650Z")
    private static let wave1 = SVGPath.path("M224 640Q320 612 416 640T608 640T800 640")
    private static let wave2 = SVGPath.path("M322 746Q417 724 512 746T702 746")

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 660
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -182, y: -165)
            var above = context
            above.clip(to: Self.clip)
            above.translateBy(x: 512, y: 608)
            above.rotate(by: .degrees(8))
            above.translateBy(x: -512, y: -608)
            above.stroke(Path(ellipseIn: CGRect(x: 466, y: 236, width: 92, height: 92)), with: .color(line), lineWidth: 32)
            above.fill(Path(roundedRect: CGRect(x: 478, y: 328, width: 68, height: 48), cornerRadius: 14), with: .color(line))
            above.clip(to: Self.hull)
            above.fill(Path(CGRect(x: 320, y: 364, width: 384, height: 296)), with: .color(body_))
            above.fill(Path(CGRect(x: 320, y: 476, width: 384, height: 71)), with: .color(.white))
            context.stroke(Self.wave1, with: .color(line), style: StrokeStyle(lineWidth: 62, lineCap: .round))
            context.stroke(Self.wave2, with: .color(line), style: StrokeStyle(lineWidth: 48, lineCap: .round))
        }
        .accessibilityHidden(true)
    }
}
