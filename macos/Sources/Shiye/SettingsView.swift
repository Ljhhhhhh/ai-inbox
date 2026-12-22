import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsOverlayView: View {
    @ObservedObject var store: Store
    let saveShortcut: (UInt32, UInt32, Bool) -> Void
    @State private var server = Settings.localServer
    @State private var code = ""
    @State private var deviceName = "Mac"
    @State private var key: UInt32 = 49
    @State private var modifiers: UInt32 = 2048
    @State private var enabled = true
    @State private var editingShortcut = false
    @State private var showQueueDetails = false
    @State private var exporting = false
    @State private var excerptToWithdraw: Excerpt?
    @State private var confirmDisconnect = false
    @State private var judgmentHasUnsaved = false
    @State private var pendingLeaveAction: (() -> Void)?

    private var isPaired: Bool {
        store.credentials != nil && !store.authBlocked
    }

    private var failedOperations: [Intent] {
        store.library.failedIntents.filter { $0.action != .publish }
    }

    private var hasQueueItems: Bool {
        !store.library.intents.isEmpty || !failedOperations.isEmpty
    }

    private var hasSyncIssue: Bool {
        store.syncStatus != nil || !failedOperations.isEmpty || !store.library.intents.isEmpty
    }

    var body: some View {
        GeometryReader { geo in
            let sheetWidth = min(880, max(740, geo.size.width - 64))
            let sheetHeight = min(640, max(480, geo.size.height - 56))

            ZStack {
                Palette.veil
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { attemptClose() }

                HStack(spacing: 0) {
                    leftNav
                        .frame(width: 196)
                        .background(Palette.settingsNav)

                    Rectangle()
                        .fill(Palette.line.opacity(0.85))
                        .frame(width: 1)

                    VStack(spacing: 0) {
                        rightHeader
                        Rectangle().fill(Palette.line.opacity(0.6)).frame(height: 1)
                        rightContent
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.paper)
                }
                .frame(width: sheetWidth, height: sheetHeight)
                .background(Palette.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Palette.line, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: Color.black.opacity(0.22), radius: 42, y: 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onExitCommand { attemptClose() }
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
        .confirmationDialog(
            "断开这台 Mac 与个人服务器的连接？",
            isPresented: $confirmDisconnect,
            titleVisibility: .visible
        ) {
            Button("断开设备", role: .destructive) { store.disconnect() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("断开配对仅解绑这台 Mac，不会删除个人服务器上的历史记录与对话。")
        }
        .confirmationDialog(
            "判断与分类有未保存的修改",
            isPresented: Binding(get: { pendingLeaveAction != nil }, set: { if !$0 { pendingLeaveAction = nil } }),
            titleVisibility: .visible
        ) {
            Button("放弃修改", role: .destructive) {
                judgmentHasUnsaved = false
                let action = pendingLeaveAction
                pendingLeaveAction = nil
                action?()
            }
            Button("继续编辑", role: .cancel) { pendingLeaveAction = nil }
        } message: {
            Text("离开当前页将丢弃尚未保存的判断维度或分类修改。")
        }
        .onAppear {
            server = store.library.settings.server
            key = store.library.settings.hotKeyCode
            modifiers = store.library.settings.hotKeyModifiers
            enabled = store.library.settings.hotKeyEnabled
            if store.settingsExpandQueue || !failedOperations.isEmpty {
                showQueueDetails = true
            }
        }
        .task { await store.refreshNotifications() }
    }

    private func attemptClose() {
        attemptLeave { store.showSettingsOverlay = false }
    }

    private func attemptLeave(_ action: @escaping () -> Void) {
        if store.settingsTab == .judgment && judgmentHasUnsaved {
            pendingLeaveAction = action
        } else {
            action()
        }
    }

    // MARK: - Left Navigation Rail (196pt)

    private var leftNav: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                BrandMark(size: 16)
                Text("设置")
                    .font(Palette.title(17.5))
                    .tracking(1.2)
                    .foregroundStyle(Palette.green)
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .frame(height: 56)

            VStack(spacing: 4) {
                ForEach(Store.SettingsTab.allCases) { tab in
                    SettingsNavRow(
                        tab: tab,
                        selected: store.settingsTab == tab,
                        dotStyle: navDotStyle(for: tab)
                    ) {
                        guard store.settingsTab != tab else { return }
                        attemptLeave { store.settingsTab = tab }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)

            Spacer(minLength: 16)

            VStack(alignment: .leading, spacing: 3) {
                Text(isPaired ? "拾页 macOS · 已配对" : "拾页 macOS · 仅本机")
                    .font(Palette.sans(11))
                    .foregroundStyle(Palette.muted)
                if isPaired, let host = URL(string: store.library.settings.server)?.host {
                    Text(host)
                        .font(Palette.sans(10.5))
                        .foregroundStyle(Palette.muted.opacity(0.78))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 16)
        }
    }

    private func navDotStyle(for tab: Store.SettingsTab) -> SettingsNavRow.DotStyle {
        switch tab {
        case .sync:
            if hasSyncIssue { return .orange }
            if isPaired { return .green }
            return .none
        case .judgment:
            return judgmentHasUnsaved ? .orange : .none
        case .reminders:
            let hasExcerptIssue = store.library.excerpts.contains { $0.status == "needs_preview" || $0.writeStatus == "failed" || $0.status == "failed" }
            return hasExcerptIssue ? .orange : .none
        case .general:
            return .none
        }
    }

    // MARK: - Right Header (56pt)

    private var rightHeader: some View {
        HStack(spacing: 10) {
            Text(store.settingsTab.rawValue)
                .font(Palette.title(19))
                .foregroundStyle(Palette.green)
            Text(store.settingsTab.subtitle)
                .font(Palette.sans(12))
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
            Spacer(minLength: 12)
            Button { attemptClose() } label: {
                HStack(spacing: 5) {
                    Text("Esc")
                        .font(.system(size: 11, weight: .medium))
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(Palette.sidebar.opacity(0.6), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .pointer()
            .help("关闭设置 (Esc)")
        }
        .padding(.horizontal, 28)
        .frame(height: 56)
    }

    // MARK: - Right Content Body

    @ViewBuilder
    private var rightContent: some View {
        switch store.settingsTab {
        case .sync:
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if isPaired {
                        pairedServerCard
                    } else {
                        unpairedServerCard
                    }
                    queueAndStorageCard
                    if isPaired {
                        disconnectFooter
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .paperScrollbars()
            }
        case .general:
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    themePreviewCard
                    shortcutCard
                    dailyReviewCard
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .paperScrollbars()
            }
        case .judgment:
            JudgmentSettingsSection(store: store, hasUnsavedChanges: $judgmentHasUnsaved)
        case .reminders:
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    notificationsCard
                    excerptsCard
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .paperScrollbars()
            }
        }
    }

    // MARK: - Tab 1: Sync & Device

    private var pairedServerCard: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Palette.selected)
                        .frame(width: 40, height: 40)
                    Image(systemName: "server.rack")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Palette.green)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("个人服务器")
                            .font(Palette.sans(15).weight(.semibold))
                            .foregroundStyle(Palette.ink)
                        serverOnlinePill
                    }
                    HStack(spacing: 6) {
                        Text(store.library.settings.server)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("server-url")
                        Text("·")
                        if let last = store.library.settings.lastSync {
                            Text("上次同步 \(displayDate(last))")
                        } else {
                            Text("尚未完成首次同步")
                        }
                    }
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                }

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    compactButton(title: exporting ? "导出中…" : "导出资料…", icon: "arrow.down.circle", style: .bordered) {
                        exportLibrary()
                    }
                    .disabled(exporting || store.api == nil)

                    compactButton(title: store.syncing ? "同步中…" : "立即同步", icon: "arrow.clockwise", style: .primary) {
                        Task { await store.sync() }
                    }
                    .disabled(store.syncing)
                }
            }

            if let message = store.syncStatus {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.orange)
                        .padding(.top, 2)
                    Text(message)
                        .font(Palette.sans(12))
                        .foregroundStyle(Palette.rust)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Palette.warm, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.warmBorder, lineWidth: 1))
            }

            if let capabilities = store.capabilities {
                agentCapabilityGrid(capabilities)
            }
        }
        .padding(18)
        .background(cardBackground)
    }

    private var serverOnlinePill: some View {
        let healthy = store.syncStatus == nil
        return HStack(spacing: 5) {
            Circle()
                .fill(healthy ? Palette.green : Palette.orange)
                .frame(width: 6, height: 6)
            Text(healthy ? "在线 · 已同步" : "同步需处理")
                .font(Palette.sans(11).weight(.medium))
                .foregroundStyle(healthy ? Palette.green : Palette.rust)
        }
        .padding(.horizontal, 8)
        .frame(height: 20)
        .background(healthy ? Palette.selected : Palette.warm, in: Capsule())
    }

    private func agentCapabilityGrid(_ cap: ServerCapabilities) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(cap.aiAvailable ? Palette.green : Palette.orange)
                    Text(cap.aiAvailable ? "智能体已就绪" : "智能体当前不可用")
                        .font(Palette.sans(12.5).weight(.semibold))
                        .foregroundStyle(cap.aiAvailable ? Palette.green : Palette.rust)
                }
                Spacer()
                if let provider = cap.aiProvider, !provider.isEmpty {
                    Text(provider)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Palette.muted)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(Palette.sidebar, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
            }

            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("提炼与问答模型")
                        .font(Palette.sans(11))
                        .foregroundStyle(Palette.muted)
                    Text(cap.aiModel ?? (cap.aiAvailable ? "默认模型" : "未配置"))
                        .font(Palette.sans(12.5).weight(.semibold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Rectangle().fill(Palette.line.opacity(0.75)).frame(width: 1, height: 28)

                VStack(alignment: .leading, spacing: 3) {
                    Text("模型供应方")
                        .font(Palette.sans(11))
                        .foregroundStyle(Palette.muted)
                    Text(cap.aiInferenceLocation ?? "个人服务器")
                        .font(Palette.sans(12.5).weight(.semibold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                }
                .frame(width: 110, alignment: .leading)

                Rectangle().fill(Palette.line.opacity(0.75)).frame(width: 1, height: 28)

                VStack(alignment: .leading, spacing: 3) {
                    Text("服务端状态")
                        .font(Palette.sans(11))
                        .foregroundStyle(Palette.muted)
                    Text(cap.aiAvailable ? "自动提炼开启" : (cap.aiReason ?? "已暂停"))
                        .font(Palette.sans(12.5).weight(.semibold))
                        .foregroundStyle(cap.aiAvailable ? Palette.green : Palette.rust)
                        .lineLimit(1)
                }
                .frame(width: 108, alignment: .leading)
            }

            if let dataSent = cap.aiDataSent, !dataSent.isEmpty {
                Rectangle().fill(Palette.line.opacity(0.55)).frame(height: 1)
                HStack(alignment: .top, spacing: 8) {
                    Text("读取边界")
                        .font(Palette.sans(11.5).weight(.medium))
                        .foregroundStyle(Palette.muted)
                    Text(dataSent)
                        .font(Palette.sans(12))
                        .foregroundStyle(Palette.ink)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.line.opacity(0.85), lineWidth: 1))
    }

    private var unpairedServerCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("连接个人服务器")
                        .font(Palette.title(18))
                        .foregroundStyle(Palette.green)
                    Text(store.authBlocked
                         ? "当前设备会话已失效，请使用新的一次性配对码重新连接；本机离线记录已完整保留。"
                         : "在服务器生成一次性配对码，完成后自动同步本机队列。本机测试默认使用 127.0.0.1:18741。")
                        .font(Palette.sans(12))
                        .foregroundStyle(store.authBlocked ? Palette.rust : Palette.muted)
                }
                Spacer()
                Text("本机离线记录完整保留")
                    .font(Palette.sans(11))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Palette.sidebar, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("服务器地址").font(Palette.sans(11)).foregroundStyle(Palette.muted)
                    TextField("https://example.com", text: $server)
                        .textFieldStyle(.roundedBorder)
                        .disabled(store.credentials != nil && !store.authBlocked)
                        .accessibilityIdentifier("server-url")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("设备名称").font(Palette.sans(11)).foregroundStyle(Palette.muted)
                    TextField("这台 Mac", text: $deviceName)
                        .textFieldStyle(.roundedBorder)
                }
                .frame(width: 108)

                VStack(alignment: .leading, spacing: 4) {
                    Text("一次性配对码").font(Palette.sans(11)).foregroundStyle(Palette.muted)
                    SecureField("例如 ABCD-1234", text: $code)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("pairing-code")
                }
                .frame(width: 148)

                compactButton(title: store.syncing ? "配对中…" : "配对此 Mac", style: .primary) {
                    let submitted = code
                    code = ""
                    Task { await store.pair(server: server, code: submitted, deviceName: deviceName) }
                }
                .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.syncing)
            }
        }
        .padding(18)
        .background(cardBackground)
    }

    private var queueAndStorageCard: some View {
        let entryCount = store.pendingEntries.count
        let opCount = store.library.intents.count
        let failedCount = failedOperations.count
        let hasWarning = opCount > 0 || failedCount > 0

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: hasWarning ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(hasWarning ? Palette.orange : Palette.green)

                if failedCount > 0 {
                    Text("离线队列：\(failedCount) 项需处理，\(opCount) 项待同步")
                        .font(Palette.sans(13).weight(.semibold))
                        .foregroundStyle(Palette.rust)
                } else if opCount > 0 {
                    let summary = entryCount > 0 && entryCount != opCount
                        ? "\(entryCount) 条记录 · \(opCount) 项操作待传"
                        : "\(opCount) 项操作待传"
                    Text("离线队列：\(summary)")
                        .font(Palette.sans(13).weight(.semibold))
                        .foregroundStyle(Palette.rust)
                } else {
                    Text("离线队列：0 项待传")
                        .font(Palette.sans(13.5).weight(.semibold))
                        .foregroundStyle(Palette.ink)
                }

                Spacer(minLength: 8)

                if hasQueueItems {
                    Button(showQueueDetails ? "收起明细" : "查看明细") {
                        withAnimation(.easeInOut(duration: 0.16)) { showQueueDetails.toggle() }
                    }
                    .buttonStyle(.plain)
                    .font(Palette.sans(12).weight(.medium))
                    .foregroundStyle(Palette.rust)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .pointer()

                    if !failedOperations.isEmpty {
                        Button {
                            for op in failedOperations where !(op.action == .upsert && op.previous == nil) {
                                store.retryHeld(op.id)
                            }
                            Task { await store.sync() }
                        } label: {
                            Text("全部重试")
                                .font(Palette.sans(11.5).weight(.semibold))
                                .foregroundStyle(Palette.onGreen)
                                .padding(.horizontal, 9)
                                .frame(height: 24)
                                .background(Palette.orange, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .pointer()
                    }
                } else {
                    Text("离线收录暂存本机，恢复连接后自动同步")
                        .font(Palette.sans(12))
                        .foregroundStyle(Palette.muted)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(hasWarning ? Palette.warm : .clear)

            if showQueueDetails && hasQueueItems {
                Rectangle().fill(Palette.line.opacity(0.6)).frame(height: 1)
                offlineQueueList
            }

            Rectangle().fill(Palette.line.opacity(0.6)).frame(height: 1)

            HStack(spacing: 10) {
                Image(systemName: "folder")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Palette.muted)
                Text("本机目录")
                    .font(Palette.sans(13).weight(.medium))
                    .foregroundStyle(Palette.ink)
                Text(abbreviatedPath(store.directory.path))
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                compactButton(title: "在访达中显示", style: .bordered) {
                    NSWorkspace.shared.activateFileViewerSelecting([store.directory])
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
        }
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var offlineQueueList: some View {
        let entryIds = Set(store.pendingEntries.map(\.id))
        let orphanIntents = store.library.intents.filter { !entryIds.contains($0.entryId) }
        return VStack(alignment: .leading, spacing: 9) {
            ForEach(store.pendingEntries) { entry in
                let ops = store.library.intents.filter { $0.entryId == entry.id }
                let opSummary = ops.map(\.action.label).joined(separator: " · ")
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "arrow.up.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title).font(Palette.sans(12.5)).foregroundStyle(Palette.ink).lineLimit(1)
                        if !ops.isEmpty {
                            Text("\(ops.count) 项操作：\(opSummary)").font(Palette.sans(11)).foregroundStyle(Palette.muted)
                        }
                    }
                    Spacer()
                    Button("打开") { store.open(entry.id) }
                        .buttonStyle(.plain)
                        .font(Palette.sans(12).weight(.medium))
                        .foregroundStyle(Palette.green)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                        .pointer()
                }
            }
            ForEach(orphanIntents) { intent in
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up.circle").font(.system(size: 12)).foregroundStyle(Palette.muted)
                    Text("独立操作：\(intent.action.label)").font(Palette.sans(12)).foregroundStyle(Palette.muted)
                    Spacer()
                }
            }
            ForEach(failedOperations) { operation in
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.orange)
                    Text(operation.error ?? "操作待处理")
                        .font(Palette.sans(12))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(2)
                    Spacer()
                    if operation.action == .upsert && operation.previous == nil {
                        compactButton(title: "查看本机原文", style: .bordered) { store.open(operation.entryId) }
                    } else {
                        compactButton(title: "重试", style: .bordered) { store.retryHeld(operation.id) }
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Palette.paper.opacity(0.6))
    }

    private var disconnectFooter: some View {
        HStack(spacing: 12) {
            Text("断开配对仅解绑这台 Mac，不会删除服务器上的历史记录与对话。")
                .font(Palette.sans(12))
                .foregroundStyle(Palette.muted)
            Spacer(minLength: 10)
            Button {
                confirmDisconnect = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "link.badge.minus")
                        .font(.system(size: 11.5))
                    Text("断开设备…")
                        .font(Palette.sans(12).weight(.medium))
                }
                .foregroundStyle(Palette.rust)
                .padding(.horizontal, 11)
                .frame(height: 28)
                .background(Palette.warm, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.warmBorder, lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .pointer(disabled: store.syncing)
        }
        .padding(.horizontal, 4)
        .padding(.top, 10)
    }

    // MARK: - Tab 2: General & Capture

    private var themePreviewCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("外观主题")
                    .font(Palette.sans(14).weight(.semibold))
                    .foregroundStyle(Palette.ink)
                Text("主窗口、索问与随手记浮窗同步切换")
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
            }

            HStack(spacing: 12) {
                ForEach(ThemeMode.allCases, id: \.self) { mode in
                    ThemeVisualCard(
                        mode: mode,
                        selected: store.library.settings.resolvedThemeMode == mode
                    ) {
                        store.updateSettings { $0.themeMode = mode }
                        NSApp.appearance = mode.nsAppearance
                    }
                }
            }
        }
        .padding(18)
        .background(cardBackground)
    }

    private var shortcutCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("全局随手记快捷键")
                        .font(Palette.sans(14).weight(.semibold))
                        .foregroundStyle(Palette.ink)
                    Text(store.hotKeyStatus.isEmpty ? "在任意应用呼出记事浮窗" : store.hotKeyStatus)
                        .font(Palette.sans(12))
                        .foregroundStyle(Palette.muted)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { enabled },
                    set: { next in
                        enabled = next
                        saveShortcut(key, modifiers, next)
                    }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .accessibilityLabel("启用全局快捷键")
                .pointer()
            }

            HStack(spacing: 10) {
                Text(GlobalShortcut.display(store.library.settings))
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(enabled ? Palette.green : Palette.muted)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Palette.selected, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                Text("当前组合键")
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
                Spacer()
                Button(editingShortcut ? "收起改键" : "更改快捷键") {
                    withAnimation(.easeInOut(duration: 0.16)) { editingShortcut.toggle() }
                }
                .buttonStyle(.plain)
                .font(Palette.sans(12).weight(.medium))
                .foregroundStyle(enabled ? Palette.green : Palette.muted)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .pointer(disabled: !enabled)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Palette.paper, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Palette.line.opacity(0.8), lineWidth: 1))

            if editingShortcut {
                HStack(spacing: 10) {
                    Picker("修饰键", selection: $modifiers) {
                        ForEach(GlobalShortcut.modifiers, id: \.0) { pair in Text(pair.1).tag(pair.0) }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: 170)
                    .pointer()

                    Picker("按键", selection: $key) {
                        ForEach(GlobalShortcut.keys, id: \.0) { pair in Text(pair.1).tag(pair.0) }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: 140)
                    .pointer()

                    Spacer()

                    compactButton(title: "取消", style: .subtle) {
                        key = store.library.settings.hotKeyCode
                        modifiers = store.library.settings.hotKeyModifiers
                        withAnimation(.easeInOut(duration: 0.16)) { editingShortcut = false }
                    }

                    compactButton(title: "应用快捷键", style: .primary) {
                        saveShortcut(key, modifiers, enabled)
                        withAnimation(.easeInOut(duration: 0.16)) { editingShortcut = false }
                    }
                }
                .disabled(!enabled)
            }
        }
        .padding(18)
        .background(cardBackground)
    }

    private var dailyReviewCard: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("显示每日回顾")
                    .font(Palette.sans(14).weight(.semibold))
                    .foregroundStyle(Palette.ink)
                Text("每天首次打开拾页时展示今日回顾")
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { store.library.settings.showReview },
                set: { value in store.updateSettings { $0.showReview = value } }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .accessibilityLabel("显示每日回顾")
            .pointer()
        }
        .padding(18)
        .background(cardBackground)
    }

    // MARK: - Tab 4: Reminders & Knowledge Base

    private var notificationsCard: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Mac 系统通知")
                    .font(Palette.sans(14).weight(.semibold))
                    .foregroundStyle(Palette.ink)
                Text(store.notificationStatus)
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 10)
            HStack(spacing: 8) {
                if store.api != nil {
                    if store.library.settings.isPrimary == true {
                        HStack(spacing: 5) {
                            Image(systemName: "bell.badge")
                                .font(.system(size: 11.5))
                            Text("当前为主提醒设备")
                                .font(Palette.sans(12).weight(.medium))
                        }
                        .foregroundStyle(Palette.green)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Palette.selected, in: Capsule())
                    } else {
                        compactButton(title: "设为主提醒设备", style: .subtle) {
                            Task { await store.setPrimaryReminder() }
                        }
                    }
                }

                compactButton(title: "启用系统通知", style: .bordered) {
                    Task { await store.enableNotifications() }
                }
            }
        }
        .padding(18)
        .background(cardBackground)
    }

    private var excerptsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("精选同步记录")
                    .font(Palette.sans(14).weight(.semibold))
                    .foregroundStyle(Palette.ink)
                Spacer()
                Text("Obsidian / Basic Memory")
                    .font(Palette.sans(11.5))
                    .foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Rectangle().fill(Palette.line.opacity(0.6)).frame(height: 1)

            if store.library.excerpts.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bookmark")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(Palette.muted.opacity(0.75))
                    Text("暂无已确认的摘录")
                        .font(Palette.sans(13).weight(.medium))
                        .foregroundStyle(Palette.ink)
                    Text("在「索问」回答或本条对话中点击「精选」，审核差异后即可同步到外部知识库。")
                        .font(Palette.sans(12))
                        .foregroundStyle(Palette.muted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .padding(.horizontal, 24)
            } else {
                ForEach(Array(store.library.excerpts.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        Rectangle().fill(Palette.line.opacity(0.55)).frame(height: 1).padding(.horizontal, 18)
                    }
                    HStack(alignment: .center, spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 7) {
                                Text(item.destination ?? item.text)
                                    .font(Palette.sans(13).weight(.semibold))
                                    .foregroundStyle(Palette.ink)
                                    .lineLimit(1)
                                excerptBadge(item)
                            }
                            if item.destination != nil {
                                Text(item.text)
                                    .font(Palette.sans(11.5))
                                    .foregroundStyle(Palette.muted)
                                    .lineLimit(1)
                            }
                            if let error = item.error {
                                Text(error)
                                    .font(Palette.sans(11.5))
                                    .foregroundStyle(Palette.rust)
                            }
                        }

                        Spacer(minLength: 8)

                        HStack(spacing: 6) {
                            if item.status == "needs_preview" {
                                compactButton(title: "核对差异", style: .bordered) { store.excerptDraft = item }
                            } else if item.writeStatus == "failed" || item.status == "failed" {
                                compactButton(title: "重试写入", style: .bordered) { Task { await store.retryExcerpt(item) } }
                            }
                            if item.status != "withdrawing",
                               item.status == "synced" || ["written", "conflict"].contains(item.writeStatus ?? "") {
                                compactButton(title: "撤回副本…", style: .subtle) { excerptToWithdraw = item }
                                    .disabled(store.api == nil)
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 13)
                }
            }
        }
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func excerptBadge(_ item: Excerpt) -> some View {
        let isWarn = item.status == "needs_preview" || item.status == "failed" || item.writeStatus == "failed" || item.writeStatus == "conflict"
        return Text("\(item.target.label) · \(excerptStatus(item.status))")
            .font(Palette.sans(10.5).weight(.medium))
            .foregroundStyle(isWarn ? Palette.rust : Palette.green)
            .padding(.horizontal, 7)
            .frame(height: 19)
            .background(isWarn ? Palette.warm : Palette.selected, in: Capsule())
    }

    // MARK: - Helpers

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Palette.elevated)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Palette.line.opacity(0.9), lineWidth: 1)
            )
    }

    private enum CompactButtonStyle { case primary, bordered, subtle }

    private func compactButton(
        title: String,
        icon: String? = nil,
        style: CompactButtonStyle,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .medium))
                }
                Text(title)
                    .font(Palette.sans(12).weight(style == .primary ? .semibold : .medium))
            }
            .foregroundStyle(style == .primary ? Palette.onGreen : style == .bordered ? Palette.green : Palette.muted)
            .padding(.horizontal, 11)
            .frame(height: 29)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(style == .primary ? Palette.green : style == .bordered ? Palette.paper : .clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(style == .primary ? .clear : Palette.line, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .pointer()
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) { return "~" + path.dropFirst(home.count) }
        return path
    }

    private func exportLibrary() {
        guard let api = store.api else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "拾页资料.zip"
        panel.message = "导出服务器上的条目、对话、原文快照和附件。"
        guard let window = NSApp.keyWindow else { return }
        exporting = true
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let destination = panel.url else { exporting = false; return }
            Task {
                defer { exporting = false }
                do {
                    try await api.export(to: destination)
                    store.notice = "资料已导出到「\(destination.lastPathComponent)」。"
                } catch { store.notice = "导出失败。\(error.localizedDescription)" }
            }
        }
    }

    private func excerptStatus(_ status: String?) -> String {
        switch status {
        case "synced": "已写入"
        case "writing": "正在写入"
        case "withdrawing": "正在撤回"
        case "needs_preview": "待核对差异"
        case "failed", "partial": "写入待处理"
        case "withdrawn": "已撤回"
        default: "待同步"
        }
    }
}

