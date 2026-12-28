import SwiftUI

// MARK: - 类型图形

/// 待办用空心圆表示未完成，实心圆加勾只表示已完成。
enum Glyph: CaseIterable {
    case read, idea, task, done, note, voice

    var icon: Icon {
        switch self {
        case .read: .book
        case .idea: .bulb
        case .task: .ring
        case .done: .tick
        case .note: .pen
        case .voice: .wave
        }
    }
}

struct KindGlyph: View {
    let glyph: Glyph
    let color: Color
    var size: CGFloat = 20

    var body: some View {
        if glyph == .done {
            Circle().fill(color)
                .overlay { LineIcon(.tick, size: size * 0.75, weight: 2.8).foregroundStyle(Palette.paper) }
                .frame(width: size * 0.82, height: size * 0.82)
                .frame(width: size, height: size)
        } else {
            LineIcon(glyph.icon, size: size).foregroundStyle(color)
        }
    }
}

/// 图标底板：列表 36、大号 44。到期换成铃铛，不只靠颜色。
struct KindTile: View {
    let kind: Kind
    var glyph: Glyph?
    var size: CGFloat = 36
    var due = false
    var muted = false

    var body: some View {
        let icon = size >= 44 ? 22 : (size * 0.53).rounded()
        Group {
            if due {
                LineIcon(.bell, size: icon)
            } else {
                KindGlyph(glyph: glyph ?? kind.glyph, color: muted ? Palette.hint : Palette.kind(kind), size: icon)
            }
        }
        .foregroundStyle(muted ? Palette.hint : due ? Palette.dueInk : Palette.kind(kind))
        .frame(width: size, height: size)
        .background(muted ? Palette.field : due ? Palette.dueTile : Palette.kindTile(kind),
                    in: RoundedRectangle(cornerRadius: size >= 44 ? 14 : (size * 0.31).rounded(), style: .continuous))
    }
}

extension Kind {
    var glyph: Glyph {
        switch self {
        case .article: .read
        case .idea: .idea
        case .task: .task
        case .note: .note
        }
    }
}

extension Entry {
    /// 已完成的待办换成带勾的实心圆。
    var glyph: Glyph { kind == .task && reminder?.status == .completed ? .done : kind.glyph }
}
