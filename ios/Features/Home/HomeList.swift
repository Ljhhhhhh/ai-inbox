import Foundation

/// 首页五类标签。
enum HomeTab: Int, CaseIterable, Sendable {
    case all, article, idea, task, note

    var title: String {
        switch self {
        case .all: "最近收下"
        case .article: "阅读"
        case .idea: "想法"
        case .task: "待办"
        case .note: "笔记"
        }
    }

    /// 海面那条只在这两页落进列表第一行。
    var carriesSeaRow: Bool { self == .all || self == .task }

    var kind: InboxKind? {
        switch self {
        case .all: nil
        case .article: .article
        case .idea: .idea
        case .task: .task
        case .note: .note
        }
    }
}

extension InboxKind {
    var label: String {
        switch self {
        case .article: "阅读"
        case .idea: "想法"
        case .task: "待办"
        case .note: "笔记"
        }
    }

    /// 写字面板里胶囊的顺序。
    static let composerOrder: [InboxKind] = [.idea, .article, .task, .note]
}

extension InboxItem {
    /// 待办，或者任何定了提醒的记录。
    var isTodo: Bool { kind == .task || reminderAt != nil }
    var isOpenTodo: Bool { isTodo && completedAt == nil }
}

/// 列表行要画的东西。
struct HomeRow: Hashable, Sendable, Identifiable {
    let id: UUID
    let kind: InboxKind
    let title: String
    var excerpt: String
    let time: String
    let done: Bool
    let due: Bool
    let isTodo: Bool
    /// 第三行：只在提醒状态需要说明时出现。
    let note: String
    /// 有录音的行，底板是播放键。
    var audio: UUID?
    var activity: InboxActivity?
}

enum HomeEntry: Hashable, Sendable {
    case header(String, collapsed: Bool?)
    case row(HomeRow)
}

struct HomeListing: Equatable, Sendable {
    /// 海面那条落进列表时的行，单独摆在第一行。
    var sea: HomeRow?
    var entries: [HomeEntry] = []

    var isEmpty: Bool { sea == nil && entries.isEmpty }
}

struct HomeHeadline: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case today, overdue, justDone, quiet }

    var kind: Kind
    var label: String
    var time = ""
    var title: String
    var more = 0
    var itemID: UUID?
    /// 已过点。
    var due = false

    /// 这条能落进列表。
    var carriesRecord: Bool { kind == .today || kind == .overdue }
}

struct JustDone: Equatable, Sendable {
    let id: UUID
    let title: String
}

/// 没设提醒的记录，行里的字只跟记录本身和今天是哪天有关：记下来，刷新时只重算变了的那几条。
/// 设了提醒的每次重算（到没到点、过了几分钟都跟此刻有关）。换了日期或时区整份作废。
final class HomeRowCache {
    private var day: Date?
    private var calendar: Calendar?
    private var kept: [UUID: (item: InboxItem, row: HomeRow, day: String?)] = [:]

    private var last: (items: [InboxItem], now: Date, calendar: Calendar, seaID: UUID?, doneCollapsed: Bool,
                       listings: [HomeListing])?

    /// 五个标签页的列表。输入一样就用上一次的：收下开始、弹回执这类重画不用把一万条再分一遍组。
    /// 记录没换时数组比较只看是不是同一份存储，不逐条比。
    func listings(_ items: [InboxItem], dates: HomeDates, seaID: UUID?, doneCollapsed: Bool) -> [HomeListing] {
        if let last, last.now == dates.now, last.calendar == dates.calendar, last.seaID == seaID,
           last.doneCollapsed == doneCollapsed, last.items == items { return last.listings }
        if let last, last.items != items {
            let visible = Set(items.map(\.id))
            kept = kept.filter { visible.contains($0.key) }
        }
        let listings = HomeTab.allCases.map {
            HomeList.listing(items, tab: $0, dates: dates, seaID: seaID, doneCollapsed: doneCollapsed, cache: self)
        }
        last = (items, dates.now, dates.calendar, seaID, doneCollapsed, listings)
        return listings
    }

    func use(_ dates: HomeDates) {
        let today = dates.calendar.startOfDay(for: dates.now)
        guard today != day || dates.calendar != calendar else { return }
        (day, calendar) = (today, dates.calendar)
        kept = [:]
    }

