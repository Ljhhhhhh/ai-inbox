import SwiftUI
import XCTest
@testable import Shiye

@MainActor
final class SeaTests: XCTestCase {
    // MARK: 物理。期望值是按安卓 BuoyBody.kt 的常数另外算的。

    private struct Peaks { var lowest = 0.0, highest = 0.0, right = 0.0, left = 0.0 }

    private func play(_ body: inout BuoyBody, seconds: Double, frame: Double = 1.0 / 60) -> Peaks {
        var peaks = Peaks()
        // 逐物理步读一次，峰值不会被帧率漏掉。
        for _ in 0..<Int(seconds / 0.004) {
            body.advance(0.004)
            peaks.lowest = max(peaks.lowest, body.y)
            peaks.highest = min(peaks.highest, body.y)
            peaks.right = max(peaks.right, body.angle)
            peaks.left = min(peaks.left, body.angle)
        }
        return peaks
    }

    func testDipDepth() {
        var body = BuoyBody()
        body.dip()
        let peaks = play(&body, seconds: 1)
        XCTAssertEqual(peaks.lowest, 18.08, accuracy: 0.05)
        XCTAssertEqual(peaks.highest, -9.18, accuracy: 0.05)
        XCTAssertEqual(peaks.right, 0, accuracy: 0.001)
    }

    func testDoneSwingsAbout13AndUndoAbout7() {
        var done = BuoyBody()
        done.done()
        XCTAssertEqual(play(&done, seconds: 2).right, 13.43, accuracy: 0.05)
        var undo = BuoyBody()
        undo.undone()
        XCTAssertEqual(play(&undo, seconds: 2).left, -7.01, accuracy: 0.05)
    }

    func testSettlesAndStopsAskingForFramesAfterIdle() {
        var body = BuoyBody()
        body.done()
        _ = play(&body, seconds: 10)
        XCTAssertEqual(body.angle, 0, accuracy: 0.1)
        XCTAssertEqual(body.y, 0, accuracy: 0.05)
        XCTAssertTrue(body.needsFrames, "30 秒内还在漂")
        _ = play(&body, seconds: 23)
        XCTAssertFalse(body.needsFrames)
        XCTAssertEqual(body.energy, 0)
        body.wake()
        XCTAssertTrue(body.needsFrames)
    }

    func testHugeAndOddTimeStepsStayFinite() {
        var body = BuoyBody()
        body.done()
        for step in [0, -5, 3600, 1e12, .infinity, 0.0001, 86_400] {
            body.advance(step)
        }
        for value in [body.drawX, body.drawY, body.drawAngle] { XCTAssertTrue(value.isFinite) }
        XCTAssertLessThanOrEqual(body.clockMs, 4 * 48, "一次最多补 48 毫秒")
    }

    func testFrameRateDoesNotChangeTheResult() {
        var a = BuoyBody(), b = BuoyBody()
        a.done()
        b.done()
        for _ in 0..<60 { a.advance(1.0 / 60) }
        for _ in 0..<125 { b.advance(0.008) }
        XCTAssertEqual(a.angle, b.angle, accuracy: 0.5)
    }

    func testDragFollowsWithRubberBandAndSwingsBack() {
        var body = BuoyBody()
        body.grab()
        body.drag(dx: 10_000, dy: -10_000)
        _ = play(&body, seconds: 2)
        XCTAssertEqual(body.x, 46, accuracy: 0.5)
        XCTAssertEqual(body.y, -34, accuracy: 0.5)
        body.release()
        _ = play(&body, seconds: 10)
        XCTAssertEqual(body.x, 0, accuracy: 0.05)
    }

    func testVoiceLevelLiftsTheBuoy() {
        var body = BuoyBody()
        body.recording = true
        body.volume = 1
        _ = play(&body, seconds: 5)
        XCTAssertEqual(body.y, -13, accuracy: 0.2)
    }

    // MARK: 什么时候出帧

