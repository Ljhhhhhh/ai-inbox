import AppKit
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

/// 只供 `set-…` 截图画板把页面固定在某个状态。
struct SetBoard {
    var bottom = false
    var queue = false
    var disconnect = false
    var shortcutEditing = false
    var shortcutFailed = false
    var pairingCode = ""
    var invite: (invite: PairingInvite, code: String, expires: Date)?
    var inviteProblem: String?
    var judgment: (loaded: JudgmentConfig, draft: JudgmentConfig)?
    var judgmentExpanded: String?
    var judgmentNotice: JudgmentNotice?
    var unsavedDialog = false
    var notificationsAllowed: Bool?
    var emailLogin: EmailLoginFlow?
    var hostedAccount = false
    var signOut: SignOutDialogState?
    var accountDelete: AccountDeleteFlow?

    @MainActor static var current = SetBoard()
}

struct SettingsOverlayView: View {
    @ObservedObject var session: AccountSession
    @ObservedObject var store: Store
    let saveShortcut: (UInt32, UInt32, Bool) -> Void
    @State private var key: UInt32 = 49
    @State private var modifiers: UInt32 = 2048
    @State private var editingShortcut = false
    /// 刚才没注册成功的组合。
    @State private var rejectedShortcut: String?
    @State private var showQueueDetails = false
    @State private var exporting = false
    @State private var excerptToWithdraw: Excerpt?
    @State private var confirmDisconnect = false
    @State private var signOutDialog: SignOutDialogState?
    @State private var signOutWorking = false
    @State private var signOutFailure: String?
    @State private var deleteFlow: AccountDeleteFlow?
    @State private var deleteExportMessage: String?
    @State private var showPrivacyPolicy = false
    @State private var privacyServerURL: String?
    @State private var refreshingAccount = false
    @State private var judgmentHasUnsaved = false
    @State private var pendingLeaveAction: (() -> Void)?
    @State private var systemAllowed: Bool?

    private var isPaired: Bool {
        store.credentials != nil && !store.authBlocked
    }

    private var isAccountSpace: Bool {
        session.activeSpace != .default || SetBoard.current.hostedAccount
    }

    private var showSelfHostedCard: Bool {
        return store.connectMode == .selfHosted
    }

    private var failedOperations: [Intent] {
        store.library.failedIntents.filter { $0.action != .publish }
    }

    private var hasQueueItems: Bool {
        !store.library.intents.isEmpty || !failedOperations.isEmpty
    }

    private var hasExcerptIssue: Bool {
        store.library.excerpts.contains { $0.status == "needs_preview" || $0.writeStatus == "failed" || $0.status == "failed" }
    }

    private var dialogOpen: Bool {
        confirmDisconnect || signOutDialog != nil || deleteFlow != nil || showPrivacyPolicy || pendingLeaveAction != nil
    }

