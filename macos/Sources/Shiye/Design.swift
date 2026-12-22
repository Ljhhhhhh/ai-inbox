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

enum Palette {
    private static func dynamic(_ light: (CGFloat, CGFloat, CGFloat), _ dark: (CGFloat, CGFloat, CGFloat)) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.0 / 255, green: c.1 / 255, blue: c.2 / 255, alpha: 1)
        }
    }

    static let nsPaper = dynamic((252, 251, 246), (17, 24, 22))
    static let green = Color(nsColor: dynamic((20, 62, 53), (140, 197, 179)))
    static let greenPressed = Color(nsColor: dynamic((28, 48, 42), (111, 169, 151)))
    static let onGreen = Color(nsColor: dynamic((252, 251, 246), (14, 36, 30)))
    static let paper = Color(nsColor: nsPaper)
    /// 橙：品牌（折角、光标）和「需要你处理」的图形，不用于小字。
    static let nsDue = dynamic((218, 83, 43), (235, 111, 73))
    static let orange = Color(nsColor: nsDue)
    static let ink = Color(nsColor: dynamic((28, 48, 42), (230, 236, 232)))
    static let muted = Color(nsColor: dynamic((96, 113, 106), (148, 168, 160)))
    static let selected = Color(nsColor: dynamic((227, 238, 230), (27, 40, 36)))
    static let sidebar = Color(nsColor: dynamic((235, 237, 229), (11, 16, 14)))
    static let sidebarHover = Color(nsColor: dynamic((224, 229, 220), (21, 30, 27)))
    static let sidebarDock = Color(nsColor: dynamic((227, 232, 223), (27, 40, 36)))
    static let elevated = Color(nsColor: dynamic((252, 251, 246), (33, 48, 43)))
    /// 锈红：失败与删除，失败时同时配警示图标。也用于暖色底上的小字。
    static let rust = Color(nsColor: dynamic((155, 55, 30), (242, 149, 121)))
    static let warm = Color(nsColor: dynamic((247, 237, 227), (51, 32, 26)))
    static let warmBorder = Color(nsColor: dynamic((235, 211, 190), (90, 51, 38)))
    static let syncBorder = Color(nsColor: dynamic((199, 218, 205), (42, 59, 53)))
    static let dotHalo = Color(nsColor: dynamic((212, 229, 217), (36, 59, 52)))
    static let line = Color(nsColor: dynamic((207, 218, 208), (42, 59, 53)))

    /// 四类内容的识别色，与安卓端一致。
    static func kind(_ kind: Kind) -> Color {
        switch kind {
        case .article: kindRead
        case .idea: kindIdea
        case .task: kindTask
        case .note: kindNote
        }
    }
    private static let kindRead = Color(nsColor: dynamic((36, 112, 90), (129, 205, 176)))
    private static let kindIdea = Color(nsColor: dynamic((146, 84, 0), (244, 186, 98)))
    private static let kindTask = Color(nsColor: dynamic((40, 96, 149), (145, 197, 252)))
    private static let kindNote = Color(nsColor: dynamic((114, 81, 152), (198, 167, 239)))
    static let index = Color(nsColor: dynamic((255, 255, 251), (15, 21, 19)))
    static let settingsNav = Color(nsColor: dynamic((244, 244, 237), (14, 20, 18)))
    static let parchment = Color(nsColor: dynamic((243, 244, 235), (27, 40, 36)))
    static let card = Color(nsColor: dynamic((255, 255, 255), (23, 34, 31)))
    static let tagFill = Color(nsColor: dynamic((237, 242, 238), (27, 40, 36)))
    static let tagBorder = Color(nsColor: dynamic((201, 215, 206), (42, 59, 53)))
    /// 橙色小字与数字角标：浅色底上达到 4.5:1。暖色底和选中底上的小字用 `rust`。
    static let badgeOrange = Color(nsColor: dynamic((199, 69, 31), (235, 111, 73)))
    static let veil = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.52)
            : NSColor(srgbRed: 20 / 255, green: 62 / 255, blue: 53 / 255, alpha: 0.14)
    })

    // 淡彩远山与渐变底色
    static let hillFar = Color(nsColor: dynamic((237, 244, 238), (38, 56, 50)))
    static let hillMid = Color(nsColor: dynamic((225, 237, 228), (43, 64, 57)))
    static let hillNear = Color(nsColor: dynamic((211, 228, 216), (49, 73, 63)))
    static let sun = Color(nsColor: dynamic((250, 227, 214), (77, 53, 43)))
    static let cardFade = Color(nsColor: dynamic((239, 246, 241), (38, 58, 51)))
    static let answerFade = Color(nsColor: dynamic((233, 242, 236), (42, 61, 55)))
    static let seekFadeTop = Color(nsColor: dynamic((237, 245, 239), (33, 48, 43)))
    static let seekFadeBottom = Color(nsColor: dynamic((220, 235, 225), (42, 64, 56)))
    static let unsavedFade = Color(nsColor: dynamic((253, 242, 234), (49, 46, 39)))

    static func title(_ size: CGFloat) -> Font { .custom("Songti SC", size: size, relativeTo: .title) }
    static func sans(_ size: CGFloat = 15) -> Font { .custom("PingFang SC", size: size, relativeTo: .body) }
}

