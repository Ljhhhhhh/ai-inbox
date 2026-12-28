import AppKit
import SwiftUI

extension ThemeMode {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// 「浮标」色板，数值取自 `openpencil-v1/Mac浮标/src/lib.css`（`.fb` 日间，`.fb.night` 夜间）。
enum Palette {
    private static func rgb(_ hex: UInt32, _ alpha: CGFloat) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    private static func ns(_ light: UInt32, _ dark: UInt32, _ lightAlpha: CGFloat = 1, _ darkAlpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(dark, darkAlpha) : rgb(light, lightAlpha)
        }
    }

    private static func color(_ light: UInt32, _ dark: UInt32, _ lightAlpha: CGFloat = 1, _ darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: ns(light, dark, lightAlpha, darkAlpha))
    }

    // MARK: 纸面

    static let nsPaper = ns(0xFFFEFB, 0x0F252C)
    static let paper = Color(nsColor: nsPaper)
    static let raised = color(0xFFFFFF, 0x17313A)
    static let mint = color(0xE4F3EF, 0x1C3E41)
    static let field = color(0xEDF3F1, 0x1E3841)
    static let warn = color(0xFFF0E2, 0x3A2E28)
    static let err = color(0xF9E6DE, 0x43291F)
    static let line = color(0xE6ECE9, 0x274049)
    /// 浅色底面板里的分隔线；夜间用半透明青色。
    static let groupLine = color(0xE6ECE9, 0x9EE0CD, 1, 0.1)
    static let stroke = color(0xDFE9E5, 0x2A4C53)
    static let scrim = color(0x0E2632, 0x06141A, 0.24, 0.5)

    // MARK: 文字与图形

    static let ink = color(0x132F37, 0xF2F4EA)
    static let body = color(0x2B454C, 0xD5DFDA)
    static let sub = color(0x536A70, 0xA6C4C2)
    static let hint = color(0x5A6F73, 0x9FBAB8)
    static let nsTeal = ns(0x006D6B, 0x9EE0CD)
    static let teal = Color(nsColor: nsTeal)
    static let rust = color(0xA8431F, 0xFFB08F)
    /// 关着的开关、不可用的图标。只用于图形。
    /// 夜间比设计稿的 7F9B99 略深，白色圆点在上面才够 3:1。
    static let off = color(0x7F9290, 0x7D9997)

    // MARK: 实心与状态底色

    static let fill = color(0x14575A, 0x227168)
    static let fillPressed = color(0x0E4346, 0x1B5C55)
    /// CSS `color-mix(fill 88%, fillPressed)`。
    static let fillHover = color(0x13555A, 0x216E65)
    static let onFill = Color.white
    /// 浅绿按钮按下时的字：日间底色变深，青字不够 4.5:1，换成更深的。
    static let mintPressedInk = color(0x0E4346, 0x9EE0CD)
    /// 面板上的浅绿按钮和键帽：日间用纸白，夜间用描边色。
    static let tintedMint = color(0xFFFFFF, 0x2A4C53)
    /// CSS `color-mix(mint 88%, teal)` 与 `78%`。
    static let mintHover = color(0xC9E3DF, 0x2C5151)
    static let mintPressed = color(0xB2D5D2, 0x39625F)
    /// CSS `color-mix(field 90%, teal)`。
    static let chipHover = color(0xD5E6E4, 0x2B494F)
    static let cancel = color(0xB54B28, 0xB54B28)
    static let toast = color(0x153D41, 0x2A4C53)
    static let toastAction = color(0xADF2DA, 0xADF2DA)
    static let toastError = color(0x924128, 0x924128)
    static let hover = color(0x006D6B, 0x9EE0CD, 0.06, 0.07)
    static let press = color(0x006D6B, 0x9EE0CD, 0.13, 0.15)
    /// 实心按钮里的键帽底。夜间比设计稿淡，保证白字 4.5:1。
    static let onFillKey = color(0xFFFFFF, 0xFFFFFF, 0.18, 0.08)
    static let shadow = color(0x0A2832, 0x000000, 0.16, 0.42)
    static let popEdge = color(0x0A2832, 0x9EE0CD, 0.08, 0.12)

    // MARK: 海面上的文字

    static let sky = color(0x132F37, 0xF2F4EA)
    static let skyLink = color(0x2F5053, 0xDCE8E2)
    static let skyTeal = color(0x006D6B, 0xDCE8E2)
    static let skyDue = color(0xA8431F, 0xFFC2A6)
    static let skyHover = color(0x132F37, 0xF2F4EA, 0.08, 0.12)

    // MARK: 类型底板

    static let readTile = color(0xE1EFF6, 0x1B3D4E)
    static let readInk = color(0x2A6A8C, 0x8CC4E3)
    static let ideaTile = color(0xEBE9FA, 0x332F4E)
    static let ideaInk = color(0x6A58A6, 0xC2B5EE)
    static let taskTile = color(0xDBF2E9, 0x1C4542)
    static let taskInk = color(0x006D6B, 0x9EE0CD)
    static let noteTile = color(0xFAEEDB, 0x42341F)
    static let noteInk = color(0x8F5A1E, 0xEDC189)
    static let dueTile = color(0xFBE5DA, 0x4A2E24)
    static let nsDue = ns(0xA8431F, 0xFFB08F)
    static let dueInk = Color(nsColor: nsDue)

    static func kind(_ kind: Kind) -> Color {
        switch kind {
        case .article: readInk
        case .idea: ideaInk
        case .task: taskInk
        case .note: noteInk
        }
    }

    static func kindTile(_ kind: Kind) -> Color {
        switch kind {
        case .article: readTile
        case .idea: ideaTile
        case .task: taskTile
        case .note: noteTile
        }
    }

    // MARK: 内容判断

    static let good = color(0x1F7A57, 0x8FD6B8)
    static let fair = color(0x8A5A12, 0xEDC189)
    static let goodBar = color(0x3B957C, 0x5FB595)
    static let fairBar = color(0xB7802A, 0xC79A55)
    static let warnBar = color(0xC25232, 0xE08A6B)
    static let muteBar = color(0xBCCAC5, 0x3F5B60)
}

