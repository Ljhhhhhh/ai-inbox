import Foundation

// 多用户服务的账号与本机空间。界面只认这里的类型；邮箱、验证码、邀请码和令牌不进日志，也不进任何错误文字。

/// 本机资料空间。默认空间是原来的库（未连接或自托管），每个账号另有一个独立空间。
enum AccountSpaceID: Hashable, Sendable, Codable {
    case standard
    case account(UUID)

    /// "default" 或小写的账号 UUID。指针文件、分享交接、通知标识和账号目录名都用这个写法。
    var key: String {
        switch self {
        case .standard: return "default"
        case .account(let id): return id.uuidString.lowercased()
        }
    }

    /// 只认 "default" 和合法 UUID，别的一律拒绝，所以不会被拼成任意路径。
    init?(key: String) {
        if key == "default" { self = .standard }
        else if let id = UUID(uuidString: key) { self = .account(id) }
        else { return nil }
    }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        guard let space = Self(key: try value.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "unknown space")
        }
        self = space
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(key)
    }
}

enum HostedService {
    /// 登录页默认填的多用户服务地址。
    static let defaultAddress = "https://buoy.plusdoit.com"
}

/// 服务器的首次连接方式。
enum ServerLogin: Equatable, Sendable {
    case pairingCode          // 自己的服务器，用配对码
    case email                // 多用户服务，用邮箱验证码
    case unsupported(String)  // 更新的服务器：请用户更新应用
}

struct ServerProbe: Equatable, Sendable {
    let address: URL
    let serverID: UUID
    let login: ServerLogin
    var privacyURL: URL { address.appendingPathComponent("privacy") }
}

struct EmailCodeSent: Equatable, Sendable {
    let expiresIn: Int
    /// 重发至少等这么久。
    var resendAfter = 60
}

struct SignedInAccount: Equatable, Sendable {
    let accountID: UUID
    var email: String?
    let server: URL
    /// 令牌失效或设备被撤销：内容和待传都还在，请用户重新用邮箱登录。
    var needsSignIn = false

    var space: AccountSpaceID { .account(accountID) }
    var privacyURL: URL { server.appendingPathComponent("privacy") }
}

struct AccountQuota: Equatable, Sendable, Codable {
    var dailyModelCalls: Int
    var dailySocialCalls: Int
    var monthlyTranscribeMinutes: Int
    var storageBytes: Int64
}

/// 等级与额度。服务端不返回费用金额，界面也不显示。
struct AccountStatus: Equatable, Sendable, Codable {
    let accountID: UUID
    var email: String?
    var plan: String
    var limits: AccountQuota
    var used: AccountQuota
    var dailyResetsAt: Date?
    var monthlyResetsAt: Date?
    var monthlyAllowanceUsedUp: Bool
    var servicePaused: Bool
    var fetchedAt: Date
}

/// 还只在本机的内容。
struct PendingUploads: Equatable, Sendable {
    var records = 0      // 有改动没被服务器确认的记录
    var attachments = 0  // 其中还没传完的原件
    var recordings = 0   // 只在本机、还没收进记录的录音和文件
    var hasDraft = false

    var isEmpty: Bool { records == 0 && attachments == 0 && recordings == 0 && !hasDraft }
}

enum SignOutResult: Equatable, Sendable {
    /// `keptOnDevice`：未传内容留在原账号空间，重新登录这个账号后继续传。
    case signedOut(keptOnDevice: Bool)
    /// 什么都没改。界面列出摘要，让用户选「等它传完」「导出」或带 `leavingPendingOnDevice: true` 再退。
    case needsConfirmation(PendingUploads)
}

enum AccountDeletionResult: Equatable, Sendable {
    case deleted
    /// 请求发出去了，没收到可信的结果。本机内容原样保留；界面如实说不确定。
    case uncertain
}

/// 默认空间里可以移进当前账号的内容。
struct LocalContent: Equatable, Sendable {
    var records = 0
    var recordings = 0
    var hasDraft = false
    /// 用户选过「以后再说」：不再主动弹出，设置里仍可移入。
    var postponed = false

