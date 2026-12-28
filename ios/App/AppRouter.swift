import Foundation

/// 从应用外面来的请求。资料库还没打开时先留在这里，首页出现后按 `id` 只办一次。
@MainActor final class AppRouter: ObservableObject {
    static let shared: AppRouter = {
        let router = AppRouter()
        WidgetRecordingInbox.connect { router.startRecording() }
        return router
    }()

    @Published private(set) var widget: WidgetRequest?
    @Published private(set) var notification: NotificationRequest?
    /// 通知动作改过记录的次数；界面看到它变化就重读。
    @Published private(set) var recordsChanged = 0
    private var offer: UndoOffer?
    /// 账号页办到一半、还不能收的时候由应用层设上：新到的点击先压着。
    var mustWait: () -> Bool = { false }
    private var waitingWidget: WidgetRequest?
    private var waitingNotification: NotificationRequest?

    func handle(_ response: ReminderResponse, active: Bool) {
        if response.changed { recordsChanged += 1 }
        if let show = response.show { deliver(show) }
        if let offer = response.offer {
            if active { deliver(offer.request) } else { self.offer = offer }
        }
    }

    /// 账号页收起后调：压着的点击交给首页。
    func release() {
        if let waitingWidget { widget = waitingWidget }
        if let waitingNotification { notification = waitingNotification }
        waitingWidget = nil
        waitingNotification = nil
    }

    // 后到的点击盖掉还压着的那一次。
    private func deliver(_ request: WidgetRequest) {
        waitingWidget = nil
        if mustWait() { waitingWidget = request } else { widget = request }
    }

    private func deliver(_ request: NotificationRequest) {
        waitingNotification = nil
        if mustWait() { waitingNotification = request } else { notification = request }
    }

    /// 换了账号空间：旧空间已经交出去的请求和撤销入口作废。压着的点击首页还没办过，留着。
    func reset() {
        widget = nil
        notification = nil
        offer = nil
    }

    /// 在应用外延后、撤销期还没过就回来了：应用里给同一个撤销入口。过了就不打扰。
    func becameActive(now: Date = Date()) {
        if let offer, offer.until > now { deliver(offer.request) }
        offer = nil
    }

    /// 组件录音键。账号页挡着时只留准备界面，不能过后突然开麦。
    func startRecording() {
        deliver(WidgetRequest(action: .record, startsNow: !mustWait()))
    }

    /// 只认三条固定地址，其余原样忽略；地址里取不到正文、记录编号或授权。
    func open(_ url: URL, appID: String) {
        if let request = WidgetRequest(url: url, appID: appID) { deliver(request) }
    }
}
