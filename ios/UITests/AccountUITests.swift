import SQLite3
import XCTest

/// 邮箱登录、退出、注销和账号页截图。由 `acceptance.py login` 跑，服务端和发信都在本机。
/// 需要的环境：
/// - `FUBIAO_ACCOUNT_URL`：临时多用户服务端
/// - `FUBIAO_MAIL_DIR`：验证码按 `code-<邮箱>` 写在这里
/// - `FUBIAO_INVITES`：逗号分隔的邀请码，每个新邮箱用一个
/// - `FUBIAO_SHOTS`：截图目录
final class AccountUITests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private var app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipIf(env["FUBIAO_ACCOUNT_URL"] == nil, "要用 python3 ios/acceptance.py login 跑")
    }

    // MARK: - 主流程

    func testSignInMovesLocalRecordsAfterAsking() throws {
        launch()
        signOutIfNeeded()
        capture("登录前记的 \(unique)")
        let email = try signIn(invite: 0)

        XCTAssertTrue(element("login.move").waitForExistence(timeout: 15), "默认空间有内容时要先问")
        element("login.move").tap()
        finishConsent(allow: true)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '已移入'")).firstMatch
            .waitForExistence(timeout: 5))

        openSettings()
        XCTAssertEqual(element("settings.account.email").label, email)
    }

    func testWrongCodeKeepsWhatWasTyped() throws {
        launch()
        signOutIfNeeded()
        let email = "wrong-\(unique.lowercased())@fubiao.test"
        requestCode(email: email, invite: 1)
        let real = try code(for: email)
        type(real == "000000" ? "111111" : "000000", into: "login.code")
        element("login.submit").tap()

        let problem = element("account.problem")
        XCTAssertTrue(problem.waitForExistence(timeout: 10))
        XCTAssertTrue(problem.label.contains("验证码不对"), problem.label)
        element("login.back").tap()
        XCTAssertEqual(element("login.email").value as? String, email)
    }

    func testUnreachableServerKeepsInput() {
        launch()
        signOutIfNeeded()
        openLogin(server: "http://127.0.0.1:9")
        type("offline@fubiao.test", into: "login.email")
        element("login.send").tap()

        let problem = element("account.problem")
        XCTAssertTrue(problem.waitForExistence(timeout: 40))
        XCTAssertTrue(problem.label.contains("连不上"), problem.label)
        XCTAssertEqual(element("login.email").value as? String, "offline@fubiao.test")
        XCTAssertFalse(element("login.code").exists)
    }

    func testSignOutWithPendingRecordsAsksFirst() throws {
        launch()
        signOutIfNeeded()
        let email = try signIn(invite: 2)
        keepLocalIfAsked()
        finishConsent(allow: false)
        let text = "还没传的 \(unique)"
        capture(text)

        openSettings()
        element("settings.account.signOut").tap()
        XCTAssertTrue(element("signOut.leave").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '没传上去'")).firstMatch.exists)
        element("signOut.cancel").tap()
        XCTAssertEqual(element("settings.account.email").label, email)

        element("settings.account.signOut").tap()
        XCTAssertTrue(element("signOut.leave").waitForExistence(timeout: 10))
        element("signOut.leave").tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '已退出'")).firstMatch
            .waitForExistence(timeout: 15))
        XCTAssertTrue(element("topbar.settings").waitForExistence(timeout: 10))
        XCTAssertFalse(row(containing: text).exists, "账号的内容不能留在未登录的首页上")
    }

    func testSignOutWithOnlyADraftHasNoPendingListToOpen() throws {
        launch()
        signOutIfNeeded()
        _ = try signIn(invite: 7)
        keepLocalIfAsked()
        finishConsent(allow: false)
        element("composer.open").tap()
        XCTAssertTrue(element("composer.text").waitForExistence(timeout: 5))
        element("composer.text").typeText("写了一半 \(unique)")
        element("composer.close").tap()
        XCTAssertTrue(element("composer.text").waitForNonExistence(timeout: 5))

        openSettings()
        reveal("settings.account.signOut")
        element("settings.account.signOut").tap()
        XCTAssertTrue(element("signOut.leave").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["还有没发出去的内容"].exists)
        XCTAssertFalse(element("signOut.show").exists, "「还没传完的」里没有草稿，不能给一个打开空列表的按钮")
        XCTAssertFalse(element("signOut.wait").exists)
        try shot("17-sign-out-draft")
        reveal("signOut.leave")
        element("signOut.leave").tap()
        XCTAssertTrue(element("topbar.settings").waitForExistence(timeout: 15))
    }

    func testWidgetTapWaitsUntilTheSignInQuestionsAreAnswered() throws {
        launch()
        signOutIfNeeded()
        _ = try signIn(invite: 8)
        keepLocalIfAsked()
        XCTAssertTrue(element("login.decline").waitForExistence(timeout: 20))
        XCUIDevice.shared.system.open(URL(string: "app.fubiao.ios.acceptance://widget/write")!)
        let confirm = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["打开"]
        if confirm.waitForExistence(timeout: 3) { confirm.tap() }
        sleep(2)
        XCTAssertTrue(element("login.decline").exists, "授权还没答完，登录页不能被收掉")
        XCTAssertFalse(element("composer.text").exists)
        reveal("login.decline")
        element("login.decline").tap()
        XCTAssertTrue(element("composer.text").waitForExistence(timeout: 10), "登录页收起后接着办那次点击")
        element("composer.close").tap()
    }

    func testSwitchingAccountsKeepsEachPersonsContentApart() throws {
        launch()
        signOutIfNeeded()
        let mine = "甲的一条 \(unique)", draft = "甲的草稿 \(unique)", theirs = "乙的一条 \(unique)"
        let first = "first-\(unique.lowercased())@fubiao.test", second = "second-\(unique.lowercased())@fubiao.test"

        try logIn(first, invite: 9)
        var asked = Date()
        finishConsent(allow: false)
        capture(mine)
        element("composer.open").tap()
        XCTAssertTrue(element("composer.text").waitForExistence(timeout: 5))
        element("composer.text").typeText(draft)
        element("composer.close").tap()
        XCTAssertTrue(element("composer.text").waitForNonExistence(timeout: 5))
        openSettings()
        reveal("settings.account.signOut")
        element("settings.account.signOut").tap()
        XCTAssertTrue(element("signOut.leave").waitForExistence(timeout: 10))
        reveal("signOut.leave")
        element("signOut.leave").tap()
        XCTAssertTrue(element("topbar.settings").waitForExistence(timeout: 15))
        goHome()

        openSettings()
        reveal("settings.email")
        element("settings.email").tap()
        XCTAssertTrue(element("login.email").waitForExistence(timeout: 5))
        XCTAssertFalse((element("login.email").value as? String ?? "").contains(first), "登录页不能留着上一个人的邮箱")
        XCTAssertFalse((element("login.invite").value as? String ?? "").contains(invites[9]), "也不能留着邀请码")
        element("login.close").tap()
        goHome()

        try logIn(second, invite: 10)
        finishConsent(allow: true)
        assertAbsent(mine, draft)
        capture(theirs)
        signOutIfNeeded()

        waitOutCodeInterval(since: asked)
        try logIn(first, invite: nil)
        asked = Date()
        // 上次已经选过不发送，这次不再问，登录页自己收起。
        XCTAssertTrue(element("login.submit").waitForNonExistence(timeout: 30))
        XCTAssertTrue(element("topbar.settings").waitForExistence(timeout: 15))
        goHome()
        XCTAssertTrue(row(containing: mine).waitForExistence(timeout: 10), "甲回来，那一条还在")
        XCTAssertFalse(row(containing: theirs).exists)
        element("composer.open").tap()
        XCTAssertTrue(element("composer.text").waitForExistence(timeout: 5))
        XCTAssertEqual(element("composer.text").value as? String, draft, "草稿也还在")
        element("composer.close").tap()

        openSettings()
        reveal("settings.allow")
        element("settings.allow").tap()

        waitOutCodeInterval(since: asked)
        let server = try ServerReader(email: first, address: env["FUBIAO_ACCOUNT_URL"]!) { try self.code(for: first) }
        var texts: [String] = []
        for _ in 0..<60 {
            texts = try server.texts()
            if texts.contains(mine) { break }
            Thread.sleep(forTimeInterval: 1)
        }
        Thread.sleep(forTimeInterval: 5)  // 重复上传会在这之后露出来
        texts = try server.texts()
        XCTAssertEqual(texts.filter { $0 == mine }.count, 1, "甲那条在服务器上只有一份：\(texts)")
        XCTAssertFalse(texts.contains { $0.contains(theirs) }, "乙的没有混进来")
    }

    func testExportSharesAFileAndLeavesNothingHalfWritten() throws {
        launch()
        signOutIfNeeded()
        let network = URL(fileURLWithPath: try XCTUnwrap(env["FUBIAO_MAIL_DIR"])).appendingPathComponent("network")
        try? FileManager.default.removeItem(at: network)
        // 断言失败时用例是被直接打断的，defer 不会执行；标记留下会让后面的用例全部断网。
        addTeardownBlock { try? FileManager.default.removeItem(at: network) }
        try logIn("export-\(unique.lowercased())@fubiao.test", invite: 11)
        finishConsent(allow: true)
        capture("导出前记的 \(unique)")
        openSettings()
        reveal("settings.account.export")

        for mode in ["offline", "half"] {
            try mode.write(to: network, atomically: true, encoding: .utf8)
            element("settings.account.export").tap()
            let notice = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '导出没成功'")).firstMatch
            XCTAssertTrue(notice.waitForExistence(timeout: 60), "\(mode)：要说清楚失败")
            XCTAssertFalse(element("ActivityListView").exists, "\(mode)：失败不弹分享面板")
            XCTAssertEqual(try exportedFiles(), [], "\(mode)：不留下半个文件")
            try shot("18-export-failed-\(mode)")
            try FileManager.default.removeItem(at: network)
            let dismiss = app.buttons["知道了"].firstMatch
            if dismiss.exists { dismiss.tap() }
        }

        reveal("settings.account.export")
        element("settings.account.export").tap()
        XCTAssertTrue(element("ActivityListView").waitForExistence(timeout: 30), "出现系统分享面板")
        try shot("19-export-share")
        let files = try exportedFiles()
        XCTAssertEqual(files.count, 1, "\(files)")
        let data = try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(exportFolder()) + "/" + (files.first ?? "")))
        XCTAssertGreaterThan(data.count, 200)
        XCTAssertEqual(Array(data.prefix(2)), Array("PK".utf8), "是一个 ZIP")
    }

    func testRestartOnTheCodePageComesBackToIt() throws {
        launch()
        signOutIfNeeded()
        let email = "restart-\(unique.lowercased())@fubiao.test"
        requestCode(email: email, invite: 12)
        app.terminate()
        app.launch()

        XCTAssertTrue(element("login.code").waitForExistence(timeout: 30), "回到验证码页")
        XCTAssertTrue(app.staticTexts["发到 \(email)"].exists, "邮箱还在")
        try shot("20-code-after-restart")
        type(try code(for: email), into: "login.code")
        reveal("login.submit")
        element("login.submit").tap()
        dismissSystemAlert()
        keepLocalIfAsked()
        finishConsent(allow: false)
        openSettings()
        XCTAssertEqual(element("settings.account.email").label, email)
    }

    func testDeletionCanBeCancelledAndThenConfirmed() throws {
        launch()
        signOutIfNeeded()
        let email = try signIn(invite: 3)
        keepLocalIfAsked()
        finishConsent(allow: false)

        openSettings()
        element("settings.account.delete").tap()
        let confirm = element("delete.confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        type(email, into: "delete.email")
        XCTAssertFalse(confirm.isEnabled, "只填邮箱不能注销")
        type("注销账号", into: "delete.phrase")
        XCTAssertTrue(confirm.isEnabled)
        element("delete.cancel").tap()
        XCTAssertEqual(element("settings.account.email").label, email)

        element("settings.account.delete").tap()
        type(email, into: "delete.email")
        type("注销账号", into: "delete.phrase")
        element("delete.confirm").tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '账号已注销'")).firstMatch
            .waitForExistence(timeout: 20))
    }

    // MARK: - 发布清单 A01、A05、A06

    func testCodePageSurvivesTheBackgroundAndKeepsCountingDown() throws {
        launch()
        signOutIfNeeded()
        let email = "back-\(unique.lowercased())@fubiao.test"
        requestCode(email: email, invite: 13)
        let countdown = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH '秒后可重新发送'")).firstMatch
        XCTAssertTrue(countdown.waitForExistence(timeout: 5))
        func secondsLeft() -> Int { Int(countdown.label.prefix { $0.isNumber }) ?? -1 }
        let before = secondsLeft(), left = Date()
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 15)
        app.activate()

        XCTAssertTrue(element("login.code").waitForExistence(timeout: 10), "验证码页还在")
        XCTAssertTrue(app.staticTexts["发到 \(email)"].exists, "邮箱还在")
        Thread.sleep(forTimeInterval: 1.2)  // 倒计时一秒一跳
        let after = secondsLeft(), passed = Date().timeIntervalSince(left)
        XCTAssertEqual(Double(before - after), passed, accuracy: 3, "倒计时按真实时间走：\(before) → \(after)")
        try shot("21-code-after-background")

        type(try code(for: email), into: "login.code")
        reveal("login.submit")
        element("login.submit").tap()
        dismissSystemAlert()
        keepLocalIfAsked()
        finishConsent(allow: false)
        openSettings()
        XCTAssertEqual(element("settings.account.email").label, email)
    }

    func testSignOutStopsWhenWhatIsUnsentCannotBeRead() throws {
        launch()
        signOutIfNeeded()
        let email = try signIn(invite: 14)
        keepLocalIfAsked()
        finishConsent(allow: false)
        let text = "读不出摘要也要在 \(unique)"
        capture(text)
        openSettings()
        reveal("settings.account.signOut")

        // 让查没传完的内容真的读不出来：账号库里的待传表暂时改名。
        let database = try activeAccountDatabase()
        addTeardownBlock { _ = self.renameOutbox(in: database, from: "outbox_hidden", to: "outbox") }
        XCTAssertTrue(renameOutbox(in: database, from: "outbox", to: "outbox_hidden"))
        element("settings.account.signOut").tap()
        XCTAssertTrue(element("signOut.retry").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["没能检查有没有没传完的内容"].exists)
        XCTAssertTrue(app.staticTexts["所以先不退出，内容都还在。"].exists)
        XCTAssertFalse(element("signOut.confirm").exists, "读不出时不能给退出的按钮")
        XCTAssertFalse(element("signOut.leave").exists)
        try shot("22-sign-out-unreadable")
        element("signOut.retry").tap()
        XCTAssertTrue(element("signOut.retry").waitForExistence(timeout: 10), "还读不出就还停在这里")

        XCTAssertTrue(renameOutbox(in: database, from: "outbox_hidden", to: "outbox"))
        element("signOut.retry").tap()
        XCTAssertTrue(element("signOut.leave").waitForExistence(timeout: 10), "读得出了就照常问")
        reveal("signOut.cancel")
        element("signOut.cancel").tap()
        XCTAssertEqual(element("settings.account.email").label, email, "账号还在")
        goHome()
        XCTAssertTrue(row(containing: text).waitForExistence(timeout: 10), "本机内容一条没清")
    }

    func testQuotaStatesAreExplainedAndKeepingSearchingAndRemindingCarryOn() throws {
        launch()
        signOutIfNeeded()
        let email = try signIn(invite: 15)
        keepLocalIfAsked()
        finishConsent(allow: true)
        capture("额度前记的 \(unique)")
        addTeardownBlock { try? self.serverState("normal", email) }

        for (state, title) in [("models", "今日模型调用已用完"), ("storage", "附件空间已用完"),
                               ("paused", "服务本月暂停智能处理")] {
            try serverState(state, email)
            openSettings()
            let alert = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 20), "\(state)：账号页要说明原因")
            for _ in 0..<8 where !alert.isHittable { scroll(toward: alert) }
            XCTAssertTrue(alert.isHittable)
            XCTAssertTrue(alert.label.contains("照常"), alert.label)
            try shot("23-quota-\(state)")

            let what = "复查\(state)\(unique)"
            // 也走一条肯定跨日的提醒，首页会把它留在最近收下的列表里。
            let time = state == "storage" ? "明天下午三点" : "2小时后"
            capture(time + "提醒我" + what, reminderTitle: what)
            element("topbar.search").tap()
            let search = app.searchFields.firstMatch
            XCTAssertTrue(search.waitForExistence(timeout: 5))
            search.tap()
            search.typeText(what)
            let matches = rows(containing: what)
            XCTAssertTrue(matches.firstMatch.waitForExistence(timeout: 10), "\(state)：照常收录和检索")
            XCTAssertEqual(matches.count, 1, "\(state)：新记录应只收下一次")
            matches.firstMatch.tap()
            let reminder = element("detail.reschedule")
            XCTAssertTrue(reminder.waitForExistence(timeout: 5), "\(state)：照常设提醒")
            XCTAssertEqual(reminder.label, "改时间", "\(state)：记录已经存下提醒时间")
            try shot("24-quota-\(state)-reminder")
            launch()
        }
    }

    // MARK: - 发布清单 A05 退出清理、A02 提醒与分享、T12 拒绝处理

    func testSignOutAfterEverythingIsSentClearsThisDeviceAndSigningInBringsOneCopyBack() throws {
        launch()
        signOutIfNeeded()
        let text = "传完再退 \(unique)"
        let email = "clean-\(unique.lowercased())@fubiao.test"
        try logIn(email, invite: 16)
        var asked = Date()  // 验证码是登录界面走到一半才要的，从这之后算间隔
        finishConsent(allow: true)
        capture(text)

        waitOutCodeInterval(since: asked)
        let server = try ServerReader(email: email, address: env["FUBIAO_ACCOUNT_URL"]!) { try self.code(for: email) }
        asked = Date()
        try waitUntil("服务器收到这一条") { try server.texts().contains(text) }
        Thread.sleep(forTimeInterval: 5)  // 服务器收到以后，本机还要记下回执
        XCTAssertFalse(try files(containing: text).isEmpty, "退出前本机应当有这条，否则下面的核对没有意义")

        openSettings()
        reveal("settings.account.signOut")
        element("settings.account.signOut").tap()
        XCTAssertTrue(element("signOut.confirm").waitForExistence(timeout: 10), "都传完了应当直接问退不退")
        XCTAssertFalse(element("signOut.leave").exists, "不该出现未传提示")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '没传上去'")).firstMatch.exists)
        try shot("25-sign-out-all-sent")
        element("signOut.confirm").tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '已退出登录'")).firstMatch
            .waitForExistence(timeout: 15))
        goHome()
        XCTAssertFalse(row(containing: text).exists, "账号的内容不能留在首页上")
        try waitUntil("账号目录清掉") { try self.accountFolders().isEmpty }
        XCTAssertEqual(try files(containing: text), [], "本机任何文件里都不该再有这条")

        waitOutCodeInterval(since: asked)
        try logIn(email, invite: nil)
        finishConsent(allow: true)
        goHome()
        XCTAssertTrue(row(containing: text).waitForExistence(timeout: 30), "重新登录后内容从服务端回来")
        Thread.sleep(forTimeInterval: 5)  // 重复的会在这之后露出来
        XCTAssertEqual(rows(containing: text).count, 1, "本机只有一份")
        XCTAssertEqual(try server.texts().filter { $0 == text }.count, 1, "服务器也只有一份")
        try shot("26-back-from-server")
    }

    func testTheOtherAccountGetsNoneOfTheFirstOnesRemindersAndReceivesTheShareSheet() throws {
        let page = try XCTUnwrap(env["FUBIAO_SHARE_PAGE"])
        launch()
        signOutIfNeeded()
        let mine = "甲要交房租 \(unique)", run = "a" + unique.lowercased()
        let first = "remind-\(unique.lowercased())@fubiao.test", second = "other-\(unique.lowercased())@fubiao.test"

        let asked = Date()
        try logIn(first, invite: 17)
        finishConsent(allow: false)
        capture("明天下午三点提醒我" + mine, reminderTitle: mine)
        let own = try appReport()
        XCTAssertNotEqual(own.space, "default")
        XCTAssertEqual(own.notifications.count, 1, "甲有一条已登记的提醒：\(own.notifications)")
        XCTAssertTrue(own.notifications.allSatisfy { $0.lowercased().contains(".reminder.\(own.space).") },
                      "\(own.notifications)")
        signOutIfNeeded()

        try logIn(second, invite: 18)
        finishConsent(allow: false)
        var theirs = try appReport()
        XCTAssertNotEqual(theirs.space, "default")
        XCTAssertNotEqual(theirs.space, own.space)
        XCTAssertEqual(theirs.notifications, [], "系统待发通知里不能有甲的提醒")

        app.terminate()
        shareThroughSafari(page + "?run=" + run)
        launch()
        let shared = row(containing: "合成测试页")
        XCTAssertTrue(shared.waitForExistence(timeout: 30), "分享进来的内容进了乙")
        try shot("27-share-in-second-account")
        theirs = try appReport()
        XCTAssertEqual(theirs.texts.filter { $0.contains(run) }.count, 1, "\(theirs.texts)")
        XCTAssertFalse(theirs.texts.contains { $0.contains(mine) })
        XCTAssertEqual(theirs.handoffEntries, 0)
        XCTAssertEqual(theirs.notifications, [])
        signOutIfNeeded()

        let signedOut = try appReport()
        XCTAssertEqual(signedOut.space, "default")
        XCTAssertFalse(signedOut.texts.contains { $0.contains(run) || $0.contains(mine) })
        XCTAssertFalse(signedOut.notifications.contains { $0.lowercased().contains(own.space) })

        waitOutCodeInterval(since: asked)
        try logIn(first, invite: nil)
        // 上次已经选过不发送，这次不再问，登录页自己收起。
        XCTAssertTrue(element("login.submit").waitForNonExistence(timeout: 30))
        XCTAssertTrue(element("topbar.settings").waitForExistence(timeout: 15))
        for start in ["甲回来", "甲再开一次"] {
            let back = try appReport()
            XCTAssertEqual(back.space, own.space, start)
            XCTAssertEqual(back.notifications, own.notifications, "\(start)：提醒重新登记且只有一份")
            XCTAssertFalse(back.texts.contains { $0.contains(run) }, "\(start)：看不到乙收下的分享")
            XCTAssertEqual(back.texts.filter { $0.contains(mine) }.count, 1, start)
        }
    }

    func testSharedItemIsNotProcessedWhenThirdPartyProcessingIsRefused() throws {
        let page = try XCTUnwrap(env["FUBIAO_SHARE_PAGE"])
        launch()
        signOutIfNeeded()
        let email = "share-\(unique.lowercased())@fubiao.test"
        try logIn(email, invite: 19)
        finishConsent(allow: true)  // 允许发送；服务器处理那一步不允许，直接点「完成」
        openSettings()
        reveal("settings.processing.allow")
        XCTAssertTrue(element("settings.processing.status").label.hasPrefix("现在只存着"))

        app.terminate()
        let run = "t" + unique.lowercased()
        shareThroughSafari(page + "?run=" + run)
        launch()
        XCTAssertTrue(row(containing: "合成测试页").waitForExistence(timeout: 30), "分享进来的内容在本机")
        try waitUntil("服务器收到分享的这一条") { try self.serverCounts(email).items == 1 }
        Thread.sleep(forTimeInterval: 5)  // 给 worker 时间去做它不该做的事
        XCTAssertEqual(try serverCounts(email), ServerCounts(items: 1, storageOnly: 1, jobs: 0, modelCalls: 0))

        element("topbar.search").tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText(run)
        let matches = rows(containing: "合成测试页")
        XCTAssertTrue(matches.firstMatch.waitForExistence(timeout: 10), "条目仍能在本机找到")
        XCTAssertEqual(matches.count, 1)
        matches.firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '这条只存着'")).firstMatch
            .waitForExistence(timeout: 10), "详情说明这条没有交给服务器处理")
        XCTAssertFalse(element("article.retry").exists, "没获准处理时不给重试")
        try shot("28-shared-stored-only")

        launch(["-fubiao.appearance", "night"])
        element("topbar.search").tap()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText(run)
        XCTAssertTrue(matches.firstMatch.waitForExistence(timeout: 10))
        matches.firstMatch.tap()
        XCTAssertTrue(element("detail.title").waitForExistence(timeout: 10))
        XCTAssertFalse(element("article.retry").exists, "没获准处理时不给重试")
        try shot("28-shared-stored-only-night")

        // 对照：允许处理以后再分享一条，同样的查询能看到任务，说明上面的零不是查错了地方。
        launch()
        openSettings()
        reveal("settings.processing.allow")
        element("settings.processing.allow").tap()
        XCTAssertTrue(element("settings.processing.storageOnly").waitForExistence(timeout: 20))
        app.terminate()
        shareThroughSafari(page + "?run=c" + run)
        launch()
        try waitUntil("允许以后分享的那条有处理任务") {
            let now = try self.serverCounts(email)
            return now.items == 2 && now.storageOnly == 1 && now.jobs > 0
        }

        // 把先前只存着的那条单独交给服务器：合成页在回环地址上，服务器读不到，重试照常出现。
        launch()
        element("topbar.search").tap()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText(run)
        try waitUntil("两条分享都在本机") { matches.count == 2 }
        matches.element(boundBy: 1).tap()  // 新的在前
        XCTAssertTrue(element("detail.title").waitForExistence(timeout: 10))
        XCTAssertFalse(element("article.retry").exists)
        reveal("detail.allow")
        element("detail.allow").tap()
        let confirm = app.alerts.buttons["允许处理"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        try waitUntil("服务器接手这一条") { try self.serverCounts(email).storageOnly == 0 }
        // 不离开这一页，处理结果也要自己出来。
        XCTAssertTrue(element("article.retry").waitForExistence(timeout: 90), "允许处理后可以重试")
    }

    // MARK: - 逐页截图

    func testAccountPagesDay() throws {
        try tour(invite: 4, suffix: "day", arguments: ["-fubiao.appearance", "day"])
    }

    func testAccountPagesNight() throws {
        try tour(invite: 5, suffix: "night", arguments: ["-fubiao.appearance", "night"])
    }

    func testAccountPagesLargestText() throws {
        try tour(invite: 6, suffix: "large", arguments: [
            "-fubiao.appearance", "day",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
        ])
    }

    func testLoginEmailOnSmallScreenAtLargestText() throws {
        suffix = "large"
        launch(["-fubiao.appearance", "day",
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        signOutIfNeeded()
        openSettings()
        reveal("settings.email")
        element("settings.email").tap()
        XCTAssertTrue(element("login.email").waitForExistence(timeout: 10))
        reveal("login.email")
        try shot("small-login-before-typing")

        let email = "sample.long.address@fubiao.test"
        type(email, into: "login.email")
        assertReady("login.email")
        XCTAssertEqual(element("login.email").value as? String, email)
        try shot("small-login-email-entered")
        element("login.email").typeText("\n")
        assertReady("login.invite")
        try shot("small-login-next-field")

        element("login.close").tap()
        XCTAssertTrue(element("login.email").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
    }

    func testAccessibilityTour() throws {
        guard let appearance = env["FUBIAO_ACCESS_APPEARANCE"] else {
            throw XCTSkip("用 python3 ios/acceptance.py access 跑")
        }
        auditScreens = true
        try tour(invite: 0, suffix: appearance, arguments: [
            "-fubiao.appearance", appearance,
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
        ])
    }

    private func tour(invite: Int, suffix: String, arguments: [String]) throws {
        self.suffix = suffix
        unfold()
        launch(arguments)
        signOutIfNeeded()
        try shot("01-home")
        capture("截图前记的 \(unique)")

        openSettings()
        reveal("settings.email")
        try shot("02-settings-signed-out")
        reveal("settings.privacy")
        element("settings.privacy").tap()
        XCTAssertTrue(app.navigationBars["隐私政策"].waitForExistence(timeout: 5))
        try shot("03-privacy")
        back(from: "隐私政策")
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))

        reveal("settings.email")
        element("settings.email").tap()
        XCTAssertTrue(element("login.email").waitForExistence(timeout: 5))
        try shot("04-login-email")
        for (link, title, name) in [("login.scan", "连接服务器", "04c-login-connect"),
                                    ("login.privacy", "隐私政策", "04d-login-privacy")] {
            reveal(link)
            element(link).tap()
            XCTAssertTrue(element("login.email").waitForNonExistence(timeout: 5))
            try shot(name)
            back(from: title)
            XCTAssertTrue(element("login.email").waitForExistence(timeout: 5))
        }
        useServer("http://127.0.0.1:9")
        type("offline@fubiao.test", into: "login.email")
        reveal("login.send")
        element("login.send").tap()
        try tourProblem("04-login-email-error", button: "login.send")
        clear("login.email")
        useServer(env["FUBIAO_ACCOUNT_URL"]!)
        let email = "tour-\(suffix)-\(unique.lowercased())@fubiao.test"
        type(email, into: "login.email")
        XCTAssertEqual(element("login.email").value as? String, email)
        element("login.email").typeText("\n")
        assertReady("login.invite")
        element("login.invite").typeText(invites[invite])
        try shot("05-login-email-keyboard")
        reveal("login.send")
        element("login.send").tap()
        XCTAssertTrue(element("login.code").waitForExistence(timeout: 20))
        try shot("06-login-code-keyboard")

        let real = try code(for: email)
        type(real == "000000" ? "111111" : "000000", into: "login.code")
        assertAboveKeyboard("login.submit")
        element("login.submit").tap()
        try tourProblem("07-login-code-wrong", button: "login.submit")
        clear("login.code")
        type(real, into: "login.code")
        XCTAssertEqual(element("login.code").value as? String, real)
        assertAboveKeyboard("login.submit")
        element("login.submit").tap()
        dismissSystemAlert()

        XCTAssertTrue(element("login.move").waitForExistence(timeout: 15))
        try shot("08-move")
        reveal("login.keep")
        element("login.keep").tap()
        XCTAssertTrue(element("login.allow").waitForExistence(timeout: 20))
        try shot("09-consent")
        reveal("login.allow")
        element("login.allow").tap()
        if element("login.done").waitForExistence(timeout: 10) {
            try shot("10-processing")
            reveal("login.done")
            element("login.done").tap()
        }

        XCTAssertTrue(element("login.email").waitForNonExistence(timeout: 10))
        openSettings()
        reveal("settings.account.email")
        try shot("11-settings-account")
        reveal("settings.account.delete")
        try shot("12-settings-quota-and-danger")
        element("settings.account.signOut").tap()
        XCTAssertTrue(element("signOut.cancel").waitForExistence(timeout: 10))
        try shot("13-sign-out")
        reveal("signOut.cancel")
        element("signOut.cancel").tap()

        reveal("settings.account.delete")
        element("settings.account.delete").tap()
        XCTAssertTrue(element("delete.confirm").waitForExistence(timeout: 5))
        try shot("14-delete")
        type(email, into: "delete.email")
        // 键盘开着，手指在它上面就能把第二栏滑出来。
        assertAboveKeyboard("delete.phrase")
        reveal("delete.email")
        element("delete.email").typeText("\n")
        assertReady("delete.phrase")
        try shot("15-delete-keyboard")
        element("delete.phrase").typeText("注销账号")
        for button in ["delete.cancel", "delete.confirm"] { assertAboveKeyboard(button) }
        XCTAssertTrue(element("delete.confirm").isEnabled)
        try shot("16-delete-ready")
    }

    // MARK: - 动作

    private var suffix = ""
    private var auditScreens = false
    private var unique: String { String(UUID().uuidString.prefix(6)) }
    private var invites: [String] { (env["FUBIAO_INVITES"] ?? "").components(separatedBy: ",") }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func rows(containing text: String) -> XCUIElementQuery {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'home.row' AND label CONTAINS %@", text))
    }

    private func row(containing text: String) -> XCUIElement { rows(containing: text).firstMatch }

    private func launch(_ arguments: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(element("topbar.settings").waitForExistence(timeout: 20)
                      || element("login.code").waitForExistence(timeout: 1))
        // 上一条用例停在验证码页时，启动会直接回到那一页。
        if element("login.back").exists { element("login.back").tap() }
        if element("login.close").exists { element("login.close").tap() }
    }

    /// 滚到看得见、点得到。大字号下很多键在屏幕外。
    private func reveal(_ id: String) {
        let target = element(id)
        XCTAssertTrue(target.waitForExistence(timeout: 10), id)
        if id == "settings.email" {
            let bar = app.navigationBars["设置"]
            let window = app.windows.firstMatch.frame
            func isVisible() -> Bool {
                let frame = target.frame
                return target.isHittable && frame.minY >= bar.frame.maxY && frame.maxY <= window.maxY
            }
            for _ in 0..<8 where !isVisible() { scroll(toward: target) }
            return XCTAssertTrue(isVisible(), "登录入口要完整露在导航栏下方")
        }
        for _ in 0..<12 where !target.isHittable { scroll(toward: target) }
        XCTAssertTrue(target.isHittable, id)
    }

    /// 键盘开着时从它上沿以上起滑，滑在键盘上页面不动。按住拖、停住再松手，不会甩出去；
    /// 只有目标确实在上面才往下拖，且只拖够用的距离，不会把浮层拉掉。
    private func scroll(toward target: XCUIElement) {
        let window = app.windows.firstMatch
        let size = window.frame.size
        let keyboard = app.keyboards.firstMatch
        // iOS 26 的无障碍键盘边框从键帽算起；上面还有一截会吃掉手势的背景。
        let bottom = keyboard.exists ? keyboard.frame.minY - 80 : size.height - 80
        let top: CGFloat = 180
        let down = target.frame.midY < (top + bottom) / 2
        let distance = down ? min(bottom - top, max(60, top + 40 - target.frame.minY)) : bottom - top
        // 从表单留白起滑，避免按到提醒开关或触发文字选择。
        let isForm = target.identifier.hasPrefix("delete.") || target.identifier.hasPrefix("login.")
        let x = keyboard.exists && isForm
            ? max(8, target.frame.minX - window.frame.minX - 8) : size.width / 2
        func point(_ y: CGFloat) -> XCUICoordinate {
            window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
        }
        point(down ? top : bottom).press(forDuration: 0.05, thenDragTo: point(down ? top + distance : bottom - distance),
                                         withVelocity: .slow, thenHoldForDuration: 0.1)
    }

    /// 键盘开着时能滑到它上面，而且滑的过程中键盘和浮层都还在。
    private func assertAboveKeyboard(_ id: String) {
        let target = element(id)
        XCTAssertTrue(target.waitForExistence(timeout: 5), id)
        let keyboard = app.keyboards.firstMatch
        for _ in 0..<8 {
            XCTAssertTrue(keyboard.exists, "键盘要还开着")
            if target.isHittable && target.frame.maxY <= keyboard.frame.minY - 48 { return }
            scroll(toward: target)
        }
        XCTAssertTrue(keyboard.exists, "键盘要还开着")
        XCTAssertTrue(target.isHittable, id)
        XCTAssertLessThanOrEqual(target.frame.maxY, keyboard.frame.minY - 48, "\(id) 要整个露在键盘上方")
    }

    /// 回车之后焦点到了这一栏，而且这一栏在键盘上方。不替它滑。
    private func assertReady(_ id: String) {
        let field = element(id)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "键盘应已打开")
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hasKeyboardFocus == true AND hittable == true"), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed, "\(id) 要拿到焦点并露出来")
        XCTAssertLessThanOrEqual(field.frame.maxY, app.keyboards.firstMatch.frame.minY, "\(id) 要在键盘上方")
    }

    /// 新模拟器第一次弹出写字键盘时，系统的滑行输入介绍可能盖住按键。
    private func dismissKeyboardTip() {
        let next = app.buttons.matching(NSPredicate(format: "label IN {'Continue', '继续'}")).firstMatch
        if next.waitForExistence(timeout: 2) {
            print("滑行输入引导位于浮标的键盘视图：\(next.debugDescription)")
            next.tap()
            XCTAssertTrue(next.waitForNonExistence(timeout: 5), "滑行输入介绍应移开")
        }
        let key = app.keyboards.firstMatch.keys["a"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: key)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed, "写字键盘应能点击")
    }

    /// 登录页盖在设置页上时，底下那一页的返回键也在树里。
    private func back(from title: String) {
        let bar = app.navigationBars[title]
        XCTAssertTrue(bar.waitForExistence(timeout: 5), title)
        let inBar = bar.descendants(matching: .any).matching(identifier: "BackButton").firstMatch
        // Duo 内屏的返回键在导航栏同级的工具栏里。
        let inToolbar = app.toolbars.descendants(matching: .any).matching(identifier: "BackButton")
        guard let button = inBar.isHittable ? inBar : inToolbar.allElementsBoundByIndex.last(where: \.isHittable)
        else { return XCTFail("\(title) 没有可点击的返回键") }
        button.tap()
    }

    /// iPhone Duo 上展开铰链看内屏；别的机器没有铰链。
    private func unfold() {
        guard XCUIDevice.shared.responds(to: NSSelectorFromString("hinge")), let hinge = XCUIDevice.shared.hinge else { return }
        hinge.angle = .pi
    }

    /// 让隔离服务端进入某种状态（`acceptance.py` 改库），等它改完。
    private func serverState(_ state: String, _ email: String) throws {
        let request = URL(fileURLWithPath: try XCTUnwrap(env["FUBIAO_MAIL_DIR"])).appendingPathComponent("state")
        try "\(state) \(email)".write(to: request, atomically: true, encoding: .utf8)
        for _ in 0..<300 where FileManager.default.fileExists(atPath: request.path) { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: request.path), "服务端状态没造成：\(state)")
    }

    private func shareThroughSafari(_ address: String) {
        let safari = openSafariShare(address)
        safari.buttons["share.save"].tap()
        XCTAssertTrue(safari.buttons["share.done"].waitForExistence(timeout: 20))
        safari.buttons["share.done"].tap()
    }

    /// 应用自己看到的当前空间、记录和系统待发通知。走验收包里的场景视图，读完应用退出，再照常打开。
    private func appReport() throws -> AppReport {
        let file = URL(fileURLWithPath: try XCTUnwrap(env["FUBIAO_MAIL_DIR"]))
            .appendingPathComponent("report-\(UUID().uuidString).json")
        app.terminate()
        let probe = XCUIApplication()
        probe.launchEnvironment = ["FUBIAO_SCENARIO": "wait", "FUBIAO_REPORT": file.path]
        probe.launch()
        for _ in 0..<150 where !FileManager.default.fileExists(atPath: file.path) { Thread.sleep(forTimeInterval: 0.2) }
        let report = try JSONDecoder().decode(AppReport.self, from: Data(contentsOf: file))
        XCTAssertNil(report.error)
        XCTAssertTrue(probe.wait(for: .notRunning, timeout: 30))
        launch()
        return report
    }

    private func waitUntil(_ what: String, _ condition: () throws -> Bool) throws {
        for _ in 0..<60 {
            if try condition() { return }
            Thread.sleep(forTimeInterval: 1)
        }
        XCTFail("一分钟内没等到：\(what)")
    }

    private var profileFolder: String {
        get throws {
            try XCTUnwrap(appContainer(), "找不到验收应用的数据目录") + "/Library/Application Support/Fubiao/acceptance"
        }
    }

    private func accountFolders() throws -> [String] {
        let root = try profileFolder
        return ["accounts", "trash"].flatMap { (try? FileManager.default.contentsOfDirectory(atPath: root + "/" + $0)) ?? [] }
    }

    /// 应用数据目录里字节中带这段话的文件。
    private func files(containing text: String) throws -> [String] {
        let root = try XCTUnwrap(appContainer(), "找不到验收应用的数据目录")
        let wanted = Data(text.utf8)
        return (FileManager.default.enumerator(atPath: root)?.allObjects as? [String] ?? []).filter {
            (try? Data(contentsOf: URL(fileURLWithPath: root + "/" + $0)))?.range(of: wanted) != nil
        }
    }

    /// 这个账号在隔离服务端上的记录数、只存着的记录数、处理任务数和模型调用数（`acceptance.py` 查库）。
    private func serverCounts(_ email: String) throws -> ServerCounts {
        try serverState("counts", email)
        let answer = URL(fileURLWithPath: try XCTUnwrap(env["FUBIAO_MAIL_DIR"])).appendingPathComponent("counts")
        let numbers = try String(contentsOf: answer, encoding: .utf8).split(separator: " ").compactMap { Int($0) }
        XCTAssertEqual(numbers.count, 4)
        return ServerCounts(items: numbers[0], storageOnly: numbers[1], jobs: numbers[2], modelCalls: numbers[3])
    }

    /// 只对验收包当前打开的账号库制造读失败。
    private func activeAccountDatabase() throws -> String {
        struct Pointer: Decodable { let current: UUID }
        let root = try XCTUnwrap(appContainer(), "找不到验收应用的数据目录")
            + "/Library/Application Support/Fubiao/acceptance"
        let bytes = try Data(contentsOf: URL(fileURLWithPath: root + "/space.json"))
        let account = try JSONDecoder().decode(Pointer.self, from: bytes)
        return root + "/accounts/" + account.current.uuidString.lowercased() + "/inbox.sqlite3"
    }

    private func renameOutbox(in path: String, from name: String, to new: String) -> Bool {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return false }
        sqlite3_busy_timeout(database, 3000)
        return sqlite3_exec(database, "ALTER TABLE \(name) RENAME TO \(new)", nil, nil, nil) == SQLITE_OK
    }

    /// 报错要落在看得见的地方，主按钮最多一滑就到。
    private func assertProblemInView(_ name: String, button: String) throws {
        struct Placement: Equatable {
            let visibleArea: CGRect
            let problem: CGRect
            let button: CGRect
            let problemHittable: Bool
            let buttonHittable: Bool
            var problemVisible: Bool { problemHittable && visibleArea.contains(problem) }
            var buttonVisible: Bool { buttonHittable && visibleArea.contains(button) }
        }
        let problem = element("account.problem")
        XCTAssertTrue(problem.waitForExistence(timeout: 40))
        let send = element(button)
        let nav = app.navigationBars[button == "login.send" ? "邮箱登录" : "输入验证码"]
        let keyboard = app.keyboards.firstMatch
        func placement() -> Placement {
            let window = app.windows.firstMatch.frame
            let top = nav.frame.maxY
            let bottom = keyboard.exists ? keyboard.frame.minY - 48 : window.maxY
            return Placement(visibleArea: CGRect(x: window.minX, y: top, width: window.width, height: max(0, bottom - top)),
                             problem: problem.frame, button: send.frame,
                             problemHittable: problem.isHittable, buttonHittable: send.isHittable)
        }
        // 产品等键盘和新卡片排好版才自动滚动，测试在这期间不滑。
        let earliest = ProcessInfo.processInfo.systemUptime + 0.9
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            ProcessInfo.processInfo.systemUptime >= earliest && placement().problemVisible
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed, "报错卡应自动完整露出")
        let before = placement()
        try shot(name)
        let after = placement()
        print("\(name) 截图前 \(before)，截图后 \(after)")
        XCTAssertTrue(after.problemVisible, "截图后报错卡仍应完整露出")
        XCTAssertEqual(after, before, "截图不应改变报错卡、按钮或可视区域的位置")
        if !after.buttonVisible { scroll(toward: send) }
        XCTAssertTrue(placement().buttonVisible, "\(button) 最多一滑就完整露出")
        XCTAssertTrue(send.isEnabled, "遇到可恢复的错误后仍可继续提交")
    }

    private func tourProblem(_ name: String, button: String) throws {
        guard auditScreens else { return try assertProblemInView(name, button: button) }
        struct Placement {
            let visibleArea: CGRect
            let problem: CGRect
            let button: CGRect
            let problemHittable: Bool
            let buttonHittable: Bool
            var problemVisible: Bool { problemHittable && visibleArea.contains(problem) }
            var buttonVisible: Bool { buttonHittable && visibleArea.contains(button) }
        }
        let problem = element("account.problem")
        XCTAssertTrue(problem.waitForExistence(timeout: 40))
        let action = element(button)
        let nav = app.navigationBars[button == "login.send" ? "邮箱登录" : "输入验证码"]
        let keyboard = app.keyboards.firstMatch
        let window = app.windows.firstMatch
        func placement() -> Placement {
            let frame = window.frame
            let top = nav.frame.maxY
            let bottom = keyboard.exists ? keyboard.frame.minY - 48 : frame.maxY
            let visibleArea = CGRect(x: frame.minX, y: top, width: frame.width, height: max(0, bottom - top))
            return Placement(visibleArea: visibleArea, problem: problem.frame, button: action.frame,
                             problemHittable: problem.isHittable, buttonHittable: action.isHittable)
        }
        let earliest = ProcessInfo.processInfo.systemUptime + 0.9
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            ProcessInfo.processInfo.systemUptime >= earliest && placement().problemVisible
        }, object: nil)
        let result = XCTWaiter.wait(for: [ready], timeout: 5)
        let before = placement()

        let page = "account-" + name
        let previous = continueAfterFailure
        continueAfterFailure = true
        defer { continueAfterFailure = previous }
        print("\(page) 手势前 \(before)")
        try captureAccessScreenshot(page + "-before-gesture", test: self)
        XCTAssertEqual(result, .completed, "报错卡应自动完整露出")
        XCTAssertTrue(before.problemVisible, "报错卡应完整露在键盘上方")
        if !before.buttonVisible { app.swipeUp() }
        let beforeAudit = placement()
        print("\(page) 审计紧前 \(beforeAudit)")
        XCTAssertTrue(beforeAudit.buttonVisible, "\(button) 最多一滑就完整露出")
        XCTAssertTrue(action.isEnabled, "遇到可恢复的错误后仍可继续提交")
        try auditPage(page, app: app, test: self)
        var afterAudit = placement()
        print("\(page) 审计后 \(afterAudit)")
        try captureAccessScreenshot(page + "-after-audit", test: self)
        // 系统审计可能滚走表单。恢复审计前已经露出的元素，再继续巡览。
        func displaced(_ value: Placement) -> CGRect? {
            if beforeAudit.buttonVisible && !value.buttonVisible { return value.button }
            if beforeAudit.problemVisible && !value.problemVisible { return value.problem }
            return nil
        }
        guard displaced(afterAudit) != nil else { return }
        let scroll = app.scrollViews.firstMatch
        let origin = window.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<6 {
            guard let target = displaced(afterAudit), !target.isEmpty else { break }
            let area = scroll.frame.intersection(afterAudit.visibleArea)
            guard !area.isEmpty else { break }
            let moveUp = target.midY > area.midY
            let from = origin.withOffset(CGVector(dx: area.midX, dy: area.minY + area.height * (moveUp ? 0.8 : 0.2)))
            let to = origin.withOffset(CGVector(dx: area.midX, dy: area.minY + area.height * (moveUp ? 0.2 : 0.8)))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.1)
            afterAudit = placement()
        }
        print("\(page) 审计后恢复 \(afterAudit)")
        try captureAccessScreenshot(page + "-restored", test: self)
        XCTAssertNil(displaced(afterAudit), "恢复审计前可见的报错卡和主按钮")
    }

    private func type(_ text: String, into id: String) {
        reveal(id)
        element(id).tap()
        element(id).typeText(text)
    }

    private func clear(_ id: String) {
        let field = element(id)
        XCTAssertTrue(field.waitForExistence(timeout: 5), id)
        let bar = app.navigationBars[id == "login.code" ? "输入验证码" : "邮箱登录"]
        let keyboard = app.keyboards.firstMatch
        let window = app.windows.firstMatch
        func isVisible() -> Bool {
            let frame = field.frame
            let bottom = keyboard.exists ? keyboard.frame.minY - 48 : window.frame.maxY
            return field.isHittable && frame.minY >= bar.frame.maxY && frame.maxY <= bottom
        }
        for _ in 0..<8 where !isVisible() { scroll(toward: field) }
        XCTAssertTrue(isVisible(), "\(id) 要完整露出才能点到输入框末尾")

        let end = field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5))
        func remainingCount() -> Int {
            guard let value = field.value as? String, value != field.placeholderValue else { return 0 }
            return value.count
        }
        field.tap()
        end.tap()
        var count = remainingCount()
        if count > 0 {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: count))
            count = remainingCount()
        }
        // 小屏长值的光标可能在最后一字左边，删短后重新点到末尾。
        if count > 0 {
            end.tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: count))
        }
        XCTAssertEqual(remainingCount(), 0, "\(id) 应清空")
        assertReady(id)
    }

    private func openSettings() {
        if app.navigationBars["设置"].exists { return }
        let settings = element("topbar.settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
    }

    private func goHome() {
        if app.navigationBars["设置"].exists { back(from: "设置") }
        XCTAssertTrue(element("topbar.settings").waitForExistence(timeout: 10))
    }

    private func capture(_ text: String, reminderTitle: String? = nil) {
        goHome()
        let bar = element("composer.open")
        XCTAssertTrue(bar.waitForExistence(timeout: 10))
        bar.tap()
        let field = element("composer.text")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        assertReady("composer.text")
        dismissKeyboardTip()
        field.typeText(text)
        let value = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", text), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [value], timeout: 5), .completed, "写字框应收到完整文字，实际：\(field.value ?? "空")")
        let submit = element("composer.submit")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"),
                                                object: submit)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed, "收下按钮应可用")
        submit.tap()
        XCTAssertTrue(element("composer.text").waitForNonExistence(timeout: 5))
        if let reminderTitle {
            dismissSystemAlert(timeout: 5)
            // 海面显示的提醒不会在下面的最近收下列表再出现一遍。
            let item = app.buttons.matching(NSPredicate(
                format: "label CONTAINS %@ AND (identifier == 'home.row' OR label BEGINSWITH %@ OR label BEGINSWITH %@)",
                reminderTitle, "今天的提醒，", "已到期，"
            )).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5), "首页应显示刚收下的提醒")
            print("首页提醒：\(item.label) [\(item.identifier)]")
        } else {
            XCTAssertTrue(row(containing: text).waitForExistence(timeout: 5), "首页应出现刚收下的记录")
        }
    }

    /// 上一条用例可能停在登录状态。
    private func signOutIfNeeded() {
        openSettings()
        let signOut = element("settings.account.signOut")
        if !signOut.waitForExistence(timeout: 2) { return goHome() }
        reveal("settings.account.signOut")
        signOut.tap()
        let leave = element("signOut.leave"), confirm = element("signOut.confirm")
        if confirm.waitForExistence(timeout: 8) { confirm.tap() } else {
            XCTAssertTrue(leave.exists)
            reveal("signOut.leave")
            leave.tap()
        }
        XCTAssertTrue(element("topbar.settings").waitForExistence(timeout: 15))
        goHome()
    }

    private func openLogin(server: String) {
        openSettings()
        reveal("settings.email")
        element("settings.email").tap()
        XCTAssertTrue(element("login.email").waitForExistence(timeout: 5))
        useServer(server)
    }

    private func useServer(_ address: String) {
        if element("login.changeServer").exists {
            reveal("login.changeServer")
            element("login.changeServer").tap()
        }
        XCTAssertTrue(element("login.server").waitForExistence(timeout: 5))
        clear("login.server")
        element("login.server").typeText(address)
        XCTAssertEqual(element("login.server").value as? String, address)
    }

    private func requestCode(email: String, invite: Int) {
        openLogin(server: env["FUBIAO_ACCOUNT_URL"]!)
        type(email, into: "login.email")
        type(invites[invite], into: "login.invite")
        reveal("login.send")
        element("login.send").tap()
        XCTAssertTrue(element("login.code").waitForExistence(timeout: 20))
    }

    /// 从首页走完邮箱和验证码两步；默认空间有内容时选「先留在本机」。
    private func logIn(_ email: String, invite: Int?) throws {
        openLogin(server: env["FUBIAO_ACCOUNT_URL"]!)
        type(email, into: "login.email")
        if let invite { type(invites[invite], into: "login.invite") }
        try? FileManager.default.removeItem(at: codeFile(email))
        reveal("login.send")
        element("login.send").tap()
        XCTAssertTrue(element("login.code").waitForExistence(timeout: 20))
        type(try code(for: email), into: "login.code")
        reveal("login.submit")
        element("login.submit").tap()
        dismissSystemAlert()
        keepLocalIfAsked()
    }

    /// 首页、草稿和查找里都没有另一个账号的字。
    private func assertAbsent(_ record: String, _ draft: String) {
        goHome()
        XCTAssertFalse(row(containing: record).exists, "首页看得到上一个账号的记录")
        element("composer.open").tap()
        XCTAssertTrue(element("composer.text").waitForExistence(timeout: 5))
        XCTAssertFalse((element("composer.text").value as? String ?? "").contains(draft), "草稿带到了另一个账号")
        element("composer.close").tap()
        XCTAssertTrue(element("composer.text").waitForNonExistence(timeout: 5))
        element("topbar.search").tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("甲的")
        sleep(2)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", record)).firstMatch.exists,
                       "查找翻得到上一个账号的记录")
        // 查找页盖着时重启最省事：下一步从首页开始。
        app.terminate()
        launch()
    }

    /// 同一个邮箱 60 秒内只能要一次验证码。
    private func waitOutCodeInterval(since: Date) {
        Thread.sleep(forTimeInterval: max(0, 62 - Date().timeIntervalSince(since)))
    }

    private func codeFile(_ email: String) -> URL {
        URL(fileURLWithPath: env["FUBIAO_MAIL_DIR"] ?? "").appendingPathComponent("code-\(email)")
    }

    /// 应用的临时导出目录。
    private func appContainer() -> String? {
        guard let device = env["SIMULATOR_SHARED_RESOURCES_DIRECTORY"] else { return nil }
        let containers = device + "/Containers/Data/Application"
        let all = (try? FileManager.default.contentsOfDirectory(atPath: containers)) ?? []
        return all.map { containers + "/" + $0 }
            .first { FileManager.default.fileExists(atPath: $0 + "/Library/Application Support/Fubiao/acceptance") }
    }

    private func exportFolder() -> String? { appContainer().map { $0 + "/tmp/export" } }

    private func exportedFiles() throws -> [String] {
        let folder = try XCTUnwrap(exportFolder(), "找不到应用的数据目录")
        // 系统下载任务的半成品会落在 tmp 根上，有没有内容都算。
        let root = (folder as NSString).deletingLastPathComponent
        let partial = ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [])
            .filter { $0.hasPrefix("CFNetworkDownload") }
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []) + partial
    }

    private func signIn(invite: Int) throws -> String {
        let email = "ui-\(unique.lowercased())@fubiao.test"
        requestCode(email: email, invite: invite)
        type(try code(for: email), into: "login.code")
        reveal("login.submit")
        element("login.submit").tap()
        dismissSystemAlert()
        return email
    }

    private func code(for email: String) throws -> String {
        let file = URL(fileURLWithPath: try XCTUnwrap(env["FUBIAO_MAIL_DIR"])).appendingPathComponent("code-\(email)")
        for _ in 0..<100 {
            if let text = try? String(contentsOf: file, encoding: .utf8), text.count == 6 { return text }
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTFail("没收到 \(email) 的验证码")
        throw CancellationError()
    }

    /// 打开提醒时系统会问一次通知权限。
    private func dismissSystemAlert(timeout: TimeInterval = 2) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.alerts.buttons.matching(NSPredicate(format: "label IN {'允许', 'Allow'}")).firstMatch
        if allow.waitForExistence(timeout: timeout) { allow.tap() }
    }

    private func keepLocalIfAsked() {
        let keep = element("login.keep")
        if keep.waitForExistence(timeout: 8) {
            reveal("login.keep")
            keep.tap()
        }
    }

    private func finishConsent(allow: Bool) {
        let id = allow ? "login.allow" : "login.decline"
        XCTAssertTrue(element(id).waitForExistence(timeout: 20))
        reveal(id)
        element(id).tap()
        if allow && element("login.done").waitForExistence(timeout: 10) {
            reveal("login.done")
            element("login.done").tap()
        }
        XCTAssertTrue(element("topbar.settings").waitForExistence(timeout: 15))
    }

    private func shot(_ name: String) throws {
        Thread.sleep(forTimeInterval: 1.2)
        if auditScreens {
            try auditPage("account-" + name, app: app, test: self)
            return
        }
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "\(name)-\(suffix)"
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let directory = env["FUBIAO_SHOTS"] else { return }
        try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: directory)
            .appendingPathComponent("\(name)-\(suffix).png"))
    }
}

