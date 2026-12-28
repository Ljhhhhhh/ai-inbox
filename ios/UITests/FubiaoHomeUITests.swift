import XCTest

/// 首页主路径。跑在验收配置的独立资料库上；每条内容带随机后缀，重复跑互不影响。
final class FubiaoHomeUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        return app
    }

    /// 让应用的本地时间落在中午：「2小时后」总在今天，什么时刻跑都一样。
    private func keepAtNoon(_ app: XCUIApplication) {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let offset = 12 - utc.component(.hour, from: Date())
        // Etc/GMT 的正负号是反的：UTC+8 写作 Etc/GMT-8。
        app.launchEnvironment["TZ"] = "Etc/GMT" + (offset > 0 ? "-\(offset)" : "+\(-offset)")
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func row(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'home.row' AND label CONTAINS %@", text)).firstMatch
    }

    private func openComposer(_ app: XCUIApplication) -> XCUIElement {
        let bar = element(app, "composer.open")
        XCTAssertTrue(bar.waitForExistence(timeout: 10))
        bar.tap()
        let field = element(app, "composer.text")
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        return field
    }

    private var unique: String { String(UUID().uuidString.prefix(6)) }

    private func back(_ app: XCUIApplication) {
        // 查找页导航栏里还有搜索框的关闭键，要按返回键的标识点。
        let button = app.navigationBars.buttons["BackButton"]
        XCTAssertTrue(button.waitForExistence(timeout: 3))
        button.tap()
        XCTAssertTrue(element(app, "topbar.settings").waitForExistence(timeout: 3))
    }

    /// 冷启动后不等任何别的操作，右上两个入口都要进得去、退得回。
    func testTopBarNavigationRightAfterLaunch() {
        let app = launch()
        let settings = element(app, "topbar.settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        back(app)
        element(app, "topbar.search").tap()
        XCTAssertTrue(app.navigationBars["查找"].waitForExistence(timeout: 5))
        back(app)
    }

    func testCaptureShowsReceiptAndRow() {
        let app = launch()
        let text = "界面测试 \(unique)"
        openComposer(app).typeText(text)
        element(app, "composer.submit").tap()
        XCTAssertTrue(element(app, "toast.undo").waitForExistence(timeout: 3))
        XCTAssertTrue(row(app, containing: text).waitForExistence(timeout: 3))
    }

    /// 长按出菜单且不进详情；改类型、删掉后撤销；查找结果同样能长按。
    func testLongPressMenu() {
        let app = launch()
        let text = "长按 \(unique)"
        openComposer(app).typeText(text)
        element(app, "composer.submit").tap()
        let added = row(app, containing: text)
        XCTAssertTrue(added.waitForExistence(timeout: 3))

        added.press(forDuration: 0.8)
        let toTask = element(app, "rowMenu.toTask")
        XCTAssertTrue(toTask.waitForExistence(timeout: 3))
        toTask.tap()

        XCTAssertTrue(row(app, containing: "待办，" + text).waitForExistence(timeout: 3))
        row(app, containing: text).press(forDuration: 0.8)
        XCTAssertTrue(element(app, "rowMenu.done").waitForExistence(timeout: 3))
        element(app, "rowMenu.delete").tap()
        XCTAssertTrue(row(app, containing: text).waitForNonExistence(timeout: 3))
        element(app, "toast.undo").tap()
        XCTAssertTrue(row(app, containing: text).waitForExistence(timeout: 3))

        element(app, "topbar.search").tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(text)
        let hit = row(app, containing: text)
        XCTAssertTrue(hit.waitForExistence(timeout: 5))
        hit.press(forDuration: 0.8)
        let archive = element(app, "rowMenu.archive")
        XCTAssertTrue(archive.waitForExistence(timeout: 3))
        archive.tap()
        XCTAssertTrue(row(app, containing: "已归档").waitForExistence(timeout: 3))
    }

    /// 详情页左下角「更多」浮出菜单与底部「接着聊」输入条：检查布局、菜单项、书签切换、删掉二次确认与直接发聊。
    func testDetailMorePopover() throws {
        let app = launch()
        let text = "详情菜单 \(unique)"
        openComposer(app).typeText(text)
        element(app, "composer.submit").tap()
        let added = row(app, containing: text)
        XCTAssertTrue(added.waitForExistence(timeout: 3))
        added.tap()
        XCTAssertTrue(element(app, "detail.more").waitForExistence(timeout: 3))
        let replyField = element(app, "detail.reply.text")
        XCTAssertTrue(replyField.waitForExistence(timeout: 3))
        XCTAssertEqual(replyField.placeholderValue, "接着聊")

        element(app, "detail.more").tap()
        XCTAssertTrue(element(app, "more.archive").waitForExistence(timeout: 3))
        XCTAssertTrue(element(app, "more.bookmark").exists)
        XCTAssertTrue(element(app, "more.share").exists)
        XCTAssertTrue(element(app, "more.edit").exists)
        XCTAssertTrue(element(app, "more.curate").exists)
        XCTAssertTrue(element(app, "more.delete").exists)
        XCTAssertTrue(element(app, "more.close").exists)
        Thread.sleep(forTimeInterval: 0.45)
        try captureAccessScreenshot("ios-detail-more", test: self)

        element(app, "more.bookmark").tap()
        XCTAssertTrue(element(app, "more.archive").waitForNonExistence(timeout: 3))

        element(app, "detail.more").tap()
        XCTAssertTrue(element(app, "more.delete").waitForExistence(timeout: 3))
        element(app, "more.delete").tap()
        XCTAssertTrue(element(app, "delete.keep").waitForExistence(timeout: 3))
        element(app, "delete.keep").tap()

        replyField.tap()
        dismissKeyboardTip(app)
        replyField.typeText("从详情直接开聊")
        let sendButton = element(app, "detail.reply.send")
        XCTAssertTrue(sendButton.waitForExistence(timeout: 3))
        sendButton.tap()
        XCTAssertTrue(app.navigationBars["聊一聊"].waitForExistence(timeout: 5))
    }

    func testDraftSurvivesRelaunch() {
        var app = launch()
        let text = "没写完 \(unique)"
        openComposer(app).typeText(text)
        element(app, "composer.close").tap()
        XCUIDevice.shared.press(.home)
        app.terminate()

        app = launch()
        let field = openComposer(app)
        XCTAssertEqual(field.value as? String, text)
        // 收下把草稿清掉，不影响下一次。
        element(app, "composer.submit").tap()
        XCTAssertTrue(row(app, containing: text).waitForExistence(timeout: 3))
    }

    func testTabsSearchAndDetail() {
        let app = launch()
        let text = "查找测试 \(unique)"
        openComposer(app).typeText(text)
        element(app, "composer.submit").tap()
        XCTAssertTrue(row(app, containing: text).waitForExistence(timeout: 3))

        element(app, "home.tab.2").tap()
        XCTAssertTrue(row(app, containing: text).waitForExistence(timeout: 3))

        element(app, "topbar.search").tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        search.tap()
        search.typeText(text)
        let found = row(app, containing: text)
        XCTAssertTrue(found.waitForExistence(timeout: 3))
        found.tap()
        XCTAssertTrue(element(app, "detail.text").waitForExistence(timeout: 3))
    }

    // MARK: 走查截图

    private func shot(_ name: String, settle: TimeInterval = 1.2) {
        Thread.sleep(forTimeInterval: settle)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// 新模拟器第一次弹键盘会盖一层滑行输入的介绍。
    private func dismissKeyboardTip(_ app: XCUIApplication) {
        let next = app.buttons["Continue"]
        if next.waitForExistence(timeout: 1) { next.tap() }
    }

    /// 第一次定提醒会弹系统的通知授权框。
    private func allowNotifications() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.alerts.buttons.matching(NSPredicate(format: "label IN {'Allow', '允许'}")).firstMatch
        if allow.waitForExistence(timeout: 3) { allow.tap() }
    }

    /// `title` 是行里应该出现的字；定了时间的待办，行标题会去掉时间那几个字。
    private func capture(_ app: XCUIApplication, _ text: String, title: String? = nil, shotName: String? = nil) {
        openComposer(app).typeText(text)
        dismissKeyboardTip(app)
        if let shotName { shot(shotName) }
        element(app, "composer.submit").tap()
        let shown = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title ?? text)).firstMatch
        XCTAssertTrue(shown.waitForExistence(timeout: 5))
    }

    /// 上一次中途失败可能留下没做完的提醒，海面要留给这一次写的那条。
    private func clearSeaReminders(_ app: XCUIApplication) {
        XCTAssertTrue(element(app, "composer.open").waitForExistence(timeout: 10))
        for _ in 0..<12 {
            let complete = app.buttons["完成"].firstMatch
            guard complete.waitForExistence(timeout: 1) else { return }
            complete.tap()
            Thread.sleep(forTimeInterval: 0.6)
        }
    }

    /// 等回执退下去，截图里只留页面本身。
    private func waitForReceiptToLeave(_ app: XCUIApplication) {
        XCTAssertTrue(element(app, "toast.undo").waitForNonExistence(timeout: 8))
    }

    /// 日间：空手进来、键盘、回执、收放、提醒、做完、改期、时间页、想法详情。
    func testVisualTourDay() {
        let app = XCUIApplication()
        app.launchArguments = ["-fubiao.appearance", "day"]
        keepAtNoon(app)
        app.launch()
        clearSeaReminders(app)
        shot("01-first")
        let idea = "把阳台的薄荷换个大盆 \(unique)"
        capture(app, idea, shotName: "02-keyboard")
        shot("03-receipt", settle: 0.4)
        capture(app, "周末读完那篇讲潮汐的长文章")
        waitForReceiptToLeave(app)
        shot("04-home-items", settle: 0.4)

        app.swipeUp()
        shot("05-collapsed", settle: 0.8)
        app.swipeDown()
        shot("06-expanded", settle: 0.8)

        let reminderTitle = "交水电费 \(unique)"
        capture(app, "2小时后提醒我" + reminderTitle, title: reminderTitle)
        allowNotifications()
        waitForReceiptToLeave(app)
        shot("07-reminder")
        // 海面上已经写着这条，列表里不再露第二处（看不见的行也不行）。做完的旧记录不算。
        let open = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == 'home.row' AND label CONTAINS %@ AND NOT label CONTAINS '已完成'", reminderTitle))
        XCTAssertEqual(open.count, 0)
        app.swipeUp()
        XCTAssertTrue(open.firstMatch.waitForExistence(timeout: 3), "收起后这条落进列表第一行")
        shot("07b-reminder-collapsed", settle: 0.8)
        app.swipeDown()

        let change = app.buttons["改时间"].firstMatch
        XCTAssertTrue(change.waitForExistence(timeout: 3))
        change.tap()
        shot("09-reschedule", settle: 0.8)
        element(app, "reschedule.other").tap()
        shot("10-time", settle: 1.6)
        app.buttons["关闭，不改时间"].tap()

        let complete = app.buttons["完成"].firstMatch
        XCTAssertTrue(complete.waitForExistence(timeout: 3))
        complete.tap()
        shot("08-done", settle: 1.6)

        row(app, containing: idea).tap()
        XCTAssertTrue(element(app, "detail.text").waitForExistence(timeout: 3))
        // 想法没有「完成」和「定时间」，存储层不收。
        XCTAssertFalse(element(app, "detail.reschedule").exists)
        XCTAssertFalse(element(app, "detail.complete").exists)
        shot("17-detail-idea-day", settle: 0.8)
    }

    /// 夜间：设置里切换外观，再看首页、键盘、待办详情和查找；结束时改回跟随系统。
    func testVisualTourNight() {
        let app = XCUIApplication()
        keepAtNoon(app)
        app.launch()
        clearSeaReminders(app)
        let reminderTitle = "交水电费 \(unique)"
        capture(app, "2小时后提醒我" + reminderTitle, title: reminderTitle)
        allowNotifications()

        element(app, "topbar.settings").tap()
        shot("11-settings", settle: 0.8)
        app.buttons["夜间"].tap()
        XCTAssertTrue(app.buttons["夜间"].isSelected)
        shot("12-settings-night", settle: 0.8)
        back(app)
        shot("13-home-night", settle: 1.6)
        openComposer(app).typeText("夜里想到的一句话")
        dismissKeyboardTip(app)
        shot("14-keyboard-night", settle: 0.8)
        element(app, "composer.close").tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "今天的提醒")).firstMatch.tap()
        XCTAssertTrue(element(app, "detail.reschedule").waitForExistence(timeout: 3))
        shot("15-detail-task-night", settle: 1.6)
        element(app, "detail.complete").tap()
        back(app)
        element(app, "topbar.search").tap()
        shot("16-search-night")
        back(app)
        element(app, "topbar.settings").tap()
        app.buttons["跟随系统"].tap()
        XCTAssertTrue(app.buttons["跟随系统"].isSelected)
        back(app)
        // 没写完的那句收下，不留给别的用例。
        _ = openComposer(app)
        element(app, "composer.submit").tap()
    }

    /// 应用传了 `media` 以后才有这些入口；只打开来处，不拍照、不录音。
    func testAttachmentSourcesWhenMediaIsWired() throws {
        let app = launch()
        XCTAssertTrue(element(app, "composer.open").waitForExistence(timeout: 10))
        let add = element(app, "composer.add")
        try XCTSkipUnless(add.exists, "应用还没有传 media")
        add.tap()
        XCTAssertTrue(element(app, "composer.photos").waitForExistence(timeout: 3))
        XCTAssertTrue(element(app, "composer.files").exists)
        element(app, "composer.close").tap()
    }
}
