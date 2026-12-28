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

// MARK: - 欢迎页

/// 首次打开时的标题。主窗口把海铺到右栏时写在海面上。
struct WelcomeHeading: View {
    var onSea = true

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("看到什么，先收进来")
                .font(.ui(30, .semibold))
                .foregroundStyle(onSea ? Palette.sky : Palette.ink)
                .accessibilityAddTraits(.isHeader)
            Text("之后再决定读、做，还是丢掉。")
                .font(.ui(15))
                .foregroundStyle(onSea ? Palette.skyLink : Palette.sub)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
}

struct WelcomeView: View {
    @ObservedObject var session: AccountSession
    @ObservedObject var store: Store
    /// 打开书写页并选好类型。
    let start: (Kind) -> Void
    /// 标题已经写在海面上时，纸面里不再重复。
    var headingOnSea = false

    init(session: AccountSession, store: Store, start: @escaping (Kind) -> Void, headingOnSea: Bool = false) {
        self.session = session
        self.store = store
        self.start = start
        self.headingOnSea = headingOnSea
    }

    /// 只给在这台 Mac 上还没收下过东西的新用户。升级上来的资料库没有进度项。
    static func introduces(_ progress: Onboarding?) -> Bool {
        progress.map { !$0.firstCaptured } ?? false
    }

    var body: some View {
        GeometryReader { pane in
            ScrollView {
                Group {
                    if Self.introduces(store.library.settings.onboarding) {
                        entries
                    } else {
                        returning
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 30)
                .frame(maxWidth: .infinity, minHeight: pane.size.height, alignment: headingOnSea ? .top : .center)
            }
        }
        .background(HeaderDragRegion())
        .onAppear { store.markWelcomeSeen() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("welcome")
    }

    private var entries: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !headingOnSea { WelcomeHeading(onSea: false).padding(.bottom, 24) }
            VStack(spacing: 0) {
                WelcomeEntry(kind: .article, title: "粘贴一个链接", detail: "留着以后读") { start(.article) }
                    .groupedRow(first: true)
                WelcomeEntry(kind: .idea, title: "记一个想法", detail: "一句话就够") { start(.idea) }
                    .groupedRow()
                WelcomeEntry(kind: .task, title: "记一件待办", detail: "明天下午三点交清单") { start(.task) }
                    .groupedRow()
            }
            .rowGroup()
            if !store.connected {
                connectCard.padding(.top, 16)
            }
            footer.padding(.top, 14)
        }
    }

    private var connectCard: some View {
        HStack(spacing: 12) {
            LineIcon(.mail, size: 20, weight: 1.9).foregroundStyle(Palette.teal)
            SettingsLabel("登录浮标，手机和 Mac 一起用", "受邀用户用邮箱验证码登录，也可以连接自己的服务器")
            ActionButton(title: "连接自己的服务器", face: .quiet, height: .small) {
                store.openSettingsOverlay(tab: .sync, connectMode: .selfHosted)
            }
            .accessibilityIdentifier("welcome-connect")
            ActionButton(title: "邮箱登录", face: .solid, height: .small) {
                store.openSettingsOverlay(tab: .sync, connectMode: .email)
            }
            .accessibilityIdentifier("welcome-email-login")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.onTintedSurface, true)
        .background(Palette.mint, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("welcome-connect-card")
    }

    /// 用过的人清空了收件箱，不再重新介绍。
    private var returning: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("还没有记录").font(.ui(18, .semibold)).accessibilityAddTraits(.isHeader)
            Text("收下的内容会按类型排在左边。").font(.ui(13.5)).foregroundStyle(Palette.sub)
            ActionButton(title: "记一条", face: .solid) { start(.idea) }
                .padding(.top, 8)
                .accessibilityIdentifier("empty-action")
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if let combo = store.hotKeyLabel {
                Text("在任何应用里按")
                ForEach(combo.split(separator: " ").map(String.init), id: \.self) { KeyCap($0) }
                Text("也能记")
            }
            Spacer(minLength: 8)
            Text("不登录也能先在这台 Mac 上记")
                .font(.ui(12))
                .foregroundStyle(Palette.sub)
        }
        .font(.ui(13))
        .foregroundStyle(Palette.sub)
        .lineLimit(1)
    }
}

private struct WelcomeEntry: View {
    let kind: Kind
    let title: String
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                KindTile(kind: kind)
                SettingsLabel(title, detail)
                LineIcon(.right, size: 18, weight: 2).foregroundStyle(Palette.teal)
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(FocusRing(shape: RoundedRectangle(cornerRadius: 10)))
        .pointer()
        .accessibilityLabel("\(title)，\(detail)")
        .accessibilityIdentifier("welcome-\(kind.rawValue)")
    }
}

/// 还没有记录时，左栏预告四种类型。这四行是说明，不是记录。
struct KindPreviewList: View {
    private static let rows: [(Kind, String, String)] = [
        (.article, "文章、视频、网页", "留着以后读"), (.idea, "一句话、一段语音", "想到就记"),
        (.task, "带时间的事", "到点提醒"), (.note, "以后要查的", "型号、地址、步骤"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("收下的内容会按类型排在这里")
                .font(.ui(12, .semibold))
                .foregroundStyle(Palette.sub)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            ForEach(Self.rows, id: \.0) { kind, title, detail in
                HStack(spacing: 12) {
                    KindTile(kind: kind)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.ui(14, .medium)).foregroundStyle(Palette.ink)
                        Text(detail).font(.ui(12.5)).foregroundStyle(Palette.sub)
                    }
                    Spacer(minLength: 0)
                }
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.top, 8)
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
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("收下了，还可以试试")
                    .font(.ui(13.5, .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                IconButton(icon: .close, help: "关闭，不再显示", action: dismiss)
                    .accessibilityIdentifier("starter-dismiss")
            }
            StarterStepRow(title: "收下第一条", done: true, action: {})
            if let combo {
                StarterStepRow(title: "在别的应用里按 \(combo) 记一条", done: steps.panelDone, action: tryPanel)
            } else {
                StarterStepRow(title: "在别的应用里用快捷键记一条", hint: "去设置", done: steps.panelDone, action: setShortcut)
            }
            StarterStepRow(title: "连接服务器，几台设备一起用", hint: "去连接", done: steps.connectDone, action: connect)
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.mint, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .foregroundStyle(Palette.ink)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("starter-steps")
    }
}

private struct StarterStepRow: View {
    let title: String
    var hint: String?
    let done: Bool
    let action: () -> Void

    var body: some View {
        if done {
            content.accessibilityElement(children: .ignore).accessibilityLabel("\(title)，已完成")
        } else {
            Button(action: action) { content }
                .buttonStyle(.plain)
                .modifier(FocusRing(shape: RoundedRectangle(cornerRadius: 8)))
                .pointer()
        }
    }

    private var content: some View {
        HStack(spacing: 10) {
            if done {
                LineIcon(.tick, size: 13, weight: 2.8)
                    .foregroundStyle(Palette.onFill)
                    .frame(width: 20, height: 20)
                    .background(Palette.fill, in: Circle())
            } else {
                Circle().strokeBorder(Palette.off, lineWidth: 1.5).frame(width: 20, height: 20)
            }
            Text(title)
                .font(.ui(13))
                .foregroundStyle(done ? Palette.sub : Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if !done, let hint {
                Text(hint).font(.ui(12.5, .medium)).foregroundStyle(Palette.teal).fixedSize()
                    .padding(.trailing, 6)
            }
        }
        .frame(minHeight: 34)
        .contentShape(Rectangle())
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
