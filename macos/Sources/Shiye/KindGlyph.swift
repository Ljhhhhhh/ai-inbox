import SwiftUI

// MARK: - 类型图形

/// 24 网格，圆头描边加浅填充。与安卓 `res/drawable/shiye_*.xml` 是同一套路径。
/// 待办用空心圆表示未完成，实心圆加白勾只表示已完成。
enum Glyph: CaseIterable {
    case read, idea, task, done, note, voice

    var lineWidth: CGFloat {
        switch self {
        case .voice: 2.1
        case .task: 2
        case .done: 2.2
        default: 1.9
        }
    }

    /// 填充区域；声波和未完成待办只有描边。
    var fill: Path? {
        var path = Path()
        switch self {
        case .read:
            // 只填左页
            path.move(12, 6.5)
            path.curve(9.8, 4.9, 6.6, 4.4, 3.5, 5.2)
            path.line(3.5, 18.2)
            path.curve(6.6, 17.4, 9.8, 17.9, 12, 19.5)
            path.closeSubpath()
        case .idea: path = Self.bulb
        case .done: path.addEllipse(in: CGRect(x: 2.4, y: 2.4, width: 19.2, height: 19.2))
        case .note: path = Self.pen
        case .task, .voice: return nil
        }
        return path
    }

    var stroke: Path {
        var path = Path()
        switch self {
        case .read:
            path = fill ?? Path()
            path.move(12, 6.5)
            path.curve(14.2, 4.9, 17.4, 4.4, 20.5, 5.2)
            path.line(20.5, 18.2)
            path.curve(17.4, 17.4, 14.2, 17.9, 12, 19.5)
        case .idea:
            path = Self.bulb
            path.move(10, 20.6)
            path.line(14, 20.6)
        case .task:
            path.addEllipse(in: CGRect(x: 3.4, y: 3.4, width: 17.2, height: 17.2))
        case .done:
            path.move(7.8, 12.3)
            path.line(10.8, 15.2)
            path.line(16.3, 9.4)
        case .note:
            path = Self.pen
            path.move(13.5, 20)
            path.line(20, 20)
        case .voice:
            for (x, top) in [(4, 10.2), (8, 7.2), (12, 4), (16, 8.2), (20, 10.2)] as [(CGFloat, CGFloat)] {
                path.move(x, top)
                path.line(x, 24 - top)
            }
        }
        return path
    }

    private static var bulb: Path {
        var path = Path()
        path.move(9, 16)
        path.curve(8.8, 13.8, 6, 12.8, 6, 9.2)
        path.curve(6, 5.9, 8.7, 3.4, 12, 3.4)
        path.curve(15.3, 3.4, 18, 5.9, 18, 9.2)
        path.curve(18, 12.8, 15.2, 13.8, 15, 16)
        path.closeSubpath()
        return path
    }

    private static var pen: Path {
        var path = Path()
        path.move(15.2, 4.3)
        path.line(19.2, 8.3)
        path.line(9, 18.5)
        path.line(4.2, 19.5)
        path.line(5.2, 14.3)
        path.closeSubpath()
        return path
    }
}

private extension Path {
    mutating func move(_ x: CGFloat, _ y: CGFloat) { move(to: CGPoint(x: x, y: y)) }
    mutating func line(_ x: CGFloat, _ y: CGFloat) { addLine(to: CGPoint(x: x, y: y)) }
    mutating func curve(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ x: CGFloat, _ y: CGFloat) {
        addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: a, y: b), control2: CGPoint(x: c, y: d))
    }
}

struct KindGlyph: View {
    let glyph: Glyph
    let color: Color
    var size: CGFloat = 20

    var body: some View {
        Canvas { context, canvas in
            context.scaleBy(x: canvas.width / 24, y: canvas.height / 24)
            let done = glyph == .done
            if let fill = glyph.fill { context.fill(fill, with: .color(color.opacity(done ? 1 : 0.22))) }
            context.stroke(glyph.stroke, with: .color(done ? Palette.paper : color),
                           style: StrokeStyle(lineWidth: glyph.lineWidth, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size, height: size)
    }
}

extension Kind {
    var glyph: Glyph {
        switch self {
        case .article: .read
        case .idea: .idea
        case .task: .task
        case .note: .note
        }
    }
}

extension Entry {
    /// 已完成的待办换成带勾的实心圆。
    var glyph: Glyph { kind == .task && reminder?.status == .completed ? .done : kind.glyph }
}
