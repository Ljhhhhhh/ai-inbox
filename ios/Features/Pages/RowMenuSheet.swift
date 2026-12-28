import SwiftUI
import UIKit

/// 列表里长按一条记录能做的事。只放做完即走的几项，细改仍进详情。
enum RowAction: Hashable {
    case done, time, cancelReminder, retry, toTask, toIdea, archive(Bool), share, delete

    static func available(for item: InboxItem, archived: Bool, canRetry: Bool) -> [RowAction] {
        var actions: [RowAction] = []
        let open = item.completedAt == nil && !item.setAside
        if item.isTodo && open {
            actions += [.done, .time]
            if item.reminderAt != nil { actions.append(.cancelReminder) }
        }
        if canRetry && (item.activity?.retryStage != nil || item.transcript?.state == .failed) { actions.append(.retry) }
        // 带着提醒的记录改成想法后仍算待办，所以先取消提醒才给改。
        if open && item.reminderAt == nil {
            if item.kind == .task { actions.append(.toIdea) }
            if item.kind == .idea || item.kind == .note { actions.append(.toTask) }
        }
        return actions + [.archive(!archived), .share, .delete]
    }

    func title(for item: InboxItem) -> String {
        switch self {
        case .done: "做完了"
        case .time: item.reminderAt == nil ? "定个提醒时间" : "改时间"
        case .cancelReminder: "取消提醒"
        case .retry: "重试"
        case .toTask: "改为待办"
        case .toIdea: "改为想法"
        case .archive(let value): value ? "归档" : "移回来"
        case .share: "分享"
        case .delete: "删掉"
        }
    }

    var glyph: TideGlyph {
        switch self {
        case .done: .tick
        case .time: .clock
        case .cancelReminder: .cancel
        case .retry: .history
        case .toTask: .task
        case .toIdea: .idea
        case .archive: .archive
        case .share: .share
        case .delete: .trash
        }
    }

    var identifier: String {
        switch self {
        case .done: "rowMenu.done"
        case .time: "rowMenu.time"
        case .cancelReminder: "rowMenu.cancelReminder"
        case .retry: "rowMenu.retry"
        case .toTask: "rowMenu.toTask"
        case .toIdea: "rowMenu.toIdea"
        case .archive: "rowMenu.archive"
        case .share: "rowMenu.share"
        case .delete: "rowMenu.delete"
        }
    }
}

/// 方案 B 浮起记录卡 + 就地气泡的位置计算（纯函数，供单测验证）。
struct RowMenuPlacement: Equatable {
    let startCardY: CGFloat
    let cardY: CGFloat
    let menuY: CGFloat
    let menuX: CGFloat
    let flipped: Bool
    let maxMenuHeight: CGFloat

    static func compute(
        anchor: CGRect?,
        viewport: CGSize,
        safeTop: CGFloat,
        safeBottom: CGFloat,
        cardHeight: CGFloat,
        menuHeight: CGFloat,
        menuWidth: CGFloat,
        gap: CGFloat = 10,
        edgeInset: CGFloat = 14
    ) -> RowMenuPlacement {
        let topBound = safeTop + 12
        let bottomBound = max(topBound + 120, viewport.height - safeBottom - 14)
        let availableHeight = bottomBound - topBound
        let clampedMenuMax = max(140, availableHeight - cardHeight - gap)
        let effectiveMenuH = min(menuHeight, clampedMenuMax)
        let totalHeight = cardHeight + gap + effectiveMenuH

        let naturalCardY: CGFloat
        if let anchor, anchor.height > 0 {
            // 海面大字块比行卡高，向下微贴让浮起卡留在主视觉区域内。
            let inset = anchor.height > cardHeight + 36 ? min(14, (anchor.height - cardHeight) * 0.25) : 0
            naturalCardY = anchor.minY + inset
        } else {
            naturalCardY = topBound + max(0, (availableHeight - totalHeight) * 0.42)
        }

        let roomBelow = bottomBound - (naturalCardY + cardHeight + gap)
        let roomAbove = (naturalCardY - gap) - topBound
        let flipped = roomBelow < effectiveMenuH && roomAbove > roomBelow

        let cardY: CGFloat
        let menuY: CGFloat
        if flipped {
            let minCardY = topBound + effectiveMenuH + gap
            let maxCardY = max(minCardY, bottomBound - cardHeight)
            cardY = min(max(naturalCardY, minCardY), maxCardY)
            menuY = max(topBound, cardY - gap - effectiveMenuH)
        } else {
            let maxCardY = max(topBound, bottomBound - totalHeight)
            cardY = min(max(naturalCardY, topBound), maxCardY)
            menuY = cardY + cardHeight + gap
        }

        let startCardY = anchor.map { $0.minY } ?? cardY
        let menuX = min(edgeInset, max(0, viewport.width - menuWidth - edgeInset))
        return RowMenuPlacement(
            startCardY: startCardY,
            cardY: cardY,
            menuY: menuY,
            menuX: menuX,
            flipped: flipped,
            maxMenuHeight: clampedMenuMax
        )
    }
}