    var isEmpty: Bool { records == 0 && recordings == 0 && !hasDraft }
}

struct MoveResult: Equatable, Sendable {
    var moved = 0
    /// 账号里已经有另一份草稿，默认空间的草稿留在原处没动。
    var draftKept = false
}

enum AccountError: LocalizedError, Equatable {
    case invalidAddress
    case invalidEmail
    case emailLoginUnavailable   // 这台服务器没有开邮箱登录
    case serverNotReady          // 服务端还没更新到支持 iPhone：没发验证码，本机内容没动
    case useEmailLogin           // 多用户服务不能用配对码直接连到默认空间
    case loginFailed
    case rateLimited(retryAfter: Int)
    case clientUpgradeRequired
    case accountMismatch         // 服务器前后说的账号不一致，什么都没有写
    case differentLibrary
    case offline
    case serverUnavailable
    case needsSignIn
    case notSignedIn             // 当前不在账号空间里
    case confirmationMismatch    // 注销确认词或邮箱不对，服务器和本机都没有删
    case busy
    case credentials
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidAddress: return "请输入 HTTPS 服务器地址。"
        case .invalidEmail: return "请检查邮箱写法。"
        case .emailLoginUnavailable: return "这台服务器不支持邮箱登录。连自己的服务器请用配对码。"
        case .serverNotReady: return "这个服务还没更新到支持 iPhone。"
        case .useEmailLogin: return "这台服务器请用邮箱验证码登录。"
        case .loginFailed: return ServiceErrorCode.message(for: ServiceErrorCode.loginFailed)
        case .rateLimited(let seconds): return "发得太频繁了，请 \(seconds) 秒后再试。"
        case .clientUpgradeRequired: return ServiceErrorCode.message(for: ServiceErrorCode.clientUpgradeRequired)
        case .accountMismatch: return "服务器返回的账号对不上，没有登录。请重新获取验证码。"
        case .differentLibrary: return "服务器与本机绑定的资料库不同。"
        case .offline: return "现在连不上网络，请稍后再试。"
        case .serverUnavailable: return "服务器暂时无法执行此操作，请稍后再试。"
        case .needsSignIn: return "登录已失效，请重新登录。本机内容和待传都还在。"
        case .notSignedIn: return "当前没有登录账号。"
        case .confirmationMismatch: return "核对信息不符，服务器和本机数据都没有删除。"
        case .busy: return "正在处理上一项操作，请稍后再试。"
        case .credentials: return "本机钥匙串暂不可用，请解锁设备后重试。"
        case .invalidResponse: return "服务器返回无法识别的数据。"
        }
    }
}

/// 多用户服务新增的错误码。都不自动重试；能不能手动重试看各自的文案。
enum ServiceErrorCode {
    static let loginFailed = "login_failed"
    static let clientUpgradeRequired = "client_upgrade_required"
    static let storageFull = "storage_full"
    static let outputTruncated = "output_truncated"
    static let aiBudgetExceeded = "ai_budget_exceeded"
    static let providerBudgetExceeded = "provider_budget_exceeded"
    static let transcriptionBudgetExceeded = "transcription_budget_exceeded"
    static let servicePaused = "service_paused"

    static let budget: Set<String> = [aiBudgetExceeded, providerBudgetExceeded, transcriptionBudgetExceeded, servicePaused]
    static let neverAutoRetried: Set<String> = budget.union([loginFailed, clientUpgradeRequired, storageFull, outputTruncated])

    /// 没有服务端文案时用的说法，和 Mac 一致。未知码返回 nil。
    static func message(for code: String) -> String? {
        switch code {
        case loginFailed: return "验证码无效或已过期，请重新获取。"
        case clientUpgradeRequired: return "请先更新应用再登录。"
        case storageFull: return "附件空间已用完，原件还在本机。释放空间后可以手动重试上传。"
        case outputTruncated: return "内容超过单次输出上限，原文已保留，可以手动重试。"
        case aiBudgetExceeded: return "智能处理额度已用完，收录、搜索和提醒照常，恢复后可以手动重试。"
        case providerBudgetExceeded: return "当天的链接解析次数已用完，恢复后可以手动重试，也可以手动补充正文。"
        case transcriptionBudgetExceeded: return "本月的语音转写时长已用完，录音已保留，下月恢复后可以手动重试。"
        case servicePaused: return "服务本月暂停智能处理，收录、搜索和提醒照常，下月恢复后可以手动重试。"
        default: return nil
        }
    }
}

