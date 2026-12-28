import SwiftUI

// MARK: - 快捷时间菜单

/// 「改时间」弹出的菜单。时间在打开和点下时都从现在算。
struct QuickTimeMenu: View {
    let pick: (Date) -> Void
    let custom: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            VStack(spacing: 0) {
                ForEach(QuickTime.options(now: context.date)) { option in
                    MenuRow(icon: option.icon, title: option.title, key: option.detail) {
                        // 菜单开着时时间可能已经走过去
                        if let fresh = QuickTime.options(now: Date()).first(where: { $0.kind == option.kind }) {
                            pick(fresh.date)
                        }
                    }
                }
                MenuSeparator()
                MenuRow(icon: .cal, title: "选别的时间…", action: custom)
            }
        }
        .padding(6)
        .frame(width: 226)
        .background(Palette.raised)
    }
}

extension QuickTime {
    var icon: Icon {
        switch kind {
        case .hour: .clock
        case .tonight: .moon
        case .morning: .sun
        }
    }
}

// MARK: - 左侧海面

/// 写在左侧海面上的内容。宽度随分隔线，不压到灯塔。
struct SeaLeftHeader: View {
    let head: SeaHead
    /// 右栏正开着海面上这条。
    let openOnRight: Bool
    /// 完成是否用实心按钮；右边已经有实心按钮时用白的。
    let solid: Bool
    let width: CGFloat
    let small: Bool
    let now: Date
    let open: (Entry) -> Void
    let complete: (Entry) -> Void
    let retime: (Entry, Date) -> Void
    let customTime: (Entry) -> Void
    let showAll: () -> Void
    let undoDone: () -> Void

    @State private var picking = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch head {
            case .due(let first, let next, let count):
                if openOnRight { after(next) } else { due(first, more: count) }
            case .done:
                done
            case .quiet:
                quiet
            }
        }
        .id(key)
        .transition(reduceMotion ? .identity : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 13)).animation(.timingCurve(0, 0, 0.2, 1, duration: 0.34)),
            removal: .opacity.combined(with: .offset(y: -10)).animation(.timingCurve(0.4, 0, 1, 1, duration: 0.23))))
        .animation(reduceMotion ? nil : .default, value: key)
        .padding(.leading, 20)
    }

    private var key: String {
        switch head {
        case .due(let first, _, _): first.id.uuidString + (openOnRight ? "-open" : "")
        case .done: "done"
        case .quiet: "quiet"
        }
    }

    /// 日头左缘在分隔线往左约 147 pt。
    private var textWidth: CGFloat { min(180, max(120, width - 170)) }
    private var timeSize: CGFloat { small ? 34 : 44 }

    private func time(_ entry: Entry) -> String {
        guard let date = entry.reminder?.date else { return "" }
        return TodoTime.format(date, "HH:mm", TodoTime.calendar(TimeZone.current.identifier))
    }

    private func due(_ entry: Entry, more: Int) -> some View {
        let label = SeaPlan.dueLabel(entry.reminder?.date ?? now, now: now)
        let tone = label.overdue ? Palette.skyDue : Palette.skyTeal
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    LineIcon(.bell, size: 13, weight: 2)
                    Text(label.text).font(.ui(12.5, .semibold))
                }
                .foregroundStyle(tone)
                if more > 0 {
                    Button(action: showAll) {
                        Text("还有 \(more) 条").font(.ui(12.5)).foregroundStyle(Palette.skyLink)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointer()
                    .help("到待办里看全部")
                }
            }
            Button { open(entry) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(time(entry))
                        .font(.ui(timeSize, .medium))
                        .foregroundStyle(Palette.sky)
                    Text(entry.displayTitle)
                        .font(.ui(16, .semibold))
                        .foregroundStyle(Palette.sky)
                        .lineLimit(small ? 1 : 2)
                        .multilineTextAlignment(.leading)
                        .frame(width: textWidth, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointer()
            .accessibilityHint("打开这条待办")
            HStack(spacing: 6) {
                ActionButton(title: "完成", icon: .tick, face: solid ? .solid : .outlined) { complete(entry) }
                ActionButton(title: "改时间", face: .sky) { picking = true }
                    .popover(isPresented: $picking, arrowEdge: .bottom) {
                        QuickTimeMenu(pick: { picking = false; retime(entry, $0) },
                                      custom: { picking = false; customTime(entry) })
                    }
            }
            .padding(.top, small ? 8 : 12)
        }
    }

    /// 海面这条已经在右边打开，时间滑过去了，左边接着说下一条。
    @ViewBuilder private func after(_ next: Entry?) -> some View {
        if let next {
            Text("接下来").font(.ui(12.5, .semibold)).foregroundStyle(Palette.skyTeal)
            Button { open(next) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(time(next)).font(.ui(28, .medium)).foregroundStyle(Palette.sky)
                    Text(next.displayTitle).font(.ui(14, .semibold)).foregroundStyle(Palette.sky)
                        .lineLimit(2).multilineTextAlignment(.leading)
                        .frame(width: textWidth, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointer()
        } else {
            Text("今天只剩右边这一条")
                .font(.ui(14, .semibold))
                .foregroundStyle(Palette.sky)
                .frame(width: textWidth, alignment: .leading)
        }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                LineIcon(.tick, size: 14, weight: 2.4)
                Text("刚刚完成").font(.ui(12.5, .semibold))
            }
            .foregroundStyle(Palette.skyTeal)
            Text("今天的提醒\n都完成了")
                .font(.ui(small ? 18 : 21, .semibold))
                .foregroundStyle(Palette.sky)
                .padding(.top, 6)
            ActionButton(title: "撤销完成", icon: .undo, face: .sky, height: .small, action: undoDone)
                .padding(.top, small ? 6 : 10)
                .padding(.leading, -8)
        }
    }

    private var quiet: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(TodoTime.format(now, "M 月 d 日 EEE", TodoTime.calendar(TimeZone.current.identifier)))
                .font(.ui(12.5, .semibold))
                .foregroundStyle(Palette.skyTeal)
            Text("今天没有要提醒的事")
                .font(.ui(18, .semibold))
                .foregroundStyle(Palette.sky)
                .frame(maxWidth: textWidth + 40, alignment: .leading)
        }
    }
}

