import Foundation

/// 选时页某个钟点的天色和日月，照安卓 `timeSkyLook`。颜色是 0xRRGGBB。
struct TimeSky: Equatable, Sendable {
    var colors: [UInt32]
    var offsets: [Double]
    var night: Double
    var isMoon: Bool
    var sunTop: UInt32
    var sunBottom: UInt32
    var orbAlpha: Double

    /// 天顶偏暗时海面上的字用浅色。
    var isDark: Bool {
        let c = colors.first ?? 0
        let r = Double(c >> 16 & 0xFF), g = Double(c >> 8 & 0xFF), b = Double(c & 0xFF)
        return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255 < 0.5
    }

    private typealias Stops = (colors: [UInt32], offsets: [Double])
    private static let day: Stops = ([0xD9F1F5, 0xEAF4EE, 0xFFF1D4, 0xFFE4BD], [0, 0.45, 0.78, 1])
    private static let golden: Stops = ([0xEBD3DC, 0xF6C8B8, 0xF8AF8C, 0xF39671], [0, 0.45, 0.78, 1])
    private static let earlyDusk: Stops = ([0x4E3B68, 0x9C5979, 0xE3857E, 0xF7AE82], [0, 0.45, 0.78, 1])
    private static let deepDusk: Stops = ([0x2C2B54, 0x624670, 0xB86B7D, 0xEA9677], [0, 0.45, 0.78, 1])
    private static let dark: Stops = ([0x0A233A, 0x1B4261, 0x525B7C, 0xD3816E], [0, 0.57, 0.83, 1])

    static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        let t = min(max(t, 0), 1)
        return [16, 8, 0].reduce(0) { result, shift in
            let x = Double(a >> shift & 0xFF), y = Double(b >> shift & 0xFF)
            return result | UInt32((x + (y - x) * t).rounded()) << shift
        }
    }

    static func at(hour: Double) -> TimeSky {
        let h = (hour.truncatingRemainder(dividingBy: 24) + 24).truncatingRemainder(dividingBy: 24)
        let dayTop: UInt32 = 0xFF9366, dayBottom: UInt32 = 0xFFCC81, paleTop: UInt32 = 0xFFBA86, paleBottom: UInt32 = 0xFFE2B8

        func look(_ a: Stops, _ b: Stops, _ t: Double, night: Double, moon: Bool, pale: Double, alpha: Double = 1) -> TimeSky {
            let t = min(max(t, 0), 1)
            return TimeSky(colors: zip(a.colors, b.colors).map { mix($0, $1, t) },
                           offsets: zip(a.offsets, b.offsets).map { $0 + ($1 - $0) * t },
                           night: night, isMoon: moon,
                           sunTop: mix(dayTop, paleTop, pale), sunBottom: mix(dayBottom, paleBottom, pale), orbAlpha: alpha)
        }

        if h < 4.75 || h >= 19.75 { return look(dark, dark, 0, night: 1, moon: true, pale: 1) }
        if h < 5.5 {
            let t = (h - 4.75) / 0.75
            return look(dark, deepDusk, t, night: 1 - 0.35 * t, moon: true, pale: 1)
        }
        if h < 6.5 {
            let t = h - 5.5
            return look(golden, day, t, night: 0, moon: false, pale: 1 - t)
        }
        if h < 17 { return look(day, day, 0, night: 0, moon: false, pale: 0) }
        if h < 18.25 {
            let t = (h - 17) / 1.25
            return look(day, golden, t, night: 0, moon: false, pale: t * 0.7)
        }
        if h < 19 {
            let t = (h - 18.25) / 0.75
            return look(earlyDusk, deepDusk, t, night: 0.25 + 0.4 * t, moon: false, pale: 0.7 + 0.3 * t,
                        alpha: 0.96 - 0.14 * t)
        }
        let t = (h - 19) / 0.75
        return look(deepDusk, dark, t, night: 0.65 + 0.35 * t, moon: true, pale: 1)
    }
}

/// 拖着日沿天空走的弧线，412×390 坐标。左端是 0 点，右端是 23:45。
enum TimeArc {
    static let center = (x: 160.0, y: 224.0)
    static let radius = (x: 112.0, y: 100.0)
    static let lastMinute = 23 * 60 + 45
    static let sunRadius = 41.0

    /// 弧顶比两端高多少。屏幕越宽画放得越大、越往上顶，弧顶会压住左上角的标题：压低到日头上沿停在
    /// `clearTop`（pt）以下。`originY`、`scale` 是画在画布里的位置和比例。放得下时是原来的高度。
    static func rise(originY: Double, scale: Double, clearTop: Double) -> Double {
        min(radius.y, center.y - sunRadius - (clearTop - originY) / scale)
    }

    static func position(minute: Int, rise: Double = radius.y) -> (x: Double, y: Double) {
        let fraction = min(max(Double(minute) / Double(lastMinute), 0), 1)
        let angle = Double.pi * (1 - fraction)
        return (center.x + radius.x * cos(angle), center.y - rise * sin(angle))
    }

    /// 触点换回当天第几分钟，按一刻钟对齐。
    static func minute(x: Double, y: Double, rise: Double = radius.y) -> Int {
        let dx = (x - center.x) / radius.x
        let dy = (center.y - y) / rise
        let fraction: Double
        // 拖出两端且接近地平线时直接吸到头。
        if dy <= 0.2 && abs(dx) >= 1 {
            fraction = dx > 0 ? 1 : 0
        } else {
            var angle = atan2(dy, dx)
            if angle < 0 { angle = dx < 0 ? .pi : 0 }
            fraction = min(max(1 - angle / .pi, 0), 1)
        }
        return min(Int((fraction * Double(lastMinute) / 15).rounded()) * 15, lastMinute)
    }
}