    func row(_ item: InboxItem, dates: HomeDates) -> HomeRow {
        guard item.reminderAt == nil else {
            kept[item.id] = nil
            return HomeList.row(item, dates: dates)
        }
        if let known = kept[item.id], known.item == item { return known.row }
        let row = HomeList.row(item, dates: dates)
        kept[item.id] = (item, row, nil)
        return row
    }

    /// 分组小标题。收下时刻不会变，同一天里说法也不变。
    func spokenDay(_ item: InboxItem, dates: HomeDates) -> String {
        if let known = kept[item.id]?.day, kept[item.id]?.item.createdAt == item.createdAt { return known }
        let spoken = dates.spokenDay(item.createdAt)
        kept[item.id]?.day = spoken
        return spoken
    }
}

enum HomeList {
    // MARK: 文字

    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// 所有列出记录的地方都用它：有服务器或分享带来的标题就用标题，没有才从正文和附件里取。
    static func title(of item: InboxItem) -> String {
        if let title = givenTitle(item) { return title }
        var text = item.text
        if item.kind == .article, let link = HomeText.link(in: text) {
            let rest = lines(text.replacingOccurrences(of: link, with: " "))
            return rest.first ?? (HomeText.host(of: link).isEmpty ? "分享的链接" : HomeText.host(of: link))
        }
        if item.kind == .task, let range = text.range(of: "提醒我") {
            let after = String(text[range.upperBound...])
            if !lines(after).isEmpty { text = after }
        }
        return lines(text).first ?? attachmentTitle(item.attachments) ?? "没有标题的一页"
    }

    /// 正文以外带来的标题。没转写的语音，服务器给的占位标题「语音记录」当作没有。
    static func givenTitle(_ item: InboxItem) -> String? {
        guard let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        if title == "语音记录" && (item.transcript?.text ?? "").isEmpty
            && item.attachments.contains(where: { $0.kind == .audio }) { return nil }
        return title
    }

