import AppKit
import SwiftUI

struct MainView: View {
    @ObservedObject var store: Store
    @ObservedObject var draft: CaptureDraft
    @ObservedObject var voice: VoiceCapture
    /// 打开或收起右栏书写页。
    let capture: () -> Void
    /// 打开浮窗，试一次在其他应用里的收录方式。
    let tryPanel: () -> Void
    let saveShortcut: (UInt32, UInt32, Bool) -> Void
    @State private var splitWidth: CGFloat = 352
    @State private var dragStart: CGFloat?
    @State private var showViewMenu = false
    @State private var showSyncPopover = false
    @State private var brandLeading: CGFloat = 92
    @State private var deleting: Entry?

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    indexPane
                        .frame(width: splitWidth)
                        .background(Palette.index)

                    Rectangle()
                        .fill(Palette.line.opacity(0.85))
                        .frame(width: 1)
                        .overlay {
                            Color.clear
                                .frame(width: 8)
                                .contentShape(Rectangle())
                                .cursor(.resizeLeftRight)
                                .gesture(
                                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                        .onChanged { value in
                                            if dragStart == nil { dragStart = splitWidth }
                                            splitWidth = min(430, max(300, (dragStart ?? splitWidth) + value.translation.width))
                                        }
                                        .onEnded { _ in dragStart = nil }
                                )
                        }

