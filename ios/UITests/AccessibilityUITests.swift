import XCTest

func captureAccessScreenshot(_ name: String, test: XCTestCase) throws {
    let screenshot = XCUIScreen.main.screenshot()
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    test.add(attachment)
    if let directory = ProcessInfo.processInfo.environment["FUBIAO_SHOTS"] {
        try screenshot.pngRepresentation.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
    }
}

/// 用系统审计检查当下可见的一页，并留图检查键盘、截断及布局。清单 `acceptedFindings` 以外的问题都计为失败。
/// 每条问题记一行 `AUDIT`：页面、类型、元素类型、标识、标签、frame、说明、定案。
func auditPage(_ name: String, app: XCUIApplication, test: XCTestCase) throws {
    try captureAccessScreenshot(name, test: test)
    let previous = test.continueAfterFailure
    test.continueAfterFailure = true
    defer { test.continueAfterFailure = previous }
    XCTContext.runActivity(named: "无障碍审计 " + name) { _ in
        func audit(_ types: XCUIAccessibilityAuditType) throws {
            try app.performAccessibilityAudit(for: types) { issue in
                let found = AuditFinding(page: name, issue: issue)
                let accepted = acceptedFindings.first { $0.matches(found) }
                print(found.line + "\t" + (accepted.map { "接受：" + $0.reason } ?? "失败"))
                return accepted != nil
            }
        }
        do {
            try audit(.all)
        } catch let error as NSError where error.code == -56 {
            // 「Audit failed to complete in time」是审计没跑完，不是结论。按类型分开各跑一次，检查项一项不少。
            print("\(name)：系统审计超时，按类型分开重跑")
            for type: XCUIAccessibilityAuditType in [.contrast, .elementDetection, .hitRegion,
                                                     .sufficientElementDescription, .dynamicType, .textClipped, .trait] {
                do { try audit(type) } catch { XCTFail("\(name) 审计类型 \(type.rawValue)：\(error)") }
            }
        } catch {
            XCTFail("\(name)：\(error)")
        }
    }
}

private struct AuditFinding {
    let page: String
    let type: String
    var kind = "-"
    var identifier = ""
    var label = ""
    var frame = CGRect.null
    let detail: String

    init(page: String, issue: XCUIAccessibilityAuditIssue) {
        self.page = page
        let types: [(XCUIAccessibilityAuditType, String)] = [
            (.contrast, "contrast"), (.dynamicType, "dynamicType"), (.textClipped, "textClipped"),
            (.hitRegion, "hitRegion"), (.elementDetection, "elementDetection"),
            (.sufficientElementDescription, "description"), (.trait, "trait")
        ]
        type = types.first { $0.0 == issue.auditType }?.1 ?? "type\(issue.auditType.rawValue)"
        detail = issue.detailedDescription
        // 取快照而不是直接读属性：元素找不到时只少记几项，不另外造一条失败。
        if let element = issue.element, let snapshot = try? element.snapshot() {
            kind = "\(snapshot.elementType.rawValue)"
            identifier = snapshot.identifier
            label = snapshot.label.isEmpty ? (snapshot.value as? String ?? "") : snapshot.label
            frame = snapshot.frame
        }
    }

    var line: String {
        let rect = frame.isNull ? "-" : "\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width))x\(Int(frame.height))"
        return ["AUDIT", page, type, kind, identifier, label, rect, detail]
            .map { $0.replacingOccurrences(of: "\n", with: "⏎").replacingOccurrences(of: "\t", with: " ") }
            .joined(separator: "\t")
    }
}

/// 逐条定案、可以接受的审计提示。
private struct Accepted {
    let type: String
    /// 整串匹配元素标识（没有标识时匹配标签）的正则。空串只匹配系统没有给出元素的提示。
    let element: String
    let pages: [String]
    var detail = ""
    let reason: String

    init(_ type: String, _ element: String, on pages: [String], detail: String = "", _ reason: String) {
        (self.type, self.element, self.pages, self.detail, self.reason) = (type, element, pages, detail, reason)
    }

