import SwiftUI

/// 按下 120 ms 变色，不做水波纹。实心钮换 `fillPressed`，其余叠 6% `ink`。
struct TidePressStyle: ButtonStyle {
    var shape = AnyShape(Capsule())
    var base: Color = .clear
    var pressed: Color?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(shape.fill(configuration.isPressed && pressed != nil ? pressed! : base))
            .overlay(shape.fill(Tide.ink.opacity(configuration.isPressed && pressed == nil ? 0.06 : 0)))
            .contentShape(shape)
            .animation(.linear(duration: 0.12), value: configuration.isPressed)
    }
}

/// 实心胶囊 / `field` 底胶囊，高 48。
struct TidePill: View {
    let title: String
    var glyph: TideGlyph?
    var primary = true
    var enabled = true
    var minHeight: CGFloat = 48
    var fullWidth = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let glyph { TideIcon(glyph, size: 16, weight: 2.2) }
                Text(title).tideFont(15, .medium).multilineTextAlignment(.center)
            }
            .foregroundStyle(!enabled ? Tide.sub : primary ? Tide.onFill : Tide.teal)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: minHeight)
        }
        .buttonStyle(TidePressStyle(base: primary && enabled ? Tide.fill : Tide.field,
                                    pressed: primary && enabled ? Tide.fillPressed : nil))
        .disabled(!enabled)
    }
}

/// 一行里单选的胶囊，选中 `mint` 底 `teal` 字。放不下时横向滚动。
struct TideChips<Value: Hashable>: View {
    let options: [Value]
    let selected: Value
    let label: (Value) -> String
    var enabled = true
    let choose: (Value) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(options, id: \.self) { option in
                    Button { choose(option) } label: {
                        Text(label(option))
                            .tideFont(14.5, option == selected ? .semibold : .regular)
                            .foregroundStyle(option == selected ? Tide.teal : Tide.sub)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .frame(minHeight: 36)
                    }
                    .buttonStyle(TidePressStyle(base: option == selected ? Tide.mint : .clear))
                    .frame(minHeight: 44)
                    .disabled(!enabled)
                    .accessibilityAddTraits(option == selected ? .isSelected : [])
                }
            }
        }
    }
}

/// 成组行的底：`field`，圆角 18。
struct TideGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(Tide.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct TideRow<Trailing: View>: View {
    let title: String
    var divider = false
    var enabled = true
    var action: (() -> Void)?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(spacing: 0) {
            if divider { Tide.line.frame(height: 1).padding(.leading, 16) }
            Button { action?() } label: {
                HStack(spacing: 12) {
                    Text(title).tideFont(16).foregroundStyle(Tide.ink).multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    trailing.foregroundStyle(Tide.sub)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(minHeight: 54)
            }
            .buttonStyle(TidePressStyle(shape: AnyShape(RoundedRectangle(cornerRadius: 18, style: .continuous))))
            .disabled(!enabled || action == nil)
        }
    }
}

/// 空、失败的整块状态：52 底板图标在左上，左对齐。
struct TideState<Actions: View>: View {
    let glyph: TideGlyph
    let title: String
    let detail: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TideIcon(glyph, size: 26)
                .foregroundStyle(Tide.teal)
                .frame(width: 52, height: 52)
                .background(Tide.mint, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text(title).tideFont(20, .semibold).foregroundStyle(Tide.ink).accessibilityAddTraits(.isHeader)
            Text(detail).tideFont(13.5).foregroundStyle(Tide.sub)
            actions
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension TideState where Actions == EmptyView {
    init(glyph: TideGlyph, title: String, detail: String) {
        self.init(glyph: glyph, title: title, detail: detail) { EmptyView() }
    }
}

/// 提示条：四边同形、不描单边。
struct TideNotice: View {
    let glyph: TideGlyph
    let title: String
    var isError = false
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        if let actionTitle, let action {
            Button(action: action) { label(actionTitle) }
                .buttonStyle(TidePressStyle())
                .accessibilityLabel("\(title)。\(actionTitle)")
        } else {
            label(nil)
        }
    }

    private func label(_ actionTitle: String?) -> some View {
        HStack(alignment: .center, spacing: 10) {
            TideIcon(glyph, size: 18).foregroundStyle(isError ? Tide.rust : Tide.teal)
            Text(title).tideFont(13.5).foregroundStyle(Tide.ink)
            Spacer(minLength: 4)
            if let actionTitle {
                Text(actionTitle).tideFont(14, .semibold).foregroundStyle(Tide.teal)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 48)
        .background(isError ? Tide.err : Tide.warn, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// 类型图标底板 44×44。到期换铃铛，不只靠颜色。
struct KindTile: View {
    let glyph: TideGlyph
    let ink: Color
    let background: Color
    var done = false
    var size: CGFloat = 44

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size >= 44 ? 14 : size * 0.31, style: .continuous).fill(background)
            if done {
                Circle().fill(ink).frame(width: size * 0.45, height: size * 0.45)
                TideIcon(.tick, size: size * 0.32, weight: 3).foregroundStyle(Tide.paper)
            } else {
                TideIcon(glyph, size: size * 0.5).foregroundStyle(ink)
            }
        }
        .frame(width: size, height: size)
    }
}

/// 很宽的屏幕（Duo 内屏）上正文和按钮不拉满整行：两边加安全区内边距。海景和各处底色本来就铺进安全区，
/// 照样满宽。手机上边距是 0。
private struct TideColumn: ViewModifier {
    private static let width: CGFloat = 640
    @State private var margin: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .safeAreaPadding(.horizontal, margin)
            .onGeometryChange(for: CGFloat.self) { max(0, (($0.size.width - Self.width) / 2).rounded(.down)) }
                action: { margin = $0 }
    }
}

extension View {
    func tideColumn() -> some View { modifier(TideColumn()) }
}
