import XCTest
@testable import Fubiao

@MainActor final class AccountModelTests: XCTestCase {
    private var access: InMemoryAccountAccess!
    private var defaults: UserDefaults!
    private var suite = ""
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        access = InMemoryAccountAccess()
        suite = "account-model-" + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func model() -> AccountModel {
        let access = access!
        return AccountModel(access: { access }, defaults: defaults, now: { [unowned self] in clock })
    }

    private func atCodeStep(_ model: AccountModel) async {
        model.present()
        model.address = "https://account.example.invalid"
        model.email = "someone@example.invalid"
        await model.sendCode()
        XCTAssertEqual(model.step, .code)
    }

    private func signedIn() async -> AccountModel {
        let model = model()
        await atCodeStep(model)
        model.code = InMemoryAccountAccess.code
        await model.signIn(deviceName: "测试机")
        return model
    }

    func testCodeAcceptsOnlySixDigitsAndPasteWithSpaces() {
        let model = model()
        model.code = " 12-34 56 78"
        XCTAssertEqual(model.code, "123456")
        XCTAssertTrue(model.canSignIn)
        model.code = "１２３"  // 全角数字不是验证码
        XCTAssertEqual(model.code, "")
    }

    func testSendNeedsAWellFormedEmail() {
        let model = model()
        for bad in ["", "a", "a@", "@b", "a b@c", "a@@b"] {
            model.email = bad
            XCTAssertFalse(model.canSend, bad)
        }
        model.email = " someone@example.invalid "
        XCTAssertTrue(model.canSend)
    }

    func testOfflineKeepsWhatWasTyped() async {
        let model = model()
        model.present()
        model.email = "someone@example.invalid"
        model.invite = "FB-TEST"
        await access.set(failure: .offline)
        await model.sendCode()
        XCTAssertEqual(model.step, .email)
        XCTAssertEqual(model.problem?.title, "现在连不上网络")
        XCTAssertEqual([model.email, model.invite], ["someone@example.invalid", "FB-TEST"])
    }

    func testServerNotReadyShowsItsOwnWordsAndStays() async {
        let model = model()
        model.present()
        model.email = "someone@example.invalid"
        await access.set(failure: .serverNotReady)
        await model.sendCode()
        XCTAssertEqual(model.step, .email)
        XCTAssertEqual(model.problem?.title, "这个服务还没更新到支持 iPhone。")
    }

    func testSelfHostedServerDoesNotSendACode() async {
        await access.set(login: .pairingCode)
        let model = model()
        model.present()
        model.email = "someone@example.invalid"
        await model.sendCode()
        XCTAssertEqual(model.step, .email)
        XCTAssertNotNil(model.problem)
    }

    func testResendCountsDownAndFollowsRateLimit() async {
        let model = model()
        await atCodeStep(model)
        XCTAssertEqual(model.resendWait(at: clock), 60)
        XCTAssertEqual(model.resendWait(at: clock.addingTimeInterval(61)), 0)
        await access.set(failure: .rateLimited(retryAfter: 45))
        await model.sendCode()
        XCTAssertEqual(model.resendWait(at: clock), 45)
        XCTAssertEqual(model.problem?.detail, "请 45 秒后再试。")
    }

    func testWrongCodeStaysSignedOutAndTypingClearsTheError() async {
        let model = model()
        await atCodeStep(model)
        model.code = "000000"
        await model.signIn(deviceName: "测试机")
        XCTAssertEqual(model.problem?.codeInvalid, true)
        XCTAssertNil(model.account)
        XCTAssertEqual(model.step, .code)
        model.code = "00000"
        XCTAssertNil(model.problem)
    }

    func testSignInSavesThePageFirstThenAsksAboutLocalContent() async {
        await access.set(movable: LocalContent(records: 2, recordings: 1))
        let model = model()
        var saved = false
        model.beforeSwitch = { saved = true }
        await atCodeStep(model)
        model.code = InMemoryAccountAccess.code
        await model.signIn(deviceName: "测试机")
        XCTAssertTrue(saved)
        XCTAssertNotNil(model.account)
        XCTAssertEqual(model.step, .consent)
        XCTAssertEqual(model.movable?.records, 2)
        XCTAssertEqual(model.code, "")
        XCTAssertNil(defaults.data(forKey: "account.login.draft"))

        await model.move()
        XCTAssertNil(model.movable)
        XCTAssertEqual(model.notice, "已移入 3 条。")
    }

    func testKeepingContentLocalIsNotAskedAgainButStaysInSettings() async {
        await access.set(movable: LocalContent(records: 2))
        let model = await signedIn()
        await model.keepLocal()
        XCTAssertNil(model.movable)
        XCTAssertEqual(model.leftBehind?.records, 2)

        let again = self.model()
        await again.load()
        XCTAssertEqual(again.leftBehind?.postponed, true)
        again.offerMove()
        XCTAssertNotNil(again.movable)
        XCTAssertTrue(again.presented)
    }