/// 菜单内按钮的弹性按压手感：按下轻缩并 120 ms 变色，松手弹性回位。
private struct MenuSpringPressStyle: ButtonStyle {
    var shape: AnyShape
    var base: Color
    var pressed: Color? = nil
    var pressedScale: CGFloat = 0.96
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(shape.fill(configuration.isPressed && pressed != nil ? pressed! : base))
            .overlay(shape.fill(Tide.ink.opacity(configuration.isPressed && pressed == nil ? 0.06 : 0)))
            .contentShape(shape)
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.74), value: configuration.isPressed)
    }
}

/// 方案 B：长按记录就地浮起为实体卡片，紧邻展开浮标风格紧凑气泡菜单。
struct RowMenuOverlay: View {
    let item: InboxItem
    let row: HomeRow
    let dates: HomeDates
    let actions: [RowAction]
    let anchor: CGRect?
    let onAction: (RowAction) -> Void
    let onQuickTime: (Date) -> Void
    let onDismiss: () -> Void

    @State private var backdropAlpha: Double = 0
    @State private var cardProgress: CGFloat = 0
    @State private var menuProgress: CGFloat = 0
    @State private var closing = false
    @State private var cardHeight: CGFloat = 76
    @State private var menuHeight: CGFloat = 240
    @State private var dragOffset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    private var quickActions: [RowAction] {
        actions.filter {
            switch $0 {
            case .done, .toTask, .archive, .share: true
            default: false
            }
        }
    }

    private var secondaryActions: [RowAction] {
        actions.filter {
            switch $0 {
            case .retry, .cancelReminder, .toIdea: true
            default: false
            }
        }
    }

    private var showsQuickTime: Bool { actions.contains(.time) }
    private var showsDelete: Bool { actions.contains(.delete) }

