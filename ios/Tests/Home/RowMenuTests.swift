import XCTest
@testable import Fubiao

/// 长按菜单按记录的状态给项。
final class RowMenuTests: XCTestCase {
    private func actions(_ item: InboxItem, archived: Bool = false, canRetry: Bool = true) -> [RowAction] {
        RowAction.available(for: item, archived: archived, canRetry: canRetry)
    }

    func testTodoWithAndWithoutReminder() {
        let timed = HomeFixture.item("交房租", kind: .task, remind: HomeFixture.date(29, 9))
        XCTAssertEqual(actions(timed), [.done, .time, .cancelReminder, .archive(true), .share, .delete])
        let untimed = HomeFixture.item("买灯泡", kind: .task)
        XCTAssertEqual(actions(untimed), [.done, .time, .toIdea, .archive(true), .share, .delete])
        XCTAssertEqual(RowAction.time.title(for: untimed), "定个提醒时间")
        XCTAssertEqual(RowAction.time.title(for: timed), "改时间")
    }

    func testIdeaDoneAndArchived() {
        XCTAssertEqual(actions(HomeFixture.item("一个想法")), [.toTask, .archive(true), .share, .delete])
        let done = HomeFixture.item("交房租", kind: .task, done: HomeFixture.now)
        XCTAssertEqual(actions(done, archived: true), [.archive(false), .share, .delete])
        XCTAssertEqual(actions(HomeFixture.item("一篇文章", kind: .article)), [.archive(true), .share, .delete])
    }

    func testRetryOnlyAfterFailureAndWhenConnected() {
        var item = HomeFixture.item("一段话")
        item.activity = InboxActivity(text: "正在提炼")
        XCTAssertFalse(actions(item).contains(.retry))
        item.activity = InboxActivity(text: "没处理成，点开看看", running: false, retryStage: "analyze")
        XCTAssertTrue(actions(item).contains(.retry))
        XCTAssertFalse(actions(item, canRetry: false).contains(.retry))
        item.activity = nil
        item.transcript = InboxTranscript(state: .failed, text: nil, message: nil)
        XCTAssertTrue(actions(item).contains(.retry))
    }

    func testPlacementBelowAndAutoFlipAbove() {
        let viewport = CGSize(width: 393, height: 852)
        let below = RowMenuPlacement.compute(
            anchor: CGRect(x: 0, y: 300, width: 393, height: 74),
            viewport: viewport, safeTop: 59, safeBottom: 34,
            cardHeight: 74, menuHeight: 240, menuWidth: 280
        )
        XCTAssertFalse(below.flipped)
        XCTAssertEqual(below.cardY, 300)
        XCTAssertEqual(below.menuY, 384)

        let flipped = RowMenuPlacement.compute(
            anchor: CGRect(x: 0, y: 690, width: 393, height: 74),
            viewport: viewport, safeTop: 59, safeBottom: 34,
            cardHeight: 74, menuHeight: 240, menuWidth: 280
        )
        XCTAssertTrue(flipped.flipped)
        XCTAssertLessThan(flipped.menuY, flipped.cardY)
        XCTAssertGreaterThanOrEqual(flipped.menuY, 71)
        XCTAssertLessThanOrEqual(flipped.cardY + 74, 852 - 34 - 14)

        let centered = RowMenuPlacement.compute(
            anchor: nil,
            viewport: viewport, safeTop: 59, safeBottom: 34,
            cardHeight: 74, menuHeight: 240, menuWidth: 280
        )
        XCTAssertFalse(centered.flipped)
        XCTAssertEqual(centered.startCardY, centered.cardY)
        XCTAssertGreaterThanOrEqual(centered.cardY, 71)
    }
}
