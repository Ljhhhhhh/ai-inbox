import AppKit
import SwiftUI

/// 日头沿着弧线走的位置，数值照设计稿（画布宽 380、高 176）。
enum SunArc {
    static func isDay(_ hour: Double) -> Bool { hour >= 5.5 && hour < 19 }

    /// 在弧上走到哪儿，0 是左端。
    static func progress(_ hour: Double) -> Double {
        isDay(hour) ? (hour - 5.5) / 13.5 : (hour - 19 + 24).truncatingRemainder(dividingBy: 24) / 10.5
    }

    static func position(_ hour: Double, width: CGFloat) -> CGPoint {
        point(progress(hour), width: width)
    }

    static func point(_ progress: Double, width: CGFloat) -> CGPoint {
        let k = min(1, width / 380), angle = Double.pi * (1 - progress)
        return CGPoint(x: (150 + 118 * cos(angle)) * k, y: 132 - 92 * sin(angle))
    }

    /// 拖到横坐标 `x` 时对应的钟点，五分钟一档。拖过两端就换到另一段（日出、日落）。
    static func hour(atX x: CGFloat, width: CGFloat, current: Double) -> Double {
        let k = min(1, width / 380)
        let cosine = min(1, max(-1, Double(x / k - 150) / 118))
        let t = 1 - acos(cosine) / .pi
        let day = isDay(current)
        var hour = day ? 5.5 + t * 13.5 : (19 + t * 10.5).truncatingRemainder(dividingBy: 24)
        hour = (hour * 12).rounded() / 12
        if day, t > 0.995, x / k > 285 { hour = 19 }
        if !day, t < 0.005, x / k < 20 { hour = 18 + 11.0 / 12 }
        return hour.truncatingRemainder(dividingBy: 24)
    }
}

/// 选时间：天色下的日头或月亮、大号时间、日期和月历。新建待办与改提醒时间共用。
struct ReminderDial: View {
    /// nil 表示不提醒。
    let value: Date?
    let fromText: Bool
    let now: Date
    let calendar: Calendar
    let set: (Date) -> Void
    let compact: Bool
    var clearTitle = "不提醒"
    var clear: (() -> Void)?

    @State private var month: Date
    @State private var grabbing = false
    @FocusState private var arcFocused: Bool
    /// 刚打开或用鼠标拖时不画焦点圈，按方向键或 Tab 回来才画。
    @State private var ringHidden = true

    init(value: Date?, fromText: Bool = false, now: Date, calendar: Calendar, compact: Bool = false, set: @escaping (Date) -> Void,
         clearTitle: String = "不提醒", clear: (() -> Void)? = nil) {
        self.value = value
        self.fromText = fromText
        self.now = now
        self.calendar = calendar
        self.compact = compact
        self.set = set
        self.clearTitle = clearTitle
        self.clear = clear
        _month = State(initialValue: ReminderPick.monthStart(value ?? now, calendar: calendar))
    }

