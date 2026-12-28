import SwiftUI
import UIKit

/// 跟随系统、日间、夜间。记在本机偏好里，改完对整个应用立即生效。
enum Appearance: String, CaseIterable {
    case system, day, night

    static let key = "fubiao.appearance"

    var label: String {
        switch self {
        case .system: "跟随系统"
        case .day: "日间"
        case .night: "夜间"
        }
    }

    var style: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .day: .light
        case .night: .dark
        }
    }

    /// 改窗口样式而不是 `preferredColorScheme`：浮层、全屏页、系统弹窗和键盘一起换，改回跟随系统也立刻生效。
    @MainActor func apply() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.overrideUserInterfaceStyle = style }
        }
    }
}
