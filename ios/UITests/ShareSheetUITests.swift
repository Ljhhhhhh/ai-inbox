import XCTest

/// 在模拟器里真走一遍系统分享面板。`python3 ios/acceptance.py share` 会备好下面这些，缺了就跳过。
///
/// 环境变量（经 `TEST_RUNNER_` 传入）：
/// - `FUBIAO_SHARE_PAGE`：本机回环上的合成网页地址
/// - `FUBIAO_GROUP_DIR`：验收应用 App Group 在宿主上的目录，用来模拟「已配对」
/// - `FUBIAO_SHOTS`：截图目录；`FUBIAO_SHOT_SUFFIX` 区分日夜
/// - `FUBIAO_PHOTOS`：设为 1 表示「照片」里最后两张是事先放进去的合成图
///
/// 主库在模拟器里的数据容器中现找（重装后路径会换），用来核对只有一条。
final class ShareSheetUITests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")

    private func openShareSheet(run: String) throws {
        openSafariShare(try XCTUnwrap(env["FUBIAO_SHARE_PAGE"]) + "?run=" + run)
    }

    override func setUp() {
        continueAfterFailure = false
    }

    private func shot(_ name: String) throws {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let directory = env["FUBIAO_SHOTS"] else { return }
        try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: directory)
            .appendingPathComponent(name + (env["FUBIAO_SHOT_SUFFIX"] ?? "") + ".png"))
    }

    private func setPaired(_ paired: Bool) throws {
        guard let group = env["FUBIAO_GROUP_DIR"] else { return }
        let root = URL(fileURLWithPath: group).appendingPathComponent("ShareInbox-v1")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("{\"paired\":\(paired)}".utf8).write(to: root.appendingPathComponent("state.json"))
    }

    /// 缺环境时在动应用之前就跳过。
    private func require(_ keys: String...) throws {
        let missing = keys.filter { env[$0] == nil }
        if !missing.isEmpty { throw XCTSkip("需要 " + missing.joined(separator: "、") + "，用 ios/acceptance.py share 跑") }
    }

    /// 主库里带这次编号的记录数。首页按域名显示链接，只有库里能准确认出是哪一条。
    private func recordCount(_ run: String) throws -> Int {
        try count("SELECT count(*) FROM items WHERE instr(CAST(payload AS TEXT), '\(run)') > 0")
    }

    private func count(_ sql: String) throws -> Int { Int(try AcceptanceDatabase.number(sql)) }

    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        // 写字入口在空库和有内容的首页上都在。
        XCTAssertTrue(app.descendants(matching: .any)["composer.open"].firstMatch.waitForExistence(timeout: 30))
        sleep(2)
        return app
    }

    func testSafariShareIsImportedExactlyOnce() throws {
        try require("FUBIAO_SHARE_PAGE")
        let run = "r" + UUID().uuidString.prefix(8).lowercased()
        var app = launchApp()
        app.terminate()
        try setPaired(false)

        try openShareSheet(run: run)
        XCTAssertFalse(safari.switches["主动思考"].exists, "未配对不显示思考选项")
        try shot("share-panel")
        let note = safari.textFields["share.note"]
        note.tap()
        note.typeText("验收备注 " + run)
        try shot("share-panel-keyboard")
        XCTAssertTrue(safari.buttons["share.save"].isHittable, "键盘弹出时收下一直看得见")
        XCTAssertTrue(safari.buttons["share.cancel"].isHittable, "键盘弹出时取消也够得着")
        safari.buttons["share.save"].tap()
        XCTAssertTrue(safari.buttons["share.done"].waitForExistence(timeout: 20))
        XCTAssertTrue(safari.staticTexts["已存本机"].exists)
        sleep(3)
        try shot("share-receipt")
        safari.buttons["share.done"].tap()
        XCTAssertEqual(try recordCount(run), 0, "扩展不写主库")

        app = launchApp()
        try shot("app-after-import")
        XCTAssertEqual(try recordCount(run), 1)
        app.terminate()
        app = launchApp()
        XCTAssertEqual(try recordCount(run), 1, "重复打开仍只有一条")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '分享没进来'")).firstMatch.exists)
    }

    func testPhotosShareKeepsBothImages() throws {
        guard env["FUBIAO_PHOTOS"] == "1" else { throw XCTSkip("需要事先放进合成照片") }
        let run = "p" + UUID().uuidString.prefix(8).lowercased()
        launchApp().terminate()

        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        photos.launch()
        let welcome = photos.buttons["继续"]
        if welcome.waitForExistence(timeout: 8) { welcome.tap() }
        let select = photos.buttons["选择"]
        XCTAssertTrue(select.waitForExistence(timeout: 20))
        select.tap()
        let grid = photos.images.matching(identifier: "PXGGridLayout-Info")
        XCTAssertGreaterThanOrEqual(grid.count, 2)
        // iOS 26 的照片格子看得见却报「不可点」，所以按位置点。
        for index in [grid.count - 1, grid.count - 2] {
            grid.element(boundBy: index).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        let share = photos.buttons["共享"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 10))
        share.tap()
        tapShareTarget(in: photos)
        let save = photos.buttons["share.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 20))
        sleep(3)
        XCTAssertEqual(save.label, "收下", "两张都备好")
        try shot("share-photos")
        let note = photos.textFields["share.note"]
        note.tap()
        note.typeText("验收照片 " + run)
        save.tap()
        XCTAssertTrue(photos.buttons["share.done"].waitForExistence(timeout: 20))
        photos.buttons["share.done"].tap()

        var app = launchApp()
        try shot("app-after-photos")
        XCTAssertEqual(try recordCount(run), 1)
        app.terminate()
        app = launchApp()
        XCTAssertEqual(try recordCount(run), 1, "重复打开仍只有一条")
        XCTAssertEqual(try count("SELECT count(*) FROM media_assets WHERE owner IN "
                                 + "(SELECT 'item:' || id FROM items WHERE instr(CAST(payload AS TEXT), '\(run)') > 0)"), 2)
    }

    func testPairedPanelOffersThinkingAndCancelWritesNothing() throws {
        try require("FUBIAO_SHARE_PAGE", "FUBIAO_GROUP_DIR")
        let run = "c" + UUID().uuidString.prefix(8).lowercased()
        launchApp().terminate()
        try setPaired(true)
        defer { try? setPaired(false) }
        // 被强杀的旧运行可能留下暂存（一天后才清），只看这次有没有新增。
        func left(_ name: String) -> Set<String> {
            guard let group = env["FUBIAO_GROUP_DIR"] else { return [] }
            return Set((try? FileManager.default.contentsOfDirectory(atPath: group + "/ShareInbox-v1/" + name)) ?? [])
        }
        let before = (left("committed"), left("staging"))

        try openShareSheet(run: run)
        XCTAssertTrue(safari.switches["主动思考"].waitForExistence(timeout: 5))
        try shot("share-panel-paired")
        safari.buttons["share.cancel"].tap()
        XCTAssertTrue(safari.buttons["share.cancel"].waitForNonExistence(timeout: 10))

        _ = launchApp()
        XCTAssertEqual(try recordCount(run), 0, "取消不入库")
        XCTAssertEqual(left("committed").subtracting(before.0), [], "committed 里不应留东西")
        XCTAssertEqual(left("staging").subtracting(before.1), [], "staging 里不应留东西")
    }
}

