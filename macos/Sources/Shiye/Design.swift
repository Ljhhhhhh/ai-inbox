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
    static let orange = Color(nsColor: dynamic((218, 83, 43), (235, 111, 73)))
    static let ink = Color(nsColor: dynamic((28, 48, 42), (230, 236, 232)))
    static let muted = Color(nsColor: dynamic((96, 113, 106), (148, 168, 160)))
    static let selected = Color(nsColor: dynamic((227, 238, 230), (27, 40, 36)))
    static let sidebar = Color(nsColor: dynamic((223, 230, 221), (14, 20, 18)))
    static let line = Color(nsColor: dynamic((207, 218, 208), (42, 59, 53)))
    static let index = Color(nsColor: dynamic((255, 255, 251), (20, 28, 26)))
    static let parchment = Color(nsColor: dynamic((243, 244, 235), (27, 40, 36)))

    static func title(_ size: CGFloat) -> Font { .custom("Songti SC", size: size, relativeTo: .title) }
    static func sans(_ size: CGFloat = 15) -> Font { .custom("PingFang SC", size: size, relativeTo: .body) }
}

struct BrandMark: View {
    var size: CGFloat = 31

    var body: some View {
        Canvas { context, canvasSize in
            let sx = canvasSize.width / 210
            let sy = canvasSize.height / 210
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * sx, y: y * sy) }

            var page = Path()
            page.move(to: pt(42, 18))
            page.addLine(to: pt(142, 18))
            page.addLine(to: pt(188, 64))
            page.addLine(to: pt(188, 106))
            page.addCurve(to: pt(168, 126), control1: pt(188, 117), control2: pt(179, 126))
            page.addLine(to: pt(151, 126))
            page.addLine(to: pt(105, 164))
            page.addLine(to: pt(59, 126))
            page.addLine(to: pt(42, 126))
            page.addCurve(to: pt(22, 106), control1: pt(31, 126), control2: pt(22, 117))
            page.addLine(to: pt(22, 38))
            page.addCurve(to: pt(42, 18), control1: pt(22, 27), control2: pt(31, 18))
            page.closeSubpath()

            var tray = Path()
            tray.move(to: pt(22, 141))
            tray.addLine(to: pt(52, 141))
            tray.addLine(to: pt(105, 187))
            tray.addLine(to: pt(158, 141))
            tray.addLine(to: pt(188, 141))
            tray.addLine(to: pt(188, 174))
            tray.addCurve(to: pt(169, 193), control1: pt(188, 186), control2: pt(181, 193))
            tray.addLine(to: pt(41, 193))
            tray.addCurve(to: pt(22, 174), control1: pt(29, 193), control2: pt(22, 186))
            tray.closeSubpath()

            var fold = Path()
            fold.move(to: pt(142, 18))
            fold.addLine(to: pt(188, 64))
            fold.addLine(to: pt(142, 64))
            fold.closeSubpath()

            context.fill(page, with: .color(Palette.green))
            context.fill(tray, with: .color(Palette.green))
            context.fill(fold, with: .color(Palette.orange))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct Pointer: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false
    func body(content: Content) -> some View {
        content.onHover { inside in
            hovering = inside
            if inside && enabled { NSCursor.pointingHand.set() } else if hovering == false { NSCursor.arrow.set() }
        }
        .onChange(of: enabled) { _, isEnabled in
            if hovering { (isEnabled ? NSCursor.pointingHand : NSCursor.arrow).set() }
        }
        .onDisappear { if hovering { NSCursor.arrow.set() } }
    }
}

extension View {
    func pointer() -> some View { modifier(Pointer()) }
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
                if face == .tab && selected { Rectangle().fill(Palette.orange).frame(height: 2) }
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
            Text(title).font(Palette.title(25)).foregroundStyle(Palette.green)
            Spacer()
            if let caption { Text(caption).foregroundStyle(Palette.muted).font(Palette.sans(13)) }
        }
        .padding(.horizontal, 28).frame(height: 68)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 1) }
    }
}

struct EmptyPanel: View {
    let title: String
    var detail: String?
    var body: some View {
        VStack(spacing: 9) {
            Text(title).font(Palette.title(24)).foregroundStyle(Palette.green)
            if let detail { Text(detail).font(Palette.sans(13)).foregroundStyle(Palette.muted).multilineTextAlignment(.center) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}
