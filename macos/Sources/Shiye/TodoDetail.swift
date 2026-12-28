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

    /// 待办头写的说法：还有 2 小时 14 分、过了 20 分钟。
    static func remaining(_ date: Date, now: Date, calendar: Calendar) -> String {
        let text = relative(date, now: now, calendar: calendar)
        if text.hasSuffix("后") { return "还有 " + text.dropLast().trimmingCharacters(in: .whitespaces) }
        return text.replacingOccurrences(of: "已过", with: "过了")
    }

    static func zoneName(_ zone: TimeZone) -> String {
        let name = zone.localizedName(for: .generic, locale: Locale(identifier: "zh_Hans")) ?? zone.identifier
        return name.replacingOccurrences(of: "标准时间", with: "时间")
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

// MARK: - 待办头的状态

/// 一条待办现在是什么情况：海面上写状态和时间，纸面顶上放按钮和说明。
struct ReminderPresentation: Equatable {
    enum Tone: Equatable { case green, orange, rust, muted }
    enum Action: Equatable {
        case confirm, change, dismiss, complete, snooze, cancel, add, restore, openSettings, retry
        /// 原话只说了时段：点一个时刻，再到选时间里核对日期。
        case pickTime(String)
    }

    var status: String
    var tone: Tone = .green
    var icon: Icon = .bell
    /// 有时间时海面上的大号时间（含哪一天）。
    var headline: String?
    /// 没有时间时海面上的一句话。
    var prompt: String?
    /// 时间下面的一行。
    var relative: String?
    /// 纸面上的说明。
    var note: String?
    var warm = false
    var done = false
    /// 第一个是主按钮。
    var actions: [Action] = []

    /// - Parameters:
    ///   - pendingSync: 已配对且本机的提醒修改还没同步。
    ///   - setupState: 提醒设备的登记结果。
    ///   - thisDeviceReminds: 负责弹通知的是这台 Mac，权限和登记才能在这里处理。
    ///   - oldDate: 同步前别的设备上还排着的旧时间。
    ///   - taskStatus: 待办状态；放弃或暂停时不再写提醒。
    static func make(reminder: Reminder?, fallbackTimezone: String, paired: Bool, pendingSync: Bool,
                     setupState: String?, thisDeviceReminds: Bool = true, oldDate: Date? = nil,
                     taskStatus: String? = nil, now: Date) -> ReminderPresentation {
        let status = reminder?.status ?? .undated
        let calendar = TodoTime.calendar(reminder?.timezone ?? fallbackTimezone)
        let date = status == .undated ? nil : reminder?.date
        let deadline = reminder?.deadlineNote.flatMap { $0.isEmpty ? nil : "「\($0)」是交付要求，保留在原话里。" }
        var card = ReminderPresentation(status: "还没有日期", tone: .muted, icon: .clock)
        card.headline = date.map { TodoTime.headline($0, now: now, calendar: calendar) }

        if status != .completed, let taskStatus, ["dropped", "paused"].contains(taskStatus) {
            card.status = taskStatus == "paused" ? "已暂停" : "已放弃"
            card.icon = .pause
            card.done = true
            card.prompt = card.headline == nil ? "先放在这里" : nil
            card.note = "相关提醒已经停了。"
            card.actions = [.restore]
            return card
        }

        switch status {
        case .undated:
            if let times = reminder?.ambiguousTimes, !times.isEmpty {
                card.status = "选一个时间"
                card.tone = .orange
                let source = reminder?.ambiguousSource ?? "这个时间"
                card.prompt = "「\(source)」是几点？"
                card.relative = "点一个时刻，再核对日期"
                card.note = "原话「\(source)」可能是 \(times.joined(separator: " 或 "))。"
                card.actions = times.map(Action.pickTime) + [.add, .complete]
            } else {
                card.prompt = "想好了再定时间"
                card.note = deadline
                card.actions = [.complete, .add]
            }
        case .proposed:
            let expired = (reminder?.date ?? .distantFuture) <= now
            card.status = expired ? "这个时间已过，换个时间" : "这个时间对吗"
            card.tone = .orange
            card.relative = expired ? "不会补弹" : "还没有生效，确认前不会响"
            card.note = deadline ?? (expired ? "这个时间已过，请换个时间。" : "确认后才会安排提醒。")
            card.actions = [.confirm, .change, .dismiss, .complete]
        case .completed:
            card.status = "已完成"
            card.tone = .green
            card.icon = .tick
            card.done = true
            card.prompt = card.headline == nil ? "这件事做完了" : nil
            card.note = "后面的提醒已经停了。"
            card.actions = [.restore]
        case .scheduled:
            card.status = "已设提醒"
            card.tone = .green
            card.icon = .bell
            card.relative = date.map { TodoTime.remaining($0, now: now, calendar: calendar) }
            card.actions = [.complete, .change, .cancel]
            if pendingSync {
                card.status = "等待同步"
                card.tone = .muted
                card.icon = .sync
                card.relative = "新时间存在这台 Mac"
                let old = oldDate.map { " " + TodoTime.format($0, "HH:mm", calendar) } ?? ""
                card.note = "还没同步到服务器，其他设备上的旧提醒\(old) 仍可能会响。"
            } else {
                switch setupState {
                case "registered": break
                case "delivered":
                    card.status = "已送达"
                    card.note = "设备已报告送达。"
                case "permission_denied":
                    card.status = "到点不会弹通知"
                    card.tone = .rust
                    card.icon = .warn
                    card.relative = thisDeviceReminds ? "系统没有允许这台 Mac 发通知" : "提醒设备没有通知权限"
                    card.note = "提醒设备未获通知权限，站内提醒可用。"
                    if thisDeviceReminds { card.actions.insert(.openSettings, at: 0) }
                case "failed":
                    card.status = thisDeviceReminds ? "这台 Mac 没登记上" : "提醒设备没登记上"
                    card.tone = .rust
                    card.icon = .warn
                    card.relative = "到点只会在应用里显示"
                    card.note = "设备登记失败，站内提醒可用。"
                    if thisDeviceReminds { card.actions.insert(.retry, at: 0) }
                case "missed":
                    card.note = "设备未报告送达，原计划已到期。"
                default:
                    card.status = paired ? "等待登记" : "已确认时间"
                    if paired {
                        card.icon = .wave
                        card.relative = "时间已经存好，等提醒设备登记"
                    }
                }
            }
            if let date, date <= now {
                card.status = "已到期"
                card.tone = .rust
                card.icon = .bell
                card.warm = true
                card.relative = TodoTime.remaining(date, now: now, calendar: calendar)
                    + (setupState == "delivered" ? "，提醒已送达" : "")
                card.actions = [.complete, .snooze, .change, .cancel]
            }
        }
        return card
    }

    static func title(_ action: Action) -> String {
        switch action {
        case .confirm: "按这个时间提醒"
        case .change: "改时间"
        case .dismiss: "不用提醒"
        case .complete: "完成"
        case .snooze: "一小时后"
        case .cancel: "不提醒了"
        case .add: "定个时间"
        case .restore: "恢复"
        case .openSettings: "去系统设置打开"
        case .retry: "再试一次"
        case .pickTime(let time): time
        }
    }

    static func icon(_ action: Action) -> Icon? {
        switch action {
        case .confirm: .bell
        case .change, .add: .clock
        case .complete: .tick
        case .restore: .undo
        case .openSettings: .gear
        case .retry: .sync
        default: nil
        }
    }

    var offersTimes: Bool { actions.contains { if case .pickTime = $0 { true } else { false } } }

    /// 每种情况只有一个实心按钮。
    func face(_ action: Action) -> ControlFace {
        switch action {
        case .confirm, .openSettings, .retry: .solid
        case .complete: actions.first == .complete ? .solid : [.openSettings, .retry].contains(actions.first) ? .mint : .quiet
        case .add: offersTimes ? .quiet : .mint
        case .dismiss, .cancel: .quiet
        case .change, .snooze, .restore, .pickTime: .mint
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

    /// 键入的钟点今天已经过了，就是明天的这个钟点。
    static func typed(_ date: Date, now: Date, calendar: Calendar) -> Date {
        if date > now { return date }
        let clock = calendar.dateComponents([.hour, .minute], from: date)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) else { return date }
        return self.date(day: tomorrow, hour: clock.hour ?? 9, minute: clock.minute ?? 0, calendar: calendar)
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

// MARK: - 纸面顶上的按钮

struct TodoActions<Menu: View>: View {
    let card: ReminderPresentation
    let confirmEnabled: Bool
    /// 快捷时间菜单开在「改时间」或「定个时间」按钮下面。
    @Binding var menuShown: Bool
    let perform: (ReminderPresentation.Action) -> Void
    @ViewBuilder let menu: () -> Menu

    var body: some View {
        TagFlow(spacing: 10) {
            ForEach(Array(card.actions.enumerated()), id: \.offset) { _, action in
                let other = action == .add && card.offersTimes
                ActionButton(title: other ? "选别的时间" : ReminderPresentation.title(action),
                             icon: other ? nil : ReminderPresentation.icon(action),
                             face: card.face(action), height: .large) {
                    perform(action)
                }
                .disabled(action == .confirm && !confirmEnabled)
                .help(action == .snooze ? "一小时后再提醒" : "")
                .fixedSize()
                .popover(isPresented: Binding(
                    get: { menuShown && (action == .change || (action == .add && !card.offersTimes)) },
                    set: { menuShown = $0 }), arrowEdge: .bottom, content: menu)
            }
        }
    }
}

// MARK: - 经过

struct ReminderHistory: View {
    /// 按时间先后存放，照原顺序列出。
    let lines: [String]

    /// 存着的是「时间 · 动作」，界面上分成两列，不照抄中间的点。
    static func split(_ line: String) -> (time: String, text: String) {
        guard let range = line.range(of: " · ") else { return ("", line) }
        return (String(line[..<range.lowerBound]), String(line[range.upperBound...]))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("经过")
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                let part = Self.split(line)
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    if !part.time.isEmpty { Text(part.time).frame(minWidth: 92, alignment: .leading) }
                    Text(part.text)
                }
                .font(.ui(12.5))
                .foregroundStyle(Palette.sub)
                .accessibilityElement(children: .combine)
            }
        }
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
    @Environment(\.dismiss) private var dismiss

    /// - Parameter start: 打开时先停在这个时间，不当作原来的时间。
    init(title: String, existing: Date?, start: Date? = nil, confirm: @escaping (Date) -> Void, remove: (() -> Void)? = nil) {
        self.title = title
        self.existing = existing
        self.confirm = confirm
        self.remove = remove
        calendar = TodoTime.calendar(TimeZone.current.identifier)
        _value = State(initialValue: ReminderPick.initial(existing: start ?? existing, now: Date()))
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            let now = context.date
            VStack(spacing: 0) {
                ReminderDial(value: value, now: now, calendar: calendar, set: { value = $0 })
                HStack(spacing: 8) {
                    if let existing, existing > now {
                        ActionButton(title: "恢复 " + TodoTime.format(existing, "HH:mm", calendar), face: .quiet) {
                            value = ReminderPick.minute(existing)
                        }
                    }
                    if let remove {
                        ActionButton(title: "取消提醒", face: .quiet, action: remove)
                    }
                    Spacer()
                    ActionButton(title: "就这个时间", face: .solid, height: .large) { confirm(value) }
                        .disabled(value <= now)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("reminder-confirm")
                        .accessibilityHint(TodoTime.headline(value, now: now, calendar: calendar))
                }
                .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 16)
            }
        }
        .frame(width: 380)
        .background(Palette.paper)
        .foregroundStyle(Palette.ink)
        .onExitCommand { dismiss() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("改提醒时间：" + title)
    }
}
