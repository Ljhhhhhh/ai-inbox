import SwiftUI
import UserNotifications

/// 同步、通知、数据去向和许可。没有同步服务时只显示本机能做的事。
struct SettingsPage: View {
    let model: HomeModel
    let sync: SyncModel?
    let open: (HomeRoute) -> Void

    @State private var status: UNAuthorizationStatus?
    @State private var confirmingStop = false
    @AppStorage(Appearance.key) private var appearance = Appearance.system
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                AccountSettingsSection(connected: sync?.status?.connection != nil) { open(.pending) }
                if let sync { syncSection(sync) }
                section("提醒")
                TideGroup {
                    TideRow(title: "到点通知", action: { notificationAction() }) {
                        HStack(spacing: 6) {
                            Text(notificationText).tideFont(14)
                            TideIcon(.bell, size: 16)
                        }
                    }
                    .accessibilityHint(status == .notDetermined ? "请求通知权限" : "打开系统通知设置")
                }
                section("外观")
                TideChips(options: Appearance.allCases, selected: appearance, label: \.label) { appearance = $0 }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Tide.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                section("哪些内容会离开手机")
                destinations
                section("关于")
                TideGroup {
                    PrivacyRow()
                    NavigationLink {
                        LicensePage()
                    } label: {
                        HStack {
                            Text("数字字体许可").tideFont(16).foregroundStyle(Tide.ink)
                            Spacer()
                            Text("Inter").tideFont(14).foregroundStyle(Tide.sub)
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: 54)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text("版本 \(version)").tideFont(13).foregroundStyle(Tide.sub)
                }
            }
            .padding(Tide.pageMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .pageToast(model)
        .task { await sync?.refresh() }
        .task(id: scenePhase) {
            status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
    }

    private func section(_ title: String) -> some View {
        Text(title).tideFont(13, .semibold).foregroundStyle(Tide.sub)
            .padding(.top, 10)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: 同步

    @ViewBuilder private func syncSection(_ sync: SyncModel) -> some View {
        section("同步")
        if let state = sync.status {
            let summary = SyncText.summary(state, dates: model.dates,
                                           server: AccountModel.shared.account == nil ? "你自己的服务器" : "浮标服务器")
            let waiting = SyncText.waitingCount(state)
            let connected = state.connection != nil
            let reconnect = state.block == .needsPairing && connected
            TideGroup {
                VStack(alignment: .leading, spacing: 2) {
                    Text(summary.title).tideFont(16, .semibold).foregroundStyle(summary.warn ? Tide.rust : Tide.ink)
                    Text(summary.detail).tideFont(13.5).foregroundStyle(Tide.sub)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings.sync.status")

                if !connected || reconnect {
                    TideRow(title: reconnect ? "重新连接服务器" : "连接自己的服务器", divider: true, action: { open(.connect) }) {
                        TideIcon(.link, size: 16)
                    }
                    .accessibilityIdentifier("settings.connect")
                } else if sync.canSend {
                    TideRow(title: sync.work == .syncing ? "正在同步…" : "现在同步一次", divider: true,
                            enabled: sync.work == nil, action: {
                        Task { if let result = await sync.syncNow() { model.announce(result) } }
                    }) {
                        TideIcon(.history, size: 16)
                    }
                    .accessibilityIdentifier("settings.sync.now")
                } else if state.authorization == .allowStorageOnly {
                    // 服务器能力或资料库不对时，留一个重新检查的入口。
                    TideRow(title: "重新检查服务器", divider: true, enabled: sync.work == nil, action: {
                        Task { await sync.syncNow() }
                    }) {
                        TideIcon(.history, size: 16)
                    }
                }
                if SyncText.showsUnsent(state) {
                    TideRow(title: "还没传完的", divider: true, action: { open(.pending) }) {
                        Text(state.conflicts.isEmpty ? "\(waiting) 条" : "\(state.conflicts.count) 页要选").tideFont(14)
                    }
                    .accessibilityIdentifier("settings.pending")
                }
                if connected && !reconnect {
                    TideRow(title: "连另一台设备", divider: true, action: { open(.invite) }) {
                        Text("出示二维码").tideFont(14)
                    }
                    .accessibilityIdentifier("settings.invite")
                }
            }
            if let problem = sync.problem {
                Text(problem).tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
            }
            if connected && !reconnect { authorization(sync, state) }
            if connected && !reconnect && state.authorization == .allowStorageOnly, let offer = state.processingOffer {
                section("服务器处理")
                ProcessingSection(sync: sync, status: state, offer: offer)
            }
        } else if sync.statusFailed {
            TideNotice(glyph: .close, title: "读不出同步状态", isError: true, actionTitle: "再试一次") {
                Task { await sync.refresh() }
            }
        } else {
            ProgressView("正在读取同步状态")
        }
    }

    @ViewBuilder private func authorization(_ sync: SyncModel, _ state: SyncStatus) -> some View {
        if state.authorization == .allowStorageOnly {
            TideGroup {
                TideRow(title: "停止发送到服务器", enabled: sync.work == nil, action: { confirmingStop = true }) {
                    TideIcon(.close, size: 16)
                }
                .accessibilityIdentifier("settings.stop")
            }
            .confirmationDialog("停止发送到服务器？", isPresented: $confirmingStop, titleVisibility: .visible) {
                Button("停止发送", role: .destructive) { Task { _ = await sync.authorize(.declined) } }
                Button("继续同步", role: .cancel) {}
            } message: {
                Text("以后记的只留在这台手机上。已经发过去的不会删掉。")
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ConsentFacts(waiting: SyncText.waitingCount(state))
                TidePill(title: "允许发送", enabled: sync.work == nil, fullWidth: true) {
                    Task { _ = await sync.authorize(.allowStorageOnly) }
                }
                .accessibilityIdentifier("settings.allow")
                if state.authorization == .awaitingDecision {
                    TidePill(title: "先不发", primary: false, enabled: sync.work == nil, fullWidth: true) {
                        Task { _ = await sync.authorize(.declined) }
                    }
                }
            }
            .padding(14)
            .background(Tide.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private var destinations: some View {
        TideGroup {
            VStack(alignment: .leading, spacing: 6) {
                if let connection = sync?.status?.connection, sync?.status?.authorization == .allowStorageOnly {
                    let owner = AccountModel.shared.account == nil ? "你自己的服务器" : "浮标服务器"
                    Text("记录同步到\(owner)（\(SyncText.shownAddress(connection.address))）。")
                    Text(sync?.status?.processingAllowed == true ? "按你在「服务器处理」里同意的方式处理。"
                         : "发送时要求服务器只存着、不分析；做不到时不发。")
                } else if sync?.status?.connection != nil {
                    Text("连着服务器，但现在不发送，记录只存在这台手机上。")
                } else {
                    Text("记录只存在这台手机上，不会同步到别的设备。")
                }
            }
            .tideFont(14)
            .foregroundStyle(Tide.body)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 通知

    private var notificationText: String {
        switch status {
        case .authorized, .ephemeral: "开着"
        case .provisional: "静默送达"
        case .denied: "关着，只在应用里看得到"
        case .notDetermined: "点一下开启"
        case nil: "正在查看"
        @unknown default: "去系统里看"
        }
    }

    private func notificationAction() {
        guard status == .notDetermined else {
            openNotificationSettings()
            return
        }
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            await model.reconcile()
        }
    }
}

private struct LicensePage: View {
    private var text: String {
        let url = Bundle.main.url(forResource: "OFL-Inter", withExtension: "txt")
            ?? Bundle.main.url(forResource: "OFL-Inter", withExtension: "txt", subdirectory: "Fonts")
        return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "这个安装包里没有找到许可文件。"
    }

    var body: some View {
        ScrollView {
            Text(text).font(.footnote).foregroundStyle(Tide.body).textSelection(.enabled).padding(Tide.pageMargin)
        }
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle("字体许可")
        .navigationBarTitleDisplayMode(.inline)
    }
}
