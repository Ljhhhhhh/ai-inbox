import AppKit
import SwiftUI

struct MainView: View {
    @ObservedObject var store: Store
    let capture: () -> Void
    let saveShortcut: (UInt32, UInt32, Bool) -> Void
    @State private var splitWidth: CGFloat = 302
    @State private var dragStart: CGFloat?

    var body: some View {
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
            if let feedback = store.storageError ?? store.notice {
                HStack {
                    Text(feedback).font(Palette.sans(13)).textSelection(.enabled)
                    Spacer()
                    ActionButton(title: "关闭", face: .quiet) { store.notice = nil }
                        .disabled(store.storageError != nil)
                }.padding(.horizontal, 16).background(Palette.selected)
            }
        }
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
            HStack(spacing: 6) {
                BrandMark()
                Text("拾 页").font(Palette.title(25))
                Rectangle().fill(Palette.orange).frame(width: 3, height: 3).offset(y: 6)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Palette.green)
            .padding(.top, 37).padding(.bottom, 20)
            Button(action: capture) {
                HStack {
                    Label("随手记", systemImage: "plus")
                    Spacer()
                    Text(GlobalShortcut.display(store.library.settings)).font(.system(size: 10))
                }
            }
            .buttonStyle(PaperStyle(face: .solid))
            .accessibilityIdentifier("quick-capture")
            Text("资料库").font(Palette.sans(11)).foregroundStyle(Palette.muted).padding(.top, 32).padding(.bottom, 8).padding(.leading, 8)
            nav(.inbox, count: store.entries.filter { !$0.archived }.count)
            nav(.review, count: store.reviewCount)
            nav(.search)
            nav(.archive, count: store.entries.filter(\.archived).count)
            Rectangle().fill(Palette.line).frame(height: 1).padding(.vertical, 24)
            Text("来源").font(Palette.sans(11)).foregroundStyle(Palette.muted).padding(.bottom, 8).padding(.leading, 8)
            nav(.links, count: store.entries.filter { !$0.archived && $0.sourceUrl != nil }.count)
            nav(.inputs, count: store.entries.filter { !$0.archived && $0.sourceUrl == nil }.count)
            Spacer()
            Button { store.navigate(.settings) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Label(syncLabel, systemImage: store.syncStatus == nil ? "cloud" : "exclamationmark.icloud")
                        .lineLimit(1)
                    Text(store.credentials == nil ? "个人服务器 · 未配对" : "个人服务器")
                        .font(Palette.sans(11)).foregroundStyle(Palette.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(PaperStyle(face: .row, selected: store.route == .settings))
        }
        .padding(.horizontal, 13).padding(.bottom, 18)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("资料库")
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
            HStack(spacing: 8) {
                Text(store.route.rawValue).font(Palette.title(21)).foregroundStyle(Palette.green)
                Spacer()
                ActionButton(title: "搜索", icon: "magnifyingglass", face: .quiet) { store.navigate(.search) }.labelStyle(.iconOnly)
                ActionButton(title: "随手记", icon: "square.and.pencil", face: .quiet, action: capture).labelStyle(.iconOnly)
            }.padding(.horizontal, 17).padding(.top, 16).padding(.bottom, 9)
            if store.route == .inbox {
                HStack {
                    indexTab(nil, label: "全部")
                    ForEach([Kind.article, .idea, .task, .note], id: \.self) { kind in indexTab(kind, label: kind.label) }
                }.padding(.horizontal, 17)
            }
            Rectangle().fill(Palette.line).frame(height: 1)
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

    private func row(_ entry: Entry) -> some View {
        VStack(spacing: 0) {
            Button { store.select(entry.id) } label: {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: entry.source == .voice ? "mic" : entry.kind.icon)
                        .foregroundStyle(entry.kind == .task ? Palette.orange : Palette.green)
                        .frame(width: 15).padding(.top, 3)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(entry.title).font(Palette.sans(14).weight(.semibold)).lineLimit(2)
                            Spacer(minLength: 3)
                            Text(entry.createdAt.formatted(.dateTime.hour().minute()))
                                .font(Palette.sans(10)).foregroundStyle(Palette.muted)
                        }
                        Text(entry.subtitle).font(Palette.sans(12)).lineLimit(1).foregroundStyle(Palette.muted)
                        Text(entry.source.label + "  ·  " + entry.statusLabel)
                            .font(Palette.sans(11).weight(.semibold))
                            .foregroundStyle(entry.reminder?.status == .proposed || entry.processingError != nil ? Palette.orange : Palette.green)
                    }
                }.padding(.vertical, 4)
            }
            .buttonStyle(PaperStyle(face: .row, selected: store.current?.id == entry.id))
            .accessibilityAddTraits(store.current?.id == entry.id ? .isSelected : [])
            if store.current?.id != entry.id { Rectangle().fill(Palette.line).frame(height: 1).padding(.horizontal, 8) }
        }
    }
}
