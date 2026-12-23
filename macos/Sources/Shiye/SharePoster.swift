import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers

/// 分享海报。版式与 Android 的 SharePoster.kt 一致，固定浅色，宽 360pt、按 3 倍导出。
struct PosterView: View {
    static let repository = "https://github.com/Ljhhhhhh/ai-inbox"

    let entry: Entry
    var date = Date()

    private let paper = Color(red: 251 / 255, green: 251 / 255, blue: 246 / 255)
    private let pine = Color(red: 20 / 255, green: 62 / 255, blue: 53 / 255)
    private let ink = Color(red: 28 / 255, green: 48 / 255, blue: 42 / 255)
    private let quiet = Color(red: 96 / 255, green: 113 / 255, blue: 106 / 255)
    private let orange = Color(red: 218 / 255, green: 83 / 255, blue: 43 / 255)
    private let rust = Color(red: 155 / 255, green: 55 / 255, blue: 30 / 255)
    private let tint = Color(red: 240 / 255, green: 243 / 255, blue: 234 / 255)
    private let rule = Color(red: 207 / 255, green: 218 / 255, blue: 208 / 255)

    private func serif(_ size: CGFloat) -> Font { .custom("Songti SC", fixedSize: size) }

    var body: some View {
        let parts = entry.shareParts
        VStack(alignment: .leading, spacing: 0) {
            header
            VStack(alignment: .leading, spacing: 0) {
                tag
                if !parts.title.isEmpty {
                    Text(parts.title).font(serif(23).bold()).lineSpacing(8).foregroundStyle(pine).padding(.top, 10)
                }
                if !parts.body.isEmpty {
                    // 短想法放大当主角，长文按正文排。
                    let large = parts.body.count <= 90
                    Text(parts.body).font(serif(large ? 21 : 15)).lineSpacing(large ? 10 : 8)
                        .foregroundStyle(large ? pine : ink).padding(.top, 14)
                }
                if !parts.summary.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        heading("内容提炼")
                        Text(parts.summary).font(serif(14)).lineSpacing(8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 14)
                    .background(tint, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.top, 18)
                }
                if !parts.points.isEmpty {
                    heading("要点").padding(.top, 20).padding(.bottom, 10)
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(Array(parts.points.enumerated()), id: \.offset) { index, point in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(String(format: "%02d", index + 1)).font(serif(14).bold()).foregroundStyle(pine)
                                Text(point).font(serif(14)).lineSpacing(6)
                            }
                        }
                    }
                }
                if !parts.partialNotice.isEmpty {
                    Text(parts.partialNotice).font(serif(11)).foregroundStyle(rust).padding(.top, 14)
                }
                if let host = parts.source?.host {
                    Text("原文 " + (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host))
                        .font(serif(11)).foregroundStyle(quiet).padding(.top, parts.partialNotice.isEmpty ? 14 : 6)
                }
            }
            .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 4)
            footer.padding(.top, 14)
        }
        .foregroundStyle(ink)
        .frame(width: 360, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(paper)
        .environment(\.colorScheme, .light)
    }

    private var header: some View {
        HStack {
            HStack(spacing: 7) {
                Canvas { context, size in
                    context.scaleBy(x: size.width / 240, y: size.height / 240)
                    var fold = Path()
                    fold.move(to: CGPoint(x: 118, y: 28))
                    fold.addCurve(to: CGPoint(x: 202, y: 112), control1: CGPoint(x: 158, y: 28), control2: CGPoint(x: 202, y: 72))
                    fold.addCurve(to: CGPoint(x: 132, y: 98), control1: CGPoint(x: 180, y: 113), control2: CGPoint(x: 148, y: 114))
                    fold.addCurve(to: CGPoint(x: 118, y: 28), control1: CGPoint(x: 116, y: 82), control2: CGPoint(x: 117, y: 50))
                    context.fill(fold, with: .color(orange))
                    var page = Path()
                    page.move(to: CGPoint(x: 38, y: 158))
                    page.addLine(to: CGPoint(x: 38, y: 68))
                    page.addCurve(to: CGPoint(x: 78, y: 28), control1: CGPoint(x: 38, y: 44), control2: CGPoint(x: 54, y: 28))
                    page.addLine(to: CGPoint(x: 118, y: 28))
                    page.addCurve(to: CGPoint(x: 202, y: 112), control1: CGPoint(x: 158, y: 28), control2: CGPoint(x: 202, y: 72))
                    page.addLine(to: CGPoint(x: 202, y: 172))
                    page.addCurve(to: CGPoint(x: 162, y: 212), control1: CGPoint(x: 202, y: 196), control2: CGPoint(x: 186, y: 212))
                    page.addLine(to: CGPoint(x: 92, y: 212))
                    context.stroke(page, with: .color(pine), style: StrokeStyle(lineWidth: 22, lineCap: .round, lineJoin: .round))
                }
                .frame(width: 22, height: 22)
                Text("拾页").font(serif(16).bold()).foregroundStyle(pine)
            }
            Spacer()
            Text(Self.day.string(from: date)).font(serif(11)).foregroundStyle(quiet)
        }
        .padding(.horizontal, 24).padding(.top, 20)
    }

    private var tag: some View {
        let category = entry.kind == .article ? entry.reading?.category : nil
        let source = entry.kind == .article ? entry.source.label : nil
        return HStack(spacing: 7) {
            Circle().fill(entry.kind == .idea ? orange : pine).frame(width: 6, height: 6)
            Text([entry.kind.label, source, category].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                .font(serif(12)).foregroundStyle(quiet)
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(serif(13).bold()).foregroundStyle(pine)
    }

    private var footer: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text("先收下，\n再决定下一步。").font(serif(20).bold()).lineSpacing(5).foregroundStyle(pine)
                Text("拾页 · 自托管的个人收件箱").font(serif(11.5)).foregroundStyle(quiet).padding(.top, 8)
                Text(Self.repository.replacingOccurrences(of: "https://", with: ""))
                    .font(.system(size: 9.5, design: .monospaced)).foregroundStyle(quiet).padding(.top, 4)
            }
            Spacer(minLength: 0)
            VStack(spacing: 3) {
                if let code = Self.code {
                    Image(decorative: code, scale: 1).interpolation(.none).resizable().frame(width: 80, height: 80)
                }
                Text("扫码看项目").font(serif(10)).foregroundStyle(quiet)
            }
            .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 5)
            .background(.white, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(rule))
        }
        .padding(.horizontal, 24).padding(.vertical, 22)
        .frame(minHeight: 150, alignment: .bottom)
        .background { hills }
    }

    /// 淡彩远山，画在文字和二维码之下。
    private var hills: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 360, y: size.height / 150)
            context.fill(Path(ellipseIn: CGRect(x: 204, y: 26, width: 32, height: 32)), with: .color(orange.opacity(0.16)))
            var far = Path()
            far.move(to: CGPoint(x: 0, y: 112))
            far.addCurve(to: CGPoint(x: 128, y: 66), control1: CGPoint(x: 50, y: 100), control2: CGPoint(x: 82, y: 62))
            far.addCurve(to: CGPoint(x: 232, y: 82), control1: CGPoint(x: 172, y: 70), control2: CGPoint(x: 190, y: 98))
            far.addCurve(to: CGPoint(x: 360, y: 62), control1: CGPoint(x: 276, y: 64), control2: CGPoint(x: 300, y: 48))
            far.addLine(to: CGPoint(x: 360, y: 150))
            far.addLine(to: CGPoint(x: 0, y: 150))
            context.fill(far, with: .color(pine.opacity(0.06)))
            var near = Path()
            near.move(to: CGPoint(x: 0, y: 138))
            near.addCurve(to: CGPoint(x: 176, y: 112), control1: CGPoint(x: 70, y: 130), control2: CGPoint(x: 118, y: 102))
            near.addCurve(to: CGPoint(x: 360, y: 100), control1: CGPoint(x: 232, y: 122), control2: CGPoint(x: 290, y: 86))
            near.addLine(to: CGPoint(x: 360, y: 150))
            near.addLine(to: CGPoint(x: 0, y: 150))
            context.fill(near, with: .color(pine.opacity(0.07)))
        }
    }

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy.MM.dd"
        return formatter
    }()

    private static let code: CGImage? = {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(repository.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: .init(scaleX: 12, y: 12))
            .applyingFilter("CIFalseColor", parameters: [
                "inputColor0": CIColor(red: 20 / 255, green: 62 / 255, blue: 53 / 255), "inputColor1": CIColor.white
            ]) else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }()
}