                    rightPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Palette.paper)
                }

                if let error = store.storageError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.rust)
                        Text(error).font(Palette.sans(12.5)).textSelection(.enabled)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Palette.selected)
                    .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
                }
            }
            .environment(\.cursorRectsSuspended, store.showSeekOverlay || store.showSettingsOverlay)

            VStack(spacing: 8) {
                if !store.showSeekOverlay, !store.showSettingsOverlay, let id = store.archivedUndo {
                    ArchivedToast {
                        store.undoArchive()
                        Task { await store.sync() }
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: id) {
                        try? await Task.sleep(for: .seconds(5))
                        if !Task.isCancelled && store.archivedUndo == id { store.archivedUndo = nil }
                    }
                }

                if store.storageError == nil, !store.showSeekOverlay, !store.showSettingsOverlay, let notice = store.notice {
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
                            .fill(Palette.elevated)
                            .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
                    )
                    .overlay(Capsule().strokeBorder(Palette.line, lineWidth: 1))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: notice) {
                        let delay: Duration = Store.isSavedNotice(notice) ? .seconds(2.2) : .seconds(3.6)
                        try? await Task.sleep(for: delay)
                        if !Task.isCancelled && store.notice == notice {
                            withAnimation(.easeOut(duration: 0.2)) { store.notice = nil }
                        }
                    }
                }
            }
            .padding(.bottom, 16)

            if store.showSeekOverlay {
                SeekOverlayView(store: store)
                    .environment(\.cursorRectsSuspended, false)
                    .transition(.opacity)
                    .zIndex(20)
            }

            if store.showSettingsOverlay {
                SettingsOverlayView(store: store, saveShortcut: saveShortcut)
                    .environment(\.cursorRectsSuspended, false)
                    .transition(.opacity)
                    .zIndex(30)
            }
        }
        .animation(.snappy(duration: 0.2), value: store.notice)
        .animation(.snappy(duration: 0.2), value: store.archivedUndo)
        .animation(.easeOut(duration: 0.16), value: store.showSeekOverlay)
        .animation(.easeOut(duration: 0.16), value: store.showSettingsOverlay)
        .frame(minWidth: 960, minHeight: 560)
        // 内容从窗口顶边开始，头部与系统红绿灯同处一行。
        .ignoresSafeArea(.container, edges: .top)
        .background(Palette.paper)
        .foregroundStyle(Palette.ink)
        .tint(Palette.green)
        .font(Palette.sans())
        .preferredColorScheme(store.library.settings.resolvedThemeMode.colorScheme)
        .onChange(of: store.library.settings.resolvedThemeMode) { _, mode in
            NSApp.appearance = mode.nsAppearance
        }
        .sheet(item: $store.excerptDraft) { item in ExcerptView(store: store, initial: item) }
        .background {
            ListArrowKeys { step in
                guard !store.composing, store.route != .review, !store.showSeekOverlay, !store.showSettingsOverlay
                else { return false }
                return store.moveSelection(step)
            }
        }
        .confirmationDialog("删除这条记录？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { entry in
            Button("删除记录", role: .destructive) { store.delete(entry); Task { await store.sync() } }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("记录将从收件箱和检索中移除。已同步到外部知识库的副本保留。") }
    }

    // MARK: - Right Pane

    @ViewBuilder
    private var rightPane: some View {
        if store.composing {
            CaptureView(store: store, voice: voice, draft: draft, page: true,
                        close: { store.endComposing() }, showInbox: {})
        } else if store.route == .review {
            ReviewView(store: store)
        } else if let entry = store.current {
            DetailView(store: store, entry: entry)
                .modifier(MarkReadAfterDisplay(store: store, id: entry.id))
                .id(entry.id)
        } else {
            emptyPane
        }
    }

    @ViewBuilder
    private var emptyPane: some View {
        if store.route == .bookmarks {
            EmptyStateView(title: "还没有书签", detail: "在记录上点书签图标，或在列表里右键选「添加书签」，之后都在这里。",
                           action: "返回收件箱", perform: { store.navigate(.inbox) })
        } else if store.route == .archive {
            EmptyStateView(title: "归档里还没有内容", detail: "读完、做完的记录可以归档到这里，之后仍能搜到。",
                           action: "返回收件箱", perform: { store.navigate(.inbox) })
        } else if store.entries.isEmpty {
            WelcomeView(store: store, start: startCapture)
        } else if let kind = store.filter {
            let copy = kind.emptyCopy
            EmptyStateView(kind: kind, title: copy.title, detail: copy.example, action: copy.action,
                           perform: { startCapture(kind) })
                .id(kind)
        } else {
            EmptyStateView(title: "收件箱清空了", detail: "处理过的内容都在归档里，随时可以找回。",
                           action: "再记一条", perform: { store.compose() },
                           secondary: ("查看归档", { store.navigate(.archive) }))
        }
    }

    private func startCapture(_ kind: Kind) {
        let blank = draft.text.isEmpty && draft.attachments.isEmpty && voice.audioId == nil
        draft.begin(kind, link: kind == .article && blank ? ClipboardLink.read() : nil, hasAudio: voice.audioId != nil)
        store.compose()
    }

    // MARK: - Left Index Pane (Sidebar-Free)

    private var indexPane: some View {
        VStack(spacing: 0) {
            windowSafeBar
            viewAndReviewRow
            seekTriggerRow
            if store.categoryScope != nil {
                bannerRow("收件箱和归档里的同类文章", back: "返回" + store.listTitle) { store.closeCategory() }
            } else if store.route == .archive {
                bannerRow("已归档记录仍可检索与继续对话")
            } else if store.route == .bookmarks {
                bannerRow("收件箱和归档里加过书签的记录")
            } else if !store.entries.isEmpty {
                kindTabsRow
            }

            entryList
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("条目")
    }

    /// 始终挂载：启动后才创建的滚动视图会被系统换回带灰底槽的滚动条。
    private var entryList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if store.route == .inbox && store.entries.isEmpty {
                        KindPreviewList().padding(.horizontal, -10).padding(.vertical, -8)
                    }
                    if store.route == .inbox, store.categoryScope == nil, let steps = store.starterSteps {
                        StarterStepsCard(
                            steps: steps, combo: store.hotKeyLabel, tryPanel: tryPanel,
                            setShortcut: { store.openSettingsOverlay(tab: .general) },
                            connect: { store.openSettingsOverlay(tab: .sync) },
                            dismiss: { withAnimation(.easeOut(duration: 0.16)) { store.dismissStarterSteps() } }
                        )
                        .padding(.horizontal, 4)
                        .padding(.top, 4)
                        .padding(.bottom, 8)
                    }
                    listRows
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .paperScrollbars()
            }
            .onChange(of: store.selection) { _, selection in
                if let selection { withAnimation(.easeOut(duration: 0.14)) { proxy.scrollTo(selection.uuidString) } }
            }
            // 整份列表换掉后，正在看的那篇可能不在可见范围
            .onChange(of: store.categoryScope) {
                if let selection = store.selection { proxy.scrollTo(selection.uuidString) }
            }
        }
    }

    /// 标题和行拍平在一个 `ForEach` 里：嵌套时记录换分组后，惰性列表会沿用旧的行内容。
    @ViewBuilder
    private var listRows: some View {
        let selected = store.composing || store.route == .review ? nil : store.current?.id
        ForEach(ListRow.make(store.listSections())) { row in
            switch row {
            case .header(let section):
                ListSectionHeader(section: section, expanded: isExpanded(section)) {
                    if case .todo(let group) = section.style { store.toggleTodoGroup(group) }
                }
            case .entry(let entry, let showsTime):
                EntryRow(store: store, entry: entry, isSelected: selected == entry.id,
                         showsTime: showsTime) { deleting = entry }
            case .more(let count):
                Button {
                    store.filter = .task
                    store.selectIfMissing()
                } label: {
                    Text("还有 \(count) 件")
                        .font(Palette.sans(11.5).weight(.medium))
                        .foregroundStyle(Palette.green)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointer()
            }
        }
    }

    private func isExpanded(_ section: ListSection) -> Bool {
        if case .todo(let group) = section.style { return store.expandedTodoGroups.contains(group) }
        return true
    }

    // Row 1: 窗口头部（52pt，与系统红绿灯同一中线）
    private var windowSafeBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 7) {
                BrandMark(size: 28, flips: store.captureCount)
                Text("拾页")
                    .font(Palette.title(20).weight(.bold))
                    .tracking(1)
                    .foregroundStyle(Palette.green)
                    .fixedSize()
            }
            .overlay(HeaderDragRegion(toolTip: "拾页 · Shiye"))

            Spacer(minLength: 8)

            WindowSyncUtility(
                state: store.syncState,
                compact: HeaderMetrics.isCompact(paneWidth: splitWidth),
                showPopover: $showSyncPopover,
                store: store
            )

            WindowIconButton(
                icon: "gearshape",
                active: store.showSettingsOverlay,
                helpText: "同步与设置 (⌘,)"
            ) {
                if store.showSettingsOverlay {
                    store.showSettingsOverlay = false
                } else {
                    store.openSettingsOverlay()
                }
            }
            .accessibilityLabel("同步与设置")
        }
        .padding(.leading, brandLeading)
        .padding(.trailing, 14)
        .frame(height: HeaderMetrics.height)
        .background(HeaderDragRegion())
        .background(TrafficLightReader(brandLeading: $brandLeading))
    }

    // Row 2: View Switcher (`收件箱 ▾ 11 条`) + `今日回顾` Bookmark Pill
    private var viewAndReviewRow: some View {
        HStack(alignment: .center, spacing: 8) {
            Button {
                showViewMenu.toggle()
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(viewTitle)
                        .font(Palette.title(17))
                        .foregroundStyle(Palette.green)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                    let total = store.visibleEntries.count
                    if total > 0 {
                        Text("\(total) 条")
                            .font(Palette.sans(12))
                            .foregroundStyle(Palette.muted)
                            .padding(.leading, 3)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointer()
            .popover(isPresented: $showViewMenu, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                viewSwitcherPopover
            }

            Spacer(minLength: 8)

            // 没有待看内容时不占位，仍可从左侧菜单进入。
            if store.reviewCount > 0 || store.route == .review {
                DailyReviewBookmarkButton(
                    count: store.reviewCount,
                    overdue: store.reviewDueCount > 0,
                    viewing: store.route == .review
                ) {
                    if store.route == .review {
                        store.navigate(.inbox)
                    } else {
                        store.navigate(.review)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
    }

    private var viewTitle: String { store.categoryScope?.name ?? store.listTitle }

    private var viewSwitcherPopover: some View {
        let inboxCount = store.entries.filter { !$0.archived }.count
        let archiveCount = store.entries.filter(\.archived).count
        let bookmarkCount = store.entries.count { $0.bookmarked == true }
        return VStack(alignment: .leading, spacing: 3) {
            ViewSwitcherRow(
                icon: "tray",
                title: "收件箱",
                trailing: "\(inboxCount) · ⌘1",
                selected: store.categoryScope == nil && store.route == .inbox,
                warm: false
            ) {
                showViewMenu = false
                store.navigate(.inbox)
            }
            ViewSwitcherRow(
                icon: "archivebox",
                title: "已归档",
                trailing: "\(archiveCount) · ⌘3",
                selected: store.categoryScope == nil && store.route == .archive,
                warm: false
            ) {
                showViewMenu = false
                store.navigate(.archive)
            }
            ViewSwitcherRow(
                icon: "bookmark",
                title: "书签",
                trailing: "\(bookmarkCount) · ⌘4",
                selected: store.categoryScope == nil && store.route == .bookmarks,
                warm: false
            ) {
                showViewMenu = false
                store.navigate(.bookmarks)
            }
            Rectangle()
                .fill(Palette.line.opacity(0.6))
                .frame(height: 1)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
            ViewSwitcherRow(
                icon: "clock.arrow.circlepath",
                title: "今日回顾",
                trailing: store.reviewCount > 0 ? "\(store.reviewCount) · ⌘2" : "已清 · ⌘2",
                selected: store.route == .review,
                warm: store.reviewDueCount > 0
            ) {
                showViewMenu = false
                store.navigate(.review)
            }
        }
        .padding(6)
        .frame(width: 210)
        .background(Palette.paper)
    }

    // Row 3: `索问` Paper Trigger Bar
    private var seekTriggerRow: some View {
        let compact = splitWidth < 330
        return HStack(spacing: 8) {
            SeekTriggerBar(compact: compact) {
                store.navigate(.search)
            }
            CaptureEntryButton(
                compact: compact,
                active: store.composing,
                hasDraft: !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !draft.attachments.isEmpty || voice.audioId != nil,
                action: capture
            )
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    // Row 4: Kind Filter Tabs
    private var kindTabsRow: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                indexTab(nil, label: "全部")
                ForEach([Kind.article, .idea, .task, .note], id: \.self) { kind in
                    indexTab(kind, label: kind.label)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 36)
            Rectangle()
                .fill(Palette.line.opacity(0.7))
                .frame(height: 1)
        }
    }

    private func bannerRow(_ text: String, back: String = "返回收件箱", perform: (() -> Void)? = nil) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(text)
                    .font(Palette.sans(11.5))
                    .foregroundStyle(Palette.muted)
                Spacer()
                Button(back) { if let perform { perform() } else { store.navigate(.inbox) } }
                    .buttonStyle(.plain)
                    .font(Palette.sans(11.5).weight(.medium))
                    .foregroundStyle(Palette.green)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .pointer()
            }
            .padding(.horizontal, 16)
            .frame(height: 36)
            Rectangle()
                .fill(Palette.line.opacity(0.7))
                .frame(height: 1)
        }
    }

    private func indexTab(_ kind: Kind?, label: String) -> some View {
        let selected = store.filter == kind
        return Button {
            store.filter = kind
            store.selectIfMissing()
        } label: {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack(spacing: 3.5) {
                    if let kind { KindGlyph(glyph: kind.glyph, color: Palette.kind(kind), size: 13) }
                    Text(label)
                        .font(Palette.sans(13).weight(selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Palette.green : Palette.muted)
                        .lineLimit(1)
                }
                .fixedSize()
                Spacer(minLength: 0)
                RoundedRectangle(cornerRadius: 1)
                    .fill(selected ? Palette.green : .clear)
                    .frame(width: 26, height: 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - 随手记入口（与索问同一行）

private struct CaptureEntryButton: View {
    /// 左栏较窄时只留加号。
    let compact: Bool
    let active: Bool
    let hasDraft: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                if !compact {
                    Text("随手记")
                        .font(Palette.sans(12.5).weight(.semibold))
                        .fixedSize()
                }
            }
            .foregroundStyle(active ? Palette.green : Palette.onGreen)
            .frame(width: compact ? 34 : 92, height: 34)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(active ? Palette.selected : hovered ? Palette.greenPressed : Palette.green)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(active ? Palette.green : .clear, lineWidth: 1)
            )
            .overlay(alignment: .topTrailing) {
                if hasDraft && !active {
                    Circle()
                        .fill(Palette.orange)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(Palette.index, lineWidth: 1.5))
                        .offset(x: 3, y: -3)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointer()
        .help(active ? "收起随手记 (Esc)" : hasDraft ? "继续写草稿 (⌘N)" : "随手记 (⌘N)")
        .accessibilityLabel(hasDraft && !active ? "随手记，有未发的草稿" : "随手记")
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("quick-capture")
    }
}

// MARK: - Seek Trigger Bar (`索问`)

private struct SeekTriggerBar: View {
    let compact: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(hovered ? Palette.green : Palette.muted)
                Text(compact ? "索问 · 搜旧页…" : "索问 · 搜旧页或提问…")
                    .font(Palette.sans(12.5))
                    .foregroundStyle(hovered ? Palette.ink : Palette.muted)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !compact {
                    Text("⌘F")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.muted)
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                        .background(Palette.elevated.opacity(0.9), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Palette.line, lineWidth: 1)
                        )
                }
            }
            .padding(.leading, 11)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(hovered ? Palette.sidebarHover.opacity(0.85) : Palette.sidebar.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(hovered ? Palette.line : Palette.line.opacity(0.75), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointer()
        .help("打开索问 (⌘F)")
    }
}

// MARK: - Daily Review Bookmark Pill (3 States)

private struct DailyReviewBookmarkButton: View {
    let count: Int
    /// 有到期待办才用橙色；只剩无日期、待确认或关联发现时用松绿。
    let overdue: Bool
    let viewing: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 11.5, weight: viewing || count > 0 ? .semibold : .medium))
                    .foregroundStyle(iconColor)
                Text("今日回顾")
                    .font(Palette.sans(12).weight(viewing ? .semibold : count > 0 ? .medium : .regular))
                    .foregroundStyle(textColor)
                if !viewing && count > 0 {
                    Text(count.formatted())
                        .font(Palette.sans(10.5).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.onGreen)
                        .frame(minWidth: 18, minHeight: 18)
                        .padding(.horizontal, count >= 10 ? 4 : 0)
                        .background(overdue ? Palette.badgeOrange : Palette.green, in: Capsule())
                }
            }
            .padding(.leading, 9)
            .padding(.trailing, !viewing && count > 0 ? 7 : 9)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(backgroundColor)
                    .shadow(color: viewing ? Color.black.opacity(0.06) : .clear, radius: 3, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointer()
        .help("今日回顾 (⌘2)")
    }

    private var iconColor: Color {
        if viewing { return Palette.green }
        if overdue { return Palette.rust }
        return hovered || count > 0 ? Palette.green : Palette.muted
    }

    private var textColor: Color {
        if viewing { return Palette.green }
        if overdue { return Palette.rust }
        return count > 0 ? Palette.green : hovered ? Palette.ink : Palette.muted
    }

    private var backgroundColor: Color {
        if viewing { return Palette.selected }
        if overdue { return Palette.warm }
        return hovered ? Palette.sidebar.opacity(0.7) : .clear
    }

    private var borderColor: Color {
        if viewing { return Palette.line }
        if overdue { return Palette.orange.opacity(0.28) }
        return count > 0 ? Palette.line : .clear
    }
}

