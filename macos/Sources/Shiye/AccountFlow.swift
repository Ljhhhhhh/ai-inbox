import Foundation

// MARK: - 邮箱登录状态机与错误映射

struct EmailLoginError: Equatable {
    enum Tone: Equatable {
        case error
        case warning
    }

    let title: String
    let detail: String
    let tone: Tone
    let retryAfterSeconds: Int?

    init(title: String, detail: String, tone: Tone = .error, retryAfterSeconds: Int? = nil) {
        self.title = title
        self.detail = detail
        self.tone = tone
        self.retryAfterSeconds = retryAfterSeconds
    }

    static func map(_ error: Error, secrets: [String?] = []) -> EmailLoginError {
        if let spaceError = error as? AccountSpaceError {
            return EmailLoginError(
                title: "无法完成登录",
                detail: spaceError.errorDescription ?? "本机账号空间校验失败，请重试。",
                tone: .error
            )
        }
        if let failure = error as? ServerFailure {
            switch failure.code {
            case ServiceErrorCode.loginFailed:
                return EmailLoginError(
                    title: "验证码无效或已过期",
                    detail: "请核对数字，或重新发一封。连续输错 5 次会自动作废。",
                    tone: .error
                )
            case "rate_limited":
                let wait = retrySeconds(failure.retryAfter)
                return EmailLoginError(
                    title: "发得太频繁了",
                    detail: "请 \(wait) 秒后再试。",
                    tone: .warning,
                    retryAfterSeconds: wait
                )
            case ServiceErrorCode.clientUpgradeRequired:
                return EmailLoginError(
                    title: "请先更新浮标再登录",
                    detail: "当前版本不支持多账号隔离，更新后再试。",
                    tone: .warning
                )
            case "capability_unavailable":
                return EmailLoginError(
                    title: "这台服务器不支持邮箱登录",
                    detail: "如果连的是自己的服务器，请点右上角「连接自己的服务器」用配对码连接。",
                    tone: .warning
                )
            default:
                if failure.status == 429 {
                    let wait = retrySeconds(failure.retryAfter)
                    return EmailLoginError(
                        title: "发得太频繁了",
                        detail: "请 \(wait) 秒后再试。",
                        tone: .warning,
                        retryAfterSeconds: wait
                    )
                }
                let detail = SecretRedaction.sanitize(failure.message, secrets: secrets)
                return EmailLoginError(
                    title: "没有连上",
                    detail: detail.isEmpty ? "请稍后再试。" : detail,
                    tone: .error
                )
            }
        }
        let detail = SecretRedaction.sanitize(error.localizedDescription, secrets: secrets)
        return EmailLoginError(
            title: "没有连上",
            detail: detail.isEmpty ? "请检查网络和服务器地址后再试。" : detail,
            tone: .error
        )
    }

    private static func retrySeconds(_ retryAfter: TimeInterval?) -> Int {
        guard let retryAfter, retryAfter.isFinite else { return 60 }
        return Int(min(86_400, max(1, ceil(retryAfter))))
    }
}

struct EmailLoginFlow: Equatable {
    enum Step: Equatable {
        case email
        case code
    }

    static let defaultCooldownSeconds = 60
    static let otpLength = 6

    var step: Step = .email
    var serverURL: String
    var email: String = ""
    var inviteCode: String = ""
    var code: String = ""
    var resendCooldownSeconds: Int = 0
    var sending: Bool = false
    var verifying: Bool = false
    var error: EmailLoginError?

    init(serverURL: String = HostedServiceConfig.resolvedServerURL() ?? "") {
        self.serverURL = serverURL
    }

