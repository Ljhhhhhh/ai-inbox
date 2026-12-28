import AppKit
import SwiftUI

// MARK: - 滚动收起

/// 列表滚过的距离，只收到「收起完」为止，往下再滚不让整列重算。
@Observable
final class ScrollFold {
    private(set) var geometry = Fold(y: 0, sea: 0)
    @ObservationIgnored private weak var clip: NSClipView?
    @ObservationIgnored private var observation: NSObjectProtocol?
    @ObservationIgnored private let scrollStyle = PaperScrollStyle()
    @ObservationIgnored private var sea: CGFloat = 0
    @ObservationIgnored private var refreshPending = false
    @ObservationIgnored private var topScroll: Task<Void, Never>?
    @ObservationIgnored private var scrollMonitor: Any?

    func geometry(in sea: CGFloat) -> Fold {
        // 换海面高度时先沿用滚动区的当前位置，下一轮布局再更新快照。
        if geometry.sea != sea {
            return Fold(y: clip.map(Self.distanceFromTop) ?? 0, sea: sea)
        }
        return geometry
    }

    func follow(_ scroll: NSScrollView) {
        let clip = scroll.contentView
        if self.clip !== clip {
            detach()
            self.clip = clip
            clip.postsBoundsChangedNotifications = true
            observation = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                object: clip, queue: .main) { [weak self] _ in
                    self?.refreshLater()
                }
            refreshLater()
        }
        scrollStyle.attach(to: scroll)
    }

    func resize(sea: CGFloat) {
        guard self.sea != sea else { return }
        self.sea = sea
        refreshLater()
    }

    func setReduceMotion(_ reduceMotion: Bool) {
        scrollStyle.reduceMotion = reduceMotion
        if reduceMotion, topScroll != nil { scrollToEdge(bottom: false) }
    }

    /// 只给点击吸顶标题使用。远处用原生首行跳转，只布局落点附近。
    func returnToTop() {
        cancelReturnToTop()
        guard let clip, clip.documentView != nil else { return }
        let end = Self.topY(of: clip)
        let start = clip.bounds.minY
        guard !scrollStyle.reduceMotion, start > end, start - end <= Fold.returnDistance else {
            scrollToEdge(bottom: false)
            return
        }

        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown]) { [weak self, weak clip] event in
            if let scroll = clip?.enclosingScrollView, let window = scroll.window, event.window === window {
                let target: NSView? = event.type == .scrollWheel ? scroll : scroll.verticalScroller
                if let target, target.bounds.contains(target.convert(event.locationInWindow, from: nil)) {
                    self?.cancelReturnToTop()
                }
            }
            return event
        }

        let began = DispatchTime.now().uptimeNanoseconds
        var expected = start
        topScroll = Task { @MainActor [weak self, weak clip] in
            while !Task.isCancelled {
                guard let clip, clip.bounds.minY == expected else { break }
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - began) / 1_000_000_000
                let y = Fold.returnY(from: start, to: end, elapsed: elapsed)
                Self.scroll(clip, to: y)
                if elapsed >= Fold.returnDuration { break }
                expected = clip.bounds.minY
                try? await Task.sleep(for: .milliseconds(16))
            }
            if !Task.isCancelled { self?.cancelReturnToTop() }
        }
    }

    func cancelReturnToTop() {
        topScroll?.cancel()
        topScroll = nil
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
    }

    func scrollToEdge(bottom: Bool) {
        cancelReturnToTop()
        guard let clip, let document = clip.documentView else { return }
        if let table = document as? NSTableView, table.numberOfRows > 0 {
            // 行高是惰性计算的。先布局目标行，再用实际文档边界对齐。
            table.scrollRowToVisible(bottom ? table.numberOfRows - 1 : 0)
            table.layoutSubtreeIfNeeded()
        }
        Self.scroll(clip, to: bottom ? document.frame.maxY : Self.topY(of: clip))
    }

    private func refreshLater() {
        guard !refreshPending else { return }
        refreshPending = true
        // 同一轮布局只读一次最终的 bounds，AppKit 布局期间不改 SwiftUI 状态。
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshPending = false
            let next = Fold(y: self.clip.map(Self.distanceFromTop) ?? 0, sea: self.sea)
            if self.geometry != next { self.geometry = next }
        }
    }

    private static func distanceFromTop(_ clip: NSClipView) -> CGFloat {
        clip.bounds.minY - topY(of: clip)
    }

    private static func topY(of clip: NSClipView) -> CGFloat {
        // 原生 List 可以有顶端内边距，文档零点可能已经在可见区域下方。
        let top = clip.documentView?.frame.minY ?? 0
        let inset = clip.enclosingScrollView?.contentInsets.top ?? 0
        return top - inset
    }

    private static func scroll(_ clip: NSClipView, to y: CGFloat) {
        var bounds = clip.bounds
        bounds.origin.y = y
        let point = clip.constrainBoundsRect(bounds).origin
        guard point != clip.bounds.origin else { return }
        clip.scroll(to: point)
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    func revealRow(at index: Int, listCount: Int) -> Bool {
        guard let clip, let table = clip.documentView as? NSTableView else { return false }
        // 列表条目连续排列在工具行之后、输入条留白之前。
        let first = table.numberOfRows - listCount - 1
        guard first >= 2, index >= 0, index < listCount else { return false }
        let position = first + index
        let row = table.rect(ofRow: position)
        let visible = table.visibleRect
        let top = visible.minY + Fold.tabsHeight, bottom = visible.maxY - 72
        guard row.minY < top || row.maxY > bottom else { return true }
        if !row.intersects(visible) {
            let tail = table.rect(ofRow: table.numberOfRows - 1)
            if tail.maxY - row.minY < bottom - top {
                scrollToEdge(bottom: true)
            } else {
                table.scrollRowToVisible(position)
            }
            return false
        }
        Self.scroll(clip, to: clip.bounds.minY + (row.minY < top ? row.minY - top : row.maxY - bottom))
        return false
    }

    func detach() {
        cancelReturnToTop()
        if let observation { NotificationCenter.default.removeObserver(observation) }
        observation = nil
        clip = nil
        scrollStyle.detach()
    }

    deinit {
        if let observation { NotificationCenter.default.removeObserver(observation) }
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        topScroll?.cancel()
    }
}

