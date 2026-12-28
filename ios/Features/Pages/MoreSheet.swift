import SwiftUI
import UIKit

/// 详情页「更多」里能做的事。点一项先收起菜单再执行。
enum RecordAction: Equatable {
    case archive(Bool), bookmark(Bool), edit, share, read(Bool), curate, talk, drop, delete
}

/// 详情页左下角「更多」触发的浮标风格锚定气泡菜单（与安卓及列表长按方案 B 统一向上绽放与弹簧手感）。
struct MorePopover: View {
    let item: InboxItem
    /// 提炼好的文章才给标已读和未读。
    let canToggleRead: Bool
    /// 接了服务器接口才给放进知识库。
    var canCurate = false
    /// 已经有聊过的内容时，菜单里提供快捷回到对话的入口。
    var hasConversation = false
    /// 左下角「···」按钮在 `detail.space` 里的位置，用来让气泡和关闭 `×` 原位对齐。
    var anchor: CGRect? = nil
    let choose: (RecordAction) -> Void
    let onDismiss: () -> Void

    @State private var backdropAlpha: Double = 0
    @State private var menuProgress: CGFloat = 0
    @State private var dragOffset: CGFloat = 0
    @State private var closing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    private var droppable: Bool {
        item.kind == .task && item.completedAt == nil && !["paused", "dropped"].contains(item.taskStatus ?? "")
    }

    private var middleActions: [RecordAction] {
        var list: [RecordAction] = []
        if canCurate { list.append(.curate) }
        if hasConversation { list.append(.talk) }
        if canToggleRead { list.append(.read(item.unread)) }
        if droppable { list.append(.drop) }
        return list
    }

    var body: some View {
        GeometryReader { proxy in
            let edgeInset: CGFloat = 14
            let closeSize: CGFloat = 48
            let menuWidth = typeSize.isAccessibilitySize
                ? max(260, proxy.size.width - edgeInset * 2)
                : min(286, proxy.size.width - edgeInset * 2)
            let anchorLeft = anchor.map { max(edgeInset, min($0.minX, proxy.size.width - closeSize - edgeInset)) } ?? edgeInset
            let anchorBottom = anchor.map { max(8, proxy.size.height - $0.maxY) } ?? 8
            let cardBottom = anchorBottom + closeSize + 10
            let maxHeight = max(200, proxy.size.height - cardBottom - 16)
            let menuScale: CGFloat = reduceMotion ? 1 : (0.84 + 0.16 * menuProgress)
            let menuShiftY: CGFloat = reduceMotion ? 0 : 12 * (1 - menuProgress)
            let menuOpacity = Double(min(max(menuProgress * 1.4, 0), 1))

            ZStack(alignment: .bottomLeading) {
                // 柔和虚化 + 海岸暗幕，铺满整屏（含状态栏与底部安全区），点击空白弹性收起。
                ZStack {
                    Rectangle().fill(.ultraThinMaterial).opacity(backdropAlpha * 0.72)
                    Tide.scrim.opacity(backdropAlpha)
                }
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismiss(then: nil) }
                .accessibilityLabel("关闭菜单")
                .accessibilityAddTraits(.isButton)

                popoverCard(maxHeight: maxHeight)
                    .frame(width: menuWidth, alignment: .leading)
                    .scaleEffect(menuScale, anchor: UnitPoint(x: 0.12, y: 1.0))
                    .opacity(menuOpacity)
                    .padding(.leading, anchorLeft)
                    .padding(.bottom, cardBottom)
                    .offset(y: menuShiftY + dragOffset)
                    .gesture(dismissDrag)

                // 左下角浮起关闭锚点钮：在「···」原位变形为「×」，强化起手与收起的空间关联。
                Button { dismiss(then: nil) } label: {
                    TideIcon(.close, size: 16, weight: 2.0)
                        .foregroundStyle(Tide.ink)
                        .frame(width: closeSize, height: closeSize)
                }
                .buttonStyle(MoreSpringPressStyle(shape: AnyShape(Circle()), base: Tide.raised, pressedScale: 0.92))
                .overlay(Circle().stroke(Tide.stroke, lineWidth: 1))
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.45 : 0.16),
                    radius: 12 * menuProgress,
                    x: 0,
                    y: 4 * menuProgress
                )
                .scaleEffect(reduceMotion ? 1 : (0.90 + 0.10 * menuProgress))
                .rotationEffect(.degrees(reduceMotion ? 0 : Double(90 * menuProgress)))
                .opacity(Double(min(max(menuProgress * 1.6, 0), 1)))
                .padding(.leading, anchorLeft)
                .padding(.bottom, anchorBottom)
                .accessibilityLabel("关闭菜单")
                .accessibilityIdentifier("more.close")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { dismiss(then: nil) }
        .onAppear { open() }
    }

    private func popoverCard(maxHeight: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                topQuickGrid
                if !middleActions.isEmpty {
                    Tide.line.frame(height: 1)
                    ForEach(Array(middleActions.enumerated()), id: \.offset) { index, action in
                        if index > 0 { Tide.line.frame(height: 1).padding(.leading, 14) }
                        actionRow(action)
                    }
                }
                Tide.line.frame(height: 1)
                actionRow(.delete)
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

    private var topQuickGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: typeSize.isAccessibilitySize ? 2 : 4)
        return LazyVGrid(columns: columns, spacing: 6) {
            tile(item.archived ? "移回来" : "归档", .archive, id: "more.archive") {
                commit(.archive(!item.archived))
            }
            tile(
                item.bookmarked ? "取消书签" : "书签",
                .bookmark,
                id: "more.bookmark",
                ink: item.bookmarked ? Tide.rust : Tide.ink,
                bg: item.bookmarked ? Tide.dueBG : Tide.field
            ) {
                commit(.bookmark(!item.bookmarked))
            }
            tile("分享", .share, id: "more.share") { commit(.share) }
            tile("改几个字", .pen, id: "more.edit") { commit(.edit) }
        }
        .padding(10)
    }

    private func tile(
        _ title: String,
        _ glyph: TideGlyph,
        id: String,
        ink: Color = Tide.ink,
        bg: Color = Tide.field,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                TideIcon(glyph, size: 19, weight: 1.9)
                Text(title)
                    .tideFont(12, .medium)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity, minHeight: 56)
            .padding(.horizontal, 2)
            .padding(.vertical, 6)
        }
        .buttonStyle(MoreSpringPressStyle(
            shape: AnyShape(RoundedRectangle(cornerRadius: 14, style: .continuous)),
            base: bg,
            pressedScale: 0.94
        ))
        .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private func actionRow(_ action: RecordAction) -> some View {
        switch action {
        case .curate:
            popoverRow("放进知识库", glyph: .book, id: "more.curate", navigates: true) { commit(.curate) }
        case .talk:
            popoverRow("看聊过的", glyph: .spark, id: "more.talk", navigates: true) { commit(.talk) }
        case .read(let toRead):
            popoverRow(toRead ? "标为已读" : "标为未读", glyph: .book, id: "more.read") { commit(.read(toRead)) }
        case .drop:
            popoverRow("取消这件事", glyph: .cancel, id: "more.drop") { commit(.drop) }
        case .delete:
            popoverRow("删掉", glyph: .trash, id: "more.delete", danger: true) { commit(.delete) }
        default:
            EmptyView()
        }
    }

    private func popoverRow(
        _ title: String,
        glyph: TideGlyph,
        id: String,
        navigates: Bool = false,
        danger: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                TideIcon(glyph, size: 17, weight: danger ? 2.1 : 1.9)
                    .foregroundStyle(danger ? Tide.rust : Tide.sub)
                Text(title)
                    .tideFont(14.5, danger ? .semibold : .medium)
                    .foregroundStyle(danger ? Tide.rust : Tide.ink)
                Spacer(minLength: 8)
                if navigates {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Tide.sub.opacity(0.55))
                }
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        }
        .buttonStyle(MoreSpringPressStyle(
            shape: AnyShape(Rectangle()),
            base: .clear,
            pressed: danger ? Tide.err : nil,
            pressedScale: 0.985
        ))
        .accessibilityIdentifier(id)
    }

    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard !closing else { return }
                let raw = value.translation.height
                dragOffset = raw > 0 ? raw * 0.55 : raw * 0.22
            }
            .onEnded { value in
                guard !closing else { return }
                let velocity = value.predictedEndTranslation.height - value.translation.height
                if value.translation.height > 44 || velocity > 140 {
                    dismiss(then: nil)
                } else {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.78)) {
                        dragOffset = 0
                    }
                }
            }
    }

    private func commit(_ action: RecordAction) {
        if action == .delete {
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        } else {
            UISelectionFeedbackGenerator().selectionChanged()
        }
        dismiss { choose(action) }
    }

    private func open() {
        if reduceMotion {
            backdropAlpha = 1
            menuProgress = 1
            return
        }
        withAnimation(.easeOut(duration: 0.20)) { backdropAlpha = 1 }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.74)) { menuProgress = 1 }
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
            dragOffset = 0
        }
        withAnimation(.easeOut(duration: 0.15)) { backdropAlpha = 0 }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(165))
            onDismiss()
            action?()
        }
    }
}

