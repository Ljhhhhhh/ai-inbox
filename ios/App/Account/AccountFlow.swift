#if os(iOS)
import SwiftUI
import UIKit

extension AccountModel {
    static let shared = AccountModel(access: { try LibraryHost.shared.accounts() })
}

/// 邮箱登录：填邮箱 → 验证码 → 本机内容归属 → 发不发送记录。纯纸面，不放海景。
struct AccountFlow: View {
    @ObservedObject var model: AccountModel
    @ScaledMetric(relativeTo: .body) private var navigationActionSize: CGFloat = 17
    /// 当前打开着的那个空间和它的同步服务；换空间时会跟着换。
    let space: AccountSpaceID?
    let sync: (any PairingSync)?
    /// 从登录页连上了自己的服务器。
    let connected: () -> Void

    var body: some View {
        // 系统工具栏的高度有限，最大号的中文字会在按钮上下被裁切。
        let toolbarTextSize = min(navigationActionSize, 34)
        NavigationStack {
            ScrollViewReader { proxy in ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch model.step {
                    case .email: emailStep(proxy)
                    case .code: CodeStep(model: model, proxy: proxy)
                    case .consent:
                        if let account = model.account, let sync, space == account.space {
                            ConsentStep(model: model, account: account, service: sync)
                                .id(account.accountID)
                        } else {
                            ProgressView("正在打开账号的资料库").frame(maxWidth: .infinity)
                        }
                    }
                }
                .padding(Tide.pageMargin)
                .frame(maxWidth: .infinity, alignment: .leading)
            } }
            .scrollDismissesKeyboard(.interactively)
            .tideColumn()
            .background(Tide.paper.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.step == .code {
                        Button { model.backToEmail() } label: {
                            Text("返回").font(.system(size: toolbarTextSize))
                        }
                        .disabled(model.busy)
                        .accessibilityIdentifier("login.back")
                    } else if model.step == .email {
                        Button { model.close() } label: {
                            Text("关闭").font(.system(size: toolbarTextSize))
                        }
                        .disabled(model.busy)
                        .accessibilityIdentifier("login.close")
                    }
                }
            }
        }
        .tint(Tide.teal)
        .onChange(of: model.problem) { _, problem in
            // 发码页和验证码页的报错由读屏焦点读出来，见 LoginOutcome。
            if let problem, model.step == .consent {
                AccessibilityNotification.Announcement(problem.title + " " + problem.detail).post()
            }
        }
    }

    private var title: String {
        switch model.step {
        case .email: "邮箱登录"
        case .code: "输入验证码"
        case .consent: "登录好了"
        }
    }

    private func emailStep(_ proxy: ScrollViewProxy) -> some View {
        EmailStep(model: model, proxy: proxy) {
            if let sync, model.account == nil {
                ConnectInFlow(service: sync) {
                    model.close()
                    connected()
                }
            }
        }
    }
}

private struct ConnectInFlow: View {
    @State private var model: SyncModel
    private let done: () -> Void

    init(service: any PairingSync, done: @escaping () -> Void) {
        _model = State(initialValue: SyncModel(service: service))
        self.done = done
    }

    var body: some View {
        ConnectPage(model: model, done: done)
            .task { await model.refresh() }
    }
}

private struct EmailStep<Connect: View>: View {
    @ObservedObject var model: AccountModel
    let proxy: ScrollViewProxy
    @ViewBuilder let connect: () -> Connect

    @State private var editingServer = false
    @FocusState private var focus: Field?

    private enum Field { case server, email, invite }

    var body: some View {
        AccountHeading(title: "用邮箱登录浮标", detail: "发一封 6 位验证码到你的邮箱，免记密码。")

        if editingServer || model.address != HostedService.defaultAddress {
            AccountField(label: "服务器地址", focused: focus == .server) {
                TextField("https://example.com", text: $model.address)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .server)
                    .accessibilityLabel("服务器地址")
                    .accessibilityIdentifier("login.server")
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack { serverName; Spacer(minLength: 8); changeServer }
                VStack(alignment: .leading, spacing: 0) { serverName; changeServer }
            }
        }

        AccountField(label: "邮箱地址", focused: focus == .email) {
            TextField("你的邮箱", text: $model.email)
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($focus, equals: .email)
                .onSubmit { focus = .invite }
                .accessibilityLabel("邮箱地址")
                .accessibilityIdentifier("login.email")
        }