    func matches(_ found: AuditFinding) -> Bool {
        guard type == found.type, pages.contains(found.page), detail.isEmpty || found.detail.contains(detail) else {
            return false
        }
        let key = found.identifier.isEmpty ? found.label : found.identifier
        if element.isEmpty { return key.isEmpty && found.frame.isNull }
        return key.range(of: element, options: .regularExpression) == key.startIndex..<key.endIndex
    }
}

private let homePages = ["account-01-home", "home-empty", "home-all", "home-article", "home-idea", "home-task",
                         "home-note", "composer-keyboard", "composer-attachments", "voice-recording"]
private let categoryPages = ["home-all", "home-article", "home-idea", "home-task", "home-note"]
private let composerPages = ["composer-keyboard", "composer-attachments"]

// 字号依据：代码给这些区域设了上限（最低 accessibility1，约为默认的 1.6 倍；顶栏 xxxLarge 约 1.35 倍），
// 文字仍明显大于默认字号，截图里能读全。
// 对比度依据：比值按 Theme.swift 的颜色计算。最大字号下审计会量屏幕外、键盘或底栏下面的元素，
// 元素截图是黑块或遮挡物。
private let acceptedFindings: [Accepted] = [
    Accepted("dynamicType", "浮标", on: homePages, "首页顶栏 HomeTopBar 上限 xxxLarge"),
    Accepted("dynamicType", "\\d+ 月 \\d+ 日 +周.", on: homePages, "海面文字 SeaHeadlineView 上限 accessibility1"),
    Accepted("dynamicType", "今天没有\n要提醒的事", on: homePages, "海面文字 SeaHeadlineView 上限 accessibility1"),
    Accepted("dynamicType", "你好，\n欢迎用浮标", on: homePages, "海面文字 SeaHeadlineView 上限 accessibility1"),
    Accepted("dynamicType", "记一句，或贴链接", on: homePages, "底部输入条 ComposerBar 上限 accessibility2"),
    Accepted("dynamicType", "home\\.tab\\.\\d", on: categoryPages, "分类条 HomeTypeTabs 上限 accessibility2，可横滑看全"),
    Accepted("dynamicType", "想法|阅读|待办|笔记", on: composerPages, "写字面板上限 accessibility2，分类可横滑看全"),
    Accepted("dynamicType", "composer\\.submit", on: composerPages, "写字面板上限 accessibility2"),
    Accepted("dynamicType", "照片|文件", on: ["composer-attachments"], "写字面板上限 accessibility2"),
    Accepted("dynamicType", "", on: composerPages, detail: "UILabel", "写字面板输入框的占位字，随面板放大到 accessibility2"),
    Accepted("dynamicType", "没定时间", on: ["detail-task"], "待办详情海面上限 accessibility1"),
    Accepted("dynamicType", "今天 \\d\\d:\\d\\d", on: ["time", "time-controls"], "选时间页海面文字上限 accessibility1"),
    Accepted("dynamicType", "定个提醒时间", on: ["time", "time-controls"], "选时间页顶部标题上限 accessibility1"),
    Accepted("dynamicType", "detail\\.more", on: ["detail-article", "detail-idea", "detail-task", "detail-note"],
             "系统导航栏按钮，字号由系统限制"),
    Accepted("dynamicType", "answer\\.delete", on: ["answer"], "系统导航栏按钮，字号由系统限制"),
    Accepted("dynamicType", "login\\.close", on: ["account-04-login-email", "account-04-login-email-error",
                                                  "account-05-login-email-keyboard"],
             "系统导航栏按钮，上限 34 pt（默认 17），更大会在栏里上下裁切"),
    Accepted("dynamicType", "login\\.back", on: ["account-06-login-code-keyboard", "account-07-login-code-wrong"],
             "系统导航栏按钮，上限 34 pt（默认 17），更大会在栏里上下裁切"),

    Accepted("contrast", "记一句，或贴链接", on: ["account-01-home", "home-empty"] + composerPages,
             "hint 对 raised 5.31:1；面板打开时在键盘下面"),
    Accepted("contrast", "记一个想法|贴个链接|定一件要做的事", on: ["account-01-home", "home-empty"],
             "ink 对 field 12.55:1；在底部输入条下面"),
    Accepted("contrast", "你好，\n欢迎用浮标", on: ["composer-attachments"], "面板遮罩后的海面字，实测 14.99:1"),
    Accepted("contrast", "修好阳台的花架", on: ["home-all"], "ink 对 paper 13.98:1；在底部输入条下面"),
    Accepted("contrast", "\\d\\d:\\d\\d", on: ["home-all"], "sub 对 paper 5.68:1；在底部输入条下面"),
    // 这两页系统没有给出元素和位置。页面上的字都是主题色，最低 sub 对 paper 5.68:1、teal 对 err 5.12:1。
    Accepted("contrast", "", on: ["home-all", "home-task", "home-note"], "系统没给元素；本页文字实算都在 5:1 以上"),
    Accepted("contrast", "没定时间", on: ["home-all"], "sub 对 paper 5.68:1；在底部输入条下面"),
    Accepted("contrast", "浮标", on: ["account-01-home", "home-empty"], "夜间海景上的标题，实测 12.23:1"),
    Accepted("contrast", "记一句，或贴链接", on: categoryPages, "夜间输入条占位字，实测 6.63:1"),
    Accepted("contrast", "记一句，或贴链接", on: ["voice-recording"], "输入条在录音面板下面，看不到"),
    Accepted("contrast", "昨天", on: ["home-note"], "sub 对 paper 5.68:1；在底部输入条以下，屏内看不到"),
    Accepted("contrast", "定个提醒时间", on: ["time-controls"], "实测 12.30:1"),
    Accepted("contrast", "\\d\\d:\\d\\d", on: ["time-controls"], "实测 13.98:1"),
    Accepted("contrast", "edit\\.more", on: ["edit"], "teal 对 field 5.50:1；在「保存修改」底栏下面"),
    Accepted("contrast", "想法|阅读|待办", on: ["edit"], "露出部分实测 5.10:1 以上；下半截在底栏下面"),
    Accepted("contrast", "ask\\.notice", on: ["ask-keyboard", "ask-notice", "ask-controls"], "rust 对 paper 5.97:1；在键盘下面"),
    Accepted("contrast", "去设置", on: ["ask-keyboard", "ask-notice", "ask-controls"], "teal 对 field 5.50:1；在键盘下面"),
    Accepted("contrast", "ask\\.send", on: ["ask-keyboard", "ask-notice"], "停用态 sub 对 field 5.10:1；在屏幕外或键盘下面"),
    Accepted("contrast", "ask\\.scope", on: ["ask-notice", "ask-controls"], "sub 对 paper 5.68:1；实测深字浅底或在预测栏下面"),
    Accepted("contrast", "manual\\.note", on: ["manual", "manual-controls"], "sub 对 paper 5.68:1；在「保存正文」底栏下面"),
    Accepted("contrast", "问浮标", on: ["ask-controls"], "系统导航栏标题"),
    Accepted("contrast", "设置", on: ["account-12-settings-quota-and-danger"], "系统导航栏标题"),
    Accepted("contrast", "当前额度", on: ["account-12-settings-quota-and-danger"], "sub 对 paper 5.68:1；正滚在导航栏的毛玻璃下面"),
    Accepted("contrast", "ZIP", on: ["account-12-settings-quota-and-danger"], "sub 对 field 5.10:1；已滚出屏幕上沿"),
    Accepted("contrast", "每日额度次日 00:00 重置，每月额度下月 1 日重置。", on: ["account-12-settings-quota-and-danger"],
             "sub 对 field 5.10:1；正滚在导航栏的毛玻璃下面"),
    Accepted("contrast", "欢迎使用「浮标」.*", on: ["account-03-privacy", "account-04d-login-privacy"],
             "长段正文超出一屏，屏内实测深字浅底；可滚动读全"),
    Accepted("contrast", "已经注册过的邮箱可以留空。", on: ["account-04-login-email-error", "account-05-login-email-keyboard"],
             "sub 对 paper 5.68:1；在屏幕外或键盘下面"),
    Accepted("contrast", "login\\.close", on: ["account-04-login-email-error"], "系统导航栏按钮，teal 对 paper 6.12:1"),
    Accepted("contrast", "用邮箱登录浮标", on: ["account-04-login-email-error"], "实测 13.98:1"),
    Accepted("contrast", "发一封 6 位验证码到你的邮箱，免记密码。", on: ["account-05-login-email-keyboard"],
             "sub 对 paper 5.68:1；正滚在导航栏的毛玻璃下面"),
    Accepted("contrast", "查看你的邮箱", on: ["account-06-login-code-keyboard"], "实测 13.98:1"),
    Accepted("contrast", "如果这个邮箱可以登录，验证码已发出。", on: ["account-06-login-code-keyboard"],
             "整段清楚可见，实测 5.68:1"),
    Accepted("contrast", "\\d+ 秒后可重新发送|到点提醒这台手机|login\\.changeEmail", on: ["account-06-login-code-keyboard"],
             "sub、ink、teal 对 paper 至少 5.68:1；在数字键盘下面"),
    Accepted("contrast", "账号里的提醒，这台手机也响。", on: ["account-06-login-code-keyboard", "account-07-login-code-wrong"],
             "sub 对 paper 5.68:1；在屏幕外或数字键盘下面"),
    Accepted("contrast", "连不上这台服务器", on: ["account-05-login-email-keyboard"], "rust 对 warn 5.39:1；在键盘下面"),
    Accepted("contrast", "请稍后再试，或核对服务器地址。填好的内容还在。", on: ["account-05-login-email-keyboard"],
             "body 对 warn 9.14:1；在屏幕外"),
    Accepted("contrast", "发到 .+@fubiao\\.test", on: ["account-06-login-code-keyboard"], "实测 13.98:1"),
    Accepted("contrast", "login\\.submit", on: ["account-06-login-code-keyboard"], "白字对 fill 8.27:1；在键盘下面"),
    Accepted("contrast", "没收到？.*", on: ["account-06-login-code-keyboard"], "sub 对 field 5.10:1；在屏幕外"),
    Accepted("contrast", "delete\\.export", on: ["account-15-delete-keyboard", "account-16-delete-ready"],
             "teal 对 field 5.50:1；在键盘下面"),
    Accepted("contrast", "当前账号邮箱：.+", on: ["account-16-delete-ready"], "sub 对 paper 5.68:1；在键盘下面"),
    Accepted("contrast", "彻底注销账号？", on: ["account-16-delete-ready"], "rust 对 paper 5.97:1；正滚出屏幕上沿"),
    Accepted("contrast", "将立即清空服务器上的全部记录.+|灾备备份最长保留.+",
             on: ["account-15-delete-keyboard", "account-16-delete-ready"],
             "注销说明在 err 底上，最低 sub 对 err 4.75:1；露出部分实测 11:1 以上，其余在键盘下面"),
    Accepted("contrast", "delete\\.cancel", on: ["account-15-delete-keyboard"], "teal 对 field 5.50:1；在屏幕外"),
    Accepted("contrast", "delete\\.confirm", on: ["account-15-delete-keyboard"], "白字对 rust 6.02:1；在屏幕外"),

    Accepted("textClipped", "login\\.server|login\\.email|login\\.invite", on: ["account-04-login-email-error",
                                                               "account-05-login-email-keyboard"],
             "系统单行输入框显示省略号；点进去移动光标能读全，读屏读出完整内容"),
    // 以下元素截图里整段都在、没有省略号；页面或浮层可以滚动。
    Accepted("textClipped", "登录前你在这台手机上留了 \\d+ 条内容。.*", on: ["account-08-move"], "整段显示完整"),
    Accepted("textClipped", "把本机的 \\d+ 条放进这个账号吗？", on: ["account-08-move"], "整段显示完整"),
    Accepted("textClipped", "移进账号后，这些内容会按该账号的上传设置传到服务器。|当前登录：.+", on: ["account-08-move"], "整段显示完整"),
    Accepted("textClipped", "signOut\\.confirm", on: ["account-13-sign-out"], "整段显示完整"),
    Accepted("textClipped", "", on: ["account-11-settings-account"], "系统没给元素；本页两屏截图上没有被截的字"),
    Accepted("textClipped", "全部内容都已同步到服务器。.*", on: ["account-13-sign-out"], "整段显示完整"),
    Accepted("textClipped", "退出当前账号？", on: ["account-13-sign-out"], "整段显示完整"),
    Accepted("textClipped", "修好阳台的花架", on: ["reschedule"], "整段显示完整"),
    Accepted("textClipped", "(今天|明天) \\d\\d:\\d\\d", on: ["reschedule"], "分两行显示完整"),
    Accepted("textClipped", "选别的时间", on: ["reschedule"], "整段显示完整"),
    Accepted("textClipped", "放进知识库", on: ["more"], "整段显示完整"),
    Accepted("textClipped", "voice\\.type", on: ["voice-permission"], "整段显示完整"),
    Accepted("textClipped", "去系统设置里打开麦克风，或者先写一句。", on: ["voice-permission"], "整段显示完整"),

    Accepted("description", "记录会发到浮标服务器（.+）。", on: ["account-09-consent"], "完整句子；地址要原样给用户核对"),
    Accepted("description", "当前登录：.+", on: ["account-08-move"], "完整句子，含账号邮箱"),
    Accepted("description", "当前账号邮箱：.+", on: ["account-14-delete"], "完整句子，含账号邮箱"),
    Accepted("description", "settings\\.account\\.email", on: ["account-11-settings-account"], "标签就是账号邮箱")
]

