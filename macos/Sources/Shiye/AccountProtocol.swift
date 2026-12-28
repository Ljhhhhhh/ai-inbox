import Foundation

/// 托管服务端地址配置。默认指向正式托管域名，可通过环境变量 `SHIYE_HOSTED_SERVER` 覆盖。
enum HostedServiceConfig {
    static let defaultHostedServerURL: String? = "https://buoy.plusdoit.com"

    static func resolvedServerURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if let override = environment["SHIYE_HOSTED_SERVER"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return override
        }
        return defaultHostedServerURL
    }
}

/// 本机账号空间标识：默认空间（单人服务或未连服务器）或按 `account_id` 隔离的多用户账号空间。
enum AccountSpaceID: Equatable, Hashable, Codable {
    case `default`
    case account(String)

    private enum CodingKeys: String, CodingKey {
        case kind
        case accountId = "account_id"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "default":
            self = .default
        case "account":
            let raw = try container.decode(String.self, forKey: .accountId)
            guard let normalized = Self.normalizeAccountId(raw) else {
                throw DecodingError.dataCorruptedError(forKey: .accountId, in: container,
                                                       debugDescription: "Invalid account_id")
            }
            self = .account(normalized)
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container,
                                                   debugDescription: "Unknown space kind")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .default:
            try container.encode("default", forKey: .kind)
        case .account(let id):
            try container.encode("account", forKey: .kind)
            try container.encode(id, forKey: .accountId)
        }
    }

    var accountId: String? {
        switch self {
        case .default: return nil
        case .account(let id): return id
        }
    }

    /// 规范化并严格校验 `account_id`（小写 UUID，防止路径穿越和非法文件名）。
    static func normalizeAccountId(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let uuid = UUID(uuidString: trimmed) else { return nil }
        return uuid.uuidString.lowercased()
    }
}

/// 服务端 `/v1/health` 返回的首次连接方式。缺失时按 `pairing` 处理，未知值按 `.other` 兼容保留。
enum LoginMethod: Equatable {
    case pairing
    case email
    case other(String)

    static func parse(_ raw: String?) -> LoginMethod {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return .pairing
        }
        switch value.lowercased() {
        case "pairing": return .pairing
        case "email": return .email
        default: return .other(value)
        }
    }

    var isEmail: Bool { self == .email }
}

struct ServerHealth: Equatable {
    let serverId: String
    let loginMethod: LoginMethod
    let version: String?
    let contractVersion: String?
}

struct EmailCodeReceipt: Equatable {
    let status: String
    let expiresIn: Int
}

struct EmailVerifyReceipt: Equatable {
    let code: String
    let expiresAt: Date?
    let pairingURI: String
    let accountId: String
}

struct PairingClaimReceipt: Equatable {
    let token: String
    let serverId: String
    let accountId: String?
    let isPrimaryReminder: Bool
    let deviceId: UUID
}

struct AccountQuota: Codable, Equatable {
    var dailyModelCalls: Int
    var dailySocialCalls: Int
    var monthlyTranscribeMinutes: Int
    var storageBytes: Int

    init(dailyModelCalls: Int = 0, dailySocialCalls: Int = 0,
         monthlyTranscribeMinutes: Int = 0, storageBytes: Int = 0) {
        self.dailyModelCalls = dailyModelCalls
        self.dailySocialCalls = dailySocialCalls
        self.monthlyTranscribeMinutes = monthlyTranscribeMinutes
        self.storageBytes = storageBytes
    }

    init?(_ json: JSON) {
        guard let model = json.number("daily_model_calls"),
              let social = json.number("daily_social_calls"),
              let transcribe = json.number("monthly_transcribe_minutes"),
              let storage = json.number("storage_bytes") else { return nil }
        dailyModelCalls = model
        dailySocialCalls = social
        monthlyTranscribeMinutes = transcribe
        storageBytes = storage
    }
}

struct AccountInfo: Codable, Equatable {
    var accountId: String
    var email: String?
    var plan: String
    var limits: AccountQuota
    var used: AccountQuota
    var dailyResetsAt: Date?
    var monthlyResetsAt: Date?
    var monthlyAllowanceUsedUp: Bool
    var servicePaused: Bool
    var fetchedAt: Date

    init?(_ json: JSON, fetchedAt: Date = Date()) {
        guard let rawId = json.string("account_id"),
              let accountId = AccountSpaceID.normalizeAccountId(rawId),
              let plan = json.string("plan"),
              let limits = AccountQuota(json.object("limits")),
              let used = AccountQuota(json.object("used")) else { return nil }
        self.accountId = accountId
        self.email = json.string("email")
        self.plan = plan
        self.limits = limits
        self.used = used
        self.dailyResetsAt = json.date("daily_resets_at")
        self.monthlyResetsAt = json.date("monthly_resets_at")
        self.monthlyAllowanceUsedUp = json.flag("monthly_allowance_used_up")
        self.servicePaused = json.flag("service_paused")
        self.fetchedAt = fetchedAt
    }
}

