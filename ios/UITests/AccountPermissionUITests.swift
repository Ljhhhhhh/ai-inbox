import XCTest

/// 账号场景要登记系统通知，这里替脚本点一次「允许」。只由 `ios/acceptance.py account` 运行，平时跳过。
final class AccountPermissionUITests: XCTestCase {
    func testAllowNotifications() throws {
        guard ProcessInfo.processInfo.environment["FUBIAO_PERMISSION"] != nil else { throw XCTSkip("由 ios/acceptance.py 运行") }
        let app = XCUIApplication()
        app.launchEnvironment["FUBIAO_SCENARIO"] = "permission"
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.alerts.buttons.matching(NSPredicate(format: "label IN {'Allow', '允许'}")).firstMatch
        if allow.waitForExistence(timeout: 15) { allow.tap() }
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 30))
    }
}