/// 在 Safari 打开网页，走系统分享面板选「浮标」，停在浮标的分享面板上。账号用例也用它。
@discardableResult
func openSafariShare(_ address: String) -> XCUIApplication {
    let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
    XCUIDevice.shared.system.open(URL(string: address)!)
    XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 20))
    // iOS 26 的「更多」没有 MoreMenuButton 这个编号，只有文字。
    let menu = safari.buttons.matching(NSPredicate(format: "identifier == 'MoreMenuButton' OR label == '更多'")).firstMatch
    XCTAssertTrue(menu.waitForExistence(timeout: 20))
    sleep(2)
    menu.tap()
    let share = safari.buttons.matching(NSPredicate(format: "identifier == 'ShareButton' OR label == '共享'")).firstMatch
    XCTAssertTrue(share.waitForExistence(timeout: 10))
    share.tap()
    tapShareTarget(in: safari)
    XCTAssertTrue(safari.buttons["share.save"].waitForExistence(timeout: 20))
    sleep(2)
    return safari
}

/// 大字号下应用那一行每格很宽，「浮标」要横滑才露出来。
private func tapShareTarget(in app: XCUIApplication) {
    let target = app.cells["浮标"].firstMatch
    let row = app.cells.matching(identifier: "shareCell").firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 20))
    let y = row.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).screenPoint.y / app.frame.height
    for _ in 0..<8 where !target.isHittable {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: y))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: y)))
    }
    XCTAssertTrue(target.waitForExistence(timeout: 5), "分享面板里应有浮标")
    target.tap()
}
