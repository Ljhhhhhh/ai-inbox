import Foundation

/// 通知点进来以后要界面做的事。发出前已核对过计划版本，界面仍要处理记录已经不在的情况。
struct NotificationRequest: Equatable {
    enum Action: Equatable {
        case open
        case pickTime
        /// 「一小时后」已经写入本机，界面在期限内给出撤销。
        case snoozed(undoID: UUID, until: Date)
    }

    let id = UUID()
    let itemID: UUID
    let action: Action
}
