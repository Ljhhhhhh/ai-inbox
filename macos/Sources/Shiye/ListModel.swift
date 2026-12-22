import Foundation

// MARK: - 分组

/// 「待办」标签下的分组，顺序即显示顺序。
enum TodoGroup: String, CaseIterable {
    case overdue = "已到期", proposed = "待确认", today = "今天", tomorrow = "明天", later = "以后", undated = "无日期"
    case done = "已完成", cancelled = "已取消"

    var collapsible: Bool { self == .done || self == .cancelled }

    static func of(_ entry: Entry, now: Date) -> TodoGroup {
        if ["dropped", "paused"].contains(entry.taskStatus ?? "") { return .cancelled }
        switch entry.reminder?.status {
        case .completed: return .done
        case .proposed: return .proposed
        case .scheduled:
            guard let reminder = entry.reminder, let date = reminder.date else { return .undated }
            if date <= now { return .overdue }
            let calendar = TodoTime.calendar(reminder.timezone)
            if calendar.isDate(date, inSameDayAs: now) { return .today }
            if let next = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: next) { return .tomorrow }
            return .later
        default: return .undated
        }
    }
}

struct ListSection: Identifiable, Equatable {
    enum Style: Equatable {
        /// 「全部」顶部等用户处理的待办。
        case attention
        case todo(TodoGroup)
        case day
    }

    let id: String
    let title: String
    let style: Style
    var entries: [Entry]
    /// 分组里的总数；折叠或超出上限时比 `entries` 多。
    var total: Int

    static let attentionLimit = 3

    /// - Parameter entries: 当前页面的记录，最新收录在前。
    static func make(_ entries: [Entry], inbox: Bool, filter: Kind?, expanded: Set<TodoGroup>,
                     now: Date, calendar: Calendar = .current) -> [ListSection] {
        if inbox, filter == .task { return todoSections(entries, expanded: expanded, now: now) }
        guard inbox, filter == nil else { return daySections(entries, now: now, calendar: calendar) }
        let groups = entries.filter { $0.kind == .task }.map { ($0, TodoGroup.of($0, now: now)) }
        let waiting = byTime(groups.filter { $0.1 == .overdue }.map(\.0))
            + byTime(groups.filter { $0.1 == .proposed }.map(\.0))
        guard !waiting.isEmpty else { return daySections(entries, now: now, calendar: calendar) }
        let ids = Set(waiting.map(\.id))
        return [ListSection(id: "attention", title: "需要处理", style: .attention,
                            entries: Array(waiting.prefix(attentionLimit)), total: waiting.count)]
            + daySections(entries.filter { !ids.contains($0.id) }, now: now, calendar: calendar)
    }

    private static func byTime(_ entries: [Entry]) -> [Entry] {
        entries.sorted { ($0.reminder?.date ?? .distantFuture) < ($1.reminder?.date ?? .distantFuture) }
    }

    private static func todoSections(_ entries: [Entry], expanded: Set<TodoGroup>, now: Date) -> [ListSection] {
        let groups = Dictionary(grouping: entries.filter { $0.kind == .task }) { TodoGroup.of($0, now: now) }
        return TodoGroup.allCases.compactMap { group in
            guard let rows = groups[group] else { return nil }
            let timed = [.overdue, .proposed, .today, .tomorrow, .later].contains(group)
            let shown = group.collapsible && !expanded.contains(group) ? [] : timed ? byTime(rows) : rows
            return ListSection(id: "todo-" + group.rawValue, title: group.rawValue, style: .todo(group),
                               entries: shown, total: rows.count)
        }
    }

    private static func daySections(_ entries: [Entry], now: Date, calendar: Calendar) -> [ListSection] {
        var result: [ListSection] = []
        for entry in entries {
            let title = dayTitle(entry.createdAt, now: now, calendar: calendar)
            if result.last?.title == title {
                result[result.count - 1].entries.append(entry)
                result[result.count - 1].total += 1
            } else {
                result.append(ListSection(id: "day-" + title, title: title, style: .day, entries: [entry], total: 1))
            }
        }
        return result
    }

    /// 今天、昨天、12 月 19 日，跨年带年份。
    static func dayTitle(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "今天" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "昨天" }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return TodoTime.format(date, sameYear ? "M 月 d 日" : "yyyy 年 M 月 d 日", calendar)
    }
}

/// 列表从上到下的每一项。
enum ListRow: Identifiable, Equatable {
    case header(ListSection)
    case entry(Entry, showsTime: Bool)
    case more(Int)

    var id: String {
        switch self {
        case .header(let section): section.id
        case .entry(let entry, _): entry.id.uuidString
        case .more: "more"
        }
    }