private struct AppReport: Decodable {
    let space: String
    let notifications: [String]
    let records: [[String: String]]
    let handoffEntries: Int?
    let error: String?
    var texts: [String] { records.compactMap { $0["text"] } }
}

private struct ServerCounts: Equatable {
    let items, storageOnly, jobs, modelCalls: Int
}

/// 用同一个邮箱另配一台「设备」，直接读服务器上有什么。
private struct ServerReader {
    private let address: URL
    private let token: String

    init(email: String, address: String, code: () throws -> String) throws {
        let base = try XCTUnwrap(URL(string: address))
        let mail = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FUBIAO_MAIL_DIR"] ?? "")
            .appendingPathComponent("code-\(email)")
        try? FileManager.default.removeItem(at: mail)
        _ = try Self.send(base, "v1/auth/email/code", body: ["email": email])
        let paired = try Self.send(base, "v1/auth/email/verify", body: ["email": email, "code": try code()])
        let claimed = try Self.send(base, "v1/pairing/claim", body: [
            "code": try XCTUnwrap(paired["code"] as? String), "device_id": UUID().uuidString.lowercased(),
            "device_name": "核对", "platform": "other", "timezone": "Asia/Shanghai", "account_isolation": true
        ])
        self.address = base
        token = try XCTUnwrap(claimed["token"] as? String)
    }

    func texts() throws -> [String] {
        let list = try Self.send(address, "v1/items?archived=all&limit=200", token: token)
        return try XCTUnwrap(list["items"] as? [[String: Any]]).compactMap { $0["raw_text"] as? String }
    }

    private static func send(_ base: URL, _ path: String, body: [String: Any]? = nil,
                             token: String? = nil) throws -> [String: Any] {
        var request = URLRequest(url: try XCTUnwrap(URL(string: base.absoluteString + "/" + path)))
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let done = DispatchSemaphore(value: 0)
        var result: (Data?, Int) = (nil, 0)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            result = (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 30)
        // 只报状态码：应答里有配对码和令牌。
        XCTAssertTrue((200..<300).contains(result.1), "核对请求 \(path) 返回 \(result.1)")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: result.0 ?? Data()) as? [String: Any])
    }
}