    func testFailedMoveKeepsTheQuestionOpen() async {
        await access.set(movable: LocalContent(records: 1))
        let model = await signedIn()
        await access.set(failure: .busy)
        await model.move()
        XCTAssertNotNil(model.movable)
        XCTAssertEqual(model.problem?.title, "没能移入")
    }

    func testCodePageSurvivesRestartUntilTheCodeExpires() async {
        await atCodeStep(model())
        let back = model()
        clock.addTimeInterval(30)
        back.restore()
        XCTAssertTrue(back.presented)
        XCTAssertEqual(back.step, .code)
        XCTAssertEqual(back.email, "someone@example.invalid")
        XCTAssertEqual(back.code, "")
        XCTAssertEqual(back.resendWait(at: clock), 30)

        let late = model()
        clock.addTimeInterval(AccountModel.codeLifetime)
        late.restore()
        XCTAssertFalse(late.presented)
        XCTAssertNil(defaults.data(forKey: "account.login.draft"))
    }

    func testTapsWaitWhileSigningInAskingAndSigningOut() async {
        let model = model(), router = AppRouter(), appID = "app.fubiao.ios.acceptance"
        router.mustWait = { model.mustStayUp }
        await atCodeStep(model)
        XCTAssertFalse(model.mustStayUp, "停在验证码页、什么都没在办时，点击照旧让登录页让开")

        model.code = InMemoryAccountAccess.code
        model.beforeSwitch = { router.open(WidgetAction.record.url(appID: appID), appID: appID) }  // 登录进行中点了小组件
        await model.signIn(deviceName: "测试机")
        router.reset()  // 换空间时应用层会调
        XCTAssertNil(router.widget)
        XCTAssertTrue(model.mustStayUp, "归属和授权两问还没答完")
        model.close()
        router.release()
        XCTAssertEqual(router.widget?.action, .record, "压着的那次点击没有丢")

        model.sheet = .signOut
        model.beforeSwitch = {
            router.handle(ReminderResponse(show: NotificationRequest(itemID: UUID(), action: .open)), active: true)
        }
        await access.set(failure: .serverUnavailable)
        await model.signOut(leavingPending: false)
        XCTAssertNil(router.notification)
        XCTAssertEqual(model.sheet, .signOut, "失败的说明还在屏上")
        XCTAssertNotNil(model.sheetProblem)
        model.sheet = nil
        router.release()
        XCTAssertEqual(router.notification?.action, .open)
    }

    func testCodePageComesBackWhenSigningInAgain() async {
        _ = await signedIn()
        await access.set(needsSignIn: true)
        let expired = model()
        await expired.load()
        await atCodeStepAgain(expired)
        let back = model()
        await back.load()
        back.restore()
        XCTAssertTrue(back.presented)
        XCTAssertEqual(back.step, .code)

        await access.set(needsSignIn: false)
        let healthy = model()
        await healthy.load()
        healthy.restore()
        XCTAssertFalse(healthy.presented, "登录还有效就不弹")
    }

    private func atCodeStepAgain(_ model: AccountModel) async {
        model.present(again: model.account)
        await model.sendCode()
        XCTAssertEqual(model.step, .code)
    }

    func testDraftOnlySignOutDoesNotPromiseAnUpload() {
        let draft = PendingUploads(hasDraft: true)
        XCTAssertEqual(AccountText.pendingTitle(draft), "还有没发出去的内容")
        XCTAssertTrue(AccountText.pendingDetail(draft).contains("写了一半还没发出去的内容"))
        XCTAssertFalse(AccountText.pendingDetail(draft).contains("先传完"))
        let records = PendingUploads(records: 2, recordings: 1, hasDraft: true)
        XCTAssertEqual(AccountText.pendingTitle(records), "还有 3 条没传上去")
        XCTAssertTrue(AccountText.pendingDetail(records).contains("先传完"))
    }

    func testSigningInLeavesNoEmailOrInviteForTheNextPerson() async {
        let model = model()
        model.invite = "FB-TEST"
        await atCodeStep(model)
        model.code = InMemoryAccountAccess.code
        await model.signIn(deviceName: "测试机")
        XCTAssertEqual([model.email, model.invite], ["", ""])
    }

    func testClosingForgetsTheLoginDraft() async {
        let model = model()
        await atCodeStep(model)
        model.close()
        XCTAssertNil(defaults.data(forKey: "account.login.draft"))
    }

    func testSignOutWithEverythingSentAsksOnce() async {
        let model = await signedIn()
        model.sheet = .signOut
        await model.checkPending()
        XCTAssertEqual(model.signOutStage, .confirm)
        await model.signOut(leavingPending: false)
        XCTAssertNil(model.account)
        XCTAssertNil(model.sheet)
        XCTAssertEqual(model.notice, "已退出登录。")
    }

