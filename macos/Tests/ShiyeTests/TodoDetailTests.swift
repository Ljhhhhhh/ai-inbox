import XCTest
@testable import Shiye

final class TodoDetailTests: XCTestCase {
    func testTimeDialIgnoresHorizontalAndEmptyScroll() {
        XCTAssertEqual(ScrollSteps.travel(x: 18, y: 1, precise: true), 0)
        XCTAssertEqual(ScrollSteps.travel(x: 20, y: 0, precise: false), 0)
        XCTAssertEqual(ScrollSteps.travel(x: 0, y: 0, precise: false), 0)
        XCTAssertEqual(ScrollSteps.travel(x: 0, y: 1, precise: false), -1)
        XCTAssertEqual(ScrollSteps.travel(x: 1, y: -7, precise: true), 0.5)
    }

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
        XCTAssertEqual(TodoTime.zoneName(calendar.timeZone), "台北时间")
        XCTAssertEqual(TodoTime.remaining(date(12, 22, 20, 50), now: now, calendar: calendar), "还有 6 小时 37 分")
        XCTAssertEqual(TodoTime.remaining(date(12, 22, 13, 48), now: now, calendar: calendar), "过了 25 分钟")
        XCTAssertEqual(TodoTime.remaining(date(12, 28, 14, 30), now: now, calendar: calendar), "还有 6 天")
    }

    private func card(_ status: Reminder.Status, _ when: Date?, paired: Bool = false, pending: Bool = false,
                      setup: String? = nil, here: Bool = true, old: Date? = nil,
                      task: String? = nil) -> ReminderPresentation {
        let reminder = Reminder(status: status, date: when, timezone: "Asia/Taipei")
        return .make(reminder: reminder, fallbackTimezone: "Asia/Taipei", paired: paired, pendingSync: pending,
                     setupState: setup, thisDeviceReminds: here, oldDate: old, taskStatus: task, now: date(12, 22, 14, 13))
    }

    func testEveryReminderStateHasOnePrimaryAction() {
        let later = date(12, 22, 20, 50)
        XCTAssertEqual(card(.undated, nil).actions, [.complete, .add])
        XCTAssertNil(card(.undated, nil).headline)
        XCTAssertEqual(card(.undated, nil).status, "还没有日期")
        XCTAssertEqual(card(.proposed, later).actions, [.confirm, .change, .dismiss, .complete])
        XCTAssertEqual(card(.proposed, later).status, "这个时间对吗")
        XCTAssertEqual(card(.scheduled, later, setup: "registered").status, "已设提醒")
        XCTAssertEqual(card(.scheduled, later, setup: "registered").actions, [.complete, .change, .cancel])
        XCTAssertEqual(card(.scheduled, later).status, "已确认时间")
        XCTAssertEqual(card(.scheduled, later, paired: true).status, "等待登记")
        XCTAssertEqual(card(.scheduled, later, paired: true, pending: true, setup: "registered").status, "等待同步")
        XCTAssertEqual(card(.scheduled, later, setup: "permission_denied").tone, .rust)
        XCTAssertEqual(card(.scheduled, later, setup: "delivered").status, "已送达")
        XCTAssertFalse(card(.scheduled, later, setup: "registered").warm)
        let due = card(.scheduled, date(12, 22, 13, 48), setup: "registered")
        XCTAssertEqual(due.status, "已到期")
        XCTAssertEqual(due.relative, "过了 25 分钟")
        XCTAssertTrue(due.warm)
        XCTAssertEqual(due.actions, [.complete, .snooze, .change, .cancel])
        XCTAssertEqual(card(.completed, later).actions, [.restore])
        XCTAssertEqual(card(.completed, later).headline, "今天 20:50")
        XCTAssertTrue(card(.completed, nil).done)
        XCTAssertEqual(card(.undated, nil, task: "dropped").actions, [.restore])

        // 任何情况下实心按钮最多一个
        let states = [card(.undated, nil), card(.proposed, later), card(.scheduled, later), due, card(.completed, later),
                      card(.scheduled, later, setup: "permission_denied"), card(.scheduled, later, setup: "failed")]
        for state in states {
            XCTAssertLessThanOrEqual(state.actions.filter { state.face($0) == .solid }.count, 1, state.status)
        }
    }

    /// 权限和登记只有在负责提醒的那台设备上才能处理。
    func testPermissionAndSetupFixesOnlyOnTheRemindingDevice() {
        let later = date(12, 22, 20, 50)
        XCTAssertEqual(card(.scheduled, later, setup: "permission_denied").actions.first, .openSettings)
        XCTAssertEqual(card(.scheduled, later, setup: "failed").actions.first, .retry)
        XCTAssertFalse(card(.scheduled, later, paired: true, setup: "permission_denied", here: false).actions.contains(.openSettings))
        XCTAssertFalse(card(.scheduled, later, paired: true, setup: "failed", here: false).actions.contains(.retry))
    }

    /// 本机改了还没传上去时，照实说旧提醒仍可能响，知道旧时间就写出来。
    func testOfflineChangeSaysTheOldReminderMayStillRing() {
        let later = date(12, 22, 17, 30)
        let known = card(.scheduled, later, paired: true, pending: true, old: date(12, 22, 16, 30))
        XCTAssertEqual(known.note, "还没同步到服务器，其他设备上的旧提醒 16:30 仍可能会响。")
        XCTAssertEqual(known.relative, "新时间存在这台 Mac")
        XCTAssertTrue(card(.scheduled, later, paired: true, pending: true).note?.contains("仍可能会响") ?? false)
    }

    func testAmbiguousTimesBecomeChipsAndNextOccurrence() throws {
        var reminder = Reminder()
        reminder.ambiguousSource = "三点"
        reminder.ambiguousTimes = ["03:00", "15:00"]
        let card = ReminderPresentation.make(reminder: reminder, fallbackTimezone: "Asia/Taipei", paired: false,
                                             pendingSync: false, setupState: nil, now: date(12, 22, 14, 13))
        XCTAssertEqual(card.actions, [.pickTime("03:00"), .pickTime("15:00"), .add, .complete])
        XCTAssertEqual(card.prompt, "「三点」是几点？")
        let now = Date()
        let next = try XCTUnwrap(DetailView.next("15:00", now: now))
        XCTAssertGreaterThan(next, now)
        XCTAssertEqual(Calendar.current.component(.hour, from: next), 15)
    }

    func testHistoryLinesSplitIntoTwoColumns() {
        XCTAssertEqual(ReminderHistory.split("12 月 26 日 09:18 · 标为完成").time, "12 月 26 日 09:18")
        XCTAssertEqual(ReminderHistory.split("12 月 26 日 09:18 · 标为完成").text, "标为完成")
        XCTAssertEqual(ReminderHistory.split("旧记录").text, "旧记录")
    }

    func testSunArcCoversDayAndNightAndSnapsToFiveMinutes() {
        for hour in [5.5, 9, 16.5, 18.75, 19, 21, 0, 4] {
            let x = SunArc.position(hour, width: 380).x
            XCTAssertEqual(SunArc.hour(atX: x, width: 380, current: hour), hour, accuracy: 1.0 / 6, "\(hour)")
        }
        // 拖过右端换到另一段
        XCTAssertEqual(SunArc.hour(atX: 380, width: 380, current: 17), 19)
        XCTAssertEqual(SunArc.hour(atX: 0, width: 380, current: 22), 18 + 11.0 / 12)
        let value = SunArc.hour(atX: 101, width: 380, current: 12) * 60
        XCTAssertEqual(value.truncatingRemainder(dividingBy: 5), 0, accuracy: 0.001)
    }

    /// 拖日头时静态海景不重画：日夜两层各只认宽度。
    @MainActor
    func testDialSeaIsNotRedrawnWhenOnlyTheTimeChanges() {
        let cache = SeaCache()
        for _ in 0..<5 {
            _ = cache.layers(for: SeaConfig(width: 380, height: 172, scale: 0.66, anchor: 380, fullHeight: 180,
                                            night: 1, showsSun: false, showsSky: false), displayScale: 2)
        }
        XCTAssertEqual(cache.renderCount, 1)
    }

    func testMonthGridAndPickedTimeStaysInFuture() {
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
        // 键入的钟点已经过了，算明天的这个钟点；没过就原样
        XCTAssertEqual(ReminderPick.typed(date(12, 22, 9, 45), now: now, calendar: calendar), date(12, 23, 9, 45))
        XCTAssertEqual(ReminderPick.typed(date(12, 23, 9, 45), now: now, calendar: calendar), date(12, 23, 9, 45))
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
