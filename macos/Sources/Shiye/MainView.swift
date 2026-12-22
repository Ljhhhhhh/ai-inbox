import AppKit
import SwiftUI

struct MainView: View {
    @ObservedObject var store: Store
    let capture: () -> Void
    let saveShortcut: (UInt32, UInt32, Bool) -> Void
    @State private var splitWidth: CGFloat = 302
    @State private var dragStart: CGFloat?

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    sidebar.frame(width: 204).background(Palette.sidebar)
                    Rectangle().fill(Palette.line).frame(width: 1)
                    switch store.route {
                    case .review: ReviewView(store: store)
                    case .search: SearchView(store: store)
                    case .settings: SettingsView(store: store, saveShortcut: saveShortcut)
                    default:
                        index.frame(width: splitWidth).background(Palette.index)
                        Rectangle().fill(Palette.line).frame(width: 1)
                            .overlay { Color.clear.frame(width: 8).contentShape(Rectangle()).onHover { inside in
                                (inside ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
                            }.gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                .onChanged { value in
                                    if dragStart == nil { dragStart = splitWidth }
                                    splitWidth = min(400, max(235, (dragStart ?? splitWidth) + value.translation.width))
                                }.onEnded { _ in dragStart = nil })
                            }
                        if let entry = store.current {
                            DetailView(store: store, entry: entry).id(entry.id)
                        } else {
                            EmptyPanel(title: store.route == .archive ? "归档为空" : "这里还没有记录",
                                       detail: store.route == .archive ? "归档后仍可以搜索与继续对话。" : "用「随手记」收下一条链接、语音或文字。")
                        }
                    }
                }
                if let error = store.storageError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.orange)
                        Text(error).font(Palette.sans(12.5)).textSelection(.enabled)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Palette.selected)
                    .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
                }
            }

            if store.storageError == nil, let notice = store.notice {
                HStack(spacing: 10) {
                    Text(notice)
                        .font(Palette.sans(12.5))
                        .foregroundStyle(Palette.ink)
                        .textSelection(.enabled)
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) { store.notice = nil }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Palette.muted)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointer()
                    .accessibilityLabel("关闭提示")
                }
                .padding(.leading, 14)
                .padding(.trailing, 8)
                .padding(.vertical, 7)
                .background(
                    Capsule()
                        .fill(Palette.index)
                        .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
                )
                .overlay(Capsule().strokeBorder(Palette.line, lineWidth: 1))
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: notice) {
                    let delay: Duration = notice == "已存本机，等待同步。" ? .seconds(2.2) : .seconds(3.6)
                    try? await Task.sleep(for: delay)
                    if !Task.isCancelled && store.notice == notice {
                        withAnimation(.easeOut(duration: 0.2)) { store.notice = nil }
                    }
                }
            }
        }
        .animation(.snappy(duration: 0.2), value: store.notice)
        .frame(minWidth: 960, minHeight: 560)
        .background(Palette.paper)
        .foregroundStyle(Palette.ink)
        .tint(Palette.green)
        .font(Palette.sans())
        .preferredColorScheme(store.library.settings.resolvedThemeMode.colorScheme)
        .onChange(of: store.library.settings.resolvedThemeMode) { _, mode in
            NSApp.appearance = mode.nsAppearance
        }
        .sheet(item: $store.excerptDraft) { item in ExcerptView(store: store, initial: item) }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                BrandMark(size: 24)
                Text("拾 页")
                    .font(Palette.title(20))
                    .tracking(2)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Palette.green)
            .padding(.horizontal, 6)
            .padding(.top, 36)
            .padding(.bottom, 16)

            SidebarCaptureButton(
                shortcut: GlobalShortcut.display(store.library.settings),
                action: capture
            )
            .accessibilityIdentifier("quick-capture")

            VStack(alignment: .leading, spacing: 4) {
                nav(.inbox, count: store.entries.filter { !$0.archived }.count)
                nav(.review, count: store.reviewCount, warmBadge: true)
                nav(.search, shortcut: "⌘ F")
            }
            .padding(.top, 18)

            Spacer(minLength: 16)

            Rectangle()
                .fill(Palette.line.opacity(0.85))
                .frame(height: 1)
                .padding(.horizontal, 4)
                .padding(.bottom, 10)

            SidebarSyncDock(
                state: syncDockState,
                selected: store.route == .settings,
                action: { store.navigate(.settings) }
            )
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("导航")
    }

    private var syncDockState: SidebarSyncDock.State {
        if store.route == .settings {
            let sub: String
            if store.credentials == nil {
                sub = "个人服务器 · 未配对"
            } else if !store.library.failedIntents.isEmpty || store.syncStatus != nil {
                sub = "个人服务器 · 需处理"
            } else if !store.library.intents.isEmpty {
                sub = "个人服务器 · \(store.library.intents.count) 项待同步"
            } else if store.syncing {
                sub = "个人服务器 · 正在同步"
            } else {
                sub = "个人服务器 · 已同步"
            }
            return .selected(title: "同步与设置", subtitle: sub, paired: store.credentials != nil)
        }
        if !store.library.failedIntents.isEmpty {
            return .attention(title: "\(store.library.failedIntents.count) 项需处理", subtitle: "点击查看同步详情")
        }
        if store.syncStatus != nil {
            return .attention(title: "同步需处理", subtitle: "点击查看同步详情")
        }
        if !store.library.intents.isEmpty {
            return .pending(title: "\(store.library.intents.count) 项待同步", subtitle: "联网后自动同步")
        }
        if store.syncing {
            return .syncing(title: "正在同步…", subtitle: "个人服务器")
        }
        if store.credentials == nil {
            return .unpaired(title: "同步与设置", subtitle: "个人服务器 · 未配对")
        }
        return .synced(
            title: store.library.settings.lastSync == nil ? "同步与设置" : "已同步",
            subtitle: "个人服务器"
        )
    }

    private func nav(_ route: Store.Route, count: Int? = nil, warmBadge: Bool = false, shortcut: String? = nil) -> some View {
        SidebarNavButton(
            title: route.rawValue,
            icon: route.icon,
            count: count,
            warmBadge: warmBadge,
            shortcut: shortcut,
            selected: store.route == route,
            action: { store.navigate(route) }
        )
    }

    private var index: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(store.route.rawValue).font(Palette.title(21)).foregroundStyle(Palette.green)
                Spacer()
                let total = store.visibleEntries.count
                if total > 0 {
                    Text("\(total) 条")
                        .font(Palette.sans(11.5))
                        .foregroundStyle(Palette.muted)
                }
            }
            .padding(.horizontal, 17)
            .frame(height: 54)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 1) }

            if store.route == .inbox {
                HStack(spacing: 2) {
                    indexTab(nil, label: "全部")
                    ForEach([Kind.article, .idea, .task, .note], id: \.self) { kind in indexTab(kind, label: kind.label) }
                }
                .padding(.horizontal, 15)
                .padding(.top, 4)
                .overlay(alignment: .bottom) { Rectangle().fill(Palette.line.opacity(0.65)).frame(height: 1) }
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(store.visibleEntries) { entry in
                            row(entry).id(entry.id)
                        }
                    }.padding(.horizontal, 9).padding(.vertical, 8)
                }
                .onChange(of: store.selection) { _, selection in
                    if let selection { withAnimation(.easeOut(duration: 0.14)) { proxy.scrollTo(selection) } }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("条目")
    }

    private func indexTab(_ kind: Kind?, label: String) -> some View {
        Button {
            store.filter = kind
            store.selectIfMissing()
        } label: { Text(label).frame(maxWidth: .infinity) }
        .buttonStyle(PaperStyle(face: .tab, selected: store.filter == kind))
        .accessibilityAddTraits(store.filter == kind ? .isSelected : [])
    }

    private func statusColor(for entry: Entry) -> Color {
        let status = entry.statusLabel
        let needsAttention = status == "提取失败" || status == "待确认" || status == "已到期"
            || store.library.failedIntents.contains(where: { $0.entryId == entry.id })
        if needsAttention { return Palette.orange }
        if status == "讨论中" || status == "已确认时间" || status == "已完成" { return Palette.green }
        return Palette.muted
    }

    private func row(_ entry: Entry) -> some View {
        VStack(spacing: 0) {
            Button { store.select(entry.id) } label: {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: entry.source == .voice ? "mic" : entry.kind.icon)
                        .font(.system(size: 13))
                        .foregroundStyle(entry.kind == .task && entry.reminder?.status == .proposed ? Palette.orange : Palette.green)
                        .frame(width: 15).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .top, spacing: 6) {
                            Text(entry.displayTitle)
                                .font(Palette.sans(13.5).weight(.semibold))
                                .foregroundStyle(Palette.ink)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                            Text(entry.createdAt.formatted(.dateTime.hour().minute()))
                                .font(Palette.sans(10.5))
                                .foregroundStyle(Palette.muted)
                                .padding(.top, 2)
                        }
                        if let preview = entry.listPreview {
                            Text(preview)
                                .font(Palette.sans(12))
                                .lineLimit(1)
                                .foregroundStyle(Palette.muted)
                        }
                        HStack(spacing: 5) {
                            Text(entry.source.label)
                                .foregroundStyle(Palette.muted)
                            Text("·")
                                .foregroundStyle(Palette.muted.opacity(0.6))
                            Text(entry.statusLabel)
                                .fontWeight(statusColor(for: entry) == Palette.muted ? .regular : .medium)
                                .foregroundStyle(statusColor(for: entry))
                        }
                        .font(Palette.sans(11))
                    }
                }.padding(.vertical, 5)
            }
            .buttonStyle(PaperStyle(face: .row, selected: store.current?.id == entry.id))
            .accessibilityAddTraits(store.current?.id == entry.id ? .isSelected : [])
            if store.current?.id != entry.id { Rectangle().fill(Palette.line.opacity(0.75)).frame(height: 1).padding(.horizontal, 8) }
        }
    }
}