final class AccessibilityUITests: XCTestCase {
    private let app = XCUIApplication()
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipIf(env["FUBIAO_ACCESS_APPEARANCE"] == nil, "用 python3 ios/acceptance.py access 跑")
    }

    private func launch(fakeVoice: Bool = false) {
        app.launchArguments = [
            "-fubiao.appearance", env["FUBIAO_ACCESS_APPEARANCE"]!,
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
        ]
        if fakeVoice { app.launchEnvironment["FUBIAO_ACCESS_VOICE"] = "1" }
        app.launch()
        expect(element("composer.open"))
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func expect(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), "没找到 \(element)", file: file, line: line)
    }

    private func reach(_ target: XCUIElement, within scrollID: String? = nil,
                       file: StaticString = #filePath, line: UInt = #line) {
        if target.isHittable { return }
        let scroll = scrollID.map { app.scrollViews[$0].firstMatch } ?? app.scrollViews.firstMatch
        if scrollID != nil { expect(scroll, file: file, line: line) }
        for _ in 0..<7 where !target.isHittable {
            if scroll.exists { scroll.swipeUp() } else { app.swipeUp() }
        }
        XCTAssertTrue(target.isHittable, "点不到 \(target)", file: file, line: line)
    }

    private func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let target = element(id)
        reach(target, file: file, line: line)
        target.tap()
    }

    private func audit(_ name: String) throws {
        try auditPage(name, app: app, test: self)
    }

    private func back() {
        let button = app.navigationBars.buttons["BackButton"].firstMatch
        expect(button)
        button.tap()
    }

    private func reachShareControl(_ id: String) {
        let scroll = app.scrollViews["share.scroll"].firstMatch
        expect(scroll)
        let target = element(id)
        for _ in 0..<6 where !target.isHittable {
            // 海报内也可上下滚。沿预览右边滚动外层页面。
            scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.79)).press(
                forDuration: 0.05,
                thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.37))
            )
        }
        XCTAssertTrue(target.isHittable, "点不到 \(id)")
    }

    private func tapHorizontalChoice(_ target: XCUIElement, in bar: XCUIElement,
                                     file: StaticString = #filePath, line: UInt = #line) {
        expect(bar, file: file, line: line)
        func visible() -> Bool {
            guard target.exists else { return false }
            let frame = target.frame
            return !frame.isEmpty && bar.frame.intersection(app.frame).contains(frame)
        }
        // 在窄屏查询屏外按钮的点击位置会让 XCTest 提前退出。
        for _ in 0..<4 where !visible() { bar.swipeLeft() }
        for _ in 0..<4 where !visible() { bar.swipeRight() }
        guard visible() else {
            XCTFail("应能在横向滚动区完整显示 \(target)", file: file, line: line)
            return
        }
        XCTAssertTrue(target.isHittable, "完整显示的选项应当可以点击", file: file, line: line)
        target.tap()
    }

    private func selectTab(_ tab: Int, file: StaticString = #filePath, line: UInt = #line) {
        let target = app.buttons["home.tab.\(tab)"]
        tapHorizontalChoice(target, in: app.scrollViews["home.tabs"], file: file, line: line)
        XCTAssertTrue(target.isSelected, "已选中分类", file: file, line: line)
        let table = app.tables["home.list.\(tab)"]
        let centered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            table.exists && abs(table.frame.midX - self.app.frame.midX) < 2
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [centered], timeout: 5), .completed,
                       "当前分类应横向滑到位再截图", file: file, line: line)
    }

    private func openRecord(_ title: String) {
        let record = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == 'home.row' AND label CONTAINS %@", title)).firstMatch
        reach(record)
        record.tap()
        expect(element("detail.more"))
    }

    /// XCTest 的界面快照本来就包含被 `accessibilityHidden` 的控件：仓库外的最小对照页在 iOS 26.0 上，
    /// 静态隐藏的单个按钮和成组按钮都是 exists=true，没有任何遮盖也是 isHittable=false。
    /// 所以这里只能核对背景按钮点不到；VoiceOver 实际遍历要在真机上验。
    private func assertHomeBackgroundBlocked(_ stage: String, file: StaticString = #filePath, line: UInt = #line) {
        let previous = continueAfterFailure
        continueAfterFailure = true
        defer { continueAfterFailure = previous }
        for id in ["topbar.search", "topbar.settings", "composer.open", "composer.voice"] {
            let background = element(id)
            let exists = background.exists
            let hittable = exists && background.isHittable
            print("\(stage) \(id) exists=\(exists) hittable=\(hittable)")
            XCTAssertFalse(hittable, "\(stage)：面板后面的 \(id) 不应点得到", file: file, line: line)
        }
    }

    private func assertHomeRestored(_ trigger: String) {
        expect(element(trigger))
        XCTAssertTrue(element(trigger).isHittable)
        XCTAssertTrue(app.buttons["topbar.search"].isHittable)
        XCTAssertTrue(app.buttons["topbar.settings"].isHittable)
    }

    private func keyboardTip() {
        let next = app.buttons.matching(NSPredicate(format: "label IN {'Continue', '继续'}")).firstMatch
        if next.waitForExistence(timeout: 2) && next.isHittable {
            next.tap()
            XCTAssertTrue(next.waitForNonExistence(timeout: 5), "滑行输入引导应移开")
        }
        // iOS 26 的正常键盘也会暴露 UIKeyboardLayoutStar Preview。等实际字母键可点。
        let key = app.keyboards.firstMatch.keys["a"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: key)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed, "屏幕键盘的字母键应可点")
    }

    private func verifyTyping(_ text: XCUIElement, stage: String, input: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        let keyboard = app.keyboards.firstMatch
        expect(keyboard, file: file, line: line)
        let previous = continueAfterFailure
        continueAfterFailure = true
        defer { continueAfterFailure = previous }
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hasKeyboardFocus == true AND hittable == true"), object: text)
        let result = XCTWaiter.wait(for: [ready], timeout: 5)
        print("\(stage) 键盘焦点=\(result == .completed) XCTest 界面焦点=\(text.hasFocus) 输入框=\(text.frame) 键盘=\(keyboard.frame)")
        XCTAssertEqual(result, .completed, "\(stage)：正文应可点并接收键盘输入", file: file, line: line)
        XCTAssertLessThanOrEqual(text.frame.maxY, keyboard.frame.minY, "\(stage)：正文在键盘上方", file: file, line: line)
        // 从屏幕键盘输入，中途不点正文，以免把焦点故障掩盖掉。
        let before = text.value as? String
        let prefix = before == text.placeholderValue ? "" : before ?? ""
        let key = keyboard.keys[input]
        XCTAssertTrue(key.isHittable, "\(stage)：键盘按键可点", file: file, line: line)
        if key.isHittable { key.tap() }
        let after = text.value as? String
        let received = after == prefix + input || after == prefix + input.uppercased()
        print("\(stage) 正文接到输入=\(received)")
        XCTAssertTrue(received, "\(stage)：正文接到输入", file: file, line: line)
        if received {
            let delete = keyboard.keys.matching(NSPredicate(format: "label IN {'Delete', '删除'}")).firstMatch
            if delete.isHittable { delete.tap() } else { app.typeText(XCUIKeyboardKey.delete.rawValue) }
        }
    }

    func testEmptyHomeAndComposer() throws {
        launch()
        expect(app.staticTexts["先记一句就够了"])
        XCTAssertEqual(app.buttons["topbar.search"].label, "查找")
        XCTAssertEqual(app.buttons["topbar.settings"].label, "设置")
        try audit("home-empty")

        tap("composer.open")
        let text = element("composer.text")
        expect(text)
        expect(app.keyboards.firstMatch)
        keyboardTip()
        try captureAccessScreenshot("composer-before-audit", test: self)
        verifyTyping(text, stage: "写字审计前", input: "a")
        assertHomeBackgroundBlocked("写字审计前")
        try audit("composer-keyboard")
        try captureAccessScreenshot("composer-after-audit", test: self)
        verifyTyping(text, stage: "写字审计后", input: "b")
        assertHomeBackgroundBlocked("写字审计后")
        tap("composer.attach")
        expect(element("composer.photos"))
        try audit("composer-attachments")
        tap("composer.close")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        assertHomeRestored("composer.open")
        try captureAccessScreenshot("composer-closed", test: self)
    }

    func testVoicePermissionPanel() throws {
        launch()
        tap("composer.voice")
        expect(element("voice.type"))
        XCTAssertTrue(app.buttons["voice.type"].isHittable, "大字号下改用打字应当直接可点")
        try audit("voice-permission")
        try captureAccessScreenshot("voice-permission-after-audit", test: self)
        tap("voice.type")
        let text = element("composer.text")
        expect(text)
        expect(app.keyboards.firstMatch)
        try captureAccessScreenshot("voice-type-before-key", test: self)
        keyboardTip()
        verifyTyping(text, stage: "权限页切到打字", input: "a")
        try captureAccessScreenshot("voice-type-after-key", test: self)
        assertHomeBackgroundBlocked("权限页切到打字")
        tap("composer.close")
        assertHomeRestored("composer.voice")
    }

    func testVoiceRecordingPanel() throws {
        launch(fakeVoice: true)
        tap("composer.voice")
        expect(element("voice.explanation"))
        assertHomeBackgroundBlocked("录音审计前")
        try audit("voice-recording")
        try captureAccessScreenshot("voice-after-audit", test: self)
        assertHomeBackgroundBlocked("录音审计后")
        tap("voice.cancel")
        assertHomeRestored("composer.voice")
        try captureAccessScreenshot("voice-closed", test: self)
    }

    func testHomeListsAndPlainDetails() throws {
        launch()
        expect(element("home.tab.0"))
        let notice = app.buttons["home.sync.notice"]
        expect(notice)
        XCTAssertTrue(notice.isHittable)
        XCTAssertGreaterThanOrEqual(notice.frame.height, 44)
        XCTAssertGreaterThanOrEqual(notice.frame.width, 44)
        XCTAssertTrue(notice.label.contains("两边改得不一样"))
        try audit("home-all")
        // 点文字那侧，验证整张提示条都能打开待传页。
        notice.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).tap()
        expect(app.navigationBars["还没传完的"])
        back()
        for (tab, page, title) in [
            (2, "idea", "把花盆移到有晨光的地方"),
            (3, "task", "修好阳台的花架"),
            (4, "note", "阳台新长出两片叶子")
        ] {
            selectTab(tab)
            try audit("home-\(page)")
            openRecord(title)
            try audit("detail-\(page)")
            if tab == 3 {
                tap("detail.reschedule")
                expect(element("reschedule.other"))
                try audit("reschedule")
                tap("reschedule.other")
                expect(element("time.confirm"))
                try audit("time")
                reach(element("time.confirm"))
                try audit("time-controls")
                tap("关闭，不改时间")
            }
            back()
        }
    }

    func testReading() throws {
        launch()
        selectTab(1)
        try audit("home-article")
        openRecord("城市花园的浇水记录")
        expect(element("article.original"))
        try audit("detail-article")
        tap("article.original")
        expect(element("snapshot.paragraph"))
        try audit("snapshot")
        back()

        tap("article.judge")
        expect(app.navigationBars["内容判断"])
        try audit("judge")
        back()

        tap("article.manual")
        expect(element("manual.text"))
        try audit("manual")
        let range = app.scrollViews["manual.range"]
        let complete = range.buttons["全部正文"]
        reach(complete)
        tapHorizontalChoice(complete, in: range)
        XCTAssertTrue(complete.isSelected)
        try captureAccessScreenshot("manual-range-all", test: self)
        let partial = range.buttons["部分正文"]
        tapHorizontalChoice(partial, in: range)
        XCTAssertTrue(partial.isSelected, "最大字号下应能滚到正文范围并选择部分正文")
        try audit("manual-controls")
    }

    func testRecordActions() throws {
        launch()
        selectTab(1)
        openRecord("城市花园的浇水记录")
        tap("detail.more")
        expect(element("more.edit"))
        try audit("more")
        tap("more.edit")
        expect(element("edit.save"))
        try audit("edit")
        back()

        tap("detail.more")
        tap("more.share")
        expect(app.navigationBars["分享这一页"])
        expect(element("share.preview.sea"))
        try audit("poster")
        reachShareControl("share.style.night")
        try audit("poster-options")
        reachShareControl("share.send")
        try audit("poster-actions")
        back()

        tap("detail.more")
        tap("more.curate")
        expect(element("curate.title"))
        try audit("curate")
        back()

        tap("detail.talk")
        expect(app.navigationBars["聊一聊"])
        try audit("conversation")
    }

    func testSearchAndQuestions() throws {
        launch()
        tap("topbar.search")
        expect(app.searchFields.firstMatch)
        expect(app.keyboards.firstMatch)
        keyboardTip()
        try audit("search-keyboard")
        let draft = element("search.draft")
        reach(draft, within: "search.scroll")
        draft.tap()
        expect(element("ask.text"))
        expect(app.keyboards.firstMatch)
        XCTAssertLessThanOrEqual(element("ask.text").frame.maxY, app.keyboards.firstMatch.frame.minY)
        try audit("ask-keyboard")
        let notice = element("ask.notice")
        revealAskControl(notice)
        reach(notice, within: "ask.scroll")
        try audit("ask-notice")
        revealAskControl(element("ask.send"))
        try audit("ask-controls")
        back()

        let question = element("search.question")
        reach(question, within: "search.scroll")
        question.tap()
        expect(element("answer.text"))
        try audit("answer")
    }

    private func revealAskControl(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let scroll = app.scrollViews["ask.scroll"].firstMatch
        let keyboard = app.keyboards.firstMatch
        expect(scroll, file: file, line: line)
        expect(target, file: file, line: line)

        func viewport() -> CGRect {
            let frame = scroll.frame.intersection(app.frame)
            guard !frame.isEmpty, keyboard.exists else { return frame }
            // iOS 26 的 XCTest 键盘框从键帽算起，预测栏和背景还会挡住上面一段。
            let bottom = min(frame.maxY, keyboard.frame.minY - 48)
            return CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: max(0, bottom - frame.minY))
        }

        let origin = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<6 {
            let area = viewport()
            let frame = target.frame
            if area.contains(frame) || area.isEmpty || frame.isEmpty { break }
            // 在键盘以上、正文旁边滚页面，避开输入框自己的滚动区域。
            let above = frame.midY < area.midY
            let x = area.minX + 8
            let from = origin.withOffset(CGVector(dx: x, dy: area.minY + area.height * (above ? 0.2 : 0.8)))
            let to = origin.withOffset(CGVector(dx: x, dy: area.minY + area.height * (above ? 0.8 : 0.2)))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(viewport().contains(target.frame), "\(target.identifier) 应完整露出在键盘上方", file: file, line: line)
    }

    func testSettingsAndSync() throws {
        launch()
        tap("topbar.settings")
        expect(app.navigationBars["设置"])
        try audit("settings")
        tap("settings.pending")
        expect(app.navigationBars["还没传完的"])
        try audit("pending")

        let conflict = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "两边改得不一样")).firstMatch
        reach(conflict)
        conflict.tap()
        expect(app.navigationBars["选一版"])
        try audit("conflict")
    }

    func testConnection() throws {
        launch()
        tap("topbar.settings")
        tap("settings.connect")
        expect(app.navigationBars["连接服务器"])
        try audit("connect")
    }
}
