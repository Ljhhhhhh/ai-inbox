import SwiftUI

// 阅读、对话和记录页共用的小零件。

extension View {
    /// 正文 15.5/27。
    func readingText() -> some View {
        font(.ui(15.5)).lineSpacing(8.5).foregroundStyle(Palette.body)
    }
}

/// 箭头跟在文字后面的小胶囊按钮。
struct TrailingIconButton: View {
    let title: String
    let icon: Icon
    var face: ControlFace = .quiet
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                LineIcon(icon, size: 14, weight: 2)
            }
        }
        .buttonStyle(PaperStyle(face: face, height: .small))
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.ui(14, .semibold)).foregroundStyle(Palette.teal).accessibilityAddTraits(.isHeader)
    }
}

/// 一段浪左右来回，表示正在取、正在想。减弱动态效果时静止。
struct WaveSpinner: View {
    var size: CGFloat = 16
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var swung = false

    var body: some View {
        SVGPath.path("M3 12Q7.5 6 12 12T21 12")
            .applying(.init(scaleX: size / 24, y: size / 24))
            .stroke(Palette.teal, style: StrokeStyle(lineWidth: 2.6 * size / 24, lineCap: .round))
            .frame(width: size, height: size)
            .offset(x: reduceMotion ? 0 : swung ? 2 : -2)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: swung)
            .onAppear { swung = true }
            .accessibilityHidden(true)
    }
}

/// 一种状态：发生了什么、东西还在不在、能做什么。靠图标和标题区分，不只靠底色。
struct StateCard<Actions: View>: View {
    var icon: Icon?
    let title: String
    var detail: String?
    var tone: CardTone = .mint
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let icon {
                    LineIcon(icon, size: 18, weight: 2)
                        .foregroundStyle(tone == .warn || tone == .err ? Palette.rust : Palette.teal)
                } else {
                    WaveSpinner(size: 18)
                }
            }
            .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.ui(13.5, .semibold)).accessibilityAddTraits(.isHeader)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.ui(13)).lineSpacing(4).foregroundStyle(Palette.body)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                TagFlow(spacing: 4) { actions }.padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .card(tone)
    }
}

/// 从引用跳到的那一段：淡黄底，停 1.2 秒后淡到一半。底色向外扩，不挪动文字。
struct AnchorHighlight: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var faded = false

    func body(content: Content) -> some View {
        content
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.noteTile)
                        .opacity(faded ? 0.5 : 1)
                        .padding(.horizontal, -8).padding(.vertical, -4)
                }
            }
            .accessibilityHint(active ? "引用的段落" : "")
            .task(id: active) {
                faded = false
                guard active else { return }
                try? await Task.sleep(for: .milliseconds(1200))
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.4)) { faded = true }
            }
    }
}

extension View {
    func anchorHighlight(_ active: Bool) -> some View { modifier(AnchorHighlight(active: active)) }
}

/// 标签放不下时换行。
struct TagFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(width: bounds.width, subviews: subviews).frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var origin = CGPoint.zero
        var rowHeight: CGFloat = 0
        var used: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if origin.x > 0 && origin.x + size.width > width {
                origin = CGPoint(x: 0, y: origin.y + rowHeight + spacing)
                rowHeight = 0
            }
            frames.append(CGRect(origin: origin, size: size))
            origin.x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            used = max(used, origin.x - spacing)
        }
        return (frames, CGSize(width: used, height: origin.y + rowHeight))
    }
}

