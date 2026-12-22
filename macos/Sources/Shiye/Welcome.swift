import AppKit
import SwiftUI

// MARK: - 新用户进度

/// 只在全新的资料库里创建。升级上来的资料库没有这一项，因此不会出现三步卡片。
struct Onboarding: Codable, Equatable {
    var welcomeSeen = false
    /// 第一条是在这台 Mac 上收下的，不是同步来的。
    var firstCaptured = false
    var panelCaptured = false
    var dismissed = false
}

/// 收下第一条之后的三步卡片。
struct StarterSteps: Equatable {
    var panelDone: Bool
    var connectDone: Bool

    /// 不该显示时为空：老用户、还没收下第一条、已关闭、已全部完成。
    static func resolve(_ progress: Onboarding?, everPaired: Bool, hasRecords: Bool) -> StarterSteps? {
        guard let progress, hasRecords, progress.welcomeSeen, progress.firstCaptured, !progress.dismissed,
              !(progress.panelCaptured && everPaired) else { return nil }
        return StarterSteps(panelDone: progress.panelCaptured, connectDone: everPaired)
    }
}

enum ClipboardLink {
    /// 剪贴板里写明 http(s) 的第一个链接。
    static func read(_ board: NSPasteboard = .general) -> String? {
        board.string(forType: .string).flatMap { Entry.explicitWebURL(in: String($0.prefix(4000)))?.absoluteString }
    }
}

// MARK: - 共用部件

enum SongTitle {
    /// 宋体粗体的全角逗号右侧空得过大，收紧一些。
    static func text(_ value: String, size: CGFloat) -> Text {
        let parts = value.components(separatedBy: "，")
        return parts.dropFirst().reduce(Text(parts[0])) { $0 + Text("，").kerning(-size * 0.3) + Text($1) }
    }
}

/// 类型色 12% 底的圆角图标块。
struct KindTile: View {
    let kind: Kind
    var glyph: Glyph?
    var size: CGFloat = 28

    var body: some View {
        KindGlyph(glyph: glyph ?? kind.glyph, color: Palette.kind(kind), size: size * 0.6)
            .frame(width: size, height: size)
            .background(Palette.kind(kind).opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.29, style: .continuous))
    }
}

/// 淡渐变底、右下远山的卡片。远山和暖日只占底部留白 `reserve`，不会到文字和按钮下面。
private struct HillCard<Content: View>: View {
    var padding: CGFloat
    /// 底部留白高度；为空时不画远山。
    var reserve: CGFloat?
    var hills = CGSize(width: 270, height: 70)
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        VStack(alignment: .leading, spacing: 0, content: content)
            .padding([.horizontal, .top], padding)
            .padding(.bottom, reserve ?? padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    LinearGradient(colors: [Palette.elevated, Palette.cardFade], startPoint: .top, endPoint: .bottom)
                    if let reserve {
                        let radius = reserve * 0.14
                        DistantHills(size: CGSize(width: hills.width, height: min(hills.height, reserve * 0.62)),
                                     sunOffset: CGSize(width: 72, height: reserve * 0.75), sunSize: radius)
                    }
                }
                .clipShape(shape)
            }
            .overlay(shape.strokeBorder(Palette.line, lineWidth: 1))
    }
}

private struct TextLinkButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .semibold))
            }
            .font(Palette.sans(12.5).weight(.semibold))
            .foregroundStyle(Palette.green)
            .fixedSize()
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer()
    }
}

// MARK: - 欢迎页

