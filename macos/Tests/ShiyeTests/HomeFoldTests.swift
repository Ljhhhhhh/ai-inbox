import AppKit
import SwiftUI
import XCTest
@testable import Shiye

final class HomeFoldTests: XCTestCase {
    func testScrollGeometryRunsOneToOneInBothDirections() {
        for sea: CGFloat in [164, 200, 272] {
            let travel = sea - Fold.barHeight
            let forward = (0...Int(travel)).map { Fold(y: CGFloat($0), sea: sea) }
            let backward = (0...Int(travel)).reversed().map { Fold(y: CGFloat($0), sea: sea) }
            XCTAssertEqual(forward, Array(backward.reversed()))
            for (index, fold) in forward.enumerated() {
                XCTAssertEqual(fold.paperTop, sea - CGFloat(index))
                XCTAssertFalse(fold.seaTextInteractive && fold.barInteractive)
            }
            XCTAssertEqual(Fold(y: -10, sea: sea), forward.first)
            XCTAssertEqual(Fold(y: 90_000, sea: sea), forward.last)
            XCTAssertEqual(Fold(y: travel - 40, sea: sea).paperRadius, 22)
            XCTAssertEqual(Fold(y: travel - 20, sea: sea).paperRadius, 11)
            XCTAssertEqual(Fold(y: travel - 1, sea: sea).paperRadius, 0.55, accuracy: 0.001)
            XCTAssertEqual(forward.last?.paperRadius, 0)
            XCTAssertEqual(forward.last?.barOpacity, 1)
            XCTAssertEqual(forward.last?.barInteractive, true)
            XCTAssertEqual(Fold(y: travel * 0.6, sea: sea).seaTextOpacity, 0, accuracy: 0.001)
            XCTAssertEqual(Fold(y: travel * 0.72, sea: sea).barInteractive, false)
        }
    }

    @MainActor
    func testNativeTitleHitAndReturnFromShortAndLongDistances() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-fold-\(UUID().wire)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = AccountSession(rootDirectory: directory, isolated: true)
        let store = session.store
        let controller = NSHostingController(rootView: MainView(session: session, store: store, draft: session.captureDraft,
            voice: session.voice, capture: {}, tryPanel: {}, saveShortcut: { _, _, _ in }))
        controller.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 780),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1280, height: 780))
        defer { window.contentViewController = nil }
        let host = controller.view
        XCTAssertTrue(store.transaction { $0.entries = Fixtures.board("many") })

        func layout() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
        }
        func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            (view as? T) ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first
        }
        func hitTitle() -> NSView? {
            let y = host.isFlipped ? 26 : host.bounds.maxY - 26
            return host.hitTest(host.convert(NSPoint(x: 140, y: y), to: host.superview))
        }
        try await layout()
        let outline = try XCTUnwrap(find(NSOutlineView.self, in: host))
        let scroll = try XCTUnwrap(outline.enclosingScrollView)
        let clip = scroll.contentView
        let bridge = try XCTUnwrap(find(ListFoldProbe.ProbeView.self, in: host))
        let fold = try XCTUnwrap(bridge.fold)
        let initialY = clip.bounds.minY
        let initialSeaRow = outline.convert(outline.rect(ofRow: 0), to: host)
        let firstItemIndex = outline.numberOfRows - ListRow.make(store.listSections()).count - 1
        let initialFirstItem = outline.convert(outline.rect(ofRow: firstItemIndex), to: host)
        XCTAssertGreaterThan(outline.numberOfRows, 2_000)
        XCTAssertTrue(hitTitle() is HeaderDragRegion.DragView)

        func scrollTo(_ y: CGFloat) {
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
            scroll.reflectScrolledClipView(clip)
        }

        scrollTo(initialY + 300)
        try await layout()
        XCTAssertTrue(fold.geometry.barInteractive)
        let title = try XCTUnwrap(hitTitle() as? FoldedTitleButton.TitleButton)
        XCTAssertTrue(title.sendAction(title.action, to: title.target))
        XCTAssertEqual(clip.bounds.minY, initialY + 300, accuracy: 1)
        try await Task.sleep(for: .milliseconds(55))
        XCTAssertGreaterThan(clip.bounds.minY, initialY)
        XCTAssertLessThan(clip.bounds.minY, initialY + 300)

        // 反向滚动再回顶，旧的逐帧任务不会把用户拉回去。
        scrollTo(initialY + 340)
        try await Task.sleep(for: .milliseconds(280))
        XCTAssertEqual(clip.bounds.minY, initialY + 340, accuracy: 1)
        fold.returnToTop()
        try await Task.sleep(for: .milliseconds(320))
        XCTAssertEqual(clip.bounds.minY, initialY, accuracy: 1)
        XCTAssertEqual(outline.convert(outline.rect(ofRow: 0), to: host), initialSeaRow)
        XCTAssertEqual(outline.convert(outline.rect(ofRow: firstItemIndex), to: host), initialFirstItem)
        XCTAssertTrue(hitTitle() is HeaderDragRegion.DragView)

        fold.scrollToEdge(bottom: true)
        XCTAssertGreaterThan(clip.bounds.minY - initialY, Fold.returnDistance)
        XCTAssertTrue(outline.visibleRect.contains(outline.rect(ofRow: outline.numberOfRows - 2)))
        fold.returnToTop()
        XCTAssertEqual(clip.bounds.minY, initialY, accuracy: 1)
        try await layout()

        scrollTo(initialY + 300)
        fold.returnToTop()
        fold.setReduceMotion(true)
        XCTAssertEqual(clip.bounds.minY, initialY, accuracy: 1)
        scrollTo(initialY + 300)
        fold.returnToTop()
        XCTAssertEqual(clip.bounds.minY, initialY, accuracy: 1)
        fold.setReduceMotion(false)
        XCTAssertFalse(window.isVisible)
    }

    func testSplitDefaultsAndDragLimits() {
        XCTAssertEqual(HomeSplit.standard(in: 960), 320)
        XCTAssertEqual(HomeSplit.standard(in: 1280), 352)
        XCTAssertEqual(HomeSplit.drag(from: 352, by: 27), 379)
        XCTAssertEqual(HomeSplit.drag(from: 352, by: 200), 430)
        XCTAssertEqual(HomeSplit.drag(from: 352, by: -200), 300)
    }

    @MainActor
    func testOnlyCurrentCaptureCanDipAndClearItsFlight() async throws {
        let first = Flight(captureCount: 1, entryId: UUID(), kind: .note, from: .zero)
        let second = Flight(captureCount: 2, entryId: UUID(), kind: .idea, from: .zero)
        var current: Flight? = first
        var dipped: [Int] = []
        var finished: [Int] = []

        func play(_ flight: Flight) -> Task<Void, Never> {
            Task {
                await flight.play(isCurrent: { current?.id == flight.id }, dip: { dipped.append(flight.captureCount) },
                                  finish: { finished.append(flight.captureCount); current = nil })
            }
        }

        let previous = play(first)
        try await Task.sleep(for: .milliseconds(30))
        current = second
        let latest = play(second)
        await previous.value
        await latest.value
        XCTAssertEqual(dipped, [2])
        XCTAssertEqual(finished, [2])

        current = second
        let cancelled = play(second)
        try await Task.sleep(for: .milliseconds(30))
        cancelled.cancel()
        await cancelled.value
        XCTAssertEqual(dipped, [2])
        XCTAssertEqual(finished, [2])
    }
}
