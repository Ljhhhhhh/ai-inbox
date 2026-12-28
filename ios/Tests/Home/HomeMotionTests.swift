import XCTest
@testable import Fubiao

final class SeaCollapseTests: XCTestCase {
    private func sea() -> SeaCollapse {
        var sea = SeaCollapse()
        sea.setMax(200)
        return sea
    }

    private func finish(_ sea: inout SeaCollapse) {
        for _ in 0..<600 where sea.advance(1.0 / 60) {}
    }

    func testReleaseBeforeOneThirdBouncesBack() {
        var sea = sea()
        XCTAssertFalse(sea.drag(40).committed)
        XCTAssertTrue(sea.release())
        finish(&sea)
        XCTAssertFalse(sea.collapsed)
        XCTAssertEqual(sea.offset, 0)
    }

    func testPassingOneThirdFinishesByItself() {
        var sea = sea()
        XCTAssertTrue(sea.drag(80).committed)
        finish(&sea)
        XCTAssertTrue(sea.collapsed)
        XCTAssertEqual(sea.offset, 200)
    }

    func testHeightChangeDuringAutoRunRetargets() {
        var sea = sea()
        _ = sea.drag(80)
        XCTAssertTrue(sea.animating)
        sea.setMax(120)
        finish(&sea)
        XCTAssertEqual(sea.offset, 120)
    }

    func testReducedMotionSnaps() {
        var sea = sea()
        sea.reducedMotion = true
        _ = sea.drag(80)
        XCTAssertFalse(sea.animating)
        XCTAssertEqual(sea.offset, 200)
    }

    func testPullSearchStartsOnlyWithOpenSeaAtListTop() {
        var collapsed = sea()
        collapsed.settle(collapsed: true)
        let first = SeaScrollSplit.apply(-300, velocity: 0, sea: &collapsed, list: 0, pull: 0, listMax: 500, canPull: true)
        XCTAssertEqual(first.pull, 0, "这一下先用来展开海景")

        var open = sea()
        let second = SeaScrollSplit.apply(-200, velocity: 0, sea: &open, list: 0, pull: 0, listMax: 500, canPull: true)
        XCTAssertEqual(second.pull, 200)
        XCTAssertTrue(PullSearch.ready(second.pull))
        XCTAssertFalse(PullSearch.ready(40))
    }
}

final class BuoyTests: XCTestCase {
    func testPressClassification() {
        XCTAssertEqual(SeaPress.classify(dx: 2, dy: 3, onBuoy: true), .undecided)
        XCTAssertEqual(SeaPress.classify(dx: 14, dy: 3, onBuoy: true), .grab)
        XCTAssertEqual(SeaPress.classify(dx: 3, dy: 14, onBuoy: true), .vertical)
    }

    func testBuoyComesToRestWithoutDrift() {
        var buoy = BuoyPhysics()
        buoy.drifts = false
        buoy.dip(side: 0.5)
        XCTAssertTrue(buoy.needsFrames)
        var seconds = 0
        while buoy.needsFrames && seconds < 60 {
            for _ in 0..<60 { buoy.advance(1.0 / 60) }
            seconds += 1
        }
        XCTAssertFalse(buoy.needsFrames, "低电量时晃完就停帧")
    }

    @MainActor
    func testDisplayLinkStopsWhenCoveredAndForReducedMotion() async throws {
        let driver = BuoyDriver()
        driver.configure(visible: true, reduceMotion: false, lowPower: false)
        let first = driver.frame
        for _ in 0..<10 where driver.frame == first {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertGreaterThan(driver.frame, first, "海面可见时显示链接应出帧")

        driver.configure(visible: false, reduceMotion: false, lowPower: false)
        let covered = driver.frame
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(driver.frame, covered, "面板遮住海面后停帧")

        driver.configure(visible: true, reduceMotion: false, lowPower: false)
        driver.configure(visible: true, reduceMotion: true, lowPower: false)
        let reduced = driver.frame
        driver.saved()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(driver.frame, reduced, "减少动态开启后不播放收录动画")
    }
}

final class SeaLayoutTests: XCTestCase {
    /// 常见机型的宽度和状态栏高度。
    private let phones: [(width: CGFloat, safeTop: CGFloat)] = [(375, 20), (375, 50), (402, 62), (440, 62)]
    /// 「今天没有要提醒的事」那一块的下沿：顶栏下 4，加日期和两行字。
    private let quietBottom: CGFloat = 56 + 88

    private func lighthouseTop(width: CGFloat, safeTop: CGFloat, rest: CGFloat, extra: CGFloat) -> (y: CGFloat, scale: CGFloat) {
        let height = SeaGeometry.height(paperTop: safeTop + rest, width: width) + extra
        let k = SeaGeometry.coastScale(height: height, width: width, clearTop: safeTop + 52)
        let s = width / 412
        let y = height - 390 * s + (SeaGeometry.coastAnchor.y - (SeaGeometry.coastAnchor.y - SeaGeometry.towerTopDesignY) * k) * s
        return (y, k)
    }

