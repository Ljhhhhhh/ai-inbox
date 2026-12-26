import SwiftUI

// MARK: - 时间文字

/// 待办时间的展示文字。全部是纯函数，时区按提醒自身的时区计算。
enum TodoTime {
    static func calendar(_ timezone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "zh_Hans")
        calendar.timeZone = TimeZone(identifier: timezone) ?? .current
        calendar.firstWeekday = 2
        return calendar
    }

    static func format(_ date: Date, _ pattern: String, _ calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    private static func dayDistance(_ date: Date, from now: Date, _ calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
    }

    /// 大号时间：今天 20:50、明天 15:00、12 月 28 日 14:30。
    static func headline(_ date: Date, now: Date, calendar: Calendar) -> String {
        let day: String
        switch dayDistance(date, from: now, calendar) {
        case 0: day = "今天"
        case 1: day = "明天"
        case -1: day = "昨天"
        default:
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            day = format(date, sameYear ? "M 月 d 日" : "yyyy 年 M 月 d 日", calendar)
        }
        return day + " " + format(date, "HH:mm", calendar)
    }

    static func zoneName(_ zone: TimeZone) -> String {
        let name = zone.localizedName(for: .generic, locale: Locale(identifier: "zh_Hans")) ?? zone.identifier
        return name.replacingOccurrences(of: "标准时间", with: "时间")
    }

    static func dateLine(_ date: Date, calendar: Calendar) -> String {
        format(date, "M 月 d 日 EEEE", calendar) + " · " + zoneName(calendar.timeZone)
    }

    /// 相对时间：6 小时 37 分后、已过 25 分钟。
    static func relative(_ date: Date, now: Date, calendar: Calendar) -> String {
        let seconds = date.timeIntervalSince(now)
        if seconds > 0 {
            let minutes = Int((seconds / 60).rounded(.up))
            if minutes < 60 { return "\(minutes) 分钟后" }
            if minutes < 24 * 60 {
                return minutes % 60 == 0 ? "\(minutes / 60) 小时后" : "\(minutes / 60) 小时 \(minutes % 60) 分后"
            }
            return "\(max(1, dayDistance(date, from: now, calendar))) 天后"
        }
        let minutes = Int(-seconds / 60)
        if minutes < 1 { return "刚刚到期" }
        if minutes < 60 { return "已过 \(minutes) 分钟" }
        if minutes < 24 * 60 { return "已过 \(minutes / 60) 小时" }
        return "已过 \(max(1, -dayDistance(date, from: now, calendar))) 天"
    }
}

// MARK: - 提醒卡片的状态

struct ReminderPresentation: Equatable {
    enum Tone: Equatable { case green, orange, rust, muted }
    enum Action: Equatable { case confirm, change, dismiss, complete, snooze, pick, cancel, add }

    var status: String
    var tone: Tone
    var relative: String?
    var headline: String?
    var dateLine: String?
    var note: String?
    var warm = false
    var done = false
    /// 第一个是主按钮。
    var actions: [Action] = []

    /// - Parameters:
    ///   - pendingSync: 已配对且本机的提醒修改还没同步。
    ///   - setupState: 提醒设备的登记结果。
    static func make(reminder: Reminder?, fallbackTimezone: String, paired: Bool, pendingSync: Bool,
                     setupState: String?, now: Date) -> ReminderPresentation {
        let status = reminder?.status ?? .undated
        let zone = reminder?.timezone ?? fallbackTimezone
        let calendar = TodoTime.calendar(zone)
        var card = ReminderPresentation(status: "无日期", tone: .muted)
        if let date = reminder?.date, status != .undated {
            card.headline = TodoTime.headline(date, now: now, calendar: calendar)
            card.dateLine = TodoTime.dateLine(date, calendar: calendar)
        }
        switch status {
        case .undated:
            if let times = reminder?.ambiguousTimes, !times.isEmpty {
                card.status = "待确认时段"
                card.tone = .orange
                let src = reminder?.ambiguousSource ?? "时间"
                card.note = "原话「\(src)」可能是 \(times.joined(separator: " 或 "))，请点选。"
            } else if let deadline = reminder?.deadlineNote, !deadline.isEmpty {
                card.note = "「\(deadline)」是交付要求，保留在原话里。"
            }
            card.actions = [.add, .complete]
        case .proposed:
            let expired = (reminder?.date ?? .distantFuture) <= now
            card.status = expired ? "这个时间已过，换个时间" : "待确认"
            card.tone = .orange
            card.relative = expired ? "不会补弹" : "尚未安排"
            if let deadline = reminder?.deadlineNote, !deadline.isEmpty {
                card.note = "「\(deadline)」是交付要求，保留在原话里。"
            } else {
                card.note = expired ? "这个时间已过，请换个时间。" : "确认后才会安排提醒。"
            }
            card.actions = [.confirm, .change, .dismiss, .complete]
        case .completed:
            card.status = "已完成"
            card.tone = .green
            card.done = true
            card.relative = "后续提醒已停止"
        case .scheduled:
            card.actions = [.complete, .snooze, .pick, .cancel]
            card.status = "已设提醒"
            card.tone = .green
            let due = (reminder?.date ?? .distantFuture) <= now
            card.relative = reminder?.date.map { TodoTime.relative($0, now: now, calendar: calendar) }
            if pendingSync {
                card.status = "等待同步"
                card.tone = .muted
                card.note = "时间已存本机，跨端安排等待同步。旧提醒仍可能响起。"
            } else {
                switch setupState {
                case "registered": break
                case "delivered":
                    card.status = "已送达"
                    card.note = "设备已报告送达。"
                case "permission_denied":
                    card.status = "通知未授权"
                    card.tone = .rust
                    card.note = "提醒设备未获通知权限，站内提醒可用。"
                case "failed":
                    card.status = "登记失败"
                    card.tone = .rust
                    card.note = "设备登记失败，站内提醒可用。"
                case "missed":
                    card.note = "设备未报告送达，原计划已到期。"
                default:
                    card.status = paired ? "等待登记" : "已确认时间"
                    if paired { card.note = "站内时间已确认，等待提醒设备登记。" }
                }
            }
            if due {
                card.status = "已到期"
                card.tone = .rust
                card.warm = true
            }
        }
        return card
    }

