import XCTest

/// 商店截图。资料由验收包的 `StoreFixture` 事先写好，这里只走页面、留图。
final class StoreScreenshotUITests: XCTestCase {
    private let app = XCUIApplication()
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipIf(env["FUBIAO_STORE_SHOTS"] == nil, "用 python3 ios/acceptance.py store 跑")
    }

    private func launch(_ appearance: String = "day", voice: Bool = false) {
        app.launchArguments = ["-fubiao.appearance", appearance]
        app.launchEnvironment["TZ"] = env["FUBIAO_STORE_TZ"]
        app.launchEnvironment["FUBIAO_ACCESS_VOICE"] = voice ? "store" : "0"
        app.launch()
        expect(element("composer.open"))
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func expect(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "没找到 \(element)", file: file, line: line)
    }

    private func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let target = element(id)
        expect(target, file: file, line: line)
        target.tap()
    }

    private func row(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == 'home.row' AND label CONTAINS %@", title)).firstMatch
    }

    private func dismissKeyboardTip() {
        let next = app.buttons.matching(NSPredicate(format: "label IN {'Continue', '继续'}")).firstMatch
        if next.waitForExistence(timeout: 2) && next.isHittable { next.tap() }
    }

    private func shot(_ name: String, settle: TimeInterval = 2) throws {
        Thread.sleep(forTimeInterval: settle)
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let folder = URL(fileURLWithPath: try XCTUnwrap(env["FUBIAO_STORE_SHOTS"]))
        try screenshot.pngRepresentation.write(to: folder.appendingPathComponent(name + ".png"))
    }

    func testStoreScreenshots() throws {
        launch()
        expect(row("阳台香草怎么过夏"))
        try shot("01-home", settle: 4)

        app.terminate()
        launch(voice: true)
        tap("composer.voice")
        expect(element("voice.cancel"))
        try shot("03-voice")

        app.terminate()
        launch()
        row("阳台香草怎么过夏").tap()
        expect(element("article.summary"))
        try shot("04-article")

        app.terminate()
        launch()
        tap("topbar.search")
        expect(app.searchFields.firstMatch)
        expect(app.keyboards.firstMatch)
        dismissKeyboardTip()
        app.searchFields.firstMatch.typeText("香草\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "查找结果不该被键盘挡住")
        try shot("05-search")

        app.terminate()
        launch()
        tap("topbar.search")
        tap("search.question")
        expect(element("answer.text"))
        tap("answer.source.1")  // 展开出处，看得见依据是哪一句
        expect(element("answer.quote"))
        try shot("06-answer")

        app.terminate()
        launch()
        let task = row("续借图书馆的两本书")
        expect(task)
        task.tap()
        tap("detail.reschedule")
        tap("reschedule.other")
        expect(element("time.confirm"))
        try shot("07-reminder", settle: 3)

        app.terminate()
        launch("night")
        expect(row("阳台香草怎么过夏"))
        try shot("08-home-night", settle: 4)

        // 写字这张放在最后拍：打过的字会留成草稿，跑到前面会出现在别的图里。
        app.terminate()
        launch()
        tap("composer.open")
        let field = element("composer.text")
        expect(field)
        dismissKeyboardTip()
        field.typeText("明天下午三点提醒我取改好的外套")
        expect(element("composer.time"))
        try shot("02-write")
    }
}
