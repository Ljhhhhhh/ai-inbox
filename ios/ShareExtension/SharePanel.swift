import ImageIO
import SwiftUI

/// 「收进浮标」：涨上来的潮水，下面一张纸。照 docs/android-fubiao.md「分享」一节。
struct SharePanel: View {
    @ObservedObject var session: ShareSession
    let finish: () -> Void
    let cancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    @State private var fieldsHeight: CGFloat = 0
    @FocusState private var writing: Bool

    private var saved: Bool { if case .saved = session.phase { true } else { false } }

    var body: some View {
        ZStack(alignment: .bottom) {
            SurfSky().opacity(shown ? 1 : 0)
                .onTapGesture { writing = false }
            sheet
                .offset(y: shown || reduceMotion ? 0 : 420)
                .opacity(shown ? 1 : 0)
        }
        .onAppear {
            withAnimation(reduceMotion ? nil : .interpolatingSpring(stiffness: 300, damping: 27)) { shown = true }
        }
        .task { await session.load() }
    }

    private var sheet: some View {
        VStack(spacing: 0) {
            SurfBand(saved: saved)
            Group {
                if case let .saved(accepted, skipped) = session.phase {
                    receipt(accepted: accepted, skipped: skipped)
                } else {
                    form
                }
            }
            .frame(maxWidth: .infinity)
            .background { Tide.raised.ignoresSafeArea(edges: .bottom) }
        }
    }

    // MARK: - 表单

    private var form: some View {
        VStack(spacing: 0) {
            // 固定在纸面上沿：件数多、字号大、键盘弹起时「取消」也不会滚走。
            header
            // 放得下按内容高，放不下就滚。结构不能随高度换：键盘一弹出换掉输入框，焦点就丢了。
            ScrollView {
                fields.onGeometryChange(for: CGFloat.self, of: \.size.height) { fieldsHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: fieldsHeight)
            bar
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 12) {
            if session.blocked {
                Text(session.blockedMessage).tideFont(15).foregroundStyle(Tide.rust)
                if session.rows.count > 1 { rows }
            } else {
                ShareCard(session: session)
                if session.rows.count > 1 { rows }
                else if session.reading { Text("正在读取分享").tideFont(13.5).foregroundStyle(Tide.sub) }
                TideChips(options: ShareSession.kinds, selected: session.kind, label: Self.label,
                          enabled: session.phase == .editing) { session.selectedKind = $0 }
                VStack(spacing: 4) {
                    TextField("", text: $session.note,
                              prompt: Text(notePrompt).foregroundStyle(Tide.hint), axis: .vertical)
                        .lineLimit(1...4)
                        .tideFont(15.5)
                        .foregroundStyle(Tide.body)
                        .tint(Tide.teal)
                        .focused($writing)
                        .disabled(session.phase != .editing)
                        .frame(minHeight: 44)
                        .accessibilityLabel("加一句备注")
                        .accessibilityIdentifier("share.note")
                    Tide.line.frame(height: 1)
                }
            }
        }
        .padding(.horizontal, Tide.pageMargin)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(alignment: .center) {
            Text("收进浮标").tideFont(20, .semibold).foregroundStyle(Tide.ink).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Button(action: cancel) {
                Text("取消").tideFont(15, .medium).foregroundStyle(Tide.sub)
                    .padding(.horizontal, 10).frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(TidePressStyle())
            .disabled(session.phase == .saving)
            .accessibilityIdentifier("share.cancel")
        }
        .padding(.horizontal, Tide.pageMargin)
        .padding(.bottom, 8)
    }

    private var notePrompt: String {
        !session.links.isEmpty && session.kind == .article ? "给这篇文章加一句话…" : "加一句备注，不加也行"
    }

    /// 多件时一件一行。
    private var rows: some View {
        VStack(alignment: .leading, spacing: 6) {
            let skipped = session.skipped.count
            if skipped > 0, !session.reading {
                Text("能收 \(session.acceptedCount) 件，跳过 \(skipped) 件").tideFont(15).foregroundStyle(Tide.rust)
            }
            ForEach(session.rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.name).tideFont(13.5).foregroundStyle(Tide.body).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    switch row.result {
                    case nil: Text("读取中").tideFont(13).foregroundStyle(Tide.sub)
                    case .success?: Text("已备好").tideFont(13).foregroundStyle(Tide.teal)
                    case let .failure(reason)?:
                        Text("跳过：\(reason.message)").tideFont(13).foregroundStyle(Tide.rust).lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var bar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error = session.error {
                Text("没存成：\(error)\n内容还在这里，可以再点一次。").tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
                    .accessibilityIdentifier("share.error")
            }
            // 字放大放不下时主按钮单独占一行。
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { think; button }
                VStack(alignment: .leading, spacing: 4) { think; button }
            }
        }
        .padding(.horizontal, Tide.pageMargin)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var think: some View {
        if session.paired, !session.blocked {
            Button { session.think.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: session.think ? "sparkle" : "moon.zzz").font(.system(size: 14))
                    Text("主动思考").tideFont(14, .medium)
                    Text(session.think ? "开" : "关").tideFont(14)
                }
                .foregroundStyle(session.think ? Tide.teal : Tide.sub)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .fixedSize()
            }
            .buttonStyle(TidePressStyle(base: session.think ? Tide.mint : Tide.field))
            .disabled(session.phase != .editing)
            .accessibilityLabel("主动思考")
            .accessibilityValue(session.think ? "开" : "关")
            .accessibilityAddTraits(.isToggle)
        }
    }

    @ViewBuilder private var button: some View {
        if session.blocked {
            TidePill(title: "关闭", primary: false, minHeight: 50, fullWidth: true, action: cancel)
                .accessibilityIdentifier("share.close")
        } else {
            TidePill(title: session.buttonTitle, enabled: session.canSave, minHeight: 50, fullWidth: true) {
                writing = false
                Task { await session.save() }
            }
            .frame(minWidth: 140)
            .accessibilityIdentifier("share.save")
        }
    }

    // MARK: - 回执

    private func receipt(accepted: Int, skipped: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("收下了").tideFont(18, .semibold).foregroundStyle(Tide.ink)
            Text(skipped > 0 ? "已存本机，收下 \(accepted) 件，跳过 \(skipped) 件" : "已存本机")
                .tideFont(13.5).foregroundStyle(Tide.sub)
            Text("下次打开浮标时放进最近收下。").tideFont(13.5).foregroundStyle(Tide.sub)
            TidePill(title: "完成", minHeight: 50, fullWidth: true, action: finish)
                .padding(.top, 12)
                .accessibilityIdentifier("share.done")
        }
        .padding(.horizontal, Tide.pageMargin)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
        .onAppear { AccessibilityNotification.Announcement("收下了，已存本机").post() }
    }