/// 契约新增的多用户与限额错误码分类及兜底提示。
enum ServiceErrorCode {
    static let loginFailed = "login_failed"
    static let clientUpgradeRequired = "client_upgrade_required"
    static let storageFull = "storage_full"
    static let outputTruncated = "output_truncated"
    static let aiBudgetExceeded = "ai_budget_exceeded"
    static let providerBudgetExceeded = "provider_budget_exceeded"
    static let transcriptionBudgetExceeded = "transcription_budget_exceeded"
    static let servicePaused = "service_paused"

    static let budgetCodes: Set<String> = [
        aiBudgetExceeded, providerBudgetExceeded, transcriptionBudgetExceeded, servicePaused,
    ]

    /// 明确不得自动重试的错误码（包括登录失败、版本过旧、空间满、输出截断与各类超额）。
    static let nonAutoRetryableCodes: Set<String> = [
        loginFailed, clientUpgradeRequired, storageFull, outputTruncated,
        aiBudgetExceeded, providerBudgetExceeded, transcriptionBudgetExceeded, servicePaused,
    ]

    static func isNonAutoRetryable(_ code: String?) -> Bool {
        guard let code, !code.isEmpty else { return false }
        return nonAutoRetryableCodes.contains(code)
    }

    static func isBudget(_ code: String?) -> Bool {
        guard let code, !code.isEmpty else { return false }
        return budgetCodes.contains(code)
    }

    static func fallbackMessage(for code: String?) -> String? {
        switch code {
        case loginFailed:
            return "验证码无效或已过期，请重新获取。"
        case clientUpgradeRequired:
            return "请先更新应用再登录。"
        case storageFull:
            return "附件空间已用完，原件还在本机。释放空间后可以手动重试上传。"
        case outputTruncated:
            return "内容超过单次输出上限，原文已保留，可以手动重试。"
        case aiBudgetExceeded:
            return "智能处理额度已用完，收录、搜索和提醒照常，恢复后可以手动重试。"
        case providerBudgetExceeded:
            return "当天的链接解析次数已用完，恢复后可以手动重试，也可以手动补充正文。"
        case transcriptionBudgetExceeded:
            return "本月的语音转写时长已用完，录音已保留，下月恢复后可以手动重试。"
        case servicePaused:
            return "服务本月暂停智能处理，收录、搜索和提醒照常，下月恢复后可以手动重试。"
        default:
            return nil
        }
    }
}

/// 防止邮箱、验证码、邀请码和令牌出现在日志与错误提示中。
enum SecretRedaction {
    private static let placeholder = "[已隐藏]"
    private static let patterns: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?i)Bearer\s+[A-Za-z0-9._~+/=-]+"#),
        try! NSRegularExpression(pattern: #"\bsh[ya]_[A-Za-z0-9_-]{4,}\b"#),
        try! NSRegularExpression(pattern: #"[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+"#),
    ]

    static func sanitize(_ text: String, secrets: [String?] = []) -> String {
        var result = text
        for raw in secrets {
            guard let secret = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !secret.isEmpty else { continue }
            result = result.replacingOccurrences(of: secret, with: placeholder, options: .caseInsensitive)
            // 去掉连字符或空格后再替换一次（如配对码/邀请码）
            let compact = secret.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")
            if compact.count >= 4, compact != secret {
                result = result.replacingOccurrences(of: compact, with: placeholder, options: .caseInsensitive)
            }
        }
        for regex in patterns {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: placeholder)
        }
        return result
    }

    static func sanitizeError(_ error: Error, secrets: [String?] = []) -> Error {
        if error is AccountSpaceError || error is SpaceTestInterrupt || error is SpaceDeactivatedError {
            return error
        }
        if var failure = error as? ServerFailure {
            failure.message = sanitize(failure.message, secrets: secrets)
            return failure
        }
        if let failure = error as? ClientFailure {
            return ClientFailure(message: sanitize(failure.message, secrets: secrets))
        }
        return ClientFailure(message: sanitize(error.localizedDescription, secrets: secrets))
    }
}

extension API {
    func fetchHealth() async throws -> ServerHealth {
        do {
            let info = try await request("GET", "/health")
            guard let serverId = info.string("server_id"), !serverId.isEmpty else {
                throw ClientFailure(message: "无法识别服务端编号。")
            }
            return ServerHealth(
                serverId: serverId,
                loginMethod: LoginMethod.parse(info.string("login_method")),
                version: info.string("version"),
                contractVersion: info.string("contract_version")
            )
        } catch {
            throw SecretRedaction.sanitizeError(error, secrets: [token])
        }
    }

