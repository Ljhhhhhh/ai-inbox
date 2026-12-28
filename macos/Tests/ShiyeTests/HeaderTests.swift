import SwiftUI
import XCTest
@testable import Shiye

final class HeaderTests: XCTestCase {
    func testSyncPillCollapsesOnlyBelow340() {
        XCTAssertTrue(HeaderMetrics.isCompact(paneWidth: 300))
        XCTAssertTrue(HeaderMetrics.isCompact(paneWidth: 339.5))
        XCTAssertFalse(HeaderMetrics.isCompact(paneWidth: 340))
        XCTAssertFalse(HeaderMetrics.isCompact(paneWidth: 430))
    }

    func testTitlebarDoubleClickFollowsSystemSetting() {
        XCTAssertEqual(TitlebarDoubleClick.resolve(action: "Minimize", legacyMiniaturize: false), .minimize)
        XCTAssertEqual(TitlebarDoubleClick.resolve(action: "Maximize", legacyMiniaturize: true), .zoom)
        XCTAssertEqual(TitlebarDoubleClick.resolve(action: "Fill", legacyMiniaturize: false), .zoom)
        XCTAssertEqual(TitlebarDoubleClick.resolve(action: "None", legacyMiniaturize: false), .none)
        XCTAssertEqual(TitlebarDoubleClick.resolve(action: nil, legacyMiniaturize: true), .minimize)
        XCTAssertEqual(TitlebarDoubleClick.resolve(action: nil, legacyMiniaturize: false), .zoom)
    }
}

/// 海面写什么、多高、快捷时间和撤销。
final class SeaHeadTests: XCTestCase {
    private var calendar: Calendar { TodoTime.calendar(TimeZone.current.identifier) }

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func todo(_ title: String, _ date: Date, status: Reminder.Status = .scheduled, created: Date? = nil) -> Entry {
        var entry = Entry(kind: .task, title: title, originalText: title)
        entry.reminder = Reminder(status: status, date: date, history: ["原来的记录"], id: UUID(), version: 3)
        entry.createdAt = created ?? at(1, 0)
        entry.version = 2
        return entry
    }

    private func first(_ head: SeaHead) -> String? {
        if case .due(let entry, _, _) = head { return entry.title }
        return nil
    }

    func testOverdueComesFirstThenTodayByTime() {
        let entries = [todo("晚上", at(22, 20)), todo("下午", at(22, 15)), todo("昨天", at(21, 9)),
                       todo("明天", at(23, 8)), todo("待确认", at(22, 9), status: .proposed)]
        let head = SeaPlan.head(entries, finished: nil, now: at(22, 14), calendar: calendar)
        guard case .due(let entry, let next, let more) = head else { return XCTFail("应该有到期的") }
        XCTAssertEqual(entry.title, "昨天")
        XCTAssertEqual(next?.title, "下午")
        XCTAssertEqual(more, 2)
        XCTAssertEqual(SeaPlan.dueLabel(entry.reminder!.date!, now: at(22, 14), calendar: calendar).text, "昨天到期")
        XCTAssertEqual(SeaPlan.dueLabel(at(19, 9), now: at(22, 14), calendar: calendar).text, "12 月 19 日到期")
        XCTAssertEqual(SeaPlan.dueLabel(at(22, 13), now: at(22, 14), calendar: calendar).text, "已到期")
        XCTAssertEqual(SeaPlan.dueLabel(at(22, 15), now: at(22, 14), calendar: calendar).text, "今天的提醒")
    }

    func testMidnightMovesTomorrowOntoTheSea() {
        let entries = [todo("零点半", at(23, 0, 30))]
        XCTAssertEqual(SeaPlan.head(entries, finished: nil, now: at(22, 23, 59), calendar: calendar), .quiet)
        XCTAssertEqual(first(SeaPlan.head(entries, finished: nil, now: at(23, 0, 0), calendar: calendar)), "零点半")
    }

    func testSameMinuteKeepsCaptureOrder() {
        let entries = [todo("后收的", at(22, 15), created: at(2, 0)), todo("先收的", at(22, 15), created: at(1, 0))]
        XCTAssertEqual(SeaPlan.due(entries, now: at(22, 14)).map(\.title), ["先收的", "后收的"])
        XCTAssertEqual(SeaPlan.due(entries.reversed(), now: at(22, 14)).map(\.title), ["先收的", "后收的"])
    }