        VStack(alignment: .leading, spacing: 6) {
            AccountField(label: "邀请码（首次使用填写）", focused: focus == .invite) {
                TextField("老用户可留空", text: $model.invite)
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .focused($focus, equals: .invite)
                    .onSubmit(send)
                    .accessibilityLabel("邀请码，首次使用填写")
                    .accessibilityIdentifier("login.invite")
            }
            Text("已经注册过的邮箱可以留空。").tideFont(12.5).foregroundStyle(Tide.sub)
        }
        .id(Field.invite)
        .onChange(of: focus) { _, field in
            if field == .invite { proxy.scrollTo(Field.invite) }
        }

        LoginOutcome(problem: model.problem, proxy: proxy) {
            TidePill(title: model.busy ? "正在发送…" : "发送验证码", enabled: model.canSend, fullWidth: true, action: send)
                .accessibilityIdentifier("login.send")
        }

        VStack(spacing: 4) {
            NavigationLink(destination: connect().tideColumn()) { AccountLink("已有设备？扫码直接连") }
                .accessibilityIdentifier("login.scan")
            NavigationLink(destination: connect().tideColumn()) { AccountLink("连接自己的服务器", quiet: true) }
                .accessibilityIdentifier("login.selfHosted")
            NavigationLink(destination: PrivacyPage(web: nil)) { AccountLink("隐私政策", quiet: true) }
                .accessibilityIdentifier("login.privacy")
        }
        .frame(maxWidth: .infinity)
    }

    private var serverName: some View {
        let host = URL(string: model.address)?.host ?? model.address
        return Text("服务器：\(host)").tideFont(13.5).foregroundStyle(Tide.sub)
            .accessibilityLabel("服务器地址")
            .accessibilityValue(Text(host).speechAlwaysIncludesPunctuation())
    }

    private var changeServer: some View {
        Button { editingServer = true; focus = .server } label: { AccountLink("更换服务器") }
            .accessibilityIdentifier("login.changeServer")
    }

    private func send() {
        guard model.canSend else { return }
        focus = nil
        Task { await model.sendCode() }
    }
}

private struct CodeStep: View {
    @ObservedObject var model: AccountModel
    let proxy: ScrollViewProxy
    @FocusState private var focused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        AccountHeading(title: "查看你的邮箱", detail: "如果这个邮箱可以登录，验证码已发出。")
        Text("发到 \(model.email)").tideFont(14.5, .semibold).foregroundStyle(Tide.ink)

        codeField

        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let wait = model.resendWait(at: timeline.date)
            ViewThatFits(in: .horizontal) {
                HStack { resend(wait); Spacer(minLength: 8); changeEmail }
                VStack(alignment: .leading, spacing: 0) { resend(wait); changeEmail }
            }
        }

        Toggle(isOn: $model.reminders) {
            VStack(alignment: .leading, spacing: 2) {
                Text("到点提醒这台手机").tideFont(15).foregroundStyle(Tide.ink)
                Text("账号里的提醒，这台手机也响。").tideFont(12.5).foregroundStyle(Tide.sub)
            }
        }
        .tint(Tide.fill)
        .frame(minHeight: 44)
        .accessibilityIdentifier("login.reminders")

        LoginOutcome(problem: model.problem, proxy: proxy) {
            TidePill(title: model.busy ? "正在登录…" : "登录", enabled: model.canSignIn, fullWidth: true) {
                focused = false
                Task {
                    await model.signIn(deviceName: UIDevice.current.name)
                    // 最大几档字号下键盘一开就看不到报错了，等用户自己点格子。
                    if model.problem?.codeInvalid == true { focused = !typeSize.isAccessibilitySize }
                }
            }
            .accessibilityIdentifier("login.submit")
        }

        Text("没收到？看看垃圾箱；如果是第一次登录，请返回确认填了有效的邀请码。验证码 10 分钟内有效，连续输错 5 次会作废。")
            .tideFont(13).foregroundStyle(Tide.sub)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Tide.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    /// 六个格子只是画面；下面是一个透明的系统输入框，自动填充、长按粘贴和读屏都走它。
    private var codeField: some View {
        let digits = Array(model.code)
        let invalid = model.problem?.codeInvalid == true
        return ZStack {
            HStack(spacing: 8) {
                ForEach(0..<AccountModel.codeLength, id: \.self) { index in
                    let current = focused && index == min(digits.count, AccountModel.codeLength - 1)
                    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                    Text(index < digits.count ? String(digits[index]) : " ")
                        .tideFont(22, .semibold)
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                        .foregroundStyle(Tide.ink)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .background(current && !invalid ? Tide.raised : Tide.field, in: shape)
                        .overlay(shape.strokeBorder(invalid ? Tide.rust : current ? Tide.teal : .clear, lineWidth: 2))
                }
            }
            .accessibilityHidden(true)
            TextField("", text: $model.code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .foregroundStyle(.clear)
                .tint(.clear)
                .frame(maxWidth: .infinity, minHeight: 56)
                .contentShape(Rectangle())
                .focused($focused)
                .accessibilityLabel("6 位验证码")
                .accessibilityIdentifier("login.code")
        }
        .onAppear { focused = true }
    }

    @ViewBuilder private func resend(_ wait: Int) -> some View {
        if wait > 0 {
            Text("\(wait) 秒后可重新发送").tideFont(13.5).foregroundStyle(Tide.sub).frame(minHeight: 44)
        } else {
            Button { Task { await model.sendCode() } } label: { AccountLink("重新发送") }
                .disabled(model.busy)
                .accessibilityIdentifier("login.resend")
        }
    }

    private var changeEmail: some View {
        Button { model.backToEmail() } label: { AccountLink("换一个邮箱") }
            .disabled(model.busy)
            .accessibilityIdentifier("login.changeEmail")
    }
}

