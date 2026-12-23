import XCTest
@testable import Shiye

final class TodoDetailTests: XCTestCase {
    private let calendar = TodoTime.calendar("Asia/Taipei")

    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    func testHeadlineRelativeAndDateLine() {
        let now = date(12, 22, 14, 13)
        XCTAssertEqual(TodoTime.headline(date(12, 22, 20, 50), now: now, calendar: calendar), "今天 20:50")
        XCTAssertEqual(TodoTime.headline(date(12, 23, 15, 0), now: now, calendar: calendar), "明天 15:00")
        XCTAssertEqual(TodoTime.headline(date(12, 21, 9, 0), now: now, calendar: calendar), "昨天 09:00")
        XCTAssertEqual(TodoTime.headline(date(12, 28, 14, 30), now: now, calendar: calendar), "12 月 28 日 14:30")
        XCTAssertEqual(TodoTime.headline(date(1, 4, 9, 0, year: 2027), now: now, calendar: calendar), "2027 年 1 月 4 日 09:00")
        XCTAssertEqual(TodoTime.relative(date(12, 22, 20, 50), now: now, calendar: calendar), "6 小时 37 分后")
        XCTAssertEqual(TodoTime.relative(date(12, 22, 15, 13), now: now, calendar: calendar), "1 小时后")
        XCTAssertEqual(TodoTime.relative(date(12, 22, 14, 14), now: date(12, 22, 14, 13, 30), calendar: calendar), "1 分钟后")
        XCTAssertEqual(TodoTime.relative(date(12, 28, 14, 30), now: now, calendar: calendar), "6 天后")
        XCTAssertEqual(TodoTime.relative(date(12, 22, 13, 48), now: now, calendar: calendar), "已过 25 分钟")
        XCTAssertEqual(TodoTime.relative(date(12, 22, 11, 0), now: now, calendar: calendar), "已过 3 小时")
        XCTAssertEqual(TodoTime.relative(date(12, 20, 11, 0), now: now, calendar: calendar), "已过 2 天")
        XCTAssertEqual(TodoTime.relative(now, now: now, calendar: calendar), "刚刚到期")
        XCTAssertEqual(TodoTime.dateLine(date(12, 22, 20, 50), calendar: calendar), "12 月 22 日 星期二 · 台北时间")
    }

    private func card(_ status: Reminder.Status, _ when: Date?, paired: Bool = false, pending: Bool = false,
                      setup: String? = nil) -> ReminderPresentation {
        let reminder = Reminder(status: status, date: when, timezone: "Asia/Taipei")
        return .make(reminder: reminder, fallbackTimezone: "Asia/Taipei", paired: paired, pendingSync: pending,
                     setupState: setup, now: date(12, 22, 14, 13))
    }

    func testEveryReminderStateHasOnePrimaryAction() {
        let later = date(12, 22, 20, 50)
        XCTAssertEqual(card(.undated, nil).actions, [.add, .complete])
        XCTAssertNil(card(.undated, nil).headline)
        XCTAssertEqual(card(.proposed, later).actions, [.confirm, .change, .dismiss, .complete])
        XCTAssertEqual(card(.proposed, later).status, "待确认")
        XCTAssertEqual(card(.scheduled, later, setup: "registered").status, "已设提醒")
        XCTAssertEqual(card(.scheduled, later).status, "已确认时间")
        XCTAssertEqual(card(.scheduled, later, paired: true).status, "等待登记")
        XCTAssertEqual(card(.scheduled, later, paired: true, pending: true, setup: "registered").status, "等待同步")
        XCTAssertEqual(card(.scheduled, later, setup: "permission_denied").tone, .rust)
        XCTAssertEqual(card(.scheduled, later, setup: "delivered").status, "已送达")
        XCTAssertFalse(card(.scheduled, later, setup: "registered").warm)
        let due = card(.scheduled, date(12, 22, 13, 48), setup: "registered")
        XCTAssertEqual(due.status, "已到期")
        XCTAssertEqual(due.relative, "已过 25 分钟")
        XCTAssertTrue(due.warm)
        XCTAssertEqual(due.actions.first, .complete)
        XCTAssertEqual(card(.completed, later).actions, [])
        XCTAssertEqual(card(.completed, later).headline, "今天 20:50")
        XCTAssertTrue(card(.completed, nil).done)
    }

    func testMonthGridAndPickedTimeStaysInFuture() {
        let now = date(12, 22, 14, 13, 20)
        let weeks = ReminderPick.weeks(month: date(12, 22, 0, 0), calendar: calendar)
        XCTAssertEqual(weeks.count, 5)
        XCTAssertTrue(weeks.allSatisfy { $0.count == 7 })
        XCTAssertEqual(weeks.first?.first, date(11, 30, 0, 0))
        XCTAssertEqual(weeks.last?.last, date(1, 3, 0, 0, year: 2027))
        XCTAssertEqual(ReminderPick.weeks(month: date(3, 1, 0, 0), calendar: calendar).count, 6)
    }