/// 从列表本身定位原生滚动区，换尺寸时也不依赖任何一行是否已实现。
struct ListFoldProbe: NSViewRepresentable {
    let fold: ScrollFold

    func makeNSView(context: Context) -> ProbeView { ProbeView() }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.fold = fold
        view.attachLater()
    }

    static func dismantleNSView(_ view: ProbeView, coordinator: ()) {
        view.fold?.detach()
        view.fold = nil
    }

    private static func listScrollView(near view: NSView) -> NSScrollView? {
        func outlineScroll(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.documentView is NSOutlineView { return scroll }
            return view.subviews.lazy.compactMap(outlineScroll).first
        }
        var ancestor = view.superview
        while let container = ancestor {
            if let scroll = outlineScroll(in: container) { return scroll }
            ancestor = container.superview
        }
        return nil
    }

    final class ProbeView: NSView {
        weak var fold: ScrollFold?
        private var attachPending = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { fold?.detach() } else { attachLater() }
        }

        func attachLater() {
            guard !attachPending else { return }
            attachPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.attachPending = false
                guard let fold, window != nil, let scroll = ListFoldProbe.listScrollView(near: self),
                      let table = scroll.documentView as? NSOutlineView else { return }
                // 自动行高用这个值估算未布局的行，远距离跳转只需测量落点附近。
                if table.rowHeight < 52 { table.rowHeight = 52 }
                fold.follow(scroll)
            }
        }
    }
}

struct Fold: Equatable {
    static let barHeight: CGFloat = 52
    static let tabsHeight: CGFloat = 48
    static let returnDistance: CGFloat = 440
    static let returnDuration = 0.24

    let offset: CGFloat
    let progress: CGFloat
    let paperTop: CGFloat
    let sea: CGFloat

    init(y: CGFloat, sea: CGFloat) {
        self.sea = sea
        let travel = max(0, sea - Self.barHeight)
        offset = min(max(y, 0), travel)
        progress = travel > 0 ? offset / travel : 0
        paperTop = Self.barHeight + travel - offset
    }

    var seaTextOpacity: Double { 1 - Self.ramp(progress, from: 0, to: 0.6) }
    var paperRadius: CGFloat { 22 * Self.ramp(paperTop - Self.barHeight, from: 0, to: 40) }
    var barOpacity: Double { Self.ramp(progress, from: 0.72, to: 1) }
    var seaTextInteractive: Bool { seaTextOpacity >= 0.5 }
    var barInteractive: Bool { barOpacity >= 0.5 }
    var skyTools: Bool { progress <= 0.5 }

