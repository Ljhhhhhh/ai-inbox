#if os(iOS)
import SwiftUI
import UIKit

extension View {
    /// 首页挂一次：`prepare` 在登录、退出、注销和移入之前把没落盘的输入和录音写完。
    func accountHooks(connected: Bool, prepare: @escaping @MainActor () async -> Void) -> some View {
        onAppear { AccountModel.shared.beforeSwitch = prepare }
            .onChange(of: connected, initial: true) { _, now in AccountModel.shared.serverConnected = now }
    }
}

/// 首页空态末尾：邮箱登录和连自己的服务器。不登录照样能记。
struct AccountWelcomeCard: View {
    let connect: () -> Void
    @ObservedObject private var model = AccountModel.shared
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if model.account == nil && !model.serverConnected {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            VStack(alignment: .leading, spacing: 8) {
                Text("多台设备同步，开启提炼和转写").tideFont(15, .semibold).foregroundStyle(Tide.ink)
                Text("不登录也能一直在这台手机上记。").tideFont(13).foregroundStyle(Tide.sub)
                layout {
                    TidePill(title: "邮箱登录", fullWidth: true) { model.present() }
                        .accessibilityIdentifier("welcome.email")
                    Button(action: connect) {
                        Text("连自己的服务器").tideFont(15, .medium).multilineTextAlignment(.center)
                            .foregroundStyle(Tide.teal)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(TidePressStyle(base: Tide.paper))
                    .accessibilityIdentifier("welcome.connect")
                }
            }
            .padding(16)
            .background(Tide.mint, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }
}

/// 账号空间里要连服务器，只有重新登录这一条路，不能走配对码。
struct AccountConnectGate<Content: View>: View {
    @ViewBuilder let content: Content
    @ObservedObject private var model = AccountModel.shared

    var body: some View {
        if let account = model.account {
            ScrollView {
                TideState(glyph: .link, title: "用邮箱重新登录",
                          detail: "这是账号的资料库。内容和待传都还在，登录后接着传。") {
                    TidePill(title: "重新登录", fullWidth: true) { model.present(again: account) }
                        .accessibilityIdentifier("account.signInAgain")
                }
                .padding(Tide.pageMargin)
            }
            .background(Tide.paper.ignoresSafeArea())
            .navigationTitle("重新连接")
            .navigationBarTitleDisplayMode(.inline)
        } else {
            content
        }
    }
}

/// 设置页里的账号、额度、导出、退出和注销。没登录时只给登录入口。
struct AccountSettingsSection: View {
    /// 默认空间是否已经连着自己的服务器。
    let connected: Bool
    let openPending: () -> Void
    @ObservedObject private var model = AccountModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let account = model.account {
                signedIn(account)
            } else if !connected {
                header("账号")
                TideGroup {
                    TideRow(title: "邮箱登录", action: { model.present() }) { TideIcon(.link, size: 16) }
                        .accessibilityIdentifier("settings.email")
                }
                footnote("不登录也能一直在这台手机上记。")
            }
        }
        .task { await model.refreshStatus() }
        .onChange(of: model.wantsPending) { _, wants in
            guard wants else { return }
            model.wantsPending = false
            openPending()
        }
    }

