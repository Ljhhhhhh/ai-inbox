// 复制自 macos/Sources/Shiye/SVGPath.swift，与 Mac 版同一份解析规则。
import SwiftUI

/// 把设计稿和安卓端共用的 SVG 路径字符串转成 SwiftUI `Path`。
/// 支持 M L H V C S Q T A Z 及其相对写法；遇到无法识别的内容就停在已解析的部分。
enum SVGPath {
    static func path(_ data: String) -> Path {
        var scanner = Scanner(data)
        var path = Path()
        var command: UInt8 = 0
        var current = CGPoint.zero, start = CGPoint.zero
        var lastCubic: CGPoint?, lastQuad: CGPoint?

        while true {
            if let next = scanner.command() {
                command = next
            } else if command == 0 || scanner.finished || command | 0x20 == UInt8(ascii: "z") {
                return path
            }
            let relative = command >= UInt8(ascii: "a")
            let origin = relative ? current : .zero
            func point() -> CGPoint? {
                guard let x = scanner.number(), let y = scanner.number() else { return nil }
                return CGPoint(x: origin.x + x, y: origin.y + y)
            }
            var cubic: CGPoint?, quad: CGPoint?

            switch command | 0x20 {
            case UInt8(ascii: "m"):
                guard let p = point() else { return path }
                path.move(to: p)
                current = p
                start = p
                // 后面紧跟的坐标按直线处理。
                command = relative ? UInt8(ascii: "l") : UInt8(ascii: "L")
            case UInt8(ascii: "l"):
                guard let p = point() else { return path }
                path.addLine(to: p)
                current = p
            case UInt8(ascii: "h"):
                guard let x = scanner.number() else { return path }
                current.x = origin.x + x
                path.addLine(to: current)
            case UInt8(ascii: "v"):
                guard let y = scanner.number() else { return path }
                current.y = origin.y + y
                path.addLine(to: current)
            case UInt8(ascii: "c"):
                guard let a = point(), let b = point(), let p = point() else { return path }
                path.addCurve(to: p, control1: a, control2: b)
                cubic = b
                current = p
            case UInt8(ascii: "s"):
                guard let b = point(), let p = point() else { return path }
                path.addCurve(to: p, control1: mirror(lastCubic, around: current), control2: b)
                cubic = b
                current = p
            case UInt8(ascii: "q"):
                guard let a = point(), let p = point() else { return path }
                path.addQuadCurve(to: p, control: a)
                quad = a
                current = p
            case UInt8(ascii: "t"):
                guard let p = point() else { return path }
                let a = mirror(lastQuad, around: current)
                path.addQuadCurve(to: p, control: a)
                quad = a
                current = p
            case UInt8(ascii: "a"):
                guard let rx = scanner.number(), let ry = scanner.number(), let turn = scanner.number(),
                      let large = scanner.flag(), let sweep = scanner.flag(), let p = point() else { return path }
                arc(&path, from: current, to: p, rx: rx, ry: ry, degrees: turn, large: large, sweep: sweep)
                current = p
            case UInt8(ascii: "z"):
                path.closeSubpath()
                current = start
            default:
                return path
            }
            lastCubic = cubic
            lastQuad = quad
        }
    }

    private static func mirror(_ control: CGPoint?, around p: CGPoint) -> CGPoint {
        guard let control else { return p }
        return CGPoint(x: 2 * p.x - control.x, y: 2 * p.y - control.y)
    }

    /// SVG 规范附录 F.6：端点写法换成圆心写法，再交给单位圆画。
    private static func arc(_ path: inout Path, from a: CGPoint, to b: CGPoint, rx: CGFloat, ry: CGFloat,
                            degrees: CGFloat, large: Bool, sweep: Bool) {
        guard a != b else { return }
        var rx = abs(rx), ry = abs(ry)
        guard rx > 0, ry > 0 else { path.addLine(to: b); return }
        let phi = degrees * .pi / 180, c = cos(phi), s = sin(phi)
        let dx = (a.x - b.x) / 2, dy = (a.y - b.y) / 2
        let x = c * dx + s * dy, y = -s * dx + c * dy
        let grow = x * x / (rx * rx) + y * y / (ry * ry)
        if grow > 1 { rx *= sqrt(grow); ry *= sqrt(grow) }
        let below = rx * rx * y * y + ry * ry * x * x
        let k = (large == sweep ? -1 : 1) * sqrt(max(0, (rx * rx * ry * ry - below) / below))
        let cx = k * rx * y / ry, cy = -k * ry * x / rx
        let from = atan2((y - cy) / ry, (x - cx) / rx)
        var sweepAngle = atan2((-y - cy) / ry, (-x - cx) / rx) - from
        if sweep, sweepAngle < 0 { sweepAngle += 2 * .pi }
        if !sweep, sweepAngle > 0 { sweepAngle -= 2 * .pi }
        let place = CGAffineTransform(translationX: c * cx - s * cy + (a.x + b.x) / 2,
                                      y: s * cx + c * cy + (a.y + b.y) / 2)
            .rotated(by: phi).scaledBy(x: rx, y: ry)
        path.addRelativeArc(center: .zero, radius: 1, startAngle: .radians(from), delta: .radians(sweepAngle),
                            transform: place)
    }

    private struct Scanner {
        private let bytes: [UInt8]
        private var index = 0

        init(_ text: String) { bytes = Array(text.utf8) }

        var finished: Bool { mutating get { skip(); return index >= bytes.count } }

        private mutating func skip() {
            while index < bytes.count, bytes[index] <= 32 || bytes[index] == UInt8(ascii: ",") { index += 1 }
        }

        mutating func command() -> UInt8? {
            skip()
            guard index < bytes.count else { return nil }
            let byte = bytes[index], lower = byte | 0x20
            guard lower >= UInt8(ascii: "a"), lower <= UInt8(ascii: "z") else { return nil }
            index += 1
            return byte
        }

        /// 圆弧的两个标志位可以和后面的数字连写，例如 `a7 7 0 0112 0`。
        mutating func flag() -> Bool? {
            skip()
            guard index < bytes.count, bytes[index] == 48 || bytes[index] == 49 else { return nil }
            defer { index += 1 }
            return bytes[index] == 49
        }

        mutating func number() -> CGFloat? {
            skip()
            let from = index
            if index < bytes.count, bytes[index] == 43 || bytes[index] == 45 { index += 1 }
            var dot = false
            while index < bytes.count {
                if bytes[index] == 46, !dot { dot = true } else if !(48...57).contains(bytes[index]) { break }
                index += 1
            }
            if index < bytes.count, bytes[index] | 0x20 == UInt8(ascii: "e") {
                index += 1
                if index < bytes.count, bytes[index] == 43 || bytes[index] == 45 { index += 1 }
                while index < bytes.count, (48...57).contains(bytes[index]) { index += 1 }
            }
            guard let value = Double(String(decoding: bytes[from..<index], as: UTF8.self)) else {
                index = from
                return nil
            }
            return CGFloat(value)
        }
    }
}