    private var shown: Date { value ?? ReminderPick.initial(existing: nil, now: now) }
    private var past: Bool { value.map { $0 <= now } ?? false }
    private var weeks: [[Date]] { ReminderPick.weeks(month: month, calendar: calendar) }
    private var condensed: Bool { compact || weeks.count == 6 }
    private var seaHeight: CGFloat { condensed ? 160 : 176 }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { space in sea(width: space.size.width) }
                .frame(height: seaHeight)
            VStack(alignment: .leading, spacing: condensed ? 6 : 10) {
                timeRow
                if value != nil && (fromText || clear != nil) { sourceRow }
                monthView
            }
            .padding(.horizontal, 18).padding(.top, 14)
            .background(Palette.paper, in: UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20, style: .continuous))
            .padding(.top, -16)
        }
        .onChange(of: value) { _, new in
            if let new { month = ReminderPick.monthStart(new, calendar: calendar) }
        }
    }

    func capturePopover() -> some View {
        padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(width: 320)
            .background(Palette.paper)
            .foregroundStyle(Palette.ink)
    }

    // MARK: 天色与日头

    private var hour: Double {
        Double(calendar.component(.hour, from: shown)) + Double(calendar.component(.minute, from: shown)) / 60
    }

    private var summary: String {
        guard let value else { return "还没有定时间" }
        let day = String(TodoTime.headline(value, now: now, calendar: calendar).dropLast(6))
        return day + "，" + (value <= now ? "这个时间已经过了" : TodoTime.relative(value, now: now, calendar: calendar))
    }

    private func sea(width: CGFloat) -> some View {
        let sky = SeaTimeSky.at(shown, calendar: calendar)
        let orb = SunArc.position(hour, width: width)
        let text = sky.needsLightText ? Color(rgb: 0xF2F4EA) : Color(rgb: 0x132F37)
        return ZStack(alignment: .topLeading) {
            // 天色单独画；下面两层海景只随日夜两套画一次，拖动时靠透明度换过去
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                    Gradient(stops: zip(sky.sky.colors, sky.sky.offsets).map { .init(color: Color(rgb: $0), location: $1) }),
                    startPoint: CGPoint(x: 0, y: -56), endPoint: CGPoint(x: 0, y: 146)))
            }
            DialSea(width: width, night: 0).equatable()
            DialSea(width: width, night: 1).equatable().opacity(sky.night)
            Canvas { context, _ in
                var arc = Path()
                for step in 0...60 {
                    let point = SunArc.point(Double(step) / 60, width: width)
                    if step == 0 { arc.move(to: point) } else { arc.addLine(to: point) }
                }
                context.stroke(arc, with: .color(sky.needsLightText ? Color(rgb: 0xF2F4EA, alpha: 0.55)
                                                 : Color(rgb: 0x132F37, alpha: 0.42)),
                               style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [2, 5]))
                let radius: CGFloat = SunArc.isDay(hour) ? 21 : 15
                let disc = Path(ellipseIn: CGRect(x: orb.x - radius, y: orb.y - radius, width: 2 * radius, height: 2 * radius))
                context.fill(disc, with: .color(Color(rgb: SunArc.isDay(hour) ? 0xFF9F6E : SeaTimeSky.moon)))
                context.stroke(disc, with: .color(.white.opacity(0.75)), lineWidth: 2)
                if arcFocused && !ringHidden {
                    context.stroke(Path(ellipseIn: CGRect(x: orb.x - radius - 4, y: orb.y - radius - 4,
                                                          width: 2 * radius + 8, height: 2 * radius + 8)),
                                   with: .color(text), lineWidth: 2)
                }
            }
            Text(summary).font(.ui(12.5, .semibold)).foregroundStyle(text).padding(.leading, 20).padding(.top, 14)
        }
        .frame(width: width, height: seaHeight, alignment: .topLeading)
        .clipped()
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { drag in
                grabbing = true
                ringHidden = true
                arcFocused = true
                drop(SunArc.hour(atX: drag.location.x, width: width, current: hour))
            }
            .onEnded { _ in grabbing = false })
        .cursor(grabbing ? .closedHand : .openHand)
        .background(ScrollSteps { step in set(ReminderPick.nudge(shown, by: step, now: now)) })
        .focusable()
        .focused($arcFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            ringHidden = false
            switch press.key {
            case .leftArrow: step(-1, hours: press.modifiers.contains(.shift))
            case .rightArrow: step(1, hours: press.modifiers.contains(.shift))
            case .upArrow: move(days: -1)
            default: move(days: 1)
            }
            return .handled
        }
        .onAppear { arcFocused = true }
        .onChange(of: arcFocused) { _, now in if !now { ringHidden = false } }
        .accessibilityElement()
        .accessibilityLabel("提醒时间")
        .accessibilityValue(value.map { TodoTime.headline($0, now: now, calendar: calendar) } ?? "未设定")
        .accessibilityHint("上下调整，每次 5 分钟")
        .accessibilityAdjustableAction { direction in
            step(direction == .increment ? 1 : -1, hours: false)
        }
    }

    /// 过去的时刻拖不过去，停在原地。
    private func drop(_ hour: Double) {
        let minutes = Int((hour * 60).rounded())
        let next = ReminderPick.date(day: shown, hour: minutes / 60 % 24, minute: minutes % 60, calendar: calendar)
        if next > now, next != value { set(next) }
    }

    private func step(_ direction: Int, hours: Bool) {
        if hours {
            let next = shown.addingTimeInterval(Double(direction) * 3600)
            if next > now { set(next) }
        } else {
            set(ReminderPick.nudge(shown, by: direction, now: now))
        }
    }

    private func move(days: Int) {
        guard let day = calendar.date(byAdding: .day, value: days, to: shown), day > now else { return }
        set(day)
    }

    // MARK: 时分与日期

    private var timeRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { clock; Spacer(minLength: 8); dayChips }
            VStack(alignment: .leading, spacing: 8) { HStack(spacing: 4) { clock }; dayChips }
        }
    }

    @ViewBuilder private var clock: some View {
        HStack(spacing: 0) {
            ClockDigits(label: "小时", number: calendar.component(.hour, from: shown), limit: 24, align: .trailing, empty: value == nil) { hour, done in
                put(hour: hour, minute: calendar.component(.minute, from: shown), done: done)
            }
            Text(":").font(.ui(34, .medium)).padding(.bottom, 4).accessibilityHidden(true)
            ClockDigits(label: "分钟", number: calendar.component(.minute, from: shown), limit: 60, align: .leading, empty: value == nil) { minute, done in
                put(hour: calendar.component(.hour, from: shown), minute: minute, done: done)
            }
        }
        VStack(spacing: 0) {
            nudgeButton(.up, "晚 5 分钟", by: 1)
            nudgeButton(.down, "早 5 分钟", by: -1)
        }
    }

    /// 输入过程中原样接收，离开输入框时才把过去的时间挪到之后：钟点照键入的，改成明天。
    private func put(hour: Int, minute: Int, done: Bool) {
        let typed = ReminderPick.date(day: shown, hour: hour, minute: minute, calendar: calendar)
        let next = done ? ReminderPick.typed(typed, now: now, calendar: calendar) : typed
        if next != value { set(next) }
    }

    private func nudgeButton(_ icon: Icon, _ label: String, by direction: Int) -> some View {
        Button { set(ReminderPick.nudge(shown, by: direction, now: now)) } label: {
            LineIcon(icon, size: 16, weight: 2).foregroundStyle(Palette.teal)
                .frame(width: 28, height: 21)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer()
        .help(label)
        .accessibilityLabel(label)
    }

    /// 今天、明天和之后第一个周一。
    private var chipDays: [(title: String, day: Date)] {
        let today = calendar.startOfDay(for: now)
        func after(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: today) ?? today }
        var days = [("今天", today), ("明天", after(1))]
        if let monday = (2...8).map(after).first(where: { calendar.component(.weekday, from: $0) == 2 }) {
            days.append(("周一", monday))
        }
        return days
    }

    private var dayChips: some View {
        HStack(spacing: 4) {
            ForEach(chipDays, id: \.title) { chip in
                let on = value.map { calendar.isDate($0, inSameDayAs: chip.day) } == true
                Button(chip.title) { set(ReminderPick.on(day: chip.day, keeping: value, now: now, calendar: calendar)) }
                    .buttonStyle(ChipStyle(selected: on))
                    .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .fixedSize()
    }

    private var sourceRow: some View {
        HStack {
            if fromText { Text("从文字里识别").font(.ui(12)).foregroundStyle(Palette.teal) }
            Spacer()
            if let clear { ActionButton(title: clearTitle, face: .quiet, height: .small, action: clear) }
        }
    }

    // MARK: 月历

    private var monthView: some View {
        let today = calendar.startOfDay(for: now)
        let atFirst = month <= ReminderPick.monthStart(now, calendar: calendar)
        return VStack(spacing: 2) {
            HStack(spacing: 4) {
                Text(TodoTime.format(month, "yyyy 年 M 月", calendar)).font(.ui(13.5, .semibold))
                Spacer()
                IconButton(icon: .left, help: "上个月") { shiftMonth(-1) }.disabled(atFirst)
                IconButton(icon: .right, help: "下个月") { shiftMonth(1) }
            }
            HStack(spacing: 4) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { name in
                    Text(name).font(.ui(12)).foregroundStyle(Palette.sub).frame(maxWidth: .infinity)
                }
            }
            ForEach(weeks, id: \.first) { week in
                HStack(spacing: 4) {
                    ForEach(week, id: \.self) { date in
                        if calendar.isDate(date, equalTo: month, toGranularity: .month) {
                            dayCell(date, today: today)
                        } else {
                            Color.clear.frame(maxWidth: .infinity).frame(height: dayHeight)
                        }
                    }
                }
            }
        }
    }

    private var dayHeight: CGFloat { condensed ? 24 : 28 }

    private func dayCell(_ date: Date, today: Date) -> some View {
        let gone = date < today
        let on = value.map { calendar.isDate(date, inSameDayAs: $0) } == true
        let shape = Capsule(style: .circular)
        return Button { set(ReminderPick.on(day: date, keeping: value, now: now, calendar: calendar)) } label: {
            Text("\(calendar.component(.day, from: date))")
                .font(.ui(13, on ? .semibold : .regular))
                .foregroundStyle(on ? Palette.onFill : gone ? Palette.off : Palette.ink)
                .frame(maxWidth: .infinity, minHeight: dayHeight)
                .background(on ? Palette.fill : .clear, in: shape)
                .overlay { if date == today && !on { shape.strokeBorder(Palette.teal, lineWidth: 1) } }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointer(disabled: gone)
        .disabled(gone)
        .accessibilityLabel(TodoTime.format(date, "M 月 d 日 EEEE", calendar))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func shiftMonth(_ by: Int) {
        month = calendar.date(byAdding: .month, value: by, to: month) ?? month
    }
}

/// 选时间顶上的小片海。只认宽度和日夜，拖日头时不重画。
private struct DialSea: View, Equatable {
    let width: CGFloat
    let night: Double

    var body: some View {
        SeaArtwork(config: SeaConfig(width: width, height: 172, scale: 0.66, anchor: width, fullHeight: 180,
                                     night: night, showsSun: false, showsSky: false))
            .frame(height: 176, alignment: .top)
            .allowsHitTesting(false)
    }
}

/// 滚轮和触控板：攒够一格走一步。
struct ScrollSteps: NSViewRepresentable {
    let step: (Int) -> Void

    static func travel(x: CGFloat, y: CGFloat, precise: Bool) -> CGFloat {
        guard y != 0, abs(y) >= abs(x) else { return 0 }
        return precise ? -y / 14 : (y < 0 ? 1 : -1)
    }

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.step = step }
    static func dismantleNSView(_ view: Catcher, coordinator: ()) { view.removeMonitor() }

    final class Catcher: NSView {
        var step: ((Int) -> Void)?
        private var monitor: Any?
        private var travel: CGFloat = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.window === window, bounds.contains(convert(event.locationInWindow, from: nil))
                else { return event }
                // 横滚留给窗口。手指离开后，惯性不会继续改时间。
                guard event.momentumPhase.isEmpty else { return event }
                if event.phase.contains(.began) { travel = 0 }
                let delta = ScrollSteps.travel(x: event.scrollingDeltaX, y: event.scrollingDeltaY,
                                               precise: event.hasPreciseScrollingDeltas)
                guard delta != 0 else { return event }
                travel += delta
                while abs(travel) >= 1 {
                    step?(travel > 0 ? 1 : -1)
                    travel -= travel > 0 ? 1 : -1
                }
                return nil
            }
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            travel = 0
        }
    }
}