    func requestEmailCode(email: String, inviteCode: String? = nil) async throws -> EmailCodeReceipt {
        let cleanedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedInvite = inviteCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedEmail.isEmpty else { throw ClientFailure(message: "请输入邮箱。") }
        var body: JSON = ["email": cleanedEmail]
        if let cleanedInvite, !cleanedInvite.isEmpty { body["invite_code"] = cleanedInvite }
        do {
            let response = try await request("POST", "/auth/email/code", body)
            guard let status = response.string("status") else {
                throw ClientFailure(message: "验证码请求响应无法识别。")
            }
            return EmailCodeReceipt(status: status, expiresIn: response.number("expires_in") ?? 600)
        } catch {
            throw SecretRedaction.sanitizeError(error, secrets: [cleanedEmail, cleanedInvite, token])
        }
    }

    func verifyEmailCode(email: String, code: String, inviteCode: String? = nil) async throws -> EmailVerifyReceipt {
        let cleanedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedInvite = inviteCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedEmail.isEmpty, !cleanedCode.isEmpty else {
            throw ClientFailure(message: "请输入邮箱和验证码。")
        }
        var body: JSON = ["email": cleanedEmail, "code": cleanedCode]
        if let cleanedInvite, !cleanedInvite.isEmpty { body["invite_code"] = cleanedInvite }
        do {
            let response = try await request("POST", "/auth/email/verify", body)
            guard let pairingCode = response.string("code"), !pairingCode.isEmpty,
                  let rawAccountId = response.string("account_id"),
                  let accountId = AccountSpaceID.normalizeAccountId(rawAccountId) else {
                throw ClientFailure(message: "登录验证响应无法识别。")
            }
            return EmailVerifyReceipt(
                code: pairingCode,
                expiresAt: response.date("expires_at"),
                pairingURI: response.string("pairing_uri") ?? "",
                accountId: accountId
            )
        } catch {
            throw SecretRedaction.sanitizeError(error, secrets: [cleanedEmail, cleanedCode, cleanedInvite, token])
        }
    }

    /// 认领配对码。仅在多用户服务下携带 `account_isolation: true`；单人服务不发送该字段以兼容旧服务端。
    func claimPairing(code: String, deviceId: UUID, deviceName: String,
                      includeAccountIsolation: Bool) async throws -> PairingClaimReceipt {
        let cleanedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        var body: JSON = [
            "code": cleanedCode,
            "device_id": deviceId.wire,
            "device_name": deviceName,
            "platform": "macos",
            "app_version": "1.0.0",
            "timezone": TimeZone.current.identifier,
        ]
        if includeAccountIsolation {
            body["account_isolation"] = true
        }
        do {
            let response = try await request("POST", "/pairing/claim", body)
            guard let claimedToken = response.string("token"), !claimedToken.isEmpty,
                  let serverId = response.string("server_id"), !serverId.isEmpty else {
                throw ClientFailure(message: "配对响应无法验证。")
            }
            let accountId: String?
            if let rawAccount = response.string("account_id"), !rawAccount.isEmpty {
                guard let normalized = AccountSpaceID.normalizeAccountId(rawAccount) else {
                    throw ClientFailure(message: "服务器返回的账号编号格式无效。")
                }
                accountId = normalized
            } else {
                accountId = nil
            }
            return PairingClaimReceipt(
                token: claimedToken,
                serverId: serverId,
                accountId: accountId,
                isPrimaryReminder: response.object("device").flag("is_primary_reminder"),
                deviceId: deviceId
            )
        } catch {
            throw SecretRedaction.sanitizeError(error, secrets: [cleanedCode, token])
        }
    }

    func fetchAccount() async throws -> AccountInfo {
        do {
            let response = try await request("GET", "/account")
            guard let info = AccountInfo(response) else {
                throw ClientFailure(message: "账号信息响应无法识别。")
            }
            return info
        } catch {
            throw SecretRedaction.sanitizeError(error, secrets: [token])
        }
    }

    /// 彻底注销当前账号（POST /v1/account/delete，不发 Idempotency-Key）。
    /// 返回经服务端确认并规范化的 `account_id`。
    func deleteAccount(confirm: String = "注销账号", email: String? = nil) async throws -> String {
        var body: JSON = ["confirm": confirm]
        let cleanedEmail = email?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanedEmail, !cleanedEmail.isEmpty {
            body["email"] = cleanedEmail
        }
        do {
            let response = try await request("POST", "/account/delete", body, id: nil)
            guard response.string("status") == "deleted",
                  let rawId = response.string("account_id"),
                  let accountId = AccountSpaceID.normalizeAccountId(rawId) else {
                throw ClientFailure(message: "注销账号响应无法识别。")
            }
            return accountId
        } catch {
            throw SecretRedaction.sanitizeError(error, secrets: [cleanedEmail, token])
        }
    }
}
