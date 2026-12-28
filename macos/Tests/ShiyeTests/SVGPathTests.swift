import SwiftUI
import XCTest
@testable import Shiye

final class SVGPathTests: XCTestCase {
    private func assertBox(_ data: String, _ box: CGRect, line: UInt = #line) {
        let got = SVGPath.path(data).boundingRect
        for (a, b) in [(got.minX, box.minX), (got.minY, box.minY), (got.width, box.width), (got.height, box.height)] {
            XCTAssertEqual(a, b, accuracy: 0.05, data, line: line)
        }
    }

    func testLinesAndRelativeCommands() {
        assertBox("M4 5h16v4H4zM5.500 9v9", CGRect(x: 4, y: 5, width: 16, height: 13))
        assertBox("M10 10l5 5-3-9", CGRect(x: 10, y: 6, width: 5, height: 9))
    }

    func testArcWithPackedFlags() {
        // 整圆由两段半圆拼成，标志位和坐标连写。
        assertBox("M4 12a8 8 0 0116 0a8 8 0 01-16 0", CGRect(x: 4, y: 4, width: 16, height: 16))
        // 大弧和小弧、两种方向。
        assertBox("M12 4a8 8 0 010 16z", CGRect(x: 12, y: 4, width: 8, height: 16))
        assertBox("M12 4a8 8 0 000 16z", CGRect(x: 4, y: 4, width: 8, height: 16))
        // 半径不够时按规范放大。
        assertBox("M0 0A1 1 0 0110 0", CGRect(x: 0, y: -5, width: 10, height: 5))
    }

    func testSmoothCurvesMirrorTheLastControl() {
        let short = SVGPath.path("M224 640Q320 612 416 640T608 640")
        let long = SVGPath.path("M224 640Q320 612 416 640Q512 668 608 640")
        XCTAssertEqual(short, long)
        XCTAssertEqual(SVGPath.path("M0 0C0 5 5 5 5 0S10-5 10 0"), SVGPath.path("M0 0C0 5 5 5 5 0C5 -5 10 -5 10 0"))
    }

    func testBrokenInputKeepsWhatWasParsed() {
        assertBox("M0 0L10 10L20", CGRect(x: 0, y: 0, width: 10, height: 10))
        XCTAssertTrue(SVGPath.path("").isEmpty)
        XCTAssertTrue(SVGPath.path("12 12").isEmpty)
    }
}
