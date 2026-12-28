import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 分享海报面板：左边就是要发出去的那张图，右边选样式和内容。
struct PosterPanel: View {
    /// 这条记录能带出去的全部内容。
    let parts: ShareParts
    let close: () -> Void
    private let previewReduceMotion: Bool
    @State private var style: PosterStyle
    @State private var fields = PosterFields()
    @State private var image: CGImage?
    @State private var message = ""
    @State private var failed = false
    /// 图下面浮起来、歪一下再摆正。
    @State private var arrived = false
    /// 每次真的存好或复制好加一，图往下一沉。
    @State private var sinks = 0
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    static let styleKey = "shareStyle"

    init(parts: ShareParts, style: PosterStyle? = nil, previewReduceMotion: Bool = false, close: @escaping () -> Void) {
        self.parts = parts
        self.close = close
        self.previewReduceMotion = previewReduceMotion
        let remembered = UserDefaults.standard.string(forKey: Self.styleKey).flatMap(PosterStyle.init(rawValue:))
        _style = State(initialValue: style ?? remembered ?? .sea)
    }

    private var reduceMotion: Bool { systemReduceMotion || previewReduceMotion }

    private var chosen: ShareParts {
        parts.keeping(summary: fields.summary, points: fields.points, source: fields.source)
    }

    var body: some View {
        HStack(spacing: 0) {
            preview
                .frame(width: 380)
                .frame(maxHeight: .infinity)
                .background(Palette.mint)
            options
                .padding(.horizontal, 22)
                .padding(.vertical, 20)
                .frame(width: 320)
        }
        .frame(width: 700, height: 520)
        .background(Palette.paper)
        .foregroundStyle(Palette.ink)
        .onAppear {
            render()
            arrived = true
        }
        .onChange(of: style) { _, value in
            UserDefaults.standard.set(value.rawValue, forKey: Self.styleKey)
            render()
        }
        .onChange(of: fields) { render() }
    }

    private var picture: NSImage {
        guard let image else { return NSImage() }
        return NSImage(cgImage: image, size: NSSize(width: PosterView.width,
                                                    height: PosterView.width * CGFloat(image.height) / CGFloat(image.width)))
    }

    @ViewBuilder private var preview: some View {
        if image != nil {
            ScrollView(showsIndicators: false) {
                Image(nsImage: picture)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 295)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .shadow(color: Palette.shadow, radius: 10, y: 6)
                    .padding(.vertical, 26)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("\(style.label)样式的分享图预览")
            }
            .rotationEffect(.degrees(arrived || reduceMotion ? 0 : 2.6))
            .offset(y: arrived || reduceMotion ? 0 : 60)
            .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.74), value: arrived)
            .modifier(PosterSaveMotion(reduceMotion: reduceMotion, saves: sinks))
            .clipped()
        } else {
            FailureLabel("没能生成图片，可以改发文字。").padding(20)
        }
    }

    private struct PosterSaveMotion: ViewModifier {
        let reduceMotion: Bool
        let saves: Int

        @ViewBuilder func body(content: Content) -> some View {
            if reduceMotion {
                content
            } else {
                content.keyframeAnimator(initialValue: 0.0, trigger: saves) { view, dip in
                    view.offset(y: dip)
                } keyframes: { _ in
                    CubicKeyframe(16, duration: 0.3)
                    SpringKeyframe(0, duration: 0.48)
                }
            }
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("分享海报").font(.ui(18, .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                IconButton(icon: .close, help: "关闭", action: close).keyboardShortcut(.cancelAction)
            }
            Text("样式").font(.ui(13.5, .semibold)).padding(.top, 16).padding(.bottom, 8)
            Segmented(options: PosterStyle.allCases.map { ($0, $0.label) }, selection: $style)
            if !parts.summary.isEmpty || !parts.points.isEmpty || parts.source != nil {
                Text("图上放什么").font(.ui(13.5, .semibold)).padding(.top, 20).padding(.bottom, 8)
                HStack(spacing: 8) {
                    if !parts.summary.isEmpty { chip("提炼", isOn: $fields.summary) }
                    if !parts.points.isEmpty { chip("要点", isOn: $fields.points) }
                    if parts.source != nil { chip("原文出处", isOn: $fields.source) }
                }
            }
            note("你的备注、对话和内容判断不会带出去")
            if parts.sourceAdjusted && fields.source {
                note(parts.source == nil ? "原文地址未纳入分享。" : "分享的原文地址只保留公开定位信息。")
            }
            if let source = chosen.source, PosterLink.code(for: source) == nil {
                note("原文地址不能做成二维码，图上只写网站名。")
            }
            Spacer(minLength: 16)
            if !message.isEmpty {
                // 成功带对勾，失败带警示，不只靠颜色区分。
                Group {
                    if failed {
                        FailureLabel(message)
                    } else {
                        HStack(spacing: 6) {
                            LineIcon(.tick, size: 15, weight: 2.2)
                            Text(message).font(.ui(12.5))
                        }
                        .foregroundStyle(Palette.teal)
                    }
                }
                .padding(.bottom, 10)
            }
            HStack(spacing: 8) {
                ShareLink(item: Image(nsImage: picture), preview: SharePreview("浮标分享海报", image: Image(nsImage: picture))) {
                    HStack(spacing: 6) {
                        LineIcon(.share, size: 16, weight: 2)
                        Text("分享…")
                    }
                }
                .buttonStyle(PaperStyle(face: .solid))
                .disabled(image == nil)
                ActionButton(title: "复制图片", action: copy).disabled(image == nil)
            }
            HStack(spacing: 4) {
                ActionButton(title: "存到…", face: .quiet, action: save).disabled(image == nil)
                ActionButton(title: "改发文字", face: .quiet) { ShareOut.present(chosen.text(), in: NSApp.keyWindow) }
            }
            .padding(.top, 8)
        }
    }

    private func chip(_ title: String, isOn: Binding<Bool>) -> some View {
        Button { isOn.wrappedValue.toggle() } label: {
            HStack(spacing: 6) {
                if isOn.wrappedValue { LineIcon(.tick, size: 14, weight: 2.4) }
                Text(title)
            }
        }
        .buttonStyle(ChipStyle(selected: isOn.wrappedValue))
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
    }

    private func note(_ value: String) -> some View {
        Text(value).font(.ui(12)).foregroundStyle(Palette.sub).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
    }

    private func render() {
        image = SharePoster.render(chosen, style: style)
        message = ""
    }

    private var png: Data? { image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) } }

    private func report(_ text: String, failed: Bool = false) {
        message = text
        self.failed = failed
        if !failed { sinks += 1 }
    }

    private func copy() {
        guard let png else { report("图片生成失败。", failed: true); return }
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setData(png, forType: .png) else { report("复制失败。", failed: true); return }
        report("图片已复制。")
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "浮标分享.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard let png else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: url, options: .atomic)
            report("已保存。")
        } catch { report("保存失败：\(error.localizedDescription)", failed: true) }
    }
}