private struct SidebarCaptureButton: View {
    let shortcut: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .semibold))
                Text("随手记")
                    .font(Palette.sans(13.5).weight(.semibold))
                Spacer(minLength: 4)
                if !shortcut.isEmpty && shortcut != "未开启" {
                    Text(shortcut)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.onGreen.opacity(0.92))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Palette.onGreen.opacity(0.14))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Palette.onGreen.opacity(0.20), lineWidth: 1)
                        )
                }
            }
            .foregroundStyle(Palette.onGreen)
            .padding(.horizontal, 11)
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(hovered ? Palette.greenPressed : Palette.green)
                    .shadow(color: Color.black.opacity(0.10), radius: 5, y: 2)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointer()
    }
}

private struct SidebarNavButton: View {
    let title: String
    let icon: String
    let count: Int?
    let warmBadge: Bool
    let shortcut: String?
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                if selected {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Palette.orange)
                        .frame(width: 3, height: 16)
                        .padding(.leading, 4)
                        .padding(.trailing, 5)
                } else {
                    Spacer().frame(width: 12)
                }

                Image(systemName: icon)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected || hovered ? Palette.green : Palette.muted)
                    .frame(width: 16, alignment: .center)

                Text(title)
                    .font(Palette.sans(13.5).weight(selected ? .semibold : .medium))
                    .foregroundStyle(selected || hovered ? Palette.green : Palette.ink)
                    .lineLimit(1)
                    .padding(.leading, 8)

                Spacer(minLength: 6)

                if let count, count > 0 {
                    if warmBadge {
                        Text(count.formatted())
                            .font(Palette.sans(11).weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Palette.rust)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Palette.warm, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    } else if selected {
                        Text(count.formatted())
                            .font(Palette.sans(11).weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Palette.green)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Palette.selected, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    } else {
                        Text(count.formatted())
                            .font(Palette.sans(11.5))
                            .monospacedDigit()
                            .foregroundStyle(Palette.muted)
                    }
                } else if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(Palette.muted.opacity(0.72))
                }
            }
            .padding(.trailing, 10)
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Palette.elevated : (hovered ? Palette.sidebarHover : .clear))
                    .shadow(color: selected ? Color.black.opacity(0.06) : .clear, radius: 3, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(selected ? Palette.line : .clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointer()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SidebarSyncDock: View {
    enum State {
        case synced(title: String, subtitle: String)
        case syncing(title: String, subtitle: String)
        case pending(title: String, subtitle: String)
        case attention(title: String, subtitle: String)
        case unpaired(title: String, subtitle: String)
        case selected(title: String, subtitle: String, paired: Bool)
    }

    let state: State
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    private var titleText: String {
        switch state {
        case .synced(let t, _), .syncing(let t, _), .pending(let t, _),
             .attention(let t, _), .unpaired(let t, _), .selected(let t, _, _): t
        }
    }

    private var subtitleText: String {
        switch state {
        case .synced(_, let s), .syncing(_, let s), .pending(_, let s),
             .attention(_, let s), .unpaired(_, let s), .selected(_, let s, _): s
        }
    }

    private var fillColor: Color {
        switch state {
        case .selected: Palette.elevated
        case .attention, .pending: Palette.warm
        case .syncing: Palette.selected
        case .synced, .unpaired: hovered ? Palette.sidebarHover : Palette.sidebarDock
        }
    }

    private var borderColor: Color {
        switch state {
        case .selected: Palette.line
        case .attention: Palette.orange
        case .pending: Palette.warmBorder
        case .syncing: Palette.syncBorder
        case .synced, .unpaired: hovered ? Palette.line.opacity(0.75) : .clear
        }
    }

    private var titleColor: Color {
        switch state {
        case .selected, .syncing: Palette.green
        case .attention, .pending: Palette.rust
        case .synced, .unpaired: Palette.ink
        }
    }

    private var subtitleColor: Color {
        switch state {
        case .attention, .pending: Palette.rust.opacity(0.92)
        default: Palette.muted
        }
    }

    private var trailingIcon: String {
        if case .attention = state { return "chevron.right" }
        return "gearshape"
    }

    private var trailingColor: Color {
        switch state {
        case .selected, .syncing: Palette.green
        case .attention, .pending: Palette.rust
        case .synced, .unpaired: Palette.muted
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                if selected {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Palette.orange)
                        .frame(width: 3, height: 18)
                        .padding(.leading, 4)
                        .padding(.trailing, 5)
                } else {
                    Spacer().frame(width: 10)
                }

                leadingIndicator
                    .frame(width: 16, height: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text(titleText)
                        .font(Palette.sans(12.5).weight(isEmphasized ? .semibold : .medium))
                        .foregroundStyle(titleColor)
                        .lineLimit(1)
                    Text(subtitleText)
                        .font(Palette.sans(10.5))
                        .foregroundStyle(subtitleColor)
                        .lineLimit(1)
                }
                .padding(.leading, 8)

                Spacer(minLength: 6)

                Image(systemName: trailingIcon)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(trailingColor)
            }
            .padding(.trailing, 10)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(fillColor)
                    .shadow(color: selected ? Color.black.opacity(0.06) : .clear, radius: 3, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointer()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var isEmphasized: Bool {
        switch state {
        case .selected, .attention, .pending, .syncing: true
        case .synced, .unpaired: false
        }
    }

    @ViewBuilder
    private var leadingIndicator: some View {
        switch state {
        case .syncing:
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Palette.green)
        case .pending:
            Image(systemName: "icloud.and.arrow.up")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Palette.orange)
        case .attention:
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.orange)
        case .unpaired:
            ZStack {
                Circle().fill(Palette.line.opacity(0.55)).frame(width: 14, height: 14)
                Circle().fill(Palette.muted).frame(width: 6.5, height: 6.5)
            }
        case .synced:
            ZStack {
                Circle().fill(Palette.dotHalo).frame(width: 15, height: 15)
                Circle().fill(Palette.green).frame(width: 7, height: 7)
            }
        case .selected(_, _, let paired):
            ZStack {
                Circle().fill(paired ? Palette.dotHalo : Palette.line.opacity(0.55)).frame(width: 14, height: 14)
                Circle().fill(paired ? Palette.green : Palette.muted).frame(width: 6.5, height: 6.5)
            }
        }
    }
}