    static func title(_ action: Action) -> String {
        switch action {
        case .confirm: "确认提醒"
        case .change: "换个时间"
        case .dismiss: "不提醒了"
        case .complete: "标为完成"
        case .snooze: "一小时后再提醒"
        case .pick: "指定时间"
        case .cancel: "取消提醒"
        case .add: "补时间"
        }
    }
}

// MARK: - 时间选择的数据

enum ReminderPick {
    /// 时间按分钟记，不带秒。
    static func minute(_ date: Date, roundingUp: Bool = false) -> Date {
        let value = date.timeIntervalSinceReferenceDate / 60
        return Date(timeIntervalSinceReferenceDate: (roundingUp ? value.rounded(.up) : value.rounded(.down)) * 60)
    }

    static func initial(existing: Date?, now: Date) -> Date {
        if let existing, existing > now { return minute(existing) }
        return minute(now.addingTimeInterval(3600), roundingUp: true)
    }

    static func date(day: Date, hour: Int, minute: Int, calendar: Calendar) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }

    /// 已经过去的时间挪到下一个合理的钟点：9、14、18、20 点，再晚取下一个整点。
    static func bump(_ date: Date, now: Date, calendar: Calendar) -> Date {
        if date > now { return date }
        let today = calendar.startOfDay(for: now)
        for hour in [9, 14, 18, 20] + Array(21...23) {
            let candidate = self.date(day: today, hour: hour, minute: 0, calendar: calendar)
            if candidate > now { return candidate }
        }
        return minute(now.addingTimeInterval(600), roundingUp: true)
    }

    /// 换日期时沿用钟点；还没定过时间就从上午九点起。
    static func on(day: Date, keeping value: Date?, now: Date, calendar: Calendar) -> Date {
        let hour = value.map { calendar.component(.hour, from: $0) } ?? 9
        let min = value.map { calendar.component(.minute, from: $0) } ?? 0
        return bump(date(day: day, hour: hour, minute: min, calendar: calendar), now: now, calendar: calendar)
    }

    /// 按五分钟对齐前后挪动，不早于现在。
    static func nudge(_ value: Date, by direction: Int, now: Date) -> Date {
        let slot = value.timeIntervalSinceReferenceDate / 300
        let next = direction > 0 ? slot.rounded(.down) + 1 : slot.rounded(.up) - 1
        return max(Date(timeIntervalSinceReferenceDate: next * 300), soonest(now))
    }

    private static func soonest(_ now: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: ((now.timeIntervalSinceReferenceDate / 300).rounded(.down) + 1) * 300)
    }

    /// 时刻尺覆盖 06:00 到 24:00，按一刻钟对齐。
    static func ruler(_ fraction: Double, day: Date, now: Date, calendar: Calendar) -> Date {
        let minutes = min(1425, max(360, 360 + Int((fraction * 1080 / 15).rounded()) * 15))
        return max(date(day: day, hour: minutes / 60, minute: minutes % 60, calendar: calendar), soonest(now))
    }

    static func fraction(_ date: Date, calendar: Calendar) -> Double {
        let minutes = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        return min(1, max(0, Double(minutes - 360) / 1080))
    }

    static func monthStart(_ date: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    /// 周一开头、整周补齐的月历。
    static func weeks(month: Date, calendar: Calendar) -> [[Date]] {
        let first = monthStart(month, calendar: calendar)
        let lead = (calendar.component(.weekday, from: first) + 5) % 7
        let count = calendar.range(of: .day, in: .month, for: first)?.count ?? 30
        let total = (lead + count + 6) / 7 * 7
        let days = (0..<total).compactMap { calendar.date(byAdding: .day, value: $0 - lead, to: first) }
        return stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<min($0 + 7, days.count)]) }
    }
}