    func testQuietSeaKeepsLighthouseBelowTopBarAndWordsAboveHorizon() {
        for phone in phones {
            let rest = SeaLayout.rest(quiet: true, headlineBottom: quietBottom, width: phone.width)
            let top = lighthouseTop(width: phone.width, safeTop: phone.safeTop, rest: rest, extra: SeaLayout.quietExtra)
            XCTAssertGreaterThanOrEqual(top.y, phone.safeTop + 52 - 0.01, "\(phone)")
            XCTAssertGreaterThan(top.scale, 0.6, "\(phone)")
            let horizon = rest + SeaLayout.quietExtra - 64 * phone.width / 412
            XCTAssertLessThanOrEqual(quietBottom, horizon, "\(phone)")
            // 没事时海面仍然比有事时矮得多。
            XCTAssertLessThan(rest, SeaLayout.tall - 40, "\(phone)")
        }
    }

    func testTallSeaKeepsOriginalArtwork() {
        for phone in phones {
            let rest = SeaLayout.rest(quiet: false, headlineBottom: 220, width: phone.width)
            // 宽屏上画更高，纸面只多下移十几点。
            XCTAssertLessThan(rest - SeaLayout.tall, phone.width > 420 ? 16 : 1, "\(phone)")
            let top = lighthouseTop(width: phone.width, safeTop: phone.safeTop, rest: rest, extra: 0)
            XCTAssertEqual(top.scale, 1, accuracy: 0.001, "\(phone)")
        }
    }

    func testPaperMovesDownWhenHeadlineGrows() {
        XCTAssertEqual(SeaLayout.rest(quiet: false, headlineBottom: 320, width: 402), 334)
        XCTAssertGreaterThan(SeaLayout.rest(quiet: true, headlineBottom: 240, width: 402), 270)
    }

    func testBoatOnlySailsWhenNothingCoversItsMast() {
        XCTAssertTrue(SeaLayout.showsBoat(blank: true, justDone: false, headlineBottom: 150, rest: 255, width: 402))
        XCTAssertFalse(SeaLayout.showsBoat(blank: false, justDone: false, headlineBottom: 100, rest: 255, width: 402))
        XCTAssertTrue(SeaLayout.showsBoat(blank: false, justDone: true, headlineBottom: 150, rest: 255, width: 402))
        // 带「撤销完成」时文字块更高，帆船让开。
        XCTAssertFalse(SeaLayout.showsBoat(blank: false, justDone: true, headlineBottom: 204, rest: 255, width: 402))
    }

    /// Duo 内屏约 951×669 pt，系统在右侧占 84 pt。
    func testVeryWideSeaStopsGrowingAndKeepsTheLighthouseClear() {
        let width: CGFloat = 951, side: CGFloat = 84
        let scale = SeaGeometry.artWidth(width) / 412
        let left = SeaGeometry.artOrigin(width, side: side)
        XCTAssertEqual(left + SeaGeometry.artWidth(width), width - side)
        // 详情页 240 高、首页和选时间页更高，灯塔尖都在画面里。
        XCTAssertGreaterThan(240 - (390 - SeaGeometry.towerTopDesignY) * scale, 0)
        for quiet in [true, false] {
            let extra: CGFloat = quiet ? SeaLayout.quietExtra : 0
            let rest = SeaLayout.rest(quiet: quiet, headlineBottom: quietBottom, width: width)
            // 有事时原画大小；没事时的矮海面同手机一样把灯塔缩到顶栏下面。
            let shrunk = lighthouseScale(width: width, rest: rest, extra: extra)
            if quiet { XCTAssertGreaterThan(shrunk, 0.6) } else { XCTAssertEqual(shrunk, 1) }
        }
        // 帆船、浮标跟着画走，左右次序同手机；帆船不画时整只在屏幕左边外面。
        let boatRight = left + 153 * scale
        for quiet: CGFloat in [0, 1] {
            XCTAssertGreaterThan(BuoySpot.at(quiet: quiet, width: width, largeText: false, side: side).x, boatRight)
        }
        XCTAssertLessThan(boatRight + SeaLayout.boatHidden(width: width, side: side), 0)
        // 详情和选时间页固定左移 140，仍在左侧时间文字的右边。
        XCTAssertGreaterThan(left + 113 * scale - 140, width / 3)
    }

    func testPhonesAndOuterScreenKeepTheirArtwork() {
        for width: CGFloat in [375, 402, 440, 466] {
            XCTAssertEqual(SeaGeometry.artWidth(width), width)
            XCTAssertEqual(SeaGeometry.artOrigin(width, side: 60), 0)
            XCTAssertEqual(SeaGeometry.bleedDepth(30, width: width), 30 * 390 / 412)
            XCTAssertEqual(SeaLayout.boatHidden(width: width, side: 60), SeaLayout.boatAway * width / 412)
            XCTAssertEqual(BuoySpot.at(quiet: 0, width: width, largeText: false, side: 60).x, 226 * width / 347)
        }
    }

    private func lighthouseScale(width: CGFloat, rest: CGFloat, extra: CGFloat) -> CGFloat {
        let height = SeaGeometry.height(paperTop: rest, width: width) + extra
        return SeaGeometry.coastScale(height: height, width: width, clearTop: 52)
    }
}
