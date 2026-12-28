import AppKit
import SwiftUI
import XCTest
@testable import Shiye

final class DesignTests: XCTestCase {
    // MARK: 对比度

    private typealias RGB = (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)

    private func resolve(_ color: Color, _ name: NSAppearance.Name) throws -> RGB {
        var resolved: NSColor?
        try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
            resolved = NSColor(cgColor: NSColor(color).cgColor)?.usingColorSpace(.sRGB)
        }
        let c = try XCTUnwrap(resolved)
        return (c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent)
    }

    /// 底色按从下到上的顺序叠起来，半透明色也能算。
    private func ratio(_ text: Color, on grounds: [Color], _ name: NSAppearance.Name) throws -> CGFloat {
        func over(_ top: RGB, _ bottom: RGB) -> RGB {
            (top.r * top.a + bottom.r * (1 - top.a), top.g * top.a + bottom.g * (1 - top.a),
             top.b * top.a + bottom.b * (1 - top.a), 1)
        }
        func luminance(_ c: RGB) -> CGFloat {
            let p = [c.r, c.g, c.b].map { $0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * p[0] + 0.7152 * p[1] + 0.0722 * p[2]
        }
        var ground = try resolve(grounds[0], name)
        for layer in grounds.dropFirst() { ground = over(try resolve(layer, name), ground) }
        let a = luminance(over(try resolve(text, name), ground)), b = luminance(ground)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private func check(_ label: String, _ text: Color, _ grounds: [[Color]], atLeast: CGFloat = 4.5,
                       _ name: NSAppearance.Name, line: UInt = #line) throws {
        for (index, ground) in grounds.enumerated() {
            let value = try ratio(text, on: ground, name)
            XCTAssertGreaterThanOrEqual(value, atLeast, "\(name.rawValue) \(label) 底 #\(index)", line: line)
        }
    }

    func testTextContrastOnEverySurface() throws {
        typealias P = Palette
        let paper = [P.paper], raised = [P.raised], mint = [P.mint], field = [P.field]
        let warn = [P.warn], err = [P.err], tinted = [P.tintedMint]
        let hover = [P.paper, P.hover], press = [P.paper, P.press]
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            try check("ink", P.ink, [paper, raised, mint, field, warn, err, tinted, [P.chipHover]], name)
            try check("body", P.body, [paper, raised, mint, field, warn, err], name)
            try check("sub", P.sub, [paper, raised, mint, field, warn, err, hover, press], name)
            try check("hint", P.hint, [paper, raised, field, tinted], name)
            try check("teal", P.teal, [paper, raised, mint, field, [P.mintHover], tinted,
                                       [P.chipHover], hover, press], name)
            try check("按下的浅绿按钮", P.mintPressedInk, [[P.mintPressed]], name)
            try check("rust", P.rust, [paper, raised, mint, field, warn, err, hover, press], name)
            try check("onFill", P.onFill, [[P.fill], [P.fillHover], [P.fillPressed], [P.cancel],
                                           [P.fill, P.onFillKey], [P.fillHover, P.onFillKey],
                                           [P.fillPressed, P.onFillKey], [P.toast], [P.toastError]], name)
            try check("toastAction", P.toastAction, [[P.toast]], name)
            try check("good", P.good, [paper, raised], name)
            try check("fair", P.fair, [paper, raised], name)
            // 海面上的字压在天色上部，取 `lib.js` 里天色的前两段。
            let sky: [Color] = name == .aqua
                ? [Color(red: 0xD9 / 255, green: 0xF1 / 255, blue: 0xF5 / 255), Color(red: 0xEA / 255, green: 0xF4 / 255, blue: 0xEE / 255)]
                : [Color(red: 0x0A / 255, green: 0x23 / 255, blue: 0x3A / 255), Color(red: 0x1B / 255, green: 0x42 / 255, blue: 0x61 / 255)]
            for (label, text) in [("sky", P.sky), ("skyLink", P.skyLink), ("skyTeal", P.skyTeal), ("skyDue", P.skyDue)] {
                try check(label, text, sky.map { [$0] }, name)
            }
            // 只有海面按钮有悬停底。
            try check("skyLink 悬停", P.skyLink, sky.map { [$0, P.skyHover] }, name)
        }
    }

    func testGraphicContrast() throws {
        typealias P = Palette
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            for kind in Kind.allCases {
                try check("类型图标 \(kind)", P.kind(kind), [[P.kindTile(kind)], [P.paper]], atLeast: 3, name)
            }
            try check("到期图标", P.dueInk, [[P.dueTile]], atLeast: 3, name)
            try check("关着的开关和禁用图标", P.off, [[P.paper], [P.raised]], atLeast: 3, name)
            try check("开关圆点", .white, [[P.off], [P.fill]], atLeast: 3, name)
            try check("焦点环和小圆点", P.teal, [[P.paper], [P.raised], [P.field], [P.mint]], atLeast: 3, name)
            for (label, bar) in [("goodBar", P.goodBar), ("fairBar", P.fairBar), ("warnBar", P.warnBar)] {
                try check(label, bar, [[P.paper]], atLeast: 3, name)
            }
        }
    }

    // MARK: 字体

    private func runs(_ text: String, _ font: CTFont) -> [(String, String)] {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        return (CTLineGetGlyphRuns(line) as! [CTRun]).map { run in
            let used = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            let range = CTRunGetStringRange(run)
            return ((text as NSString).substring(with: NSRange(location: range.location, length: range.length)),
                    CTFontCopyPostScriptName(used) as String)
        }
    }

    func testDigitsUseInterAndEverythingElseFallsBack() {
        for weight in [Font.Weight.medium, .semibold, .bold] {
            let found = runs("12月26日 16:30 ab,", Typeface.font(14, weight))
            for (text, name) in found {
                let digits = text.allSatisfy { "0123456789:".contains($0) }
                XCTAssertEqual(name.hasPrefix("Inter"), digits, "\(weight) \(text) -> \(name)")
            }
            XCTAssertTrue(found.contains { $0.0.contains("月") && $0.1.contains("PingFang") }, "\(found)")
        }
    }

    func testRegularWeightIsPlainSystemFont() {
        for (text, name) in runs("12月26日 16:30 ab,", Typeface.font(14, .regular)) {
            XCTAssertFalse(name.hasPrefix("Inter"), "\(text) -> \(name)")
        }
    }

    func testFontsAreCachedBySizeAndWeight() {
        XCTAssertTrue(Typeface.font(14, .medium) === Typeface.font(14, .medium))
        XCTAssertFalse(Typeface.font(14, .medium) === Typeface.font(14, .semibold))
        XCTAssertFalse(Typeface.font(14, .medium) === Typeface.font(15, .medium))
    }

    func testMissingFontFilesFallBackToSystem() {
        XCTAssertNil(Typeface.descriptor("tide_num_medium", in: nil))
        XCTAssertNil(Typeface.descriptor("missing", in: Typeface.directory))
        XCTAssertFalse(runs("16:30", Typeface.font(14, .medium, digits: nil)).contains { $0.1.hasPrefix("Inter") })
    }

    @MainActor
    func testInterDoesNotChangeLineHeight() {
        for text in ["12月26日 16:30", "中文", "abc 123\n第二行 45"] {
            for size in [12.0, 13.5, 24, 44] {
                let ours = NSHostingView(rootView: Text(text).font(.ui(size))).fittingSize.height
                let system = NSHostingView(rootView: Text(text).font(.system(size: size))).fittingSize.height
                XCTAssertEqual(ours, system, "\(text) \(size)")
            }
        }
    }

    // MARK: 图标

    func testEveryIconParsesToNonEmptyPaths() {
        for icon in Icon.allCases {
            XCTAssertFalse(icon.parts.isEmpty, icon.rawValue)
            for part in icon.parts {
                XCTAssertFalse(part.path.isEmpty, icon.rawValue)
                XCTAssertTrue(CGRect(x: 0, y: 0, width: 24, height: 24).contains(part.path.boundingRect), icon.rawValue)
            }
        }
    }
}

