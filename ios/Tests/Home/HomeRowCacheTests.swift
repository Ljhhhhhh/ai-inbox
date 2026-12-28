import XCTest
@testable import Fubiao

/// 带缓存的列表必须和每次全部重算的列表一模一样。
final class HomeRowCacheTests: XCTestCase {
    private var seed: UInt64 = 20261227

    private func roll(_ sides: Int) -> Int {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Int((seed >> 33) % UInt64(sides))
    }

    private func item(_ id: UUID = UUID(), created: Date, now: Date) -> InboxItem {
        let kind = [InboxKind.article, .idea, .task, .note][roll(4)]
        let texts = ["一个想法\n第二行", "https://example.org/\(roll(9))", "提醒我交材料", "标题行\n" + String(repeating: "长文。", count: 50), ""]
        let remind = roll(4) == 0 ? now.addingTimeInterval(Double(roll(5_000) - 2_500) * 60) : nil
        var item = InboxItem(id: id, createdAt: created, kind: remind == nil ? kind : .task, text: texts[roll(texts.count)],
                             completedAt: roll(8) == 0 ? now : nil, reminderAt: remind,
                             reminderState: [LocalReminderState.none, .pending, .registered, .denied, .failed][roll(5)],
                             revision: 1)
        if roll(3) == 0 { item.title = "题目 \(roll(20))" }
        if roll(9) == 0 { item.taskStatus = ["paused", "dropped", "open"][roll(3)] }
        item.archived = roll(12) == 0
        return item
    }

    func testCachedListingsMatchRecomputingEverything() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        var now = HomeFixture.date(26, 23, 40)  // 走着走着会跨天
        var items = (0..<150).map { _ in item(created: now.addingTimeInterval(-Double(roll(40 * 24 * 60)) * 60), now: now) }
        let cache = HomeRowCache()
        let whole = HomeRowCache()  // 整页结果也记着的那条路
        var collapsed = false, showsSea = true
        for step in 0..<400 {
            switch roll(5) {
            case 0: items.insert(item(created: now, now: now), at: 0)
            case 1: if !items.isEmpty { items.remove(at: roll(items.count)) }
            case 2:  // 同一条内容改了
                if !items.isEmpty { let at = roll(items.count); items[at] = item(items[at].id, created: items[at].createdAt, now: now) }
            case 3: now = now.addingTimeInterval(Double(roll(9) == 0 ? 26 * 3_600 : roll(600)))
            default: break  // 什么都没变
            }
            if step == 300 { calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")! }
            let dates = HomeDates(now: now, calendar: calendar)
            let visible = items.filter { !$0.archived }
            // 折叠和海面偶尔才换，好让“输入没变”和“只换了一样”都走到。
            if roll(4) == 0 { collapsed.toggle() }
            if roll(6) == 0 { showsSea.toggle() }
            let sea = showsSea ? HomeList.headline(visible, dates: dates).itemID : nil
            let fresh = HomeTab.allCases.map {
                HomeList.listing(visible, tab: $0, dates: dates, seaID: sea, doneCollapsed: collapsed)
            }
            for tab in HomeTab.allCases {
                XCTAssertEqual(HomeList.listing(visible, tab: tab, dates: dates, seaID: sea, doneCollapsed: collapsed, cache: cache),
                               fresh[tab.rawValue], "第 \(step) 步 \(tab)")
            }
            for again in 1...2 {
                XCTAssertEqual(whole.listings(visible, dates: dates, seaID: sea, doneCollapsed: collapsed), fresh,
                               "第 \(step) 步第 \(again) 次整页")
            }
        }
    }
}