// MARK: - 右侧海面：打开的待办

/// 打开待办时写在右侧海面上的状态和大号时间，右上角是书签、分享、更多。
struct SeaTodoHeader: View {
    @ObservedObject var store: Store
    let entry: Entry
    let paneWidth: CGFloat
    let seaHeight: CGFloat
    /// 从左侧海面接过来时，时间要滑过来的水平距离。
    let slideFrom: CGFloat?
    let onDelete: () -> Void

    @State private var settled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 宽窗口和纸面正文左缘对齐；窄窗口也要让开分隔线右边的灯塔和树，否则字压在深色上读不清。
    static func leading(paneWidth: CGFloat) -> CGFloat { max(144, (paneWidth - 640) / 2) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            content(now: context.date)
        }
        .overlay(alignment: .top) { tools }
        .onAppear { settled = true }
    }

    private var tools: some View {
        HStack(spacing: 2) {
            if let context = store.returnContext {
                ActionButton(title: context.label, icon: .left, face: .sky, height: .small) {
                    store.returnContext = nil
                    switch context {
                    case .seek: store.navigate(.search)
                    case .review: store.navigate(.review)
                    }
                }
            }
            Spacer(minLength: 0)
            RecordActions(store: store, entry: entry, compact: true, sky: true, onDelete: onDelete)
        }
        .padding(.leading, 14).padding(.trailing, 14).padding(.top, 11)
    }

    private func content(now: Date) -> some View {
        let card = store.reminderPresentation(entry, now: now)
        let small = seaHeight <= 200
        let date = entry.reminder?.status == .undated ? nil : entry.reminder?.date
        let calendar = TodoTime.calendar(entry.reminder?.timezone ?? entry.timezone)
        let slides = slideFrom != nil && !reduceMotion
        let start = slides && !settled
        // 在别的时区定的时间要写明是哪里的几点
        let zone = date != nil && calendar.timeZone.identifier != TimeZone.current.identifier
            ? TodoTime.zoneName(calendar.timeZone) : nil
        let tone = card.tone == .rust ? Palette.skyDue : Palette.skyTeal
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                LineIcon(card.icon, size: 14, weight: 2)
                Text(card.status).font(.ui(12.5, .semibold))
            }
            .foregroundStyle(tone)
            if let date {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(TodoTime.format(date, "HH:mm", calendar))
                        .font(.ui(small ? 44 : 56, .medium))
                        .foregroundStyle(Palette.sky)
                        .opacity(card.done ? 0.62 : 1)
                        .scaleEffect(start ? 44 / (small ? 44 : 56) : 1, anchor: .topLeading)
                        .offset(x: start ? slideFrom ?? 0 : 0, y: start ? (small ? 0 : 14) : 0)
                        .animation(slides ? .timingCurve(0.22, 1, 0.36, 1, duration: 0.46) : nil, value: settled)
                    Text(dayName(date, now: now, calendar: calendar) + (zone.map { "  " + $0 } ?? ""))
                        .font(.ui(16, .semibold))
                        .foregroundStyle(Palette.sky)
                        .opacity(start ? 0 : 1)
                        .animation(slides ? .easeOut(duration: 0.2).delay(0.24) : nil, value: settled)
                }
            } else if let prompt = card.prompt {
                Text(prompt)
                    .font(.ui(24, .semibold))
                    .foregroundStyle(Palette.sky)
                    .padding(.top, 8)
            }
            if let line = card.relative {
                Text(line)
                    .font(.ui(13))
                    .foregroundStyle(Palette.skyLink)
                    .opacity(start ? 0 : 1)
                    .animation(slides ? .easeOut(duration: 0.2).delay(0.24) : nil, value: settled)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
        .padding(.leading, Self.leading(paneWidth: paneWidth))
        .padding(.top, small ? 50 : 64)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// 今天、明天、12 月 28 日：大号时间旁边只写哪一天。
    private func dayName(_ date: Date, now: Date, calendar: Calendar) -> String {
        String(TodoTime.headline(date, now: now, calendar: calendar).dropLast(6))
    }
}