extension Notification.Name {
    /// 当前空间换了。界面丢掉手里的库、同步和媒体对象，重新取当前空间的那一套。
    static let accountSpaceChanged = Notification.Name("app.fubiao.account.spaceChanged")
}

protocol AccountAccess: Sendable {
    /// 现在打开的是哪个空间。换了空间会发 `.accountSpaceChanged`。
    func currentSpace() async -> AccountSpaceID
    /// 当前账号在本机的资料，离线可读；默认空间为 nil。
    func signedInAccount() async -> SignedInAccount?

    func probe(address: String) async throws -> ServerProbe
    /// 邮箱能不能登录，回应都一样；界面写「如果这个邮箱可以登录，验证码已发出」。
    func requestEmailCode(_ server: ServerProbe, email: String, inviteCode: String?) async throws -> EmailCodeSent
    /// 成功即切到该账号的空间。能不能上传仍要另外征得同意（`PairingSync.status`）。
    /// 响应丢了用同样的参数再调一次。
    func signIn(_ server: ServerProbe, email: String, code: String, inviteCode: String?,
                deviceName: String, enableReminders: Bool) async throws -> SignedInAccount

    /// 问服务器等级、额度和暂停状态。
    func accountStatus() async throws -> AccountStatus
    /// 上次取到的那份，离线可显示。
    func cachedAccountStatus() async -> AccountStatus?

    func pendingUploads() async throws -> PendingUploads
    /// 全部传完：清掉该账号的本机缓存和令牌。还有未传内容且 `leavingPendingOnDevice` 为 false：什么都不改。
    func signOut(leavingPendingOnDevice: Bool) async throws -> SignOutResult
    /// `confirmation` 必须是「注销账号」。服务器确认删除后才清本机；明确没删时抛错。
    func deleteAccount(confirmation: String, email: String?) async throws -> AccountDeletionResult
    /// 当前账号的完整导出 ZIP，放在临时目录，分享或另存后由调用方删掉。
    func exportArchive() async throws -> URL

    /// 默认空间里可移进当前账号的内容；没有（或默认空间连着自己的服务器、或现在就在默认空间）返回 nil。
    func localContentToMove() async throws -> LocalContent?
    /// 只在用户确认后调用。中断后再调一次即可，不重复也不丢。
    func moveLocalContent() async throws -> MoveResult
    func postponeMovingLocalContent() async throws
}