    /// 待办分组里的行不显示收录钟点：它和提醒时间挨着容易看错。
    static func make(_ sections: [ListSection]) -> [ListRow] {
        sections.flatMap { section -> [ListRow] in
            var rows: [ListRow] = [.header(section)]
            rows += section.entries.map { .entry($0, showsTime: section.style == .day) }
            if section.style == .attention, section.total > section.entries.count {
                rows.append(.more(section.total - section.entries.count))
            }
            return rows
        }
    }
}

// MARK: - 行内文字

struct RowMeta: Equatable {
    enum Tone: Equatable { case muted, green, rust, orange }
    struct Part: Equatable {
        let text: String
        var tone: Tone = .muted
    }

    var parts: [Part]
    /// 失败时在文字前加警示图标。
    var failed = false

    static func make(_ entry: Entry, connected: Bool, syncFailed: Bool, now: Date) -> RowMeta {
        let status = entry.statusLabel(connected: connected)
        switch entry.kind {
        case .article:
            if let reading = entry.reading, !syncFailed {
                let category = reading.category?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return RowMeta(parts: [Part(text: category.isEmpty ? entry.source.label : category)]
                    + reading.highlights(2).map { Part(text: $0.levelLabel, tone: $0.tone < 0 ? .rust : .green) })
            }
            let failed = syncFailed || entry.processingError != nil
            return RowMeta(parts: [Part(text: entry.source.label),
                                   Part(text: syncFailed ? "同步失败" : status, tone: failed ? .rust : .muted)],
                           failed: failed)
        case .task:
            if syncFailed { return RowMeta(parts: [Part(text: "同步失败", tone: .rust)], failed: true) }
            return RowMeta(parts: [todo(entry, now: now)])
        case .idea, .note:
            var parts = [Part(text: entry.kind.label)]
            let rounds = entry.messages.count { $0.role == .user }
            if rounds > 0 { parts.append(Part(text: "聊过 \(rounds) 轮")) }
            if syncFailed { return RowMeta(parts: parts + [Part(text: "同步失败", tone: .rust)], failed: true) }
            if rounds == 0, entry.processingPending { parts.append(Part(text: status)) }
            return RowMeta(parts: parts)
        }
    }

    private static func todo(_ entry: Entry, now: Date) -> Part {
        let group = TodoGroup.of(entry, now: now)
        if group == .done || group == .cancelled { return Part(text: group.rawValue) }
        guard let reminder = entry.reminder, let date = reminder.date, group != .undated else { return Part(text: "无日期") }
        let calendar = TodoTime.calendar(reminder.timezone)
        let time = shortTime(date, now: now, calendar: calendar)
        switch group {
        case .overdue:
            // 昨天到期的固定写「已过 1 天」，即使还不满 24 小时
            let elapsed = isYesterday(date, now: now, calendar: calendar) ? "已过 1 天"
                : TodoTime.relative(date, now: now, calendar: calendar)
            return Part(text: "\(elapsed) · \(time)", tone: .orange)
        case .proposed: return Part(text: "按 \(time) 提醒？", tone: .orange)
        default: return Part(text: "\(time) 提醒")
        }
    }

    private static func isYesterday(_ date: Date, now: Date, calendar: Calendar) -> Bool {
        calendar.date(byAdding: .day, value: -1, to: now).map { calendar.isDate(date, inSameDayAs: $0) } ?? false
    }

    /// 今天 23:00、明天 09:00、昨天 15:00、25 日 09:00、1 月 3 日 09:00。
    static func shortTime(_ date: Date, now: Date, calendar: Calendar) -> String {
        let pattern: String
        if calendar.isDate(date, inSameDayAs: now) {
            pattern = "'今天' HH:mm"
        } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            pattern = "'明天' HH:mm"
        } else if isYesterday(date, now: now, calendar: calendar) {
            pattern = "'昨天' HH:mm"
        } else if calendar.component(.year, from: date) != calendar.component(.year, from: now) {
            pattern = "yyyy 年 M 月 d 日 HH:mm"
        } else if calendar.component(.month, from: date) != calendar.component(.month, from: now) {
            pattern = "M 月 d 日 HH:mm"
        } else {
            pattern = "d 日 HH:mm"
        }
        return TodoTime.format(date, pattern, calendar)
    }
}

extension Entry {
    /// 服务端给过 `read` 且为假，并且提炼结果确实能看，才算未读。
    var isUnread: Bool {
        kind == .article && read == false && reading != nil && !processingPending && processingError == nil && !archived
    }

    var canToggleRead: Bool { kind == .article && read != nil && reading != nil && !archived }
}
