import SwiftUI
import UIKit

/// 固定顶栏：浮标记号、查找、设置。接近完全收起时底色变纸面。
struct HomeTopBar: View {
    let sea: SeaController
    var accessibilityCovered = false
    let onSearch: () -> Void
    let onSettings: () -> Void

    var body: some View {
        let progress = sea.progress
        let color = progress >= 0.85 ? Tide.ink : Tide.onSky
        HStack(spacing: 0) {
            FubiaoMark(line: color, body: Tide.rust).frame(width: 28, height: 28)
            Text("浮标")
                .tideFont(19, .semibold)
                .foregroundStyle(color)
                .padding(.leading, 8)
                .accessibilityAddTraits(.isHeader)
                .accessibilityValue(sea.collapsed ? "海面已收起" : "海面已展开")
                .accessibilityAction(named: Text(sea.collapsed ? "展开海面" : "收起海面")) {
                    sea.settle(collapsed: !sea.collapsed)
                }
                .accessibilityHidden(accessibilityCovered)
            Spacer()
            button(.search, label: "查找", color: color, action: onSearch)
                .accessibilityIdentifier("topbar.search")
                .accessibilityHidden(accessibilityCovered)
            button(.gear, label: "设置", color: color, action: onSettings)
                .accessibilityIdentifier("topbar.settings")
                .accessibilityHidden(accessibilityCovered)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.leading, Tide.pageMargin)
        .padding(.trailing, 8)
        .frame(height: 52)
        .background(Tide.paper.opacity(min(max((progress - 0.72) / 0.28, 0), 1)).ignoresSafeArea(edges: [.top, .horizontal]))
    }

    private func button(_ glyph: TideGlyph, label: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            TideIcon(glyph, size: 22).foregroundStyle(color).frame(width: 48, height: 48)
        }
        .buttonStyle(TidePressStyle(shape: AnyShape(Circle())))
        .accessibilityLabel(label)
    }
}

/// 海面文字里时间和标题在首页坐标里的实测位置，落进列表的过渡从这里出发。
@Observable
final class SeaAnchors {
    var time = CGRect.zero
    var title = CGRect.zero
}