    var trimmedServerURL: String {
        serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedInviteCode: String? {
        let trimmed = inviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var canSendCode: Bool {
        step == .email && !sending && !verifying && resendCooldownSeconds == 0
            && !trimmedServerURL.isEmpty && Self.isValidEmail(trimmedEmail)
    }

    var canResendCode: Bool {
        step == .code && !sending && !verifying && resendCooldownSeconds == 0
            && !trimmedServerURL.isEmpty && Self.isValidEmail(trimmedEmail)
    }

    var canVerifyCode: Bool {
        step == .code && !sending && !verifying && !trimmedServerURL.isEmpty
            && Self.isValidEmail(trimmedEmail) && code.count == Self.otpLength
    }

    var secrets: [String?] {
        [trimmedEmail, code.isEmpty ? nil : code, trimmedInviteCode]
    }

    static func isValidEmail(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return false }
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
              !parts[1].hasPrefix("."), !parts[1].hasSuffix(".") else {
            return false
        }
        return true
    }

    static func sanitizedOTP(_ raw: String) -> String {
        String(raw.filter { $0.isASCII && $0.isNumber }.prefix(otpLength))
    }

    static func antiEnumerationNotice(for email: String) -> String {
        "如果 \(email.trimmingCharacters(in: .whitespacesAndNewlines)) 可以登录，6 位验证码已发出。"
    }

    mutating func updateCode(_ raw: String) {
        let next = Self.sanitizedOTP(raw)
        if next != code {
            code = next
            if error?.title == "验证码无效或已过期" {
                error = nil
            }
        }
    }

    mutating func markCodeSent(cooldown: Int = defaultCooldownSeconds) {
        step = .code
        code = ""
        error = nil
        resendCooldownSeconds = max(0, cooldown)
    }

    mutating func tickCooldown() {
        if resendCooldownSeconds > 0 {
            resendCooldownSeconds -= 1
        }
    }

    mutating func backToEmail() {
        step = .email
        code = ""
        error = nil
    }

    mutating func changeRecipient() {
        resendCooldownSeconds = 0
        error = nil
    }

    mutating func applyError(_ rawError: Error) {
        let mapped = EmailLoginError.map(rawError, secrets: secrets)
        error = mapped
        if let wait = mapped.retryAfterSeconds {
            resendCooldownSeconds = max(resendCooldownSeconds, wait)
        }
    }
}

// MARK: - 账号额度格式化与超额提醒（绝不展示费用金额）

struct QuotaWarning: Equatable, Identifiable {
    let id: String
    let title: String
    let detail: String
}

enum AccountQuotaDisplay {
    struct Metric: Equatable, Identifiable {
        let id: String
        let title: String
        let usedText: String
        let limitText: String
        let unit: String
        let ratio: Double
        let exhausted: Bool

        var valueLabel: String {
            if unit.isEmpty {
                return "\(usedText) / \(limitText)"
            }
            return "\(usedText) / \(limitText) \(unit)"
        }
    }

    static func displayEmail(_ info: AccountInfo?) -> String {
        guard let raw = info?.email?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return "已登录账号"
        }
        return raw
    }

    static func planLabel(_ rawPlan: String) -> String {
        let trimmed = rawPlan.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "体验" : trimmed
    }

    static func ratio(used: Int, limit: Int) -> Double {
        if limit <= 0 { return used > 0 ? 1 : 0 }
        return min(1, max(0, Double(used) / Double(limit)))
    }

    static func isExhausted(used: Int, limit: Int) -> Bool {
        limit > 0 && used >= limit
    }

    static func formatBytes(_ bytes: Int) -> String {
        let safe = max(0, bytes)
        let kb: Double = 1024
        let mb = kb * 1024
        let gb = mb * 1024
        let value = Double(safe)
        if value >= gb {
            let formatted = value / gb
            return formatted.truncatingRemainder(dividingBy: 1) < 0.05
                ? "\(Int(formatted.rounded())) GB"
                : String(format: "%.1f GB", formatted)
        }
        if value >= mb {
            let formatted = value / mb
            return formatted.truncatingRemainder(dividingBy: 1) < 0.05
                ? "\(Int(formatted.rounded())) MB"
                : String(format: "%.1f MB", formatted)
        }
        if value >= kb {
            return "\(Int((value / kb).rounded())) KB"
        }
        return "\(safe) B"
    }

