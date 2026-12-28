import XCTest

/// 配对、先不发送、再允许的完整回路。只由 `ios/acceptance.py` 带着临时服务地址和一次性码运行，平时跳过。
final class IsolatedLoopUITests: XCTestCase {
    func testDeclineThenAllowThenReadOtherDevice() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["FUBIAO_LOOP_URL"], let pairCode = environment["FUBIAO_LOOP_CODE"],
              let mine = environment["FUBIAO_LOOP_TEXT"], let theirs = environment["FUBIAO_LOOP_REMOTE"]
        else { throw XCTSkip("由 ios/acceptance.py 运行") }
        XCTAssertTrue(url.hasPrefix("http://127.0.0.1:"), "只连接本机临时服务")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        func element(_ id: String, timeout: TimeInterval = 8) -> XCUIElement {
            let found = app.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(found.waitForExistence(timeout: timeout), "找不到 " + id)
            return found
        }
        func row(_ text: String) -> XCUIElement {
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier == 'home.row' AND label CONTAINS %@", text)).firstMatch
        }

        // 没连服务器时先收下一条，稍后核对它在允许以前没有离开本机。
        element("composer.open", timeout: 20).tap()
        element("composer.text").typeText(mine)
        element("composer.submit").tap()
        XCTAssertTrue(row(mine).waitForExistence(timeout: 5))

        element("topbar.settings").tap()
        element("settings.connect").tap()
        element("connect.manual").tap()
        let address = element("connect.address")
        address.tap()
        address.typeText(url)
        let code = element("connect.code")
        code.tap()
        code.typeText(pairCode)
        element("connect.next").tap()
        let ring = app.buttons["要响"]
        XCTAssertTrue(ring.waitForExistence(timeout: 8))
        // 系统的「保存密码」会盖住确认页，按钮在却点不到。
        let reachable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: ring)
        XCTAssertEqual(XCTWaiter.wait(for: [reachable], timeout: 5), .completed, "确认页被系统弹窗挡住")
        ring.tap()
        element("connect.confirm").tap()
        element("connect.decline").tap()
        let status = element("settings.sync.status")
        XCTAssertTrue(status.label.contains("不发送"), status.label)
        // 留出一段时间，让脚本在服务端核对这期间确实没有新条目。
        Thread.sleep(forTimeInterval: 6)

        element("settings.allow").tap()
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "都传完了"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 15), .completed, status.label)

        app.terminate()
        app.launch()
        XCTAssertTrue(row(theirs).waitForExistence(timeout: 10))
        XCTAssertTrue(row(mine).exists)
    }
}

// MARK: - 别处删掉记录

/// 手机停发期间改过、打了半句，另一台设备用接口删掉它。三轮：保留本机版本、按删除处理、有附件带不过去。
extension IsolatedLoopUITests {
    func testDeletedElsewhereWhileStoppedKeepThenDelete() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["FUBIAO_LOOP_URL"], let pairCode = environment["FUBIAO_LOOP_CODE"],
              let token = environment["FUBIAO_LOOP_TOKEN"], let shots = environment["FUBIAO_SHOTS"],
              let pair = environment["FUBIAO_LOOP_PAIR"]
        else { throw XCTSkip("由 ios/acceptance.py 运行") }
        XCTAssertTrue(url.hasPrefix("http://127.0.0.1:"), "只连接本机临时服务")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-fubiao.appearance", "day"]
        app.launch()
        let server = OtherDevice(url: url, token: token)

