import AppKit
import XCTest
@testable import Shiye

@MainActor
final class HomeBuoyTests: XCTestCase {
    private let rates = [30, 60, 120]

    func testConstantSpeedDragAndReturnAtThreeRefreshRates() {
        var lastReturn: [Double]?
        for hz in rates {
            var body = BuoyBody()
            let frame = 1 / Double(hz)
            body.grab(at: 0)
            for tick in 1...(hz / 5) {
                let time = Double(tick) / Double(hz)
                body.drag(dx: 100 * time, dy: 0, at: time)
                XCTAssertEqual(body.x, 100 * time, accuracy: 0.001, "\(hz) Hz, before display tick")
                body.advance(frame)
            }
            XCTAssertEqual(body.clockMs, 200)
            body.release(at: 0.2)
            var track: [Double] = []
            for _ in 0..<250 {
                body.advance(0.004)
                track.append(body.x)
            }
            XCTAssertGreaterThan(track.max()!, 20.5, "The buoy carries some of the gesture's momentum")
            XCTAssertLessThan(track.max()!, 22, "Release stays within two points of the held position")
            XCTAssertGreaterThan(track.min()!, -0.5)
            XCTAssertLessThan(track.lastIndex { abs($0) > 0.5 }!, 150, "Within half a point by 600 ms")
            if let lastReturn {
                for (x, previous) in zip(track, lastReturn) { XCTAssertEqual(x, previous, accuracy: 0.002) }
            }
            lastReturn = track
        }
    }

    func testRubberBandGraduallyResistsAndKeepsAsymmetricReach() {
        var body = BuoyBody()
        body.grab()
        for (sign, limit) in [(1.0, BuoyBody.reachRight), (-1.0, BuoyBody.reachLeft)] {
            var gains: [Double] = []
            var previous = 0.0
            for i in 1...6 {
                body.drag(dx: sign * Double(i) * limit / 4, dy: 0)
                gains.append(sign * (body.x - previous))
                previous = body.x
            }
            XCTAssertEqual(gains[0], limit / 4, accuracy: 0.001)
            XCTAssertEqual(gains[1], gains[0], accuracy: 0.001)
            for (next, prior) in zip(gains.dropFirst(2), gains.dropFirst()) {
                XCTAssertGreaterThan(next, 0)
                XCTAssertLessThan(next, prior)
            }
            XCTAssertLessThan(abs(previous), limit)
        }
        body.drag(dx: 10_000, dy: -10_000)
        XCTAssertEqual(body.x, BuoyBody.reachRight, accuracy: 0.1)
        XCTAssertEqual(body.y, -BuoyBody.reachUp, accuracy: 0.1)
        body.drag(dx: -10_000, dy: 10_000)
        XCTAssertEqual(body.x, -BuoyBody.reachLeft, accuracy: 0.1)
        XCTAssertEqual(body.y, BuoyBody.reachDown, accuracy: 0.1)
    }

    func testDroppedDisplayFramesKeepThePointerPositionAndBoundCatchUp() {
        var onTime = BuoyBody(), dropped = BuoyBody()
        onTime.grab(at: 0)
        dropped.grab(at: 0)
        for tick in 1...24 {
            let time = Double(tick) / 120
            let dx = time * 100, dy = time * -60
            onTime.drag(dx: dx, dy: dy, at: time)
            dropped.drag(dx: dx, dy: dy, at: time)
            onTime.advance(1.0 / 120)
            // The display stalls for 167 ms while the input stream keeps arriving independently.
            if tick % 20 == 0 { dropped.advance(20.0 / 120) }
            XCTAssertEqual(dropped.x, onTime.x)
            XCTAssertEqual(dropped.y, onTime.y)
        }
        XCTAssertEqual(onTime.clockMs, 200)
        XCTAssertEqual(dropped.clockMs, 48)
        onTime.release(at: 0.2)
        dropped.release(at: 0.2)
        for _ in 0..<50 {
            onTime.advance(0.004)
            dropped.advance(0.004)
            XCTAssertEqual(onTime.x, dropped.x, accuracy: 0.001)
            XCTAssertEqual(onTime.y, dropped.y, accuracy: 0.001)
        }
    }