    static func metrics(for info: AccountInfo) -> [Metric] {
        let used = info.used
        let limits = info.limits
        return [
            Metric(
                id: "model",
                title: "今日模型调用",
                usedText: "\(max(0, used.dailyModelCalls))",
                limitText: "\(max(0, limits.dailyModelCalls))",
                unit: "次",
                ratio: ratio(used: used.dailyModelCalls, limit: limits.dailyModelCalls),
                exhausted: isExhausted(used: used.dailyModelCalls, limit: limits.dailyModelCalls)
            ),
            Metric(
                id: "social",
                title: "今日链接解析",
                usedText: "\(max(0, used.dailySocialCalls))",
                limitText: "\(max(0, limits.dailySocialCalls))",
                unit: "次",
                ratio: ratio(used: used.dailySocialCalls, limit: limits.dailySocialCalls),
                exhausted: isExhausted(used: used.dailySocialCalls, limit: limits.dailySocialCalls)
            ),
            Metric(
                id: "transcribe",
                title: "本月语音转写",
                usedText: "\(max(0, used.monthlyTranscribeMinutes))",
                limitText: "\(max(0, limits.monthlyTranscribeMinutes))",
                unit: "分钟",
                ratio: ratio(used: used.monthlyTranscribeMinutes, limit: limits.monthlyTranscribeMinutes),
                exhausted: isExhausted(used: used.monthlyTranscribeMinutes, limit: limits.monthlyTranscribeMinutes)
            ),
            Metric(
                id: "storage",
                title: "附件空间",
                usedText: formatBytes(used.storageBytes),
                limitText: formatBytes(limits.storageBytes),
                unit: "",
                ratio: ratio(used: used.storageBytes, limit: limits.storageBytes),
                exhausted: isExhausted(used: used.storageBytes, limit: limits.storageBytes)
            ),
        ]
    }

    static func warnings(for info: AccountInfo, timezone: String = "Asia/Shanghai") -> [QuotaWarning] {
        var result: [QuotaWarning] = []
        let dailyReset = info.dailyResetsAt.map { displayDate($0, timezone: timezone) } ?? "次日 00:00"
        let monthlyReset = info.monthlyResetsAt.map { displayDate($0, timezone: timezone) } ?? "下月 1 日"

        if info.servicePaused {
            result.append(QuotaWarning(
                id: "service_paused",
                title: "服务本月暂停智能处理",
                detail: "将于 \(monthlyReset) 恢复。收录、全文搜索和提醒照常，恢复后可手动重试。"
            ))
            return result
        }
        if info.monthlyAllowanceUsedUp {
            result.append(QuotaWarning(
                id: "monthly_allowance",
                title: "本月智能处理额度已用完",
                detail: "将于 \(monthlyReset) 恢复。收录、全文搜索和提醒照常，恢复后可手动重试。"
            ))
        }
        if isExhausted(used: info.used.dailyModelCalls, limit: info.limits.dailyModelCalls) {
            result.append(QuotaWarning(
                id: "daily_model",
                title: "今日模型调用已用完",
                detail: "将于 \(dailyReset) 恢复。收录、全文搜索和提醒照常，恢复后可手动重试。"
            ))
        }
        if isExhausted(used: info.used.dailySocialCalls, limit: info.limits.dailySocialCalls) {
            result.append(QuotaWarning(
                id: "daily_social",
                title: "今日链接解析已用完",
                detail: "将于 \(dailyReset) 恢复。收录、全文搜索和提醒照常，恢复后可手动重试。"
            ))
        }
        if isExhausted(used: info.used.monthlyTranscribeMinutes, limit: info.limits.monthlyTranscribeMinutes) {
            result.append(QuotaWarning(
                id: "monthly_transcribe",
                title: "本月语音转写已用完",
                detail: "录音会保留，将于 \(monthlyReset) 恢复。收录、全文搜索和提醒照常，恢复后可手动重试。"
            ))
        }
        if isExhausted(used: info.used.storageBytes, limit: info.limits.storageBytes) {
            result.append(QuotaWarning(
                id: "storage_full",
                title: "附件空间已满",
                detail: "文字和链接照常保存，已有附件原件留在本机。释放空间后可手动重试上传。"
            ))
        }
        return result
    }

