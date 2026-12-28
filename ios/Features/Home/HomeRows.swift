import SwiftUI

extension InboxKind {
    var glyph: TideGlyph {
        switch self {
        case .article: .book
        case .idea: .idea
        case .task: .task
        case .note: .note
        }
    }

    var tileInk: Color {
        switch self {
        case .article: Tide.readInk
        case .idea: Tide.ideaInk
        case .task: Tide.taskInk
        case .note: Tide.noteInk
        }
    }

    var tileBackground: Color {
        switch self {
        case .article: Tide.readBG
        case .idea: Tide.ideaBG
        case .task: Tide.taskBG
        case .note: Tide.noteBG
        }
    }
}

/// 列表行，首页和查找共用：左 44 底板，右边标题、时间、提要。
struct HomeRowView: View {
    let row: HomeRow
    var divider = true
    /// 刚收下、圆点还没落定时先藏起来。
    var hidden = false
    var player: AudioPlayer?
    var onPlay: (() -> Void)?
    var onComplete: (() -> Void)?
    /// 长按打开的菜单；读屏走同一个入口。长按手势由列表挂。
    var onMore: (() -> Void)?
    let onOpen: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private var canComplete: Bool { row.isTodo && !row.done && onComplete != nil }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            tile
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(row.title)
                        .tideFont(16, row.done ? .medium : .semibold)
                        .strikethrough(row.done)
                        .foregroundStyle(row.done ? Tide.sub : Tide.ink)
                        .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !row.time.isEmpty { time }
                }
                if !row.excerpt.isEmpty {
                    Text(row.excerpt)
                        .tideFont(13.5)
                        .foregroundStyle(row.due ? Tide.rust : Tide.sub)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                }
                if let activity = row.activity {
                    HStack(spacing: 5) {
                        if activity.running {
                            ProgressView().controlSize(.mini).tint(Tide.teal)
                        } else {
                            Circle().fill(Tide.rust).frame(width: 6, height: 6)
                        }
                        Text(activity.text).tideFont(12.5, .medium)
                    }
                    .foregroundStyle(activity.running ? Tide.teal : Tide.rust)
                }
                if !row.note.isEmpty {
                    HStack(spacing: 5) {
                        TideIcon(.bell, size: 13)
                        Text(row.note).tideFont(12.5, .medium)
                    }
                    .foregroundStyle(Tide.rust)
                }
            }
        }
        .padding(.horizontal, Tide.pageMargin)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
        .overlay(alignment: .bottom) {
            if divider { Tide.line.frame(height: 1).padding(.leading, Tide.pageMargin + 56) }
        }
        .contentShape(Rectangle())
        .opacity(hidden ? 0 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen() }
        .accessibilityActions {
            if canComplete { Button("做完了") { onComplete?() } }
            if let onMore { Button("更多操作") { onMore() } }
            if row.audio != nil && player != nil && !row.isTodo { Button("播放或暂停录音") { onPlay?() } }
        }
        .accessibilityIdentifier("home.row")
    }

    @ViewBuilder private var tile: some View {
        let glyphTile = KindTile(glyph: row.isTodo ? .task : row.kind.glyph,
                                 ink: row.due ? Tide.dueInk : row.isTodo ? Tide.taskInk : row.kind.tileInk,
                                 background: row.due ? Tide.dueBG : row.isTodo ? Tide.taskBG : row.kind.tileBackground,
                                 done: row.done && row.isTodo)
        if let audio = row.audio, let player, !row.isTodo {
            // 有录音的底板就是播放键。
            PlayButton(player: player, attachment: audio) { onPlay?() }
        } else if canComplete {
            // 待办的底板就是「做完」按钮，点它不开详情。
            Button { onComplete?() } label: { glyphTile }
                .buttonStyle(TidePressStyle(shape: AnyShape(RoundedRectangle(cornerRadius: 14, style: .continuous))))
        } else {
            glyphTile
        }
    }

    @ViewBuilder private var time: some View {
        if row.time.count == 5, row.time.dropFirst(2).first == ":" {
            Num(row.time, size: 12.5).foregroundStyle(Tide.sub)
        } else {
            Text(row.time).tideFont(12.5).foregroundStyle(Tide.sub)
        }
    }

    private var spoken: String {
        [row.isTodo ? "待办" : row.kind.label, row.title, row.excerpt, row.activity?.text ?? "", row.note, row.time, row.done ? "已完成" : ""]
            .filter { !$0.isEmpty }.joined(separator: "，")
    }
}

struct HomeHeaderView: View {
    let title: String
    /// 可折叠的分组给出当前是否收起。
    var collapsed: Bool?
    var toggle: (() -> Void)?

    var body: some View {
        if let collapsed {
            Button { toggle?() } label: {
                HStack(spacing: 8) {
                    label
                    TideIcon(.down, size: 13)
                        .foregroundStyle(Tide.sub)
                        .rotationEffect(.degrees(collapsed ? -90 : 0))
                    Spacer()
                }
                .padding(.horizontal, Tide.pageMargin)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title)，\(collapsed ? "已收起" : "已展开")")
            .accessibilityAddTraits(.isHeader)
        } else {
            label
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Tide.pageMargin)
                .padding(.top, 10)
                .padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var label: some View {
        Text(title).tideFont(12.5, .semibold).foregroundStyle(Tide.sub)
    }
}
