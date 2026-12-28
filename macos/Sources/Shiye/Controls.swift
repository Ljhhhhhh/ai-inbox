import SwiftUI

// MARK: - 状态与底面

/// 仅供零件画板把控件固定在某个状态。
enum ControlState { case hover, pressed, focus }

/// 键帽所在的底面决定它的取色。
enum KeyCapSurface { case field, solid, disabled }

private struct ControlPreviewKey: EnvironmentKey { static let defaultValue: ControlState? = nil }
private struct TintedSurfaceKey: EnvironmentKey { static let defaultValue = false }
private struct KeyCapSurfaceKey: EnvironmentKey { static let defaultValue = KeyCapSurface.field }
#if DEBUG
private struct FocusProbeKey: EnvironmentKey { static let defaultValue = false }
#endif

extension EnvironmentValues {
    #if DEBUG
    var focusProbe: Bool {
        get { self[FocusProbeKey.self] }
        set { self[FocusProbeKey.self] = newValue }
    }
    #endif
    var controlPreview: ControlState? {
        get { self[ControlPreviewKey.self] }
        set { self[ControlPreviewKey.self] = newValue }
    }
    /// 浅绿或浅灰面板内部。
    var onTintedSurface: Bool {
        get { self[TintedSurfaceKey.self] }
        set { self[TintedSurfaceKey.self] = newValue }
    }
    var keyCapSurface: KeyCapSurface {
        get { self[KeyCapSurfaceKey.self] }
        set { self[KeyCapSurfaceKey.self] = newValue }
    }
}

/// 键盘焦点环：2pt 青色，离控件 2pt。必须挂在可聚焦的控件本身上：
/// macOS 上按钮样式里的 `\.isFocused` 读不到焦点。
struct FocusRing<S: InsettableShape>: ViewModifier {
    let shape: S
    var color = Palette.teal
    @FocusState private var focused: Bool
    @Environment(\.controlPreview) private var preview
    #if DEBUG
    @Environment(\.focusProbe) private var probe
    #endif

    func body(content: Content) -> some View {
        focusable(content)
            .focused($focused)
            // 只有自己的环亮着时才关系统焦点效果；万一焦点状态没传到，系统效果仍然看得见。
            .focusEffectDisabled(focused)
            .contentShape(.focusEffect, shape)
            .overlay {
                if focused || preview == .focus {
                    shape.inset(by: -3).stroke(color, lineWidth: 2).allowsHitTesting(false)
                }
            }
    }

    @ViewBuilder
    private func focusable(_ content: Content) -> some View {
        #if DEBUG
        // 没开系统「键盘导航」时按钮拿不到焦点；测试借此让控件可聚焦并取得焦点。
        if probe {
            content.focusable()
                .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { focused = true } }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

// MARK: - 图标按钮

struct IconButtonStyle: PrimitiveButtonStyle {
    var on = false
    var sky = false

    func makeBody(configuration: PrimitiveButtonStyleConfiguration) -> some View {
        Button(configuration)
            .buttonStyle(Look(style: self))
            .modifier(FocusRing(shape: Circle()))
    }

    private struct Look: ButtonStyle {
        let style: IconButtonStyle
        func makeBody(configuration: Configuration) -> some View { Face(style: style, configuration: configuration) }
    }

    private struct Face: View {
        let style: IconButtonStyle
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlPreview) private var preview
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        var body: some View {
            let pressed = enabled && (configuration.isPressed || preview == .pressed)
            let hovered = enabled && (hovering || preview == .hover)
            configuration.label
                .foregroundStyle(!enabled ? Palette.off : style.sky ? Palette.sky : Palette.teal)
                .frame(width: 30, height: 30)
                .background(!enabled ? .clear : pressed ? Palette.press
                            : hovered ? (style.sky ? Palette.skyHover : Palette.hover)
                            : style.on ? Palette.mint : .clear, in: Circle())
                .contentShape(Circle())
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : .linear(duration: 0.12), value: hovered)
                .pointer()
        }
    }
}

/// 30pt 图标按钮。`help` 同时作悬停提示和读屏名称。
struct IconButton: View {
    let icon: Icon
    let help: String
    var on = false
    var sky = false
    var dot = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            LineIcon(icon)
                .frame(width: 30, height: 30)
                .overlay(alignment: .topTrailing) {
                    if dot {
                        Circle().fill(Palette.teal).frame(width: 7, height: 7)
                            .background(Circle().fill(Palette.paper).padding(-1.5))
                            .padding(.top, 4).padding(.trailing, 3)
                    }
                }
        }
        .buttonStyle(IconButtonStyle(on: on, sky: sky))
        .help(help)
        .accessibilityLabel(help)
        .accessibilityValue(dot ? "有提示" : "")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - 开关、分段、标签、条目