// MARK: - 窗口头部

enum HeaderMetrics {
    static let height: CGFloat = 52
    static let compactPaneWidth: CGFloat = 340

    /// 左栏过窄时，同步胶囊只留图标和数字。
    static func isCompact(paneWidth: CGFloat) -> Bool { paneWidth < compactPaneWidth }
}

/// 系统「连按标题栏」设置。
enum TitlebarDoubleClick: Equatable {
    case zoom, minimize, none

    static func resolve(action: String?, legacyMiniaturize: Bool) -> TitlebarDoubleClick {
        switch action {
        case "Minimize": .minimize
        case "None": .none
        case nil: legacyMiniaturize ? .minimize : .zoom
        default: .zoom
        }
    }

    static var current: TitlebarDoubleClick {
        let defaults = UserDefaults.standard
        return resolve(action: defaults.string(forKey: "AppleActionOnDoubleClick"),
                       legacyMiniaturize: defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick"))
    }
}

/// 头部空白处：拖动窗口，连按执行系统标题栏动作。
struct HeaderDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }

    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            guard event.clickCount == 2 else { window.performDrag(with: event); return }
            switch TitlebarDoubleClick.current {
            case .zoom: window.performZoom(nil)
            case .minimize: window.performMiniaturize(nil)
            case .none: break
            }
        }
    }
}

private struct CursorRectsSuspendedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var cursorRectsSuspended: Bool {
        get { self[CursorRectsSuspendedKey.self] }
        set { self[CursorRectsSuspendedKey.self] = newValue }
    }
}