/// 登录后先问本机内容归属，再决定发不发送；拒绝了仍能在本机使用。
private struct ConsentStep: View {
    @ObservedObject var model: AccountModel
    let account: SignedInAccount
    @State private var sync: SyncModel
    /// 打开这一页时还没决定过发不发送。
    @State private var asking: Bool?

    init(model: AccountModel, account: SignedInAccount, service: any PairingSync) {
        self.model = model
        self.account = account
        _sync = State(initialValue: SyncModel(service: service))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let status = sync.status, asking != nil {
                if status.authorization == .awaitingDecision {
                    question(status)
                } else {
                    processing(status)
                }
            } else if sync.statusFailed {
                TideNotice(glyph: .close, title: "读不出同步状态", isError: true, actionTitle: "再试一次") {
                    Task { await load() }
                }
                TidePill(title: "先进首页", primary: false, fullWidth: true) { model.close() }
            } else {
                ProgressView("正在读取同步状态")
            }
        }
        .task { await load() }
        .sheet(isPresented: Binding(get: { model.movable != nil }, set: { _ in })) {
            MoveSheet(model: model, account: account)
        }
    }

    private func load() async {
        await sync.refresh()
        guard asking == nil, let status = sync.status else { return }
        asking = status.authorization == .awaitingDecision
        finishIfDecided()
    }

    /// 重新登录原账号时，以前的决定还在，不再问一遍。
    private func finishIfDecided() {
        if asking == false && model.movable == nil { model.close() }
    }

    @ViewBuilder private func question(_ status: SyncStatus) -> some View {
        AccountHeading(title: "要把记录发到服务器吗？",
                       detail: "记录会发到浮标服务器（\(SyncText.shownAddress(account.server))）。")
        ConsentFacts(waiting: SyncText.waitingCount(status))
        if let problem = sync.problem { Text(problem).tideFont(13.5, .semibold).foregroundStyle(Tide.rust) }
        TidePill(title: sync.work == nil ? "允许发送" : "正在处理…", enabled: sync.work == nil, fullWidth: true) {
            Task {
                if await sync.authorize(.allowStorageOnly), sync.status?.processingOffer == nil { model.close() }
            }
        }
        .accessibilityIdentifier("login.allow")
        TidePill(title: "先不发", primary: false, enabled: sync.work == nil, fullWidth: true) {
            Task {
                if await sync.authorize(.declined) {
                    model.notice = "记录只留在这台手机上，记、搜索和提醒照常。可以在设置里改。"
                    model.close()
                }
            }
        }
        .accessibilityIdentifier("login.decline")
        .onChange(of: model.movable) { finishIfDecided() }
    }

    @ViewBuilder private func processing(_ status: SyncStatus) -> some View {
        if status.authorization == .allowStorageOnly, let offer = status.processingOffer {
            AccountHeading(title: "要不要让服务器处理？",
                           detail: "提炼、对话和转写会把相关内容交给下面这些服务。不允许就只存着。")
            ProcessingSection(sync: sync, status: status, offer: offer)
            if let problem = sync.problem { Text(problem).tideFont(13.5, .semibold).foregroundStyle(Tide.rust) }
        }
        TidePill(title: "完成", primary: status.processingAllowed, enabled: sync.work == nil, fullWidth: true) {
            model.close()
        }
        .accessibilityIdentifier("login.done")
        .onChange(of: model.movable) { finishIfDecided() }
    }
}