// MARK: - 提醒卡片

struct ReminderCard: View {
    let card: ReminderPresentation
    let confirmEnabled: Bool
    let perform: (ReminderPresentation.Action) -> Void

    private var tone: Color {
        switch card.tone {
        case .green: Palette.green
        case .orange: Palette.orange
        case .rust: Palette.rust
        case .muted: Palette.muted
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 7) {
                if card.tone == .rust && !card.warm {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11.5)).foregroundStyle(tone)
                } else if card.done {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(tone)
                } else {
                    Circle().fill(tone).frame(width: 7, height: 7)
                }
                Text(card.status).font(Palette.sans(13).weight(.semibold)).foregroundStyle(card.tone == .orange ? Palette.badgeOrange : tone)
                Spacer(minLength: 8)
                if let relative = card.relative {
                    Text(relative).font(Palette.sans(12.5).weight(.medium))
                        .foregroundStyle(card.tone == .rust ? Palette.rust : Palette.muted)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                if let headline = card.headline {
                    Text(headline).font(Palette.title(34).weight(.bold))
                        .foregroundStyle(card.done ? Palette.muted : card.warm ? Palette.rust : Palette.green)
                    if let line = card.dateLine {
                        Text(line).font(Palette.sans(12.5)).foregroundStyle(Palette.muted)
                    }
                } else if !card.done {
                    Text("还没有提醒时间").font(Palette.title(20).weight(.bold)).foregroundStyle(Palette.ink)
                    Text("补一个时间，到点时提醒你。").font(Palette.sans(12.5)).foregroundStyle(Palette.muted)
                }
            }
            if let note = card.note {
                Text(note).font(Palette.sans(12.5))
                    .foregroundStyle(card.tone == .rust ? Palette.rust : Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !card.actions.isEmpty {
                HStack(spacing: 8) {
                    ForEach(Array(card.actions.enumerated()), id: \.offset) { index, action in
                        ActionButton(title: ReminderPresentation.title(action), face: face(action, index: index)) {
                            perform(action)
                        }
                        .disabled(action == .confirm && !confirmEnabled)
                        .fixedSize()
                    }
                }
            }
        }
        .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                card.warm ? Palette.warm : Palette.card
                if !card.warm { DistantHills(size: CGSize(width: 196, height: 52), sunOffset: CGSize(width: 52, height: 62), sunSize: 11) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(card.warm ? Palette.warmBorder : Palette.line, lineWidth: 1)
        }
    }

    private func face(_ action: ReminderPresentation.Action, index: Int) -> ControlFace {
        if index == 0 { return .solid }
        switch action {
        case .snooze, .change: return .soft
        case .cancel, .dismiss: return .quiet
        default: return .line
        }
    }
}

struct ReminderHistory: View {
    /// 按时间先后存放，展示时最新一条在最上。
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("提醒记录").font(Palette.sans(12.5).weight(.semibold)).foregroundStyle(Palette.muted)
            ForEach(Array(lines.reversed().enumerated()), id: \.offset) { index, line in
                HStack(spacing: 10) {
                    Circle().fill(index == 0 ? Palette.green : Palette.line).frame(width: 6, height: 6)
                    Text(line).font(Palette.sans(12.5)).foregroundStyle(index == 0 ? Palette.ink : Palette.muted)
                }
            }
        }
        .padding(.horizontal, 22)
    }
}

// MARK: - 改提醒时间

struct ReminderPickerSheet: View {
    let title: String
    let existing: Date?
    let confirm: (Date) -> Void
    var remove: (() -> Void)?
    private let calendar: Calendar
    @State private var value: Date

    init(title: String, existing: Date?, confirm: @escaping (Date) -> Void, remove: (() -> Void)? = nil) {
        self.title = title
        self.existing = existing
        self.confirm = confirm
        self.remove = remove
        calendar = TodoTime.calendar(TimeZone.current.identifier)
        _value = State(initialValue: ReminderPick.initial(existing: existing, now: Date()))
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            let now = context.date
            let past = value <= now
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(existing == nil ? "定个时间" : "调整提醒时间")
                        .font(Palette.title(18).weight(.bold)).foregroundStyle(Palette.green)
                    Text(title).font(Palette.sans(12)).foregroundStyle(Palette.muted).lineLimit(1)
                }
                ReminderDial(value: value, now: now, calendar: calendar, set: { value = $0 },
                             clearTitle: "取消提醒", clear: remove)
                HStack(spacing: 8) {
                    Spacer()
                    if let existing, existing > now, ReminderPick.minute(existing) != value {
                        ActionButton(title: "恢复原时间", face: .quiet) { value = ReminderPick.minute(existing) }
                    }
                    ActionButton(title: "定在 " + TodoTime.headline(value, now: now, calendar: calendar), face: .solid) {
                        confirm(value)
                    }
                    .disabled(past)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("reminder-confirm")
                }
            }
        }
        .padding(20)
        .frame(width: 340)
        .background(Palette.paper)
        .foregroundStyle(Palette.ink)
    }
}