    @ViewBuilder private func signedIn(_ account: SignedInAccount) -> some View {
        header("账号")
        TideGroup {
            VStack(alignment: .leading, spacing: 6) {
                Text(account.email ?? "已登录账号").tideFont(16, .semibold).foregroundStyle(Tide.ink)
                    .accessibilityIdentifier("settings.account.email")
                if let plan = model.status?.plan, !plan.isEmpty {
                    Text(plan).tideFont(12, .semibold).foregroundStyle(Tide.teal)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(Tide.mint, in: Capsule())
                        .accessibilityLabel("等级 \(plan)")
                }
                if account.needsSignIn {
                    Text("登录已失效。内容和待传都还在。").tideFont(13.5).foregroundStyle(Tide.rust)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            if account.needsSignIn {
                TideRow(title: "重新登录", divider: true, action: { model.present(again: account) }) {
                    TideIcon(.link, size: 16)
                }
                .accessibilityIdentifier("settings.account.signInAgain")
            }
            if let content = model.leftBehind {
                TideRow(title: "把本机内容放进账号", divider: true, action: { model.offerMove() }) {
                    Text(content.records + content.recordings > 0 ? "\(content.records + content.recordings) 条" : "草稿")
                        .tideFont(14)
                }
                .accessibilityIdentifier("settings.account.move")
            }
            TideRow(title: model.exporting ? "正在导出…" : "导出资料", divider: true,
                    enabled: !model.exporting && !account.needsSignIn, action: {
                Task { if let file = await model.exportArchive() { SystemShare.present(file) } }
            }) {
                Text("ZIP").tideFont(14)
            }
            .accessibilityIdentifier("settings.account.export")
        }

        header("当前额度")
        quota
        header("退出与注销")
        TideGroup {
            dangerRow("退出登录…") { model.askSignOut() }
                .accessibilityIdentifier("settings.account.signOut")
            Tide.line.frame(height: 1).padding(.leading, 16)
            dangerRow("注销账号…", trailing: "彻底删除") { model.askDelete() }
                .accessibilityIdentifier("settings.account.delete")
        }
        footnote("退出登录只离开当前账号；注销账号会彻底清空服务器和本机数据，无法恢复。")
    }

    @ViewBuilder private var quota: some View {
        if let status = model.status {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(AccountText.quotas(status)) { QuotaRow(quota: $0) }
                Text("每日额度次日 00:00 重置，每月额度下月 1 日重置。").tideFont(12.5).foregroundStyle(Tide.sub)
                if model.statusStale {
                    Text("没取到新的额度，这是 \(AccountText.time(status.fetchedAt)) 的数字。")
                        .tideFont(12.5, .semibold).foregroundStyle(Tide.rust)
                }
            }
            .padding(14)
            .background(Tide.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            if let alert = AccountText.alert(status) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(alert.title).tideFont(15, .semibold).foregroundStyle(Tide.rust)
                    Text(alert.detail).tideFont(13.5).foregroundStyle(Tide.body)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Tide.warn, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .accessibilityElement(children: .combine)
            }
        } else {
            footnote("还没取到额度。联网后回到这一页会更新。")
        }
    }

    private func dangerRow(_ title: String, trailing: String = "", action: @escaping () -> Void) -> some View {
        let name = Text(title).tideFont(16).foregroundStyle(Tide.rust).multilineTextAlignment(.leading)
        let note = Text(trailing).tideFont(14).foregroundStyle(Tide.sub)
        return Button(action: action) {
            // 一行放不下时说明另起一行，别把按钮名折开。
            ViewThatFits(in: .horizontal) {
                HStack { name; Spacer(minLength: 8); note }
                VStack(alignment: .leading, spacing: 2) { name; if !trailing.isEmpty { note } }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(TidePressStyle(shape: AnyShape(RoundedRectangle(cornerRadius: 18, style: .continuous))))
    }

    private func header(_ title: String) -> some View {
        Text(title).tideFont(13, .semibold).foregroundStyle(Tide.sub)
            .padding(.top, 10)
            .accessibilityAddTraits(.isHeader)
    }

    private func footnote(_ text: String) -> some View {
        Text(text).tideFont(12.5).foregroundStyle(Tide.sub).padding(.horizontal, 4)
    }
}

private struct QuotaRow: View {
    let quota: AccountText.Quota

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack { label; Spacer(minLength: 8); value }
                VStack(alignment: .leading, spacing: 2) { label; value }
            }
            ProgressView(value: quota.fraction).tint(quota.exhausted ? Tide.rust : Tide.fill)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(quota.label)
        .accessibilityValue(quota.value + (quota.exhausted ? "，已用完" : ""))
    }

    private var label: some View { Text(quota.label).tideFont(14).foregroundStyle(Tide.ink) }
    private var value: some View {
        Text(quota.value).tideFont(13, .semibold).foregroundStyle(quota.exhausted ? Tide.rust : Tide.sub)
    }
}

// MARK: - 浮层

/// 退出和注销的浮层挂在应用层：做完换空间时首页会重建，浮层不能挂在页面树上。
struct AccountSheetView: View {
    let sheet: AccountModel.Sheet
    @ObservedObject var model: AccountModel
    let sync: (any PairingSync)?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch sheet {
                    case .signOut: SignOutContent(model: model, sync: sync)
                    case .delete: DeleteContent(model: model, proxy: proxy)
                    }
                }
                .padding(Tide.pageMargin)
                .padding(.top, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .tideColumn()
        .background(Tide.paper.ignoresSafeArea())
        .presentationDetents(sheet == .delete || typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .interactiveDismissDisabled(model.busy)
    }
}

private func sheetTitle(_ text: String, warn: Bool = false) -> some View {
    Text(text).tideFont(20, .semibold).foregroundStyle(warn ? Tide.rust : Tide.ink).accessibilityAddTraits(.isHeader)
}

/// 实心的危险按钮，和取消并排。
private struct DangerPill: View {
    let title: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).tideFont(15, .semibold).multilineTextAlignment(.center)
                .foregroundStyle(enabled ? Tide.paper : Tide.sub)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 48)
        }
        .buttonStyle(TidePressStyle(base: enabled ? Tide.rust : Tide.field))
        .disabled(!enabled)
    }
}

