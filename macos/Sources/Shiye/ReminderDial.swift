import SwiftUI

/// 时盘：大号时间、月历、时分微调和一天的时刻尺。新建待办与改提醒时间共用。
struct ReminderDial: View {
    /// nil 表示不提醒。
    let value: Date?
    let fromText: Bool
    let now: Date
    let calendar: Calendar
    let set: (Date) -> Void
    var clearTitle = "不提醒"
    var clear: (() -> Void)?

    @State private var month: Date

    init(value: Date?, fromText: Bool = false, now: Date, calendar: Calendar, set: @escaping (Date) -> Void,
         clearTitle: String = "不提醒", clear: (() -> Void)? = nil) {
        self.value = value
        self.fromText = fromText
        self.now = now
        self.calendar = calendar
        self.set = set
        self.clearTitle = clearTitle
        self.clear = clear
        _month = State(initialValue: ReminderPick.monthStart(value ?? now, calendar: calendar))
    }

    private var past: Bool { value.map { $0 <= now } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headline
            monthView
            Rectangle().fill(Palette.line).frame(height: 1)
            timeField
            ruler
        }
        .onChange(of: value) { _, new in
            if let new { month = ReminderPick.monthStart(new, calendar: calendar) }
        }
    }

    // MARK: 时间

    private var headline: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Circle().fill(value == nil ? Palette.line : Palette.orange).frame(width: 7, height: 7)
                Text("提醒时刻").font(Palette.sans(12).weight(.semibold)).foregroundStyle(Palette.muted)
                if fromText && value != nil {
                    Text("文字识别").font(Palette.sans(11)).foregroundStyle(Palette.green)
                        .padding(.horizontal, 7).frame(height: 20)
                        .background(Palette.selected, in: Capsule())
                }
                Spacer(minLength: 8)
                if value != nil, let clear {
                    ActionButton(title: clearTitle, face: .quiet, action: clear)
                }
            }
            .frame(minHeight: 28)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(value.map { TodoTime.headline($0, now: now, calendar: calendar) } ?? "不提醒")
                    .font(Palette.title(26).weight(.bold))
                    .foregroundStyle(past ? Palette.rust : value == nil ? Palette.muted : Palette.green)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 4)
                if let value, !past {
                    Text(TodoTime.relative(value, now: now, calendar: calendar))
                        .font(Palette.sans(11.5).weight(.semibold)).foregroundStyle(Palette.green)
                        .padding(.horizontal, 9).frame(height: 24)
                        .background(Palette.selected, in: Capsule())
                        .fixedSize()
                }
            }
            Text(value.map { past ? "这个时间已经过去" : TodoTime.format($0, "M 月 d 日 EEEE", calendar) } ?? "点日期或拖动时刻尺即可设定")
                .font(Palette.sans(12)).foregroundStyle(past ? Palette.rust : Palette.muted)
        }
    }

    // MARK: 月历

    private var monthView: some View {
        let today = calendar.startOfDay(for: now)
        let atFirst = month <= ReminderPick.monthStart(now, calendar: calendar)
        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(TodoTime.format(month, "yyyy 年 M 月", calendar)).font(Palette.sans(13).weight(.semibold))
                Spacer()
                stepButton("chevron.left", label: "上个月", disabled: atFirst) { shiftMonth(-1) }
                stepButton("chevron.right", label: "下个月", disabled: false) { shiftMonth(1) }
            }
            .padding(.bottom, 4)
            HStack(spacing: 0) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { name in
                    Text(name).font(Palette.sans(11)).foregroundStyle(Palette.muted)
                        .frame(maxWidth: .infinity, minHeight: 22)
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
        let gone = date < today
        let inMonth = calendar.isDate(date, equalTo: month, toGranularity: .month)
        let on = inMonth && value.map { calendar.isDate(date, inSameDayAs: $0) } == true
        return Button { set(ReminderPick.on(day: date, keeping: value, now: now, calendar: calendar)) } label: {
            Text("\(calendar.component(.day, from: date))")
                .font(Palette.sans(12.5).weight(on || date == today ? .semibold : .regular))
                .foregroundStyle(on ? Palette.onGreen : gone || !inMonth ? Palette.muted : Palette.ink)
                .opacity(on ? 1 : gone ? 0.4 : inMonth ? 1 : 0.65)
                .frame(width: 30, height: 30)
                .background(Circle().fill(on ? Palette.green : .clear))
                .overlay(alignment: .bottom) {
                    if date == today { Circle().fill(Palette.orange).frame(width: 4, height: 4).padding(.bottom, 2) }
                }
                .frame(maxWidth: .infinity, minHeight: 31)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer(disabled: gone)
        .accessibilityLabel(TodoTime.format(date, "M 月 d 日 EEEE", calendar))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func shiftMonth(_ by: Int) {
        month = calendar.date(byAdding: .month, value: by, to: month) ?? month
    }

    private func stepButton(_ icon: String, label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(disabled ? Palette.line : Palette.green)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer(disabled: disabled)
        .accessibilityLabel(label)
    }

    // MARK: 时分

    private var timeField: some View {
        let shown = value ?? ReminderPick.initial(existing: nil, now: now)
        return HStack(spacing: 4) {
            nudgeButton("minus", label: "提前 5 分钟", by: -1, from: shown)
            ClockDigits(label: "时", number: calendar.component(.hour, from: shown), limit: 24, empty: value == nil) { hour, done in
                put(hour: hour, minute: calendar.component(.minute, from: shown), of: shown, done: done)
            }
            Text(":").font(Palette.sans(16).weight(.semibold)).foregroundStyle(Palette.muted)
            ClockDigits(label: "分", number: calendar.component(.minute, from: shown), limit: 60, empty: value == nil) { minute, done in
                put(hour: calendar.component(.hour, from: shown), minute: minute, of: shown, done: done)
            }
            nudgeButton("plus", label: "推后 5 分钟", by: 1, from: shown)
        }
        .padding(.horizontal, 6)
        .frame(height: 38)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 19))
        .overlay(RoundedRectangle(cornerRadius: 19).strokeBorder(Palette.line, lineWidth: 1))
    }

    /// 输入过程中原样接收，离开输入框时才把过去的时间挪到之后。
    private func put(hour: Int, minute: Int, of shown: Date, done: Bool) {
        let typed = ReminderPick.date(day: shown, hour: hour, minute: minute, calendar: calendar)
        let next = done ? ReminderPick.bump(typed, now: now, calendar: calendar) : typed
        if next != value { set(next) }
    }

    private func nudgeButton(_ icon: String, label: String, by direction: Int, from shown: Date) -> some View {
        Button { set(ReminderPick.nudge(shown, by: direction, now: now)) } label: {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.muted)
                .frame(width: 24, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer()
        .accessibilityLabel(label)
    }

    // MARK: 时刻尺

    private var ruler: some View {
        let day = value ?? now
        return VStack(spacing: 4) {
            GeometryReader { space in
                let width = space.size.width
                let isToday = calendar.isDate(day, inSameDayAs: now)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 10).fill(Palette.parchment)
                    if isToday {
                        Rectangle().fill(Palette.line.opacity(0.55))
                            .frame(width: width * ReminderPick.fraction(now, calendar: calendar))
                    }
                    Canvas { context, size in
                        for index in 0...18 {
                            let x = 10 + (size.width - 20) * CGFloat(index) / 18
                            let height: CGFloat = index % 6 == 0 ? 14 : 7
                            context.fill(Path(CGRect(x: x, y: size.height - height - 4, width: 1, height: height)),
                                         with: .color(Palette.muted.opacity(0.45)))
                        }
                    }
                    if isToday {
                        Rectangle().fill(Palette.orange).frame(width: 2)
                            .offset(x: 10 + (width - 20) * ReminderPick.fraction(now, calendar: calendar) - 1)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .leading) {
                    if let value {
                        Capsule().fill(Palette.green).frame(width: 10, height: 28)
                            .offset(x: 10 + (width - 20) * ReminderPick.fraction(value, calendar: calendar) - 5)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let fraction = (drag.location.x - 10) / max(1, width - 20)
                    set(ReminderPick.ruler(fraction, day: day, now: now, calendar: calendar))
                })
            }
            .frame(height: 36)
            .pointer()
            .accessibilityElement()
            .accessibilityLabel("时刻尺")
            .accessibilityValue(value.map { TodoTime.format($0, "HH:mm", calendar) } ?? "未设定")
            .accessibilityAdjustableAction { direction in
                set(ReminderPick.nudge(value ?? now, by: direction == .increment ? 1 : -1, now: now))
            }
            HStack {
                ForEach(["06:00", "12:00", "18:00", "24:00"], id: \.self) { label in
                    if label != "06:00" { Spacer() }
                    Text(label).font(Palette.sans(10.5)).foregroundStyle(Palette.muted)
                }
            }
        }
    }
}

/// 两位数字，可直接键入。
private struct ClockDigits: View {
    let label: String
    let number: Int
    let limit: Int
    let empty: Bool
    /// 第二个参数为 true 表示输入完毕。
    let commit: (Int, Bool) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    private var shown: String { empty ? "--" : String(format: "%02d", number) }

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .font(Palette.sans(17).weight(.semibold))
            .foregroundStyle(Palette.ink)
            .focused($focused)
            .frame(width: 30)
            .accessibilityLabel(label)
            .onChange(of: text) { _, new in
                guard focused else { return }
                let digits = String(new.filter(\.isNumber).suffix(2))
                if digits != new { text = digits; return }
                if let typed = Int(digits), typed < limit, typed != number || empty { commit(typed, false) }
            }
            .onSubmit { finish() }
            .onAppear { text = shown }
            .onChange(of: shown) { _, new in if !focused || Int(text) != number { text = new } }
            .onChange(of: focused) { _, now in
                if now { if empty { text = "" } } else { finish() }
            }
    }

    private func finish() {
        if let typed = Int(text), typed < limit { commit(typed, true) }
        text = shown
    }
}
