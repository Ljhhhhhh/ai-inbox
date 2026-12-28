#if os(iOS)
import UIKit
import UserNotifications

extension ReminderJournal {
    static func app(_ appID: String) -> Self {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return Self(directory: support.appendingPathComponent("Fubiao-actions/" + appID, isDirectory: true))
    }
}

extension ReminderActions {
    static let shared: ReminderActions = {
        let appID = Bundle.main.bundleIdentifier ?? ""
        return ReminderActions(appID: appID, journal: .app(appID), notices: AppleResultNotifier()) {
            try await LibraryHost.shared.library().store
        }
    }()
}

struct AppleResultNotifier: ResultNotifying {
    func post(_ notice: ResultNotice) async {
        let content = UNMutableNotificationContent()
        content.title = "浮标"
        content.body = notice.body
        content.interruptionLevel = .passive
        content.userInfo = notice.userInfo
        if notice.undo != nil { content.categoryIdentifier = ReminderNotice.snoozedCategory }
        do {
            try await UNUserNotificationCenter.current()
                .add(UNNotificationRequest(identifier: notice.identifier, content: content, trigger: nil))
        } catch { logReminderFailure("result", error) }
    }
}

/// 代理要在启动最早处设好，从通知冷启动时才收得到回应。
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(Self.categories)
        return true
    }

    static var categories: Set<UNNotificationCategory> {
        func action(_ id: String, _ title: String, _ options: UNNotificationActionOptions = []) -> UNNotificationAction {
            UNNotificationAction(identifier: id, title: title, options: options)
        }
        return [
            UNNotificationCategory(identifier: ReminderNotice.category, actions: [
                action(ReminderNotice.done, "做完了"),
                action(ReminderNotice.snooze, "一小时后"),
                action(ReminderNotice.pickTime, "换个时间", [.foreground]),
            ], intentIdentifiers: []),
            UNNotificationCategory(identifier: ReminderNotice.snoozedCategory,
                                   actions: [action(ReminderNotice.undo, "撤销")], intentIdentifiers: []),
        ]
    }

    // 应用在前台时到点也照样弹出来。
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let reminder = notification.request.content.categoryIdentifier == ReminderNotice.category
        completionHandler(reminder ? [.banner, .list, .sound] : [.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let request = response.notification.request
        let action = response.actionIdentifier
        let info = request.content.userInfo.reduce(into: [String: String]()) { result, pair in
            if let key = pair.key as? String, let value = pair.value as? String { result[key] = value }
        }
        // 写完才交还给系统，否则应用可能在落盘前就被挂起。
        Task { @MainActor in
            let result = await ReminderActions.shared.respond(action: action, identifier: request.identifier, info: info)
            AppRouter.shared.handle(result, active: UIApplication.shared.applicationState == .active)
            completionHandler()
        }
    }
}
#endif
