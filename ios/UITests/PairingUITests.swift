import XCTest

final class PairingUITests: XCTestCase {
    func testManualPairingRejectsInsecureAddressAndKeepsInput() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        func control(_ name: String) -> XCUIElement {
            let element = app.descendants(matching: .any)[name].firstMatch
            XCTAssertTrue(element.waitForExistence(timeout: 6), "找不到 " + name)
            return element
        }
        control("topbar.settings").tap()
        control("settings.connect").tap()
        control("connect.manual").tap()
        let address = control("connect.address")
        address.tap()
        let invalid = "http://example.invalid"
        address.typeText(invalid)
        let code = control("connect.code")
        code.tap()
        code.typeText("TEST-0000")
        control("connect.next").tap()
        XCTAssertTrue(app.staticTexts["请输入 HTTPS 服务器地址。"].waitForExistence(timeout: 4))
        XCTAssertEqual(address.value as? String, invalid)
        XCTAssertFalse(app.buttons["connect.confirm"].exists)
    }
}