/// 基于窗口级 `WindowCursorManager` 的统一光标协调器：
/// - 为什么不用 `NSView.addCursorRect`：在 SwiftUI `NSHostingView` 中，不拦截点击（`hitTest -> nil` / `.allowsHitTesting(false)`）
///   的覆盖层 `NSView` 会被 AppKit 命中测试跳过，导致 `addCursorRect` 全部失效、退回默认箭头；
/// - 为什么不用 `.onHover + NSCursor.set()`：相邻按钮 `onHover(false)` 会覆写邻居手型，且 `.disabled(true)` 会拦截 SwiftUI hover；
/// - 本实现由每个交互控件挂载零拦截的 `CursorNSView` 登记几何热区，由 `WindowCursorManager` 统一监听鼠标移动与 `.cursorUpdate`：
///   - 可用态恒为 `NSCursor.pointingHand`，禁用态恒为 `NSCursor.operationNotAllowed`；
///   - 单源几何仲裁，彻底消灭相邻按钮串扰与 AppKit `.cursorUpdate` 覆写；
///   - 自动用 `visibleRect` 裁切滚动区外不可见区域，浮层打开时自动跳过 `suspended` 底层热区。
@MainActor
final class WindowCursorManager {
    static let shared = WindowCursorManager()

    private final class WeakBox {
        weak var view: CursorNSView?
        init(_ view: CursorNSView) { self.view = view }
    }

    private var boxes: [WeakBox] = []
    private var monitor: Any?
    private var overriding = false

    private init() {}

    func register(_ view: CursorNSView) {
        prune()
        if !boxes.contains(where: { $0.view === view }) {
            boxes.append(WeakBox(view))
        }
        installMonitorIfNeeded()
        if let window = view.window {
            window.acceptsMouseMovedEvents = true
            refresh(in: window, checkFrontmost: true)
        }
    }

    func unregister(_ view: CursorNSView) {
        let oldWindow = view.window
        boxes.removeAll { $0.view == nil || $0.view === view }
        if let oldWindow {
            refresh(in: oldWindow, checkFrontmost: true)
        }
    }

    func update(_ view: CursorNSView) {
        if let window = view.window {
            window.acceptsMouseMovedEvents = true
            refresh(in: window, checkFrontmost: true)
        }
    }

    /// 计算窗口坐标 `windowPoint` 下应展示的光标；若未命中任何已登记交互热区则返回 `nil`。
    func resolvedCursor(at windowPoint: NSPoint, in window: NSWindow) -> NSCursor? {
        prune()
        var bestCursor: NSCursor?
        var bestArea = CGFloat.greatestFiniteMagnitude

        for box in boxes {
            guard let view = box.view,
                  view.window === window,
                  !view.suspended,
                  !view.isHiddenOrHasHiddenAncestor,
                  view.alphaValue > 0.01 else { continue }
            let hitRect = view.bounds.intersection(view.visibleRect)
            guard !hitRect.isEmpty else { continue }
            let localPoint = view.convert(windowPoint, from: nil)
            guard hitRect.contains(localPoint) else { continue }
            let area = hitRect.width * hitRect.height
            if area <= bestArea {
                bestArea = area
                bestCursor = view.activeCursor
            }
        }
        return bestCursor
    }