    private final class Source: BuoyFrameSource {
        var alive = true
        var framesPerSecond: Float = 0
        let tick: (TimeInterval) -> Void
        init(_ tick: @escaping (TimeInterval) -> Void) { self.tick = tick }
        func invalidate() { alive = false }
    }

    @MainActor private final class Sources {
        var all: [Source] = []
        var alive: Int { all.filter { $0.alive }.count }
    }

    private func driver(_ sources: Sources) -> BuoyDriver {
        let driver = BuoyDriver()
        driver.makeSource = { tick in
            let source = Source(tick)
            sources.all.append(source)
            return source
        }
        driver.windowKey = true
        driver.windowVisible = true
        return driver
    }

    /// 按出帧源要的帧率走 `seconds` 秒，或走到停帧。返回相邻两帧画出来的最大变化。
    @discardableResult
    private func run(_ driver: BuoyDriver, _ sources: Sources, seconds: Double) -> (x: Double, y: Double, angle: Double) {
        var time = 0.0, last = driver.body
        var most = (x: 0.0, y: 0.0, angle: 0.0)
        while time < seconds, driver.isRunning, let source = sources.all.last {
            let frame = 1 / Double(source.framesPerSecond)
            source.tick(frame)
            time += frame
            let now = driver.body
            most = (max(most.x, abs(now.drawX - last.drawX)), max(most.y, abs(now.drawY - last.drawY)),
                    max(most.angle, abs(now.drawAngle - last.drawAngle)))
            last = now
        }
        return most
    }

    /// 漂到歪得明显的时刻：这时突然摆正一定看得出来。
    private func driftUntilTilted(_ driver: BuoyDriver, _ sources: Sources) {
        run(driver, sources, seconds: 3)
        for _ in 0..<600 where abs(driver.body.drawAngle) < 2.5 { sources.all.last?.tick(1.0 / 30) }
        XCTAssertGreaterThanOrEqual(abs(driver.body.drawAngle), 2.5)
    }

    /// 只有慢浪和收停时，30 帧的一帧最多变这么多（按波形的振幅和频率算的上限）。
    private func assertSmooth(_ most: (x: Double, y: Double, angle: Double), file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThan(most.x, 0.12, "x", file: file, line: line)
        XCTAssertLessThan(most.y, 0.25, "y", file: file, line: line)
        XCTAssertLessThan(most.angle, 0.45, "angle", file: file, line: line)
    }

