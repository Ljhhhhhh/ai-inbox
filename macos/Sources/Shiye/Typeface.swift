import AppKit
import CoreText
import SwiftUI

extension Font {
    /// 界面字体的唯一入口。中等和半粗的数字、冒号用 Inter，其余是系统字体。
    /// 常规字重整段用系统字体：Inter 只带了中等和半粗，用在正文里数字会明显偏粗。
    /// 字重只能从这里传；套 `.weight()` / `.bold()` 会让级联失效。
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        Font(Typeface.font(size, weight))
    }

    /// 用户书写的地方用纯系统字体，避免级联字体影响输入法。
    static func writing(_ size: CGFloat) -> Font { .system(size: size) }
}

enum Typeface {
    /// 两个文件的 PostScript 名相同，按名注册会冲突，所以直接从文件取描述符。
    private static let medium = descriptor("tide_num_medium", in: directory)
    private static let semibold = descriptor("tide_num_semibold", in: directory)

    /// 打包后的应用读自身资源；`swift run` 和 `swift test` 读源码树。
    static var directory: URL? {
        if let bundled = Bundle.main.url(forResource: "Fonts", withExtension: nil) { return bundled }
        #if DEBUG
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Fonts", isDirectory: true)
        #else
        return nil
        #endif
    }

    static func descriptor(_ name: String, in directory: URL?) -> CTFontDescriptor? {
        guard let url = directory?.appendingPathComponent(name + ".ttf"),
              let found = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] else { return nil }
        return found.first
    }

    private static let cache = NSCache<NSString, CTFont>()

    /// 列表每一行都会取字体，按字号和字重缓存。`NSCache` 可从任意线程读写。
    static func font(_ size: CGFloat, _ weight: Font.Weight) -> CTFont {
        let system = systemWeight(weight)
        let key = "\(size) \(system.rawValue)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let digits: CTFontDescriptor? = system == .semibold ? semibold : system == .medium ? medium : nil
        let made = font(size, weight, digits: digits)
        cache.setObject(made, forKey: key)
        return made
    }

    private static func systemWeight(_ weight: Font.Weight) -> NSFont.Weight {
        switch weight {
        case .medium: .medium
        case .semibold, .bold, .heavy, .black: .semibold
        default: .regular
        }
    }

    /// `digits == nil`（常规字重，或字体文件缺失）时就是系统字体。
    static func font(_ size: CGFloat, _ weight: Font.Weight, digits: CTFontDescriptor?) -> CTFont {
        let base = NSFont.systemFont(ofSize: size, weight: systemWeight(weight))
        guard let digits else { return base }
        // 中文用系统给中文挑的那一款，度量和纯系统字体一致；也不会按别的语言挑成日文字形。
        let chinese = CTFontCreateForStringWithLanguage(base as CTFont, "中" as CFString,
                                                        CFRange(location: 0, length: 1), "zh-Hans" as CFString)
        let cascade = [base.fontDescriptor as CTFontDescriptor, CTFontCopyFontDescriptor(chinese)]
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(
            digits, [kCTFontCascadeListAttribute: cascade] as CFDictionary)
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }
}
