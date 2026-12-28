import XCTest

/// 小组件的固定地址从外面打开应用：冷启动也落到对应界面，录音只到准备界面。
final class AppEntryUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func coldOpen(_ address: String) -> XCUIApplication {
        let app = XCUIApplication()
        // 刚装好、从没启动过时系统还没登记它的地址，先开一次再结束。
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        app.terminate()
        XCUIDevice.shared.system.open(URL(string: "app.fubiao.ios.acceptance://" + address)!)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        return app
    }

    func testRecordAddressStopsAtThePreparationScreen() {
        let app = coldOpen("widget/record")
        XCTAssertTrue(app.buttons["voice.start"].waitForExistence(timeout: 20))
        sleep(2)
        XCTAssertFalse(app.buttons["voice.cancel"].exists, "地址不能直接开麦")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertFalse(springboard.alerts.firstMatch.exists, "没点开始之前不该问麦克风权限")
    }

    func testWriteAddressOpensTheWritingPanel() {
        let app = coldOpen("widget/write")
        let text = app.descendants(matching: .any)["composer.text"].firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 20))
    }

    func testUnknownAddressOnlyOpensTheApp() {
        let app = coldOpen("widget/record?autostart=1")
        // 写字入口在空库和有内容的首页上都在。
        XCTAssertTrue(app.descendants(matching: .any)["composer.open"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["voice.start"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["composer.text"].firstMatch.exists)
    }
}