    /// 标题只是这段话的开头（或反过来）时，不必写两遍。
    private static func repeats(_ title: String, _ body: String) -> Bool {
        func plain(_ value: String) -> String {
            value.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "….。！!？?")))
        }
        let head = plain(title), text = plain(body)
        return !head.isEmpty && !text.isEmpty && (text.hasPrefix(head) || head.hasPrefix(text))
    }

    /// 录音写时长，其他写文件名。
    static func attachmentName(_ attachment: InboxAttachment) -> String {
        guard attachment.kind == .audio else { return attachment.filename }
        return attachment.durationMilliseconds.map { "录音 " + duration(TimeInterval($0) / 1000) } ?? "录音"
    }

    /// 用首个附件做标题，多件时注明件数。
    static func attachmentTitle(_ attachments: [InboxAttachment]) -> String? {
        guard let first = attachments.first else { return nil }
        let name = attachmentName(first)
        return attachments.count == 1 ? name : "\(name) 等 \(attachments.count) 件"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds).rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private static func excerpt(of item: InboxItem) -> String {
        if let link = HomeText.link(in: item.text), item.kind == .article {
            let host = HomeText.host(of: link)
            let source = HomeText.sourceName(of: link)
            let origin = source == "网页" && !host.isEmpty ? host : source
            // 没有标题时大字已经是域名，不写两遍。
            return origin == title(of: item) ? "" : origin
        }
        let title = givenTitle(item)
        var body = lines(item.text)
        // 有标题时正文第一行未必是它，只有写着同一句才跳过。
        if title == nil || body.first == title { body = Array(body.dropFirst()) }
        let rest = body.joined(separator: " ")
        if !rest.isEmpty && !(title.map { repeats($0, rest) } ?? false) { return rest }
        if let transcript = item.transcript {
            if transcript.state == .succeeded, let text = transcript.text, !text.isEmpty {
                return title.map { repeats($0, text) } == true ? "" : text
            }
            if transcript.state == .pending { return item.activity == nil ? "还没转写" : "" }
        }
        // 大字已经是附件名时不再重复。
        return lines(item.text).isEmpty && title == nil ? "" : attachmentTitle(item.attachments) ?? ""
    }

    /// 过点多久，照安卓的说法。
    static func elapsed(since at: Date, dates: HomeDates) -> String {
        let minutes = Int(dates.now.timeIntervalSince(at) / 60)
        let days = dates.daysAgo(at)
        if days == 1 { return "已过 1 天" }
        if minutes < 1 { return "刚刚到期" }
        if minutes < 60 { return "已过 \(minutes) 分钟" }
        if minutes < 24 * 60 { return "已过 \(minutes / 60) 小时" }
        return "已过 \(max(days, 1)) 天"
    }

    /// 列表里的提醒状态，只说有证据的话。过了点的不再登记，这里也就不说。
    static func reminderNote(_ item: InboxItem, now: Date) -> String {
        let waiting = item.proposals.filter { !$0.pending }.count
        if waiting > 0 { return waiting == 1 ? "有一处改动等你确认" : "有 \(waiting) 处改动等你确认" }
        guard item.completedAt == nil, let at = item.reminderAt, at > now else { return "" }
        return switch item.reminderState {
        case .registered: ""
        case .pending, .none: "本机提醒待登记"
        case .denied: "通知没开，到点不会响"
        case .failed: "本机提醒没登记上"
        }
    }

    /// 详情里的那句。过了点没有送达证据可查，只说还会不会响。
    static func reminderDetail(_ item: InboxItem, now: Date, notificationsOff: Bool) -> String {
        let note = reminderNote(item, now: now)
        guard note.isEmpty, item.completedAt == nil, !item.setAside,
              let at = item.reminderAt, at <= now else { return note }
        return notificationsOff ? "时间已过，通知没开，不会响" : "时间已过，不会再响，可完成或换个时间"
    }

    static func row(_ item: InboxItem, dates: HomeDates, sea: Bool = false) -> HomeRow {
        let done = item.completedAt != nil
        let due = !done && item.reminderAt.map { $0 <= dates.now } == true
        var excerpt = item.isTodo && done ? "" : excerpt(of: item)
        if item.isTodo {
            let status: String
            let held = VoiceTodoText.status(item.taskStatus)
            if done { status = "做完了" }
            else if let held { status = held }
            else if let at = item.reminderAt {
                status = due ? "\(dates.headline(at))，\(elapsed(since: at, dates: dates))" : "\(dates.headline(at)) 提醒"
            }
            else { status = "没定时间" }
            if excerpt.isEmpty || due || (held != nil && !done) { excerpt = status }
        }
        let time: String
        if sea, let at = item.reminderAt { time = dates.clock(at) }
        else { time = dates.short(item.createdAt) }
        return HomeRow(id: item.id, kind: item.kind, title: title(of: item), excerpt: excerpt, time: time,
                       done: done, due: due, isTodo: item.isTodo, note: reminderNote(item, now: dates.now),
                       audio: item.attachments.first { $0.kind == .audio }?.id, activity: item.activity)
    }

    // MARK: 海面写哪一件事

    /// 今天到点或将到点最早的一条 → 前几天过期最近的一条 → 本次刚做完 → 今天没有要提醒的事。
    static func headline(_ items: [InboxItem], dates: HomeDates, justDone: JustDone? = nil) -> HomeHeadline {
        let open = items.filter { $0.completedAt == nil && $0.reminderAt != nil }
        func order(_ a: InboxItem, _ b: InboxItem) -> Bool {
            a.reminderAt != b.reminderAt ? a.reminderAt! < b.reminderAt! : a.id.uuidString < b.id.uuidString
        }
        let today = open.filter { dates.daysAgo($0.reminderAt!) == 0 }.sorted(by: order)
        let earlier = open.filter { dates.daysAgo($0.reminderAt!) > 0 }.sorted(by: order)
        let total = today.count + earlier.count

        func make(_ item: InboxItem, kind: HomeHeadline.Kind, label: String, due: Bool) -> HomeHeadline {
            HomeHeadline(kind: kind, label: label, time: dates.clock(item.reminderAt!), title: title(of: item),
                         more: max(total - 1, 0), itemID: item.id, due: due)
        }

        if let first = today.first {
            let due = first.reminderAt! <= dates.now
            return make(first, kind: .today, label: due ? "已到期" : "今天的提醒", due: due)
        }
        if let latest = earlier.last {
            let at = latest.reminderAt!
            let label = dates.daysAgo(at) == 1 ? "昨天到期" : "\(dates.monthDay(at))到期"
            return make(latest, kind: .overdue, label: label, due: true)
        }
        if let justDone {
            return HomeHeadline(kind: .justDone, label: justDone.title, title: "今天的提醒\n都完成了", itemID: justDone.id)
        }
        return HomeHeadline(kind: .quiet, label: dates.seaDate(), title: "今天没有\n要提醒的事")
    }

    // MARK: 分组

    static func isTodayTodo(_ item: InboxItem, dates: HomeDates) -> Bool {
        guard item.isOpenTodo, let at = item.reminderAt else { return false }
        return at <= dates.now || dates.isToday(at)
    }

    private static func newestFirst(_ a: InboxItem, _ b: InboxItem) -> Bool {
        a.createdAt != b.createdAt ? a.createdAt > b.createdAt : a.id.uuidString < b.id.uuidString
    }

    private static func scheduleOrder(_ a: InboxItem, _ b: InboxItem) -> Bool {
        let x = a.reminderAt ?? .distantFuture, y = b.reminderAt ?? .distantFuture
        return x != y ? x < y : a.id.uuidString < b.id.uuidString
    }

    /// `seaID` 是海面上那条：在「最近收下」和「待办」里单独排第一，不在分组里重复。
    static func listing(_ items: [InboxItem], tab: HomeTab, dates: HomeDates, seaID: UUID?, doneCollapsed: Bool,
                        cache: HomeRowCache? = nil) -> HomeListing {
        cache?.use(dates)
        func made(_ item: InboxItem) -> HomeRow { cache?.row(item, dates: dates) ?? row(item, dates: dates) }
        let seaItem = tab.carriesSeaRow ? items.first { $0.id == seaID } : nil
        let rest = items.filter { $0.id != seaItem?.id }
        var listing = HomeListing(sea: seaItem.map { row($0, dates: dates, sea: true) })

        func add(_ title: String, _ group: [InboxItem]) {
            guard !group.isEmpty else { return }
            listing.entries.append(.header(title, collapsed: nil))
            listing.entries += group.map { .row(made($0)) }
        }

        func byDay(_ source: [InboxItem], todayLabel: String = "今天") {
            var last = ""
            for item in source.sorted(by: newestFirst) {
                let entry = made(item)
                let day = cache?.spokenDay(item, dates: dates) ?? dates.spokenDay(item.createdAt)
                if day != last {
                    listing.entries.append(.header(day == "今天" ? todayLabel : day, collapsed: nil))
                    last = day
                }
                listing.entries.append(.row(entry))
            }
        }

        switch tab {
        case .all:
            let today = rest.filter { isTodayTodo($0, dates: dates) }.sorted(by: scheduleOrder)
            let ids = Set(today.map(\.id))
            add("今天要做", today)
            byDay(rest.filter { !ids.contains($0.id) }, todayLabel: today.isEmpty ? "今天" : "今天收的")
        case .task:
            let todos = rest.filter(\.isTodo)
            let open = todos.filter { $0.completedAt == nil }
            let today = open.filter { isTodayTodo($0, dates: dates) }.sorted(by: scheduleOrder)
            add("今天要做", today)
            add("以后", open.filter { $0.reminderAt != nil && !isTodayTodo($0, dates: dates) }.sorted(by: scheduleOrder))
            add("没定时间", open.filter { $0.reminderAt == nil }.sorted(by: newestFirst))
            let done = todos.filter { $0.completedAt != nil }.sorted { $0.completedAt! > $1.completedAt! }
            if !done.isEmpty {
                listing.entries.append(.header("做完的 \(done.count)", collapsed: doneCollapsed))
                if !doneCollapsed { listing.entries += done.map { .row(made($0)) } }
            }
        case .article, .idea, .note:
            byDay(rest.filter { $0.kind == tab.kind })
        }
        return listing
    }

    // MARK: 本地查找

    /// 每个词都要出现；做完的也能找回。
    static func search(_ items: [InboxItem], query: String, dates: HomeDates) -> [HomeRow] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return [] }
        return items.filter { item in
            let words = [item.title, item.text, item.shareNote, item.transcript?.text].compactMap { $0 } + item.attachments.map(\.filename)
            return terms.allSatisfy { term in words.contains { $0.localizedStandardContains(term) } }
        }
            .sorted(by: newestFirst)
            .map { item in
                var found = row(item, dates: dates)
                if item.archived { found.excerpt = found.excerpt.isEmpty ? "已归档" : "已归档 · " + found.excerpt }
                return found
            }
    }
}
