import AppKit
import SwiftUI
import XCTest
@testable import Shiye

final class CursorTests: XCTestCase {
    @MainActor
    func testPointerMapsEnabledAndDisabledToPointingHandAndOperationNotAllowed() {
        let root = VStack(spacing: 12) {
            Button("可用") {}
                .buttonStyle(.plain)
                .frame(width: 80, height: 30)
                .pointer(disabled: false)
            Button("禁用") {}
                .buttonStyle(.plain)
                .frame(width: 80, height: 30)
                .pointer(disabled: true)
            Button("被遮罩挂起") {}
                .buttonStyle(.plain)
                .frame(width: 80, height: 30)
                .pointer()
                .environment(\.cursorRectsSuspended, true)
        }

        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 160),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        window.resetCursorRects()

        let cursorViews = collectCursorViews(in: hosting)
        XCTAssertEqual(cursorViews.count, 3)

        let activeViews = cursorViews.filter { !$0.suspended }
        let suspendedViews = cursorViews.filter { $0.suspended }
        XCTAssertEqual(activeViews.count, 2)
        XCTAssertEqual(suspendedViews.count, 1)

        let enabledView = try? XCTUnwrap(activeViews.first { $0.activeCursor === NSCursor.pointingHand })
        let disabledView = try? XCTUnwrap(activeViews.first { $0.activeCursor === NSCursor.operationNotAllowed })
        let suspendedView = try? XCTUnwrap(suspendedViews.first)

        XCTAssertNotNil(enabledView)
        XCTAssertNotNil(disabledView)
        XCTAssertNotNil(suspendedView)

        // 验证窗口级几何仲裁：可用按钮命中 pointingHand、禁用按钮命中 operationNotAllowed、挂起按钮返回 nil
        if let enabledView {
            let pt = enabledView.convert(NSPoint(x: enabledView.bounds.midX, y: enabledView.bounds.midY), to: nil)
            XCTAssertTrue(WindowCursorManager.shared.resolvedCursor(at: pt, in: window) === NSCursor.pointingHand)
        }
        if let disabledView {
            let pt = disabledView.convert(NSPoint(x: disabledView.bounds.midX, y: disabledView.bounds.midY), to: nil)
            XCTAssertTrue(WindowCursorManager.shared.resolvedCursor(at: pt, in: window) === NSCursor.operationNotAllowed)
        }
        if let suspendedView {
            let pt = suspendedView.convert(NSPoint(x: suspendedView.bounds.midX, y: suspendedView.bounds.midY), to: nil)
            XCTAssertNil(WindowCursorManager.shared.resolvedCursor(at: pt, in: window))
        }
        // 空白处应返回 nil（由系统展示默认箭头或文本 I-beam）
        XCTAssertNil(WindowCursorManager.shared.resolvedCursor(at: NSPoint(x: 4, y: 4), in: window))

        // CursorNSView must never intercept clicks or drag gestures
        for view in cursorViews {
            XCTAssertNil(view.hitTest(NSPoint(x: 10, y: 10)))
        }
    }

    func testNoInvertedDisabledBeforePointerOrFlakyOnHoverCursorSet() throws {
        let sourcesDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/Shiye", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: sourcesDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }

        let invertedPattern = try NSRegularExpression(pattern: #"\.disabled\([^\n]+\)\s*(?:\n\s*)?\.pointer\("#)
        let hoverCursorPattern = try NSRegularExpression(pattern: #"NSCursor\.[A-Za-z0-9_]+\.set\(\)"#)

        var violations: [String] = []
        for file in files {
            let content = try String(contentsOf: file, encoding: .utf8)
            let range = NSRange(content.startIndex..., in: content)
            for match in invertedPattern.matches(in: content, range: range) {
                let line = content[..<Range(match.range, in: content)!.lowerBound].filter { $0 == "\n" }.count + 1
                violations.append("\(file.lastPathComponent):L\(line) — `.disabled(...)` 写在 `.pointer()` 之前，会导致禁用按钮读取到 isEnabled=true 而误显手型")
            }
            if file.lastPathComponent != "Design.swift" {
                for match in hoverCursorPattern.matches(in: content, range: range) {
                    let line = content[..<Range(match.range, in: content)!.lowerBound].filter { $0 == "\n" }.count + 1
                    violations.append("\(file.lastPathComponent):L\(line) — 业务视图禁止直接调用 `NSCursor.*.set()`，请统一使用 `.pointer()` / `.cursor(...)`")
                }
            }
        }
        XCTAssertTrue(violations.isEmpty, "检测到 macOS 光标规范违规：\n" + violations.joined(separator: "\n"))
    }

    @MainActor
    func testPaperScrollbarsForceOverlayStyleAndInstallPaperScroller() {
        let root = ScrollView {
            VStack(spacing: 12) {
                ForEach(0..<30, id: \.self) { i in
                    Text("条目 \(i)").frame(maxWidth: .infinity, minHeight: 36)
                }
            }
            .paperScrollbars()
        }
        .frame(width: 240, height: 200)

        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let scrollViews = collectScrollViews(in: hosting)
        XCTAssertFalse(scrollViews.isEmpty)
        for sv in scrollViews {
            XCTAssertEqual(sv.scrollerStyle, .overlay)
            XCTAssertTrue(sv.verticalScroller is PaperScroller)
            if let scroller = sv.verticalScroller as? PaperScroller {
                scroller.revealForInspection(expanded: true)
                scroller.displayIfNeeded()
            }
        }
    }

    @MainActor
    func testPaperScrollerAppearsImmediatelyWithReduceMotion() {
        let scroller = PaperScroller(frame: NSRect(x: 0, y: 0, width: 14, height: 200))
        scroller.isEnabled = true
        scroller.knobProportion = 0.2
        XCTAssertTrue(scroller.isScrollable)
        scroller.reduceMotion = true
        XCTAssertEqual(scroller.visualAlpha, 0)
        scroller.handleScrollOffsetChanged(20)
        XCTAssertEqual(scroller.visualAlpha, 1)
    }

    private func collectScrollViews(in view: NSView) -> [NSScrollView] {
        var found: [NSScrollView] = []
        if let sv = view as? NSScrollView { found.append(sv) }
        for child in view.subviews { found.append(contentsOf: collectScrollViews(in: child)) }
        return found
    }

    private func collectCursorViews(in view: NSView) -> [CursorNSView] {
        var found: [CursorNSView] = []
        if let cursorView = view as? CursorNSView { found.append(cursorView) }
        for child in view.subviews { found.append(contentsOf: collectCursorViews(in: child)) }
        return found
    }
}
