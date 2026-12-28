import SwiftUI
import UIKit

// 颜色和字体照 docs/android-fubiao.md 与安卓 Tones.kt。颜色是随系统深浅自动切换的动态色，
// 表格单元格里的 SwiftUI 不必再传环境值。

extension Color {
    init(tideRGB rgb: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255, opacity: alpha)
    }
}

extension UIColor {
    convenience init(tideRGB rgb: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: alpha)
    }
}

enum Tide {
    private static func uiPair(_ day: UInt32, _ night: UInt32, _ dayAlpha: CGFloat = 1, _ nightAlpha: CGFloat = 1) -> UIColor {
        UIColor { trait in
            trait.userInterfaceStyle == .dark ? UIColor(tideRGB: night, alpha: nightAlpha) : UIColor(tideRGB: day, alpha: dayAlpha)
        }
    }

    private static func pair(_ day: UInt32, _ night: UInt32) -> Color { Color(uiColor: uiPair(day, night)) }

    static let paperUI = uiPair(0xFFFEFB, 0x0F252C)
    static let paper = Color(uiColor: paperUI)
    static let raised = pair(0xFFFFFF, 0x17313A)
    static let ink = pair(0x132F37, 0xF2F4EA)
    static let body = pair(0x2B454C, 0xD5DFDA)
    static let sub = pair(0x536A70, 0xA6C4C2)
    static let hint = pair(0x5A6F73, 0x9FBAB8)
    static let teal = pair(0x006D6B, 0x9EE0CD)
    static let fill = pair(0x14575A, 0x227168)
    static let fillPressed = pair(0x0E4346, 0x1B5C55)
    static let onFill = Color.white
    static let mint = pair(0xE4F3EF, 0x1C3E41)
    static let field = pair(0xEDF3F1, 0x1E3841)
    static let warn = pair(0xFFF0E2, 0x3A2E28)
    static let err = pair(0xF9E6DE, 0x43291F)
    static let line = pair(0xE6ECE9, 0x274049)
    static let lineUI = uiPair(0xE6ECE9, 0x274049)
    static let stroke = pair(0xDFE9E5, 0x2A4C53)
    static let grab = pair(0xD6E2DF, 0x3B5A60)
    static let rust = pair(0xA8431F, 0xFFB08F)
    static let toast = pair(0x153D41, 0x2A4C53)
    static let toastAct = Color(tideRGB: 0xADF2DA)
    static let toastErr = Color(tideRGB: 0x924128)
    static let scrim = Color(uiColor: uiPair(0x0E2632, 0x06141A, 0.24, 0.5))

    // 图标底板：一类一色。
    static let readBG = pair(0xE1EFF6, 0x1B3D4E), readInk = pair(0x2A6A8C, 0x8CC4E3)
    static let ideaBG = pair(0xEBE9FA, 0x332F4E), ideaInk = pair(0x6A58A6, 0xC2B5EE)
    static let taskBG = pair(0xDBF2E9, 0x1C4542), taskInk = pair(0x006D6B, 0x9EE0CD)
    static let noteBG = pair(0xFAEEDB, 0x42341F), noteInk = pair(0x8F5A1E, 0xEDC189)
    static let dueBG = pair(0xFBE5DA, 0x4A2E24), dueInk = pair(0xA8431F, 0xFFB08F)

    // 直接写在海景天空上的字。
    static let onSky = pair(0x132F37, 0xF2F4EA)
    static let onSkyLink = pair(0x2F5053, 0xDCE8E2)
    static let onSkyTeal = pair(0x006D6B, 0xDCE8E2)
    static let onSkyDue = pair(0xA8431F, 0xFFC2A6)

    static let paperRadius: CGFloat = 26
    static let pageMargin: CGFloat = 20
}