    func testRegrabFreezesTheRenderedPoseAndStartsTheNextDragThere() {
        var body = BuoyBody()
        body.grab(at: 0)
        body.drag(dx: 28, dy: -20, at: 0.13)
        body.advance(0.02)
        body.release(at: 0.13)
        for _ in 0..<4 { body.advance(1.0 / 60) }
        let held = body
        body.grab(at: 0.20)
        body.drag(dx: 0, dy: 0, at: 0.20)
        for _ in 0..<12 { body.advance(1.0 / 120) }
        XCTAssertEqual(body.drawX, held.drawX)
        XCTAssertEqual(body.drawY, held.drawY)
        XCTAssertEqual(body.drawAngle, held.drawAngle)
        body.drag(dx: 3, dy: 2, at: 0.31)
        XCTAssertEqual(body.drawX, held.drawX + 3, accuracy: 0.001)
        XCTAssertEqual(body.drawY, held.drawY + 2, accuracy: 0.001)
    }

    func testQuickReverseFlickAndPauseAreReflectedInReleaseVelocity() {
        for hz in rates {
            var body = BuoyBody()
            let frame = 1 / Double(hz)
            body.grab(at: 0)
            for tick in 1...(hz / 6) {
                let time = Double(tick) / Double(hz)
                body.drag(dx: 90 * time, dy: 0, at: time)
                body.advance(frame)
            }
            let previous = body.x
            let end = 1.0 / 6 + frame
            body.drag(dx: 15 - 250 * frame, dy: 0, at: end)
            XCTAssertEqual(body.x, previous - 250 * frame, accuracy: 0.001)
            var cancelled = body, paused = body
            body.release(at: end)
            cancelled.release(at: end, carryingVelocity: false)
            paused.release(at: end + 0.2)
            body.advance(0.004)
            cancelled.advance(0.004)
            paused.advance(0.004)
            XCTAssertLessThan(body.x, cancelled.x, "Recent velocity points left even though the buoy is right of center")
            XCTAssertEqual(paused.x, cancelled.x)
        }

        var flick = BuoyBody()
        flick.grab(at: 0)
        flick.drag(dx: 14, dy: -14, at: 0.025)
        flick.release(at: 0.025)
        flick.advance(0.004)
        let continued = hypot(flick.x - 14, flick.y + 14)
        XCTAssertGreaterThan(continued, 0.3)
        XCTAssertLessThanOrEqual(continued, 120 * 0.004)
    }

    func testRipplesStartAtTheWaterContactAndStayWhereTheyStarted() throws {
        var body = BuoyBody()
        body.grab(at: 0)
        body.drag(dx: 16, dy: -21, at: 0.12)
        XCTAssertTrue(body.rings.allSatisfy { !$0.live })
        body.release(at: 0.25)
        while body.y < -9 && body.clockMs < 400 { body.advance(0.004) }
        let contact = try XCTUnwrap(body.rings.first { $0.live })
        XCTAssertEqual(body.rings.filter(\.live).count, 1)
        XCTAssertEqual(contact.born, body.clockMs)
        XCTAssertEqual(contact.x, body.drawX, accuracy: 0.6)
        for _ in 0..<180 { body.advance(0.004) }
        XCTAssertEqual(body.rings.filter(\.live).count, 1)
        XCTAssertEqual(body.rings.first { $0.live }?.x, contact.x)
        XCTAssertGreaterThan(abs(body.drawX - contact.x), 5)
    }

    func testDipKeepsTwoRipplesAndTheDelayedOneUsesItsOwnBirthPosition() {
        var body = BuoyBody()
        body.grab(at: 0)
        body.drag(dx: 18, dy: 0, at: 0.1)
        body.dip()
        XCTAssertEqual(body.rings[0].x, 18)
        XCTAssertEqual(body.rings[1].born - body.rings[0].born, 150)
        XCTAssertLessThan(body.clockMs, body.rings[1].born)
        body.drag(dx: -11, dy: 0, at: 0.2)
        for _ in 0..<38 { body.advance(0.004) }
        XCTAssertEqual(body.rings[1].x, -11)
    }