struct WelcomeView: View {
    @ObservedObject var store: Store
    /// 打开书写页并选好类型。
    let start: (Kind) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HeaderDragRegion().frame(height: HeaderMetrics.height)
            GeometryReader { pane in
                let roomy = pane.size.height >= 560
                VStack(spacing: 14) {
                    card(roomy: roomy, narrow: pane.size.width < 580)
                    footer
                }
                .frame(maxWidth: 652)
                .padding(.horizontal, roomy ? 40 : 24)
                // 略高于正中，与头部留白平衡。
                .padding(.bottom, roomy ? HeaderMetrics.height : 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { store.markWelcomeSeen() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("welcome")
    }

    private func card(roomy: Bool, narrow: Bool) -> some View {
        HillCard(padding: narrow ? 24 : 32, reserve: roomy ? 122 : 88,
                 hills: CGSize(width: narrow ? 230 : 280, height: roomy ? 74 : 54)) {
            BrandMark(size: roomy ? 52 : 44)
                .padding(.leading, -5)
            SongTitle.text("看到什么，先收进来", size: roomy ? 30 : 26)
                .font(Palette.title(roomy ? 30 : 26).weight(.bold))
                .foregroundStyle(Palette.green)
                .padding(.top, roomy ? 16 : 12)
                .accessibilityAddTraits(.isHeader)
            Text("之后再决定读、做，还是丢掉。")
                .font(Palette.sans(14))
                .foregroundStyle(Palette.muted)
                .padding(.top, 8)
            HStack(spacing: narrow ? 10 : 12) {
                WelcomeEntry(kind: .article, title: "粘贴一个链接", detail: "留着以后读", narrow: narrow) { start(.article) }
                WelcomeEntry(kind: .idea, title: "记一个想法", detail: "一句话就够", narrow: narrow) { start(.idea) }
                WelcomeEntry(kind: .task, title: "记一件待办", detail: "明天下午三点交清单", narrow: narrow) { start(.task) }
            }
            .padding(.top, roomy ? 24 : 18)
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if let combo = store.hotKeyLabel {
                Text("在任何应用里按")
                KeyCap(text: combo)
                Text("随手记")
            }
            Spacer(minLength: 8)
            if !store.connected {
                TextLinkButton(title: "连接服务器") { store.openSettingsOverlay(tab: .sync) }
                    .accessibilityIdentifier("welcome-connect")
            }
        }
        .font(Palette.sans(12.5))
        .foregroundStyle(Palette.muted)
        .lineLimit(1)
        .frame(minHeight: 26)
    }
}

private struct KeyCap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Palette.sans(12).weight(.semibold))
            .foregroundStyle(Palette.green)
            .fixedSize()
            .padding(.horizontal, 7)
            .frame(height: 21)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
    }
}

private struct WelcomeEntry: View {
    let kind: Kind
    let title: String
    let detail: String
    let narrow: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                KindTile(kind: kind, size: 32)
                Text(title)
                    .font(Palette.sans(14).weight(.semibold))
                    .foregroundStyle(Palette.ink)
                    .padding(.top, 11)
                Text(detail)
                    .font(Palette.sans(12))
                    .foregroundStyle(Palette.muted)
                    .padding(.top, 3)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .padding(narrow ? 11 : 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovered ? Palette.selected : Palette.card, in: shape)
            .overlay(shape.strokeBorder(hovered ? Palette.green.opacity(0.45) : Palette.line, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointer()
        .accessibilityLabel("\(title)，\(detail)")
        .accessibilityIdentifier("welcome-\(kind.rawValue)")
    }
}

/// 还没有记录时，左栏预告四种类型。
struct KindPreviewList: View {
    private static let rows: [(Kind, String)] = [
        (.article, "文章、视频、网页"), (.idea, "一句话、一段语音"), (.task, "带时间，到点提醒"), (.note, "留着以后查"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("收下的内容会按类型排在这里")
                .font(Palette.sans(12.5).weight(.semibold))
                .foregroundStyle(Palette.muted)
                .padding(.bottom, 10)
            ForEach(Self.rows, id: \.0) { kind, detail in
                HStack(spacing: 11) {
                    KindTile(kind: kind, size: 32)
                    Text(kind.label)
                        .font(Palette.sans(13).weight(.semibold))
                        .foregroundStyle(Palette.ink)
                    Text(detail)
                        .font(Palette.sans(12.5))
                        .foregroundStyle(Palette.muted)
                    Spacer(minLength: 0)
                }
                .lineLimit(1)
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

// MARK: - 三步卡片

struct StarterStepsCard: View {
    let steps: StarterSteps
    /// 可用的全局快捷键；为空时第二步改去设置。
    let combo: String?
    let tryPanel: () -> Void
    let setShortcut: () -> Void
    let connect: () -> Void
    let dismiss: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                SongTitle.text("收下了，还可以试试", size: 15.5)
                    .font(Palette.title(15.5).weight(.bold))
                    .foregroundStyle(Palette.green)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointer()
                .help("不再显示")
                .accessibilityLabel("关闭，不再显示")
                .accessibilityIdentifier("starter-dismiss")
            }
            .padding(.bottom, 3)
            StarterStepRow(title: "收下第一条", done: true, action: {})
            if let combo {
                StarterStepRow(title: "在其他应用里按 \(combo)记一条", done: steps.panelDone, action: tryPanel)
            } else {
                StarterStepRow(title: "在其他应用里用快捷键记一条", hint: "去设置", done: steps.panelDone, action: setShortcut)
            }
            StarterStepRow(title: "连接服务器，多设备同步", done: steps.connectDone, action: connect)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.top, 8)
        .padding(.bottom, 34)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                LinearGradient(colors: [Palette.elevated, Palette.cardFade], startPoint: .top, endPoint: .bottom)
                DistantHills(size: CGSize(width: 170, height: 30))
            }
            .clipShape(shape)
        }
        .overlay(shape.strokeBorder(Palette.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("starter-steps")
    }
}

private struct StarterStepRow: View {
    let title: String
    var hint: String?
    let done: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        if done {
            content.accessibilityElement(children: .ignore).accessibilityLabel("\(title)，已完成")
        } else {
            Button(action: action) { content }
                .buttonStyle(.plain)
                .onHover { hovered = $0 }
                .pointer()
        }
    }