/// 两位数字，可直接键入。
private struct ClockDigits: View {
    let label: String
    let number: Int
    let limit: Int
    /// 两组数字都往冒号靠。
    let align: TextAlignment
    let empty: Bool
    /// 第二个参数为 true 表示输入完毕。
    let commit: (Int, Bool) -> Void
    @State private var text = ""
    @State private var edited = false
    @FocusState private var focused: Bool

    private var shown: String { empty ? "--" : String(format: "%02d", number) }

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .multilineTextAlignment(align)
            .font(.ui(34, .medium))
            .foregroundStyle(Palette.ink)
            .focused($focused)
            .padding(.horizontal, 2)
            .frame(width: 48)
            .background(focused ? Palette.field : .clear, in: RoundedRectangle(cornerRadius: 10))
            .accessibilityLabel(label)
            .onChange(of: text) { _, new in
                guard focused else { return }
                let digits = String(new.filter(\.isNumber).suffix(2))
                if digits != new { text = digits; return }
                if let typed = Int(digits), typed < limit, typed != number || empty {
                    edited = true
                    commit(typed, false)
                }
            }
            .onSubmit { finish() }
            .onAppear { text = shown }
            .onChange(of: shown) { _, new in if !focused || Int(text) != number { text = new } }
            .onChange(of: focused) { _, now in
                if now { if empty { text = "" } } else { finish() }
            }
    }

    private func finish() {
        defer { edited = false }
        guard let typed = Int(text), typed < limit else { text = shown; return }
        text = String(format: "%02d", typed)
        if edited { commit(typed, true) }
    }
}