struct BrandMark: View {
    var size: CGFloat = 31
    /// 数值变化时折角轻翻一次；系统开启「减弱动态效果」时不动。
    var flips = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var played = 0

    var body: some View {
        ZStack {
            flap
                .keyframeAnimator(initialValue: 0.0, trigger: played) { view, angle in
                    // 沿折线（左上到右下）翻起再落回。
                    view.rotation3DEffect(.degrees(angle), axis: (x: 1, y: 1, z: 0),
                                          anchor: UnitPoint(x: 160 / 240, y: 70 / 240), perspective: 0.4)
                } keyframes: { _ in
                    CubicKeyframe(68, duration: 0.09)
                    CubicKeyframe(0, duration: 0.11)
                }
            outline
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .onChange(of: flips) { _, _ in if !reduceMotion { played += 1 } }
    }

    private var flap: some View {
        Canvas { context, canvasSize in
            let sx = canvasSize.width / 240
            let sy = canvasSize.height / 240
            let scale = CGAffineTransform(scaleX: sx, y: sy)

            let flap = CGMutablePath()
            flap.move(to: CGPoint(x: 118, y: 28))
            flap.addCurve(to: CGPoint(x: 202, y: 112), control1: CGPoint(x: 158, y: 28), control2: CGPoint(x: 202, y: 72))
            flap.addCurve(to: CGPoint(x: 132, y: 98), control1: CGPoint(x: 180, y: 113), control2: CGPoint(x: 148, y: 114))
            flap.addCurve(to: CGPoint(x: 118, y: 28), control1: CGPoint(x: 116, y: 82), control2: CGPoint(x: 117, y: 50))
            flap.closeSubpath()
            context.fill(Path(flap).applying(scale), with: .color(Palette.orange))
        }
    }

    private var outline: some View {
        Canvas { context, canvasSize in
            let sx = canvasSize.width / 240
            let sy = canvasSize.height / 240
            let scale = CGAffineTransform(scaleX: sx, y: sy)
            let contour = CGMutablePath()
            contour.move(to: CGPoint(x: 38, y: 158))
            contour.addLine(to: CGPoint(x: 38, y: 68))
            contour.addCurve(to: CGPoint(x: 78, y: 28), control1: CGPoint(x: 38, y: 44), control2: CGPoint(x: 54, y: 28))
            contour.addLine(to: CGPoint(x: 118, y: 28))
            contour.addCurve(to: CGPoint(x: 202, y: 112), control1: CGPoint(x: 158, y: 28), control2: CGPoint(x: 202, y: 72))
            contour.addLine(to: CGPoint(x: 202, y: 172))
            contour.addCurve(to: CGPoint(x: 162, y: 212), control1: CGPoint(x: 202, y: 196), control2: CGPoint(x: 186, y: 212))
            contour.addLine(to: CGPoint(x: 92, y: 212))

            context.stroke(
                Path(contour).applying(scale),
                with: .color(Palette.green),
                style: StrokeStyle(lineWidth: 22 * sx, lineCap: .round, lineJoin: .round)
            )
        }
    }
}

// MARK: - 淡彩远山

/// 三层山影。路径按 260×66 归一化，映射到绘制区域。
struct HillLayer: Shape {
    enum Depth { case far, mid, near }
    let depth: Depth

    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x / 260 * rect.width, y: rect.minY + y / 66 * rect.height)
        }
        var path = Path()
        func curve(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ x: CGFloat, _ y: CGFloat) {
            path.addCurve(to: p(x, y), control1: p(a, b), control2: p(c, d))
        }
        switch depth {
        case .far:
            path.move(to: p(0, 66))
            curve(34, 58, 58, 28, 92, 24)
            curve(122, 21, 138, 44, 164, 32)
            curve(196, 17, 220, 0, 260, 6)
        case .mid:
            path.move(to: p(44, 66))
            curve(78, 62, 104, 42, 134, 44)
            curve(166, 46, 184, 54, 208, 40)
            curve(228, 29, 244, 26, 260, 28)
        case .near:
            path.move(to: p(104, 66))
            curve(140, 64, 164, 56, 192, 58)
            curve(218, 60, 240, 52, 260, 48)
        }
        path.addLine(to: p(260, 66))
        path.closeSubpath()
        return path
    }
}