    static func label(_ kind: InboxKind) -> String {
        switch kind {
        case .idea: "想法"
        case .article: "阅读"
        case .task: "待办"
        case .note: "笔记"
        }
    }
}

/// 纸条卡：类型底板或最多三张缩略图，标题两行，来源一行。
private struct ShareCard: View {
    @ObservedObject var session: ShareSession
    @State private var thumbnails: [UIImage] = []

    var body: some View {
        HStack(spacing: 12) {
            if thumbnails.isEmpty {
                tile
            } else {
                ZStack(alignment: .leading) {
                    // 第一张在最上面，后面几张依次露出右边一条。
                    ForEach(Array(thumbnails.enumerated().reversed()), id: \.offset) { index, image in
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Tide.field, lineWidth: 1.5))
                            .offset(x: CGFloat(index) * 10)
                    }
                }
                .frame(width: 44 + CGFloat(thumbnails.count - 1) * 10, alignment: .leading)
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                if !heading.isEmpty { Text(heading).tideFont(15.5, .semibold).foregroundStyle(Tide.ink).lineLimit(2) }
                Text(source).tideFont(13).foregroundStyle(Tide.sub).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(minHeight: 72)
        .background(Tide.field, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
        .task(id: images.map(\.id)) { await loadThumbnails() }
    }

    private var tile: some View {
        switch session.kind {
        case .idea: KindTile(glyph: .idea, ink: Tide.ideaInk, background: Tide.ideaBG)
        case .article: KindTile(glyph: .book, ink: Tide.readInk, background: Tide.readBG)
        case .task: KindTile(glyph: .task, ink: Tide.taskInk, background: Tide.taskBG)
        case .note: KindTile(glyph: .note, ink: Tide.noteInk, background: Tide.noteBG)
        }
    }

    private var images: [ShareItemFile] { Array(session.files.filter { $0.kind == "image" }.prefix(3)) }

    /// 按显示尺寸解一张小图，不把原图整张读进内存。
    private func loadThumbnails() async {
        let urls = images.map { session.handoff.stagedFile($0.id, submission: session.submission) }
        let decoded = await Task.detached {
            urls.compactMap { url -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
                else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 160
                ] as CFDictionary)
            }
        }.value
        thumbnails = decoded.map { UIImage(cgImage: $0) }
    }

    private var heading: String {
        if let title = session.title { return title }
        let text = session.texts.first ?? session.links.first
        return text ?? session.files.map(\.filename).joined(separator: "、")
    }

    private var source: String {
        let files = session.files
        if let link = session.links.first {
            let host = URL(string: link)?.host?.lowercased() ?? ""
            let name = Self.sites.first { $0.hosts.contains(host) }?.name
            let extra = session.links.count + files.count > 1 ? "，共 \(session.acceptedCount) 件" : ""
            if let name { return "链接，来自" + (name.first?.isASCII == true ? " " : "") + name + extra }
            return host + extra
        }
        guard !files.isEmpty else { return session.reading && session.acceptedCount == 0 ? "正在读取分享" : "文字" }
        let kind = files.allSatisfy { $0.kind == "image" } ? "图片"
            : files.allSatisfy { $0.mimeType.hasPrefix("audio/") } ? "音频"
            : files.allSatisfy { $0.mimeType == "application/pdf" } ? "PDF" : "文件"
        return session.acceptedCount > 1 ? "\(kind)，共 \(session.acceptedCount) 件" : kind
    }

    /// 和安卓端同一份来源名称。
    private static let sites: [(name: String, hosts: Set<String>)] = [
        ("公众号", ["mp.weixin.qq.com"]),
        ("X", ["twitter.com", "www.twitter.com", "mobile.twitter.com", "x.com", "www.x.com", "mobile.x.com", "t.co"]),
        ("GitHub", ["github.com", "www.github.com"]),
        ("小红书", ["xiaohongshu.com", "www.xiaohongshu.com", "xhslink.com", "xhslink.cn", "rednote.com", "www.rednote.com"]),
        ("抖音", ["douyin.com", "www.douyin.com", "iesdouyin.com", "www.iesdouyin.com", "v.douyin.com"]),
        ("B站", ["bilibili.com", "www.bilibili.com", "m.bilibili.com", "b23.tv"]),
    ]
}
