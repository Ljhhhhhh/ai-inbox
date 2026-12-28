import XCTest
@testable import Fubiao

final class HomeTextTests: XCTestCase {
    private let now = HomeFixture.now
    private let calendar = HomeFixture.calendar

    private func kind(_ text: String, chosen: InboxKind? = nil) -> InboxKind {
        HomeText.effectiveKind(InboxDraft(text: text, selectedKind: chosen, reminderAt: nil))
    }

    func testDefaultKinds() {
        XCTAssertEqual(kind("提醒我交材料"), .task)
        XCTAssertEqual(kind("明天9点开会"), .task)
        XCTAssertEqual(kind("20分钟后关火"), .task)
        XCTAssertEqual(kind("https://example.org/a 提醒我看"), .article)
        XCTAssertEqual(kind("要不要提醒我？"), .idea)
        XCTAssertEqual(kind("下午天气不错"), .idea)
        XCTAssertEqual(kind("昨天记得带伞了"), .task)
        XCTAssertEqual(kind("https://example.org", chosen: .note), .note)
    }

    func testSuggestedTime() {
        XCTAssertEqual(HomeText.suggestedTime("明天下午三点", now: now, calendar: calendar), HomeFixture.date(27, 15))
        XCTAssertEqual(HomeText.suggestedTime("30分钟后", now: now, calendar: calendar), HomeFixture.date(26, 10, 30))
        XCTAssertNil(HomeText.suggestedTime("早上7点", now: now, calendar: calendar), "已经过去")
        XCTAssertNil(HomeText.suggestedTime("改天再说", now: now, calendar: calendar))
        XCTAssertTrue(HomeText.hasExplicitTime("明天9点"))
        XCTAssertFalse(HomeText.hasExplicitTime("明天下午"))
    }

    func testLinkDropsTrailingPunctuation() {
        XCTAssertEqual(HomeText.link(in: "看这个 https://github.com/a/b。"), "https://github.com/a/b")
        XCTAssertEqual(HomeText.sourceName(of: "https://mp.weixin.qq.com/s/x"), "公众号")
    }
}

final class HomeListTests: XCTestCase {
    private let dates = HomeFixture.dates

    func testHeadlinePrefersTodayThenLatestOverdue() {
        let old = HomeFixture.item("前天的", kind: .task, remind: HomeFixture.date(24, 9))
        let yesterday = HomeFixture.item("昨天的", kind: .task, remind: HomeFixture.date(25, 9))
        let later = HomeFixture.item("今天下午", kind: .task, remind: HomeFixture.date(26, 15))
        var headline = HomeList.headline([old, yesterday, later], dates: dates)
        XCTAssertEqual(headline.itemID, later.id)
        XCTAssertEqual(headline.more, 2)
        headline = HomeList.headline([old, yesterday], dates: dates)
        XCTAssertEqual(headline.itemID, yesterday.id)
        XCTAssertEqual(headline.label, "昨天到期")
        XCTAssertEqual(HomeList.headline([], dates: dates).kind, .quiet)
    }

    func testSeaRecordAppearsOnceInTheList() {
        let sea = HomeFixture.item("海面这条", kind: .task, remind: HomeFixture.date(26, 15))
        let other = HomeFixture.item("一个想法")
        for tab in [HomeTab.all, .task] {
            let listing = HomeList.listing([sea, other], tab: tab, dates: dates, seaID: sea.id, doneCollapsed: true)
            XCTAssertEqual(listing.sea?.id, sea.id)
            let rows = listing.entries.compactMap { if case .row(let row) = $0 { row.id } else { nil } }
            XCTAssertFalse(rows.contains(sea.id))
        }
    }