/// 38×22 开关。开关状态由圆点位置表达。
struct PaperSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.label
            Button { configuration.isOn.toggle() } label: { Color.clear.frame(width: 38, height: 22) }
                .buttonStyle(Track(on: configuration.isOn))
                .modifier(FocusRing(shape: Capsule(style: .circular)))
        }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }

    private struct Track: ButtonStyle {
        let on: Bool
        func makeBody(configuration: Configuration) -> some View { Face(on: on, label: configuration.label) }

        private struct Face: View {
            let on: Bool
            let label: ButtonStyle.Configuration.Label
            @Environment(\.isEnabled) private var enabled
            @Environment(\.accessibilityReduceMotion) private var reduceMotion

            var body: some View {
                label
                    .background(on ? Palette.fill : Palette.off, in: Capsule(style: .circular))
                    .overlay(alignment: .leading) {
                        Circle().fill(.white).frame(width: 18, height: 18).offset(x: on ? 18 : 2)
                    }
                    .animation(reduceMotion ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: 0.2), value: on)
                    .opacity(enabled ? 1 : 0.45)
                    .contentShape(Capsule(style: .circular))
                    .pointer()
            }
        }
    }
}

extension ToggleStyle where Self == PaperSwitchStyle {
    static var paperSwitch: PaperSwitchStyle { PaperSwitchStyle() }
}

/// 分段切换。选中项有浮起的底和阴影。
struct Segmented<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    @Environment(\.onTintedSurface) private var tinted

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                let on = option.value == selection
                Button(option.title) { selection = option.value }
                    .buttonStyle(SegmentStyle(on: on, tinted: tinted))
                    .modifier(FocusRing(shape: Capsule(style: .circular)))
                    .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        // 浅灰面板里换成浮起的底，否则看不出边界。
        .background(tinted ? Palette.raised : Palette.field, in: Capsule(style: .circular))
    }
}

private struct SegmentStyle: ButtonStyle {
    let on: Bool
    let tinted: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.ui(13, .medium))
            .foregroundStyle(on ? Palette.ink : Palette.sub)
            .padding(.horizontal, 14)
            .frame(height: 26)
            .background {
                if on { Capsule(style: .circular).fill(tinted ? Palette.mint : Palette.tintedMint).shadow(color: Palette.shadow.opacity(0.7), radius: 1.5, y: 1) }
            }
            .contentShape(Capsule(style: .circular))
            .pointer()
    }
}

/// 28pt 标签。选中时底色、字色和字重一起变。
struct ChipStyle: PrimitiveButtonStyle {
    var selected = false

    func makeBody(configuration: PrimitiveButtonStyleConfiguration) -> some View {
        Button(configuration)
            .buttonStyle(Look(selected: selected))
            .modifier(FocusRing(shape: Capsule(style: .circular)))
    }

    private struct Look: ButtonStyle {
        let selected: Bool
        func makeBody(configuration: Configuration) -> some View { Face(selected: selected, configuration: configuration) }
    }

    private struct Face: View {
        let selected: Bool
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlPreview) private var preview
        @Environment(\.onTintedSurface) private var tinted
        @State private var hovering = false

        var body: some View {
            let hovered = enabled && (hovering || preview == .hover || preview == .pressed || configuration.isPressed)
            configuration.label
                .font(.ui(12.5, selected ? .semibold : .regular))
                .foregroundStyle(!enabled ? Palette.hint : selected ? Palette.teal : Palette.ink)
                .padding(.horizontal, 11)
                .frame(height: 28)
                .background(hovered ? Palette.chipHover : selected ? Palette.mint : tinted ? Palette.raised : Palette.field, in: Capsule(style: .circular))
                // 分组底色上浅绿和底色太近，夜间看不出选中，补一圈描边。
                .overlay {
                    if selected && tinted { Capsule(style: .circular).strokeBorder(Palette.teal, lineWidth: 1) }
                }
                .contentShape(Capsule(style: .circular))
                .onHover { hovering = $0 }
                .pointer()
        }
    }
}

/// 选中标签下的小浪。
struct TabWave: View {
    var body: some View {
        SVGPath.path("M1.3 3Q5.5-1 10 3T18.7 3")
            .stroke(Palette.teal, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .frame(width: 20, height: 6)
            .accessibilityHidden(true)
    }
}

struct TabStyle: PrimitiveButtonStyle {
    var selected: Bool

    func makeBody(configuration: PrimitiveButtonStyleConfiguration) -> some View {
        Button(configuration)
            .buttonStyle(Look(selected: selected))
            .modifier(FocusRing(shape: RoundedRectangle(cornerRadius: 6)))
    }

    private struct Look: ButtonStyle {
        let selected: Bool
        func makeBody(configuration: Configuration) -> some View { Face(selected: selected, configuration: configuration) }
    }

