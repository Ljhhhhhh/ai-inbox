import SwiftUI

/// 邮箱验证码登录卡片（纯纸面，不放海景，四边统一描边）。
struct EmailLoginCard: View {
    @ObservedObject var session: AccountSession
    @ObservedObject var store: Store
    let onSwitchToSelfHosted: () -> Void
    var onOpenPrivacy: ((String?) -> Void)? = nil

    private let configuredServerURL: String?
    @State private var flow: EmailLoginFlow
    @State private var editingServer: Bool
    @FocusState private var otpFocused: Bool

    init(session: AccountSession, store: Store, onSwitchToSelfHosted: @escaping () -> Void,
         onOpenPrivacy: ((String?) -> Void)? = nil) {
        self.session = session
        self.store = store
        self.onSwitchToSelfHosted = onSwitchToSelfHosted
        self.onOpenPrivacy = onOpenPrivacy
        let boundServer = store.library.settings.server
        let configured = store.expectedAccountId != nil && !boundServer.isEmpty
            ? boundServer : HostedServiceConfig.resolvedServerURL()
        self.configuredServerURL = configured
        let initial = configured ?? ConnectServerCard.initialServer(store.library.settings)
        var initialFlow = EmailLoginFlow(serverURL: initial)
        #if DEBUG
        if store.fixture, let board = SetBoard.current.emailLogin { initialFlow = board }
        #endif
        _flow = State(initialValue: initialFlow)
        _editingServer = State(initialValue: configured == nil)
    }