    func testHeightsAndThresholds() {
        let due = SeaHead.due(first: todo("", at(22, 15)), next: nil, more: 0)
        XCTAssertEqual(SeaPlan.height(.quiet, window: 780), 164)
        XCTAssertEqual(SeaPlan.height(.quiet, window: 560), 164)
        for head in [due, .done] {
            XCTAssertEqual(SeaPlan.height(head, window: 680), 272)
            XCTAssertEqual(SeaPlan.height(head, window: 679), 200)
        }
        XCTAssertEqual(SeaPlan.scale(height: 164), 0.6, accuracy: 0.001)
        XCTAssertEqual(SeaPlan.scale(height: 200), 0.854, accuracy: 0.001)
        XCTAssertEqual(SeaPlan.scale(height: 272), 0.854, accuracy: 0.001)
    }

    func testQuickTimesNeverOfferThePast() {
        func titles(_ now: Date) -> [String] {
            let options = QuickTime.options(now: now, calendar: calendar)
            XCTAssertTrue(options.allSatisfy { $0.date > now })
            return options.map { "\($0.title) \($0.detail)" }
        }
        XCTAssertEqual(titles(at(22, 9)), ["一小时后 10:00", "今晚 20:00", "明早 09:00"])
        XCTAssertEqual(titles(at(22, 17, 50)), ["一小时后 18:50", "今晚 20:00", "明早 09:00"])
        XCTAssertEqual(titles(at(22, 20)), ["一小时后 21:00", "明早 09:00"])
        XCTAssertEqual(titles(at(22, 23, 30)), ["一小时后 明天 00:30", "明早 09:00"])
        // 过了零点，「明早」跟着换一天
        XCTAssertEqual(QuickTime.options(now: at(23, 0, 10), calendar: calendar).last?.date, at(24, 9))
    }

    func testReceiptSaysWhenInPlainWords() {
        XCTAssertEqual(QuickTime.phrase(at(22, 20), now: at(22, 9), calendar: calendar), "今晚 20:00")
        XCTAssertEqual(QuickTime.phrase(at(22, 10), now: at(22, 9), calendar: calendar), "今天 10:00")
        XCTAssertEqual(QuickTime.phrase(at(23, 9), now: at(22, 9), calendar: calendar), "明天 09:00")
        XCTAssertEqual(QuickTime.phrase(at(28, 14, 30), now: at(22, 9), calendar: calendar), "12 月 28 日 14:30")
    }

    func testSyncBadgeTellsTheTruth() {
        XCTAssertNil(SyncBadge.make(.synced, failed: 0, waiting: 0).label(compact: false))
        XCTAssertEqual(SyncBadge.make(.localOnly, failed: 0, waiting: 2).label(compact: false), "只在本机")
        XCTAssertEqual(SyncBadge.make(.pending(count: 5), failed: 0, waiting: 3).label(compact: false), "3 条待同步")
        XCTAssertEqual(SyncBadge.make(.attention(count: 1), failed: 0, waiting: 3), .waiting(3))
        XCTAssertEqual(SyncBadge.make(.attention(count: 1), failed: 0, waiting: 0), .attention(1))
        XCTAssertEqual(SyncBadge.make(.attention(count: 2), failed: 2, waiting: 3).label(compact: false), "2 条要处理")
        XCTAssertEqual(SyncBadge.make(.attention(count: 2), failed: 2, waiting: 3).label(compact: true), "2")
    }
}

@MainActor
final class ReminderUndoTests: XCTestCase {
    private var directory = FileManager.default.temporaryDirectory