/// 让共享控件真正取得焦点，检查画出来的是自己的环。
/// `SHIYE_FOCUS_SHOTS=<目录>` 时把日夜两张拼图写出来。
@MainActor
final class FocusRingTests: XCTestCase {
    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
    }

    private var controls: [(String, AnyView)] {
        func named(_ name: String, _ view: some View) -> (String, AnyView) { (name, AnyView(view)) }
        return [
            named("实心", ActionButton(title: "完成", face: .solid) {}),
            named("浅绿", ActionButton(title: "改时间") {}),
            named("文字", ActionButton(title: "复制", face: .text) {}),
            named("描边大号", ActionButton(title: "保存", face: .outlined, height: .large) {}),
            named("图标", IconButton(icon: .mark, help: "书签") {}),
            named("开关", Toggle("", isOn: .constant(true)).toggleStyle(.paperSwitch)),
            named("分段", Segmented(options: [(0, "原文")], selection: .constant(0))),
            named("标签", Button("本周") {}.buttonStyle(ChipStyle())),
            named("切换", Button("最近收下") {}.buttonStyle(TabStyle(selected: true))),
            named("菜单行", MenuRow(icon: .clock, title: "一小时后") {}.frame(width: 150)),
            named("回执", Toast(message: "已改时间", actionTitle: "撤销")),
        ]
    }

    private func window(_ root: some View, _ appearance: NSAppearance.Name) -> (NSPanel, NSView) {
        let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 240, height: 70),
                             styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.appearance = NSAppearance(named: appearance)
        let view = NSHostingView(rootView: root.frame(width: 240, height: 70).background(Palette.paper))
        view.sizingOptions = []
        panel.contentView = view
        // 不上屏、不抢键盘：覆写的 `isKeyWindow` 已足够让 `@FocusState` 生效。
        return (panel, view)
    }

    private func snapshot(_ control: AnyView, focused: Bool, _ appearance: NSAppearance.Name) throws -> NSBitmapImageRep {
        let (panel, view) = window(control.environment(\.focusProbe, focused), appearance)
        // 视图只弱引用窗口，截图前要让它活着。
        defer { withExtendedLifetime(panel) {} }
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        view.layoutSubtreeIfNeeded()
        let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        return image
    }

    /// 聚焦后新变成青色的像素数。
    private func ringPixels(_ plain: NSBitmapImageRep, _ focused: NSBitmapImageRep, _ name: NSAppearance.Name) throws -> Int {
        var teal: NSColor?
        try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
            teal = NSColor(cgColor: Palette.nsTeal.cgColor)?.usingColorSpace(.sRGB)
        }
        let target = try XCTUnwrap(teal)
        let want = [target.redComponent, target.greenComponent, target.blueComponent].map { Int($0 * 255) }
        // `colorAt` 给屏幕色彩空间的值贴错标签，重画进 sRGB 位图再读字节。
        func pixels(_ image: NSBitmapImageRep) throws -> [Bool] {
            let width = image.pixelsWide, height = image.pixelsHigh
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let context = try XCTUnwrap(CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(try XCTUnwrap(image.cgImage), in: CGRect(x: 0, y: 0, width: width, height: height))
            return (0..<width * height).map { i in (0..<3).allSatisfy { abs(Int(bytes[i * 4 + $0]) - want[$0]) < 16 } }
        }
        return zip(try pixels(plain), try pixels(focused)).filter { !$0 && $1 }.count
    }

    func testEverySharedControlDrawsOurRingWhenFocused() throws {
        _ = NSApplication.shared
        let output = ProcessInfo.processInfo.environment["SHIYE_FOCUS_SHOTS"]
        for (appearance, theme) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            var shots: [NSBitmapImageRep] = []
            for (name, control) in controls {
                let plain = try snapshot(control, focused: false, appearance)
                let focused = try snapshot(control, focused: true, appearance)
                shots.append(focused)
                XCTAssertGreaterThan(try ringPixels(plain, focused, appearance), 60, "\(theme) \(name)")
            }
            if let output { try write(shots, to: "\(output)/focus-\(theme).png") }
        }
    }

    /// 样式里套了第二个 `Button`，快捷键仍只触发一次。
    func testShortcutStillFiresOnceThroughPaperStyle() throws {
        _ = NSApplication.shared
        var count = 0
        let (panel, _) = window(ActionButton(title: "关闭", face: .quiet) { count += 1 }.keyboardShortcut(.cancelAction), .aqua)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        _ = panel.performKeyEquivalent(with: escape)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(count, 1)
    }

    /// 四列一行拼起来。
    private func write(_ shots: [NSBitmapImageRep], to path: String) throws {
        let cell = NSSize(width: shots[0].pixelsWide, height: shots[0].pixelsHigh)
        let columns = 4, rows = (shots.count + columns - 1) / columns
        let sheet = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(cell.width) * columns,
            pixelsHigh: Int(cell.height) * rows, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: sheet)
        for (index, shot) in shots.enumerated() {
            shot.draw(in: NSRect(x: CGFloat(index % columns) * cell.width,
                                 y: CGFloat(rows - 1 - index / columns) * cell.height,
                                 width: cell.width, height: cell.height))
        }
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(sheet.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }
}