        func element(_ id: String, timeout: TimeInterval = 8) -> XCUIElement {
            let found = app.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(found.waitForExistence(timeout: timeout), "找不到 " + id)
            return found
        }
        func containing(_ words: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        }
        func row(_ words: String) -> XCUIElement {
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier == 'home.row' AND label CONTAINS %@", words)).firstMatch
        }
        func back() { app.navigationBars.buttons.element(boundBy: 0).tap() }
        func shot(_ name: String) throws {
            Thread.sleep(forTimeInterval: 0.6)
            try app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: shots + "/" + name + ".png"))
        }
        /// 输入框里点到末尾再打字。
        func append(_ field: XCUIElement, _ words: String) {
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.75)).tap()
            field.typeText(words)
        }
        func scroll(to target: XCUIElement) {
            for _ in 0..<8 where !(target.exists && target.isHittable) { app.swipeUp() }
            XCTAssertTrue(target.isHittable, "滚不到 " + target.debugDescription)
        }

        element("topbar.settings", timeout: 20).tap()
        element("settings.connect").tap()
        element("connect.manual").tap()
        let address = element("connect.address")
        address.tap()
        address.typeText(url)
        let code = element("connect.code")
        code.tap()
        code.typeText(pairCode)
        element("connect.next").tap()
        let ring = app.buttons["要响"]
        XCTAssertTrue(ring.waitForExistence(timeout: 8))
        let reachable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: ring)
        XCTAssertEqual(XCTWaiter.wait(for: [reachable], timeout: 5), .completed, "确认页被系统弹窗挡住")
        ring.tap()
        element("connect.confirm").tap()
        element("connect.allow").tap()
        XCTAssertTrue(element("settings.stop").exists)
        back()

        /// 收下带一张照片的记录，等它和照片都传到服务端。
        func capture(_ text: String) throws -> (id: String, sha: String) {
            element("composer.open").tap()
            element("composer.text").typeText(text)
            element("composer.attach").tap()
            element("composer.photos").tap()
            let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
            XCTAssertTrue(photo.waitForExistence(timeout: 15), "照片选择器没出来")
            // 选择器在另一个进程里。iOS 26.0 算不出它里面元素的可点位置，这时按框的中心点。
            if photo.isHittable {
                photo.tap()
            } else {
                let frame = photo.frame
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
            }
            // 选中了「添加」才可用；下面再核对附件真的进了写字面板。
            let add = app.buttons.matching(NSPredicate(format: "label IN {'添加', 'Add', '完成', 'Done'}")).firstMatch
            XCTAssertTrue(add.waitForExistence(timeout: 5))
            let chosen = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: add)
            XCTAssertEqual(XCTWaiter.wait(for: [chosen], timeout: 5), .completed, "照片没有选中")
            add.tap()
            XCTAssertTrue(element("composer.remove", timeout: 15).exists)
            element("composer.submit").tap()
            let sent = try server.wait("记录和照片传完") { items in
                items.first { $0["body_text"] as? String == text && ($0["attachments"] as? [[String: Any]])?.first?["state"] as? String == "ready" }
            }
            return (try XCTUnwrap(sent["id"] as? String),
                    try XCTUnwrap((sent["attachments"] as? [[String: Any]])?.first?["sha256"] as? String))
        }

        /// 停发、改正文和标题、打半句话、别处删掉、恢复发送、走到冲突页。
        func deletedElsewhere(_ id: String, _ text: String, title added: String,
                              inDetail: () throws -> Void = {}) throws -> (body: String, title: String) {
            element("topbar.settings").tap()
            let status = element("settings.sync.status")
            let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "都传完了"), object: status)
            XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 20), .completed, status.label)
            element("settings.stop").tap()
            let stop = app.buttons["停止发送"]
            XCTAssertTrue(stop.waitForExistence(timeout: 5))
            stop.tap()
            XCTAssertTrue(element("settings.allow").exists)
            back()

            if !row(text).exists { app.swipeUp() }
            row(text).tap()
            try inDetail()
            element("detail.more").tap()
            element("more.edit").tap()
            let bodyField = element("edit.body")
            append(bodyField, "（停发后改的）")
            let body = try XCTUnwrap(bodyField.value as? String)
            XCTAssertNotEqual(body, text)
            element("edit.more").tap()
            let titleField = element("edit.title")
            append(titleField, added)
            let title = try XCTUnwrap(titleField.value as? String)
            XCTAssertTrue(title.contains(added), title)
            element("edit.save").tap()
            let reply = element("detail.reply.text", timeout: 8)
            reply.tap()
            reply.typeText("half sentence " + added)
            Thread.sleep(forTimeInterval: 1.5)
            back()

            try server.delete(id)
            element("topbar.settings").tap()
            element("settings.allow").tap()
            openConflict()
            return (body, title)
        }

        /// 从设置页进冲突页。
        func openConflict() {
            let pending = element("settings.pending", timeout: 20)
            let choose = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "要选"), object: pending)
            XCTAssertEqual(XCTWaiter.wait(for: [choose], timeout: 30), .completed, pending.label)
            pending.tap()
            let conflict = containing("这页在别处删掉了")
            XCTAssertTrue(conflict.waitForExistence(timeout: 8))
            conflict.tap()
            XCTAssertTrue(element("conflict.keep").exists)
            XCTAssertTrue(containing("附件在这台手机上").exists, "冲突页要列出带得走的附件")
        }

        /// 冲突页办完以后回到首页。
        func home() {
            for _ in 0..<4 where !app.descendants(matching: .any)["composer.open"].firstMatch.exists { back() }
            XCTAssertTrue(element("composer.open").exists)
        }

        /// 保留本机版本，核对服务端只多出一条带同一张照片的新记录，半句话没发。
        func keep(_ old: String, _ sha: String, _ changed: (body: String, title: String)) throws {
            let before = try server.items().count
            element("conflict.keep").tap()
            let copy = try server.wait("保留的记录传上去") { items in
                items.first { $0["title"] as? String == changed.title
                    && ($0["attachments"] as? [[String: Any]])?.first?["state"] as? String == "ready" }
            }
            XCTAssertNotEqual(copy["id"] as? String, old)
            XCTAssertEqual(copy["body_text"] as? String, changed.body)
            XCTAssertEqual((copy["attachments"] as? [[String: Any]])?.compactMap { $0["sha256"] as? String }, [sha])
            Thread.sleep(forTimeInterval: 6)  // 给它机会做不该做的事
            XCTAssertEqual(try server.items().count, before + 1, "服务端只多出一条")
            XCTAssertEqual(try server.messages(try XCTUnwrap(copy["id"] as? String)), 0, "半句话不能自己发出去")
        }

        // 一、保留本机版本。
        let first = try capture("keep me")
        let kept = try deletedElsewhere(first.id, "keep me", title: " KeptTitle")
        XCTAssertFalse(app.descendants(matching: .any)["conflict.missing"].exists)
        try shot("conflict-keep")
        try keep(first.id, first.sha, kept)

        home()
        XCTAssertTrue(row("KeptTitle").waitForExistence(timeout: 8))
        row("KeptTitle").tap()
        XCTAssertEqual(element("detail.title").label, kept.title)
        XCTAssertEqual(element("detail.text").value as? String, kept.body)
        XCTAssertTrue(element("detail.image").exists, "照片还在")
        try shot("kept-detail")
        XCTAssertEqual(element("detail.reply.text").value as? String, "half sentence  KeptTitle")
        back()

        // 二、按删除处理。
        let originals = try AcceptanceDatabase.number("SELECT count(*) FROM media_assets")
        let second = try capture("drop me")
        _ = try deletedElsewhere(second.id, "drop me", title: " DroppedTitle")
        let count = try server.items().count
        element("conflict.delete").tap()
        home()
        Thread.sleep(forTimeInterval: 6)
        XCTAssertFalse(row("drop me").exists)
        XCTAssertFalse(row("DroppedTitle").exists)
        XCTAssertEqual(try server.items().count, count, "服务端没有新记录")
        XCTAssertEqual(try AcceptanceDatabase.number("SELECT count(*) FROM items WHERE CAST(payload AS TEXT) LIKE '%drop me%'"), 0)
        XCTAssertEqual(try AcceptanceDatabase.number("SELECT count(*) FROM outbox"), 0)
        XCTAssertEqual(try AcceptanceDatabase.number("SELECT count(*) FROM media_assets"), originals, "原件随删除清掉")
        XCTAssertEqual(try AcceptanceDatabase.originalsOnDisk(), Int(originals))
        try shot("after-delete-home")

        // 三、另一台设备传的两个附件：手机只点开过图片，文本还在服务器上，带不过去。
        let third = try server.wait("另一台设备的两个附件") { items in items.first { $0["body_text"] as? String == pair } }
        let thirdID = try XCTUnwrap(third["id"] as? String)
        let attachments = try XCTUnwrap(third["attachments"] as? [[String: Any]])
        let imageSHA = try XCTUnwrap(attachments.first { $0["kind"] as? String == "image" }?["sha256"] as? String)
        scroll(to: row(pair))
        row(pair).tap()
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'detail.file' AND label CONTAINS %@", "图一"))
            .firstMatch.tap()
        // 下载完记录会重读，图片换成缩略图。系统预览是全屏的，重启应用比找它的关闭按钮稳。
        XCTAssertTrue(element("detail.image", timeout: 20).exists, "图片没下载下来")
        app.terminate()
        app.launch()
        XCTAssertTrue(element("composer.open", timeout: 20).exists)

        // 停发以后，还在服务器上的文件要说清为什么下不来。
        let mixed = try deletedElsewhere(thirdID, pair, title: " MixedTitle") {
            let file = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier == 'detail.file' AND label CONTAINS %@", "说明.txt")).firstMatch
            scroll(to: file)
            XCTAssertTrue(file.label.contains("原件在服务器上，已停止发送"), file.label)
            try shot("attachment-stopped")
        }
        let missing = element("conflict.missing")
        XCTAssertTrue(missing.label.contains("说明.txt"), missing.label)
        XCTAssertTrue(containing("附件在这台手机上").label.contains("图一"))
        /// 小步往上拖到两行附件说明都整行露出来再截。整页大步滑会在大字号下截掉半行。
        func shootFiles(_ name: String) throws {
            let lost = app.descendants(matching: .any)["conflict.missing"].firstMatch
            func drag(_ from: CGFloat, _ to: CGFloat) {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)),
                           withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            for _ in 0..<12 where !(lost.exists && lost.frame.maxY < app.frame.maxY - 40) { drag(0.7, 0.55) }
            XCTAssertLessThan(lost.frame.maxY, app.frame.maxY - 30, "「带不过去」那行没露全")
            XCTAssertGreaterThan(containing("附件在这台手机上").frame.minY, 100, "带得走的那行滚过头了")
            try shot(name)
        }
        try shootFiles("conflict-files-day")
        for (name, arguments) in [("night", ["-fubiao.appearance", "night"]),
                                  ("xxxl", ["-fubiao.appearance", "day", "-UIPreferredContentSizeCategoryName",
                                            "UICTContentSizeCategoryAccessibilityXXXL"])] {
            app.terminate()
            app.launchArguments = arguments
            app.launch()
            element("topbar.settings", timeout: 20).tap()
            scroll(to: app.descendants(matching: .any)["settings.pending"].firstMatch)
            openConflict()
            try shootFiles("conflict-files-" + name)
        }
        app.terminate()
        app.launchArguments = ["-fubiao.appearance", "day"]
        app.launch()
        element("topbar.settings", timeout: 20).tap()
        openConflict()
        try keep(thirdID, imageSHA, mixed)
    }
}