    private static func ramp(_ value: CGFloat, from: CGFloat, to: CGFloat) -> CGFloat {
        min(max((value - from) / (to - from), 0), 1)
    }

    static func returnY(from: CGFloat, to: CGFloat, elapsed: Double) -> CGFloat {
        let remaining = 1 - min(max(elapsed / returnDuration, 0), 1)
        return to + (from - to) * remaining * remaining * remaining
    }
}

/// 原生拖窗区域给吸顶标题让出命中范围，交给上方的 SwiftUI 按钮。
struct FoldingWindowDragRegion: NSViewRepresentable {
    let fold: ScrollFold
    let sea: CGFloat
    let split: CGFloat

    func makeNSView(context: Context) -> Region { Region() }

    func updateNSView(_ view: Region, context: Context) {
        view.titleIsInteractive = { fold.geometry(in: sea).barInteractive }
        view.titleFrame = CGRect(x: FoldedBar.leading, y: (Fold.barHeight - FoldedBar.titleHeight) / 2,
                                 width: split - FoldedBar.leading - FoldedBar.trailing, height: FoldedBar.titleHeight)
    }

    final class Region: NSView {
        private let dragView = HeaderDragRegion.DragView()
        var titleFrame = CGRect.zero
        var titleIsInteractive: () -> Bool = { false }
        override var isFlipped: Bool { true }

        init() {
            super.init(frame: .zero)
            addSubview(dragView)
            dragView.autoresizingMask = [.width, .height]
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let local = convert(point, from: superview)
            guard bounds.contains(local), !(titleFrame.contains(local) && titleIsInteractive()) else { return nil }
            return dragView
        }
    }
}

extension View {
    func paperListRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

/// 海面上的字随原生行上移，前 60% 淡出。
struct FoldingHeader<Content: View>: View {
    let fold: ScrollFold
    let sea: CGFloat
    let content: Content
    @Environment(\.cursorRectsSuspended) private var cursorsSuspended

    var body: some View {
        let geometry = fold.geometry(in: sea)
        content
            .opacity(geometry.seaTextOpacity)
            .offset(y: geometry.offset * 0.34)
            .allowsHitTesting(geometry.seaTextInteractive)
            .accessibilityHidden(!geometry.seaTextInteractive)
            .environment(\.cursorRectsSuspended, cursorsSuspended || !geometry.seaTextInteractive)
            .animation(nil, value: geometry)
    }
}

/// 浮标留在海上，热区只占还没有被纸面盖住的部分。
struct FoldingBuoyHandle: View {
    let buoy: BuoyDriver
    let fold: ScrollFold
    let sea: CGFloat
    let spot: SeaBuoy
    @Environment(\.cursorRectsSuspended) private var cursorsSuspended

    var body: some View {
        let geometry = fold.geometry(in: sea)
        let top = sea - spot.up - 0.45 * spot.height - 34
        let visible = min(68, max(0, geometry.paperTop - top))
        return BuoyHandle(driver: buoy)
            .frame(width: 60, height: visible)
            .cursor(buoy.grabbing ? .closedHand : .openHand)
            .offset(x: spot.x - 30, y: top + geometry.offset - Fold.barHeight)
            .allowsHitTesting(visible > 0)
            .accessibilityHidden(true)
            .environment(\.cursorRectsSuspended, cursorsSuspended || visible == 0)
            .animation(nil, value: geometry)
    }
}

/// 纸面底色：跟着列表往上走，快到顶时变直角。
struct FoldingPaper: View {
    let fold: ScrollFold
    let sea: CGFloat

    var body: some View {
        let geometry = fold.geometry(in: sea)
        let radius = geometry.paperRadius
        UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius, style: .continuous)
            .fill(Palette.paper)
            .padding(.top, geometry.paperTop)
            .overlay(alignment: .top) {
                Palette.paper.frame(height: Fold.barHeight).opacity(geometry.barOpacity)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .animation(nil, value: geometry)
    }
}

/// 筛选栏跟着海收起，停在顶栏下。它是列表的兄弟视图，读屏顺序不受行复用影响。
struct FoldingTabs: View {
    let store: Store
    let fold: ScrollFold
    let sea: CGFloat

