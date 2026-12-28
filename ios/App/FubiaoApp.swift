import SwiftUI
import Network

@main
struct FubiaoApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        WindowGroup {
            #if ACCEPTANCE
            if AccountScenarioView.steps != nil { AccountScenarioView() } else { AppContent() }
            #else
            AppContent()
            #endif
        }
    }
}

private struct AppContent: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var library: LocalLibrary?
    @State private var opening = false
    @State private var openFailure: String?
    @State private var importFailure: String?
    @State private var syncRevision = 0
    /// 每换一次账号空间加一：页面、浮层、草稿、搜索和索问整套重建。
    @State private var generation = 0
    @ObservedObject private var router = AppRouter.shared
    @ObservedObject private var account = AccountModel.shared

    var body: some View {
        // ZStack 而不是 Group：登录页和浮层挂在它上面，换空间时不能跟着重建。
        ZStack {
            if let library {
                FubiaoHome(store: library.store, sync: library.sync, syncRevision: syncRevision,
                           media: library.media, widgetRequest: router.widget, notificationRequest: router.notification,
                           local: library.local)
                    .task(id: scenePhase) {
                        guard scenePhase == .active else { return }
                        await refresh(library)
                        guard !Task.isCancelled else { return }
                        await monitorConnectivity(library)
                    }
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if let notice = account.notice {
                            TideNotice(glyph: .inbox, title: notice, actionTitle: "知道了") { account.notice = nil }
                                .padding(.horizontal, Tide.pageMargin).padding(.vertical, 6)
                                // 浮在导航栏上面：字再大也只占几行，看完自己收起，读屏开着时等用户关。
                                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                                .accessibilityIdentifier("account.notice")
                                // 登录页盖着时看不见，等它收起再开始数。
                                .task(id: account.presented ? "" : notice) {
                                    guard !account.presented else { return }
                                    AccessibilityNotification.Announcement(notice).post()
                                    guard !UIAccessibility.isVoiceOverRunning else { return }
                                    try? await Task.sleep(for: .seconds(8))
                                    if !Task.isCancelled { account.notice = nil }
                                }
                        } else if let importFailure {
                            TideNotice(glyph: .inbox, title: importFailure, isError: true,
                                       actionTitle: "重试") { Task { await refresh(library) } }
                                .padding(.horizontal, Tide.pageMargin).padding(.vertical, 6)
                        }
                    }
                    .id(generation)
            } else if let openFailure {
                ContentUnavailableView {
                    Label("资料库暂时打不开", systemImage: "tray")
                } description: {
                    Text(openFailure)
                } actions: {
                    Button("重新打开") { Task { await openLibrary() } }
                }
            } else {
                ProgressView("正在打开浮标")
            }
        }
        // 登录页自己做同步，拉回来的记录首页不知道；收起时让它重读一遍。
        .fullScreenCover(isPresented: $account.presented, onDismiss: {
            router.release()
            syncRevision += 1
        }) {
            AccountFlow(model: account, space: library?.space, sync: library?.sync) { syncRevision += 1 }
        }
        .sheet(item: $account.sheet, onDismiss: router.release) { AccountSheetView(sheet: $0, model: account, sync: library?.sync) }
        .task {
            router.mustWait = { [account] in account.mustStayUp }
            await openLibrary()
            await account.load()
            // 从小组件或通知冷启动的，先办那次点击，验证码页下次打开再回来。
            if router.widget == nil && router.notification == nil { account.restore() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .accountSpaceChanged).receive(on: RunLoop.main)) { _ in
            // 旧的库、同步和媒体对象已经关掉，整套丢掉重取。旧空间里办过的请求不能在新首页上再办一次。
            library = nil
            importFailure = nil
            router.reset()
            generation += 1
            Task {
                await openLibrary()
                await account.load()
            }
        }
        // 从小组件或通知进来是要记或要看，登录页和浮层让开；填过的邮箱还留着。
        .onChange(of: router.widget) { _, request in if request != nil { dismissAccount() } }
        .onChange(of: router.notification) { _, request in if request != nil { dismissAccount() } }
        // 挂在最外层：冷启动时库还没打开，请求也接得住。
        .onOpenURL { router.open($0, appID: Bundle.main.bundleIdentifier ?? "") }
        .onChange(of: router.recordsChanged) { syncRevision += 1 }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { router.becameActive() }
            if let library {
                // 配对在应用里做完，离开前台时把结果留给分享扩展。
                Task { await publishPairing(library) }
            } else if phase == .active {
                Task { await openLibrary() }
            }
        }
    }

    @MainActor private func openLibrary() async {
        guard library == nil, !opening else { return }
        opening = true
        openFailure = nil
        defer { opening = false }
        do {
            // 库一打开就显示首页。积压的分享由 refresh 在后台导，大附件不能挡住记东西。
            while true {
                let started = generation
                let opened = try await LibraryHost.shared.library()
                guard started == generation else { continue }  // 打开期间换了空间，这一套已经作废
                library = opened
                break
            }
        } catch { openFailure = openFailureMessage(error) }
    }

    private func dismissAccount() {
        account.presented = false
        account.sheet = nil
    }

    @MainActor private func importShares(_ library: LocalLibrary) async {
        importFailure = await library.importer?.run().message
    }

    private func publishPairing(_ library: LocalLibrary) async {
        guard let status = try? await library.sync.status() else { return }
        try? library.handoff?.writePaired(status.connection != nil)
    }

    @MainActor private func refresh(_ library: LocalLibrary) async {
        await publishPairing(library)
        // 锁屏时没写成的通知动作，库能打开了就补上。
        for outcome in await ReminderActions.shared.drain() {
            if case let .snoozed(offer) = outcome { router.handle(ReminderResponse(offer: offer), active: true) }
        }
        await importShares(library)
        // 交接成功就刷新列表，不等待系统的通知权限对话框或网络请求。
        syncRevision += 1
        _ = try? await library.store.resumeReminders()
        syncRevision += 1
    }

    // 每次进前台收到一次初始路径，随后只在断网恢复时再唤醒同步。
    @MainActor private func monitorConnectivity(_ library: LocalLibrary) async {
        let monitor = NWPathMonitor()
        let updates = AsyncStream<Bool>(bufferingPolicy: .bufferingNewest(2)) { stream in
            monitor.pathUpdateHandler = { stream.yield($0.status == .satisfied) }
            monitor.start(queue: DispatchQueue(label: "app.fubiao.ios.network"))
        }
        defer { monitor.cancel() }
        var online = false
        for await available in updates {
            guard !Task.isCancelled else { return }
            defer { online = available }
            guard available, !online, let status = try? await library.sync.status(),
                  status.connection != nil, status.authorization == .allowStorageOnly,
                  status.block != .needsPairing, status.block != .differentLibrary,
                  !Task.isCancelled else { continue }
            _ = try? await library.sync.syncNow()
            syncRevision += 1
        }
    }
}
