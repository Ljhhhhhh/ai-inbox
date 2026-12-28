import SwiftUI
import UIKit

/// 选时间：拖着日月沿天空走选钟点，日期用系统选择器。确认后才生效。
struct TimePage: View {
    let model: HomeModel
    let target: TimeTarget
    let close: () -> Void
    @State private var picked: Date?
    @State private var saving = false
    @State private var error: String?
    @State private var sideInsets = EdgeInsets()
    @Environment(\.dynamicTypeSize) private var typeSize

    private var itemID: UUID? {
        if case .item(let id) = target { return id }
        return nil
    }

    private var existing: Date? {
        if let itemID { return model.item(itemID)?.reminderAt }
        if let at = model.draft.reminderAt { return at }
        return HomeText.suggestedTime(model.draft.text, now: model.now, calendar: model.calendar)
    }

    var body: some View {
        let date = picked ?? model.dates.initialPick(existing)
        let parts = model.calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let sky = TimeSky.at(hour: Double(minute) / 60)
        let future = date > model.now

        ScrollView {
            VStack(spacing: 0) {
                seaHead(date: date, minute: minute, sky: sky)
                VStack(spacing: 14) {
                    VStack(spacing: 2) {
                        Num(model.dates.clock(date), size: 56).foregroundStyle(Tide.ink)
                        Text(model.dates.headline(date)).tideFont(15).foregroundStyle(Tide.sub)
                    }
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("提醒时间 \(model.dates.headline(date))")
                    .accessibilityAdjustableAction { direction in
                        picked = model.dates.nudge(date, steps: direction == .increment ? 1 : -1)
                    }
                    timeControls(date)
                    if !future {
                        Text("这个时间已经过去了，请换一个时间。").tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
                    }
                    if let error {
                        Text(error).tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
                    }
                    TidePill(title: saving ? "正在改" : "就这个时间", enabled: future && !saving, fullWidth: true) {
                        confirm(date)
                    }
                    .accessibilityIdentifier("time.confirm")
                }
                .padding(Tide.pageMargin)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Tide.paper.ignoresSafeArea())
        .ignoresSafeArea(edges: .top)
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { sideInsets = $0 }
        .accessibilityAction(.escape) { if !saving { close() } }
        .onAppear { model.tick() }
    }

    private func timeControls(_ date: Date) -> some View {
        let large = typeSize.isAccessibilitySize
        let layout = large ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        let selection = Binding(get: { date }, set: { picked = model.dates.floorToMinute($0) })
        return Group {
            layout {
                TidePill(title: "早 5 分钟", primary: false, fullWidth: large) { picked = model.dates.nudge(date, steps: -1) }
                TidePill(title: "晚 5 分钟", primary: false, fullWidth: large) { picked = model.dates.nudge(date, steps: 1) }
            }
            Group {
                if large {
                    VStack(spacing: 8) {
                        ViewThatFits(in: .horizontal) {
                            DatePicker("提醒日期", selection: selection, in: model.now..., displayedComponents: .date)
                            DatePicker("提醒日期", selection: selection, in: model.now..., displayedComponents: .date)
                                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                        }
                        DatePicker("提醒钟点", selection: selection, in: model.now..., displayedComponents: .hourAndMinute)
                    }
                    .labelsHidden()
                } else {
                    DatePicker("日期和时间", selection: selection, in: model.now..., displayedComponents: [.date, .hourAndMinute])
                }
            }
            .tideFont(15)
            .tint(Tide.teal)
        }
    }

    private func seaHead(date: Date, minute: Int, sky: TimeSky) -> some View {
        let ink = Color(tideRGB: sky.isDark ? 0xF2F4EA : 0x132F37)
        return GeometryReader { geometry in
            let bleed = sideInsets.leading + sideInsets.trailing
            let width = geometry.size.width + bleed
            let height = geometry.size.height + SeaGeometry.bleedDepth(bleed, width: width)
            let scale = SeaGeometry.artWidth(width) / 412
            let side = max(0, sideInsets.trailing - sideInsets.leading)
            let originX = SeaGeometry.artOrigin(width, side: side)
            let originY = height - 390 * scale
            // 标题行从 52 到 100pt，字的下沿不过 96。
            let rise = TimeArc.rise(originY: originY, scale: scale, clearTop: 96)
            let orb = TimeArc.position(minute: minute, rise: rise)
            SeaScene(width: width, height: height, night: sky.night, boatOffset: -140,
                     sky: SeaSkyOverride(colors: sky.colors, offsets: sky.offsets, isMoon: sky.isMoon,
                                         sunTop: sky.sunTop, sunBottom: sky.sunBottom, orbAlpha: sky.orbAlpha,
                                         orbCenter: CGPoint(x: orb.x, y: orb.y)), side: side)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 4).onChanged { value in
                    let next = TimeArc.minute(x: (value.location.x - originX) / scale,
                                              y: (value.location.y - originY) / scale, rise: rise)
                    let day = model.calendar.startOfDay(for: date)
                    guard next != minute,
                          let moved = model.calendar.date(bySettingHour: next / 60, minute: next % 60, second: 0, of: day)
                    else { return }
                    picked = moved
                    UISelectionFeedbackGenerator().selectionChanged()
                })
                .frame(height: geometry.size.height, alignment: .top)
                .clipped()
                .seaBleed(width: geometry.size.width, sideInsets)
        }
        .frame(height: 380)
        .overlay(alignment: .topLeading) {
            HStack(spacing: 4) {
                Button(action: close) {
                    TideIcon(.close, size: 20).foregroundStyle(ink).frame(width: 48, height: 48)
                }
                .buttonStyle(TidePressStyle(shape: AnyShape(Circle())))
                .disabled(saving)
                .accessibilityLabel("关闭，不改时间")
                Text(itemID != nil && existing != nil ? "改时间" : "定个提醒时间").tideFont(18, .semibold).foregroundStyle(ink).accessibilityAddTraits(.isHeader)
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .padding(.leading, 8)
            .padding(.top, 52)
        }
    }

    private func confirm(_ date: Date) {
        model.tick()
        guard date > model.now else { return }
        guard let itemID else {
            model.chooseTime(date)
            close()
            return
        }
        saving = true
        error = nil
        Task {
            let done = await model.reschedule(itemID, to: date)
            saving = false
            if done { close() } else { error = "没能改时间，请再试一次。" }
        }
    }
}