    private var content: some View {
        HStack(spacing: 8) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(done ? Palette.green : Palette.muted)
            Text(title)
                .font(Palette.sans(12.5))
                .foregroundStyle(done ? Palette.muted : hovered ? Palette.green : Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 2)
            if !done {
                if let hint {
                    Text(hint).font(Palette.sans(11.5)).foregroundStyle(Palette.muted).fixedSize()
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .padding(.trailing, 6)
            }
        }
        .frame(height: 27)
        .contentShape(Rectangle())
    }
}

// MARK: - 空状态

/// 没有内容可看时，说明现状并给出下一步。
struct EmptyStateView: View {
    var kind: Kind?
    let title: String
    let detail: String
    let action: String
    let perform: () -> Void
    var secondary: (title: String, perform: () -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HeaderDragRegion().frame(height: HeaderMetrics.height)
            GeometryReader { pane in
                HillCard(padding: 28, reserve: pane.size.height >= 400 ? 92 : nil, hills: CGSize(width: 220, height: 56)) {
                    if let kind { KindTile(kind: kind, size: 36).padding(.bottom, 14) }
                    Text(title)
                        .font(Palette.title(23).weight(.bold))
                        .foregroundStyle(Palette.green)
                        .accessibilityAddTraits(.isHeader)
                    Text(detail)
                        .font(Palette.sans(13.5))
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                    HStack(spacing: 10) {
                        ActionButton(title: action, face: .solid, action: perform)
                            .accessibilityIdentifier("empty-action")
                        if let secondary { ActionButton(title: secondary.title, face: .line, action: secondary.perform) }
                    }
                    .padding(.top, 18)
                }
                .frame(maxWidth: 440)
                .padding(.horizontal, 24)
                .padding(.bottom, HeaderMetrics.height)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

extension Kind {
    /// 空状态的标题、按钮与示例。
    var emptyCopy: (title: String, action: String, example: String) {
        switch self {
        case .article: ("还没有要读的内容", "存一个链接", "比如朋友发来、还没空看的文章。")
        case .idea: ("还没有想法", "记一个想法", "比如：周会前先让每个人写三句话。")
        case .task: ("还没有待办", "记一件待办", "比如：明天下午三点交清单。")
        case .note: ("还没有笔记", "写一条笔记", "比如：打印机用的墨盒型号。")
        }
    }

    /// 选好类型后输入框里的占位文字。
    var placeholder: String {
        switch self {
        case .article: "粘贴一个链接，留着以后读…"
        case .idea: "写下想法，一句话就够…"
        case .task: "明天下午三点交清单…"
        case .note: "写下以后要查的内容…"
        }
    }
}

// MARK: - 索问的示例问法

enum SeekPrompts {
    /// 只列和已有记录对得上的问法，最多三个。
    static func questions(for entries: [Entry]) -> [String] {
        let kinds = Set(entries.map(\.kind))
        var result: [String] = []
        if kinds.contains(.article) { result.append("最近收的文章讲了什么？") }
        if kinds.contains(.task) { result.append("还有哪些待办没做完？") }
        if kinds.contains(.idea) { result.append("我最近在想哪些事？") }
        if result.count < 2 { result.append("最近一周我记了什么？") }
        if result.count < 2 { result.append("帮我总结收下的笔记") }
        return Array(result.prefix(3))
    }
}
