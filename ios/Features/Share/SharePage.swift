import Photos
import SwiftUI
import UIKit

/// 分享这一页：三种海报、内容勾选、存图、发文字、发出去。内容只从本机记录取，离线和未配对照样能用。
struct SharePage: View {
    let model: HomeModel
    let id: UUID

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var detail: RecordDetail?
    @State private var loaded = false
    /// nil 表示还没自己挑过，跟着默认走。
    @State private var picked: Set<ShareField>?
    @State private var style: PosterStyle?
    @State private var previews: [PosterStyle: (content: ShareContent, poster: Poster)] = [:]
    @State private var busy = false
    @State private var sharing: Sharing?
    @State private var notice: String?
    @State private var risen = false
    @State private var dipped = false

    private static let previewWidth: CGFloat = 262, previewHeight: CGFloat = 430

    private struct Sharing: Identifiable {
        let id = UUID()
        let item: Any
        var excluded: [UIActivity.ActivityType] = []
    }

    private var result: ShareResult? { detail.map(ShareContent.make) }

    private var content: ShareContent? {
        if case .ready(let content) = result { return content }
        return nil
    }

    private var part: ShareContent? {
        content.map { $0.selected(picked ?? $0.defaultFields) }
    }

    private var current: PosterStyle { style ?? .sea }