@MainActor
enum SharePoster {
    static func render(_ entry: Entry) -> CGImage? {
        let renderer = ImageRenderer(content: PosterView(entry: entry))
        var height: CGFloat = 0
        renderer.render { size, _ in height = size.height }
        // 很长的内容降低倍率，避免生成过大的位图。
        renderer.scale = min(3, 12000 / max(height, 1))
        return renderer.cgImage
    }

    /// 弹窗和右键菜单里点完就关了，预览作为主窗口的面板打开。
    static func preview(_ entry: Entry) {
        DispatchQueue.main.async {
            guard let window = NSApp.mainWindow, window.attachedSheet == nil, let image = render(entry) else { return }
            let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            sheet.contentViewController = NSHostingController(rootView: PosterPreview(image: image) { window.endSheet(sheet) })
            window.beginSheet(sheet)
        }
    }
}

struct PosterPreview: View {
    let image: CGImage
    let close: () -> Void
    @State private var message = ""
    @State private var failed = false

    private var picture: NSImage {
        NSImage(cgImage: image, size: NSSize(width: 360, height: 360 * CGFloat(image.height) / CGFloat(image.width)))
    }

    var body: some View {
        VStack(spacing: 12) {
            ScrollView(showsIndicators: false) {
                Image(nsImage: picture).resizable().aspectRatio(contentMode: .fit).frame(width: 360)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.line))
            }
            .frame(width: 362, height: min(picture.size.height + 2, 560))
            if !message.isEmpty {
                // 成功带对勾，失败带警示，不只靠颜色区分。
                if failed { FailureLabel(message) }
                else {
                    Label(message, systemImage: "checkmark.circle.fill")
                        .font(Palette.sans(12)).foregroundStyle(Palette.green)
                }
            }
            HStack(spacing: 8) {
                ActionButton(title: "关闭", face: .quiet, action: close).keyboardShortcut(.cancelAction)
                Spacer()
                ActionButton(title: "保存…", face: .soft, action: save).fixedSize()
                ActionButton(title: "复制图片", face: .soft, action: copy).fixedSize()
                ShareLink(item: Image(nsImage: picture), preview: SharePreview("拾页分享海报", image: Image(nsImage: picture))) {
                    Label("分享…", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(PaperStyle(face: .solid))
                .fixedSize()
            }
            .frame(width: 362)
        }
        .padding(16)
        .background(Palette.paper)
    }

    private var png: Data? { NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) }

    private func report(_ text: String, failed: Bool = false) {
        message = text
        self.failed = failed
    }

    private func copy() {
        guard let png else { report("图片生成失败。", failed: true); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(png, forType: .png)
        report("图片已复制。")
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "拾页分享.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard let png else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: url)
            report("已保存。")
        } catch { report("保存失败：\(error.localizedDescription)", failed: true) }
    }
}
