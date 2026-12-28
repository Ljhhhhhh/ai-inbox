import XCTest

/// 真实界面走一遍满盘时的收下。只有 `python3 ios/acceptance.py nospace` 会跑，平时跳过。
final class DiskFullUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testAFullPhoneSaysSoAndReopensWithEverything() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let library = environment["FUBIAO_NOSPACE_LIB"], let flag = environment["FUBIAO_NOSPACE_UI"] else {
            throw XCTSkip("要注入空间不足才有意义")
        }
        unlink(flag)
        defer { unlink(flag) }
        let app = XCUIApplication()
        app.launchEnvironment["DYLD_INSERT_LIBRARIES"] = library
        app.launchEnvironment["FUBIAO_NOSPACE"] = flag
        app.launch()
        func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func rows(_ text: String) -> XCUIElementQuery {
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier == 'home.row' AND label CONTAINS %@", text))
        }

        let text = "满盘前写的 \(UUID().uuidString.prefix(6))"
        XCTAssertTrue(element("composer.open").waitForExistence(timeout: 10))
        element("composer.open").tap()
        let field = element("composer.text")
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText(text)
        element("composer.submit").tap()
        XCTAssertTrue(rows(text).firstMatch.waitForExistence(timeout: 5))
        app.terminate()

        XCTAssertTrue(FileManager.default.createFile(atPath: flag, contents: Data("0".utf8)))
        app.launch()
        let full = app.staticTexts["手机存储空间满了，浮标暂时打不开。记录都还在，腾出一点空间后点「重新打开」。"]
        XCTAssertTrue(full.waitForExistence(timeout: 10), "没说是空间满了")
        XCTAssertTrue(FileManager.default.fileExists(atPath: flag + ".hits"), "注入没起作用")

        XCTAssertEqual(unlink(flag), 0)
        app.buttons["重新打开"].tap()
        XCTAssertTrue(rows(text).firstMatch.waitForExistence(timeout: 10), "腾出空间后没能打开")
        XCTAssertEqual(rows(text).count, 1)
    }

    func testCaptureNeverSaysSavedWhileFull() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let library = environment["FUBIAO_NOSPACE_LIB"], let flag = environment["FUBIAO_NOSPACE_UI"] else {
            throw XCTSkip("要注入空间不足才有意义")
        }
        unlink(flag)
        defer { unlink(flag) }
        let app = XCUIApplication()
        app.launchEnvironment["DYLD_INSERT_LIBRARIES"] = library
        app.launchEnvironment["FUBIAO_NOSPACE"] = flag
        app.launch()
        func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func rows(_ text: String) -> XCUIElementQuery {
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier == 'home.row' AND label CONTAINS %@", text))
        }

        let text = "满盘时写的 \(UUID().uuidString.prefix(6))"
        XCTAssertTrue(element("composer.open").waitForExistence(timeout: 10))
        element("composer.open").tap()
        let field = element("composer.text")
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText(text)

        XCTAssertTrue(FileManager.default.createFile(atPath: flag, contents: Data("0".utf8)))
        element("composer.submit").tap()
        let failure = app.staticTexts["没存上，写的字还在。可以再试一次。"]
        XCTAssertTrue(failure.waitForExistence(timeout: 8), "没说没存上")
        XCTAssertFalse(element("toast.undo").exists, "没存上却给了回执")
        XCTAssertEqual(field.value as? String, text, "输入没保住")
        XCTAssertTrue(FileManager.default.fileExists(atPath: flag + ".hits"), "注入没起作用")

        XCTAssertEqual(unlink(flag), 0)
        element("composer.submit").tap()
        XCTAssertTrue(element("toast.undo").waitForExistence(timeout: 5), "腾出空间后没能收下")
        XCTAssertTrue(rows(text).firstMatch.waitForExistence(timeout: 3))

        app.terminate()
        app.launch()
        XCTAssertTrue(rows(text).firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(rows(text).count, 1, "重开后应当只有一条")
    }
}
