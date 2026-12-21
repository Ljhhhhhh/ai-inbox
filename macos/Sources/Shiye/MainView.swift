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
                    sidebar.frame(width: 184).background(Palette.sidebar)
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
            HStack(spacing: 7) {
                BrandMark(size: 28)
                Text("拾 页").font(Palette.title(24))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Palette.green)
            .padding(.top, 36).padding(.bottom, 20)
            Button(action: capture) {
                HStack {
                    Label("随手记", systemImage: "plus")
                    Spacer()
                    Text(GlobalShortcut.display(store.library.settings)).font(.system(size: 10))
                }
            }
            .buttonStyle(PaperStyle(face: .solid))
            .accessibilityIdentifier("quick-capture")
            Text("资料库").font(Palette.sans(11)).foregroundStyle(Palette.muted).padding(.top, 28).padding(.bottom, 8).padding(.leading, 8)
            nav(.inbox, count: store.entries.filter { !$0.archived }.count)
            nav(.review, count: store.reviewCount)
            nav(.search)
            nav(.archive, count: store.entries.filter(\.archived).count)
            Rectangle().fill(Palette.line).frame(height: 1).padding(.vertical, 22)
            Text("来源").font(Palette.sans(11)).foregroundStyle(Palette.muted).padding(.bottom, 8).padding(.leading, 8)
            nav(.links, count: store.entries.filter { !$0.archived && $0.sourceUrl != nil }.count)
            nav(.inputs, count: store.entries.filter { !$0.archived && $0.sourceUrl == nil }.count)
            Spacer()
            Button { store.navigate(.settings) } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label(syncLabel, systemImage: syncIcon)
                            .lineLimit(1)
                        Text(store.credentials == nil ? "个人服务器 · 未配对" : "个人服务器")
                            .font(Palette.sans(11)).foregroundStyle(Palette.muted)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "gearshape")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted.opacity(0.7))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(PaperStyle(face: .row, selected: store.route == .settings))
        }
        .padding(.horizontal, 13).padding(.bottom, 18)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("资料库")
    }

    private var syncIcon: String {
        if store.syncing { return "arrow.triangle.2.circlepath" }
        if !store.library.failedIntents.isEmpty || store.syncStatus != nil { return "exclamationmark.icloud" }
        if !store.library.intents.isEmpty { return "icloud.and.arrow.up" }
        return "cloud"
    }

    private var syncLabel: String {
        if store.syncing { return "正在同步" }
        if !store.library.failedIntents.isEmpty { return "\(store.library.failedIntents.count) 项需处理" }
        if !store.library.intents.isEmpty { return "\(store.library.intents.count) 项待同步" }
        return store.library.settings.lastSync == nil ? "同步与设置" : store.syncStatus == nil ? "已同步" : "同步需处理"
    }

    private func nav(_ route: Store.Route, count: Int? = nil) -> some View {
        Button { store.navigate(route) } label: {
            HStack {
                Label(route.rawValue, systemImage: route.icon)
                Spacer()
                if let count, count > 0 { Text(count.formatted()).font(Palette.sans(11)).foregroundStyle(Palette.muted) }
            }
        }
        .buttonStyle(PaperStyle(face: .row, selected: store.route == route))
        .accessibilityAddTraits(store.route == route ? .isSelected : [])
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
                            Text(entry.title)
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
