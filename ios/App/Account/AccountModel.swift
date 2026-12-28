import Combine
import Foundation

/// 账号界面的状态。放在应用层：换空间时首页整套重建，登录流程和结果提示不能跟着丢。
/// 邮箱、验证码和邀请码不进日志，也不进错误文字。
@MainActor final class AccountModel: ObservableObject {
    enum Step: Equatable { case email, code, consent }

    struct Problem: Equatable {
        let title: String
        var detail = ""
        var codeInvalid = false
    }

    enum Sheet: String, Identifiable {
        case signOut, delete
        var id: String { rawValue }
    }

    enum SignOutStage: Equatable {
        case checking
        case confirm
        case pending(PendingUploads)
        case unreadable
    }

    static let deletePhrase = "注销账号"
    static let codeLength = 6
    static let codeLifetime: TimeInterval = 600
    private static let draftKey = "account.login.draft"

    // MARK: 登录流程

    @Published var presented = false
    @Published private(set) var step = Step.email
    @Published var address = HostedService.defaultAddress
    @Published var email = ""
    @Published var invite = ""
    @Published var code = "" {
        didSet {
            let digits = String(code.filter { $0.isASCII && $0.isNumber }.prefix(Self.codeLength))
            if digits != code { code = digits } else if code != oldValue && !code.isEmpty { problem = nil }
        }
    }
    @Published var reminders = true
    @Published private(set) var busy = false
    @Published var problem: Problem?
    @Published private(set) var resendAt: Date?
    /// 登录成功后问要不要移入的本机内容。
    @Published var movable: LocalContent?

    // MARK: 当前账号

    @Published private(set) var account: SignedInAccount?
    @Published private(set) var status: AccountStatus?
    /// 这份额度是上次取到的，这次没取到新的。
    @Published private(set) var statusStale = false
    /// 默认空间里还没移进来的内容，设置里留一个入口。
    @Published private(set) var leftBehind: LocalContent?
    /// 默认空间是否连着自己的服务器，决定首页要不要给登录入口。
    @Published var serverConnected = false
    /// 换空间以后仍要让人看到的结果。
    @Published var notice: String?

    // MARK: 退出、注销和导出

    @Published var sheet: Sheet?
    @Published private(set) var signOutStage = SignOutStage.checking
    @Published var deleteEmail = ""
    @Published var deleteConfirmation = ""
    @Published private(set) var sheetProblem: String?
    @Published private(set) var exporting = false
    /// 设置页看到它变真就打开「还没传完的」。
    @Published var wantsPending = false

    /// 换空间前让页面把没落盘的输入和录音写完；首页出现时登记。
    var beforeSwitch: (@MainActor () async -> Void)?

    private let access: @MainActor () throws -> any AccountAccess
    private let defaults: UserDefaults
    private let now: () -> Date
    private var server: ServerProbe?

    init(access: @escaping @MainActor () throws -> any AccountAccess, defaults: UserDefaults = .standard,
         now: @escaping () -> Date = Date.init) {
        self.access = access
        self.defaults = defaults
        self.now = now
    }

    static func validEmail(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty && value.count <= 254
            && !value.contains(where: \.isWhitespace)
    }

