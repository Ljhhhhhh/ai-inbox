import CoreText
import SwiftUI

/// 系统黑体，按设计字号随动态字体缩放。
struct TideFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight

    init(size: CGFloat, weight: Font.Weight, relativeTo style: Font.TextStyle) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
        self.weight = weight
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight))
    }
}

extension View {
    func tideFont(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> some View {
        modifier(TideFont(size: size, weight: weight, relativeTo: style))
    }
}

/// 时间和时长用的 Inter 数字（只裁了数字和 `: . , - – / + % ×`）。
/// 两个字重的 PostScript 名字相同，不能按名字注册，直接从文件取字形。
enum NumFace {
    static let medium = load("tide_num_medium")
    static let semibold = load("tide_num_semibold")

    private static func load(_ name: String) -> CGFont? {
        let url = Bundle.main.url(forResource: name, withExtension: "ttf")
            ?? Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts")
        guard let url, let provider = CGDataProvider(url: url as CFURL) else { return nil }
        return CGFont(provider)
    }

    static func font(size: CGFloat, semibold bold: Bool = false) -> Font {
        guard let face = bold ? semibold : medium else {
            return .system(size: size, weight: bold ? .semibold : .medium).monospacedDigit()
        }
        return Font(CTFontCreateWithGraphicsFont(face, size, nil, nil))
    }
}

struct Num: View {
    let text: String
    @ScaledMetric private var size: CGFloat
    private let semibold: Bool

    init(_ text: String, size: CGFloat, semibold: Bool = false) {
        self.text = text
        _size = ScaledMetric(wrappedValue: size, relativeTo: .body)
        self.semibold = semibold
    }

    var body: some View {
        // 时间不许折行：窄屏放大字号时整个缩小。
        Text(verbatim: text).font(NumFace.font(size: size, semibold: semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
    }
}