    private func store(_ entries: [Entry]) throws -> Store {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-sea-\(UUID().wire)")
        let path = directory
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
            try? FileManager.default.removeItem(at: path)
        }
        let store = Store(directory: directory, isolated: true)
        XCTAssertTrue(store.transaction { $0.entries = entries })
        return store
    }

    private func todo(_ hours: Double, status: Reminder.Status = .scheduled) -> Entry {
        var entry = Entry(kind: .task, title: "回电话", originalText: "回电话")
        entry.reminder = Reminder(status: status, date: ReminderPick.minute(Date().addingTimeInterval(hours * 3600)),
                                  history: ["原来的记录"], id: UUID(), version: 3)
        entry.version = 2
        return entry
    }

    func testDoneShowsOnTheSeaAndUndoRestoresTheExactReminder() throws {
        let task = todo(-0.01)
        let store = try store([task])
        let receipt = try XCTUnwrap(store.changeReminder(task, .completed))
        XCTAssertEqual(store.entries[0].reminder?.status, .completed)
        XCTAssertEqual(receipt.message(), "做完了一条")
        XCTAssertEqual(SeaPlan.head(store.entries, finished: store.finishedReceipt, now: Date()), .done)
        // 第二天不再说「刚刚完成」
        XCTAssertEqual(SeaPlan.head(store.entries, finished: store.finishedReceipt,
                                    now: Date().addingTimeInterval(86_400)), .quiet)

        XCTAssertTrue(store.undoReminder(receipt))
        XCTAssertEqual(store.entries[0], task)
        XCTAssertTrue(store.library.intents.isEmpty, "还没发出的请求直接拿掉")
        XCTAssertNil(store.finishedReceipt)
        XCTAssertNil(store.reminderReceipt)
    }

    func testRetimeUndoBeforeSendingRestoresExactly() throws {
        let task = todo(2)
        let store = try store([task])
        let later = ReminderPick.minute(Date().addingTimeInterval(30 * 3600))
        let receipt = try XCTUnwrap(store.changeReminder(task, .scheduled, date: later))
        XCTAssertEqual(store.entries[0].reminder?.date, later)
        XCTAssertNil(store.finishedReceipt)
        XCTAssertTrue(store.undoReminder(receipt))
        XCTAssertEqual(store.entries[0], task)
        XCTAssertTrue(store.library.intents.isEmpty)
    }

    /// 请求已经发出：按契约补发「重新打开」，再排原来的提醒时间。
    func testUndoAfterSendingReopensAndSchedulesTheOldTime() throws {
        let task = todo(2)
        let store = try store([task])
        let receipt = try XCTUnwrap(store.changeReminder(task, .completed))
        XCTAssertTrue(store.transaction { $0.intents = [] })
        XCTAssertTrue(store.undoReminder(receipt))
        XCTAssertEqual(store.entries[0].reminder?.date, task.reminder?.date)
        XCTAssertEqual(store.entries[0].reminder?.status, .scheduled)
        XCTAssertEqual(store.library.intents.first?.wire?.path, "/items/\(task.id.wire)/task-status")
        let restore = try XCTUnwrap(store.library.intents.last)
        XCTAssertNil(restore.wire)
        XCTAssertNil(restore.previous?.reminder?.version, "版本号等重新打开的回执再填")
        XCTAssertEqual(restore.entry?.reminder?.date, task.reminder?.date)
    }

    func testUndoAfterSendingPutsAProposalBack() throws {
        let task = todo(2, status: .proposed)
        let store = try store([task])
        let receipt = try XCTUnwrap(store.changeReminder(task, .completed))
        XCTAssertTrue(store.transaction { $0.intents = [] })
        XCTAssertTrue(store.undoReminder(receipt))
        XCTAssertEqual(store.entries[0].reminder?.status, .proposed)
        XCTAssertEqual(store.entries[0].reminder?.date, task.reminder?.date)
        XCTAssertEqual(store.library.intents.map { $0.wire?.path }, ["/items/\(task.id.wire)/task-status"])
    }

    func testUndoLeavesALaterChangeAlone() throws {
        let task = todo(2)
        let store = try store([task])
        let receipt = try XCTUnwrap(store.changeReminder(task, .scheduled, date: Date().addingTimeInterval(7200 * 3)))
        store.setReminder(store.entries[0], status: .completed)
        XCTAssertFalse(store.undoReminder(receipt))
        XCTAssertEqual(store.entries[0].reminder?.status, .completed)
    }

    func testOlderReceiptCannotUndoWhenLaterEditReturnsToSameTime() throws {
        let task = todo(2)
        let store = try store([task])
        let time = ReminderPick.minute(Date().addingTimeInterval(4 * 3600))
        let receipt = try XCTUnwrap(store.changeReminder(task, .scheduled, date: time))
        store.setReminder(store.entries[0], status: .scheduled, date: time.addingTimeInterval(3600))
        store.setReminder(store.entries[0], status: .scheduled, date: time)
        let pending = store.library.intents
        XCTAssertFalse(store.undoReminder(receipt))
        XCTAssertEqual(store.entries[0].reminder?.date, time)
        XCTAssertEqual(store.library.intents, pending)
    }

    /// 写盘失败：没有回执，收下计数不动，也就没有任何动画。
    func testFailedWriteHasNoReceiptAndNoAnimationTrigger() throws {
        let task = todo(2)
        let store = try store([task])
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        XCTAssertNil(store.changeReminder(task, .completed))
        XCTAssertNil(store.reminderReceipt)
        XCTAssertNil(store.finishedReceipt)
        XCTAssertFalse(store.capture("写不进去", kind: nil, audioId: nil, thoughtful: false))
        XCTAssertEqual(store.captureCount, 0)
        XCTAssertNotNil(store.saveFailure)
        XCTAssertEqual(store.entries, [task])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        XCTAssertNotNil(store.changeReminder(task, .completed))
        XCTAssertNil(store.saveFailure)
    }
}