    var body: some View {
        GeometryReader { proxy in
            let viewport = proxy.size
            let origin = proxy.frame(in: .global).origin
            let localAnchor = anchor.map {
                CGRect(x: $0.minX - origin.x, y: $0.minY - origin.y, width: $0.width, height: $0.height)
            }
            let edgeInset: CGFloat = 14
            let menuWidth = typeSize.isAccessibilitySize
                ? max(260, viewport.width - edgeInset * 2)
                : min(280, viewport.width - edgeInset * 2)
            let placement = RowMenuPlacement.compute(
                anchor: localAnchor,
                viewport: viewport,
                safeTop: proxy.safeAreaInsets.top,
                safeBottom: proxy.safeAreaInsets.bottom,
                cardHeight: cardHeight,
                menuHeight: menuHeight,
                menuWidth: menuWidth,
                gap: 10,
                edgeInset: edgeInset
            )
            let currentCardY = placement.startCardY + (placement.cardY - placement.startCardY) * cardProgress + dragOffset
            let cardScale: CGFloat = reduceMotion ? 1 : (0.965 + 0.05 * cardProgress)
            let menuScale: CGFloat = reduceMotion ? 1 : (0.86 + 0.14 * menuProgress)
            let menuShiftY: CGFloat = reduceMotion ? 0 : (placement.flipped ? 10 : -10) * (1 - menuProgress)
            let menuOpacity = Double(min(max(menuProgress * 1.4, 0), 1))

            ZStack(alignment: .topLeading) {
                // 柔和虚化 + 海岸暗幕，点击空白收起。
                ZStack {
                    Rectangle().fill(.ultraThinMaterial).opacity(backdropAlpha * 0.72)
                    Tide.scrim.opacity(backdropAlpha)
                }
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismiss(then: nil) }
                .accessibilityLabel("关闭菜单")
                .accessibilityAddTraits(.isButton)

                // 浮起记录卡：从原行精确位置弹起。
                liftedCard
                    .frame(width: max(200, viewport.width - edgeInset * 2), alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: {
                        if $0 > 0 { cardHeight = $0 }
                    }
                    .scaleEffect(cardScale, anchor: .center)
                    .opacity(Double(min(max(cardProgress * 1.8, 0), 1)))
                    .offset(x: edgeInset, y: currentCardY)
                    .gesture(dismissDrag(flipped: placement.flipped))

                // 就地气泡菜单：从浮起卡片边缘定向弹性展开。
                popover(maxHeight: placement.maxMenuHeight)
                    .frame(width: menuWidth, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: {
                        if $0 > 0 { menuHeight = $0 }
                    }
                    .scaleEffect(menuScale, anchor: UnitPoint(x: 0.22, y: placement.flipped ? 1 : 0))
                    .opacity(menuOpacity)
                    .offset(x: placement.menuX, y: placement.menuY + menuShiftY + dragOffset * 0.65)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { dismiss(then: nil) }
        .onAppear { open() }
    }

    private var liftedCard: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return HStack(alignment: .center, spacing: 12) {
            KindTile(
                glyph: row.isTodo ? .task : row.kind.glyph,
                ink: row.due ? Tide.dueInk : row.isTodo ? Tide.taskInk : row.kind.tileInk,
                background: row.due ? Tide.dueBG : row.isTodo ? Tide.taskBG : row.kind.tileBackground,
                done: row.done && row.isTodo,
                size: 40
            )
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title)
                    .tideFont(15.5, row.done ? .medium : .semibold)
                    .strikethrough(row.done)
                    .foregroundStyle(row.done ? Tide.sub : Tide.ink)
                    .lineLimit(2)
                cardSubtitle
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Tide.raised, in: shape)
        .overlay(shape.stroke(Tide.stroke, lineWidth: 1))
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.44 : 0.16),
            radius: 22 * cardProgress,
            x: 0,
            y: 10 * cardProgress
        )
    }

    @ViewBuilder private var cardSubtitle: some View {
        if let activity = row.activity {
            HStack(spacing: 5) {
                Circle().fill(activity.running ? Tide.teal : Tide.rust).frame(width: 6, height: 6)
                Text(activity.text).tideFont(12.5, .medium).lineLimit(1)
            }
            .foregroundStyle(activity.running ? Tide.teal : Tide.rust)
        } else if let remind = item.reminderAt, row.isTodo, !row.done {
            HStack(spacing: 4) {
                TideIcon(.bell, size: 12.5, weight: 2)
                Text("\(dates.headline(remind)) 提醒").tideFont(12.5, .medium).lineLimit(1)
            }
            .foregroundStyle(row.due ? Tide.rust : Tide.teal)
        } else if !row.excerpt.isEmpty {
            Text(row.excerpt).tideFont(12.5).foregroundStyle(Tide.sub).lineLimit(1)
        } else if row.isTodo, !row.done {
            Text("待办 · 没定提醒时间").tideFont(12.5).foregroundStyle(Tide.sub).lineLimit(1)
        } else if !row.time.isEmpty {
            Text(row.time).tideFont(12.5).foregroundStyle(Tide.sub).lineLimit(1)
        }
    }

    private func popover(maxHeight: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                if !quickActions.isEmpty {
                    quickBar
                    Tide.line.frame(height: 1)
                }
                if showsQuickTime {
                    quickTimeStrip
                    Tide.line.frame(height: 1)
                }
                ForEach(Array(secondaryActions.enumerated()), id: \.element) { index, action in
                    if index > 0 { Tide.line.frame(height: 1).padding(.leading, 14) }
                    menuRow(action)
                }
                if showsDelete {
                    if !secondaryActions.isEmpty { Tide.line.frame(height: 1) }
                    menuRow(.delete)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(Tide.raised, in: shape)
        .clipShape(shape)
        .overlay(shape.stroke(Tide.stroke, lineWidth: 1))
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.5 : 0.19),
            radius: 24 * menuProgress,
            x: 0,
            y: 12 * menuProgress
        )
    }

    private var quickBar: some View {
        let count = quickActions.count
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: typeSize.isAccessibilitySize ? min(2, count) : count)
        return LazyVGrid(columns: columns, spacing: 6) {
            ForEach(quickActions, id: \.self) { action in
                let isPrimary = action == .done
                let isPromote = action == .toTask
                let bg = isPrimary ? Tide.fill : isPromote ? Tide.mint : Tide.field
                let pressed = isPrimary ? Tide.fillPressed : nil
                let ink = isPrimary ? Tide.onFill : isPromote ? Tide.teal : Tide.ink
                Button {
                    triggerHaptic(for: action)
                    dismiss { onAction(action) }
                } label: {
                    VStack(spacing: 4) {
                        TideIcon(action.glyph, size: 18, weight: isPrimary ? 2.4 : 1.9)
                        Text(action.title(for: item))
                            .tideFont(12.5, isPrimary || isPromote ? .semibold : .medium)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                    .foregroundStyle(ink)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 6)
                }
                .buttonStyle(MenuSpringPressStyle(
                    shape: AnyShape(RoundedRectangle(cornerRadius: 14, style: .continuous)),
                    base: bg,
                    pressed: pressed,
                    pressedScale: 0.95
                ))
                .accessibilityIdentifier(action.identifier)
            }
        }
        .padding(10)
    }

    private var quickTimeStrip: some View {
        let choices = dates.rescheduleChoices()
        let colCount = typeSize.isAccessibilitySize ? 2 : (choices.count + 1)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 5), count: max(1, colCount))
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                TideIcon(.clock, size: 13, weight: 2).foregroundStyle(Tide.sub)
                Text(item.reminderAt == nil ? "定个提醒时间" : "改时间")
                    .tideFont(12, .semibold)
                    .foregroundStyle(Tide.sub)
                Spacer(minLength: 4)
                if let remind = item.reminderAt {
                    Text(dates.headline(remind))
                        .tideFont(12, .medium)
                        .foregroundStyle(Tide.teal)
                        .lineLimit(1)
                }
            }
            LazyVGrid(columns: columns, spacing: 5) {
                ForEach(Array(choices.enumerated()), id: \.offset) { _, choice in
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        dismiss { onQuickTime(choice.date) }
                    } label: {
                        VStack(spacing: 1) {
                            Text(choice.label == "一小时后" ? "1小时" : choice.label)
                                .tideFont(12, .semibold)
                                .foregroundStyle(Tide.ink)
                                .lineLimit(1)
                            Num(dates.clock(choice.date), size: 11)
                                .foregroundStyle(Tide.sub)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .padding(.horizontal, 2)
                    }
                    .buttonStyle(MenuSpringPressStyle(
                        shape: AnyShape(RoundedRectangle(cornerRadius: 11, style: .continuous)),
                        base: Tide.field,
                        pressed: Tide.mint,
                        pressedScale: 0.94
                    ))
                    .accessibilityLabel("\(choice.label)，\(dates.clock(choice.date))")
                }
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    dismiss { onAction(.time) }
                } label: {
                    VStack(spacing: 1) {
                        Text("自定")
                            .tideFont(12, .semibold)
                            .foregroundStyle(Tide.teal)
                            .lineLimit(1)
                        Text("选时间")
                            .tideFont(10.5, .medium)
                            .foregroundStyle(Tide.teal.opacity(0.85))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.horizontal, 2)
                }
                .buttonStyle(MenuSpringPressStyle(
                    shape: AnyShape(RoundedRectangle(cornerRadius: 11, style: .continuous)),
                    base: Tide.mint.opacity(0.65),
                    pressed: Tide.mint,
                    pressedScale: 0.94
                ))
                .accessibilityIdentifier(RowAction.time.identifier)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
    }

    private func menuRow(_ action: RowAction) -> some View {
        let isDanger = action == .delete
        let isRetry = action == .retry
        let textColor = isDanger || isRetry ? Tide.rust : Tide.ink
        let iconColor = isDanger || isRetry ? Tide.rust : Tide.sub
        return Button {
            triggerHaptic(for: action)
            dismiss { onAction(action) }
        } label: {
            HStack(spacing: 10) {
                TideIcon(action.glyph, size: 17, weight: isDanger ? 2.1 : 1.9)
                    .foregroundStyle(iconColor)
                Text(action.title(for: item))
                    .tideFont(14.5, isDanger ? .semibold : .medium)
                    .foregroundStyle(textColor)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        }
        .buttonStyle(MenuSpringPressStyle(
            shape: AnyShape(Rectangle()),
            base: .clear,
            pressed: isDanger ? Tide.err : nil,
            pressedScale: 0.985
        ))
        .accessibilityIdentifier(action.identifier)
    }

    private func dismissDrag(flipped: Bool) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard !closing else { return }
                let raw = value.translation.height
                dragOffset = raw * 0.42
            }
            .onEnded { value in
                guard !closing else { return }
                let threshold: CGFloat = 52
                let velocity = value.predictedEndTranslation.height - value.translation.height
                if abs(value.translation.height) > threshold || abs(velocity) > 160 {
                    dismiss(then: nil)
                } else {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.78)) {
                        dragOffset = 0
                    }
                }
            }
    }

    private func triggerHaptic(for action: RowAction) {
        switch action {
        case .delete:
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        case .done:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        default:
            UISelectionFeedbackGenerator().selectionChanged()
        }
    }

    private func open() {
        if reduceMotion {
            backdropAlpha = 1
            cardProgress = 1
            menuProgress = 1
            return
        }
        withAnimation(.easeOut(duration: 0.22)) {
            backdropAlpha = 1
        }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.74)) {
            cardProgress = 1
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(24))
            guard !closing else { return }
            withAnimation(.spring(response: 0.32, dampingFraction: 0.76)) {
                menuProgress = 1
            }
        }
    }

    private func dismiss(then action: (() -> Void)?) {
        guard !closing else { return }
        closing = true
        if reduceMotion {
            onDismiss()
            action?()
            return
        }
        withAnimation(.spring(response: 0.20, dampingFraction: 0.92)) {
            menuProgress = 0
        }
        withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
            cardProgress = 0
            dragOffset = 0
        }
        withAnimation(.easeOut(duration: 0.16)) {
            backdropAlpha = 0
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(175))
            onDismiss()
            action?()
        }
    }
}
