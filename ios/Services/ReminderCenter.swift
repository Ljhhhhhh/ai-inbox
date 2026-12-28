import Foundation

enum ReminderAccess { case undetermined, allowed, denied }

/// 通知分类和动作的固定名字。
enum ReminderNotice {
    static let category = "fubiao.reminder"
    static let snoozedCategory = "fubiao.snoozed"
    static let done = "fubiao.done"
    static let snooze = "fubiao.snooze"
    static let pickTime = "fubiao.pickTime"
    static let undo = "fubiao.undo"
}

struct ReminderInventory {
    var pending: Set<String>
    var delivered: Set<String>
}

protocol ReminderCenter: Sendable {
    func access(request: Bool) async throws -> ReminderAccess
    func inventory() async -> ReminderInventory
    func remove(pending: Set<String>, delivered: Set<String>) async
    func schedule(id: String, at date: Date) async throws
}

#if os(iOS)
import UserNotifications

struct AppleReminderCenter: ReminderCenter {
    private var center: UNUserNotificationCenter { .current() }

    func access(request: Bool) async throws -> ReminderAccess {
        var settings = await center.notificationSettings()
        if request && settings.authorizationStatus == .notDetermined {
            _ = try await center.requestAuthorization(options: [.alert, .sound])
            settings = await center.notificationSettings()
        }
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return .allowed
        case .notDetermined: return .undetermined
        default: return .denied
        }
    }

    func inventory() async -> ReminderInventory {
        let pending = await center.pendingNotificationRequests()
        let delivered = await center.deliveredNotifications()
        return .init(pending: Set(pending.map(\.identifier)), delivered: Set(delivered.map(\.request.identifier)))
    }

    func remove(pending: Set<String>, delivered: Set<String>) async {
        center.removePendingNotificationRequests(withIdentifiers: Array(pending))
        center.removeDeliveredNotifications(withIdentifiers: Array(delivered))
    }

    func schedule(id: String, at date: Date) async throws {
        guard date > Date() else { throw StoreError.pastTime }
        let content = UNMutableNotificationContent()
        content.title = "浮标"
        content.body = "你安排的待办到时间了。"
        content.sound = .default
        content.categoryIdentifier = ReminderNotice.category
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let rounded = Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.rounded(.up))
        let components = calendar.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: rounded)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        guard let next = trigger.nextTriggerDate(), next == rounded else { throw StoreError.pastTime }
        try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}
#endif