    private func assertPose(_ a: BuoyBody, _ b: BuoyBody, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.drawX, b.drawX, file: file, line: line)
        XCTAssertEqual(a.drawY, b.drawY, file: file, line: line)
        XCTAssertEqual(a.drawAngle, b.drawAngle, file: file, line: line)
    }

    func testRunsWhileDriftingAndStopsAfterThirtySeconds() {
        let sources = Sources()
        let driver = driver(sources)
        XCTAssertTrue(driver.isRunning)
        XCTAssertEqual(sources.alive, 1)
        run(driver, sources, seconds: 34)
        XCTAssertFalse(driver.isRunning)
        XCTAssertEqual(sources.alive, 0)
        driver.wake()
        XCTAssertEqual(sources.alive, 1)
    }

    func testLosingKeyFadesOutWithoutJumpingThenReleasesTheSource() {
        let sources = Sources()
        let driver = driver(sources)
        driftUntilTilted(driver, sources)
        let before = driver.body
        driver.windowKey = false
        assertPose(before, driver.body)
        XCTAssertTrue(driver.isRunning)
        run(driver, sources, seconds: 0.5)
        XCTAssertTrue(driver.isRunning, "还在收")
        assertSmooth(run(driver, sources, seconds: 2))
        XCTAssertFalse(driver.isRunning)
        XCTAssertEqual(sources.alive, 0)
        XCTAssertEqual(driver.body.energy, 0)
        driver.wake()
        XCTAssertFalse(driver.isRunning, "不是主窗口时不重新漂")
    }

    func testRegainingKeyResumesFromTheCurrentPose() {
        for away in [0.6, 3.0] {
            let sources = Sources()
            let driver = driver(sources)
            driftUntilTilted(driver, sources)
            driver.windowKey = false
            assertSmooth(run(driver, sources, seconds: away))
            let before = driver.body
            driver.windowKey = true
            assertPose(before, driver.body)
            XCTAssertEqual(sources.alive, 1)
            assertSmooth(run(driver, sources, seconds: 3))
            XCTAssertGreaterThan(driver.body.energy, 0.9)
        }
    }

    func testAPlayingActionFinishesAfterKeyIsLost() {
        let sources = Sources()
        let driver = driver(sources)
        driver.dip()
        // 沉到底约在 0.15 秒，在半路上失去主窗口。
        run(driver, sources, seconds: 0.04)
        let sinking = driver.body.y
        driver.windowKey = false
        XCTAssertEqual(driver.body.y, sinking)
        run(driver, sources, seconds: 0.04)
        XCTAssertGreaterThan(driver.body.y, sinking, "接着往下沉")
        run(driver, sources, seconds: 8)
        XCTAssertEqual(sources.alive, 0)
    }

    func testEventsPlayInAVisibleWindowThatIsNotKey() {
        let sources = Sources()
        let driver = driver(sources)
        driver.windowKey = false
        run(driver, sources, seconds: 3)
        XCTAssertFalse(driver.isRunning)
        driver.done()
        XCTAssertTrue(driver.isRunning)
        run(driver, sources, seconds: 0.2)
        XCTAssertGreaterThan(driver.body.angle, 5)
        XCTAssertEqual(driver.body.energy, 0)
        run(driver, sources, seconds: 8)
        XCTAssertEqual(sources.alive, 0)
    }

    func testAWindowThatWasNeverKeyStaysStillUntilAnEvent() {
        let sources = Sources()
        let driver = BuoyDriver()
        driver.makeSource = { tick in
            sources.all.append(Source(tick))
            return sources.all.last
        }
        driver.windowVisible = true
        XCTAssertFalse(driver.isRunning)
        XCTAssertEqual(driver.body.drawAngle, 0)
        driver.dip()
        XCTAssertTrue(driver.isRunning)
    }

    func testLowPowerFadesOutAndStillPlaysEvents() {
        let sources = Sources()
        let driver = driver(sources)
        driftUntilTilted(driver, sources)
        let before = driver.body
        driver.lowPower = true
        assertPose(before, driver.body)
        XCTAssertTrue(driver.isRunning)
        assertSmooth(run(driver, sources, seconds: 2))
        XCTAssertEqual(sources.alive, 0)
        driver.done()
        XCTAssertTrue(driver.isRunning)
        run(driver, sources, seconds: 10)
        XCTAssertEqual(sources.alive, 0, "动作播完就停，远早于 30 秒")
        driver.lowPower = false
        XCTAssertTrue(driver.isRunning)
    }

    /// 被挡住、最小化、移出窗口都经由 `windowVisible`。
    func testStopsAtOnceWhenNotVisibleAndDropsEvents() {
        let sources = Sources()
        let driver = driver(sources)
        driver.dip()
        run(driver, sources, seconds: 0.1)
        driver.windowVisible = false
        XCTAssertEqual(sources.alive, 0)
        XCTAssertEqual(driver.body.y, 0)
        driver.done()
        driver.level = 0.5
        driver.wake()
        XCTAssertFalse(driver.isRunning)
        XCTAssertFalse(driver.body.needsFrames, "过后不补播")
        driver.windowVisible = true
        XCTAssertEqual(sources.alive, 1)
    }

    func testReduceMotionKeepsBuoyStill() {
        let sources = Sources()
        let driver = driver(sources)
        driftUntilTilted(driver, sources)
        driver.reduceMotion = true
        XCTAssertEqual(sources.alive, 0)
        driver.done()
        driver.dip()
        driver.grab()
        XCTAssertFalse(driver.isRunning)
        XCTAssertFalse(driver.grabbing)
        XCTAssertEqual(driver.body.drawY, 0)
        XCTAssertEqual(driver.body.drawAngle, 0)
    }

    func testLosingKeyReleasesADrag() {
        let sources = Sources()
        let driver = driver(sources)
        driver.grab()
        driver.drag(dx: 100, dy: -100)
        run(driver, sources, seconds: 1)
        let held = driver.body.x
        driver.windowKey = false
        XCTAssertFalse(driver.grabbing)
        XCTAssertFalse(driver.body.grabbed)
        XCTAssertEqual(driver.body.x, held)
        run(driver, sources, seconds: 10)
        XCTAssertEqual(driver.body.x, 0, accuracy: 0.05)
        XCTAssertEqual(sources.alive, 0)
    }

    func testThirtyFramesForDriftSixtyWhileSomethingActs() {
        let sources = Sources()
        let driver = driver(sources)
        XCTAssertEqual(sources.all.last?.framesPerSecond, 30)
        driver.dip()
        XCTAssertEqual(sources.all.last?.framesPerSecond, 60)
        run(driver, sources, seconds: 10)
        XCTAssertEqual(sources.all.last?.framesPerSecond, 30)
        driver.grab()
        XCTAssertEqual(sources.all.last?.framesPerSecond, 60)
        XCTAssertEqual(sources.all.count, 1, "换帧率不重建出帧源")
    }

    func testProbeReportsAnOffscreenWindowAsInvisibleAndStopsWhenRemoved() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let probe = SeaWindowProbe.ProbeView()
        let driver = BuoyDriver()
        probe.driver = driver
        window.contentView?.addSubview(probe)
        probe.connect()
        XCTAssertFalse(driver.windowKey)
        XCTAssertFalse(driver.windowVisible)
        XCTAssertFalse(driver.isRunning)
        driver.windowVisible = true
        driver.dip()
        XCTAssertTrue(driver.body.needsFrames)
        probe.removeFromSuperview()
        XCTAssertFalse(driver.windowVisible)
        XCTAssertFalse(driver.body.needsFrames)
        XCTAssertNil(driver.makeSource)
    }

    /// 真实视图层级里：浮标上是张开的手，点得到自己的拖拽视图（它不让窗口跟着走），别处不拦截。
    func testHostedSceneGivesBuoyAHandCursorAndItsOwnDragView() throws {
        let config = SeaConfig(width: 800, height: 272, buoy: .tall(anchor: 352))
        let host = NSHostingView(rootView: SeaScene(config: config, driver: BuoyDriver()))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 298),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        /// 左上原点的场景坐标换成窗口坐标。
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            host.convert(NSPoint(x: x, y: host.isFlipped ? y : host.bounds.height - y), to: nil)
        }
        let on = point(234, 272 - 19 - 24), off = point(600, 60)
        XCTAssertEqual(WindowCursorManager.shared.resolvedCursor(at: on, in: window), .openHand)
        XCTAssertNil(WindowCursorManager.shared.resolvedCursor(at: off, in: window))
        let hit = try XCTUnwrap(host.hitTest(host.superview!.convert(on, from: nil)))
        XCTAssertTrue(hit is BuoyHandle.HandleView, "\(type(of: hit))")
        XCTAssertFalse(hit.mouseDownCanMoveWindow)
        XCTAssertFalse(host.hitTest(host.superview!.convert(off, from: nil)) is BuoyHandle.HandleView)
        window.contentView = nil
    }

    // MARK: 静态层缓存

    func testStaticLayerIsReusedWhenOnlyMovingThingsChange() {
        let cache = SeaCache()
        var config = SeaConfig(width: 1280, height: 272, buoy: .tall(anchor: 352))
        XCTAssertNotNil(cache.layers(for: config, displayScale: 2))
        config.buoy = .quiet(anchor: 352)
        config.sunDrop = 26
        config.lampOn = true
        config.boat = 1150
        config.showsSun = false
        config.width = 1250
        _ = cache.layers(for: config, displayScale: 2)
        XCTAssertEqual(cache.renderCount, 1)
    }

    func testStaticLayerIsRedrawnOnSizeAnchorScaleNightSkyAndDisplay() {
        let cache = SeaCache()
        var config = SeaConfig(width: 960, height: 200)
        var display: CGFloat = 2
        var expected = 0
        func check(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
            _ = cache.layers(for: config, displayScale: display)
            expected += 1
            XCTAssertEqual(cache.renderCount, expected, what, file: file, line: line)
        }
        check("first")
        config.width = 1600; check("width")
        config.height = 272; check("height")
        config.fullHeight = 500; check("full height")
        config.anchor = 430; check("anchor")
        config.scale = 0.6; check("scale")
        config.night = 1; check("night")
        config.sky = .golden; check("sky")
        display = 1; check("display scale")
    }

    func testImagesMatchScreenScaleAndCoverTheWindow() throws {
        let layers = try XCTUnwrap(SeaCache().layers(for: SeaConfig(width: 2560, height: 272), displayScale: 2))
        for image in [layers.back, layers.front] {
            XCTAssertEqual(image.width, 5120)
            XCTAssertEqual(image.height, 596)
        }
    }

    // MARK: 路径

    func testGeneratedPathsMatchKotlinSource() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../").standardized
        let kotlin = try String(contentsOf: root.appendingPathComponent(
            "android/app/src/main/java/app/fubiao/mobile/sunset/SeaPaths.kt"), encoding: .utf8)
        let shapes = [SeaPaths.clouds, SeaPaths.terns, SeaPaths.farHills, SeaPaths.ripples, SeaPaths.glints,
                      SeaPaths.headland, SeaPaths.tower, SeaPaths.trees, SeaPaths.boat, SeaPaths.stars].joined()
        XCTAssertEqual(shapes.count, kotlin.components(separatedBy: "SeaShape(\"").count - 1)
        for shape in shapes {
            XCTAssertTrue(kotlin.contains("\"\(shape.d)\""))
            XCTAssertFalse(SVGPath.path(shape.d).isEmpty, shape.d)
        }
    }

    // MARK: 天色

    func testSkyBoundaries() {
        XCTAssertEqual(SeaTimeSky.at(hour: 0).sky, .night)
        XCTAssertEqual(SeaTimeSky.at(hour: 4.74).sky, .night)
        XCTAssertEqual(SeaTimeSky.at(hour: 4.75).sky, .night)
        XCTAssertTrue(SeaTimeSky.at(hour: 5.49).isMoon)
        XCTAssertEqual(SeaTimeSky.at(hour: 5.5).sky, .golden)
        XCTAssertFalse(SeaTimeSky.at(hour: 5.5).isMoon)
        XCTAssertEqual(SeaTimeSky.at(hour: 6.5).sky, .day)
        XCTAssertEqual(SeaTimeSky.at(hour: 16.99).sky, .day)
        XCTAssertEqual(SeaTimeSky.at(hour: 17).sky, .day)
        XCTAssertEqual(SeaTimeSky.at(hour: 18.25).sky, .early)
        XCTAssertEqual(SeaTimeSky.at(hour: 19).sky, .deep)
        XCTAssertTrue(SeaTimeSky.at(hour: 19).isMoon)
        XCTAssertFalse(SeaTimeSky.at(hour: 18.99).isMoon)
        XCTAssertEqual(SeaTimeSky.at(hour: 19.75).sky, .night)
        XCTAssertEqual(SeaTimeSky.at(hour: 24), SeaTimeSky.at(hour: 0))
        XCTAssertEqual(SeaTimeSky.at(hour: -1), SeaTimeSky.at(hour: 23))
    }

    func testSkyFromDateUsesTheGivenTimeZone() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 21, minute: 0))!
        XCTAssertTrue(SeaTimeSky.at(date, calendar: calendar).isMoon)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(SeaTimeSky.at(date, calendar: calendar).sky, .day)
    }

    func testTitleColourStaysReadableAllDay() {
        XCTAssertFalse(SeaTimeSky.at(hour: 12).needsLightText)
        XCTAssertTrue(SeaTimeSky.at(hour: 22).needsLightText)
    }
}