// MARK: - Window-Top Sync Utility (6 States)

private struct WindowSyncUtility: View {
    let state: SyncState
    let compact: Bool
    @Binding var showPopover: Bool
    @ObservedObject var store: Store
    @State private var hovered = false

    var body: some View {
        Button {
            switch state {
            case .attention, .pending:
                store.openSettingsOverlay(tab: .sync, expandQueue: true)
            case .localOnly:
                store.openSettingsOverlay(tab: .sync, expandQueue: false)
            case .synced, .syncing:
                showPopover.toggle()
            }
        } label: {
            content
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointer()
        .help(helpLabel)
        .accessibilityLabel(accessibilityText)
        .popover(isPresented: $showPopover, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Circle().fill(Palette.green).frame(width: 7, height: 7)
                    Text(store.syncing ? "正在同步…" : "个人服务器已同步")
                        .font(Palette.sans(13).weight(.semibold))
                        .foregroundStyle(Palette.ink)
                }
                Text(store.library.settings.server)
                    .font(Palette.sans(11.5))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                if let last = store.library.settings.lastSync {
                    Text("上次同步 · \(displayDate(last))")
                        .font(Palette.sans(11.5))
                        .foregroundStyle(Palette.muted)
                }
                Rectangle().fill(Palette.line.opacity(0.6)).frame(height: 1)
                HStack(spacing: 8) {
                    ActionButton(title: store.syncing ? "同步中…" : "立即同步", icon: "arrow.clockwise", face: .solid) {
                        Task { await store.sync() }
                    }
                    .disabled(store.syncing)
                    ActionButton(title: "同步设置…", face: .line) {
                        showPopover = false
                        store.openSettingsOverlay(tab: .sync)
                    }
                }
            }
            .padding(14)
            .frame(width: 248)
            .background(Palette.paper)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .synced:
            ZStack {
                Circle().fill(Palette.dotHalo).frame(width: 15, height: 15)
                Circle().fill(Palette.green).frame(width: 7, height: 7)
            }
            .frame(width: 28, height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hovered || showPopover ? Palette.sidebarHover : .clear)
            )
            .contentShape(Rectangle())
        case .syncing:
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Palette.green)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(hovered ? Palette.sidebarHover : .clear)
                )
                .contentShape(Rectangle())
        case .pending(let count):
            HStack(spacing: 4) {
                Image(systemName: "icloud.and.arrow.up")
                    .font(.system(size: 11, weight: .semibold))
                Text(compact ? "\(count)" : "\(count) 待同步")
                    .font(Palette.sans(11).weight(.medium))
            }
            .foregroundStyle(Palette.green)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(Palette.selected, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.syncBorder, lineWidth: 1))
            .contentShape(Capsule())
        case .attention(let count):
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.rust)
                if !compact || count > 1 {
                    Text(compact ? "\(count)" : count > 1 ? "\(count) 项需处理" : "同步需处理")
                        .font(Palette.sans(11).weight(.semibold))
                        .foregroundStyle(Palette.rust)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(Palette.warm, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.rust.opacity(0.45), lineWidth: 1))
            .contentShape(Capsule())
        case .localOnly:
            HStack(spacing: 5) {
                Circle()
                    .strokeBorder(Palette.muted, lineWidth: 1.5)
                    .frame(width: 7, height: 7)
                Text("仅本机")
                    .font(Palette.sans(11))
                    .foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(Palette.sidebar, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.line, lineWidth: 1))
            .contentShape(Capsule())
        }
    }

    private var accessibilityText: String {
        switch state {
        case .pending(let c): "\(c) 待同步"
        case .attention(let c): c > 1 ? "\(c) 项需处理" : "同步需处理"
        case .localOnly: "仅本机，点击可连接服务器"
        default: helpLabel
        }
    }

    private var helpLabel: String {
        switch state {
        case .synced: "已同步 · 个人服务器"
        case .syncing: "正在同步…"
        case .pending(let c): "\(c) 项待同步，点击查看队列"
        case .attention(let c): "\(c > 1 ? "\(c) 项需处理" : "同步需处理")，点击查看并重试"
        case .localOnly: "内容都存在这台 Mac 上，点击可连接服务器"
        }
    }
}

private struct WindowIconButton: View {
    let icon: String
    let active: Bool
    let helpText: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(active || hovered ? Palette.green : Palette.muted)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(active ? Palette.selected : (hovered ? Palette.sidebarHover : .clear))
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointer()
        .help(helpText)
    }
}

private struct ViewSwitcherRow: View {
    let icon: String
    let title: String
    let trailing: String
    let selected: Bool
    let warm: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Palette.green : warm ? Palette.rust : Palette.muted)
                    .frame(width: 15)
                Text(title)
                    .font(Palette.sans(12.5).weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Palette.green : warm ? Palette.rust : Palette.ink)
                Spacer(minLength: 8)
                Text(trailing)
                    .font(Palette.sans(11))
                    .foregroundStyle(selected ? Palette.green : warm ? Palette.rust : Palette.muted)
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? Palette.selected : hovered ? Palette.parchment : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .pointer()
    }
}