    static func syncTimeText(_ date: Date?) -> String {
        guard let date else { return "尚未完成首次同步" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans")
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "M 月 d 日 HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - 退出登录策略分支（已确认规则 #1）

enum SignOutDialogState: Equatable {
    case confirmClean
    case confirmPending(count: Int, reason: String?)
    case confirmDrafts
    case clearedAfterWait
    case unverifiablePending(reason: String)

    static func resolve(summaryResult: Result<PendingUploadSummary, Error>) -> SignOutDialogState {
        switch summaryResult {
        case .success(let summary):
            if summary.totalPending == 0 {
                return summary.hasDrafts ? .confirmDrafts : .confirmClean
            }
            return .confirmPending(count: summary.totalPending, reason: nil)
        case .failure(let error):
            return .unverifiablePending(reason: error.localizedDescription)
        }
    }

    static func afterWaitSync(summaryResult: Result<PendingUploadSummary, Error>,
                              fallbackReason: String?) -> SignOutDialogState {
        switch summaryResult {
        case .success(let summary):
            if summary.totalPending == 0 {
                return summary.hasDrafts ? .confirmDrafts : .clearedAfterWait
            }
            let detail = fallbackReason?.trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = detail.flatMap { $0.isEmpty ? nil : $0 } ?? "仍有内容未能上传，请检查网络后重试。"
            return .confirmPending(count: summary.totalPending, reason: reason)
        case .failure(let error):
            return .unverifiablePending(reason: error.localizedDescription)
        }
    }
}

// MARK: - 彻底注销账号状态机

struct AccountDeleteFlow: Equatable {
    static let confirmPhrase = "注销账号"

    var confirmText: String = ""
    var emailText: String = ""
    var boundEmail: String?
    var deleting: Bool = false
    var error: String?

    init(boundEmail: String? = nil) {
        self.boundEmail = boundEmail
    }

    var normalizedBoundEmail: String? {
        guard let raw = boundEmail?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    var emailToSend: String? {
        let trimmed = emailText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var emailMatches: Bool {
        guard let expected = normalizedBoundEmail else { return true }
        return emailText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == expected.lowercased()
    }

    var canSubmit: Bool {
        !deleting && confirmText == Self.confirmPhrase && emailMatches
    }

    func mapError(_ error: Error) -> String {
        let secrets: [String?] = [emailText, boundEmail]
        if let spaceError = error as? AccountSpaceError {
            return SecretRedaction.sanitize(
                spaceError.errorDescription ?? "当前账号空间校验失败，未删除任何本机数据。",
                secrets: secrets
            )
        }
        if let failure = error as? ServerFailure {
            if failure.status == 400 || failure.code == "validation_error" {
                return normalizedBoundEmail != nil
                    ? "核对信息不符，请确认邮箱和「注销账号」填写无误。服务器和本机数据都没有删除。"
                    : "确认词不正确，请完整输入「注销账号」。服务器和本机数据都没有删除。"
            }
            if failure.status == 503 || failure.code == "capability_unavailable" {
                return "当前服务器不支持在线注销账号。本机数据没有删除，请联系管理员或稍后再试。"
            }
            if failure.status == 401 || failure.code == "unauthorized" || failure.code == "device_revoked" {
                return "登录状态已失效，未能确认注销结果。本机数据已保留，请重新登录后再操作。"
            }
            let detail = SecretRedaction.sanitize(failure.message, secrets: secrets)
            return detail.isEmpty ? "注销没有成功，本机数据没有删除，请稍后再试。" : detail
        }
        let detail = SecretRedaction.sanitize(error.localizedDescription, secrets: secrets)
        return detail.isEmpty ? "网络暂时不通，注销没有完成，本机数据没有删除。" : detail
    }
}

// MARK: - 隐私政策（与 docs/privacy-policy.md 同步）

enum AccountPrivacyPolicy {
    static let title = "浮标隐私政策"
    static let effectiveDate = "2026 年 12 月 26 日"
    static let intro = "本政策说明「浮标」收集哪些信息、如何存储与处理、哪些内容会发送给第三方服务商，以及你如何随时带走或彻底删除自己的数据。"

    static let sections: [(title: String, paragraphs: [String])] = [
        (
            title: "1. 我们收集的信息与系统权限",
            paragraphs: [
                "账号与登录信息：电子邮箱地址、邀请码使用记录、登录验证码的带密钥摘要（服务端不保存验证码明文），以及用于防刷限流的请求频率记录。",
                "设备信息：客户端生成的设备标识、设备名称、系统平台、应用版本、时区、通知权限状态和最近在线时间，用于多端同步、设备管理和到点提醒状态判断。",
                "你主动收录与产生的内容：文字、网页与社媒链接、笔记、语音录音及转写文本、图片和文档附件、单条记录对话、跨记录问答、待办状态与提醒安排，以及个性化设置。",
                "客户端系统权限：仅在使用对应功能时申请麦克风、系统通知、相机以及相册与文件选择权限。拒绝非必要权限不影响文字与链接收录。"
            ]
        ),
        (
            title: "2. 境内存储与独立隔离",
            paragraphs: [
                "托管服务的数据库与附件均存储在中华人民共和国境内服务器。",
                "在多用户托管模式下，每位用户在数据库中拥有独立 schema（独立表空间）和独立磁盘附件目录，与其他用户的数据在查询范围和文件路径上彼此隔离。",
                "你也可以自行部署单人自托管版本，把全部数据留在自己的服务器上。"
            ]
        ),
        (
            title: "3. 第三方模型、语音转写与链接解析",
            paragraphs: [
                "按需发送：仅当你触发文章提炼、单条对话、跨记录问答、图片或视频画面识别、语音转写、语义向量检索或社媒链接解析时，服务端才会把完成该次处理所需的必要内容发送给对应服务商。",
                "文字提炼、对话、问答等智能处理调用中华人民共和国境内已备案的大模型服务。",
                "你可以在设置中随时关闭智能处理；关闭或未触发时，收录、全文检索、多端同步和提醒照常工作，不会向模型服务商发送你的收录内容。",
                "收录公开网页或社媒链接时，服务端会代为抓取内容用于提炼；部分境外链接可能无法抓取，此时仅保存链接本身，你可自行补录正文。"
            ]
        ),
        (
            title: "4. 链接原文与短期暂存规则",
            paragraphs: [
                "提炼成功后丢弃原文：链接文章的正文快照仅用于生成提炼结果，提炼成功后服务端会立即丢弃原文快照正文，只保留元信息与提炼结果。",
                "提炼未成功时的保留：在多用户模式下，如因额度用尽、服务暂时不可用、输出超限或重试耗尽导致提炼未成功，服务端会暂时保留该条记录的原文正文，方便你之后手动重试，直到提炼成功丢弃或该记录被彻底删除。",
                "配图识别、视频画面识别、语音转写结果及上游社媒解析结果仅做短期暂存（默认 24 小时），删除记录时立即清除，到期自动清理。"
            ]
        ),
        (
            title: "5. 导出、迁移与删除",
            paragraphs: [
                "你可以随时导出包含全部未删记录、设置、对话、提醒和附件的完整 ZIP 压缩包（内含可重建格式的 portable.json），并可通过服务端命令行无损导入自托管版本。",
                "删除单条记录后，该记录会立即隐藏并取消关联提醒；回收期默认 24 小时（期内可恢复），期满后服务端彻底清除正文、附件、对话与检索索引。",
                "你可以在客户端设置中随时发起彻底注销账号。"
            ]
        ),
        (
            title: "6. 彻底注销与灾备保留期",
            paragraphs: [
                "线上立即清空：注销确认后，服务端会立即停用账号、使全部已配对设备和配对码失效，并在事务内彻底删除你的独立数据库 schema、账号记录、验证码与频控记录，同时清空磁盘附件与缩略图目录。已使用的邀请码保持作废状态；用于全站容量统计的匿名汇总计数不再关联你的账号编号、邮箱或任何收录内容。",
                "灾备备份最长保留 30 天：为防范硬件故障或误操作导致数据丢失，全站灾备备份最长保留 30 天，到期后自动彻底删除。在备份到期前，默认恢复流程会拒绝复活已注销的账号。"
            ]
        ),
        (
            title: "7. 政策更新",
            paragraphs: [
                "如本政策有实质性变化（例如新增第三方服务商、调整存储或保留期限），我们会更新生效日期并在客户端内提示。运营主体与联系邮箱以部署方公布的网页版为准。"
            ]
        ),
    ]

    /// 根据服务器地址拼出公开网页版隐私政策地址 `<server>/privacy`。
    static func webURL(for server: String) -> URL? {
        guard let base = try? API.endpoint(server) else { return nil }
        return URL(string: base.absoluteString + "/privacy")
    }
}
