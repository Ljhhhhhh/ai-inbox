import XCTest

/// 真等一条本地通知弹出来再点上面的按钮。每条要等两分钟，只在设了 `FUBIAO_NOTIFICATIONS=1` 时跑。
final class ReminderNotificationUITests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard env["FUBIAO_NOTIFICATIONS"] == "1" else { throw XCTSkip("需要等通知到点") }
    }

    private func shot(_ name: String) throws {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let directory = env["FUBIAO_SHOTS"] else { return }
        try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
    }

    private func value(_ path: String, _ run: String) throws -> Double {
        try AcceptanceDatabase.number("SELECT coalesce(json_extract(CAST(payload AS TEXT), '$.\(path)'), 0) FROM items "
                                      + "WHERE instr(CAST(payload AS TEXT), '\(run)') > 0")
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// 写一条两分钟后提醒的待办。
    private func arrange(_ run: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        let bar = element(app, "composer.open")
        XCTAssertTrue(bar.waitForExistence(timeout: 20))
        bar.tap()
        let field = element(app, "composer.text")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("2分钟后交房租 " + run)
        element(app, "composer.submit").tap()
        // 有一次点了没反应，原因没查出来。不重试，当场报出来，别拖到查库才失败。
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), "点了「收下」，面板应当收起")
        let allow = springboard.alerts.buttons.matching(NSPredicate(format: "label IN {'Allow', '允许'}")).firstMatch
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        sleep(5)
        return app
    }

    private func banner() -> XCUIElement {
        springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS '你安排的待办到时间了'")).firstMatch
    }

    /// 长按横幅展开按钮，点其中一个。
    private func choose(_ title: String, shotName: String) throws {
        let notice = banner()
        XCTAssertTrue(notice.waitForExistence(timeout: 180), "提醒应当到点弹出")
        notice.press(forDuration: 1.5)
        let button = springboard.buttons[title].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        for other in ["做完了", "一小时后", "换个时间"] { XCTAssertTrue(springboard.buttons[other].exists, other) }
        try shot(shotName)
        button.tap()
    }

    private func waitUntil(_ timeout: TimeInterval = 20, _ condition: () throws -> Bool) rethrows -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if try condition() { return true }
            sleep(1)
        }
        return try condition()
    }

    func testDoneFromAKilledApp() throws {
        let run = "d" + UUID().uuidString.prefix(8).lowercased()
        let app = arrange(run)
        XCTAssertGreaterThan(try value("reminderAt", run), 0, "写明几分钟后应当定下提醒")
        app.terminate()
        XCUIDevice.shared.press(.home)
        try choose("做完了", shotName: "notification-actions")
        XCTAssertTrue(try waitUntil { try value("completedAt", run) > 0 }, "后台启动也要做完这一条")
        XCTAssertEqual(try value("reminderAt", run), 0)
    }

    func testSnoozeThenUndoFromTheResultNotice() throws {
        let run = "s" + UUID().uuidString.prefix(8).lowercased()
        _ = arrange(run)
        let original = try value("reminderAt", run)
        XCTAssertGreaterThan(original, 0)
        XCUIDevice.shared.press(.home)
        try choose("一小时后", shotName: "notification-snooze")
        XCTAssertTrue(try waitUntil { try value("reminderAt", run) > original + 3000 })
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.005))
            .press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.8)))
        sleep(2)
        let result = springboard.buttons["ShortLook.Platter.Content.Seamless"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.label.contains("已推迟到"), result.label)
        try shot("notification-result")
        // 通知列表里的长按会被自动化当成横滑，改走左滑后的「查看」展开按钮。
        result.swipeLeft()
        let view = springboard.buttons.matching(NSPredicate(format: "label IN {'View', '查看'}")).firstMatch
        XCTAssertTrue(view.waitForExistence(timeout: 5))
        view.tap()
        let undo = springboard.buttons["撤销"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        try shot("notification-undo")
        undo.tap()
        XCTAssertTrue(try waitUntil { try value("reminderAt", run) == original }, "撤销期内应当回到原来的时间")
    }

    func testPickAnotherTimeOpensTheTimePage() throws {
        let run = "p" + UUID().uuidString.prefix(8).lowercased()
        let app = arrange(run)
        XCUIDevice.shared.press(.home)
        try choose("换个时间", shotName: "notification-pick")
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        XCTAssertTrue(element(app, "time.confirm").waitForExistence(timeout: 20))
        try shot("notification-pick-page")
    }
}
