import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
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

    private var isPaired: Bool {
        store.credentials != nil && !store.authBlocked
    }

    private var failedOperations: [Intent] {
        store.library.failedIntents.filter { $0.action != .publish }
    }

    private var hasQueueItems: Bool {
        !store.library.intents.isEmpty || !failedOperations.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Palette.line.opacity(0.8)).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    syncCard
                    JudgmentSettingsSection(store: store)
                    appearanceSection
                    notificationsAndExcerptsSection
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Palette.paper)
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
            server = store.library.settings.server
            key = store.library.settings.hotKeyCode
            modifiers = store.library.settings.hotKeyModifiers
            enabled = store.library.settings.hotKeyEnabled
            if !failedOperations.isEmpty { showQueueDetails = true }
        }
        .task { await store.refreshNotifications() }
    }

    // MARK: - Top Header

    private var header: some View {
        HStack(spacing: 12) {
            Text("同步与设置")
                .font(Palette.title(24))
                .foregroundStyle(Palette.green)

            statusBadge

            Spacer(minLength: 12)

            if isPaired {
                compactButton(title: exporting ? "正在导出…" : "导出资料…", icon: "arrow.down.circle", style: .bordered) {
                    exportLibrary()
                }
                .disabled(exporting || store.api == nil)

                compactButton(title: store.syncing ? "正在同步…" : "立即同步", icon: "arrow.clockwise", style: .primary) {
                    Task { await store.sync() }
                }
                .disabled(store.syncing)
            } else {
                Text("离线记录已安全保存至本机")
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
            }
        }
        .padding(.horizontal, 32)
        .frame(height: 64)
    }

    private var statusBadge: some View {
        let healthy = isPaired && store.syncStatus == nil
        let label = !isPaired ? (store.authBlocked ? "会话已失效 · 需重新配对" : "仅本机运行 · 未配对")
            : (store.syncStatus == nil ? "个人服务器在线" : "同步需处理")
        return HStack(spacing: 6) {
            Circle()
                .fill(healthy ? Palette.green : Palette.orange)
                .frame(width: 7, height: 7)
            Text(label)
                .font(Palette.sans(11.5).weight(.medium))
                .foregroundStyle(healthy ? Palette.green : Palette.orange)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            Capsule().fill(healthy ? Palette.selected : Palette.orange.opacity(0.12))
        )
    }

    // MARK: - Sync & Server Card

    private var syncCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            if isPaired {
                pairedServerHeader
            } else {
                unpairedServerForm
            }

            if let message = store.syncStatus {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.orange)
                        .padding(.top, 2)
                    Text(message)
                        .font(Palette.sans(12))
                        .foregroundStyle(Palette.orange)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Palette.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            offlineQueueStrip

            if showQueueDetails && hasQueueItems {
                offlineQueueList
            }
        }
        .padding(18)
        .background(cardBackground)
    }

    private var pairedServerHeader: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Palette.selected)
                    .frame(width: 38, height: 38)
                Image(systemName: "server.rack")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Palette.green)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("个人服务器")
                        .font(Palette.sans(15).weight(.semibold))
                        .foregroundStyle(Palette.ink)
                    Text(store.library.settings.server)
                        .font(Palette.sans(12))
                        .foregroundStyle(Palette.muted)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("server-url")
                }
                Text(pairedSubtitle)
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
            }

            Spacer(minLength: 8)

            compactButton(title: "断开设备", style: .subtle) {
                store.disconnect()
            }
            .disabled(store.syncing)
        }
    }

    private var pairedSubtitle: String {
        var parts: [String] = []
        if let last = store.library.settings.lastSync {
            parts.append("上次同步 · " + displayDate(last))
        } else {
            parts.append("尚未完成首次同步")
        }
        if let capabilities = store.capabilities {
            parts.append(capabilities.aiAvailable
                ? "智能体已就绪（\(capabilities.aiDescription)）"
                : "智能体当前不可用（\(capabilities.aiDescription)）")
        }
        return parts.joined(separator: "  ·  ")
    }

    private var unpairedServerForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("连接个人服务器")
                    .font(Palette.sans(15).weight(.semibold))
                    .foregroundStyle(Palette.ink)
                Text("在服务器生成一次性配对码，完成后自动同步本机队列。本机测试默认使用 127.0.0.1:18741。")
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
            }

            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("服务器地址")
                        .font(Palette.sans(11))
                        .foregroundStyle(Palette.muted)
                    TextField("https://example.com", text: $server)
                        .textFieldStyle(.roundedBorder)
                        .disabled(store.credentials != nil && !store.authBlocked)
                        .accessibilityIdentifier("server-url")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("设备名称")
                        .font(Palette.sans(11))
                        .foregroundStyle(Palette.muted)
                    TextField("这台 Mac", text: $deviceName)
                        .textFieldStyle(.roundedBorder)
                }
                .frame(width: 112)

                VStack(alignment: .leading, spacing: 4) {
                    Text("一次性配对码")
                        .font(Palette.sans(11))
                        .foregroundStyle(Palette.muted)
                    SecureField("例如 ABCD-1234", text: $code)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("pairing-code")
                }
                .frame(width: 152)

                compactButton(title: store.syncing ? "正在配对…" : "配对此 Mac", style: .primary) {
                    let submitted = code
                    code = ""
                    Task { await store.pair(server: server, code: submitted, deviceName: deviceName) }
                }
                .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.syncing)
            }
        }
    }

    private var offlineQueueStrip: some View {
        let entryCount = store.pendingEntries.count
        let opCount = store.library.intents.count
        let failedCount = failedOperations.count
        let hasWarning = opCount > 0 || failedCount > 0

        return HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: hasWarning ? "clock.fill" : "checkmark.circle.fill")
                    .font(.system(size: 12.5))
                    .foregroundStyle(hasWarning ? Palette.orange : Palette.green)
                if failedCount > 0 {
                    Text("离线队列：\(failedCount) 项需处理，\(opCount) 项操作待传")
                        .font(Palette.sans(12).weight(.medium))
                        .foregroundStyle(Palette.ink)
                } else if opCount > 0 {
                    let summary = entryCount > 0 && entryCount != opCount
                        ? "\(entryCount) 条记录 · \(opCount) 项操作已存本机，连接后将自动同步"
                        : "\(opCount) 项操作已存本机，连接后将自动同步"
                    Text("离线队列：\(summary)")
                        .font(Palette.sans(12))
                        .foregroundStyle(Palette.ink)
                } else {
                    Text("离线队列：0 项待传")
                        .font(Palette.sans(12))
                        .foregroundStyle(Palette.ink)
                }
            }

            if !hasWarning {
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.muted)
                    Text(abbreviatedPath(store.directory.path))
                        .font(Palette.sans(11.5))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }

            Spacer(minLength: 8)

            if hasQueueItems {
                Button(showQueueDetails ? "收起队列" : "查看队列") {
                    withAnimation(.easeInOut(duration: 0.16)) { showQueueDetails.toggle() }
                }
                .buttonStyle(.plain)
                .font(Palette.sans(12).weight(.medium))
                .foregroundStyle(hasWarning ? Palette.orange : Palette.green)
                .pointer()
            }

            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([store.directory])
            }
            .buttonStyle(.plain)
            .font(Palette.sans(12).weight(.medium))
            .foregroundStyle(Palette.green)
            .pointer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(hasWarning ? Palette.orange.opacity(0.1) : Palette.paper)
        )
    }

    private var offlineQueueList: some View {
        let entryIds = Set(store.pendingEntries.map(\.id))
        let orphanIntents = store.library.intents.filter { !entryIds.contains($0.entryId) }
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(store.pendingEntries) { entry in
                let ops = store.library.intents.filter { $0.entryId == entry.id }
                let opSummary = ops.map(\.action.label).joined(separator: " · ")
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "arrow.up.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(Palette.sans(12.5))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                        if !ops.isEmpty {
                            Text("\(ops.count) 项操作：\(opSummary)")
                                .font(Palette.sans(11))
                                .foregroundStyle(Palette.muted)
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                    Button("打开") { store.open(entry.id) }
                        .buttonStyle(.plain)
                        .font(Palette.sans(12).weight(.medium))
                        .foregroundStyle(Palette.green)
                        .pointer()
                }
            }
            ForEach(orphanIntents) { intent in
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted)
                    Text("独立操作：\(intent.action.label)")
                        .font(Palette.sans(12))
                        .foregroundStyle(Palette.muted)
                    Spacer()
                }
            }
            ForEach(failedOperations) { operation in
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.orange)
                    Text(operation.error ?? "操作待处理")
                        .font(Palette.sans(12.5))
                        .foregroundStyle(Palette.orange)
                        .lineLimit(2)
                    Spacer()
                    if operation.action == .upsert && operation.previous == nil {
                        compactButton(title: "查看本机原文", style: .subtle) { store.open(operation.entryId) }
                    } else {
                        compactButton(title: "重试", style: .subtle) { store.retryHeld(operation.id) }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - Section 2: Appearance & Capture

    private var appearanceSection: some View {
        groupSection("外观与快捷收录") {
            settingRow(title: "外观主题", subtitle: "主窗口与随手记浮窗同步切换") {
                HStack(spacing: 2) {
                    ForEach(ThemeMode.allCases, id: \.self) { mode in
                        let selected = store.library.settings.resolvedThemeMode == mode
                        Button {
                            store.updateSettings { $0.themeMode = mode }
                            NSApp.appearance = mode.nsAppearance
                        } label: {
                            Text(mode.label)
                                .font(Palette.sans(12).weight(selected ? .semibold : .regular))
                                .foregroundStyle(selected ? Palette.green : Palette.muted)
                                .padding(.horizontal, 11)
                                .frame(height: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(selected ? Palette.index : .clear)
                                        .shadow(color: selected ? .black.opacity(0.06) : .clear, radius: 1.5, y: 0.5)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointer()
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(3)
                .background(Palette.parchment, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }

            rowDivider

            VStack(alignment: .leading, spacing: 0) {
                settingRow(
                    title: "全局随手记快捷键",
                    subtitle: store.hotKeyStatus.isEmpty ? "在任意应用呼出记事浮窗" : store.hotKeyStatus
                ) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) { editingShortcut.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Text(GlobalShortcut.display(store.library.settings))
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(enabled ? Palette.ink : Palette.muted)
                            Text(editingShortcut ? "收起" : "更改")
                                .font(Palette.sans(11))
                                .foregroundStyle(Palette.muted)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(!enabled)
                    .pointer()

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
                    .padding(.horizontal, 18)
                    .padding(.bottom, 14)
                    .disabled(!enabled)
                }
            }

            rowDivider

            settingRow(title: "显示每日回顾", subtitle: "每天首次打开拾页时自动展示今日回顾") {
                Toggle("", isOn: Binding(
                    get: { store.library.settings.showReview },
                    set: { value in store.updateSettings { $0.showReview = value } }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .accessibilityLabel("显示每日回顾")
                .pointer()
            }
        }
    }

    // MARK: - Section 3: Notifications & Excerpts

    private var notificationsAndExcerptsSection: some View {
        groupSection("提醒与外部同步") {
            settingRow(title: "Mac 系统通知", subtitle: store.notificationStatus) {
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

            rowDivider

            if store.library.excerpts.isEmpty {
                settingRow(title: "精选同步记录", subtitle: "还没有已确认的摘录。") {
                    EmptyView()
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(store.library.excerpts.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { rowDivider }
                        HStack(alignment: .center, spacing: 14) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(index == 0 ? "精选同步记录" : item.target.label)
                                        .font(Palette.sans(14).weight(.medium))
                                        .foregroundStyle(Palette.ink)
                                    Text(index == 0 ? "\(item.target.label) · \(excerptStatus(item.status))" : excerptStatus(item.status))
                                        .font(Palette.sans(11.5))
                                        .foregroundStyle(Palette.muted)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Palette.parchment, in: Capsule())
                                }
                                Text(item.destination ?? item.text)
                                    .font(Palette.sans(12))
                                    .foregroundStyle(Palette.muted)
                                    .lineLimit(2)
                                    .textSelection(.enabled)
                                if let error = item.error {
                                    Text(error)
                                        .font(Palette.sans(12))
                                        .foregroundStyle(Palette.orange)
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
                        .padding(.vertical, 14)
                    }
                }
            }
        }
    }

    // MARK: - Building Blocks

    private func groupSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(Palette.sans(12).weight(.semibold))
                .foregroundStyle(Palette.muted)
                .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .background(cardBackground)
        }
    }

    private func settingRow<Control: View>(
        title: String,
        subtitle: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Palette.sans(14).weight(.medium))
                    .foregroundStyle(Palette.ink)
                Text(subtitle)
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 12)
            control()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(Palette.line.opacity(0.65))
            .frame(height: 1)
            .padding(.horizontal, 18)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Palette.index)
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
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
                        .font(.system(size: 12, weight: .medium))
                }
                Text(title)
                    .font(Palette.sans(12.5).weight(style == .primary ? .semibold : .medium))
            }
            .foregroundStyle(style == .primary ? Palette.onGreen : style == .bordered ? Palette.green : Palette.muted)
            .padding(.horizontal, 12)
            .frame(height: 29)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(style == .primary ? Palette.green : style == .bordered ? Palette.index : .clear)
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
        case "failed", "partial": "写入待处理"
        case "withdrawn": "已撤回"
        default: "待同步"
        }
    }
}