    var body: some View {
        GeometryReader { geo in
            let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
            ZStack {
                Palette.scrim
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { attemptClose() }

                HStack(spacing: 0) {
                    leftNav
                        .frame(width: 204)
                        .background(Palette.field)

                    VStack(spacing: 0) {
                        HStack {
                            Text(store.settingsTab.rawValue)
                                .font(.ui(18, .semibold))
                                .foregroundStyle(Palette.ink)
                                .accessibilityAddTraits(.isHeader)
                            Spacer()
                            if store.settingsTab == .sync && !isPaired && showSelfHostedCard {
                                ActionButton(title: "隐私政策", face: .plain, height: .small) { openPrivacyPolicy() }
                                    .accessibilityIdentifier("settings-privacy-policy")
                            }
                            IconButton(icon: .close, help: "关闭 Esc") { attemptClose() }
                        }
                        .padding(.leading, 28)
                        .padding(.trailing, 20)
                        .frame(height: 56)
                        .padding(.top, 4)
                        content
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: min(880, max(740, geo.size.width - 64)), height: min(640, max(480, geo.size.height - 56)))
                .background(Palette.paper)
                .clipShape(shape)
                .shadow(color: Palette.shadow, radius: 24, y: 12)
                .disabled(dialogOpen)
                .environment(\.cursorRectsSuspended, dialogOpen)

                if dialogOpen { dialog }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(Palette.ink)
        .onExitCommand { exit() }
        // 用 ⌘, 打开时焦点不在浮层里，onExitCommand 收不到 Esc
        .background { ListArrowKeys(move: { _ in false }, escape: { exit(); return true }) }
        .confirmationDialog(
            "撤回此摘录的外部副本？",
            isPresented: Binding(get: { excerptToWithdraw != nil }, set: { if !$0 { excerptToWithdraw = nil } }),
            titleVisibility: .visible,
            presenting: excerptToWithdraw
        ) { excerpt in
            Button("撤回副本", role: .destructive) { Task { await store.withdrawExcerpt(excerpt) } }
        } message: { excerpt in
            Text("目标为 \(excerpt.target.label)。外部已编辑的内容会保留，并显示冲突。")
        }
        .onAppear {
            resetShortcutChoice()
            if store.settingsExpandQueue || !failedOperations.isEmpty {
                showQueueDetails = true
            }
            #if DEBUG
            let board = SetBoard.current
            showQueueDetails = showQueueDetails || board.queue
            confirmDisconnect = board.disconnect
            signOutDialog = board.signOut
            deleteFlow = board.accountDelete
            editingShortcut = board.shortcutEditing
            if board.shortcutFailed { rejectedShortcut = "⌘⌥ K" }
            if board.unsavedDialog { pendingLeaveAction = {} }
            systemAllowed = board.notificationsAllowed
            #endif
        }
        .task {
            await store.refreshNotifications()
            await readAuthorization()
            if isAccountSpace && isPaired {
                await refreshAccountInBackground()
            }
        }
        .onChange(of: store.settingsTab) { _, tab in
            if tab == .sync && isAccountSpace && isPaired {
                Task { await refreshAccountInBackground() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await readAuthorization() }
        }
    }

    private func exit() {
        guard session.pendingDefaultImport == nil else { return }
        if dialogOpen { dismissDialog() } else { attemptClose() }
    }

    private func attemptClose() {
        attemptLeave { store.showSettingsOverlay = false }
    }

    private func attemptLeave(_ action: @escaping () -> Void) {
        guard !session.authenticating, !exporting else { return }
        if store.settingsTab == .judgment && judgmentHasUnsaved {
            pendingLeaveAction = action
        } else {
            action()
        }
    }

    private func dismissDialog() {
        guard !exporting, !signOutWorking, deleteFlow?.deleting != true else { return }
        confirmDisconnect = false
        signOutDialog = nil
        signOutFailure = nil
        deleteFlow = nil
        deleteExportMessage = nil
        showPrivacyPolicy = false
        privacyServerURL = nil
        pendingLeaveAction = nil
    }

    @ViewBuilder
    private var dialog: some View {
        Palette.scrim
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { dismissDialog() }
        if let signOutDialog {
            signOutDialogView(signOutDialog)
        } else if deleteFlow != nil {
            accountDeleteDialogView
        } else if showPrivacyPolicy {
            PrivacyPolicyDialog(
                webURL: resolvedPrivacyWebURL(),
                onClose: { dismissDialog() }
            )
            .environment(\.cursorRectsSuspended, false)
        } else if confirmDisconnect {
            SettingsDialog(title: "断开这台 Mac？", message: "只是不再同步。服务器上的内容不会删，这台 Mac 上的也都留着。") {
                ActionButton(title: "取消") { confirmDisconnect = false }
                    .keyboardShortcut(.defaultAction)
                ActionButton(title: "断开", face: .dangerSolid) {
                    confirmDisconnect = false
                    store.disconnect()
                }
                .accessibilityIdentifier("disconnect-confirm")
            }
        } else {
            SettingsDialog(title: "改动还没保存", message: "离开这一页，刚才的修改就没了。") {
                ActionButton(title: "不要了", face: .danger) {
                    judgmentHasUnsaved = false
                    let action = pendingLeaveAction
                    pendingLeaveAction = nil
                    action?()
                }
                ActionButton(title: "接着改", face: .solid) { pendingLeaveAction = nil }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    @ViewBuilder
    private func signOutDialogView(_ state: SignOutDialogState) -> some View {
        switch state {
        case .confirmClean:
            SettingsDialog(
                title: "退出当前账号？",
                message: "服务器上的内容不会删，已同步的本机缓存会从这台 Mac 清掉。换别人登录看不到，重新登录会再下载。",
                error: signOutFailure,
                width: 400
            ) {
                ActionButton(title: "取消", face: .quiet) { dismissDialog() }
                    .disabled(signOutWorking)
                ActionButton(title: signOutWorking ? "正在退出…" : "退出登录", face: .dangerSolid) {
                    performDeleteSignOut()
                }
                .disabled(signOutWorking)
                .accessibilityIdentifier("signout-confirm-delete")
            }
        case .clearedAfterWait:
            SettingsDialog(
                title: "已全部同步",
                message: "服务器上的内容不会删，已同步的本机缓存会从这台 Mac 清掉。换别人登录看不到，重新登录会再下载。",
                error: signOutFailure,
                width: 400
            ) {
                ActionButton(title: "取消", face: .quiet) { dismissDialog() }
                    .disabled(signOutWorking)
                ActionButton(title: signOutWorking ? "正在退出…" : "退出登录", face: .dangerSolid) {
                    performDeleteSignOut()
                }
                .disabled(signOutWorking)
                .accessibilityIdentifier("signout-confirm-delete")
            }
        case .confirmPending(let count, let reason):
            SettingsDialog(
                title: "还有 \(count) 项操作没传上去",
                titleColor: Palette.rust,
                message: "可以等操作上传完成。如果现在退出，未传内容会留在当前账号的本机空间。导出只包含服务器已收到的资料。",
                error: signOutFailure ?? reason,
                width: 440
            ) {
                ActionButton(title: exporting ? "导出中…" : "导出服务器资料…", face: .quiet) {
                    exportLibrary()
                }
                .disabled(exporting || signOutWorking || store.api == nil)
                .accessibilityIdentifier("signout-export")

                ActionButton(title: "仍要退出", face: .danger) {
                    performDeactivateSignOut()
                }
                .disabled(signOutWorking || exporting)
                .accessibilityIdentifier("signout-keep-isolated")

                ActionButton(title: signOutWorking ? "正在同步…" : "等它传完", face: .solid) {
                    waitAndSyncBeforeSignOut()
                }
                .disabled(signOutWorking || exporting)
                .accessibilityIdentifier("signout-wait-sync")
            }
        case .confirmDrafts:
            SettingsDialog(
                title: "这台 Mac 上还有草稿",
                message: "退出后，草稿会留在当前账号的本机空间。重新登录这个账号可继续编辑。",
                error: signOutFailure,
                width: 400
            ) {
                ActionButton(title: "取消", face: .quiet, action: dismissDialog)
                    .disabled(signOutWorking)
                ActionButton(title: "保留并退出", face: .danger, action: performDeactivateSignOut)
                    .disabled(signOutWorking)
            }
        case .unverifiablePending(let reason):
            SettingsDialog(
                title: "无法核对未传内容",
                titleColor: Palette.rust,
                message: "\(reason) 退出后会保留当前账号的本机空间。导出只包含服务器已收到的资料。",
                error: signOutFailure,
                width: 440
            ) {
                ActionButton(title: "取消", face: .quiet) { dismissDialog() }
                .disabled(signOutWorking || exporting)
                ActionButton(title: exporting ? "导出中…" : "导出服务器资料…", face: .quiet) {
                    exportLibrary()
                }
                .disabled(exporting || signOutWorking || store.api == nil)
                ActionButton(title: "保留并退出", face: .danger) {
                    performDeactivateSignOut()
                }
                .disabled(signOutWorking || exporting)
            }
        }
    }

    // MARK: - 左栏导航

    private var leftNav: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("设置")
                .font(.ui(18, .semibold))
                .padding(.horizontal, 10)
                .padding(.bottom, 14)
            ForEach(Store.SettingsTab.allCases) { tab in
                SettingsNavRow(tab: tab, selected: store.settingsTab == tab, mark: mark(for: tab)) {
                    guard store.settingsTab != tab else { return }
                    attemptLeave { store.settingsTab = tab }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, 20)
    }

    private func mark(for tab: Store.SettingsTab) -> SettingsNavRow.Mark {
        switch tab {
        case .sync: store.syncStatus != nil || !failedOperations.isEmpty ? .warn : .none
        case .judgment: judgmentHasUnsaved ? .unsaved : .none
        case .reminders: hasExcerptIssue ? .warn : .none
        case .general: .none
        }
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        switch store.settingsTab {
        case .sync: page { syncPage }
        case .general: page { generalPage }
        case .judgment: JudgmentSettingsSection(store: store, hasUnsavedChanges: $judgmentHasUnsaved)
        case .reminders: page { remindersPage }
        }
    }

    private func page<V: View>(@ViewBuilder _ body: () -> V) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0, content: body)
                .padding(.horizontal, 28)
                .padding(.bottom, 26)
                .frame(maxWidth: .infinity, alignment: .leading)
                .paperScrollbars()
        }
        .defaultScrollAnchor(SetBoard.current.bottom ? .bottom : .top)
    }

    // MARK: - 账号与同步

    @ViewBuilder
    private var syncPage: some View {
        if isPaired && isAccountSpace {
            accountSyncPage
        } else if isPaired {
            SettingsHeading("你的服务器")
            serverGroup

            SettingsHeading("这台 Mac 上的内容")
            contentGroup

            SettingsHeading("手机")
            AddPhoneCard(store: store)

            HStack(spacing: 8) {
                ActionButton(title: "断开服务器…", face: .danger, height: .small) { confirmDisconnect = true }
                    .disabled(store.syncing)
                    .padding(.leading, -11)
                Spacer(minLength: 8)
                ActionButton(title: "隐私政策", face: .plain, height: .small) { openPrivacyPolicy() }
                    .padding(.trailing, -11)
                    .accessibilityIdentifier("settings-privacy-policy")
            }
            .padding(.top, 18)
        } else {
            if isAccountSpace {
                HStack(spacing: 8) {
                    SettingsLabel("当前账号需要重新登录", AccountQuotaDisplay.displayEmail(store.accountInfo))
                    ActionButton(title: "退出登录…", face: .danger, height: .small, action: beginSignOut)
                        .disabled(session.authenticating)
                        .accessibilityIdentifier("account-sign-out")
                }
                .groupedRow(first: true)
                .rowGroup()
                .padding(.top, 8)
            }
            if showSelfHostedCard {
                ConnectServerCard(session: session, store: store) {
                    store.connectMode = .email
                }
                .padding(.top, 8)
            } else {
                EmailLoginCard(
                    session: session,
                    store: store,
                    onSwitchToSelfHosted: { store.connectMode = .selfHosted },
                    onOpenPrivacy: { server in openPrivacyPolicy(server: server) }
                )
                .padding(.top, 8)
            }

            SettingsHeading("这台 Mac 上的内容")
            contentGroup
        }
    }

    @ViewBuilder
    private var accountSyncPage: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("当前账号")
                .font(.ui(14, .semibold))
                .foregroundStyle(Palette.teal)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            ActionButton(title: "退出登录…", face: .danger, height: .small) {
                beginSignOut()
            }
            .disabled(store.syncing || signOutWorking || exporting)
            .padding(.trailing, -11)
            .accessibilityIdentifier("account-sign-out")
        }
        .padding(.top, 20)
        .padding(.bottom, 8)

        accountGroup

        SettingsHeading("当前额度", "每日额度次日 00:00 重置，每月额度下月 1 日重置")
        quotaSection

        SettingsHeading("这台 Mac 上的内容")
        contentGroup

        HStack(spacing: 8) {
            ActionButton(title: "隐私政策", face: .plain, height: .small) { openPrivacyPolicy() }
                .padding(.leading, -11)
                .accessibilityIdentifier("settings-privacy-policy")
            Spacer(minLength: 8)
            ActionButton(title: "注销账号…", face: .danger, height: .small) {
                beginDeleteAccount()
            }
            .disabled(store.syncing || signOutWorking || exporting)
            .padding(.trailing, -11)
            .accessibilityIdentifier("account-delete-open")
        }
        .padding(.top, 14)
    }

    private var accountGroup: some View {
        let healthy = store.syncStatus == nil
        let info = store.accountInfo
        let email = AccountQuotaDisplay.displayEmail(info)
        let plan = AccountQuotaDisplay.planLabel(info?.plan ?? "体验")
        let paused = info.map { $0.servicePaused || $0.monthlyAllowanceUsedUp } ?? false
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                if healthy {
                    Circle().fill(Palette.goodBar).frame(width: 8, height: 8).accessibilityHidden(true)
                } else {
                    LineIcon(.warn, size: 18, weight: 2).foregroundStyle(Palette.rust)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(email)
                            .font(.ui(13.5, .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("account-email")
                        Text(plan)
                            .font(.ui(12, .semibold))
                            .fixedSize()
                            .foregroundStyle(paused ? Palette.rust : Palette.teal)
                            .padding(.horizontal, 9)
                            .frame(height: 22)
                            .background(paused ? Palette.warn : Palette.mint, in: Capsule(style: .circular))
                            .accessibilityLabel("等级 \(plan)")
                            .accessibilityIdentifier("account-plan-badge")
                    }
                    if let message = store.syncStatus {
                        Text(message)
                            .font(.ui(12))
                            .foregroundStyle(Palette.rust)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        HStack(spacing: 10) {
                            Text(store.library.settings.lastSync == nil ? "尚未完成首次同步" : "已同步")
                            if let lastSync = store.library.settings.lastSync {
                                Text(AccountQuotaDisplay.syncTimeText(lastSync))
                            }
                        }
                        .font(.ui(12))
                        .foregroundStyle(Palette.sub)
                    }
                }
                Spacer(minLength: 8)
                ActionButton(title: store.syncing ? "同步中…" : "现在同步", face: .mint, height: .small) {
                    Task {
                        await store.sync()
                        await refreshAccountInBackground()
                    }
                }
                .disabled(store.syncing)
            }
            .groupedRow(first: true)

            AddPhoneCard(
                store: store,
                title: "手机",
                subtitle: "用手机上的浮标扫码，连同一账号",
                embedded: true
            )
        }
        .rowGroup()
    }

    @ViewBuilder
    private var quotaSection: some View {
        if let info = store.accountInfo {
            let metrics = AccountQuotaDisplay.metrics(for: info)
            let warnings = AccountQuotaDisplay.warnings(for: info)
            VStack(spacing: 10) {
                if !warnings.isEmpty {
                    ForEach(warnings) { warning in
                        HStack(alignment: .top, spacing: 10) {
                            LineIcon(.warn, size: 18, weight: 2)
                                .foregroundStyle(Palette.rust)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(warning.title)
                                    .font(.ui(13, .semibold))
                                    .foregroundStyle(Palette.ink)
                                Text(warning.detail)
                                    .font(.ui(12))
                                    .foregroundStyle(Palette.sub)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.warn, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("quota-warning-\(warning.id)")
                    }
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 22), GridItem(.flexible())], spacing: 14) {
                    ForEach(metrics) { metric in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text(metric.title)
                                    .font(.ui(13, .medium))
                                    .foregroundStyle(Palette.ink)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(metric.valueLabel)
                                    .font(.ui(12))
                                    .foregroundStyle(metric.exhausted ? Palette.rust : Palette.sub)
                                    .lineLimit(1)
                            }
                            GeometryReader { bar in
                                let width = max(0, min(bar.size.width, bar.size.width * metric.ratio))
                                ZStack(alignment: .leading) {
                                    Capsule(style: .circular).fill(Palette.line)
                                    if width > 0 {
                                        Capsule(style: .circular)
                                            .fill(metric.exhausted ? Palette.rust : Palette.teal)
                                            .frame(width: width)
                                    }
                                }
                            }
                            .frame(height: 6)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(metric.title)，\(metric.valueLabel)")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .accessibilityIdentifier("account-quota-grid")
            }
        } else {
            HStack(spacing: 12) {
                SettingsLabel(refreshingAccount ? "正在获取额度…" : "暂未获取到当前额度", "收录、全文搜索和提醒不受影响")
                ActionButton(title: refreshingAccount ? "刷新中…" : "刷新", face: .plain, height: .small) {
                    Task { await refreshAccountInBackground() }
                }
                .disabled(refreshingAccount || store.api == nil)
            }
            .groupedRow(first: true)
            .rowGroup()
        }
    }

    private var serverGroup: some View {
        let healthy = store.syncStatus == nil
        let server = store.library.settings.server
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                if healthy {
                    Circle().fill(Palette.goodBar).frame(width: 8, height: 8).accessibilityHidden(true)
                } else {
                    LineIcon(.warn, size: 18, weight: 2).foregroundStyle(Palette.rust)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(server.hasPrefix("https://") ? String(server.dropFirst(8)) : server)
                        .font(.ui(13.5, .medium))
                        .lineLimit(1)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("server-url")
                    if let message = store.syncStatus {
                        Text(message).font(.ui(12)).foregroundStyle(Palette.rust)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(store.library.settings.lastSync.map { "上次同步 \(displayDate($0))" } ?? "尚未完成首次同步")
                            .font(.ui(12)).foregroundStyle(Palette.sub)
                    }
                }
                Spacer(minLength: 8)
                ActionButton(title: store.syncing ? "同步中…" : "现在同步", height: .small) {
                    Task { await store.sync() }
                }
                .disabled(store.syncing)
            }
            .groupedRow(first: true)

            if let capabilities = store.capabilities { capabilityRows(capabilities) }
        }
        .rowGroup()
    }

    @ViewBuilder
    private func capabilityRows(_ cap: ServerCapabilities) -> some View {
        HStack(spacing: 12) {
            SettingsLabel("提炼和问答", cap.aiAvailable ? "已就绪" : "当前不可用")
            if cap.aiAvailable {
                Text("自动提炼开着").font(.ui(12)).foregroundStyle(Palette.sub)
            } else {
                FailureLabel(cap.aiReason ?? "已暂停", size: 12)
            }
        }
        .groupedRow()
        if cap.aiModel != nil || cap.aiProvider != nil || cap.aiInferenceLocation != nil {
            HStack(spacing: 12) {
                SettingsLabel("模型", [cap.aiProvider, cap.aiModel].compactMap { $0 }.joined(separator: "  "))
                if let location = cap.aiInferenceLocation {
                    Text("运行在\(location)").font(.ui(12)).foregroundStyle(Palette.sub)
                }
            }
            .groupedRow()
        }
        if let sent = cap.aiDataSent, !sent.isEmpty {
            SettingsLabel("会发给模型的内容", sent).groupedRow()
        }
    }

    private var contentGroup: some View {
        let count = store.entries.count
        let waiting = store.library.intents.count
        let failed = failedOperations.count
        let status = failed > 0 ? "\(failed) 项需要处理" + (store.everPaired && waiting > 0 ? "，\(waiting) 项操作等着传" : "")
            : !store.everPaired ? "都已存在这台 Mac 上"
            : waiting > 0 ? "\(waiting) 项操作等着传" : "没有等着传的操作"
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(count) 条记录").font(.ui(13.5, .medium))
                    if failed > 0 {
                        FailureLabel(status, size: 12)
                    } else {
                        Text(status).font(.ui(12)).foregroundStyle(Palette.sub)
                    }
                }
                Spacer(minLength: 8)
                if hasQueueItems && (store.everPaired || failed > 0) {
                    Button {
                        showQueueDetails.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Text(showQueueDetails ? "收起" : "看看是哪些")
                            LineIcon(showQueueDetails ? .up : .down, size: 14, weight: 2)
                        }
                    }
                    .buttonStyle(PaperStyle(face: .plain, height: .small))
                }
            }
            .groupedRow(first: true)

            if showQueueDetails && hasQueueItems && (store.everPaired || failed > 0) { queueRows }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("放在哪里").font(.ui(13.5, .medium))
                    Text(store.everPaired ? "断网、断开服务器都还在" : "断网也能用")
                        .font(.ui(12)).foregroundStyle(Palette.sub)
                    Text(abbreviatedPath(store.directory.path))
                        .font(.ui(12)).foregroundStyle(Palette.sub)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                Spacer(minLength: 8)
                ActionButton(title: "在访达中显示", icon: .folder, face: .plain, height: .small) {
                    NSWorkspace.shared.activateFileViewerSelecting([store.directory])
                }
            }
            .groupedRow()

            if isPaired {
                HStack(spacing: 12) {
                    SettingsLabel("导出一份", "从服务器导出记录、对话、原文与附件，可导入自托管版")
                    ActionButton(title: exporting ? "导出中…" : "导出资料…", face: .plain, height: .small) {
                        exportLibrary()
                    }
                    .disabled(exporting || store.api == nil)
                }
                .groupedRow()
            }
        }
        .rowGroup()
    }

    @ViewBuilder
    private var queueRows: some View {
        let entryIds = Set(store.pendingEntries.map(\.id))
        ForEach(failedOperations) { operation in
            let entry = store.entries.first { $0.id == operation.entryId }
            let failedCreate = operation.action == .upsert && operation.previous == nil
            HStack(spacing: 12) {
                LineIcon(.warn, size: 18, weight: 2).foregroundStyle(Palette.rust)
                SettingsLabel(entry?.displayTitle ?? operation.action.label, operation.error ?? "操作待处理")
                if entry != nil {
                    ActionButton(title: failedCreate ? "查看本机原文" : "打开", face: .plain, height: .small) {
                        store.open(operation.entryId)
                    }
                }
                if !failedCreate {
                    ActionButton(title: "重试", height: .small) { store.retryHeld(operation.id) }
                }
            }
            .groupedRow()
        }
        ForEach(store.pendingEntries) { entry in
            let ops = store.library.intents.filter { $0.entryId == entry.id }
            HStack(spacing: 12) {
                LineIcon(.clock, size: 18, weight: 2).foregroundStyle(Palette.teal)
                SettingsLabel(entry.displayTitle, "等着传：" + ops.map(\.action.label).joined(separator: "、"))
                ActionButton(title: "打开", face: .plain, height: .small) { store.open(entry.id) }
            }
            .groupedRow()
        }
        ForEach(store.library.intents.filter { !entryIds.contains($0.entryId) }) { intent in
            HStack(spacing: 12) {
                LineIcon(.clock, size: 18, weight: 2).foregroundStyle(Palette.teal)
                SettingsLabel(intent.action.label, "等着传")
            }
            .groupedRow()
        }
        if failedOperations.contains(where: { !($0.action == .upsert && $0.previous == nil) }) {
            HStack {
                ActionButton(title: "全部再试一次", icon: .sync, height: .small) {
                    for op in failedOperations where !(op.action == .upsert && op.previous == nil) {
                        store.retryHeld(op.id)
                    }
                    Task { await store.sync() }
                }
                Spacer()
            }
            .groupedRow()
        }
    }

    // MARK: - 通用与录入

    @ViewBuilder
    private var generalPage: some View {
        SettingsHeading("外观", "主窗口、索问和随手记一起换")
        HStack(spacing: 12) {
            ForEach(ThemeMode.allCases, id: \.self) { mode in
                ThemeCard(mode: mode, selected: store.library.settings.resolvedThemeMode == mode) {
                    store.updateSettings { $0.themeMode = mode }
                    NSApp.appearance = mode.nsAppearance
                }
            }
        }

        SettingsHeading("随手记")
        shortcutGroup

        SettingsHeading("今日回顾")
        HStack(spacing: 12) {
            SettingsLabel("每天第一次打开时展示", "看不看都行，随时能关")
            Toggle("", isOn: Binding(
                get: { store.library.settings.showReview },
                set: { value in store.updateSettings { $0.showReview = value } }
            ))
            .toggleStyle(.paperSwitch)
            .labelsHidden()
            .accessibilityLabel("显示每日回顾")
        }
        .groupedRow(first: true)
        .rowGroup()
    }

    private var shortcutGroup: some View {
        let settings = store.library.settings
        let enabled = settings.hotKeyEnabled
        // 启动时没注册上：开着但不可用。
        let unavailable = enabled && !store.hotKeyReady && !store.hotKeyStatus.isEmpty && rejectedShortcut == nil
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                SettingsLabel("在任何应用里都能记", "按快捷键弹出小窗")
                Toggle("", isOn: Binding(get: { enabled }, set: { apply(key, modifiers, $0) }))
                    .toggleStyle(.paperSwitch)
                    .labelsHidden()
                    .accessibilityLabel("启用全局快捷键")
            }
            .groupedRow(first: true)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("快捷键").font(.ui(13.5, .medium))
                    if unavailable {
                        FailureLabel(store.hotKeyStatus, size: 12)
                    } else {
                        Text(!enabled ? "已关闭" : store.hotKeyReady ? "可以用" : "在任意应用呼出记事浮窗")
                            .font(.ui(12)).foregroundStyle(Palette.sub)
                    }
                }
                Spacer(minLength: 8)
                if enabled {
                    HStack(spacing: 6) {
                        ForEach(GlobalShortcut.display(settings).split(separator: " ").map(String.init), id: \.self) { KeyCap($0) }
                    }
                    .accessibilityElement(children: .combine)
                }
                ActionButton(title: editingShortcut ? "收起" : "换一个", face: .plain, height: .small) {
                    editingShortcut.toggle()
                    resetShortcutChoice()
                }
                .disabled(!enabled)
            }
            .groupedRow()

            if editingShortcut && enabled { shortcutEditor }

            if let rejectedShortcut {
                HStack(spacing: 10) {
                    LineIcon(.warn, size: 18, weight: 2).foregroundStyle(Palette.rust)
                    SettingsLabel("\(rejectedShortcut) 被别的应用占了",
                                  enabled ? "还在用原来的 \(GlobalShortcut.display(settings))" : "全局快捷键仍然关着")
                }
                .groupedRow()
                .accessibilityElement(children: .combine)
            }
        }
        .rowGroup()
    }

    private var shortcutEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("修饰键").font(.ui(12)).foregroundStyle(Palette.sub)
            HStack(spacing: 6) {
                ForEach(GlobalShortcut.modifiers, id: \.0) { pair in
                    Button(pair.1) { modifiers = pair.0 }
                        .buttonStyle(ChipStyle(selected: modifiers == pair.0))
                        .accessibilityLabel("修饰键 \(pair.1)")
                        .accessibilityAddTraits(modifiers == pair.0 ? .isSelected : [])
                }
            }
            Text("按键").font(.ui(12)).foregroundStyle(Palette.sub).padding(.top, 4)
            HStack(spacing: 6) {
                ForEach(GlobalShortcut.keys, id: \.0) { pair in
                    Button(pair.1) { key = pair.0 }
                        .buttonStyle(ChipStyle(selected: key == pair.0))
                        .accessibilityLabel("按键 \(pair.1)")
                        .accessibilityAddTraits(key == pair.0 ? .isSelected : [])
                }
            }
            HStack(spacing: 8) {
                Text("改成 \(shortcutName(key, modifiers))").font(.ui(12)).foregroundStyle(Palette.sub)
                Spacer()
                ActionButton(title: "取消", face: .quiet, height: .small) {
                    resetShortcutChoice()
                    editingShortcut = false
                }
                ActionButton(title: "就用这个", face: .solid, height: .small) {
                    apply(key, modifiers, true)
                    editingShortcut = false
                }
            }
            .padding(.top, 6)
        }
        .padding(.vertical, 4)
        .groupedRow()
    }

    private func shortcutName(_ code: UInt32, _ modifiers: UInt32) -> String {
        var settings = Settings()
        settings.hotKeyCode = code
        settings.hotKeyModifiers = modifiers
        return GlobalShortcut.display(settings)
    }

    private func resetShortcutChoice() {
        key = store.library.settings.hotKeyCode
        modifiers = store.library.settings.hotKeyModifiers
    }

    /// 保存只在注册成功时写进设置，没写进去就是没成。
    private func apply(_ code: UInt32, _ modifiers: UInt32, _ enabled: Bool) {
        let attempted = shortcutName(code, modifiers)
        saveShortcut(code, modifiers, enabled)
        let saved = store.library.settings
        let ok = saved.hotKeyCode == code && saved.hotKeyModifiers == modifiers && saved.hotKeyEnabled == enabled
        rejectedShortcut = ok ? nil : attempted
        resetShortcutChoice()
    }

    // MARK: - 提醒与知识库

    @ViewBuilder
    private var remindersPage: some View {
        SettingsHeading("到点提醒")
        remindersGroup
        Text(store.notificationStatus)
            .font(.ui(12)).foregroundStyle(Palette.sub)
            .textSelection(.enabled)
            .padding(.top, 6)
            .padding(.horizontal, 4)

        SettingsHeading("写进知识库的摘录", "Obsidian 或 Basic Memory")
        excerptGroup
    }

    private var remindersGroup: some View {
        let settings = store.library.settings
        let rings = settings.localNotifications && (settings.serverId == nil || settings.isPrimary == true)
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                LineIcon(.mac, size: 20).foregroundStyle(Palette.teal)
                SettingsLabel("这台 Mac 会响", "手机可以同时响，互不影响")
                Toggle("", isOn: Binding(get: { rings }, set: setRings))
                    .toggleStyle(.paperSwitch)
                    .labelsHidden()
                    .accessibilityLabel("这台 Mac 会响")
                    .disabled(settings.serverId != nil && store.api == nil)
            }
            .groupedRow(first: true)

            HStack(spacing: 12) {
                LineIcon(.bell, size: 20).foregroundStyle(Palette.teal)
                SettingsLabel("系统通知", systemAllowed == true ? "已经允许" : "还没允许，到点只在浮标里显示")
                if systemAllowed == true {
                    LineIcon(.tick, size: 18, weight: 2.2).foregroundStyle(Palette.teal)
                } else {
                    ActionButton(title: "去打开", height: .small) { allowNotifications() }
                }
            }
            .groupedRow()
        }
        .rowGroup()
    }

    private func setRings(_ on: Bool) {
        Task {
            if store.api != nil {
                await store.setPrimaryReminder(on)
            } else if on {
                await store.enableNotifications()
            } else {
                store.updateSettings { $0.localNotifications = false }
                await store.refreshNotifications()
            }
        }
    }

    private func allowNotifications() {
        Task {
            await store.enableNotifications()
            await readAuthorization()
            // 以前拒绝过就不会再弹窗，只能去系统设置。
            if systemAllowed == false,
               let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    private func readAuthorization() async {
        // 隔离资料库和没有包标识的进程取不到系统通知中心。
        guard !store.isolated, !store.fixture, Bundle.main.bundleIdentifier != nil else { return }
        let status = await SystemNotifications(center: .current()).authorization()
        systemAllowed = status == .authorized || status == .provisional
    }

    private var excerptGroup: some View {
        VStack(spacing: 0) {
            if store.library.excerpts.isEmpty {
                SettingsLabel("还没有写过摘录", "在「索问」回答或对话里点「精选」，核对差异后写进知识库。")
                    .groupedRow(first: true)
            }
            ForEach(Array(store.library.excerpts.enumerated()), id: \.element.id) { index, item in
                excerptRow(item).groupedRow(first: index == 0)
            }
        }
        .rowGroup()
    }

    private func excerptRow(_ item: Excerpt) -> some View {
        let changed = item.status == "needs_preview" || item.writeStatus == "conflict"
        let failed = item.writeStatus == "failed" || item.status == "failed" || item.status == "partial"
        let status = item.status == "needs_preview" ? "待核对差异" : item.writeStatus == "conflict" ? "那边改过了"
            : failed ? "写入没成功" : excerptStatus(item.status)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.text).font(.ui(13.5, .medium)).lineLimit(1)
                Text([item.target.label, item.destination].compactMap { $0 }.joined(separator: "  "))
                    .font(.ui(12)).foregroundStyle(Palette.sub).lineLimit(1)
                if let error = item.error { FailureLabel(error, size: 12) }
            }
            Spacer(minLength: 8)
            if changed || failed {
                FailureLabel(status, size: 12)
                    .fixedSize()
            } else {
                Text(status).font(.ui(12)).foregroundStyle(Palette.sub)
            }
            if item.status == "needs_preview" {
                ActionButton(title: "对照看看", face: .plain, height: .small) { store.excerptDraft = item }
            } else if item.writeStatus == "failed" || item.status == "failed" {
                ActionButton(title: "再试一次", face: .plain, height: .small) { Task { await store.retryExcerpt(item) } }
            }
            if item.status != "withdrawing", item.status == "synced" || ["written", "conflict"].contains(item.writeStatus ?? "") {
                ActionButton(title: "撤回…", face: .quiet, height: .small) { excerptToWithdraw = item }
                    .disabled(store.api == nil)
            }
        }
    }

    private func excerptStatus(_ status: String?) -> String {
        switch status {
        case "synced": "已写入"
        case "writing": "正在写入"
        case "withdrawing": "正在撤回"
        case "withdrawn": "已撤回"
        default: "待同步"
        }
    }

    // MARK: - 其他

    private func refreshAccountInBackground() async {
        guard !store.fixture, !refreshingAccount, isAccountSpace, isPaired else { return }
        refreshingAccount = true
        defer { refreshingAccount = false }
        _ = try? await store.refreshAccount()
    }

    private func beginSignOut() {
        signOutFailure = nil
        let result = Result { try session.pendingUploadSummary() }
        signOutDialog = SignOutDialogState.resolve(summaryResult: result)
    }

    private func performDeleteSignOut() {
        guard !signOutWorking, !exporting, session.store === store else { return }
        signOutWorking = true
        signOutFailure = nil
        let space = session.activeSpace
        Task {
            defer { signOutWorking = false }
            do {
                try await session.deleteSpace(space, confirmPendingUploads: false)
                signOutDialog = nil
            } catch {
                signOutFailure = error.localizedDescription
            }
        }
    }

    private func performDeactivateSignOut() {
        guard !signOutWorking, !exporting, session.store === store else { return }
        signOutWorking = true
        signOutFailure = nil
        Task {
            defer { signOutWorking = false }
            do {
                try await session.deactivateCurrentSpace(clearCredentials: true)
                signOutDialog = nil
            } catch {
                signOutFailure = error.localizedDescription
            }
        }
    }

    private func waitAndSyncBeforeSignOut() {
        guard !signOutWorking, !exporting, session.store === store else { return }
        signOutWorking = true
        signOutFailure = nil
        Task {
            defer { signOutWorking = false }
            // 若后台同步正在进行，先等它结束，再尝试补发一次并重算未传数量。
            var waited = 0
            while store.syncing && waited < 50 {
                try? await Task.sleep(for: .milliseconds(100))
                waited += 1
            }
            if !store.syncing {
                await store.sync()
            }
            guard session.store === store else { return }
            let result = Result { try session.pendingUploadSummary() }
            let fallback = failedOperations.first?.error ?? store.syncStatus
            signOutDialog = SignOutDialogState.afterWaitSync(summaryResult: result, fallbackReason: fallback)
        }
    }

    private func openPrivacyPolicy(server: String? = nil) {
        let trimmed = server?.trimmingCharacters(in: .whitespacesAndNewlines)
        privacyServerURL = (trimmed?.isEmpty ?? true) ? nil : trimmed
        showPrivacyPolicy = true
    }

    private func resolvedPrivacyWebURL() -> URL? {
        if let privacyServerURL, let url = AccountPrivacyPolicy.webURL(for: privacyServerURL) {
            return url
        }
        let configuredServer = store.library.settings.server.trimmingCharacters(in: .whitespacesAndNewlines)
        if configuredServer != Settings.localServer || store.everPaired,
           let url = AccountPrivacyPolicy.webURL(for: configuredServer) {
            return url
        }
        if let hosted = HostedServiceConfig.resolvedServerURL() {
            return AccountPrivacyPolicy.webURL(for: hosted)
        }
        return nil
    }

    private func beginDeleteAccount() {
        guard isAccountSpace && isPaired else { return }
        deleteExportMessage = nil
        deleteFlow = AccountDeleteFlow(boundEmail: store.accountInfo?.email)
    }

    @ViewBuilder
    private var accountDeleteDialogView: some View {
        let binding = Binding<AccountDeleteFlow>(
            get: { deleteFlow ?? AccountDeleteFlow(boundEmail: store.accountInfo?.email) },
            set: { deleteFlow = $0 }
        )
        AccountDeleteDialog(
            flow: binding,
            exporting: exporting,
            canExport: store.api != nil,
            exportMessage: deleteExportMessage,
            onExport: {
                deleteExportMessage = nil
                exportLibrary { result in
                    switch result {
                    case .success(let filename):
                        deleteExportMessage = "已导出到「\(filename)」。"
                    case .failure(let error):
                        deleteExportMessage = "导出失败。\(error.localizedDescription)"
                    }
                }
            },
            onCancel: { dismissDialog() },
            onConfirm: { performDeleteAccount() }
        )
        .environment(\.cursorRectsSuspended, false)
    }

    private func performDeleteAccount() {
        guard !exporting, session.store === store, var flow = deleteFlow, flow.canSubmit else { return }
        flow.deleting = true
        flow.error = nil
        deleteFlow = flow
        let confirm = flow.confirmText
        let email = flow.emailToSend
        Task {
            do {
                _ = try await session.deleteCurrentAccount(confirm: confirm, email: email)
                deleteFlow = nil
                deleteExportMessage = nil
                session.store.notice = "账号已注销，数据已清除"
                session.store.showSettingsOverlay = false
            } catch {
                guard var current = deleteFlow else { return }
                current.deleting = false
                current.error = current.mapError(error)
                deleteFlow = current
            }
        }
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) { return "~" + path.dropFirst(home.count) }
        return path
    }

    private func exportLibrary(onFinished: ((Result<String, Error>) -> Void)? = nil) {
        guard !exporting, session.store === store, let api = store.api else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "浮标资料.zip"
        panel.message = "导出服务器已收到的资料，可导入自托管版。未同步的本机内容仍留在这台 Mac。"
        guard let window = NSApp.keyWindow else { return }
        exporting = true
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let destination = panel.url, session.store === store,
                  store.api?.token == api.token, store.api?.base == api.base else { exporting = false; return }
            Task {
                defer { exporting = false }
                do {
                    try await api.export(to: destination)
                    store.notice = "资料已导出到「\(destination.lastPathComponent)」。"
                    onFinished?(.success(destination.lastPathComponent))
                } catch {
                    let safeError = SecretRedaction.sanitizeError(error, secrets: [api.token])
                    store.notice = "导出失败。\(safeError.localizedDescription)"
                    onFinished?(.failure(safeError))
                }
            }
        }
    }
}