    func testPickerInitialValueAndSteppers() {
        let now = date(12, 22, 14, 13, 20)
        XCTAssertEqual(ReminderPick.initial(existing: date(12, 22, 20, 50), now: now), date(12, 22, 20, 50))
        XCTAssertEqual(ReminderPick.initial(existing: date(12, 22, 9, 0), now: now), date(12, 22, 15, 14))
        XCTAssertEqual(ReminderPick.initial(existing: nil, now: now), date(12, 22, 15, 14))
        XCTAssertEqual(ReminderPick.bump(date(12, 22, 9, 0), now: now, calendar: calendar), date(12, 22, 18, 0))
        XCTAssertEqual(ReminderPick.bump(date(12, 22, 9, 0), now: date(12, 22, 20, 30), calendar: calendar), date(12, 22, 21, 0))
        XCTAssertEqual(ReminderPick.bump(date(12, 22, 9, 0), now: date(12, 22, 23, 30, 20), calendar: calendar), date(12, 22, 23, 41))
        XCTAssertEqual(ReminderPick.on(day: date(12, 23, 0, 0), keeping: nil, now: now, calendar: calendar), date(12, 23, 9, 0))
        XCTAssertEqual(ReminderPick.on(day: date(12, 22, 0, 0), keeping: date(12, 23, 15, 0), now: now, calendar: calendar), date(12, 22, 15, 0))
        XCTAssertEqual(ReminderPick.nudge(date(12, 22, 15, 2), by: 1, now: now), date(12, 22, 15, 5))
        XCTAssertEqual(ReminderPick.nudge(date(12, 22, 15, 2), by: -1, now: now), date(12, 22, 15, 0))
        XCTAssertEqual(ReminderPick.nudge(date(12, 22, 14, 15), by: -1, now: now), date(12, 22, 14, 15))
        XCTAssertEqual(ReminderPick.ruler(0.5, day: date(12, 23, 8, 0), now: now, calendar: calendar), date(12, 23, 15, 0))
        XCTAssertEqual(ReminderPick.ruler(1, day: date(12, 23, 8, 0), now: now, calendar: calendar), date(12, 23, 23, 45))
        XCTAssertEqual(ReminderPick.ruler(0, day: now, now: now, calendar: calendar), date(12, 22, 14, 15))
    }

    func testTimeWrittenInTextIsRecognised() {
        let now = date(12, 22, 14, 13)
        func read(_ text: String) -> Date? { Entry.proposedDate(in: text, now: now, calendar: calendar) }
        XCTAssertEqual(read("明天下午三点交清单"), date(12, 23, 15, 0))
        XCTAssertEqual(read("明天下午五点半开会"), date(12, 23, 17, 30))
        XCTAssertEqual(read("今晚8点打电话"), date(12, 22, 20, 0))
        XCTAssertEqual(read("2分钟后提醒我"), now.addingTimeInterval(120))
        XCTAssertNil(read("还有三点要改"))
        XCTAssertNil(read("明天 25:00 提醒我整理"))
    }

    @MainActor
    func testCaptureDraftTimeFollowsTextUntilPickedByHand() {
        let draft = CaptureDraft()
        draft.updateText("明天下午三点交清单")
        let now = date(12, 22, 14, 13)
        XCTAssertEqual(draft.reminderDate(now: now, calendar: calendar), date(12, 23, 15, 0))
        draft.reminder = .manual(date(12, 24, 9, 0))
        XCTAssertEqual(draft.reminderDate(now: now, calendar: calendar), date(12, 24, 9, 0))
        draft.reminder = .off
        XCTAssertNil(draft.reminderDate(now: now, calendar: calendar))
        draft.reset()
        XCTAssertEqual(draft.reminder, .auto)
    }

    @MainActor
    func testCaptureSchedulesOrSkipsTheShownTime() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-test-\(UUID().wire)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory)
        let later = ReminderPick.minute(Date().addingTimeInterval(86_400))

        XCTAssertTrue(store.capture("交清单", kind: .task, audioId: nil, thoughtful: false, remind: .some(later)))
        XCTAssertEqual(store.library.entries.last?.reminder?.status, .scheduled)
        XCTAssertEqual(store.library.entries.last?.reminder?.date, later)

        XCTAssertTrue(store.capture("明天下午三点交清单", kind: .task, audioId: nil, thoughtful: false, remind: .some(nil)))
        XCTAssertEqual(store.library.entries.last?.reminder?.status, .undated)
        XCTAssertNil(store.library.entries.last?.reminder?.date)
    }
}