    func testOnlyTheSeaTodoLeavesNoOtherRows() {
        let sea = HomeFixture.item("海面这条", kind: .task, remind: HomeFixture.date(26, 15))
        for tab in [HomeTab.all, .task] {
            let listing = HomeList.listing([sea], tab: tab, dates: dates, seaID: sea.id, doneCollapsed: true)
            XCTAssertNotNil(listing.sea)
            XCTAssertTrue(listing.entries.isEmpty, "这种情况列表下面要放说明")
        }
    }

    func testDoneTodosCollapse() {
        let done = HomeFixture.item("做完的事", kind: .task, done: HomeFixture.now)
        let closed = HomeList.listing([done], tab: .task, dates: dates, seaID: nil, doneCollapsed: true)
        XCTAssertEqual(closed.entries, [.header("做完的 1", collapsed: true)])
        let open = HomeList.listing([done], tab: .task, dates: dates, seaID: nil, doneCollapsed: false)
        XCTAssertEqual(open.entries.count, 2)
    }

    func testRowOnlyClaimsWhatIsKnownAboutReminders() {
        func note(_ state: LocalReminderState) -> String {
            HomeList.row(HomeFixture.item("事", kind: .task, remind: HomeFixture.date(27, 9), state: state), dates: dates).note
        }
        XCTAssertEqual(note(.registered), "")
        XCTAssertEqual(note(.pending), "本机提醒待登记")
        XCTAssertEqual(note(.denied), "通知没开，到点不会响")
        XCTAssertEqual(note(.failed), "本机提醒没登记上")
    }

    func testPastRemindersSayHowLongAgoAndNeverWaitForRegistration() {
        let now = dates.now
        func todo(_ at: Date, _ state: LocalReminderState = .none, done: Date? = nil) -> InboxItem {
            HomeFixture.item("事", kind: .task, done: done, remind: at, state: state)
        }
        func detail(_ item: InboxItem, off: Bool = false) -> String {
            HomeList.reminderDetail(item, now: now, notificationsOff: off)
        }
        let gone = "时间已过，不会再响，可完成或换个时间"
        // 刚好到点。
        let due = HomeList.row(todo(now), dates: dates)
        XCTAssertEqual(due.note, "")
        XCTAssertEqual(due.excerpt, "\(dates.headline(now))，刚刚到期")
        XCTAssertEqual(detail(todo(now)), gone)
        XCTAssertEqual(detail(todo(now), off: true), "时间已过，通知没开，不会响")
        // 过了两小时：登记状态是什么都不再提。
        let past = now.addingTimeInterval(-2 * 3600 - 60)
        for state: LocalReminderState in [.none, .pending, .failed, .denied, .registered] {
            XCTAssertEqual(HomeList.row(todo(past, state), dates: dates).note, "")
            XCTAssertEqual(detail(todo(past, state)), gone)
        }
        XCTAssertEqual(HomeList.row(todo(past), dates: dates).excerpt, "\(dates.headline(past))，已过 2 小时")
        // 完成后不说。
        XCTAssertEqual(detail(todo(past, done: now)), "")
        XCTAssertEqual(HomeList.row(todo(past, done: now), dates: dates).note, "")
        // 改到将来，说法回到登记状态。
        let later = now.addingTimeInterval(3600)
        XCTAssertEqual(detail(todo(later, .pending)), "本机提醒待登记")
        XCTAssertEqual(detail(todo(later, .failed)), "本机提醒没登记上")
        XCTAssertEqual(detail(todo(later, .denied), off: true), "通知没开，到点不会响")
        XCTAssertEqual(detail(todo(later, .registered)), "")
    }

    func testElapsedWordsFollowAndroid() {
        func ago(_ seconds: TimeInterval) -> String {
            HomeList.elapsed(since: dates.now.addingTimeInterval(-seconds), dates: dates)
        }
        XCTAssertEqual(ago(30), "刚刚到期")
        XCTAssertEqual(ago(5 * 60), "已过 5 分钟")
        XCTAssertEqual(ago(3 * 3600), "已过 3 小时")
        XCTAssertEqual(ago(24 * 3600), "已过 1 天")
        XCTAssertEqual(ago(3 * 24 * 3600), "已过 3 天")
    }