    private struct Face: View {
        let selected: Bool
        let configuration: ButtonStyleConfiguration
        @Environment(\.controlPreview) private var preview
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.ui(13.5, selected ? .semibold : .regular))
                .foregroundStyle(selected || hovering || preview == .hover ? Palette.ink : Palette.sub)
                .frame(height: 34)
                .overlay(alignment: .bottom) { if selected { TabWave() } }
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .pointer()
        }
    }
}

// MARK: - 键帽

struct KeyCap: View {
    let text: String
    @Environment(\.keyCapSurface) private var surface
    @Environment(\.onTintedSurface) private var tinted

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.ui(11.5, .medium))
            .foregroundStyle(surface == .solid ? Palette.onFill : Palette.hint)
            .padding(.horizontal, surface == .disabled ? 0 : 6)
            .frame(height: 18)
            .background(background, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private var background: Color {
        switch surface {
        case .solid: Palette.onFillKey
        case .disabled: .clear
        case .field: tinted ? Palette.tintedMint : Palette.field
        }
    }
}

// MARK: - 卡片、分组

enum CardTone { case mint, field, warn, err, outlined }

extension View {
    func card(_ tone: CardTone = .mint) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let fill: Color = switch tone {
        case .mint: Palette.mint
        case .field: Palette.field
        case .warn: Palette.warn
        case .err: Palette.err
        case .outlined: .clear
        }
        return padding(.horizontal, 18).padding(.vertical, 16)
            .environment(\.onTintedSurface, tone != .outlined)
            .background(fill, in: shape)
            .overlay {
                if tone == .outlined { shape.strokeBorder(Palette.stroke, lineWidth: 1).allowsHitTesting(false) }
            }
    }

    /// 分组里的一行；除第一行外顶上画分隔线。
    func groupedRow(first: Bool = false) -> some View {
        padding(.horizontal, 16).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .overlay(alignment: .top) {
                if !first { Rectangle().fill(Palette.groupLine).frame(height: 1) }
            }
    }

    /// 装 `groupedRow` 的浅灰圆角底。
    func rowGroup() -> some View {
        environment(\.onTintedSurface, true)
            .background(Palette.field)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    /// 对话气泡。
    func chatBubble() -> some View {
        font(.ui(14))
            .lineSpacing(6)
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 15)
            .padding(.vertical, 10)
            .background(Palette.mint, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .frame(maxWidth: 440, alignment: .trailing)
    }
}

// MARK: - 菜单行

struct MenuRow: View {
    let icon: Icon
    let title: String
    var key: String?
    var danger = false
    /// 现在就在这一项。
    var selected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                LineIcon(icon, size: 17)
                Text(title).font(.ui(13, selected ? .semibold : .regular))
                Spacer(minLength: 18)
                if let key { Text(key).font(.ui(12)).foregroundStyle(Palette.hint) }
            }
        }
        .buttonStyle(MenuRowStyle(danger: danger, selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .modifier(FocusRing(shape: RoundedRectangle(cornerRadius: 10, style: .continuous)))
    }
}

private struct MenuRowStyle: ButtonStyle {
    let danger: Bool
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Face(danger: danger, selected: selected, configuration: configuration)
    }

    private struct Face: View {
        let danger: Bool
        let selected: Bool
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlPreview) private var preview
        @State private var hovering = false

        var body: some View {
            let lit = enabled && (selected || hovering || configuration.isPressed || preview == .hover || preview == .pressed)
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            configuration.label
                .foregroundStyle(!enabled ? Palette.hint : danger ? Palette.rust : Palette.ink)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(lit ? (danger ? Palette.err : Palette.mint) : .clear, in: shape)
                .contentShape(shape)
                .onHover { hovering = $0 }
                .pointer()
        }
    }
}

struct MenuSeparator: View {
    var body: some View {
        Rectangle().fill(Palette.line).frame(height: 1).padding(.horizontal, 10).padding(.vertical, 6)
    }
}

// MARK: - 回执

/// 底部回执。出错时换底色并加警示图标。
struct Toast: View {
    let message: String
    var error = false
    var actionTitle: String?
    var action: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                if error { LineIcon(.warn, size: 16, weight: 2) }
                Text(message).font(.ui(13))
            }
            if let actionTitle {
                Button(action: action) {
                    Text(actionTitle).font(.ui(13, .semibold)).underline(error)
                        .foregroundStyle(error ? Color.white : Palette.toastAction)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // 深色回执上青色焦点环看不清，和操作文字同色
                .modifier(FocusRing(shape: RoundedRectangle(cornerRadius: 4),
                                    color: error ? Color.white : Palette.toastAction))
                .pointer()
                .modifier(FocusRing(shape: RoundedRectangle(cornerRadius: 4)))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .frame(minHeight: 40)
        .background(Capsule(style: .circular).fill(error ? Palette.toastError : Palette.toast)
            .shadow(color: Palette.shadow, radius: 14, y: 8))
    }
}
