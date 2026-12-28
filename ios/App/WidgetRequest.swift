import Foundation

// 自定义 URL 也可来自其他应用。只接受三条固定路径，不从 URL 取正文、记录编号或授权。
enum WidgetAction: String, CaseIterable {
    case home, write, record

    func url(appID: String) -> URL {
        URL(string: "\(appID)://widget/\(rawValue)")!
    }
}

struct WidgetRequest: Equatable {
    let id = UUID()
    let action: WidgetAction
    /// 只有组件按钮为真：打开就开麦。从地址来的一律停在准备界面。
    var startsNow = false

    init(action: WidgetAction, startsNow: Bool) {
        self.action = action
        self.startsNow = startsNow
    }

    init?(url: URL, appID: String) {
        guard let match = WidgetAction.allCases.first(where: { url.absoluteString == $0.url(appID: appID).absoluteString })
        else { return nil }
        action = match
    }
}
