import CoreGraphics
import Foundation

// MARK: - 海面写什么

/// 海面左侧的内容。优先级：到期和今天要提醒的第一条 → 刚做完最后一条 → 今天没事。
enum SeaHead: Equatable {
    case due(first: Entry, next: Entry?, more: Int)
    case done
    case quiet
}

enum SeaPlan {
    /// 已到期的和今天要提醒的，按时间排；过期的自然排在前面。同一分钟按收下先后。
    static func due(_ entries: [Entry], now: Date) -> [Entry] {
        entries.filter {
            guard $0.kind == .task, !$0.archived, !$0.deleted else { return false }
            let group = TodoGroup.of($0, now: now)
            return group == .overdue || group == .today
        }.sorted {
            let a = ($0.reminder?.date ?? .distantFuture, $0.createdAt, $0.id.uuidString)
            let b = ($1.reminder?.date ?? .distantFuture, $1.createdAt, $1.id.uuidString)
            return a < b
        }
    }

    /// - Parameter finished: 这次运行里最后一次做完「今天的提醒」的回执。
    static func head(_ entries: [Entry], finished: ReminderReceipt?, now: Date, calendar: Calendar = .current) -> SeaHead {
        let list = due(entries, now: now)
        if let first = list.first { return .due(first: first, next: list.dropFirst().first, more: list.count - 1) }
        guard let finished, calendar.isDate(finished.day, inSameDayAs: now),
              entries.contains(where: { $0.id == finished.entryId && !$0.deleted && $0.reminder?.status == .completed })
        else { return .quiet }
        return .done
    }

    static func height(_ head: SeaHead, window: CGFloat) -> CGFloat {
        if head == .quiet { return 164 }
        return window < 680 ? 200 : 272
    }

    static func scale(height: CGFloat) -> CGFloat {
        // 164 用 .6，200 以上用 .854，中间只在过渡时出现
        0.6 + (0.854 - 0.6) * min(max((height - 164) / 36, 0), 1)
    }

    static func buoy(height: CGFloat, anchor: CGFloat) -> SeaBuoy {
        if height < 200 { return .quiet(anchor: anchor) }
        if height < 272 { return SeaBuoy(x: 234 * anchor / 352, height: 46, up: 14) }
        return .tall(anchor: anchor)
    }

    /// 到期的那一行标题。
    static func dueLabel(_ date: Date, now: Date, calendar: Calendar = .current) -> (text: String, overdue: Bool) {
        guard date <= now else { return ("今天的提醒", false) }
        if calendar.isDate(date, inSameDayAs: now) { return ("已到期", true) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return ("昨天到期", true)
        }
        return (TodoTime.format(date, "M 月 d 日到期", calendar), true)
    }
}

// MARK: - 快捷时间

struct QuickTime: Equatable, Identifiable {
    enum Kind: CaseIterable { case hour, tonight, morning }
    let kind: Kind
    let date: Date
    let title: String
    let detail: String
    var id: Kind { kind }

    /// 全部从现在算起，过去的不列。和安卓 `RescheduleSheet` 一致。
    static func options(now: Date, calendar: Calendar = .current) -> [QuickTime] {
        let today = calendar.startOfDay(for: now)
        func at(_ days: Int, _ hour: Int) -> Date {
            let day = calendar.date(byAdding: .day, value: days, to: today) ?? today
            return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
        }
        func clock(_ date: Date) -> String { TodoTime.format(date, "HH:mm", calendar) }
        let later = ReminderPick.minute(now.addingTimeInterval(3600), roundingUp: true)
        return [
            QuickTime(kind: .hour, date: later, title: "一小时后",
                      detail: calendar.isDate(later, inSameDayAs: now) ? clock(later) : "明天 " + clock(later)),
            QuickTime(kind: .tonight, date: at(0, 20), title: "今晚", detail: clock(at(0, 20))),
            QuickTime(kind: .morning, date: at(1, 9), title: "明早", detail: clock(at(1, 9))),
        ].filter { $0.date > now }
    }

    /// 回执里的说法：今晚 20:00、明天 09:00、12 月 28 日 14:30。
    static func phrase(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let clock = TodoTime.format(date, "HH:mm", calendar)
        if calendar.isDate(date, inSameDayAs: now) {
            return (calendar.component(.hour, from: date) >= 18 ? "今晚 " : "今天 ") + clock
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "明天 " + clock
        }
        return TodoTime.format(date, "M 月 d 日 HH:mm", calendar)
    }
}

// MARK: - 图标底板点一下做什么

@MainActor
enum TileAction: Equatable {
    case complete, reopen, open

    static func of(_ entry: Entry) -> TileAction {
        guard entry.kind == .task else { return .open }
        return Store.isClosed(entry) ? .reopen : .complete
    }
}

// MARK: - 同步按钮

/// 海面上同步按钮要说什么，全部来自真实状态。
enum SyncBadge: Equatable {
    case synced, syncing, waiting(Int), attention(Int), localOnly

    /// - Parameters:
    ///   - failed: 被服务器拒绝、要用户处理的条数。
    ///   - waiting: 还没传到服务器的记录条数。
    static func make(_ state: SyncState, failed: Int, waiting: Int) -> SyncBadge {
        switch state {
        case .synced: return .synced
        case .syncing: return .syncing
        case .pending: return .waiting(waiting)
        case .localOnly: return .localOnly
        // 只是连不上、没有被拒绝的内容时，说「等着同步」而不是「要处理」
        case .attention(let count): return failed == 0 && waiting > 0 ? .waiting(waiting) : .attention(count)
        }
    }

    func label(compact: Bool) -> String? {
        switch self {
        case .synced: nil
        case .syncing: compact ? nil : "正在同步"
        case .waiting(let n): compact ? "\(n)" : "\(n) 条待同步"
        case .attention(let n): compact ? "\(n)" : "\(n) 条要处理"
        case .localOnly: compact ? nil : "只在本机"
        }
    }

    var icon: Icon {
        switch self {
        case .synced: .sync
        case .syncing: .wave
        case .waiting: .clock
        case .attention: .warn
        case .localOnly: .mac
        }
    }

    var help: String {
        switch self {
        case .synced: "已同步"
        case .syncing: "正在同步"
        case .waiting(let n): "\(n) 条等着同步"
        case .attention(let n): "\(n) 条要处理"
        case .localOnly: "内容只在这台 Mac"
        }
    }
}