    private func installMonitorIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .mouseEntered, .mouseExited, .cursorUpdate, .leftMouseUp, .scrollWheel]
        ) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let window = event.window else { return event }
        if event.type == .scrollWheel {
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                self.refresh(in: window, checkFrontmost: true)
            }
            return event
        }
        if event.type == .mouseExited {
            let screenPoint = NSEvent.mouseLocation
            if !window.frame.contains(screenPoint) {
                if overriding {
                    NSCursor.arrow.set()
                    overriding = false
                }
                return event
            }
        }
        let point = event.type == .mouseMoved || event.type == .mouseEntered || event.type == .leftMouseUp
            ? event.locationInWindow
            : window.mouseLocationOutsideOfEventStream

        if let cursor = resolvedCursor(at: point, in: window) {
            cursor.set()
            overriding = true
            // 拦截默认 cursorUpdate，防止 NSHostingView/NSScrollView 在同一帧将其覆写回默认箭头
            if event.type == .cursorUpdate { return nil }
            return event
        }

        if overriding {
            restoreNonInteractiveCursor(at: point, in: window)
            overriding = false
        }
        return event
    }

    private func refresh(in window: NSWindow, checkFrontmost: Bool) {
        guard window.isVisible else { return }
        let screenPoint = NSEvent.mouseLocation
        guard window.frame.contains(screenPoint) else { return }
        if checkFrontmost {
            let frontNumber = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
            guard frontNumber == window.windowNumber else { return }
        }
        let point = window.mouseLocationOutsideOfEventStream
        if let cursor = resolvedCursor(at: point, in: window) {
            cursor.set()
            overriding = true
        } else if overriding {
            restoreNonInteractiveCursor(at: point, in: window)
            overriding = false
        }
    }

    private func restoreNonInteractiveCursor(at windowPoint: NSPoint, in window: NSWindow) {
        if let hit = window.contentView?.hitTest(windowPoint),
           hit is NSTextView || hit.enclosingScrollView?.documentView is NSTextView {
            NSCursor.iBeam.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    private func prune() {
        boxes.removeAll { $0.view == nil }
    }
}

private struct CursorOverlay: NSViewRepresentable {
    let cursor: NSCursor
    let suspended: Bool

    func makeNSView(context: Context) -> CursorNSView {
        let view = CursorNSView()
        view.configure(cursor: cursor, suspended: suspended)
        return view
    }

    func updateNSView(_ nsView: CursorNSView, context: Context) {
        nsView.configure(cursor: cursor, suspended: suspended)
    }

    static func dismantleNSView(_ nsView: CursorNSView, coordinator: ()) {
        WindowCursorManager.shared.unregister(nsView)
    }
}

final class CursorNSView: NSView {
    private(set) var activeCursor: NSCursor = .pointingHand
    private(set) var suspended = false

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(cursor: NSCursor, suspended: Bool) {
        let changed = activeCursor !== cursor || self.suspended != suspended
        activeCursor = cursor
        self.suspended = suspended
        if window != nil {
            WindowCursorManager.shared.register(self)
            if changed {
                WindowCursorManager.shared.update(self)
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            WindowCursorManager.shared.register(self)
        } else {
            WindowCursorManager.shared.unregister(self)
        }
    }

    deinit {
        // WeakBox 自动回收
    }
}

struct Pointer: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.cursorRectsSuspended) private var suspended

    func body(content: Content) -> some View {
        content.overlay {
            CursorOverlay(
                cursor: enabled ? .pointingHand : .operationNotAllowed,
                suspended: suspended
            )
            .allowsHitTesting(false)
        }
    }
}

struct FixedCursor: ViewModifier {
    let cursor: NSCursor
    @Environment(\.cursorRectsSuspended) private var suspended

    func body(content: Content) -> some View {
        content.overlay {
            CursorOverlay(cursor: cursor, suspended: suspended)
                .allowsHitTesting(false)
        }
    }
}

extension View {
    /// 统一交互光标：可用态为手型，禁用态为禁止图标。
    /// 注意：若与 `.disabled(...)` 连用，`.pointer()` 必须写在 `.disabled(...)` 之前，或直接使用 `.pointer(disabled:)`。
    func pointer() -> some View { modifier(Pointer()) }
    func pointer(disabled: Bool) -> some View { modifier(Pointer()).disabled(disabled) }
    func cursor(_ cursor: NSCursor) -> some View { modifier(FixedCursor(cursor: cursor)) }
}

/// 失败提示：锈红文字配警示图标，不只靠颜色区分。
struct FailureLabel: View {
    let text: String
    var size: CGFloat = 12.5

    init(_ text: String, size: CGFloat = 12.5) {
        self.text = text
        self.size = size
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            LineIcon(.warn, size: size + 1.5, weight: 2)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            Text(text).font(.ui(size)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Palette.rust)
    }
}