/// 卡片右下角装饰：画在内容之下（作为背景使用），不响应点击，对无障碍隐藏。
struct DistantHills: View {
    let size: CGSize
    var sun = false
    /// 小卡片上的暖日：圆心到右边、下边的距离与半径。给出时即绘制。
    var sunOffset: CGSize?
    var sunSize: CGFloat?

    static let sunRadius: CGFloat = 15
    /// 暖日圆心到卡片右边、下边的距离。
    static let sunCenter = CGSize(width: 87, height: 71)

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.clear
            if sun || sunOffset != nil {
                let radius = sunSize ?? Self.sunRadius
                let center = sunOffset ?? Self.sunCenter
                Circle().fill(Palette.sun)
                    .frame(width: radius * 2, height: radius * 2)
                    .padding(.trailing, center.width - radius)
                    .padding(.bottom, center.height - radius)
            }
            ZStack {
                HillLayer(depth: .far).fill(Palette.hillFar)
                HillLayer(depth: .mid).fill(Palette.hillMid)
                HillLayer(depth: .near).fill(Palette.hillNear)
            }
            .frame(width: size.width, height: size.height)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 回顾卡片的装饰方案。山影高度低于「操作按钮行 + 间距」，因此不会碰到上方文字。
struct ReviewDecor: Equatable {
    enum Kind {
        /// 操作按钮都靠左：山影加暖日。
        case leadingActions
        /// 内容占满但按钮行右侧留白：只画矮山影。
        case fullContent
        /// 右下有按钮：只用淡渐变。
        case noRoom
    }

    var hills: CGSize?
    var sun = false
    /// 按钮上方文字需要让出的右侧空位。
    var textInset: CGFloat = 0
    var gradient: Bool { hills == nil }

    static func plan(_ kind: Kind, cardWidth: CGFloat) -> ReviewDecor {
        // 按钮行右缘约 170（含卡片内边距），山影不得伸到它下面。
        let room = cardWidth - 170
        switch kind {
        case .noRoom:
            return ReviewDecor()
        case .fullContent:
            return room >= 140 ? ReviewDecor(hills: CGSize(width: min(200, room), height: 34)) : ReviewDecor()
        case .leadingActions:
            guard room >= 140 else { return ReviewDecor() }
            let sun = cardWidth >= 520
            // 暖日左缘距卡片右边 102，卡片内边距 18，再留 8。
            return ReviewDecor(hills: CGSize(width: min(280, room), height: 62), sun: sun, textInset: sun ? 92 : 0)
        }
    }
}

// MARK: - 窗口头部

enum HeaderMetrics {
    static let height: CGFloat = 52
    static let brandGap: CGFloat = 16
    static let compactPaneWidth: CGFloat = 340

