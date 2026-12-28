import AppKit
import SwiftUI

extension Store {
    var reviewSections: [ReviewSection] {
        ReviewSection.build(entries: reviewEntries, local: localReviewCards, remote: remoteReview, association: association)
    }
}

#if DEBUG
/// 今日回顾画板里要先划掉一条。
@MainActor
enum ReviewBoard {
    static var strike = false
}
#endif

/// 写在海面上的日期、标题和还有几件。
struct ReviewHeading: View {
    @ObservedObject var store: Store
    let paneWidth: CGFloat

    var body: some View {
        let total = store.reviewSections.reduce(0) { $0 + $1.items.count }
        let done = total == 0 && store.library.settings.showReview
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                ActionButton(title: "今天先到这儿", face: .sky, height: .small) { store.navigate(.inbox) }
            }
            .padding(.horizontal, 14)
            .frame(height: HeaderMetrics.height)
            VStack(alignment: .leading, spacing: 0) {
                if !done {
                    Text(TodoTime.format(Date(), "M 月 d 日 EEE", TodoTime.calendar(TimeZone.current.identifier)))
                        .font(.ui(12.5, .semibold))
                        .foregroundStyle(Palette.skyTeal)
                }
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(done ? "今天都看完了" : "今日回顾")
                        .font(.ui(done ? 21 : 24, .semibold))
                        .foregroundStyle(Palette.sky)
                        .accessibilityAddTraits(.isHeader)
                    if total > 0 {
                        Text("还有 \(total) 件").font(.ui(13.5)).foregroundStyle(Palette.skyLink)
                    }
                }
            }
            // 灯塔右边的小岛伸过分隔线约 130，标题从它右边起。
            .padding(.leading, max(144, (paneWidth - 640) / 2))
            // 写在天空里，不压海平线
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// 今日回顾的纸面：到期事项、没有日期的待办、值得重读和关联。看完就到头。
struct ReviewView: View {
    @ObservedObject var store: Store
    @StateObject private var completion = ReviewCompletion()
    @State private var retiming: Entry?
    @State private var customTime: Entry?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let sections = store.reviewSections
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(sections) { section in
                    sectionView(section, first: section.id == sections.first?.id)
                }
                if sections.isEmpty { ending }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.26), value: sections.flatMap { $0.items.map(\.id) })
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 10)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
            .paperScrollbars()
        }
        .clipped()
        .task {
            #if DEBUG
            if ReviewBoard.strike, let entry = store.reviewEntries.first(where: { $0.reminder?.status == .scheduled }) {
                completion.complete(entry.id, in: store)
            }
            #endif
            await store.loadReview()
        }
        .sheet(item: $customTime) { entry in
            ReminderPickerSheet(title: entry.displayTitle, existing: entry.reminder?.date, confirm: { date in
                customTime = nil
                reschedule(entry, date)
            }, remove: nil)
        }
        .onDisappear { completion.flush(in: store) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            completion.flush(in: store)
        }
    }

    // MARK: - 结束和关着

    @ViewBuilder private var ending: some View {
        if store.library.settings.showReview {
            VStack(alignment: .leading, spacing: 14) {
                Text("明天第一次打开时再来。剩下的都在列表里，不用今天处理。")
                    .font(.ui(13.5)).foregroundStyle(Palette.body)
                    .fixedSize(horizontal: false, vertical: true)
                ActionButton(title: "回到列表") { store.navigate(.inbox) }
            }
            .padding(.top, 10)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("每日回顾关着").font(.ui(18, .semibold)).foregroundStyle(Palette.ink)
                Text("到期的事、没有日期的待办和可能有关联的记录，都会放在这里。")
                    .font(.ui(13.5)).foregroundStyle(Palette.body)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    ActionButton(title: "打开每日回顾", face: .solid) {
                        store.updateSettings { $0.showReview = true }
                        Task { await store.loadReview() }
                    }
                    ActionButton(title: "回到列表", face: .quiet) { store.navigate(.inbox) }
                }
                .padding(.top, 10)
            }
            .padding(.top, 10)
        }
    }

    // MARK: - 分节

    private func sectionView(_ section: ReviewSection, first: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(section.group.title)
                .font(.ui(14, .semibold))
                .foregroundStyle(Palette.teal)
                .padding(.top, first ? 4 : 18)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Rectangle().fill(Palette.line).frame(height: 1) }
                itemView(item, group: section.group).transition(.opacity)
            }
        }
    }

    @ViewBuilder
    private func itemView(_ item: ReviewSection.Item, group: ReviewSection.Group) -> some View {
        switch item {
        case .due(let entry):
            dueRow(entry)
        case .task(let entry):
            taskRow(entry)
        case .remote(let card):
            if group == .undated || group == .proposed {
                remoteTaskRows(card)
            } else {
                remoteCard(card)
            }
        case .association(let idea, let article, let evidence):
            associationRow(idea: idea, article: article, evidence: evidence)
        }
    }

    /// 底板、标题、一行说明和这一条能做的事。点标题那块打开记录。
    private func row<Actions: View, Extra: View>(
        tile: KindTile, title: String, detail: [String], tone: Color = Palette.sub, done: Bool = false,
        open: @escaping () -> Void,
        @ViewBuilder extra: () -> Extra, @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            tile.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Button(action: open) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.ui(15, .medium))
                            .foregroundStyle(done ? Palette.sub : Palette.ink)
                            .strikethrough(done)
                            .lineLimit(2)
                        if !detail.isEmpty {
                            HStack(spacing: 10) {
                                ForEach(detail, id: \.self) { Text($0).lineLimit(1) }
                            }
                            .font(.ui(12))
                            .foregroundStyle(tone)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(FocusRing(shape: RoundedRectangle(cornerRadius: 6)))
                .pointer()
                extra()
                FlowLine(spacing: 4) { actions() }.padding(.top, 8)
            }
        }
        .padding(.vertical, 14)
    }

    private func agent(_ id: UUID) -> String? { store.entries.first { $0.id == id }?.agentLabel }

    private func kindTile(_ id: UUID) -> KindTile {
        let entry = store.entries.first { $0.id == id }
        return KindTile(kind: entry?.kind ?? .note, glyph: entry?.glyph)
    }

    private func open(_ id: UUID) { store.open(id, returnTo: .review) }

    private func dueRow(_ entry: Entry) -> some View {
        let done = completion.pending.contains(entry.id)
        let calendar = TodoTime.calendar(entry.reminder?.timezone ?? entry.timezone)
        let when = entry.reminder?.date.map {
            TodoTime.headline($0, now: Date(), calendar: calendar) + "，" + TodoTime.relative($0, now: Date(), calendar: calendar)
        }
        return row(tile: KindTile(kind: .task, due: true), title: entry.displayTitle,
                   detail: [done ? "已完成" : when, agent(entry.id)].compactMap { $0 },
                   tone: done ? Palette.teal : Palette.rust, done: done, open: { open(entry.id) }) {
            EmptyView()
        } actions: {
            if done {
                ActionButton(title: "撤销", icon: .undo, height: .small) { completion.undo(entry.id) }
            } else {
                ActionButton(title: "完成", icon: .tick, height: .small) { completion.complete(entry.id, in: store) }
                ActionButton(title: "一小时后", face: .quiet, height: .small) {
                    store.setReminder(entry, status: .scheduled, date: Date().addingTimeInterval(3600))
                    Task { await store.sync() }
                }
                ActionButton(title: "改时间", face: .quiet, height: .small) { retiming = entry }
                    .popover(isPresented: Binding(get: { retiming?.id == entry.id },
                                                  set: { if !$0 { retiming = nil } }), arrowEdge: .bottom) {
                        QuickTimeMenu(pick: { retiming = nil; reschedule(entry, $0) },
                                      custom: { retiming = nil; customTime = entry })
                    }
            }
        }
    }

    private func taskRow(_ entry: Entry) -> some View {
        let done = completion.pending.contains(entry.id)
        let calendar = TodoTime.calendar(TimeZone.current.identifier)
        let saved = TodoTime.format(entry.createdAt, "M 月 d 日", calendar) + "收下"
        return row(tile: kindTile(entry.id), title: entry.displayTitle,
                   detail: [done ? "已完成" : saved, agent(entry.id),
                            TitleEcho.distinct(entry.originalText, from: entry.displayTitle)].compactMap { $0 },
                   done: done, open: { open(entry.id) }) {
            EmptyView()
        } actions: {
            if done {
                ActionButton(title: "撤销", icon: .undo, height: .small) { completion.undo(entry.id) }
            } else {
                ActionButton(title: "定个时间", icon: .clock, height: .small) { open(entry.id) }
                ActionButton(title: "完成", face: .quiet, height: .small) { completion.complete(entry.id, in: store) }
                ActionButton(title: "明天再看", face: .quiet, height: .small) { store.snoozeReview(entry) }
            }
        }
    }

    private func openCitation(_ citation: Citation) {
        if !store.openDetailCitation(citation, returnTo: .review) {
            store.notice = "这条引用在本机不可用。"
        }
    }

    @ViewBuilder private func laterAndSkip(_ card: ReviewCard) -> some View {
        ActionButton(title: "明天再看", face: .quiet, height: .small) { store.actOnReview(card, action: "snooze") }
        ActionButton(title: "略过", face: .quiet, height: .small) { store.actOnReview(card, action: "dismiss") }
    }

    private func remoteTaskRows(_ card: ReviewCard) -> some View {
        VStack(spacing: 0) {
            ForEach(card.items) { citation in
                row(tile: kindTile(citation.entryId), title: citation.title,
                    detail: [TitleEcho.distinct(card.insight ?? card.reason, from: citation.title),
                             agent(citation.entryId)].compactMap { $0 },
                    open: { openCitation(citation) }) {
                    EmptyView()
                } actions: {
                    ActionButton(title: "定个时间", icon: .clock, height: .small) { openCitation(citation) }
                    laterAndSkip(card)
                }
            }
        }
    }

    @ViewBuilder private func remoteCard(_ card: ReviewCard) -> some View {
        if let first = card.items.first {
            row(tile: kindTile(first.entryId), title: card.insight ?? first.title,
                detail: [card.reason, card.insight == nil ? agent(first.entryId) : nil].compactMap { $0 },
                open: { openCitation(first) }) {
                // 不止一条记录，或标题位置写的是推论时，逐条列出可打开的出处。
                if card.items.count > 1 || card.insight != nil {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(card.items) { citation in
                            HStack(spacing: 10) {
                                Text(citation.title).font(.ui(12.5)).foregroundStyle(Palette.body).lineLimit(1)
                                if let agent = agent(citation.entryId) {
                                    Text(agent).font(.ui(12)).foregroundStyle(Palette.sub).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                ActionButton(title: citation.paragraphId == nil ? "打开记录" : "查看原文",
                                             face: .text, height: .small) { openCitation(citation) }
                            }
                        }
                    }
                    .padding(.top, 6)
                }
            } actions: {
                ActionButton(title: "打开", height: .small) { openCitation(first) }
                laterAndSkip(card)
            }
        }
    }

    private func associationRow(idea: Entry, article: Entry, evidence: Citation) -> some View {
        row(tile: kindTile(idea.id), title: idea.displayTitle,
            detail: ["和《\(article.displayTitle)》的原文共享线索"] + [idea, article].compactMap(\.agentLabel),
            open: { open(idea.id) }) {
            Text(evidence.quote)
                .font(.ui(13)).foregroundStyle(Palette.body).lineSpacing(4).lineLimit(2)
                .textSelection(.enabled)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.top, 8)
        } actions: {
            ActionButton(title: "打开想法", height: .small) { open(idea.id) }
            ActionButton(title: "查看原文段落", face: .quiet, height: .small) {
                store.open(article.id, tab: .snapshot, anchor: evidence.paragraphId, returnTo: .review)
            }
            ActionButton(title: "不相关", face: .quiet, height: .small) { store.skipAssociation() }
        }
    }

    private func reschedule(_ entry: Entry, _ date: Date) {
        if store.changeReminder(entry, .scheduled, date: date) != nil { Task { await store.sync() } }
    }
}