    private var busy: Bool { flow.sending || flow.verifying }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            switch flow.step {
            case .email:
                emailStep
            case .code:
                codeStep
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.paper, in: shape)
        .overlay(shape.strokeBorder(Palette.stroke, lineWidth: 1))
        .task(id: flow.resendCooldownSeconds > 0) {
            guard flow.resendCooldownSeconds > 0 else { return }
            while !Task.isCancelled && flow.resendCooldownSeconds > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                flow.tickCooldown()
            }
        }
        .onChange(of: flow.trimmedEmail) { _, _ in flow.changeRecipient() }
        .onChange(of: flow.trimmedServerURL) { _, _ in flow.changeRecipient() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("email-login-card")
    }

    // MARK: - 步骤 1：邮箱 + 邀请码

    private var emailStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("邮箱登录")
                    .font(.ui(18, .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                privacyButton
                ActionButton(title: "连接自己的服务器", icon: .server, face: .quiet, height: .small, action: onSwitchToSelfHosted)
                    .disabled(busy)
                    .accessibilityIdentifier("switch-to-self-hosted")
            }

            Text("发一封 6 位验证码到你的邮箱，登录即可同步和提炼。")
                .font(.ui(13))
                .foregroundStyle(Palette.sub)
                .padding(.top, 4)
                .fixedSize(horizontal: false, vertical: true)

            if editingServer {
                fieldLabel("服务器地址")
                    .padding(.top, 16)
                SettingsField(prompt: "https://fubiao.example.com", text: $flow.serverURL)
                    .disabled(busy)
                    .accessibilityLabel("服务器地址")
                    .accessibilityIdentifier("email-login-server")
                    .padding(.top, 5)
            } else if let configuredServerURL {
                HStack(spacing: 8) {
                    Text("服务地址 \(configuredServerURL)")
                        .font(.ui(12))
                        .foregroundStyle(Palette.sub)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    ActionButton(title: "更改", face: .plain, height: .small) { editingServer = true }
                        .disabled(busy)
                }
                .padding(.top, 10)
            }

            fieldLabel("邮箱")
                .padding(.top, editingServer ? 12 : 14)
            SettingsField(prompt: "name@example.com", text: $flow.email)
                .disabled(busy)
                .onSubmit {
                    if flow.canSendCode { sendCode() }
                }
                .accessibilityLabel("邮箱地址")
                .accessibilityIdentifier("email-login-address")
                .padding(.top, 5)

            HStack(spacing: 6) {
                Text("邀请码")
                    .font(.ui(12.5, .semibold))
                    .foregroundStyle(Palette.ink)
                Text("首次注册时填写，老用户可留空")
                    .font(.ui(12))
                    .foregroundStyle(Palette.sub)
            }
            .padding(.top, 12)
            SettingsField(prompt: "例如 FB-8K2P-9M4Q", text: $flow.inviteCode)
                .disabled(busy)
                .onSubmit {
                    if flow.canSendCode { sendCode() }
                }
                .accessibilityLabel("邀请码，首次注册时填写，老用户可留空")
                .accessibilityIdentifier("email-login-invite")
                .padding(.top, 5)

            if let error = flow.error {
                noticeCard(error)
                    .padding(.top, 14)
            }

            HStack(spacing: 8) {
                Text(flow.resendCooldownSeconds > 0
                    ? "\(flow.resendCooldownSeconds) 秒后可再发"
                    : "不登录也能继续在这台 Mac 上记")
                    .font(.ui(12))
                    .foregroundStyle(Palette.sub)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                ActionButton(title: flow.sending ? "正在发送…" : "发送验证码", face: .solid, action: sendCode)
                    .disabled(!flow.canSendCode)
                    .accessibilityIdentifier("email-login-send")
            }
            .padding(.top, 16)
        }
    }

    // MARK: - 步骤 2：6 位验证码

    private var codeStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                IconButton(icon: .left, help: "返回改邮箱") { flow.backToEmail() }
                    .disabled(busy)
                    .accessibilityIdentifier("email-login-back")
                Text("输入验证码")
                    .font(.ui(18, .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                privacyButton
            }

            antiEnumerationLine
                .padding(.top, 6)

            otpInput
                .padding(.top, 14)

            if let error = flow.error {
                noticeCard(error)
                    .padding(.top, 12)
            }

            HStack(spacing: 10) {
                if flow.resendCooldownSeconds > 0 {
                    Text("\(flow.resendCooldownSeconds) 秒后可重新发送")
                        .font(.ui(12))
                        .foregroundStyle(Palette.sub)
                        .accessibilityIdentifier("email-login-cooldown")
                } else {
                    ActionButton(title: flow.sending ? "正在发送…" : "重新发送", face: .plain, height: .small, action: sendCode)
                        .disabled(!flow.canResendCode)
                        .padding(.leading, -11)
                        .accessibilityIdentifier("email-login-resend")
                }
                ActionButton(title: "返回改邮箱", face: .quiet, height: .small) { flow.backToEmail() }
                    .disabled(busy)
                Spacer(minLength: 8)
                ActionButton(title: flow.verifying ? "正在登录…" : "登录", face: .solid, action: verifyCode)
                    .disabled(!flow.canVerifyCode)
                    .accessibilityIdentifier("email-login-verify")
            }
            .padding(.top, 12)

            HStack(alignment: .top, spacing: 10) {
                LineIcon(.mail, size: 17, weight: 1.9)
                    .foregroundStyle(Palette.teal)
                    .padding(.top, 1)
                Text("10 分钟内有效，错 5 次作废。没收到请查垃圾箱，或返回核对邀请码。")
                    .font(.ui(12))
                    .foregroundStyle(Palette.sub)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.top, 14)
        }
        .onAppear { otpFocused = true }
    }

    private var antiEnumerationLine: some View {
        (Text("如果 ")
            + Text(flow.trimmedEmail).font(.ui(13.5, .semibold))
            + Text(" 可以登录，6 位验证码已发出。"))
            .font(.ui(13.5))
            .foregroundStyle(Palette.body)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("email-login-anti-enum")
    }

    private var otpInput: some View {
        let digits = Array(flow.code)
        let isInvalid = flow.error?.tone == .error
        return ZStack {
            HStack(spacing: 8) {
                ForEach(0..<EmailLoginFlow.otpLength, id: \.self) { index in
                    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                    let active = otpFocused && index == min(digits.count, EmailLoginFlow.otpLength - 1)
                    let char = index < digits.count ? String(digits[index]) : ""
                    Text(char)
                        .font(.ui(20, .semibold))
                        .foregroundStyle(Palette.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(active ? Palette.raised : Palette.field, in: shape)
                        .overlay {
                            if isInvalid {
                                shape.strokeBorder(Palette.rust, lineWidth: 1.5).allowsHitTesting(false)
                            } else if active {
                                shape.strokeBorder(Palette.teal, lineWidth: 2).allowsHitTesting(false)
                            }
                        }
                        .accessibilityHidden(true)
                }
            }
            // AppKit 的文本选区有独立底色，放在数字格下方才不会挡住数字。
            .background(Palette.paper)
            .allowsHitTesting(false)

            TextField("", text: Binding(
                get: { flow.code },
                set: { flow.updateCode($0) }
            ))
            .textFieldStyle(.plain)
            .disabled(busy)
            .font(.writing(20))
            .foregroundStyle(.clear)
            .tint(.clear)
            .focused($otpFocused)
            .onSubmit {
                if flow.canVerifyCode { verifyCode() }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .accessibilityLabel("6 位验证码")
            .accessibilityValue(flow.code.isEmpty ? "空" : "已输入 \(flow.code.count) 位")
            .accessibilityIdentifier("email-login-code")
            .zIndex(-1)
        }
        .contentShape(Rectangle())
        .onTapGesture { if !busy { otpFocused = true } }
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title)
            .font(.ui(12.5, .semibold))
            .foregroundStyle(Palette.ink)
    }

    @ViewBuilder
    private var privacyButton: some View {
        if let onOpenPrivacy {
            ActionButton(title: "隐私政策", face: .plain, height: .small) {
                onOpenPrivacy(flow.trimmedServerURL)
            }
            .disabled(busy)
            .accessibilityIdentifier("email-login-privacy")
        }
    }

    private func noticeCard(_ error: EmailLoginError) -> some View {
        let isError = error.tone == .error
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return HStack(alignment: .top, spacing: 10) {
            LineIcon(isError ? .warn : .clock, size: 18, weight: 2)
                .foregroundStyle(Palette.rust)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(error.title)
                    .font(.ui(13, .semibold))
                    .foregroundStyle(isError ? Palette.rust : Palette.ink)
                Text(error.detail)
                    .font(.ui(12))
                    .foregroundStyle(Palette.sub)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isError ? Palette.err : Palette.warn, in: shape)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("email-login-error")
    }

    // MARK: - 请求动作

    private func sendCode() {
        guard flow.canSendCode || flow.canResendCode else { return }
        flow.sending = true
        flow.error = nil
        let server = flow.trimmedServerURL
        let email = flow.trimmedEmail
        let invite = flow.trimmedInviteCode
        Task {
            defer { flow.sending = false }
            do {
                _ = try await session.requestEmailCode(server: server, email: email, inviteCode: invite)
                flow.markCodeSent()
                otpFocused = true
            } catch {
                flow.applyError(error)
            }
        }
    }

    private func verifyCode() {
        guard flow.canVerifyCode else { return }
        flow.verifying = true
        flow.error = nil
        let server = flow.trimmedServerURL
        let email = flow.trimmedEmail
        let invite = flow.trimmedInviteCode
        let code = flow.code
        let deviceName = ConnectServerCard.defaultDeviceName
        Task {
            defer { flow.verifying = false }
            do {
                _ = try await session.loginWithEmail(
                    server: server,
                    email: email,
                    code: code,
                    inviteCode: invite,
                    deviceName: deviceName
                )
            } catch {
                flow.applyError(error)
            }
        }
    }
}

