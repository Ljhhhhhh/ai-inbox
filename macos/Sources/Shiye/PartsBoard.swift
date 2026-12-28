#if DEBUG
import AppKit
import SwiftUI

/// `SHIYE_BOARD=parts`：把共享控件的每个状态摆在一起，对照 `8-parts-motion.html`。
struct PartsBoard: View {
    @State private var seg = 0

    static func hosting() -> NSView {
        let view = NSHostingView(rootView: PartsBoard())
        view.sizingOptions = []
        return view
    }

    static let size = NSSize(width: 1280, height: 920)

    private let states: [(String, ControlState?, Bool)] =
        [("平时", nil, false), ("悬停", .hover, false), ("按下", .pressed, false), ("键盘焦点", .focus, false), ("不可用", nil, true)]

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            VStack(alignment: .leading, spacing: 14) {
                buttons
                misc
            }
            .frame(width: 520, alignment: .leading)
            VStack(alignment: .leading, spacing: 12) { surfaces }.frame(width: 340, alignment: .leading)
            VStack(alignment: .leading, spacing: 12) { floating }.frame(width: 340, alignment: .leading)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.paper)
        .foregroundStyle(Palette.ink)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.ui(14, .semibold)).foregroundStyle(Palette.teal)
    }

    private func matrix<V: View>(_ name: String, @ViewBuilder _ control: @escaping () -> V) -> some View {
        GridRow {
            Text(name).font(.ui(12)).foregroundStyle(Palette.sub)
            ForEach(states, id: \.0) { state in
                control().fixedSize().environment(\.controlPreview, state.1).disabled(state.2)
                    .frame(width: 82)
            }
        }
    }

    private var buttons: some View {
        Grid(alignment: .center, horizontalSpacing: 6, verticalSpacing: 8) {
            GridRow {
                Text("")
                ForEach(states, id: \.0) { Text($0.0).font(.ui(12)).foregroundStyle(Palette.sub).frame(width: 82) }
            }
            matrix("实心") { ActionButton(title: "完成", face: .solid) {} }
            matrix("浅绿") { ActionButton(title: "改时间") {} }
            matrix("文字") { ActionButton(title: "复制", face: .plain) {} }
            matrix("次要") { ActionButton(title: "不提醒了", face: .quiet) {} }
            matrix("危险") { ActionButton(title: "断开…", face: .danger) {} }
            matrix("实心危险") { ActionButton(title: "删除", face: .dangerSolid) {} }
            matrix("描边") { ActionButton(title: "保存…", face: .outlined) {} }
            matrix("海面上") { ActionButton(title: "改时间", face: .sky) {} }
            matrix("小号 28") { ActionButton(title: "撤销", icon: .undo, height: .small) {} }
            matrix("大号 36") { ActionButton(title: "收下", face: .solid, height: .large) {} }
            matrix("带键帽") {
                Button {} label: { HStack(spacing: 6) { Text("收下"); KeyCap("↩") } }
                    .buttonStyle(PaperStyle(face: .solid))
            }
            matrix("图标") { IconButton(icon: .mark, help: "书签") {} }
            matrix("开关关") { Toggle("", isOn: .constant(false)).toggleStyle(.paperSwitch) }
            matrix("开关开") { Toggle("", isOn: .constant(true)).toggleStyle(.paperSwitch) }
            matrix("标签") { Button("本周") {}.buttonStyle(ChipStyle()) }
            matrix("已选标签") { Button("本周") {}.buttonStyle(ChipStyle(selected: true)) }
            matrix("切换") { Button("阅读") {}.buttonStyle(TabStyle(selected: false)) }
            matrix("切换选中") { Button("最近收下") {}.buttonStyle(TabStyle(selected: true)) }
        }
    }

    @ViewBuilder
    private var misc: some View {
        HStack(spacing: 12) {
            Segmented(options: [(0, "原文"), (1, "提炼"), (2, "对话")], selection: $seg)
            IconButton(icon: .tray, help: "切换列表", dot: true) {}
            IconButton(icon: .gear, help: "设置", on: true) {}
            IconButton(icon: .search, help: "索问", sky: true) {}
            KeyCap("⌘N")
        }
        HStack(spacing: 8) {
            ForEach([Kind.article, .idea, .task, .note], id: \.self) { KindTile(kind: $0) }
            KindTile(kind: .task, due: true)
            KindTile(kind: .note, muted: true)
            KindTile(kind: .task, glyph: .done)
            KindTile(kind: .article, size: 44)
            KindTile(kind: .task, size: 44, due: true)
        }
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(20)), count: 18), spacing: 8) {
            ForEach(Icon.allCases, id: \.self) { LineIcon($0, size: 20) }
        }
        .foregroundStyle(Palette.teal)
    }

    @ViewBuilder
    private var surfaces: some View {
        title("卡片")
        ForEach([(CardTone.mint, "浅绿卡片"), (.field, "浅灰卡片"), (.warn, "需要留意"), (.err, "没有保存"), (.outlined, "描边卡片")],
                id: \.1) { tone, name in
            HStack {
                if tone == .warn || tone == .err {
                    FailureLabel(name)
                } else {
                    Text(name).font(.ui(13.5))
                }
                Spacer()
                ActionButton(title: "查看", height: .small) {}
            }
            .card(tone)
        }
        title("分组")
        VStack(spacing: 0) {
            HStack { Text("收下后帮我想想").font(.ui(13.5)); Spacer(); Toggle("", isOn: .constant(false)).toggleStyle(.paperSwitch) }
                .groupedRow(first: true)
            HStack { Text("全局快捷键").font(.ui(13.5)); Spacer(); KeyCap("⌥⌘Space") }.groupedRow()
            HStack { Text("同步").font(.ui(13.5)); Spacer(); ActionButton(title: "立即同步", height: .small) {} }.groupedRow()
        }
        .rowGroup()
        title("出错提示")
        FailureLabel("配对码应为 8 位", size: 12)
    }

    @ViewBuilder
    private var floating: some View {
        title("菜单")
        VStack(spacing: 0) {
            MenuRow(icon: .clock, title: "一小时后", key: "⌘1") {}
            MenuRow(icon: .moon, title: "今晚") {}.environment(\.controlPreview, .hover)
            MenuRow(icon: .cal, title: "另选时间") {}.disabled(true)
            MenuSeparator()
            MenuRow(icon: .trash, title: "删除", danger: true) {}
            MenuRow(icon: .trash, title: "删除（悬停）", danger: true) {}.environment(\.controlPreview, .hover)
        }
        .frame(width: 180)
        title("回执")
        Toast(message: "改到今晚 20:00", actionTitle: "撤销")
        Toast(message: "没有保存成功", error: true, actionTitle: "再试一次")
        title("气泡")
        Text("能不能让班长说一段话，自动整理出 12月26日 16:30 的交接清单？").chatBubble()
        title("字号")
        Text("页面标题 24").font(.ui(24, .semibold))
        Text("12月26日 16:30").font(.ui(44, .medium))
        Text("常规 15.5：12月26日 16:30，数字用系统字体。").font(.ui(15.5)).foregroundStyle(Palette.body)
        Text("中等 15.5：12月26日 16:30，数字用 Inter。").font(.ui(15.5, .medium)).foregroundStyle(Palette.body)
        Text("次要 12：2026-12-26 16:30").font(.ui(12)).foregroundStyle(Palette.sub)
    }
}
#endif
