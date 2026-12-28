import AppKit
import SwiftUI

/// 自定义细悬浮滚动条（基于 AppKit `NSScroller`）：
/// - 强制使用 `.overlay` 悬浮样式，彻底消除外接鼠标或“始终显示滚动条”系统设置下的 15pt 灰底槽道；
/// - 滚动时呈 4.5pt 青色半透细囊，静止 0.85s 后轻柔淡出回到纸面；
/// - 鼠标贴近右缘 14pt 热区或拖拽时顺滑展宽至 6.5pt 并浮现极淡纸槽，随手可拖、零布局抖动；
/// - 自动跟随日间 / 夜间外观切换，并监听系统滚动条偏好变更防止回退 `.legacy`。
final class PaperScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat {
        14
    }

    private(set) var visualAlpha: CGFloat = 0
    private var targetAlpha: CGFloat = 0
    private var expandProgress: CGFloat = 0
    private var targetExpand: CGFloat = 0
    private var isHovering = false
    private var isDragging = false
    private var trackingArea: NSTrackingArea?
    private var fadeTimer: Timer?
    private var animationTimer: Timer?
    private var lastScrollY: CGFloat?

    var reduceMotion = false {
        didSet {
            if reduceMotion && !oldValue { animate(toAlpha: targetAlpha, expand: targetExpand) }
        }
    }

    var isScrollable: Bool {
        isEnabled && knobProportion > 0 && knobProportion < 0.998
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isScrollable ? super.hitTest(point) : nil
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    deinit {
        fadeTimer?.invalidate()
        animationTimer?.invalidate()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard isScrollable else { return }
        isHovering = true
        fadeTimer?.invalidate()
        animate(toAlpha: 1, expand: 1)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovering = false
        if !isDragging {
            animate(toAlpha: visualAlpha, expand: 0)
            scheduleFadeOut(delay: 0.35)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isScrollable else {
            super.mouseDown(with: event)
            return
        }
        isDragging = true
        fadeTimer?.invalidate()
        animate(toAlpha: 1, expand: 1)
        super.mouseDown(with: event)
        isDragging = false
        if !isHovering {
            animate(toAlpha: 1, expand: 0)
            scheduleFadeOut(delay: 0.65)
        }
    }

    /// 由宿主 ScrollView 滚动位置变化触发，仅在发生真实垂直位移时点亮。
    func handleScrollOffsetChanged(_ y: CGFloat) {
        guard isScrollable else {
            lastScrollY = y
            if visualAlpha > 0 { animate(toAlpha: 0, expand: 0) }
            return
        }
        if let prev = lastScrollY, abs(prev - y) < 0.5 { return }
        lastScrollY = y
        fadeTimer?.invalidate()
        animate(toAlpha: 1, expand: isHovering || isDragging ? 1 : 0)
        if !isHovering && !isDragging {
            scheduleFadeOut(delay: 0.85)
        }
    }

    /// 供测试或强制展示时点亮检查。
    func revealForInspection(expanded: Bool = false) {
        fadeTimer?.invalidate()
        animationTimer?.invalidate()
        animationTimer = nil
        visualAlpha = isScrollable ? 1 : 0
        targetAlpha = visualAlpha
        expandProgress = expanded ? 1 : 0
        targetExpand = expandProgress
        needsDisplay = true
    }

    private func scheduleFadeOut(delay: TimeInterval) {
        fadeTimer?.invalidate()
        fadeTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self, !self.isHovering, !self.isDragging else { return }
            self.animate(toAlpha: 0, expand: 0)
        }
        if let fadeTimer {
            RunLoop.main.add(fadeTimer, forMode: .common)
        }
    }

    private func animate(toAlpha: CGFloat, expand: CGFloat) {
        targetAlpha = toAlpha
        targetExpand = expand
        if reduceMotion {
            animationTimer?.invalidate()
            animationTimer = nil
            visualAlpha = toAlpha
            expandProgress = expand
            needsDisplay = true
            return
        }
        guard animationTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            let alphaSpeed: CGFloat = self.targetAlpha > self.visualAlpha ? 0.34 : 0.14
            let expandSpeed: CGFloat = 0.28
            self.visualAlpha += (self.targetAlpha - self.visualAlpha) * alphaSpeed
            self.expandProgress += (self.targetExpand - self.expandProgress) * expandSpeed

            if abs(self.targetAlpha - self.visualAlpha) < 0.01 { self.visualAlpha = self.targetAlpha }
            if abs(self.targetExpand - self.expandProgress) < 0.01 { self.expandProgress = self.targetExpand }
            self.needsDisplay = true

            if self.visualAlpha == self.targetAlpha && self.expandProgress == self.targetExpand {
                t.invalidate()
                self.animationTimer = nil
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isScrollable, visualAlpha > 0.005 else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        // 1. 仅在悬停或拖拽时显现极淡纸槽，平时完全无槽无边框
        if expandProgress > 0.02 {
            let trackWidth: CGFloat = 8.5
            let trackX = bounds.maxX - trackWidth - 2.5
            let trackRect = NSRect(
                x: trackX,
                y: bounds.minY + 6,
                width: trackWidth,
                height: max(0, bounds.height - 12)
            )
            if trackRect.height > 12 {
                let trackColor = Palette.nsTeal.withAlphaComponent((isDark ? 0.09 : 0.06) * expandProgress * visualAlpha)
                trackColor.setFill()
                NSBezierPath(roundedRect: trackRect, xRadius: trackWidth / 2, yRadius: trackWidth / 2).fill()
            }
        }

        // 2. 胶囊滑块（滚动态 4.5pt -> 悬停/拖拽态 6.5pt）
        let rawKnob = rect(for: .knob)
        guard rawKnob.height > 0 else { return }

        let vInset: CGFloat = 6
        let trackMinY = bounds.minY + vInset
        let trackMaxY = bounds.maxY - vInset
        let availableH = max(0, trackMaxY - trackMinY)
        guard availableH > 8 else { return }

        let minKnobH: CGFloat = min(28, availableH * 0.45)
        let knobH = max(minKnobH, min(rawKnob.height, availableH))
        let maxTravel = max(0, availableH - knobH)
        let knobY = trackMinY + maxTravel * CGFloat(doubleValue)

        let knobW: CGFloat = 4.5 + 2.0 * expandProgress
        let rightMargin: CGFloat = 3.5
        let knobRect = NSRect(
            x: bounds.maxX - knobW - rightMargin,
            y: knobY,
            width: knobW,
            height: knobH
        )

        let baseAlpha: CGFloat
        if isDragging {
            baseAlpha = isDark ? 0.68 : 0.62
        } else {
            let restAlpha: CGFloat = isDark ? 0.34 : 0.28
            let hoverAlpha: CGFloat = isDark ? 0.54 : 0.48
            baseAlpha = restAlpha + (hoverAlpha - restAlpha) * expandProgress
        }

        let fillColor = Palette.nsTeal.withAlphaComponent(baseAlpha * visualAlpha)
        let haloColor = Palette.nsPaper.withAlphaComponent((isDark ? 0.42 : 0.48) * visualAlpha)

        let pill = NSBezierPath(roundedRect: knobRect, xRadius: knobW / 2, yRadius: knobW / 2)
        fillColor.setFill()
        pill.fill()

        haloColor.setStroke()
        pill.lineWidth = 0.5
        pill.stroke()
    }
}

final class PaperScrollStyle {
    private weak var scrollView: NSScrollView?
    private var boundsObserver: NSObjectProtocol?
    private var sizeObserver: NSObjectProtocol?
    private var styleObserver: NSObjectProtocol?
    private var checkPending = false
    var reduceMotion = false {
        didSet { (scrollView?.verticalScroller as? PaperScroller)?.reduceMotion = reduceMotion }
    }

    func attach(to scrollView: NSScrollView) {
        if self.scrollView !== scrollView {
            detach()
            self.scrollView = scrollView
            scrollView.contentView.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self, weak scrollView] _ in
                guard let scrollView else { return }
                if let scroller = scrollView.verticalScroller as? PaperScroller {
                    scroller.handleScrollOffsetChanged(scrollView.contentView.bounds.origin.y)
                }
                self?.checkStyleLater()
            }
            scrollView.contentView.postsFrameChangedNotifications = true
            sizeObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: scrollView.contentView, queue: .main
            ) { [weak self] _ in self?.checkStyleLater() }
            styleObserver = NotificationCenter.default.addObserver(
                forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in self?.checkStyleLater() }
        }
        ensureStyled(scrollView)
    }

    private func checkStyleLater() {
        guard !checkPending, let scroll = scrollView, needsStyle(scroll) else { return }
        checkPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.checkPending = false
            if let scroll = self.scrollView, self.needsStyle(scroll) { self.ensureStyled(scroll) }
        }
    }

    private func needsStyle(_ scroll: NSScrollView) -> Bool {
        scroll.scrollerStyle != .overlay || (scroll.hasVerticalScroller && !(scroll.verticalScroller is PaperScroller))
    }

    private func ensureStyled(_ scrollView: NSScrollView) {
        guard self.scrollView === scrollView else { return }
        if scrollView.scrollerStyle != .overlay {
            scrollView.scrollerStyle = .overlay
        }
        if scrollView.drawsBackground { scrollView.drawsBackground = false }
        if scrollView.hasVerticalScroller {
            if !(scrollView.verticalScroller is PaperScroller) {
                scrollView.verticalScroller = PaperScroller()
                scrollView.tile()
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
            (scrollView.verticalScroller as? PaperScroller)?.reduceMotion = reduceMotion
            if scrollView.autohidesScrollers { scrollView.autohidesScrollers = false }
        }
        if scrollView.hasHorizontalScroller {
            scrollView.hasHorizontalScroller = false
        }
    }

    func detach() {
        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
            self.boundsObserver = nil
        }
        if let styleObserver {
            NotificationCenter.default.removeObserver(styleObserver)
            self.styleObserver = nil
        }
        if let sizeObserver {
            NotificationCenter.default.removeObserver(sizeObserver)
            self.sizeObserver = nil
        }
        scrollView = nil
    }

    deinit { detach() }
}

/// 将 `PaperScroller` 绑定到宿主 SwiftUI `ScrollView` 背后的 `NSScrollView`。
private struct PaperScrollInstaller: NSViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeCoordinator() -> PaperScrollStyle { PaperScrollStyle() }

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        nsView.coordinator = context.coordinator
        context.coordinator.reduceMotion = reduceMotion
        nsView.attachIfNeeded()
    }

    final class BridgeView: NSView {
        weak var coordinator: PaperScrollStyle?
        private var attachmentPending = false

        override var isOpaque: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attachIfNeeded()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            attachIfNeeded()
        }

        func attachIfNeeded() {
            guard !attachmentPending else { return }
            attachmentPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.attachmentPending = false
                guard let scroll = self.enclosingScrollView else { return }
                self.coordinator?.attach(to: scroll)
            }
        }
    }
}

extension View {
    /// 放置于 SwiftUI `ScrollView` 内容视图上，将其底层 `NSScrollView` 换成细悬浮滚动条。
    func paperScrollbars() -> some View {
        background(PaperScrollInstaller().allowsHitTesting(false))
    }
}