enum ControlFace {
    case solid, mint, plain, quiet, text, sky, danger, dangerSolid, outlined
}

enum ControlHeight: CGFloat {
    case small = 28, regular = 32, large = 36
    var padding: CGFloat { self == .small ? 11 : self == .regular ? 14 : 18 }
    var fontSize: CGFloat { self == .small ? 12.5 : self == .regular ? 13 : 13.5 }
    /// 半径等于半高时必须用圆弧，连续曲率会在两端画出竖直短线。
    var shape: RoundedRectangle { RoundedRectangle(cornerRadius: rawValue / 2, style: .circular) }
}

/// 胶囊按钮。状态与取色对应 `lib.css` 的 `.b`。
struct PaperStyle: PrimitiveButtonStyle {
    var face: ControlFace
    var height: ControlHeight = .regular

    func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(PaperLook(face: face, height: height))
            .modifier(FocusRing(shape: height.shape))
            .padding(.horizontal, face == .text ? -8 : 0)
    }
}

/// 胶囊的外观。
private struct PaperLook: ButtonStyle {
    let face: ControlFace
    let height: ControlHeight

    func makeBody(configuration: Configuration) -> some View {
        PaperFace(face: face, height: height, configuration: configuration)
    }
}

private struct PaperFace: View {
    let face: ControlFace
    let height: ControlHeight
    let configuration: ButtonStyle.Configuration
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlPreview) private var preview
    @Environment(\.onTintedSurface) private var tinted
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    private var pressed: Bool { enabled && (configuration.isPressed || preview == .pressed) }
    private var hovered: Bool { enabled && (hovering || preview == .hover) }

    var body: some View {
        let shape = height.shape
        configuration.label
            .font(.ui(height.fontSize, .medium))
            .foregroundStyle(face == .mint && pressed ? Palette.mintPressedInk : foreground)
            .environment(\.keyCapSurface, !enabled ? .disabled : face == .solid || face == .dangerSolid ? .solid : .field)
            .padding(.horizontal, face == .text ? 8 : height.padding)
            .padding(.vertical, 4)
            .frame(minHeight: height.rawValue)
            .background(background, in: shape)
            .overlay {
                if face == .outlined && enabled { shape.strokeBorder(Palette.stroke, lineWidth: 1) }
            }
            .contentShape(shape)
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : .linear(duration: 0.12), value: hovered)
            .pointer()
    }

    private var foreground: Color {
        guard enabled else { return Palette.hint }
        return switch face {
        case .solid, .dangerSolid: Palette.onFill
        case .mint, .plain, .text, .outlined: Palette.teal
        case .quiet: Palette.sub
        case .sky: Palette.skyLink
        case .danger: Palette.rust
        }
    }

    private var background: Color {
        guard enabled else { return Palette.field }
        switch face {
        case .solid: return pressed ? Palette.fillPressed : hovered ? Palette.fillHover : Palette.fill
        case .mint:
            // 在浅绿或浅灰面板上，浅绿按钮换成浮起的底色。
            if tinted { return pressed ? Palette.mintPressed : hovered ? Palette.paper : Palette.tintedMint }
            return pressed ? Palette.mintPressed : hovered ? Palette.mintHover : Palette.mint
        case .dangerSolid: return Palette.cancel
        case .outlined: return Palette.raised
        case .sky: return pressed ? Palette.press : hovered ? Palette.skyHover : .clear
        case .plain, .quiet, .text, .danger: return pressed ? Palette.press : hovered ? Palette.hover : .clear
        }
    }
}

struct ActionButton: View {
    let title: String
    var icon: Icon?
    var face: ControlFace = .mint
    var height: ControlHeight = .regular
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { LineIcon(icon, size: 16, weight: 2) }
                Text(title)
            }
        }
        .buttonStyle(PaperStyle(face: face, height: height))
    }
}