/// 给界面预览和测试用的内存实现：改这些属性就能走到每种状态。
actor InMemoryAccountAccess: AccountAccess {
    static let hosted = URL(string: "https://account.example.invalid")!
    static let code = "123456"

    var space = AccountSpaceID.standard
    var login = ServerLogin.email
    var account: SignedInAccount?
    var status: AccountStatus?
    var pending = PendingUploads()
    var movable = LocalContent()
    var deletion = AccountDeletionResult.deleted
    /// 下一次会失败的操作抛出它，然后清掉。
    var failure: AccountError?
    private var accounts: [String: UUID] = [:]

    func set(login: ServerLogin? = nil, pending: PendingUploads? = nil, movable: LocalContent? = nil,
             status: AccountStatus? = nil, deletion: AccountDeletionResult? = nil, failure: AccountError? = nil,
             needsSignIn: Bool? = nil) {
        if let login { self.login = login }
        if let pending { self.pending = pending }
        if let movable { self.movable = movable }
        if let status { self.status = status }
        if let deletion { self.deletion = deletion }
        if let failure { self.failure = failure }
        if let needsSignIn { account?.needsSignIn = needsSignIn }
    }

    private func check() throws {
        if let failure {
            self.failure = nil
            throw failure
        }
    }

    private func required() throws -> SignedInAccount {
        guard let account else { throw AccountError.notSignedIn }
        return account
    }

    private func move(to space: AccountSpaceID) {
        self.space = space
        NotificationCenter.default.post(name: .accountSpaceChanged, object: nil)
    }

    func currentSpace() -> AccountSpaceID { space }
    func signedInAccount() -> SignedInAccount? { account }

    func probe(address: String) throws -> ServerProbe {
        try check()
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), url.host != nil else {
            throw AccountError.invalidAddress
        }
        return ServerProbe(address: url, serverID: UUID(uuidString: "2898fd9f-e6fe-4dd3-a100-c664a63f9ccb")!, login: login)
    }

    func requestEmailCode(_ server: ServerProbe, email: String, inviteCode: String?) throws -> EmailCodeSent {
        try check()
        guard server.login == .email else { throw AccountError.emailLoginUnavailable }
        guard email.contains("@") else { throw AccountError.invalidEmail }
        return EmailCodeSent(expiresIn: 600)
    }

    func signIn(_ server: ServerProbe, email: String, code: String, inviteCode: String?,
                deviceName: String, enableReminders: Bool) throws -> SignedInAccount {
        try check()
        guard code == Self.code else { throw AccountError.loginFailed }
        let id = accounts[email.lowercased()] ?? UUID()
        accounts[email.lowercased()] = id
        let signedIn = SignedInAccount(accountID: id, email: email, server: server.address)
        account = signedIn
        if status?.accountID != id {
            status = AccountStatus(
                accountID: id, email: email, plan: "体验",
                limits: .init(dailyModelCalls: 100, dailySocialCalls: 5, monthlyTranscribeMinutes: 60, storageBytes: 1 << 30),
                used: .init(dailyModelCalls: 3, dailySocialCalls: 0, monthlyTranscribeMinutes: 2, storageBytes: 52_428),
                dailyResetsAt: Date().addingTimeInterval(3600), monthlyResetsAt: Date().addingTimeInterval(86_400 * 7),
                monthlyAllowanceUsedUp: false, servicePaused: false, fetchedAt: Date())
        }
        move(to: signedIn.space)
        return signedIn
    }

    func accountStatus() throws -> AccountStatus {
        try check()
        _ = try required()
        guard let status else { throw AccountError.serverUnavailable }
        return status
    }

    func cachedAccountStatus() -> AccountStatus? { account == nil ? nil : status }

    func pendingUploads() throws -> PendingUploads {
        try check()
        return pending
    }

    func signOut(leavingPendingOnDevice: Bool) throws -> SignOutResult {
        try check()
        _ = try required()
        if !pending.isEmpty && !leavingPendingOnDevice { return .needsConfirmation(pending) }
        let kept = !pending.isEmpty
        account = nil
        move(to: .standard)
        return .signedOut(keptOnDevice: kept)
    }

    func deleteAccount(confirmation: String, email: String?) throws -> AccountDeletionResult {
        try check()
        let signedIn = try required()
        guard confirmation == "注销账号",
              signedIn.email == nil || email?.lowercased() == signedIn.email?.lowercased() else {
            throw AccountError.confirmationMismatch
        }
        if deletion == .deleted {
            account = nil
            move(to: .standard)
        }
        return deletion
    }

    func exportArchive() throws -> URL {
        try check()
        _ = try required()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fubiao-export-preview.zip")
        try Data([0x50, 0x4b, 0x05, 0x06] + [UInt8](repeating: 0, count: 18)).write(to: url)  // an empty ZIP
        return url
    }

    func localContentToMove() throws -> LocalContent? {
        try check()
        return account == nil || movable.isEmpty ? nil : movable
    }

    func moveLocalContent() throws -> MoveResult {
        try check()
        _ = try required()
        let result = MoveResult(moved: movable.records + movable.recordings)
        movable = LocalContent()
        return result
    }

    func postponeMovingLocalContent() throws {
        try check()
        movable.postponed = true
    }
}