typealias SettingsView = SettingsOverlayView

// MARK: - Settings Nav Row & Visual Theme Preview Card

private struct SettingsNavRow: View {
    enum DotStyle { case none, green, orange }

    let tab: Store.SettingsTab
    let selected: Bool
    let dotStyle: DotStyle
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if selected {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Palette.orange)
                        .frame(width: 3, height: 16)
                } else {
                    Spacer().frame(width: 3)
                }
                Image(systemName: tab.icon)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected || hovered ? Palette.green : Palette.muted)
                    .frame(width: 16)
                Text(tab.rawValue)
                    .font(Palette.sans(13).weight(selected ? .semibold : .medium))
                    .foregroundStyle(selected || hovered ? Palette.green : Palette.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                switch dotStyle {
                case .green:
                    ZStack {
                        Circle().fill(Palette.dotHalo).frame(width: 12, height: 12)
                        Circle().fill(Palette.green).frame(width: 6, height: 6)
                    }
                case .orange:
                    Circle().fill(Palette.orange).frame(width: 6.5, height: 6.5)
                case .none:
                    EmptyView()
                }
            }
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Palette.elevated : (hovered ? Palette.sidebarHover : .clear))
                    .shadow(color: selected ? Color.black.opacity(0.06) : .clear, radius: 3, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(selected ? Palette.line : .clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointer()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ThemeVisualCard: View {
    let mode: ThemeMode
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    private var title: String {
        switch mode {
        case .system: "跟随系统"
        case .light: "日间宣纸"
        case .dark: "暗夜松墨"
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                previewGraphic
                    .frame(height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Palette.line, lineWidth: 1)
                    )

                HStack(spacing: 4) {
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Palette.green)
                    }
                    Text(title)
                        .font(Palette.sans(12).weight(selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Palette.green : Palette.muted)
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(selected ? Palette.selected.opacity(0.65) : hovered ? Palette.paper : Palette.paper.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(selected ? Palette.green : Palette.line, lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointer()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var previewGraphic: some View {
        switch mode {
        case .system:
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(Color(red: 20/255, green: 62/255, blue: 53/255)).frame(width: 24, height: 4)
                    RoundedRectangle(cornerRadius: 1.5).fill(Color(red: 207/255, green: 218/255, blue: 208/255)).frame(width: 34, height: 3)
                    Spacer()
                }
                .padding(7)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(Color(red: 252/255, green: 251/255, blue: 246/255))

                VStack(alignment: .leading, spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(Color(red: 140/255, green: 197/255, blue: 179/255)).frame(width: 24, height: 4)
                    RoundedRectangle(cornerRadius: 1.5).fill(Color(red: 42/255, green: 59/255, blue: 53/255)).frame(width: 34, height: 3)
                    Spacer()
                }
                .padding(7)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(Color(red: 17/255, green: 24/255, blue: 22/255))
            }
        case .light:
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    RoundedRectangle(cornerRadius: 2).fill(Color(red: 20/255, green: 62/255, blue: 53/255)).frame(width: 34, height: 4)
                    Spacer()
                    RoundedRectangle(cornerRadius: 2).fill(Color(red: 218/255, green: 83/255, blue: 43/255)).frame(width: 12, height: 4)
                }
                RoundedRectangle(cornerRadius: 2).fill(Color(red: 207/255, green: 218/255, blue: 208/255)).frame(width: 68, height: 3.5)
                RoundedRectangle(cornerRadius: 2).fill(Color(red: 227/255, green: 238/255, blue: 230/255)).frame(width: 48, height: 3.5)
                Spacer()
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Color(red: 252/255, green: 251/255, blue: 246/255))
        case .dark:
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    RoundedRectangle(cornerRadius: 2).fill(Color(red: 140/255, green: 197/255, blue: 179/255)).frame(width: 34, height: 4)
                    Spacer()
                    RoundedRectangle(cornerRadius: 2).fill(Color(red: 235/255, green: 111/255, blue: 73/255)).frame(width: 12, height: 4)
                }
                RoundedRectangle(cornerRadius: 2).fill(Color(red: 42/255, green: 59/255, blue: 53/255)).frame(width: 68, height: 3.5)
                RoundedRectangle(cornerRadius: 2).fill(Color(red: 27/255, green: 40/255, blue: 36/255)).frame(width: 48, height: 3.5)
                Spacer()
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Color(red: 17/255, green: 24/255, blue: 22/255))
        }
    }
}
