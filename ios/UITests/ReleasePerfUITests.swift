import XCTest

/// 由 perf.py 安装正式配置的模拟器包、灌入合成库。通过正常入口操作，耗时含 XCTest 自动化开销。
final class ReleasePerfUITests: XCTestCase {
    private func requireReleasePerf() throws {
        guard ProcessInfo.processInfo.environment["FUBIAO_RELEASE_PERF"] == "1" else {
            throw XCTSkip("用 ios/perf.py --release 指定合成库")
        }
        continueAfterFailure = false
    }

    private func report(_ name: String, since start: TimeInterval) {
        let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
        print(String(format: "RELEASE_PERF %@ %.1f", name, elapsed))
    }

    private func saveReceiptFrame(_ screenshot: XCUIScreenshot, sample: Int, frame: Int,
                                  since start: TimeInterval, observedAt: TimeInterval) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "release-receipt-\(sample)-\(frame)"
        attachment.lifetime = .keepAlways
        add(attachment)
        let elapsed = (observedAt - start) * 1000
        print(String(format: "RELEASE_RECEIPT_FRAME %d %d %.1f", sample, frame, elapsed))
    }

    func testPrepareSimulator() throws {
        try requireReleasePerf()
        let app = XCUIApplication(bundleIdentifier: "app.fubiao.ios")
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["允许", "Allow"])).firstMatch
        if allow.waitForExistence(timeout: 3) { allow.tap() }

        // 在空库的查找页处理首次键盘引导，避免写字面板被 XCTest 当成阻挡按键的 Alert。
        let search = app.buttons["topbar.search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        search.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let keyboardIntro = app.buttons.matching(NSPredicate(format: "label IN %@", ["Continue", "继续"])).firstMatch
        if keyboardIntro.waitForExistence(timeout: 2) {
            keyboardIntro.tap()
            XCTAssertTrue(keyboardIntro.waitForNonExistence(timeout: 5), "滑行输入引导应移开")
        }
        let key = keyboard.keys.matching(NSPredicate(format: "label ==[c] 'a'")).firstMatch
        XCTAssertTrue(key.isHittable, "实际键位应可点击")
        key.tap()
        XCTAssertEqual((app.searchFields.firstMatch.value as? String)?.lowercased(), "a")
        app.terminate()
    }

    func testTenThousandThroughReleaseUI() throws {
        try requireReleasePerf()
        let app = XCUIApplication(bundleIdentifier: "app.fubiao.ios")
        func element(_ id: String) -> XCUIElement {
            app.descendants(matching: .any)[id].firstMatch
        }
        func row(in parent: XCUIElement, containing text: String) -> XCUIElement {
            parent.buttons
                .matching(NSPredicate(format: "identifier == 'home.row' AND label CONTAINS %@", text)).firstMatch
        }
        func visible(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
            if element.isHittable { return true }
            let hittable = NSPredicate { object, _ in (object as? XCUIElement)?.isHittable == true }
            let expectation = XCTNSPredicateExpectation(predicate: hittable, object: element)
            return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
        }
        let composer = app.buttons["composer.open"].firstMatch
        let field = element("composer.text")
        let keyboard = app.keyboards.firstMatch
        let key = keyboard.keys.matching(NSPredicate(format: "label ==[c] 'a'")).firstMatch
        func assertInputReady() {
            let focused = NSPredicate(format: "hasKeyboardFocus == true AND hittable == true")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: field)], timeout: 5),
                           .completed, "正文应已取得键盘焦点")
            XCTAssertTrue(visible(key, timeout: 5), "实际键位应可点击")
        }

        for sample in 1...5 {
            let launch = ProcessInfo.processInfo.systemUptime
            app.launch()
            XCTAssertTrue(visible(composer, timeout: 15))
            composer.tap()
            assertInputReady()
            report("冷启动到写字可输入-ms", since: launch)
            app.buttons["composer.close"].firstMatch.tap()

            let ideaTab = app.buttons["home.tab.2"].firstMatch
            XCTAssertTrue(visible(ideaTab, timeout: 10))
            // 这个标签的新想法在首屏，测试可见性时不受首页上方的待办分组影响。
            ideaTab.tap()
            let text = "Perf" + String(UUID().uuidString.prefix(6))
            composer.tap()
            assertInputReady()
            field.typeText(text)
            XCTAssertEqual(field.value as? String, text, "测收下前应完整输入正文")
            let submit = app.buttons["composer.submit"].firstMatch
            XCTAssertTrue(submit.isHittable)
            let capture = ProcessInfo.processInfo.systemUptime
            submit.tap()
            // 撤销回执很快消失，先截屏，逐次看图确认「撤销」是否出现。
            let receipt = XCUIScreen.main.screenshot()
            let receiptObservedAt = ProcessInfo.processInfo.systemUptime
            // 第一个单元格是日期标题，只检查它后面的首条记录，避免让 AX 遍历全库。
            let firstIdea = app.tables["home.list.2"].firstMatch.cells.element(boundBy: 1)
            let captured = row(in: firstIdea, containing: text)
            let rowVisible = visible(captured, timeout: 5)
            if rowVisible { report("点收下到新行可见-ms", since: capture) }
            saveReceiptFrame(receipt, sample: sample, frame: 1, since: capture, observedAt: receiptObservedAt)
            XCTAssertTrue(rowVisible, "本次收下的正文应出现在想法列表首行")
            if ProcessInfo.processInfo.systemUptime - capture < 4 {
                let followUp = XCUIScreen.main.screenshot()
                saveReceiptFrame(followUp, sample: sample, frame: 2, since: capture,
                                 observedAt: ProcessInfo.processInfo.systemUptime)
            }

            let before = captured.frame
            // 用写字入口作为坐标锚点，避免取整个应用的 AX 快照。拖动起止点均在 16 Pro 的列表内。
            let anchor = composer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let scrollStart = anchor.withOffset(CGVector(dx: 0, dy: -180))
            let scrollEnd = anchor.withOffset(CGVector(dx: 0, dy: -530))
            let scroll = ProcessInfo.processInfo.systemUptime
            scrollStart.press(forDuration: 0.05, thenDragTo: scrollEnd, withVelocity: .fast, thenHoldForDuration: 0)
            XCTAssertTrue(!captured.isHittable || abs(captured.frame.midY - before.midY) > 8)
            report("滑动到新行移位-ms", since: scroll)

            app.buttons["topbar.search"].firstMatch.tap()
            let search = app.searchFields.firstMatch
            XCTAssertTrue(search.waitForExistence(timeout: 5))
            search.tap()
            let query = ProcessInfo.processInfo.systemUptime
            search.typeText(text)
            XCTAssertTrue(visible(row(in: app.scrollViews["search.scroll"].firstMatch, containing: text), timeout: 10))
            report("键入查询到结果可见-ms", since: query)
            app.terminate()
        }
    }
}