private struct SignOutContent: View {
    @ObservedObject var model: AccountModel
    let sync: (any PairingSync)?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        switch model.signOutStage {
        case .checking:
            ProgressView("正在检查未传内容…").frame(maxWidth: .infinity, minHeight: 120)
        case .confirm:
            sheetTitle("退出当前账号？")
            Text("全部内容都已同步到服务器。退出后会从这台手机清掉已同步的缓存，避免换人登录时看到；以后重新登录会再下载回来。")
                .tideFont(14.5).foregroundStyle(Tide.sub)
            problem
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                cancel
                DangerPill(title: model.busy ? "正在退出…" : "退出登录", enabled: !model.busy) {
                    Task { await model.signOut(leavingPending: false) }
                }
                .accessibilityIdentifier("signOut.confirm")
            }
        case .pending(let pending):
            sheetTitle(AccountText.pendingTitle(pending), warn: true)
            Text(AccountText.pendingDetail(pending)).tideFont(14.5).foregroundStyle(Tide.sub)
            problem
            // 「还没传完的」只列记录；只剩草稿或录音时，等和看都没有东西。
            if pending.records > 0 {
                TidePill(title: model.busy ? "正在处理…" : "等它传完", enabled: !model.busy, fullWidth: true) {
                    Task { await model.waitForUpload { _ = try? await sync?.syncNow() } }
                }
                .accessibilityIdentifier("signOut.wait")
                TidePill(title: "看看是哪 \(pending.records) 条", primary: false, enabled: !model.busy, fullWidth: true) {
                    model.sheet = nil
                    model.wantsPending = true
                }
                .accessibilityIdentifier("signOut.show")
            }
            TidePill(title: "仍要退出（仅留给原账号）", primary: false, enabled: !model.busy, fullWidth: true) {
                Task { await model.signOut(leavingPending: true) }
            }
            .accessibilityIdentifier("signOut.leave")
            cancel
        case .unreadable:
            sheetTitle("没能检查有没有没传完的内容", warn: true)
            Text("所以先不退出，内容都还在。").tideFont(14.5).foregroundStyle(Tide.sub)
            TidePill(title: "再试一次", fullWidth: true) { Task { await model.checkPending() } }
                .accessibilityIdentifier("signOut.retry")
            cancel
        }
    }

    @ViewBuilder private var problem: some View {
        if let text = model.sheetProblem {
            Text(text).tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
        }
    }

    private var cancel: some View {
        TidePill(title: "取消", primary: false, enabled: !model.busy, fullWidth: true) { model.sheet = nil }
            .accessibilityIdentifier("signOut.cancel")
    }
}

private struct DeleteContent: View {
    @ObservedObject var model: AccountModel
    let proxy: ScrollViewProxy
    @FocusState private var focus: Field?
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum Field { case email, phrase }

    var body: some View {
        sheetTitle("彻底注销账号？", warn: true)
        VStack(alignment: .leading, spacing: 6) {
            Text("将立即清空服务器上的全部记录、附件与账号信息，同时清除这台手机上的本机资料，无法恢复。")
                .tideFont(14, .semibold).foregroundStyle(Tide.ink)
            Text("灾备备份最长保留 30 天，到期自动清除。注销期间已使用的邀请码保持作废状态。")
                .tideFont(13).foregroundStyle(Tide.body)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tide.err, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)

        TidePill(title: model.exporting ? "正在导出…" : "先导出资料", primary: false,
                 enabled: !model.busy && !model.exporting, fullWidth: true) {
            Task { if let file = await model.exportArchive() { SystemShare.present(file) } }
        }
        .accessibilityIdentifier("delete.export")

        if let email = model.account?.email, !email.isEmpty {
            Text("当前账号邮箱：\(email)").tideFont(13.5).foregroundStyle(Tide.sub)
            AccountField(label: "输入当前账号邮箱确认", focused: focus == .email) {
                TextField(email, text: $model.deleteEmail)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focus, equals: .email)
                    .onSubmit { focus = .phrase }
                    .accessibilityLabel("输入当前账号邮箱确认")
                    .accessibilityIdentifier("delete.email")
            }
        }
        AccountField(label: "输入「\(AccountModel.deletePhrase)」确认", focused: focus == .phrase) {
            TextField(AccountModel.deletePhrase, text: $model.deleteConfirmation)
                .autocorrectionDisabled()
                .focused($focus, equals: .phrase)
                .accessibilityLabel("输入\(AccountModel.deletePhrase)四个字确认")
                .accessibilityIdentifier("delete.phrase")
        }
        .id(Field.phrase)
        .onChange(of: focus) { _, field in
            if field == .phrase { proxy.scrollTo(Field.phrase) }
        }
        if let text = model.sheetProblem {
            Text(text).tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
                .accessibilityIdentifier("delete.problem")
        }
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            TidePill(title: "取消", primary: false, enabled: !model.busy, fullWidth: true) { model.sheet = nil }
                .accessibilityIdentifier("delete.cancel")
            DangerPill(title: model.busy ? "正在注销…" : "确认彻底注销", enabled: model.canDelete) {
                focus = nil
                Task { await model.deleteAccount() }
            }
            .accessibilityIdentifier("delete.confirm")
        }
    }
}

/// 导出包交给系统分享面板；面板关掉就删掉临时文件。
@MainActor enum SystemShare {
    static func present(_ file: URL) {
        let remove = { _ = try? FileManager.default.removeItem(at: file) }
        guard var top = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first?.rootViewController else { return remove() }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        share.completionWithItemsHandler = { _, _, _, _ in remove() }
        top.present(share, animated: true)
    }
}
#endif