    var body: some View {
        let geometry = fold.geometry(in: sea)
        let radius = geometry.paperRadius
        ListTabs(store: store)
            .background {
                UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius, style: .continuous)
                    .fill(Palette.paper)
            }
            .contentShape(Rectangle())
            .padding(.top, geometry.paperTop)
            .animation(nil, value: geometry)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("列表筛选")
            .accessibilitySortPriority(1)
    }
}

/// 收起后顶栏变成纸面，写最近一条提醒，点它回到顶上。
struct FoldedBar: View {
    static let titleHeight: CGFloat = 30
    static let leading: CGFloat = 84
    static let trailing: CGFloat = 124

    let fold: ScrollFold
    let sea: CGFloat
    let next: Entry?
    let width: CGFloat
    var body: some View {
        let geometry = fold.geometry(in: sea)
        // 左边让开红绿灯，右边让开工具。只有标题位于这层，空白仍可拖窗。
        let titleWidth = width - Self.leading - Self.trailing
        ZStack(alignment: .leading) {
            Text(title).font(.ui(13, .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                .opacity(geometry.barOpacity)
                .allowsHitTesting(false)
                .accessibilityRepresentation { EmptyView() }
            if geometry.barInteractive {
                FoldedTitleButton(title: title, action: fold.returnToTop)
                    .frame(width: titleWidth, height: Self.titleHeight)
                    .pointer()
            }
        }
        .frame(width: titleWidth, height: Self.titleHeight, alignment: .leading)
        .frame(height: Fold.barHeight)
        .offset(x: Self.leading)
        .animation(nil, value: geometry)
    }

    private var title: String {
        guard let next, let date = next.reminder?.date else { return "浮标" }
        return TodoTime.format(date, "HH:mm", TodoTime.calendar(TimeZone.current.identifier)) + " " + next.displayTitle
    }
}

/// 顶栏同时有 AppKit 拖窗视图，标题的点击也由 AppKit 接收。
struct FoldedTitleButton: NSViewRepresentable {
    let title: String
    let action: () -> Void

    func makeNSView(context: Context) -> TitleButton {
        let button = TitleButton()
        button.isBordered = false
        button.target = button
        button.action = #selector(TitleButton.activate)
        button.toolTip = "回到顶部"
        button.setAccessibilityIdentifier("home-fold-title")
        return button
    }

    func updateNSView(_ button: TitleButton, context: Context) {
        button.title = title
        button.setAccessibilityLabel(title)
        button.onClick = action
    }

    final class TitleButton: NSButton {
        var onClick: (() -> Void)?
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func draw(_ dirtyRect: NSRect) {} // 字色和淡入由同位置的 SwiftUI 标题绘制。
        @objc func activate() { onClick?() }
    }
}

// MARK: - 工具：同步、索问、设置

struct WindowTools: View {
    @ObservedObject var store: Store
    let fold: ScrollFold
    let sea: CGFloat
    let compact: Bool
    @State private var showSync = false

    var body: some View {
        let sky = fold.geometry(in: sea).skyTools
        HStack(spacing: 2) {
            // 收起后顶栏要放提醒标题，同步只留图标和数字
            syncButton(sky: sky, compact: compact || !sky)
            IconButton(icon: .search, help: "索问 (⌘F)", on: store.showSeekOverlay, sky: sky) { store.navigate(.search) }
            IconButton(icon: .gear, help: "同步与设置 (⌘,)", on: store.showSettingsOverlay, sky: sky) {
                if store.showSettingsOverlay { store.showSettingsOverlay = false } else { store.openSettingsOverlay() }
            }
        }
    }

    private var badge: SyncBadge {
        let failed = store.library.failedIntents.count
        let waiting = Set(store.library.intents.map(\.entryId)).count
        return .make(store.syncState, failed: failed, waiting: waiting)
    }

    private func syncButton(sky: Bool, compact: Bool) -> some View {
        let badge = badge
        let tone: Color = if case .attention = badge { Palette.rust } else { sky ? Palette.skyTeal : Palette.teal }
        return Group {
            if let label = badge.label(compact: compact) {
                Button { showSync.toggle() } label: {
                    HStack(spacing: 5) {
                        LineIcon(badge.icon, size: 15, weight: 2)
                        Text(label).font(.ui(12, .semibold)).fixedSize()
                    }
                    .foregroundStyle(tone)
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(Palette.raised.opacity(0.88), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .pointer()
                .help(badge.help)
                .accessibilityLabel(badge.help)
            } else {
                IconButton(icon: badge.icon, help: badge.help, sky: sky) { showSync.toggle() }
            }
        }
        .popover(isPresented: $showSync, arrowEdge: .bottom) { popover(badge) }
    }

    private func popover(_ badge: SyncBadge) -> some View {
        let title: String
        var detail: String?
        var primary: (String, () -> Void) = ("现在同步", { Task { await store.sync() } })
        var secondary: (String, () -> Void) = ("同步设置", { showSync = false; store.openSettingsOverlay(tab: .sync) })
        let queue = { showSync = false; store.openSettingsOverlay(tab: .sync, expandQueue: true) }
        switch badge {
        case .synced:
            let accountEmail = store.accountInfo?.email?.trimmingCharacters(in: .whitespacesAndNewlines)
            if store.library.settings.accountId != nil {
                title = (accountEmail?.isEmpty == false) ? "已登录 \(accountEmail!)" : "已登录账号"
                secondary = ("账号与设置", { showSync = false; store.openSettingsOverlay(tab: .sync) })
            } else {
                title = "已和你的服务器同步"
            }
            detail = store.library.settings.lastSync.map { "上次同步 " + displayDate($0) }
        case .syncing:
            title = "正在同步"
        case .waiting(let count):
            title = "\(count) 条待同步"
            detail = store.syncStatus ?? "现在连不上服务器，内容都在这台 Mac"
            primary = ("再连一次", { Task { await store.sync() } })
            secondary = ("看看是哪些", queue)
        case .attention:
            title = "有内容要处理"
            detail = store.syncStatus ?? "有改动没有传到服务器"
            primary = ("看看是哪些", queue)
        case .localOnly:
            title = "内容只在这台 Mac"
            detail = "不连服务器也能一直用"
            primary = ("连接服务器", { showSync = false; store.openSettingsOverlay(tab: .sync) })
            secondary = ("", {})
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.ui(13, .semibold)).foregroundStyle(Palette.ink)
            if let detail {
                Text(detail).font(.ui(12)).foregroundStyle(Palette.sub).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                ActionButton(title: primary.0, face: .mint, height: .small, action: primary.1)
                if !secondary.0.isEmpty {
                    ActionButton(title: secondary.0, face: .quiet, height: .small, action: secondary.1)
                }
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: 264, alignment: .leading)
        .background(Palette.raised)
    }
}

// MARK: - 标签行和返回行

struct ListTabs: View {
    @ObservedObject var store: Store
    @State private var showMenu = false

    private var back: (title: String, label: String)? {
        if let scope = store.categoryScope { return (scope.name, "返回" + store.listTitle) }
        switch store.route {
        case .archive: return ("已归档", "返回收件箱")
        case .bookmarks: return ("书签", "返回收件箱")
        default: return nil
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            if let back {
                Button {
                    if store.categoryScope != nil { store.closeCategory() } else { store.navigate(.inbox) }
                } label: {
                    HStack(spacing: 2) {
                        LineIcon(.left, size: 16, weight: 2)
                        KeyCap("Esc")
                    }
                    .foregroundStyle(Palette.teal)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointer()
                .help(back.label + " (Esc)")
                .accessibilityLabel(back.label)
                Text(back.title).font(.ui(14, .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                    .padding(.leading, 10)
                Text("\(store.visibleEntries.count) 条").font(.ui(12)).foregroundStyle(Palette.sub).fixedSize()
                    .padding(.leading, 8)
                Spacer(minLength: 8)
            } else {
                tabs
                Spacer(minLength: 4)
            }
            IconButton(icon: .tray, help: "收件箱、今日回顾、书签、已归档",
                       dot: store.reviewCount > 0) { showMenu.toggle() }
                .popover(isPresented: $showMenu, arrowEdge: .bottom) { menu }
        }
        .padding(.leading, 20)
        .padding(.trailing, 10)
        .frame(height: Fold.tabsHeight)
    }

    private var tabs: some View {
        let waiting = store.entries.contains { !$0.archived && $0.kind == .task && TodoGroup.of($0, now: Date()) == .proposed }
        return HStack(spacing: 16) {
            ForEach([Kind?.none, .article, .idea, .task, .note], id: \.self) { kind in
                let selected = store.filter == kind
                Button(kind?.label ?? "最近收下") {
                    store.filter = kind
                    store.selectIfMissing()
                }
                .buttonStyle(TabStyle(selected: selected))
                .fixedSize()
                .overlay(alignment: .topTrailing) {
                    if kind == .task && waiting {
                        Circle().fill(Palette.dueInk).frame(width: 6, height: 6).offset(x: 6, y: 6)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityValue(kind == .task && waiting ? "有待确认的提醒" : "")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private var menu: some View {
        VStack(spacing: 0) {
            MenuRow(icon: .tray, title: "收件箱", key: "⌘1", selected: store.route == .inbox) { go(.inbox) }
            MenuRow(icon: .review, title: "今日回顾",
                    key: store.reviewCount > 0 ? "\(store.reviewCount) 件  ⌘2" : "⌘2",
                    selected: store.route == .review) { go(.review) }
            MenuRow(icon: .mark, title: "书签", key: "⌘4", selected: store.route == .bookmarks) { go(.bookmarks) }
            MenuRow(icon: .archive, title: "已归档", key: "⌘3", selected: store.route == .archive) { go(.archive) }
        }
        .padding(6)
        .frame(width: 220)
        .background(Palette.raised)
    }

    private func go(_ route: Store.Route) {
        showMenu = false
        store.navigate(route)
    }
}

// MARK: - 底部输入条

struct InputBar: View {
    let draft: String
    let capture: () -> Void
    let record: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: capture) {
                HStack(spacing: 10) {
                    LineIcon(.plus, size: 17, weight: 2).foregroundStyle(Palette.teal)
                    Text(draft.isEmpty ? "记一句，或贴链接" : draft)
                        .font(.ui(13.5))
                        .foregroundStyle(draft.isEmpty ? Palette.sub : Palette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if draft.isEmpty {
                        KeyCap("⌘N")
                    } else {
                        Text("草稿").font(.ui(12, .semibold)).foregroundStyle(Palette.teal).fixedSize()
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, 10)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointer()
            .help(draft.isEmpty ? "随手记 (⌘N)" : "继续写草稿 (⌘N)")
            .accessibilityLabel(draft.isEmpty ? "随手记" : "随手记，有未发的草稿")
            .accessibilityIdentifier("quick-capture")
            Button(action: record) {
                LineIcon(.wave, size: 18, weight: 2)
                    .foregroundStyle(Palette.teal)
                    .frame(width: 42, height: 34)
                    .background(Palette.mint, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .pointer()
            .help("开始录音")
            .accessibilityLabel("开始录音")
            .padding(.trailing, 5)
        }
        .frame(height: 44)
        .background(Capsule().fill(Palette.raised).shadow(color: Palette.shadow, radius: 9, y: 6))
        .overlay(Capsule().strokeBorder(Palette.stroke, lineWidth: 1).allowsHitTesting(false))
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
        .background(alignment: .bottom) {
            LinearGradient(colors: [Palette.paper.opacity(0), Palette.paper], startPoint: .top, endPoint: .center)
                .frame(height: 86)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - 本机写不进去

/// 写盘失败时钉在列表顶上，问题还在就不能关。
struct SaveFailureCard: View {
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            LineIcon(.warn, size: 18, weight: 2).foregroundStyle(Palette.rust)
            VStack(alignment: .leading, spacing: 3) {
                Text("本机暂时存不进去").font(.ui(13.5, .semibold)).foregroundStyle(Palette.ink)
                Text(message).font(.ui(12)).foregroundStyle(Palette.sub).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Palette.err, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 空列表

struct ListEmptyState: View {
    var kind: Kind?
    var icon: Icon = .tray
    let title: String
    let detail: String
    let action: String
    let perform: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let kind {
                    KindTile(kind: kind, size: 44)
                } else {
                    LineIcon(icon, size: 22)
                        .foregroundStyle(Palette.teal)
                        .frame(width: 44, height: 44)
                        .background(Palette.mint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .accessibilityHidden(true)
            Text(title).font(.ui(15, .semibold)).foregroundStyle(Palette.ink).padding(.top, 12)
            Text(detail).font(.ui(12.5)).foregroundStyle(Palette.sub).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            ActionButton(title: action, face: .mint, height: .small, action: perform)
                .padding(.top, 14)
        }
        .padding(.horizontal, 24)
        .padding(.top, 36)
        .frame(maxWidth: .infinity)
    }
}