    /// UI 测试不靠「今晚」，解析用固定时钟在这里测。
    func testTonightIsOnlySuggestedWhileStillAhead() {
        func tonight(_ now: Date) -> Date? {
            HomeText.suggestedTime("今晚11点提醒我交水电费", now: now, calendar: HomeFixture.calendar)
        }
        XCTAssertEqual(tonight(HomeFixture.date(26, 10)), HomeFixture.date(26, 23))
        XCTAssertNil(tonight(HomeFixture.date(26, 23)))
        XCTAssertNil(tonight(HomeFixture.date(26, 23, 30)))
    }

    func testSearchNeedsEveryWordAndFindsDoneItems() {
        let done = HomeFixture.item("买 咖啡 豆子", kind: .task, done: HomeFixture.now)
        let other = HomeFixture.item("咖啡很好喝")
        XCTAssertEqual(HomeList.search([done, other], query: "咖啡 豆子", dates: dates).map(\.id), [done.id])
        XCTAssertTrue(HomeList.search([done], query: "  ", dates: dates).isEmpty)
    }

    func testDatesAndRescheduleChoices() {
        XCTAssertEqual(dates.headline(HomeFixture.date(27, 15)), "明天 15:00")
        XCTAssertEqual(dates.short(HomeFixture.date(25, 8)), "昨天")
        XCTAssertEqual(dates.rescheduleChoices().map(\.label), ["一小时后", "今晚", "明早"])
        let night = HomeDates(now: HomeFixture.date(26, 21), calendar: HomeFixture.calendar)
        XCTAssertEqual(night.rescheduleChoices().map(\.label), ["一小时后", "明早"])
        XCTAssertEqual(dates.nudge(HomeFixture.date(26, 11, 2), steps: 1), HomeFixture.date(26, 11, 5))
        XCTAssertEqual(dates.nudge(HomeFixture.date(26, 10, 5), steps: -1), HomeFixture.date(26, 10, 5), "不早于现在")
    }

    func testTimeArcRoundTripsAndSkyFollowsTheClock() {
        for minute in stride(from: 0, through: TimeArc.lastMinute, by: 15) {
            let point = TimeArc.position(minute: minute)
            XCTAssertEqual(TimeArc.minute(x: point.x, y: point.y), minute)
        }
        XCTAssertTrue(TimeSky.at(hour: 0).isMoon)
        XCTAssertTrue(TimeSky.at(hour: 0).isDark)
        XCTAssertFalse(TimeSky.at(hour: 12).isMoon)
        XCTAssertFalse(TimeSky.at(hour: 12).isDark)
    }

    /// 改时间页的海景高 380pt，标题字的下沿不过 96pt：各种屏宽上日头都停在它下面，拖到哪就是哪。
    func testTimeArcKeepsTheSunBelowTheTitle() {
        // SE3、6.3、6.9、Duo 外屏和内屏的画布宽。
        for width in [375.0, 402, 440, 466, 669] {
            let scale = Double(SeaGeometry.artWidth(width)) / 412
            let originY = 380 - 390 * scale
            let rise = TimeArc.rise(originY: originY, scale: scale, clearTop: 96)
            XCTAssertGreaterThan(rise, 30, "\(width) 上弧线还看得出起落")
            for minute in stride(from: 0, through: TimeArc.lastMinute, by: 15) {
                let point = TimeArc.position(minute: minute, rise: rise)
                XCTAssertGreaterThanOrEqual(originY + (point.y - TimeArc.sunRadius) * scale, 96 - 0.001, "\(width) \(minute)")
                XCTAssertEqual(TimeArc.minute(x: point.x, y: point.y, rise: rise), minute, "\(width)")
            }
            if width == 375 { XCTAssertEqual(rise, TimeArc.radius.y, "放得下的屏幕保持原样") }
        }
    }
}