/// 海面上的文字与动作：左边距 20，最宽不碰日头。
struct SeaHeadlineView: View {
    let headline: HomeHeadline
    let welcomeDate: String?
    let sea: SeaController
    /// 这条会落进当前列表第一行（否则整块按行程淡出）。
    let carries: Bool
    let busy: Bool
    /// 撤销凭证还没过期。
    let canUndo: Bool
    let anchors: SeaAnchors
    let onOpen: (UUID) -> Void
    let onTodos: () -> Void
    let onComplete: (UUID) -> Void
    let onReschedule: (UUID) -> Void
    let onUndo: () -> Void
    var onMore: (UUID, CGRect?) -> Void = { _, _ in }
    @State private var heroFrame = CGRect.zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let progress = sea.progress
        let flying = carries && !reduceMotion
        content(progress: progress, flying: flying)
            .opacity(flying ? 1 : max(0, 1 - progress / 0.6))
            .offset(y: -sea.offset * 0.16)
            .allowsHitTesting(progress < 0.5)
            .accessibilityHidden(progress > 0.99)
            // 从海面文字和按钮上起手的竖滑同样收放海景。
            .simultaneousGesture(drag)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { value in
                guard abs(value.translation.height) > abs(value.translation.width) else { return }
                HeaderDrag.shared.move(value, sea: sea)
            }
            .onEnded { value in HeaderDrag.shared.end(value, sea: sea) }
    }

    @ViewBuilder private func content(progress: Double, flying: Bool) -> some View {
        if let welcomeDate {
            plain(label: welcomeDate, title: "你好，\n欢迎用浮标")
        } else {
            switch headline.kind {
            case .quiet: plain(label: headline.label, title: headline.title)
            case .justDone: justDone
            case .today, .overdue: record(progress: progress, flying: flying)
            }
        }
    }

    private func plain(label: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).tideFont(12.5, .semibold).foregroundStyle(Tide.onSkyTeal)
            Text(title).tideFont(23, .semibold).foregroundStyle(Tide.onSky).accessibilityAddTraits(.isHeader)
        }
    }

    private var justDone: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TideIcon(.tick, size: 13, weight: 3)
                    .foregroundStyle(Tide.onFill)
                    .frame(width: 22, height: 22)
                    .background(Tide.fill, in: Circle())
                Text(headline.label).tideFont(13.5, .semibold).foregroundStyle(Tide.onSkyTeal).lineLimit(1)
            }
            Text(headline.title).tideFont(23, .semibold).foregroundStyle(Tide.onSky).accessibilityAddTraits(.isHeader)
            if canUndo {
                Button(action: onUndo) {
                    HStack(spacing: 6) {
                        TideIcon(.history, size: 16)
                        Text("撤销完成").tideFont(15, .semibold)
                    }
                    .foregroundStyle(Tide.onSkyTeal)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 48)
                }
                .buttonStyle(TidePressStyle(shape: AnyShape(RoundedRectangle(cornerRadius: 12))))
                .offset(x: -8)
            }
        }
    }

    private func record(progress: Double, flying: Bool) -> some View {
        let labelColor = headline.due ? Tide.onSkyDue : Tide.onSkyTeal
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    TideIcon(.bell, size: 13.5)
                    Text(headline.label).tideFont(12.5, .semibold).lineLimit(1)
                }
                .foregroundStyle(labelColor)
                if headline.more > 0 {
                    Button(action: onTodos) {
                        Text("还有 \(headline.more) 条")
                            .tideFont(12.5, .semibold)
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(Tide.onSkyLink)
                            .padding(.horizontal, 6)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(TidePressStyle(shape: AnyShape(RoundedRectangle(cornerRadius: 10))))
                }
            }
            .frame(minHeight: 28)
            .opacity(flying ? max(0, 1 - progress * 3) : 1)

            // 时间和标题整块可点，进待办详情；按住出菜单。
            VStack(alignment: .leading, spacing: 0) {
                Num(headline.time, size: 48)
                    .tracking(-1.4)
                    .foregroundStyle(Tide.onSky)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("home")) } action: {
                        if sea.progress < 0.001 { anchors.time = $0 }
                    }
                Text(headline.title)
                    .tideFont(17, .semibold)
                    .foregroundStyle(Tide.onSky)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("home")) } action: {
                        if sea.progress < 0.001 { anchors.title = $0 }
                    }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { heroFrame = $0 }
            .onTapGesture { headline.itemID.map(onOpen) }
            .onLongPressGesture(minimumDuration: 0.34) {
                if let id = headline.itemID { onMore(id, heroFrame.height > 0 ? heroFrame : nil) }
            }
            // 过渡途中由飞行层画这两行字。
            .opacity(flying && progress > 0.001 ? 0 : 1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(headline.label)，\(headline.time)，\(headline.title)")
            .accessibilityHint("打开待办")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { headline.itemID.map(onOpen) }
            .accessibilityAction(named: "更多操作") {
                if let id = headline.itemID { onMore(id, heroFrame.height > 0 ? heroFrame : nil) }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { actions }
                VStack(alignment: .leading, spacing: 2) { actions }
            }
            .padding(.top, 6)
            .opacity(flying ? max(0, 1 - progress * 4) : 1)
        }
    }

    @ViewBuilder private var actions: some View {
        TidePill(title: "完成", glyph: .tick, enabled: !busy, minHeight: 44) { headline.itemID.map(onComplete) }
            .fixedSize()
        Button { headline.itemID.map(onReschedule) } label: {
            HStack(spacing: 5) {
                TideIcon(.clock, size: 15, weight: 1.6)
                Text("改时间").tideFont(14, .semibold)
            }
            .foregroundStyle(Tide.onSkyLink)
            .padding(.horizontal, 8)
            .frame(minHeight: 48)
            .fixedSize()
        }
        .buttonStyle(TidePressStyle())
        .disabled(busy)
    }
}

/// 把 SwiftUI 拖动的累计位移换成逐步位移。
@MainActor
private final class HeaderDrag {
    static let shared = HeaderDrag()
    private var last: CGFloat?
    /// 上一次手势被系统取消时没有结束回调，靠起点认出新手势。
    private var origin = CGPoint.zero