    var body: some View {
        Group {
            switch result {
            case .ready(let content): ready(content)
            case .unavailable(let reason): empty("没有可分享的内容", reason)
            case nil:
                if loaded { empty("记录不在了", "这条记录已经删掉了。") } else { Color.clear }
            }
        }
        .background(Tide.paper.ignoresSafeArea())
        .navigationTitle("分享这一页")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.reads) {
            if style == nil { style = model.local.string(forKey: PosterStyle.key).flatMap(PosterStyle.init) ?? .sea }
            detail = await model.detail(id)
            loaded = true
        }
        .task(id: part) { await render() }
        .onChange(of: style) { _, new in
            if let new { model.local.set(new.rawValue, forKey: PosterStyle.key) }
        }
        .sheet(item: $sharing) { sharing in
            ShareSheet(item: sharing.item, excluded: sharing.excluded) { self.sharing = nil }
                .presentationDetents([.medium, .large])
        }
    }

    private func empty(_ title: String, _ reason: String) -> some View {
        VStack(spacing: 12) {
            Text(title).tideFont(22, .semibold).foregroundStyle(Tide.ink).accessibilityAddTraits(.isHeader)
            Text(reason).tideFont(16).foregroundStyle(Tide.sub).multilineTextAlignment(.center)
                .accessibilityIdentifier("share.none")
        }
        .padding(.horizontal, Tide.pageMargin)
        .padding(.top, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func ready(_ content: ShareContent) -> some View {
        let chosen = picked ?? content.defaultFields
        let shown = previews[current]?.poster
        return ScrollView {
            VStack(spacing: 12) {
                pager
                dots
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(content.fields, id: \.self) { field in
                            pill(field, on: chosen.contains(field), only: chosen == [field]) {
                                picked = chosen.symmetricDifference([field])
                            }
                        }
                    }
                    .padding(.horizontal, Tide.pageMargin)
                }
                VStack(alignment: .leading, spacing: 4) {
                    note("你的备注、对话和内容判断不会带出去", id: "share.note")
                    if !content.omitted.isEmpty {
                        note(content.omitted + (content.omitted.contains("核对") ? "。" : "。发出去前请看一眼。"),
                             color: Tide.rust, id: "share.omitted")
                    }
                    if shown?.cut == true {
                        note("内容太长，图上没放完。发文字可以带上所选全文。", color: Tide.rust, id: "share.cut")
                    } else if shown?.shortened == true {
                        note("图上的标题有省略。发文字可以带上所选全文。", id: "share.shortened")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Tide.pageMargin)
                if typeSize.isAccessibilitySize { bar }
            }
            .padding(.vertical, 8)
        }
        .accessibilityIdentifier("share.scroll")
        .safeAreaInset(edge: .bottom) {
            if !typeSize.isAccessibilitySize { bar }
        }
    }

    // MARK: - 预览

    private var pager: some View {
        let still = reduceMotion
        return GeometryReader { space in
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(PosterStyle.allCases, id: \.self) { style in
                            preview(style)
                                .frame(width: Self.previewWidth, height: Self.previewHeight)
                                .scrollTransition { view, phase in
                                    view.rotationEffect(.degrees(still ? 0 : phase.value * 3))
                                        .scaleEffect(1 - min(abs(phase.value), 1) * 0.08)
                                }
                                .id(style)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $style)
                .contentMargins(.horizontal, max((space.size.width - Self.previewWidth) / 2, 0), for: .scrollContent)
                // `scrollPosition` 的初值不会带着滚动；不滚过去，看到的和导出的就不是同一张。
                .onAppear { proxy.scrollTo(current, anchor: .center) }
            }
        }
        .frame(height: Self.previewHeight)
        // 进来时从下面浮起；存进相册后往下一沉再浮起。
        .offset(y: reduceMotion ? 0 : !risen ? 260 : dipped ? 18 : 0)
        .opacity(risen || reduceMotion ? 1 : 0)
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.74)) { risen = true }
        }
    }

    /// 预览就是要发出去的那张图：窗宽固定，长图在窗里上下滑。
    @ViewBuilder private func preview(_ style: PosterStyle) -> some View {
        if let poster = previews[style]?.poster {
            ScrollView(showsIndicators: false) {
                Image(uiImage: poster.image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
                    .padding(6)
                    .frame(maxWidth: .infinity, minHeight: Self.previewHeight)
                    .accessibilityLabel("\(style.label)样式的分享图预览")
                    .accessibilityIdentifier("share.preview.\(style.rawValue)")
            }
        } else {
            Text("正在生成海报").tideFont(14).foregroundStyle(Tide.sub)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var dots: some View {
        HStack(spacing: 12) {
            ForEach(PosterStyle.allCases, id: \.self) { option in
                let on = current == option
                Button { withAnimation(reduceMotion ? nil : .default) { style = option } } label: {
                    VStack(spacing: 4) {
                        Circle().fill(swatch(option))
                            .padding(4)
                            .frame(width: 40, height: 40)
                            .overlay(Circle().strokeBorder(on ? Tide.fill : Tide.line, lineWidth: 2))
                            .accessibilityHidden(true)
                        Text(option.label).tideFont(12, on ? .semibold : .regular).foregroundStyle(on ? Tide.teal : Tide.sub)
                    }
                    .frame(minWidth: 48)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("share.style.\(option.rawValue)")
            }
        }
    }

    private func swatch(_ style: PosterStyle) -> LinearGradient {
        let stops: [(UInt32, Double)] = switch style {
        case .sea: [(0xD9F1F5, 0.3), (0xFFE4BD, 0.55), (0x359FA6, 0.56)]
        case .night: [(0x0A233A, 0.3), (0xD3816E, 0.55), (0x14465A, 0.56)]
        case .plain: [(0xFFFFFF, 0.6), (0xCFE6E0, 0.61), (0xCFE6E0, 0.66), (0xFFFFFF, 0.67)]
        }
        return LinearGradient(stops: stops.map { .init(color: Color(tideRGB: $0.0), location: $0.1) },
                              startPoint: .top, endPoint: .bottom)
    }

    /// 最后一项不能取消。
    private func pill(_ field: ShareField, on: Bool, only: Bool, toggle: @escaping () -> Void) -> some View {
        Button { if !(on && only) { toggle() } } label: {
            Text(field.label).tideFont(13.5, on ? .semibold : .regular)
                .foregroundStyle(on ? Tide.teal : Tide.sub)
                .padding(.horizontal, 13)
                .frame(minWidth: 48, minHeight: 36)
                .background(on ? Tide.mint : Tide.field, in: Capsule())
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("share.field.\(field)")
    }

    private func note(_ text: String, color: Color = Tide.sub, id: String) -> some View {
        Text(text).tideFont(12.5).foregroundStyle(color).accessibilityIdentifier(id)
    }

    // MARK: - 发出去

    private var bar: some View {
        let large = typeSize.isAccessibilitySize
        let layout = large ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        return VStack(spacing: 6) {
            if let notice {
                Text(notice).tideFont(13).foregroundStyle(Tide.ink).accessibilityIdentifier("share.notice")
            }
            layout {
                TidePill(title: "存图", primary: false, enabled: !busy, fullWidth: large) { Task { await save() } }
                    .accessibilityIdentifier("share.save")
                TidePill(title: "发文字", primary: false, enabled: !busy, fullWidth: large) {
                    if let text = part?.plainText { sharing = Sharing(item: text) }
                }
                .accessibilityIdentifier("share.text")
                TidePill(title: "发出去", enabled: !busy, fullWidth: true) { Task { await send() } }
                    .accessibilityIdentifier("share.send")
            }
        }
        .padding(.horizontal, Tide.pageMargin)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Tide.paper)
    }

    private func render() async {
        guard let part else { return }
        // 先出正在看的样式，再出另外两张。
        for style in [current] + PosterStyle.allCases.filter({ $0 != current }) {
            if previews[style]?.content == part { continue }
            await Task.yield()
            if Task.isCancelled { return }
            previews[style] = PosterImage.render(part, style: style, scale: 2).map { (part, $0) }
        }
    }

    /// 导出时才画全尺寸：三倍，1080 像素宽。
    private func export() async -> Data? {
        guard let part, let poster = PosterImage.render(part, style: current, scale: 3) else { return nil }
        let image = poster.image
        return await Task.detached { image.pngData() }.value
    }

    private func save() async {
        busy = true
        defer { busy = false }
        notice = nil
        guard let png = await export() else {
            notice = "没能生成图片，可以先发文字。"
            return
        }
        let outcome = await PosterAlbum.save(png)
        notice = outcome.message
        if outcome.sharesInstead {
            share(png, excluded: [.saveToCameraRoll])
        } else if outcome == .saved, !reduceMotion {
            withAnimation(.easeIn(duration: 0.18)) { dipped = true }
            try? await Task.sleep(for: .milliseconds(200))
            withAnimation(.spring(response: 0.4, dampingFraction: 0.6)) { dipped = false }
        }
    }

    /// 只开系统面板。发没发出去由面板说了算，这里不说「已发送」。
    private func send() async {
        busy = true
        defer { busy = false }
        notice = nil
        guard let png = await export() else {
            notice = "没能生成图片，可以先发文字。"
            return
        }
        share(png, excluded: PosterAlbum.allowed ? [] : [.saveToCameraRoll])
    }

    private func share(_ png: Data, excluded: [UIActivity.ActivityType]) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("share", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        let file = folder.appendingPathComponent("fubiao.png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: file)
            sharing = Sharing(item: file, excluded: excluded)
        } catch {
            notice = "没能打开分享，手机空间可能不够。"
        }
    }
}

enum PosterAlbum {
    /// 没有用途说明时，直接写相册和系统面板里的「存储图像」都会让系统结束应用。
    static var allowed: Bool { Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") != nil }

    static func save(_ png: Data) async -> PosterSave {
        guard allowed else { return .unsupported }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return .denied }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: png, options: nil)
            }
            return .saved
        } catch {
            return .failed
        }
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let item: Any
    let excluded: [UIActivity.ActivityType]
    let done: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [item], applicationActivities: nil)
        controller.excludedActivityTypes = excluded
        controller.completionWithItemsHandler = { _, _, _, _ in done() }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
