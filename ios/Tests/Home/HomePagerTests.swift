#if os(iOS)
import XCTest
@testable import Fubiao

/// 分隔线和「哪几行要重配」原来是逐行去列表里找下一条，现在整页一次算好；结果要和原来一样。
@MainActor final class HomePagerTests: XCTestCase {
    func testDividersMatchLookingUpEachNeighbour() {
        var seed: UInt64 = 7
        func next(_ limit: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            return Int((seed >> 33) % UInt64(limit))
        }
        for round in 0..<2_000 {
            var order: [HomePager.EntryID] = (0..<next(12)).map { index in
                next(4) == 0 ? .header("第 \(index) 组") : .row(UUID())
            }
            if order.isEmpty && round % 2 == 0 { order = [.empty] }
            let divided = HomePager.followedByRow(order)
            for id in order {
                var expected = false  // 原来的写法
                if let at = order.firstIndex(of: id), at + 1 < order.count, case .row = order[at + 1] { expected = true }
                XCTAssertEqual(divided.contains(id), expected, "\(order)")
            }
            XCTAssertTrue(divided.isSubset(of: Set(order)))
        }
    }
}
#endif