    static func brandLeading(trafficLightsMaxX: CGFloat, fullScreen: Bool) -> CGFloat {
        fullScreen ? 16 : trafficLightsMaxX + brandGap
    }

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
    var toolTip: String?

    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        view.toolTip = toolTip
        return view
    }

    func updateNSView(_ nsView: DragView, context: Context) { nsView.toolTip = toolTip }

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

/// 读取系统红绿灯的实际位置，决定品牌起点。
struct TrafficLightReader: NSViewRepresentable {
    @Binding var brandLeading: CGFloat

    func makeNSView(context: Context) -> ReaderView { ReaderView() }

    func updateNSView(_ nsView: ReaderView, context: Context) {
        nsView.report = { value in
            if brandLeading != value { brandLeading = value }
        }
        nsView.measure()
    }

    final class ReaderView: NSView {
        var report: ((CGFloat) -> Void)?
        private var observers: [NSObjectProtocol] = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            let names: [Notification.Name] = [
                NSWindow.willEnterFullScreenNotification, NSWindow.didEnterFullScreenNotification,
                NSWindow.didExitFullScreenNotification, NSWindow.didResizeNotification,
                NSWindow.didBecomeKeyNotification
            ]
            observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    let entering = note.name == NSWindow.willEnterFullScreenNotification
                    MainActor.assumeIsolated { self?.measure(enteringFullScreen: entering) }
                }
            }
            measure()
        }

        func measure(enteringFullScreen: Bool = false) {
            guard let window, let zoom = window.standardWindowButton(.zoomButton) else { return }
            let value = HeaderMetrics.brandLeading(
                trafficLightsMaxX: zoom.convert(zoom.bounds, to: nil).maxX,
                fullScreen: enteringFullScreen || window.styleMask.contains(.fullScreen))
            DispatchQueue.main.async { [weak self] in self?.report?(value) }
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
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: size - 1.5)).accessibilityHidden(true)
            Text(text).font(Palette.sans(size)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Palette.rust)
    }
}

enum ControlFace { case solid, soft, quiet, line, tab, row }

struct PaperStyle: ButtonStyle {
    var face: ControlFace
    var selected = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Palette.sans(13).weight(face == .solid || selected ? .semibold : .medium))
            .foregroundStyle(!enabled ? Palette.muted : face == .solid ? Palette.onGreen : Palette.green)
            .padding(.horizontal, face == .row ? 10 : face == .tab ? 0 : 13)
            .padding(.vertical, face == .row ? 8 : 7)
            .frame(minHeight: 30)
            .background(background(configuration.isPressed), in: RoundedRectangle(cornerRadius: face == .row ? 8 : 15))
            .overlay(alignment: .bottom) {
                if face == .tab && selected { Rectangle().fill(Palette.green).frame(height: 2) }
            }
            .overlay {
                if face == .line { Capsule().strokeBorder(Palette.line, lineWidth: 1) }
            }
            .contentShape(Rectangle())
            .pointer()
    }

    private func background(_ isPressed: Bool) -> Color {
        if !enabled && (face == .solid || face == .soft) { return Palette.parchment }
        if isPressed && face != .solid { return Palette.line }
        if face == .solid { return isPressed ? Palette.greenPressed : Palette.green }
        if face == .soft || (face == .row && selected) { return Palette.selected }
        return .clear
    }
}

struct ActionButton: View {
    let title: String
    var icon: String?
    var face: ControlFace = .soft
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            if let icon { Label(title, systemImage: icon) }
            else { Text(title) }
        }
        .buttonStyle(PaperStyle(face: face))
    }
}

struct PaperMenu<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content
    var body: some View {
        Menu(title, content: content)
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .pointer()
    }
}

struct PageTitle: View {
    let title: String
    var caption: String?
    var body: some View {
        HStack {
            Text(title).font(Palette.title(22)).foregroundStyle(Palette.green)
            Spacer()
            if let caption { Text(caption).foregroundStyle(Palette.muted).font(Palette.sans(13)) }
        }
        .padding(.horizontal, 26).frame(height: 54)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 1) }
    }
}
