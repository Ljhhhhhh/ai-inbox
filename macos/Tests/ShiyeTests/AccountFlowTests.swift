import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import Shiye

final class AccountFlowTests: XCTestCase {
    private var temporaryRoots: [URL] = []

    override func tearDown() {
        for url in temporaryRoots {
            try? FileManager.default.removeItem(at: url)
        }
        temporaryRoots.removeAll()
        super.tearDown()
    }

    private func makeRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shiye-flow-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        temporaryRoots.append(dir)
        return dir
    }

    // MARK: - 托管服务地址配置

    func testHostedServiceConfigSupportsEnvOverride() {
        XCTAssertEqual(HostedServiceConfig.defaultHostedServerURL, "https://buoy.plusdoit.com")
        XCTAssertEqual(HostedServiceConfig.resolvedServerURL(environment: [:]), "https://buoy.plusdoit.com")
        XCTAssertEqual(
            HostedServiceConfig.resolvedServerURL(environment: ["SHIYE_HOSTED_SERVER": "   "]),
            "https://buoy.plusdoit.com"
        )
        XCTAssertEqual(
            HostedServiceConfig.resolvedServerURL(environment: ["SHIYE_HOSTED_SERVER": " https://fubiao.example.com "]),
            "https://fubiao.example.com"
        )
    }

    // MARK: - 邮箱登录状态机

    func testEmailLoginFlowValidationOTPCooldownAndBackNavigation() {
        var flow = EmailLoginFlow(serverURL: "https://fubiao.example.com")
        XCTAssertEqual(flow.step, .email)
        XCTAssertFalse(flow.canSendCode)

        flow.email = "bad-email"
        XCTAssertFalse(flow.canSendCode)
        flow.email = "  lin@example.com  "
        flow.inviteCode = " FB-1234 "
        XCTAssertTrue(flow.canSendCode)
        XCTAssertEqual(flow.trimmedInviteCode, "FB-1234")

        flow.markCodeSent()
        XCTAssertEqual(flow.step, .code)
        XCTAssertEqual(flow.resendCooldownSeconds, 60)
        XCTAssertFalse(flow.canResendCode)
        XCTAssertFalse(flow.canVerifyCode)
        XCTAssertEqual(
            EmailLoginFlow.antiEnumerationNotice(for: flow.email),
            "如果 lin@example.com 可以登录，6 位验证码已发出。"
        )

        flow.updateCode("ab12-34 5678")
        XCTAssertEqual(flow.code, "123456")
        XCTAssertTrue(flow.canVerifyCode)

        for _ in 0..<60 { flow.tickCooldown() }
        XCTAssertEqual(flow.resendCooldownSeconds, 0)
        XCTAssertTrue(flow.canResendCode)

        flow.backToEmail()
        XCTAssertEqual(flow.step, .email)
        XCTAssertEqual(flow.email, "  lin@example.com  ", "返回改邮箱不得清空已填邮箱")
        XCTAssertEqual(flow.inviteCode, " FB-1234 ")
        XCTAssertEqual(flow.code, "")
        XCTAssertNil(flow.error)
    }

    func testEmailLoginErrorMappingPreservesEmailAndRedactsSecrets() {
        var flow = EmailLoginFlow(serverURL: "https://fubiao.example.com")
        flow.email = "secret-user@example.com"
        flow.inviteCode = "INV-9988"
        flow.markCodeSent(cooldown: 0)
        flow.updateCode("123456")

        let loginFailed = ServerFailure(
            status: 403, code: ServiceErrorCode.loginFailed,
            message: "bad code 123456 for secret-user@example.com",
            retryable: false, retryAfter: nil, details: [:]
        )
        flow.applyError(loginFailed)
        XCTAssertEqual(flow.error?.title, "验证码无效或已过期")
        XCTAssertEqual(flow.error?.tone, .error)
        XCTAssertEqual(flow.email, "secret-user@example.com")

        flow.updateCode("654321")
        XCTAssertNil(flow.error, "重新修改验证码后清除失效错误")

        let rateLimited = ServerFailure(
            status: 429, code: "rate_limited", message: "too many",
            retryable: true, retryAfter: 42.2, details: [:]
        )
        flow.applyError(rateLimited)
        XCTAssertEqual(flow.error?.title, "发得太频繁了")
        XCTAssertEqual(flow.error?.detail, "请 43 秒后再试。")
        XCTAssertEqual(flow.error?.tone, .warning)
        XCTAssertEqual(flow.resendCooldownSeconds, 43)

        let upgrade = ServerFailure(
            status: 409, code: ServiceErrorCode.clientUpgradeRequired,
            message: "upgrade", retryable: false, retryAfter: nil, details: [:]
        )
        let upgradeError = EmailLoginError.map(upgrade)
        XCTAssertEqual(upgradeError.title, "请先更新浮标再登录")
        XCTAssertEqual(upgradeError.tone, .warning)

        let unavailable = ServerFailure(
            status: 503, code: "capability_unavailable",
            message: "disabled", retryable: false, retryAfter: nil, details: [:]
        )
        XCTAssertEqual(EmailLoginError.map(unavailable).title, "这台服务器不支持邮箱登录")

        let network = ClientFailure(message: "failed for secret-user@example.com with INV-9988 token Bearer abc.def")
        let mappedNetwork = EmailLoginError.map(network, secrets: ["secret-user@example.com", "INV-9988"])
        XCTAssertFalse(mappedNetwork.detail.contains("secret-user@example.com"))
        XCTAssertFalse(mappedNetwork.detail.contains("INV-9988"))
        XCTAssertFalse(mappedNetwork.detail.contains("abc.def"))
    }

    func testEmailLoginPreventsOverlappingRequestsAndHonorsInitialRateLimit() {
        var flow = EmailLoginFlow(serverURL: "https://shiye.example.invalid")
        flow.email = "r eceiver@example.invalid"
        XCTAssertFalse(flow.canSendCode)
        flow.email = "receiver@example.invalid"
        flow.applyError(ServerFailure(status: 429, code: "rate_limited", message: "wait",
                                      retryable: true, retryAfter: .infinity, details: [:]))
        XCTAssertEqual(flow.resendCooldownSeconds, 60)
        XCTAssertFalse(flow.canSendCode)
        flow.changeRecipient()
        XCTAssertTrue(flow.canSendCode)
        flow.sending = true
        XCTAssertFalse(flow.canSendCode)
        flow.markCodeSent(cooldown: 0)
        flow.updateCode("123456")
        XCTAssertFalse(flow.canResendCode)
        XCTAssertFalse(flow.canVerifyCode)
        flow.sending = false
        XCTAssertTrue(flow.canVerifyCode)
        flow.verifying = true
        XCTAssertFalse(flow.canResendCode)
        XCTAssertFalse(flow.canVerifyCode)
    }

    // MARK: - 账号额度展示与超额警告（不含任何费用金额）

    func testQuotaFormattingRatiosAndWarningsContainNoMoney() throws {
        XCTAssertEqual(AccountQuotaDisplay.formatBytes(0), "0 B")
        XCTAssertEqual(AccountQuotaDisplay.formatBytes(512), "512 B")
        XCTAssertEqual(AccountQuotaDisplay.formatBytes(2048), "2 KB")
        XCTAssertEqual(AccountQuotaDisplay.formatBytes(128 * 1024 * 1024), "128 MB")
        XCTAssertEqual(AccountQuotaDisplay.formatBytes(1024 * 1024 * 1024), "1 GB")
        XCTAssertEqual(AccountQuotaDisplay.formatBytes(Int(1.5 * 1024 * 1024 * 1024)), "1.5 GB")

        XCTAssertEqual(AccountQuotaDisplay.displayEmail(nil), "已登录账号")
        XCTAssertEqual(AccountQuotaDisplay.ratio(used: 120, limit: 100), 1)
        XCTAssertEqual(AccountQuotaDisplay.ratio(used: 0, limit: 0), 0)
        XCTAssertEqual(AccountQuotaDisplay.ratio(used: 1, limit: 0), 1)

        let info = try XCTUnwrap(AccountInfo([
            "account_id": "11111111-1111-4111-8111-111111111111",
            "email": "lin@example.com",
            "plan": "体验",
            "limits": [
                "daily_model_calls": 100,
                "daily_social_calls": 5,
                "monthly_transcribe_minutes": 60,
                "storage_bytes": 1_073_741_824,
            ],
            "used": [
                "daily_model_calls": 100,
                "daily_social_calls": 5,
                "monthly_transcribe_minutes": 60,
                "storage_bytes": 1_073_741_824,
            ],
            "monthly_allowance_used_up": true,
            "service_paused": false,
        ]))
        let metrics = AccountQuotaDisplay.metrics(for: info)
        XCTAssertEqual(metrics.count, 4)
        XCTAssertTrue(metrics.allSatisfy(\.exhausted))
        XCTAssertEqual(metrics[0].valueLabel, "100 / 100 次")
        XCTAssertEqual(metrics[1].valueLabel, "5 / 5 次")
        XCTAssertEqual(metrics[2].valueLabel, "60 / 60 分钟")
        XCTAssertEqual(metrics[3].valueLabel, "1 GB / 1 GB")

        let warnings = AccountQuotaDisplay.warnings(for: info)
        XCTAssertEqual(warnings.count, 5)
        let allText = (metrics.map(\.valueLabel) + warnings.map { $0.title + $0.detail }).joined(separator: " ")
        for banned in ["$", "美元", "人民币", "¥", "费用", "金额", "·"] {
            XCTAssertFalse(allText.contains(banned), "额度文案不得包含 \(banned)")
        }
        XCTAssertTrue(allText.contains("收录、全文搜索和提醒照常"))

        var paused = info
        paused.servicePaused = true
        let pausedWarnings = AccountQuotaDisplay.warnings(for: paused)
        XCTAssertEqual(pausedWarnings.count, 1)
        XCTAssertEqual(pausedWarnings[0].id, "service_paused")
    }

    // MARK: - 退出登录策略分支（规则 #1）

    func testSignOutDialogStateBranches() {
        let space = AccountSpaceID.account("11111111-1111-4111-8111-111111111111")
        let clean = PendingUploadSummary(space: space, queuedIntents: 0, failedIntents: 0, pendingEntries: 0)
        XCTAssertEqual(SignOutDialogState.resolve(summaryResult: .success(clean)), .confirmClean)

        let pending = PendingUploadSummary(space: space, queuedIntents: 2, failedIntents: 1, pendingEntries: 2)
        XCTAssertEqual(
            SignOutDialogState.resolve(summaryResult: .success(pending)),
            .confirmPending(count: 3, reason: nil)
        )

        XCTAssertEqual(
            SignOutDialogState.resolve(summaryResult: .failure(AccountSpaceError.corruptSpaceCannotVerifyPending)),
            .unverifiablePending(reason: AccountSpaceError.corruptSpaceCannotVerifyPending.localizedDescription)
        )

        XCTAssertEqual(
            SignOutDialogState.afterWaitSync(summaryResult: .success(clean), fallbackReason: nil),
            .clearedAfterWait
        )
        XCTAssertEqual(
            SignOutDialogState.afterWaitSync(summaryResult: .success(pending), fallbackReason: "网络断开"),
            .confirmPending(count: 3, reason: "网络断开")
        )
    }

    // MARK: - 本机内容归属确认挂起状态（跨越空间切换与 MainView 重建）

    @MainActor
    func testPendingDefaultImportSurvivesSpaceSwitchAndClearsOnConfirmOrDefer() async throws {
        let root = try makeRoot()
        let session = AccountSession(rootDirectory: root, fixture: false, isolated: true)
        let accountId = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"

        // 默认空间新增一条文字记录和一条录音记录
        _ = session.store.capture("默认空间文字", kind: .note, audioId: nil, thoughtful: false)
        let audioId = UUID()
        let audioURL = session.store.directory.appendingPathComponent("Audio/\(audioId.wire).m4a")
        try Data("audio-bytes".utf8).write(to: audioURL)
        _ = session.store.capture("默认空间录音", kind: .idea, audioId: audioId, thoughtful: false)

        let candidate = session.unboundDefaultImportCandidate(for: accountId, email: "lin@example.com")
        XCTAssertEqual(candidate?.itemCount, 2)
        XCTAssertEqual(candidate?.audioCount, 1)
        XCTAssertEqual(candidate?.email, "lin@example.com")

        // 准备目标账号空间并模拟空间切换（等同于 AppController.rebindActiveSpace 重建 MainView）
        let targetDir = AccountSpaceID.account(accountId).directory(under: root)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        var targetLibrary = Library()
        targetLibrary.settings.accountId = accountId
        targetLibrary.settings.serverId = "srv-multi"
        try JSONEncoder().encode(targetLibrary).write(to: targetDir.appendingPathComponent("library.json"))

        var rebound = false
        session.onAfterSpaceSwitch = { _, _ in rebound = true }
        session.pendingDefaultImport = candidate
        try await session.switchTo(.account(accountId))
        XCTAssertTrue(rebound)
        XCTAssertEqual(session.activeSpace, .account(accountId))
        XCTAssertEqual(session.pendingDefaultImport, candidate, "切入目标账号重建 MainView 后待确认状态必须保留")
        XCTAssertTrue(session.store.entries.isEmpty, "用户确认前绝不自动移入")

        // 测试「先留在本机」：不移入，仅清除状态
        session.deferDefaultImport()
        XCTAssertNil(session.pendingDefaultImport)
        XCTAssertTrue(session.store.entries.isEmpty)

        // 重新挂起并测试「放进这个账号」：原子移入并清除状态
        session.pendingDefaultImport = candidate
        let result = try await session.confirmDefaultImport()
        XCTAssertEqual(result?.importedEntryCount, 2)
        XCTAssertEqual(result?.copiedFileCount, 1)
        XCTAssertNil(session.pendingDefaultImport)
        XCTAssertEqual(session.store.entries.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("Audio/\(audioId.wire).m4a").path))

        // 已移入后不再提示
        XCTAssertNil(session.unboundDefaultImportCandidate(for: accountId))

        // 切回其他账号时，旧账号的挂起提示必须被清除
        let accountB = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        session.pendingDefaultImport = PendingDefaultImport(accountId: accountId, email: "lin@example.com", itemCount: 1, audioCount: 0)
        try await session.switchTo(.account(accountB))
        XCTAssertNil(session.pendingDefaultImport)
    }

    @MainActor
    func testUnboundCandidateRefusesBoundDefaultSpace() throws {
        let root = try makeRoot()
        let session = AccountSession(rootDirectory: root, fixture: false, isolated: true)
        _ = session.store.capture("自托管记录", kind: .note, audioId: nil, thoughtful: false)
        session.store.updateSettings { $0.serverId = "self-hosted-server" }
        XCTAssertNil(session.unboundDefaultImportCandidate(for: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"))
    }

    @MainActor
    func testReplacingMainWindowContentPreservesFrameAndMinSize() {
        let initialFrame = NSRect(x: 180, y: 120, width: 1280, height: 780)
        let window = NSWindow(contentRect: initialFrame,
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: true)
        window.minSize = NSSize(width: 960, height: 560)
        window.setFrame(initialFrame, display: false)

        let first = NSHostingController(rootView: Text("space-default"))
        first.sizingOptions = []
        AppController.replaceContentViewController(first, in: window)
        XCTAssertEqual(window.frame.size.width, initialFrame.size.width, accuracy: 1)
        XCTAssertEqual(window.frame.size.height, initialFrame.size.height, accuracy: 1)
        XCTAssertEqual(window.minSize, NSSize(width: 960, height: 560))

        // 模拟切空间时再次替换 contentViewController（sizingOptions = []），窗口不得塌缩为 1×1
        let second = NSHostingController(rootView: Text("space-account"))
        second.sizingOptions = []
        AppController.replaceContentViewController(second, in: window)
        XCTAssertEqual(window.frame.origin.x, initialFrame.origin.x, accuracy: 1)
        XCTAssertEqual(window.frame.origin.y, initialFrame.origin.y, accuracy: 1)
        XCTAssertEqual(window.frame.size.width, initialFrame.size.width, accuracy: 1)
        XCTAssertEqual(window.frame.size.height, initialFrame.size.height, accuracy: 1)
        XCTAssertEqual(window.minSize, NSSize(width: 960, height: 560))
    }

    // MARK: - 彻底注销账号状态机与隐私政策

    func testAccountDeleteFlowValidationAndErrorMapping() {
        // 有绑定邮箱：必须严格输入「注销账号」且邮箱去空白忽略大小写匹配
        var flow = AccountDeleteFlow(boundEmail: "Lin@Example.com")
        XCTAssertEqual(flow.normalizedBoundEmail, "Lin@Example.com")
        XCTAssertFalse(flow.canSubmit)

        flow.confirmText = "注销账号"
        XCTAssertFalse(flow.canSubmit, "有绑定邮箱时未填邮箱不得提交")

        flow.emailText = "other@example.com"
        XCTAssertFalse(flow.canSubmit)

        flow.emailText = "  lin@example.com  "
        XCTAssertEqual(flow.emailToSend, "lin@example.com")
        XCTAssertTrue(flow.canSubmit)

        flow.confirmText = " 注销账号 "
        XCTAssertFalse(flow.canSubmit, "确认词必须严格等于「注销账号」")
        flow.confirmText = AccountDeleteFlow.confirmPhrase
        flow.deleting = true
        XCTAssertFalse(flow.canSubmit)
        flow.deleting = false

        // 错误映射与脱敏
        let badRequest = ServerFailure(
            status: 400, code: "validation_error",
            message: "bad email Lin@Example.com",
            retryable: false, retryAfter: nil, details: [:]
        )
        let mapped400 = flow.mapError(badRequest)
        XCTAssertTrue(mapped400.contains("核对信息不符"))
        XCTAssertFalse(mapped400.contains("Lin@Example.com"))

        let unavailable = ServerFailure(
            status: 503, code: "capability_unavailable",
            message: "disabled",
            retryable: false, retryAfter: nil, details: [:]
        )
        XCTAssertTrue(flow.mapError(unavailable).contains("不支持在线注销"))

        let unauthorized = ServerFailure(
            status: 401, code: "unauthorized",
            message: "revoked",
            retryable: false, retryAfter: nil, details: [:]
        )
        XCTAssertTrue(flow.mapError(unauthorized).contains("登录状态已失效"))

        let network = ClientFailure(message: "timeout for lin@example.com with Bearer secret_tok_999")
        let mappedNetwork = flow.mapError(network)
        XCTAssertFalse(mappedNetwork.contains("lin@example.com"))
        XCTAssertFalse(mappedNetwork.contains("secret_tok_999"))

        // 无绑定邮箱（或纯空白邮箱）：仅需严格输入「注销账号」
        var noEmailFlow = AccountDeleteFlow(boundEmail: "   ")
        XCTAssertNil(noEmailFlow.normalizedBoundEmail)
        XCTAssertFalse(noEmailFlow.canSubmit)
        noEmailFlow.confirmText = AccountDeleteFlow.confirmPhrase
        XCTAssertNil(noEmailFlow.emailToSend)
        XCTAssertTrue(noEmailFlow.canSubmit)
        XCTAssertTrue(noEmailFlow.mapError(badRequest).contains("确认词不正确"))
    }

    func testAccountPrivacyPolicyURLAndContentAudit() {
        XCTAssertEqual(
            AccountPrivacyPolicy.webURL(for: "https://fubiao.example.com")?.absoluteString,
            "https://fubiao.example.com/privacy"
        )
        XCTAssertEqual(
            AccountPrivacyPolicy.webURL(for: " https://fubiao.example.com/ ")?.absoluteString,
            "https://fubiao.example.com/privacy"
        )
        XCTAssertEqual(
            AccountPrivacyPolicy.webURL(for: "http://127.0.0.1:18741")?.absoluteString,
            "http://127.0.0.1:18741/privacy"
        )
        XCTAssertNil(AccountPrivacyPolicy.webURL(for: ""))
        XCTAssertNil(AccountPrivacyPolicy.webURL(for: "http://example.com"))
        XCTAssertNil(AccountPrivacyPolicy.webURL(for: "https://fubiao.example.com/v1"))
        XCTAssertNil(AccountPrivacyPolicy.webURL(for: "https://fubiao.example.com?a=1"))

        let fullText = ([AccountPrivacyPolicy.title, AccountPrivacyPolicy.intro]
            + AccountPrivacyPolicy.sections.flatMap { [$0.title] + $0.paragraphs }).joined(separator: "\n")
        for required in ["境内", "schema", "已备案", "丢弃", "24 小时", "portable.json", "30 天"] {
            XCTAssertTrue(fullText.contains(required), "隐私政策应包含「\(required)」")
        }
        for banned in ["端到端加密", "只有你能看到", "$", "美元", "人民币", "¥", "费用", "金额", "·"] {
            XCTAssertFalse(fullText.contains(banned), "隐私政策不得包含「\(banned)」")
        }
    }

    // MARK: - 静态自查（无单边边框、违禁词、中点、费用符号）

    func testNewAccountViewsFollowDesignAndCopyRules() throws {
        let sourcesDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/Shiye", isDirectory: true)
        let filesToCheck = ["EmailLoginView.swift", "AccountFlow.swift", "Welcome.swift", "ConnectServer.swift"]
        let forbiddenWords = ["端到端加密", "只有你能看到", "美元", "人民币", "¥"]
        let singleEdgePattern = try NSRegularExpression(pattern: #"\.overlay\(alignment:\s*\.leading\)"#)

        for name in filesToCheck {
            let content = try String(contentsOf: sourcesDir.appendingPathComponent(name), encoding: .utf8)
            for word in forbiddenWords {
                XCTAssertFalse(content.contains(word), "\(name) 不得包含违禁词「\(word)」")
            }
            let range = NSRange(content.startIndex..., in: content)
            XCTAssertEqual(singleEdgePattern.matches(in: content, range: range).count, 0, "\(name) 不得使用单边左侧 overlay 竖条")
            // 仅检查新写的界面文件中不含中点
            if name == "EmailLoginView.swift" || name == "AccountFlow.swift" {
                XCTAssertFalse(content.contains("·"), "\(name) 不得使用中点「·」拼接文案")
            }
        }
    }
}