    func move(_ value: DragGesture.Value, sea: SeaController) {
        if last == nil || origin != value.startLocation {
            origin = value.startLocation
            sea.gestureStart()
            last = value.translation.height
            return
        }
        let delta = (last ?? 0) - value.translation.height
        last = value.translation.height
        sea.dragHeader(delta, velocity: -value.velocity.height)
    }

    func end(_ value: DragGesture.Value, sea: SeaController) {
        guard last != nil else { return }
        last = nil
        sea.release(velocity: -value.velocity.height)
    }
}

/// 海面空白处的手势：浮标抢点按、横拨和长按拖，竖滑照旧给海景。浮标不进读屏。
struct SeaTouch: UIViewRepresentable {
    let driver: BuoyDriver
    let sea: SeaController
    var enabled: Bool

    func makeUIView(context: Context) -> SeaTouchView { SeaTouchView() }

    func updateUIView(_ view: SeaTouchView, context: Context) {
        view.driver = driver
        view.sea = sea
        view.enabled = enabled
    }

    final class SeaTouchView: UIView {
        var driver: BuoyDriver?
        var sea: SeaController?
        var enabled = true

        private var start = CGPoint.zero
        private var lastY: CGFloat = 0
        private var lastTime: TimeInterval = 0
        private var velocity: CGFloat = 0
        private var press = SeaPress.undecided
        private var onBuoy = false
        private var tracking: UITouch?
        private var hold: Task<Void, Never>?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isAccessibilityElement = false
            accessibilityElementsHidden = true
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        /// 触点换到海景画布坐标：画布顶在屏幕顶，收起时上移一半位移。
        private func canvasPoint(_ touch: UITouch) -> CGPoint {
            let point = touch.location(in: nil)
            return CGPoint(x: point.x, y: point.y + (sea?.offset ?? 0) * 0.5)
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard tracking == nil, enabled, let touch = touches.first, let driver, let sea else { return }
            tracking = touch
            start = touch.location(in: nil)
            lastY = start.y
            lastTime = touch.timestamp
            velocity = 0
            press = .undecided
            onBuoy = driver.visible && sea.offset < 30
                && driver.spot.hits(canvasPoint(touch), waterline: driver.waterline, body: driver.body)
            guard onBuoy else { return }
            hold = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, let self, self.press == .undecided else { return }
                self.press = .grab
                self.driver?.grab()
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = tracking, touches.contains(touch), let sea, let driver else { return }
            let point = touch.location(in: nil)
            let dx = point.x - start.x, dy = point.y - start.y
            if press == .undecided {
                press = SeaPress.classify(dx: dx, dy: dy, onBuoy: onBuoy)
                if press != .undecided { hold?.cancel() }
                if press == .grab { driver.grab() }
                if press == .vertical {
                    sea.gestureStart()
                    lastY = point.y
                    lastTime = touch.timestamp
                }
            }
            switch press {
            case .grab:
                driver.drag(dx: dx, dy: dy)
            case .vertical:
                let delta = lastY - point.y
                let elapsed = touch.timestamp - lastTime
                if elapsed > 0 { velocity = delta / elapsed }
                lastY = point.y
                lastTime = touch.timestamp
                sea.dragHeader(delta, velocity: velocity)
            case .undecided:
                break
            }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = tracking, touches.contains(touch) else { return }
            if press == .undecided, hypot(touch.location(in: nil).x - start.x, touch.location(in: nil).y - start.y) <= SeaPress.slop {
                tap(canvasPoint(touch))
            }
            finish(velocity: velocity)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = tracking, touches.contains(touch) else { return }
            finish(velocity: 0)
        }

        private func tap(_ point: CGPoint) {
            guard let driver, let sea, driver.visible else { return }
            if onBuoy {
                // 点左边往右歪，点右边往左歪。
                driver.dip(side: min(max((driver.spot.x - point.x) / 14, -1), 1))
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } else if point.y >= driver.horizon && sea.offset < 5 {
                driver.ripple(x: point.x, y: point.y, distance: driver.spot.x - point.x)
            }
        }

        private func finish(velocity: CGFloat) {
            hold?.cancel()
            hold = nil
            if press == .grab { driver?.release() }
            if press == .vertical { sea?.release(velocity: velocity) }
            press = .undecided
            tracking = nil
        }
    }
}