    func testWindowLossCancelsEvenAnUnmovedPressAndIgnoresLateMouseUp() throws {
        let driver = BuoyDriver()
        driver.windowVisible = true
        driver.windowKey = true
        let view = BuoyHandle.HandleView(frame: NSRect(x: 0, y: 0, width: 60, height: 68))
        view.driver = driver
        func event(_ type: NSEvent.EventType, x: Double, time: Double) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 30),
                                            modifierFlags: [], timestamp: time, windowNumber: 0,
                                            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }

        view.mouseDown(with: try event(.leftMouseDown, x: 25, time: 1))
        XCTAssertTrue(driver.grabbing)
        driver.windowKey = false
        view.mouseDragged(with: try event(.leftMouseDragged, x: 35, time: 1.05))
        view.mouseUp(with: try event(.leftMouseUp, x: 35, time: 1.10))
        XCTAssertFalse(driver.grabbing)
        XCTAssertEqual(driver.body.x, 0)
        XCTAssertTrue(driver.body.rings.allSatisfy { !$0.live })

        driver.windowKey = true
        view.mouseDown(with: try event(.leftMouseDown, x: 25, time: 2))
        view.mouseDragged(with: try event(.leftMouseDragged, x: 28, time: 2.02))
        XCTAssertEqual(driver.body.x, 3, "Even sub-threshold motion follows the pointer")
        view.mouseUp(with: try event(.leftMouseUp, x: 44, time: 2.04))
        XCTAssertFalse(driver.grabbing)
        XCTAssertEqual(driver.body.x, 19, "Apply the final coalesced movement")
        XCTAssertTrue(driver.body.rings.allSatisfy { !$0.live })
    }

    private final class Source: BuoyFrameSource {
        var framesPerSecond: Float = 0
        var stopped = false
        func invalidate() { stopped = true }
    }

    func testMissingMouseUpCancelsWithoutMomentumAndStopsFrames() {
        for hz in rates {
            let driver = BuoyDriver()
            driver.windowVisible = true
            let source = Source()
            driver.makeSource = { _ in source }
            var pressed = true
            driver.grab(at: 0, pressIsDown: { pressed })
            driver.drag(dx: 18, dy: 0, at: 0.18)
            let frame = 1 / Double(hz)
            pressed = false
            driver.tick(0.16)
            XCTAssertTrue(driver.grabbing, "Allow a pending AppKit mouseUp through even after a display stall")
            pressed = true
            driver.tick(frame)
            XCTAssertTrue(driver.grabbing)
            var cancelled = driver.body
            pressed = false
            var missing = 0.0
            while driver.grabbing && missing < 0.1 {
                missing += frame
                driver.tick(frame)
                if !driver.grabbing { cancelled.release(carryingVelocity: false) }
                cancelled.advance(frame)
            }
            XCTAssertFalse(driver.grabbing)
            XCTAssertEqual(driver.body.x, cancelled.x, accuracy: 0.001)
            XCTAssertTrue((0.039...0.068).contains(missing))

            for _ in 0..<(hz * 3) where driver.isRunning { driver.tick(frame) }
            XCTAssertTrue(source.stopped)
            XCTAssertFalse(driver.isRunning)
        }
    }

    func testReduceMotionDropsAnActivePressAndItsPendingFeedback() {
        let driver = BuoyDriver()
        driver.windowVisible = true
        let source = Source()
        driver.makeSource = { _ in source }
        driver.grab(at: 0)
        driver.drag(dx: 15, dy: -20, at: 0.1)
        driver.dip()
        driver.reduceMotion = true
        driver.tick(1.0 / 60)
        driver.release(at: 0.2)
        XCTAssertTrue(source.stopped)
        XCTAssertFalse(driver.grabbing)
        XCTAssertFalse(driver.isRunning)
        XCTAssertEqual(driver.body.drawX, 0)
        XCTAssertEqual(driver.body.drawY, 0)
        XCTAssertTrue(driver.body.rings.allSatisfy { !$0.live })
    }
}
