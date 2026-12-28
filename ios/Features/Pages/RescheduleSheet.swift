import SwiftUI

/// 改时间：几个快捷项、选别的时间、不提醒。存上了才收起。
struct RescheduleSheet: View {
    let model: HomeModel
    let id: UUID
    let pickOther: () -> Void
    let close: () -> Void
    @State private var error: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let dates = model.dates
        let item = model.item(id)
        let busy = model.busy.contains(id)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("改时间").tideFont(20, .semibold).foregroundStyle(Tide.ink).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(action: close) {
                        TideIcon(.close, size: 18).foregroundStyle(Tide.sub).frame(width: 48, height: 48)
                    }
                    .buttonStyle(TidePressStyle(shape: AnyShape(Circle())))
                    .accessibilityLabel("关闭")
                }
                if let item {
                    Text(HomeList.title(of: item)).tideFont(14).foregroundStyle(Tide.sub).lineLimit(2)
                }
                if let error {
                    Text(error).tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
                }
                TideGroup {
                    ForEach(Array(dates.rescheduleChoices().enumerated()), id: \.offset) { index, choice in
                        TideRow(title: choice.label, divider: index > 0, enabled: !busy, action: { apply(choice.date) }) {
                            Text(dates.headline(choice.date)).tideFont(14)
                        }
                    }
                    TideRow(title: "选别的时间", divider: true, enabled: !busy, action: pickOther) {
                        TideIcon(.clock, size: 16)
                    }
                    .accessibilityIdentifier("reschedule.other")
                }
                if item?.reminderAt != nil {
                    TideGroup {
                        TideRow(title: "不提醒了", enabled: !busy, action: { apply(nil) }) {
                            TideIcon(.close, size: 16)
                        }
                    }
                }
            }
            .padding(.horizontal, Tide.pageMargin)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .background(Tide.paper.ignoresSafeArea())
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(Tide.paperRadius)
    }

    private func apply(_ date: Date?) {
        Task {
            if await model.reschedule(id, to: date) {
                close()
            } else {
                error = "没能改时间，请再试一次。"
            }
        }
    }
}
