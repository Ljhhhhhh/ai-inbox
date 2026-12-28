import AppIntents
import SwiftUI
import WidgetKit

enum WidgetTap: String, AppEnum {
    case write, record, home

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "点一下"
    static let caseDisplayRepresentations: [WidgetTap: DisplayRepresentation] = [
        .write: "写字", .record: "录音", .home: "打开浮标",
    ]

    var action: WidgetAction {
        switch self {
        case .write: .write
        case .record: .record
        case .home: .home
        }
    }

    var label: String {
        switch self {
        case .write: "记一句"
        case .record: "录音"
        case .home: "打开浮标"
        }
    }
}

/// 小尺寸只有一个点击目标，让用户自己选它做什么。中尺寸按区域分开，用不到这一项。
struct FubiaoWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "浮标"
    static let description = IntentDescription("选小尺寸点一下做什么。中尺寸点海面、纸面和声波键各做各的。")

    @Parameter(title: "点一下", default: .write)
    var tap: WidgetTap
}

private struct Entry: TimelineEntry {
    let date: Date
    var tap = WidgetTap.write
}

private struct Provider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: Date()) }

    func snapshot(for configuration: FubiaoWidgetIntent, in context: Context) async -> Entry {
        Entry(date: Date(), tap: configuration.tap)
    }

    // 画面固定，不定时刷新。
    func timeline(for configuration: FubiaoWidgetIntent, in context: Context) async -> Timeline<Entry> {
        Timeline(entries: [Entry(date: Date(), tap: configuration.tap)], policy: .never)
    }
}

private struct FubiaoWidgetView: View {
    let entry: Entry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.colorScheme) private var scheme

    private var appID: String { Bundle.main.object(forInfoDictionaryKey: "FubiaoAppID") as? String ?? "" }

    var body: some View {
        let small = family == .systemSmall
        let face = WidgetFace(small: small, night: scheme == .dark, fullColor: renderingMode == .fullColor,
                              tap: entry.tap.action)
            .unredacted()
            .widgetAccentable(false)
        if small, entry.tap == .record {
            Button(intent: RecordFromWidgetIntent()) { face.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityLabel(entry.tap.label)
        } else if small {
            face
                .accessibilityElement()
                .accessibilityLabel(entry.tap.label)
                .widgetURL(entry.tap.action.url(appID: appID))
        } else {
            face
                .overlay { zones }
                .widgetURL(WidgetAction.home.url(appID: appID))
        }
    }

    /// 点海面打开、点纸面写字、点声波键直接开始录音。
    private var zones: some View {
        GeometryReader { proxy in
            let metrics = WidgetMetrics(size: proxy.size, small: false)
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    zone(.home, "打开浮标").frame(height: metrics.paperTop)
                    zone(.write, "记一句，或贴链接")
                }
                Button(intent: RecordFromWidgetIntent()) { Color.clear.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("录音")
                    .frame(width: metrics.keyFrame.width, height: metrics.keyFrame.height)
                    .offset(x: metrics.keyFrame.minX, y: metrics.keyFrame.minY)
            }
        }
    }

    private func zone(_ action: WidgetAction, _ label: String) -> some View {
        Link(destination: action.url(appID: appID)) {
            Color.clear.contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }
}

@main
struct FubiaoWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "Fubiao.Open", intent: FubiaoWidgetIntent.self, provider: Provider()) { entry in
            FubiaoWidgetView(entry: entry)
                .containerBackground(Tide.raised, for: .widget)
        }
        .configurationDisplayName("浮标")
        .description("记一句、录音或打开浮标。不显示任何记录。")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}