private struct MoveSheet: View {
    @ObservedObject var model: AccountModel
    let account: SignedInAccount
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            if let content = model.movable {
                VStack(alignment: .leading, spacing: 12) {
                    Text(AccountText.moveTitle(content)).tideFont(20, .semibold).foregroundStyle(Tide.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(AccountText.moveDetail(content)).tideFont(14.5).foregroundStyle(Tide.sub)
                    Text("移进账号后，这些内容会按该账号的上传设置传到服务器。")
                        .tideFont(14.5, .semibold).foregroundStyle(Tide.ink)
                    Text("当前登录：\(account.email ?? "已登录账号")").tideFont(13.5, .semibold).foregroundStyle(Tide.ink)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Tide.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    if let problem = model.problem { AccountProblemCard(problem: problem) }
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                    layout {
                        TidePill(title: "先留在本机", primary: false, enabled: !model.busy, fullWidth: true) {
                            Task { await model.keepLocal() }
                        }
                        .accessibilityIdentifier("login.keep")
                        TidePill(title: model.busy ? "正在移入…" : "放进这个账号", enabled: !model.busy, fullWidth: true) {
                            Task { await model.move() }
                        }
                        .accessibilityIdentifier("login.move")
                    }
                    Text(AccountText.keepNote(content)).tideFont(12.5).foregroundStyle(Tide.sub)
                }
                .padding(Tide.pageMargin)
                .padding(.top, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .tideColumn()
        .background(Tide.paper.ignoresSafeArea())
        // 最大字号下半高浮层会把两个按钮截在外面。
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .interactiveDismissDisabled()
    }
}

// MARK: - 账号页共用的小件

struct AccountHeading: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).tideFont(24, .semibold, relativeTo: .title2).foregroundStyle(Tide.ink)
                .accessibilityAddTraits(.isHeader)
            Text(detail).tideFont(14.5).foregroundStyle(Tide.sub)
        }
    }
}

struct AccountField<Content: View>: View {
    let label: String
    var focused = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).tideFont(12.5).foregroundStyle(Tide.sub).accessibilityHidden(true)
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            content
                .tideFont(16.5)
                .foregroundStyle(Tide.ink)
                .tint(Tide.teal)
                .padding(.horizontal, 14)
                .frame(minHeight: 52)
                .background(Tide.field, in: shape)
                .overlay(shape.strokeBorder(focused ? Tide.teal : .clear, lineWidth: 2))
        }
    }
}

/// 报错和主按钮放在一起：报错一出现就滚到看得见的地方，读屏焦点落到报错上。
private struct LoginOutcome<Action: View>: View {
    let problem: AccountModel.Problem?
    let proxy: ScrollViewProxy
    @ViewBuilder let action: () -> Action
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var reading: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let problem { AccountProblemCard(problem: problem).accessibilityFocused($reading) }
            action()
        }
        .id("login.outcome")
        .task(id: problem) {
            guard problem != nil else { return }
            let large = typeSize.isAccessibilitySize
            if large { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
            // 等键盘收放和新卡片排好版再滚。
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            withAnimation { proxy.scrollTo("login.outcome", anchor: large ? .top : nil) }
            reading = true
        }
    }
}

struct AccountProblemCard: View {
    let problem: AccountModel.Problem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(problem.title).tideFont(15, .semibold).foregroundStyle(Tide.rust)
            if !problem.detail.isEmpty { Text(problem.detail).tideFont(13.5).foregroundStyle(Tide.body) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(problem.codeInvalid ? Tide.err : Tide.warn,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("account.problem")
    }
}

/// 文字链接，点按区至少 44 点高。
struct AccountLink: View {
    let title: String
    var quiet = false

    init(_ title: String, quiet: Bool = false) {
        self.title = title
        self.quiet = quiet
    }

    var body: some View {
        Text(title).tideFont(14.5, .semibold).foregroundStyle(quiet ? Tide.sub : Tide.teal)
            .padding(.horizontal, 4)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}
#endif