/// 登录后发现默认空间有未绑定内容时的显式归属确认弹层（挂在 `MainView` 顶层，状态存于 `AccountSession`）。
struct DefaultImportOverlay: View {
    @ObservedObject var session: AccountSession
    let pending: PendingDefaultImport
    @State private var moving = false
    @State private var failure: String?

    private var accountLabel: String {
        if let email = pending.email, !email.isEmpty { return email }
        return AccountQuotaDisplay.displayEmail(session.store.accountInfo)
    }

    private var detailText: String {
        let audioPart = pending.audioCount > 0 ? "（含 \(pending.audioCount) 段录音）" : ""
        return "登录前你在本机记了 \(pending.itemCount) 条内容\(audioPart)。为了不误合他人的资料，系统不会自动上传。"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        ZStack {
            Palette.scrim
                .ignoresSafeArea()
                .contentShape(Rectangle())

            VStack(alignment: .leading, spacing: 0) {
                Text("把本机的 \(pending.itemCount) 条放进这个账号吗？")
                    .font(.ui(18, .semibold))
                    .foregroundStyle(Palette.ink)
                    .accessibilityAddTraits(.isHeader)

                Text(detailText)
                    .font(.ui(13.5))
                    .foregroundStyle(Palette.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)

                HStack(spacing: 10) {
                    LineIcon(.mail, size: 17, weight: 1.9).foregroundStyle(Palette.teal)
                    Text("当前登录").font(.ui(12.5)).foregroundStyle(Palette.sub)
                    Text(accountLabel).font(.ui(12.5, .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Palette.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.top, 14)

                if let failure {
                    FailureLabel(failure, size: 12.5)
                        .padding(.top, 10)
                }

                HStack(spacing: 8) {
                    Spacer()
                    ActionButton(title: "先留在本机", face: .mint) {
                        session.deferDefaultImport()
                    }
                    .disabled(moving)
                    .accessibilityIdentifier("default-import-defer")

                    ActionButton(title: moving ? "正在放进…" : "放进这个账号", face: .solid) {
                        confirm()
                    }
                    .disabled(moving)
                    .accessibilityIdentifier("default-import-confirm")
                }
                .padding(.top, 18)

                Text("选「先留在本机」时，这 \(pending.itemCount) 条只留在未登录空间，不会传给这个账号。")
                    .font(.ui(12))
                    .foregroundStyle(Palette.sub)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 20)
            .frame(width: 420)
            .background(Palette.paper, in: shape)
            .overlay(shape.strokeBorder(Palette.stroke, lineWidth: 1))
            .shadow(color: Palette.shadow, radius: 24, y: 12)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("default-import-overlay")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func confirm() {
        guard !moving else { return }
        moving = true
        failure = nil
        Task {
            defer { moving = false }
            do {
                _ = try await session.confirmDefaultImport()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
