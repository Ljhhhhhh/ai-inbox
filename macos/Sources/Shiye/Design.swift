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
    static let sidebar = Color(nsColor: dynamic((235, 237, 229), (11, 16, 14)))
    static let sidebarHover = Color(nsColor: dynamic((224, 229, 220), (21, 30, 27)))
    static let sidebarDock = Color(nsColor: dynamic((227, 232, 223), (27, 40, 36)))
    static let elevated = Color(nsColor: dynamic((252, 251, 246), (33, 48, 43)))
    static let rust = Color(nsColor: dynamic((155, 55, 30), (242, 149, 121)))
    static let warm = Color(nsColor: dynamic((247, 237, 227), (51, 32, 26)))
    static let warmBorder = Color(nsColor: dynamic((235, 211, 190), (90, 51, 38)))
    static let syncBorder = Color(nsColor: dynamic((199, 218, 205), (42, 59, 53)))
    static let dotHalo = Color(nsColor: dynamic((212, 229, 217), (36, 59, 52)))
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
            let sx = canvasSize.width / 240
            let sy = canvasSize.height / 240
            let scale = CGAffineTransform(scaleX: sx, y: sy)

            let flap = CGMutablePath()
            flap.move(to: CGPoint(x: 118, y: 28))
            flap.addCurve(to: CGPoint(x: 202, y: 112), control1: CGPoint(x: 158, y: 28), control2: CGPoint(x: 202, y: 72))
            flap.addCurve(to: CGPoint(x: 132, y: 98), control1: CGPoint(x: 180, y: 113), control2: CGPoint(x: 148, y: 114))
            flap.addCurve(to: CGPoint(x: 118, y: 28), control1: CGPoint(x: 116, y: 82), control2: CGPoint(x: 117, y: 50))
            flap.closeSubpath()

            let contour = CGMutablePath()
            contour.move(to: CGPoint(x: 38, y: 158))
            contour.addLine(to: CGPoint(x: 38, y: 68))
            contour.addCurve(to: CGPoint(x: 78, y: 28), control1: CGPoint(x: 38, y: 44), control2: CGPoint(x: 54, y: 28))
            contour.addLine(to: CGPoint(x: 118, y: 28))
            contour.addCurve(to: CGPoint(x: 202, y: 112), control1: CGPoint(x: 158, y: 28), control2: CGPoint(x: 202, y: 72))
            contour.addLine(to: CGPoint(x: 202, y: 172))
            contour.addCurve(to: CGPoint(x: 162, y: 212), control1: CGPoint(x: 202, y: 196), control2: CGPoint(x: 186, y: 212))
            contour.addLine(to: CGPoint(x: 92, y: 212))

            context.fill(Path(flap).applying(scale), with: .color(Palette.orange))
            context.stroke(
                Path(contour).applying(scale),
                with: .color(Palette.green),
                style: StrokeStyle(lineWidth: 22 * sx, lineCap: .round, lineJoin: .round)
            )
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
            Text(title).font(Palette.title(22)).foregroundStyle(Palette.green)
            Spacer()
            if let caption { Text(caption).foregroundStyle(Palette.muted).font(Palette.sans(13)) }
        }
        .padding(.horizontal, 26).frame(height: 54)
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