/// 脚本登记的另一台设备：直接走接口看服务端、删记录。
private struct OtherDevice {
    let url: String
    let token: String

    private func call(_ method: String, _ path: String) throws -> [String: Any] {
        var request = URLRequest(url: try XCTUnwrap(URL(string: url + "/v1/" + path)))
        request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue(UUID().uuidString, forHTTPHeaderField: "Idempotency-Key")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        let finished = DispatchSemaphore(value: 0)
        final class Reply: @unchecked Sendable { var data: Data?; var status = 0 }
        let reply = Reply()
        URLSession(configuration: configuration).dataTask(with: request) { data, response, _ in
            reply.data = data
            reply.status = (response as? HTTPURLResponse)?.statusCode ?? 0
            finished.signal()
        }.resume()
        XCTAssertEqual(finished.wait(timeout: .now() + 10), .success, path)
        XCTAssertEqual(reply.status, 200, method + " " + path)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(reply.data)) as? [String: Any])
    }

    func items() throws -> [[String: Any]] { try XCTUnwrap(try call("GET", "items?archived=all&limit=200")["items"] as? [[String: Any]]) }
    func delete(_ id: String) throws { _ = try call("DELETE", "items/" + id) }
    func messages(_ id: String) throws -> Int { try XCTUnwrap(try call("GET", "items/" + id + "/messages")["messages"] as? [Any]).count }

    func wait(_ what: String, _ find: ([[String: Any]]) -> [String: Any]?) throws -> [String: Any] {
        let until = Date().addingTimeInterval(40)
        while Date() < until {
            if let found = find(try items()) { return found }
            Thread.sleep(forTimeInterval: 0.5)
        }
        let seen = try items().map { "\($0["title"] ?? "") \($0["body_text"] ?? "") \(($0["attachments"] as? [Any])?.count ?? 0)" }
        XCTFail("等不到：\(what)，服务端现在是 \(seen)")
        throw XCTSkip(what)
    }
}
