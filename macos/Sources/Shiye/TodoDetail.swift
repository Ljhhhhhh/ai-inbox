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
            card.actions = [.add, .complete]
        case .proposed:
            card.status = "待确认"
            card.tone = .orange
            card.relative = "尚未安排"
            card.note = "确认后才会安排提醒。"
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
        case .confirm: "确认时间"
        case .change: "换个时间"
        case .dismiss: "暂不设置"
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
    struct Preset: Equatable {
        let title: String
        let date: Date
    }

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

    static func presets(now: Date, calendar: Calendar) -> [Preset] {
        var result = [Preset(title: "一小时后", date: minute(now.addingTimeInterval(3600), roundingUp: true))]
        let today = calendar.startOfDay(for: now)
        let tonight = date(day: today, hour: 20, minute: 0, calendar: calendar)
        if tonight > now { result.append(Preset(title: "今晚", date: tonight)) }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) {
            result.append(Preset(title: "明早", date: date(day: tomorrow, hour: 9, minute: 0, calendar: calendar)))
        }
        if let monday = calendar.nextDate(after: date(day: today, hour: 12, minute: 0, calendar: calendar),
                                          matching: DateComponents(weekday: 2), matchingPolicy: .nextTime) {
            result.append(Preset(title: "下周一", date: date(day: monday, hour: 9, minute: 0, calendar: calendar)))
        }
        return result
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

    /// 按步长上下调整并回绕：分钟从 50 加一步到 55，从 52 加一步也到 55。
    static func step(_ value: Int, by direction: Int, step: Int, modulo: Int) -> Int {
        let snapped = direction > 0 ? (value / step + 1) * step : ((value + step - 1) / step - 1) * step
        return (snapped % modulo + modulo) % modulo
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

// MARK: - 时间选择弹窗

struct ReminderPickerSheet: View {
    let title: String
    let confirm: (Date) -> Void
    let cancel: () -> Void
    private let calendar: Calendar

    @State private var day: Date
    @State private var hour: Int
    @State private var minute: Int
    @State private var month: Date

    init(title: String, existing: Date?, confirm: @escaping (Date) -> Void, cancel: @escaping () -> Void) {
        self.title = title
        self.confirm = confirm
        self.cancel = cancel
        let calendar = TodoTime.calendar(TimeZone.current.identifier)
        self.calendar = calendar
        let initial = ReminderPick.initial(existing: existing, now: Date())
        _day = State(initialValue: calendar.startOfDay(for: initial))
        _hour = State(initialValue: calendar.component(.hour, from: initial))
        _minute = State(initialValue: calendar.component(.minute, from: initial))
        _month = State(initialValue: ReminderPick.monthStart(initial, calendar: calendar))
    }

    private var selected: Date { ReminderPick.date(day: day, hour: hour, minute: minute, calendar: calendar) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            content(now: context.date)
        }
        .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 18)
        .frame(width: 400)
        .background(Palette.paper)
        .foregroundStyle(Palette.ink)
    }

    private func content(now: Date) -> some View {
        let past = selected <= now
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("确认提醒时间").font(Palette.title(20).weight(.bold)).foregroundStyle(Palette.green)
                Text(title).font(Palette.sans(12)).foregroundStyle(Palette.muted).lineLimit(1)
            }
            presets(now: now)
            monthView(now: now)
            timeRow
            summary(now: now, past: past)
            HStack(spacing: 8) {
                Spacer()
                ActionButton(title: "取消", face: .quiet, action: cancel).keyboardShortcut(.cancelAction)
                ActionButton(title: "确认时间", face: .solid) { confirm(selected) }
                    .disabled(past)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("reminder-confirm")
            }
        }
    }

    private func select(_ date: Date) {
        day = calendar.startOfDay(for: date)
        hour = calendar.component(.hour, from: date)
        minute = calendar.component(.minute, from: date)
        month = ReminderPick.monthStart(date, calendar: calendar)
    }

    private func presets(now: Date) -> some View {
        HStack(spacing: 8) {
            ForEach(ReminderPick.presets(now: now, calendar: calendar), id: \.title) { preset in
                let on = preset.date == selected
                Button { select(preset.date) } label: {
                    VStack(spacing: 1) {
                        Text(preset.title).font(Palette.sans(12.5).weight(.semibold))
                            .foregroundStyle(on ? Palette.green : Palette.ink)
                        Text(TodoTime.format(preset.date, "HH:mm", calendar)).font(Palette.sans(11))
                            .foregroundStyle(Palette.muted)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(on ? Palette.selected : Palette.card, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(on ? Palette.green : Palette.line, lineWidth: 1))
                    .contentShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .pointer()
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    private func monthView(now: Date) -> some View {
        let today = calendar.startOfDay(for: now)
        let atFirst = month <= ReminderPick.monthStart(now, calendar: calendar)
        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(TodoTime.format(month, "yyyy 年 M 月", calendar)).font(Palette.sans(13.5).weight(.semibold))
                Spacer()
                stepButton("chevron.left", label: "上个月", disabled: atFirst) { shiftMonth(-1) }
                stepButton("chevron.right", label: "下个月", disabled: false) { shiftMonth(1) }
            }
            .padding(.bottom, 4)
            HStack(spacing: 0) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { name in
                    Text(name).font(Palette.sans(11).weight(.medium)).foregroundStyle(Palette.muted)
                        .frame(maxWidth: .infinity, minHeight: 20)
                }
            }
            ForEach(ReminderPick.weeks(month: month, calendar: calendar), id: \.first) { week in
                HStack(spacing: 0) {
                    ForEach(week, id: \.self) { date in dayCell(date, today: today) }
                }
            }
        }
    }

    private func dayCell(_ date: Date, today: Date) -> some View {
        let past = date < today
        let inMonth = calendar.isDate(date, equalTo: month, toGranularity: .month)
        let on = date == day && inMonth
        return Button { day = date; month = ReminderPick.monthStart(date, calendar: calendar) } label: {
            Text("\(calendar.component(.day, from: date))")
                .font(Palette.sans(12.5).weight(on ? .semibold : .regular))
                .foregroundStyle(on ? Palette.onGreen : past || !inMonth ? Palette.muted : Palette.ink)
                .opacity(on ? 1 : past ? 0.4 : inMonth ? 1 : 0.65)
                .frame(width: 28, height: 28)
                .background(Circle().fill(on ? Palette.green : .clear))
                .overlay { if date == today && !on { Circle().strokeBorder(Palette.green, lineWidth: 1) } }
                .frame(maxWidth: .infinity, minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer(disabled: past)
        .accessibilityLabel(TodoTime.format(date, "M 月 d 日 EEEE", calendar))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func shiftMonth(_ value: Int) {
        month = calendar.date(byAdding: .month, value: value, to: month) ?? month
    }

    private func stepButton(_ icon: String, label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(disabled ? Palette.line : Palette.green)
                .frame(width: 26, height: 26)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer(disabled: disabled)
        .accessibilityLabel(label)
    }

    private var timeRow: some View {
        HStack(spacing: 6) {
            TimeField(label: "时", value: $hour, step: 1, modulo: 24)
            Text(":").font(Palette.sans(15).weight(.semibold)).foregroundStyle(Palette.muted)
            TimeField(label: "分", value: $minute, step: 5, modulo: 60)
            Spacer(minLength: 8)
            ForEach([9, 14, 20], id: \.self) { value in
                let on = hour == value && minute == 0
                Button { hour = value; minute = 0 } label: {
                    Text(String(format: "%02d:00", value)).font(Palette.sans(11.5).weight(.medium))
                        .foregroundStyle(on ? Palette.green : Palette.muted)
                        .padding(.horizontal, 9).frame(height: 28)
                        .background(Capsule().fill(on ? Palette.selected : .clear))
                        .overlay { if !on { Capsule().strokeBorder(Palette.line, lineWidth: 1) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .pointer()
            }
        }
    }

    private func summary(now: Date, past: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(TodoTime.format(selected, (calendar.isDate(selected, equalTo: now, toGranularity: .year) ? "" : "yyyy 年 ")
                                     + "M 月 d 日 EEEE HH:mm", calendar))
                    .font(Palette.sans(13.5).weight(.semibold))
                    .foregroundStyle(past ? Palette.rust : Palette.green)
                Spacer(minLength: 8)
                if !past {
                    Text(TodoTime.relative(selected, now: now, calendar: calendar)).font(Palette.sans(12)).foregroundStyle(Palette.muted)
                }
            }
            Text(past ? "这个时间已经过去，请选一个之后的时间。" : TodoTime.zoneName(calendar.timeZone))
                .font(Palette.sans(11.5))
                .foregroundStyle(past ? Palette.rust : Palette.muted)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(past ? Palette.warm : Palette.selected, in: RoundedRectangle(cornerRadius: 10))
    }
}

/// 两位数字输入框：可直接键入，也可点上下箭头。
private struct TimeField: View {
    let label: String
    @Binding var value: Int
    let step: Int
    let modulo: Int
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 2) {
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(Palette.sans(15).weight(.semibold))
                .foregroundStyle(Palette.ink)
                .focused($focused)
                .frame(width: 26)
                .accessibilityLabel(label)
                .onChange(of: text) { _, new in
                    let digits = String(new.filter(\.isNumber).suffix(2))
                    if digits != new { text = digits; return }
                    if let number = Int(digits), number < modulo { value = number }
                }
            VStack(spacing: 0) {
                arrow("chevron.up", "\(label)加", 1)
                arrow("chevron.down", "\(label)减", -1)
            }
        }
        .padding(.leading, 10).padding(.trailing, 4)
        .frame(height: 32)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(focused ? Palette.green : Palette.line, lineWidth: focused ? 2 : 1))
        .onAppear { text = String(format: "%02d", value) }
        .onChange(of: value) { _, new in if Int(text) != new { text = String(format: "%02d", new) } }
        .onChange(of: focused) { _, now in if !now { text = String(format: "%02d", value) } }
    }

    private func arrow(_ icon: String, _ name: String, _ direction: Int) -> some View {
        Button { value = ReminderPick.step(value, by: direction, step: step, modulo: modulo) } label: {
            Image(systemName: icon).font(.system(size: 8, weight: .semibold)).foregroundStyle(Palette.muted)
                .frame(width: 18, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer()
        .accessibilityLabel(name)
    }
}