private struct MoreSpringPressStyle: ButtonStyle {
    var shape: AnyShape
    var base: Color
    var pressed: Color? = nil
    var pressedScale: CGFloat = 0.95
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

/// 删掉之前问一次。撤销时间很短，过了以后能不能找回照实说。
struct DeleteSheet: View {
    let item: InboxItem
    let copies: [ExternalCopy]
    /// 服务器上也有这条。
    var onServer = false
    let archive: () -> Void
    let delete: (_ removeCopies: Bool) -> Void
    let keep: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("删掉这一页？").tideFont(22, .semibold).foregroundStyle(Tide.ink).accessibilityAddTraits(.isHeader)
                Text(Reading.deleteWarning(item, copies: copies.count, onServer: onServer)).tideFont(15).foregroundStyle(Tide.body)
                VStack(spacing: 10) {
                    if !item.archived {
                        TidePill(title: "改为归档", fullWidth: true, action: archive)
                            .accessibilityIdentifier("delete.archive")
                    }
                    TidePill(title: copies.isEmpty ? "仍要删掉" : "删掉，知识库里的留着", primary: false, fullWidth: true) {
                        delete(false)
                    }
                    .accessibilityIdentifier("delete.confirm")
                    if !copies.isEmpty {
                        TidePill(title: "删掉，知识库里的也撤回", primary: false, fullWidth: true) { delete(true) }
                            .accessibilityIdentifier("delete.withdraw")
                    }
                    TidePill(title: "先留着", primary: false, fullWidth: true, action: keep)
                        .accessibilityIdentifier("delete.keep")
                }
                .padding(.top, 8)
            }
            .padding(.horizontal, Tide.pageMargin)
            .padding(.top, 26)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Tide.paper.ignoresSafeArea())
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(Tide.paperRadius)
    }
}