    func testSignOutWithUnsentContentChangesNothingUntilChosen() async {
        let model = await signedIn()
        let pending = PendingUploads(records: 2, recordings: 1)
        await access.set(pending: pending)
        model.sheet = .signOut
        await model.checkPending()
        XCTAssertEqual(model.signOutStage, .pending(pending))
        await model.signOut(leavingPending: false)
        XCTAssertNotNil(model.account)
        XCTAssertEqual(model.signOutStage, .pending(pending))

        await model.waitForUpload { await self.access.set(pending: PendingUploads()) }
        XCTAssertEqual(model.signOutStage, .confirm)

        await access.set(pending: pending)
        await model.signOut(leavingPending: true)
        XCTAssertNil(model.account)
        XCTAssertEqual(model.notice?.contains("留在原账号"), true)
    }

    func testUnreadablePendingSummaryDoesNotSignOut() async {
        let model = await signedIn()
        await access.set(failure: .serverUnavailable)
        model.sheet = .signOut
        await model.checkPending()
        XCTAssertEqual(model.signOutStage, .unreadable)
        XCTAssertNotNil(model.account)
    }

    func testDeletionNeedsTheWordAndTheAccountEmail() async {
        let model = await signedIn()
        model.askDelete()
        XCTAssertFalse(model.canDelete)
        model.deleteConfirmation = "注销账号"
        XCTAssertFalse(model.canDelete)
        model.deleteEmail = "other@example.invalid"
        XCTAssertFalse(model.canDelete)
        model.deleteEmail = "Someone@example.invalid"
        XCTAssertTrue(model.canDelete)
    }

    func testUncertainDeletionClaimsNeitherSuccessNorFailure() async {
        let model = await signedIn()
        await access.set(deletion: .uncertain)
        model.askDelete()
        model.deleteConfirmation = "注销账号"
        model.deleteEmail = "someone@example.invalid"
        await model.deleteAccount()
        XCTAssertNotNil(model.account)
        XCTAssertEqual(model.sheet, .delete)
        XCTAssertNil(model.notice)
        XCTAssertEqual(model.sheetProblem?.hasPrefix("不确定服务器有没有删掉，本机内容还在。"), true)
    }

    func testOfflineDeletionSaysNothingWasDeleted() async {
        let model = await signedIn()
        model.askDelete()
        model.deleteConfirmation = "注销账号"
        model.deleteEmail = "someone@example.invalid"
        await access.set(failure: .offline)
        await model.deleteAccount()
        XCTAssertNotNil(model.account)
        XCTAssertEqual(model.sheetProblem, "连不上服务器，注销没有执行。服务器和本机数据都还在。")
        await model.deleteAccount()
        XCTAssertNil(model.account)
        XCTAssertNil(model.sheet)
    }

    func testExportRenamesTheArchiveByDate() async throws {
        let model = await signedIn()
        let exported = await model.exportArchive()
        let file = try XCTUnwrap(exported)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(file.lastPathComponent.hasPrefix("fubiao-20"))
        XCTAssertEqual(file.pathExtension, "zip")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testOnlyACompleteArchiveIsHandedOut() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("whole-zip-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let end = Data([0x50, 0x4b, 0x05, 0x06] + [UInt8](repeating: 0, count: 18))
        let body = Data([0x50, 0x4b, 0x03, 0x04] + [UInt8](repeating: 7, count: 100))
        for (bytes, whole) in [(end, true), (body + end, true), (body, false), (body + end.dropLast(), false), (Data(), false)] {
            try bytes.write(to: file)
            XCTAssertEqual(AccountModel.isWholeZip(file), whole, "\(bytes.count)")
        }
    }

    func testQuotaTextNamesWhatRanOutAndShowsNoMoney() async throws {
        let model = await signedIn()
        await model.refreshStatus()
        var status = try XCTUnwrap(model.status)
        XCTAssertNil(AccountText.alert(status))
        status.used.dailyModelCalls = status.limits.dailyModelCalls
        status.used.storageBytes = status.limits.storageBytes
        let alert = try XCTUnwrap(AccountText.alert(status, zone: TimeZone(identifier: "Asia/Shanghai")!))
        XCTAssertEqual(alert.title, "今日模型调用已用完")
        XCTAssertTrue(alert.detail.contains("附件空间已用完"))
        status.servicePaused = true
        XCTAssertEqual(AccountText.alert(status)?.title, "服务本月暂停智能处理")
        let shown = AccountText.quotas(status).map { $0.label + $0.value } + [alert.detail]
        XCTAssertFalse(shown.joined().contains { "¥$元".contains($0) })
        XCTAssertEqual(AccountText.bytes(1 << 30), "1 GB")
        XCTAssertEqual(AccountText.bytes(134_217_728), "128 MB")
    }

    func testStaleStatusIsMarked() async {
        let model = await signedIn()
        await model.refreshStatus()
        XCTAssertFalse(model.statusStale)
        await access.set(failure: .offline)
        await model.refreshStatus()
        XCTAssertTrue(model.statusStale)
        XCTAssertNotNil(model.status)
    }
}
