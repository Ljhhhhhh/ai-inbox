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

    func testBrandFollowsTrafficLightsAndMovesLeftInFullScreen() {
        XCTAssertEqual(HeaderMetrics.brandLeading(trafficLightsMaxX: 74, fullScreen: false), 90)
        XCTAssertEqual(HeaderMetrics.brandLeading(trafficLightsMaxX: 74, fullScreen: true), 16)
    }

    func testTitlebarDoubleClickFollowsSystemSetting() {
        XCTAssertEqual(TitlebarDoubleClick.resolve(action: "Minimize", legacyMiniaturize: false), .minimize)
        XCTAssertEqual(TitlebarDoubleClick.resolve(action: "Maximize", legacyMiniaturize: true), .zoom)
        XCTAssertEqual(TitlebarDoubleClick.resolve(action: "Fill", legacyMiniaturize: false), .zoom)
        XCTAssertEqual(TitlebarDoubleClick.resolve(action: "None", legacyMiniaturize: false), .none)
        XCTAssertEqual(TitlebarDoubleClick.resolve(action: nil, legacyMiniaturize: true), .minimize)
        XCTAssertEqual(TitlebarDoubleClick.resolve(action: nil, legacyMiniaturize: false), .zoom)
    }

    /// 卡片宽度从最小窗口（左栏 430）到上限 640：山影不进按钮区、不高过按钮行，暖日不压文字。
    func testReviewDecorNeverReachesTextOrButtons() {
        for width in stride(from: CGFloat(240), through: 640, by: 1) {
            for kind in [ReviewDecor.Kind.leadingActions, .fullContent, .noRoom] {
                let decor = ReviewDecor.plan(kind, cardWidth: width)
                if let hills = decor.hills {
                    XCTAssertGreaterThanOrEqual(width - hills.width, 170)
                    // 远山最高点在路径 y=6；按钮行 28 + 内边距 18 + 间距 12 = 58 以下没有文字。
                    XCTAssertLessThan(hills.height * 60 / 66, 58)
                } else {
                    XCTAssertTrue(decor.gradient)
                    XCTAssertFalse(decor.sun)
                }
                if decor.sun {
                    XCTAssertGreaterThanOrEqual(width, 520)
                    let sunLeftFromTrailing = DistantHills.sunCenter.width + DistantHills.sunRadius
                    XCTAssertGreaterThanOrEqual(18 + decor.textInset, sunLeftFromTrailing + 8)
                }
            }
        }
        XCTAssertTrue(ReviewDecor.plan(.noRoom, cardWidth: 640).gradient)
        XCTAssertTrue(ReviewDecor.plan(.leadingActions, cardWidth: 640).sun)
        XCTAssertFalse(ReviewDecor.plan(.leadingActions, cardWidth: 449).sun)
        XCTAssertNotNil(ReviewDecor.plan(.leadingActions, cardWidth: 449).hills)
    }
}