    var canSend: Bool {
        !busy && Self.validEmail(email) && !address.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var canSignIn: Bool { !busy && code.count == Self.codeLength }

    func resendWait(at date: Date) -> Int {
        max(0, Int((resendAt?.timeIntervalSince(date) ?? 0).rounded(.up)))
    }

    /// 这时收掉登录页或浮层，结果就看不到了，归属和授权两问也会跳过。
    var mustStayUp: Bool { busy || (presented && step == .consent) || (sheet != nil && exporting) }

    /// 打开登录页。重新登录时填好原来的地址和邮箱。
    func present(again account: SignedInAccount? = nil) {
        step = .email
        problem = nil
        movable = nil
        code = ""
        server = nil
        notice = nil
        if let account {
            address = account.server.absoluteString
            email = account.email ?? ""
            invite = ""
        }
        presented = true
    }

    func close() {
        presented = false
        step = .email
        code = ""
        problem = nil
        movable = nil
        defaults.removeObject(forKey: Self.draftKey)
    }

    func backToEmail() {
        guard !busy else { return }
        step = .email
        code = ""
        problem = nil
        saveDraft(sentAt: nil)
    }

    /// 发验证码；已经在验证码页时就是重发。
    func sendCode() async {
        guard canSend else { return }
        busy = true
        defer { busy = false }
        problem = nil
        do {
            let access = try access()
            let server = try await access.probe(address: address)
            switch server.login {
            case .email: break
            case .pairingCode: throw AccountError.emailLoginUnavailable
            case .unsupported: throw AccountError.clientUpgradeRequired
            }
            let invite = self.invite.trimmingCharacters(in: .whitespacesAndNewlines)
            let sent = try await access.requestEmailCode(server, email: email, inviteCode: invite.isEmpty ? nil : invite)
            self.server = server
            resendAt = now().addingTimeInterval(TimeInterval(sent.resendAfter))
            code = ""
            step = .code
            saveDraft(sentAt: now())
        } catch {
            if case .rateLimited(let seconds) = error as? AccountError {
                resendAt = now().addingTimeInterval(TimeInterval(seconds))
            }
            problem = Self.problem(for: error)
        }
    }

    /// 成功即换到账号空间；之后依次问本机内容和发送授权。
    func signIn(deviceName: String) async {
        guard canSignIn else { return }
        busy = true
        defer { busy = false }
        problem = nil
        do {
            let access = try access()
            let server: ServerProbe
            if let known = self.server { server = known } else { server = try await access.probe(address: address) }
            await beforeSwitch?()
            let invite = self.invite.trimmingCharacters(in: .whitespacesAndNewlines)
            account = try await access.signIn(server, email: email, code: code, inviteCode: invite.isEmpty ? nil : invite,
                                              deviceName: deviceName, enableReminders: reminders)
            self.server = nil
            status = nil
            notice = nil
            code = ""
            // 退出后换人打开登录页，不该看到上一个人的邮箱和邀请码。
            email = ""
            self.invite = ""
            defaults.removeObject(forKey: Self.draftKey)
            let content = (try? await access.localContentToMove()) ?? nil
            leftBehind = content
            movable = content?.postponed == false ? content : nil
            step = .consent
        } catch {
            problem = Self.problem(for: error)
        }
    }

    /// 设置里再次打开移入确认。
    func offerMove() {
        guard let leftBehind else { return }
        step = .consent
        problem = nil
        movable = leftBehind
        presented = true
    }

    func move() async {
        guard movable != nil, !busy else { return }
        busy = true
        defer { busy = false }
        problem = nil
        do {
            await beforeSwitch?()
            let result = try await access().moveLocalContent()
            var text = result.moved > 0 ? "已移入 \(result.moved) 条。" : "已移入当前账号。"
            if result.draftKept { text += "账号里已经有一份草稿，本机那份留在原处。" }
            notice = text
            movable = nil
            leftBehind = nil
        } catch {
            problem = Problem(title: "没能移入", detail: "本机内容还在原处。\(Self.describe(error))")
        }
    }

    func keepLocal() async {
        guard !busy else { return }
        try? await access().postponeMovingLocalContent()
        leftBehind?.postponed = true
        movable = nil
    }

    // MARK: - 当前账号

    /// 启动和每次换空间后重读。
    func load() async {
        guard let access = try? access() else { return }
        let current = await access.signedInAccount()
        if current?.accountID != account?.accountID {
            status = nil
            statusStale = false
            leftBehind = nil
            wantsPending = false
        }
        account = current
        if current != nil {
            if status == nil { status = await access.cachedAccountStatus() }
            // 要打开默认空间那个库来数；登录和移入进行中由它们自己更新，别同时开两次。
            if !busy { leftBehind = (try? await access.localContentToMove()) ?? nil }
        }
    }

    /// 进设置页时问一次额度。
    func refreshStatus() async {
        guard account != nil, let access = try? access() else { return }
        account = await access.signedInAccount()
        do {
            status = try await access.accountStatus()
            statusStale = false
        } catch {
            statusStale = true
            account = await access.signedInAccount()
        }
    }

    // MARK: - 退出

    func askSignOut() {
        signOutStage = .checking
        sheetProblem = nil
        sheet = .signOut
        Task { await checkPending() }
    }

    func checkPending() async {
        do {
            let pending = try await access().pendingUploads()
            signOutStage = pending.isEmpty ? .confirm : .pending(pending)
        } catch {
            signOutStage = .unreadable
        }
    }

    /// 「等它传完」：同步一次再看还剩什么。
    func waitForUpload(_ sync: () async -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        sheetProblem = nil
        await sync()
        await checkPending()
        switch signOutStage {
        case .confirm: sheetProblem = "都传完了，现在可以安全退出。"
        case .pending(let left): sheetProblem = left.records > 0 ? "还没传完。可以打开查看原因。" : "记录都传完了。"
        default: break
        }
    }

    func signOut(leavingPending: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        sheetProblem = nil
        do {
            await beforeSwitch?()
            switch try await access().signOut(leavingPendingOnDevice: leavingPending) {
            case .needsConfirmation(let pending):
                signOutStage = .pending(pending)
                sheetProblem = "刚发现还有没传完的内容，什么都没改。"
            case .signedOut(let kept):
                leave(kept ? "已退出。没传完的内容留在原账号里，重新登录这个账号后继续传。" : "已退出登录。")
            }
        } catch {
            sheetProblem = "退出没成功，本机内容还在。\(Self.describe(error))"
        }
    }

    private func leave(_ text: String) {
        sheet = nil
        account = nil
        status = nil
        leftBehind = nil
        notice = text
    }

    // MARK: - 注销

    func askDelete() {
        deleteEmail = ""
        deleteConfirmation = ""
        sheetProblem = nil
        sheet = .delete
    }

    var canDelete: Bool {
        guard !busy, let account,
              deleteConfirmation.trimmingCharacters(in: .whitespaces) == Self.deletePhrase else { return false }
        guard let email = account.email, !email.isEmpty else { return true }
        return deleteEmail.trimmingCharacters(in: .whitespaces).lowercased() == email.lowercased()
    }

    func deleteAccount() async {
        guard canDelete else { return }
        busy = true
        defer { busy = false }
        sheetProblem = nil
        do {
            await beforeSwitch?()
            let email = deleteEmail.trimmingCharacters(in: .whitespaces)
            switch try await access().deleteAccount(confirmation: Self.deletePhrase, email: email.isEmpty ? nil : email) {
            case .deleted:
                leave("账号已注销，服务器和本机数据已清除。")
            case .uncertain:
                sheetProblem = "不确定服务器有没有删掉，本机内容还在。联网后可以重新登录查看，或稍后再试一次。"
            }
        } catch AccountError.offline {
            sheetProblem = "连不上服务器，注销没有执行。服务器和本机数据都还在。"
        } catch {
            sheetProblem = "注销没成功，本机数据还在。\(Self.describe(error))"
        }
    }

    // MARK: - 导出

    /// 返回临时目录里的 ZIP；用完由调用方删掉。
    func exportArchive() async -> URL? {
        guard !exporting else { return nil }
        exporting = true
        defer { exporting = false }
        sheetProblem = nil
        do {
            let file = try await access().exportArchive()
            // 连接断在两个分块之间时系统当作下载成功，残缺的包不能交出去。
            guard Self.isWholeZip(file) else {
                try? FileManager.default.removeItem(at: file)
                throw AccountError.offline
            }
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyyMMdd"
            let named = file.deletingLastPathComponent().appendingPathComponent("fubiao-\(format.string(from: now())).zip")
            try? FileManager.default.removeItem(at: named)
            return (try? FileManager.default.moveItem(at: file, to: named)) == nil ? file : named
        } catch {
            let text = "导出没成功。\(Self.describe(error))"
            if sheet == nil { notice = text } else { sheetProblem = text }
            return nil
        }
    }

    /// ZIP 的目录写在最后，收全了就一定以它的结束记录收尾（我们的服务端不写注释）。
    static func isWholeZip(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size >= 22, (try? handle.seek(toOffset: size - 22)) != nil,
              let end = try? handle.readToEnd() else { return false }
        return end.starts(with: [0x50, 0x4b, 0x05, 0x06]) && end.suffix(2).elementsEqual([0, 0])
    }

    // MARK: - 切去看邮件时应用被系统收掉，回来还在

    private struct Draft: Codable {
        let address: String, email: String, invite: String
        let sentAt: Date?
    }

    private func saveDraft(sentAt: Date?) {
        let draft = Draft(address: address, email: email, invite: invite, sentAt: sentAt)
        defaults.set(try? JSONEncoder().encode(draft), forKey: Self.draftKey)
    }

    /// 启动时调一次：验证码还没过期就回到验证码页。过期的丢掉。登录失效、正在重新登录的人也算。
    func restore() {
        guard !presented, account?.needsSignIn != false,
              let data = defaults.data(forKey: Self.draftKey),
              let draft = try? JSONDecoder().decode(Draft.self, from: data) else { return }
        guard let sentAt = draft.sentAt, now().timeIntervalSince(sentAt) < Self.codeLifetime else {
            defaults.removeObject(forKey: Self.draftKey)
            return
        }
        address = draft.address
        email = draft.email
        invite = draft.invite
        resendAt = sentAt.addingTimeInterval(60)
        step = .code
        presented = true
    }

    // MARK: - 文字

    static func problem(for error: Error) -> Problem {
        switch error as? AccountError {
        case .loginFailed:
            return Problem(title: "验证码不对，或已经过期",
                           detail: "请核对数字，或重新发一封。连续输错 5 次会自动作废。", codeInvalid: true)
        case .rateLimited(let seconds):
            return Problem(title: "发得太频繁了", detail: "请 \(seconds) 秒后再试。")
        case .clientUpgradeRequired:
            return Problem(title: "请先更新浮标再登录", detail: "当前版本和这个服务对不上，更新后再试。")
        case .offline:
            return Problem(title: "现在连不上网络", detail: "检查网络后再试一次。填好的内容还在。")
        case .serverUnavailable:
            return Problem(title: "连不上这台服务器", detail: "请稍后再试，或核对服务器地址。填好的内容还在。")
        case let known?:
            return Problem(title: known.errorDescription ?? "暂时没能登录")
        case nil:
            return Problem(title: "暂时没能登录", detail: "请稍后再试。")
        }
    }

    /// 只用认得的中文说明，不把别的错误文字带到界面上。
    static func describe(_ error: Error) -> String { (error as? AccountError)?.errorDescription ?? "请稍后再试。" }
}