typealias SettingsView = SettingsOverlayView

// MARK: - 设置里的共用部件

struct SettingsHeading: View {
    let title: String
    var note: String?

    init(_ title: String, _ note: String? = nil) {
        self.title = title
        self.note = note
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.ui(14, .semibold)).foregroundStyle(Palette.teal).accessibilityAddTraits(.isHeader)
            if let note { Text(note).font(.ui(12)).foregroundStyle(Palette.sub) }
        }
        .padding(.top, 20)
        .padding(.bottom, 8)
    }
}

/// 一行的标题和说明，占满剩余宽度。
struct SettingsLabel: View {
    let title: String
    let detail: String

    init(_ title: String, _ detail: String = "") {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.ui(13.5, .medium)).lineLimit(2)
            if !detail.isEmpty {
                Text(detail).font(.ui(12)).foregroundStyle(Palette.sub)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 输入框。`raised` 用在浅灰分组里。出错时红色描边，调用方同时给出文字。
struct SettingsField: View {
    let prompt: String
    @Binding var text: String
    var secure = false
    var raised = false
    var invalid = false
    var lines: ClosedRange<Int>?
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Group {
            if secure {
                SecureField(prompt, text: $text)
            } else if let lines {
                TextField(prompt, text: $text, axis: .vertical).lineLimit(lines)
            } else {
                TextField(prompt, text: $text)
            }
        }
        .textFieldStyle(.plain)
        .font(.writing(13.5))
        .foregroundStyle(Palette.ink)
        .focused($focused)
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(raised ? Palette.raised : Palette.field, in: shape)
        .overlay {
            if focused {
                shape.stroke(Palette.teal, lineWidth: 2).allowsHitTesting(false)
            } else if invalid {
                shape.strokeBorder(Palette.rust, lineWidth: 1.5).allowsHitTesting(false)
            }
        }
    }
}

struct SettingsDialog<Buttons: View>: View {
    let title: String
    var titleColor: Color = Palette.ink
    let message: String
    var error: String?
    var width: CGFloat = 360
    @ViewBuilder var buttons: () -> Buttons

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.ui(18, .semibold))
                .foregroundStyle(titleColor)
                .accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .vertical) {
                detail
                ScrollView { detail.paperScrollbars() }
                    .frame(maxHeight: 300)
            }
            HStack(spacing: 8) {
                Spacer()
                buttons()
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .frame(width: width)
        .background(Palette.paper, in: shape)
        .overlay(shape.strokeBorder(Palette.stroke, lineWidth: 1))
        .shadow(color: Palette.shadow, radius: 24, y: 12)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .environment(\.cursorRectsSuspended, false)
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(message).font(.ui(13.5)).foregroundStyle(Palette.body)
                .fixedSize(horizontal: false, vertical: true)
            if let error, !error.isEmpty {
                FailureLabel(error, size: 12.5)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SettingsNavRow: View {
    enum Mark { case none, unsaved, warn }

    let tab: Store.SettingsTab
    let selected: Bool
    let mark: Mark
    let action: () -> Void
    @State private var hovered = false

    private var icon: Icon {
        switch tab {
        case .sync: .sync
        case .general: .gear
        case .judgment: .judge
        case .reminders: .bell
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: action) {
            HStack(spacing: 10) {
                LineIcon(icon, size: 17).foregroundStyle(Palette.teal)
                Text(tab.rawValue).font(.ui(13, selected ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength: 2)
                switch mark {
                case .unsaved:
                    Circle().fill(Palette.dueInk).frame(width: 7, height: 7).accessibilityLabel("未保存")
                case .warn:
                    LineIcon(.warn, size: 14, weight: 2).foregroundStyle(Palette.rust)
                        .accessibilityHidden(false).accessibilityLabel("需处理")
                case .none:
                    EmptyView()
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background {
                if selected {
                    shape.fill(Palette.raised).shadow(color: Palette.shadow.opacity(0.6), radius: 2, y: 1)
                } else if hovered {
                    shape.fill(Palette.hover)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .modifier(FocusRing(shape: shape))
        .onHover { hovered = $0 }
        .pointer()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 外观三选一。预览就是真的日夜两套海景。
private struct ThemeCard: View {
    let mode: ThemeMode
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        Button(action: action) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    switch mode {
                    case .system:
                        preview(night: false)
                        preview(night: true)
                    case .light: preview(night: false)
                    case .dark: preview(night: true)
                    }
                }
                .frame(height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .accessibilityHidden(true)
                HStack(spacing: 6) {
                    if selected { LineIcon(.tick, size: 14, weight: 2.6).foregroundStyle(Palette.teal) }
                    Text(mode.label).font(.ui(13, selected ? .semibold : .regular))
                }
                .frame(height: 30)
            }
            .padding(4)
            .frame(maxWidth: .infinity)
            .overlay(shape.strokeBorder(selected ? Palette.teal : Palette.stroke, lineWidth: selected ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .modifier(FocusRing(shape: shape))
        .pointer()
        .accessibilityLabel(mode.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func preview(night: Bool) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                SeaArtwork(config: SeaConfig(width: geo.size.width, height: 44, scale: 0.24, anchor: 78,
                                             night: night ? 1 : 0))
                VStack(alignment: .leading, spacing: 5) {
                    Capsule().fill(Palette.ink.opacity(0.8)).frame(width: geo.size.width * 0.6, height: 4)
                    Capsule().fill(Palette.sub.opacity(0.6)).frame(width: geo.size.width * 0.4, height: 4)
                }
                .padding(.horizontal, 10)
                .padding(.top, 9)
                .frame(width: geo.size.width, height: 32, alignment: .topLeading)
                .background(Palette.paper, in: UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8))
                .offset(y: 44)
            }
        }
        .environment(\.colorScheme, night ? .dark : .light)
        .clipped()
    }
}

private struct AccountDeleteDialog: View {
    @Binding var flow: AccountDeleteFlow
    let exporting: Bool
    let canExport: Bool
    let exportMessage: String?
    let onExport: () -> Void
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Text("彻底注销账号？")
                .font(.ui(18, .semibold))
                .foregroundStyle(Palette.rust)
                .accessibilityAddTraits(.isHeader)

            ViewThatFits(in: .vertical) {
                fields
                ScrollView { fields.paperScrollbars() }
                    .frame(maxHeight: 340)
            }

            HStack(spacing: 8) {
                Spacer()
                ActionButton(title: "取消", face: .quiet, action: onCancel)
                    .disabled(flow.deleting || exporting)
                    .accessibilityIdentifier("account-delete-cancel")
                ActionButton(title: flow.deleting ? "正在注销…" : "彻底注销", face: .dangerSolid, action: onConfirm)
                    .disabled(!flow.canSubmit || exporting)
                    .accessibilityIdentifier("account-delete-submit")
            }
            .padding(.top, 16)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .frame(width: 440)
        .background(Palette.paper, in: shape)
        .overlay(shape.strokeBorder(Palette.stroke, lineWidth: 1))
        .shadow(color: Palette.shadow, radius: 24, y: 12)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("account-delete-dialog")
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("确认后将立即清空服务器上的全部记录、附件与账号信息，同时清除这台 Mac 的本机空间，无法恢复。灾备备份最长保留 30 天，到期自动清除。")
                .font(.ui(13))
                .foregroundStyle(Palette.body)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)

            HStack(spacing: 10) {
                Text("可先导出服务器资料，未同步的本机内容也会删除")
                    .font(.ui(12))
                    .foregroundStyle(Palette.sub)
                    .lineLimit(2)
                Spacer(minLength: 8)
                ActionButton(title: exporting ? "导出中…" : "先导出资料…", face: .quiet, height: .small, action: onExport)
                    .disabled(exporting || flow.deleting || !canExport)
                    .accessibilityIdentifier("account-delete-export")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Palette.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.top, 14)

            if let exportMessage, !exportMessage.isEmpty {
                Text(exportMessage)
                    .font(.ui(12))
                    .foregroundStyle(Palette.sub)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }

            if let boundEmail = flow.normalizedBoundEmail {
                Text("输入当前邮箱核对（\(boundEmail)）")
                    .font(.ui(12.5, .semibold))
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
                SettingsField(prompt: boundEmail, text: $flow.emailText)
                    .disabled(flow.deleting || exporting)
                    .accessibilityLabel("输入当前邮箱核对")
                    .accessibilityIdentifier("account-delete-email")
                    .padding(.top, 5)
            }

            Text("输入「\(AccountDeleteFlow.confirmPhrase)」确认")
                .font(.ui(12.5, .semibold))
                .foregroundStyle(Palette.ink)
                .padding(.top, 12)
            SettingsField(prompt: AccountDeleteFlow.confirmPhrase, text: $flow.confirmText)
                .disabled(flow.deleting || exporting)
                .onSubmit {
                    if flow.canSubmit { onConfirm() }
                }
                .accessibilityLabel("输入注销账号确认")
                .accessibilityIdentifier("account-delete-confirm-input")
                .padding(.top, 5)

            if let error = flow.error, !error.isEmpty {
                FailureLabel(error, size: 12.5)
                    .padding(.top, 10)
                    .accessibilityIdentifier("account-delete-error")
            }

        }
    }
}

private struct PrivacyPolicyDialog: View {
    let webURL: URL?
    let onClose: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(AccountPrivacyPolicy.title)
                        .font(.ui(18, .semibold))
                        .foregroundStyle(Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text("生效日期 \(AccountPrivacyPolicy.effectiveDate)")
                        .font(.ui(12))
                        .foregroundStyle(Palette.sub)
                }
                Spacer()
                IconButton(icon: .close, help: "关闭 Esc", action: onClose)
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Rectangle().fill(Palette.line).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(AccountPrivacyPolicy.intro)
                        .font(.ui(13))
                        .foregroundStyle(Palette.body)
                        .fixedSize(horizontal: false, vertical: true)

                    ForEach(Array(AccountPrivacyPolicy.sections.enumerated()), id: \.offset) { _, section in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(section.title)
                                .font(.ui(13.5, .semibold))
                                .foregroundStyle(Palette.teal)
                            ForEach(Array(section.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                                Text(paragraph)
                                    .font(.ui(12.5))
                                    .foregroundStyle(Palette.body)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .paperScrollbars()
            }

            Rectangle().fill(Palette.line).frame(height: 1)

            HStack(spacing: 8) {
                if let webURL {
                    ActionButton(title: "在浏览器打开网页版", icon: .ext, face: .plain, height: .small) {
                        NSWorkspace.shared.open(webURL)
                    }
                    .padding(.leading, -11)
                    .accessibilityIdentifier("privacy-policy-open-web")
                }
                Spacer()
                ActionButton(title: "关闭", face: .solid, action: onClose)
                    .accessibilityIdentifier("privacy-policy-close")
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .frame(width: 560, height: 500)
        .background(Palette.paper, in: shape)
        .overlay(shape.strokeBorder(Palette.stroke, lineWidth: 1))
        .shadow(color: Palette.shadow, radius: 24, y: 12)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("privacy-policy-dialog")
    }
}
