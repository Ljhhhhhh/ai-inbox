import AppKit
import SwiftUI

struct MainView: View {
    @ObservedObject var session: AccountSession
    @ObservedObject var store: Store
    @ObservedObject var draft: CaptureDraft
    @ObservedObject var voice: VoiceCapture
    /// 打开或收起右栏书写页。
    let capture: () -> Void
    /// 打开浮窗，试一次在其他应用里的收录方式。
    let tryPanel: () -> Void
    let saveShortcut: (UInt32, UInt32, Bool) -> Void
    /// 拖过分隔线后的宽度；没拖过按窗口宽度取默认。
    @State private var userSplit: CGFloat?
    @State private var dragStart: CGFloat?
    @GestureState private var draggingSplit = false
    @State private var deleting: Entry?
    @State private var retiming: Entry?
    @State private var buoy = BuoyDriver()
    @State private var fold = ScrollFold()
    @State private var boatHere = false
    @State private var flight: Flight?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let space = "shiye.window"

    var body: some View {
        GeometryReader { geometry in
            TimelineView(.periodic(from: .now, by: 20)) { context in
                let now = max(context.date, Date())
                let head = SeaPlan.head(store.entries, finished: store.finishedReceipt, now: now)
                let list = ListRow.make(store.listSections())
                HomeSplitLayout(width: userSplit ?? HomeSplit.standard(in: geometry.size.width)) { split in
                    window(size: geometry.size, split: split, head: head, list: list, now: now)
                }
            }
        }
        .coordinateSpace(name: Self.space)
        .frame(minWidth: 960, minHeight: 560)
        // 内容从窗口顶边开始，头部与系统红绿灯同处一行。
        .ignoresSafeArea(.container, edges: .top)
        .background(Palette.paper)
        .foregroundStyle(Palette.ink)
        .tint(Palette.teal)
        .font(.ui(15))
        .preferredColorScheme(store.library.settings.resolvedThemeMode.colorScheme)
        .onChange(of: store.library.settings.resolvedThemeMode) { _, mode in
            NSApp.appearance = mode.nsAppearance
        }
        .sheet(item: $store.excerptDraft) { item in ExcerptView(store: store, initial: item) }
        .sheet(item: $retiming) { entry in
            ReminderPickerSheet(title: entry.displayTitle, existing: entry.reminder?.date, confirm: { date in
                retiming = nil
                reminder(entry, .scheduled, date)
            }, remove: entry.reminder?.date == nil ? nil : {
                retiming = nil
                reminder(entry, .undated, nil)
            })
        }
        .background { ListArrowKeys(move: move, escape: escape) }
        .confirmationDialog("删除这条记录？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { entry in
            Button("删除记录", role: .destructive) { store.delete(entry); Task { await store.sync() } }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("记录将从收件箱和检索中移除。已同步到外部知识库的副本保留。") }
        .onAppear {
            buoy.nudge(1, strength: 0.9)
        }
        // 浮标的反应只跟着已经写进本机的事。
        .onChange(of: store.captureCount) { captured() }
        .onChange(of: store.composing) { if store.composing { flight = nil } }
        .onChange(of: reduceMotion) { if reduceMotion { flight = nil } }
        .onChange(of: store.saveFailure) { if store.saveFailure != nil { store.captureOrigin = nil } }
        .task(id: flight?.id) {
            guard let flight else { return }
            await flight.play(isCurrent: {
                self.flight?.id == flight.id && store.captureCount == flight.captureCount && !store.composing && !reduceMotion
            }, dip: { buoy.dip(side: 1) }, finish: { self.flight = nil })
        }
        .onChange(of: store.reminderReceipt?.id) { _, id in
            guard id != nil, let receipt = store.reminderReceipt else { return }
            if receipt.completed { buoy.done() } else { buoy.nudge(1, strength: 0.5) }
        }
    }

    // MARK: - 一片海，两张纸

    private func window(size: CGSize, split: CGFloat, head: SeaHead, list: [ListRow], now: Date) -> some View {
        let height = SeaPlan.height(head, window: size.height)
        let next: Entry? = if case .due(let first, _, _) = head { first } else { nil }
        let page = rightPage(width: size.width - split, split: split, height: height, head: head)
        let motion = reduceMotion ? nil : Paper.motion
        let config = SeaConfig(
            width: size.width, height: height, scale: SeaPlan.scale(height: height), anchor: split,
            night: colorScheme == .dark ? 1 : 0, sunDrop: head == .done ? SeaConfig.sunSet : 0,
            lampOn: head == .done, boat: boatHere ? size.width - 130 : nil,
            buoy: SeaPlan.buoy(height: height, anchor: split))

        return ZStack(alignment: .topLeading) {
            SeaBackdrop(config: config, driver: buoy, height: height)
                .animation(motion, value: height)
                .background(alignment: .top) {
                    FoldingWindowDragRegion(fold: fold, sea: height, split: split)
                        .frame(height: height)
                        .accessibilityHidden(true)
                }

            Group {
                rightColumn(page, width: size.width - split, height: size.height, sea: height)
                    .offset(x: split)
                    .animation(motion, value: page.up)
                    .animation(motion, value: height)

                leftColumn(split: split, size: size, sea: height, head: head, next: next, list: list, now: now)

                divider(split: split, height: size.height)

                WindowTools(store: store, fold: fold, sea: height, compact: HeaderMetrics.isCompact(paneWidth: split))
                    .frame(width: split - 8, height: Fold.barHeight, alignment: .trailing)

                FoldedBar(fold: fold, sea: height, next: next, width: split)
            }
            // 浮层盖住时读屏也不该走到下面
            .accessibilityHidden(store.showSeekOverlay || store.showSettingsOverlay || session.pendingDefaultImport != nil)

            if !reduceMotion, let flight { FlightDot(flight: flight).id(flight.id) }

            receipts(head: head)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)

            if store.showSeekOverlay {
                SeekOverlayView(store: store)
                    .environment(\.cursorRectsSuspended, session.pendingDefaultImport != nil)
                    .transition(.opacity)
                    .zIndex(20)
            }
            if store.showSettingsOverlay {
                SettingsOverlayView(session: session, store: store, saveShortcut: saveShortcut)
                    .environment(\.cursorRectsSuspended, session.pendingDefaultImport != nil)
                    .transition(.opacity)
                    .zIndex(30)
            }
            if let pending = session.pendingDefaultImport {
                DefaultImportOverlay(session: session, pending: pending)
                    .environment(\.cursorRectsSuspended, false)
                    .transition(.opacity)
                    .zIndex(40)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .environment(\.cursorRectsSuspended, store.showSeekOverlay || store.showSettingsOverlay || session.pendingDefaultImport != nil)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: store.showSeekOverlay)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: store.showSettingsOverlay)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: session.pendingDefaultImport != nil)
        // 做完最后一条时帆船再驶进来一次
        .task(id: head == .done && !reduceMotion) {
            guard head == .done, !reduceMotion else { boatHere = true; return }
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { boatHere = false }
            try? await Task.sleep(for: .milliseconds(230))
            if !Task.isCancelled { boatHere = true }
        }
    }

    // MARK: - 左纸

    private func leftColumn(split: CGFloat, size: CGSize, sea: CGFloat, head: SeaHead, next: Entry?, list: [ListRow], now: Date) -> some View {
        let openOnRight = next != nil && isOpen(next)
        // 右边已经有实心按钮时，左边的「完成」换成白的
        let solid = !store.composing && store.route != .review
            && !(store.paneClosed == false && store.current?.kind == .task && !openOnRight)
        return ZStack(alignment: .top) {
            FoldingPaper(fold: fold, sea: sea)
            listViewport(size: size, sea: sea, list: list) {
                seaSpace(split: split, sea: sea) {
                    SeaLeftHeader(
                        head: head, openOnRight: openOnRight, solid: solid, width: split, small: sea < 272,
                        now: now,
                        open: { store.open($0.id) },
                        complete: { reminder($0, .completed, nil) },
                        retime: { reminder($0, .scheduled, $1) },
                        customTime: { retiming = $0 },
                        showAll: {
                            store.navigate(.inbox)
                            store.filter = .task
                            store.selectIfMissing()
                        },
                        undoDone: { if let receipt = store.finishedReceipt { undo(receipt) } })
                }
            }
            .padding(.top, Fold.barHeight)
            FoldingTabs(store: store, fold: fold, sea: sea)
                .zIndex(1)
        }
        .overlay(alignment: .bottom) {
            InputBar(draft: draft.text.trimmingCharacters(in: .whitespacesAndNewlines), capture: capture, record: record)
                .accessibilitySortPriority(-1)
        }
        .onChange(of: store.selection) { _, selection in
            fold.cancelReturnToTop()
            reveal(selection)
        }
        // 整份列表换掉后，正在看的那篇可能不在可见范围
        .onChange(of: store.categoryScope) {
            fold.cancelReturnToTop()
            reveal(store.selection)
        }
        .onChange(of: store.route) { fold.cancelReturnToTop() }
        .onChange(of: store.filter) { fold.cancelReturnToTop() }
        .frame(width: split, height: size.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("条目")
        .accessibilityAction(named: Text("滚到列表顶部")) {
            DispatchQueue.main.async { fold.scrollToEdge(bottom: false) }
        }
        .accessibilityAction(named: Text("滚到列表末尾")) {
            DispatchQueue.main.async { fold.scrollToEdge(bottom: true) }
        }
    }

    private func listViewport<Header: View>(size: CGSize, sea: CGFloat, list: [ListRow],
                                            @ViewBuilder header: () -> Header) -> some View {
        // 原生列表复用行。macOS 27 的 LazyVStack 在辅助功能滚到末尾时会崩溃，且会把标签排在条目后。
        List {
            header()
                .paperListRow()
            Color.clear.frame(height: Fold.tabsHeight)
                .accessibilityHidden(true)
                .paperListRow()
            rows(size: size, list: list)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.visible)
        .environment(\.defaultMinListRowHeight, 1)
        .background(ListFoldProbe(fold: fold).allowsHitTesting(false).accessibilityHidden(true))
        .clipped()
        .accessibilityElement(children: .contain)
        .onChange(of: sea, initial: true) { fold.resize(sea: sea) }
        .onChange(of: reduceMotion, initial: true) { fold.setReduceMotion(reduceMotion) }
    }

    /// 列表上方露出海面的那一段：上面写字，浮标可以拖，空处可以拖窗口。
    private func seaSpace(split: CGFloat, sea: CGFloat, @ViewBuilder header: () -> some View) -> some View {
        let spot = SeaPlan.buoy(height: sea, anchor: split)
        return ZStack(alignment: .topLeading) {
            HeaderDragRegion()
            FoldingHeader(fold: fold, sea: sea, content: header()
                .padding(.top, (sea < 272 ? 50 : 58) - Fold.barHeight)
                .frame(maxWidth: .infinity, alignment: .leading))
            FoldingBuoyHandle(buoy: buoy, fold: fold, sea: sea, spot: spot)
        }
        .frame(height: sea - Fold.barHeight)
    }

    /// 等列表应用新的筛选和选中状态，再滚到对应的原生行。
    private func reveal(_ id: UUID?, attempts: Int = 4) {
        guard let id else { return }
        DispatchQueue.main.async {
            guard store.selection == id else { return }
            let rows = ListRow.make(store.listSections())
            let key = id.uuidString
            if let index = rows.firstIndex(where: { $0.id == key }),
               !fold.revealRow(at: index, listCount: rows.count), attempts > 1 {
                // 首次跳转使用估算高度；过一轮布局，以实测行高复核。
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(30)) {
                    reveal(id, attempts: attempts - 1)
                }
            }
        }
    }

    @ViewBuilder
    private func rows(size: CGSize, list: [ListRow]) -> some View {
        let selected = store.composing || store.route == .review || store.paneClosed ? nil : store.current?.id
        VStack(spacing: 0) {
            if let error = store.storageError ?? store.saveFailure {
                SaveFailureCard(message: error).padding(.horizontal, 4).padding(.bottom, 8)
            }
            if store.route == .inbox && store.entries.isEmpty && store.filter == nil {
                KindPreviewList()
            }
            if store.route == .inbox, store.categoryScope == nil, let steps = store.starterSteps {
                StarterStepsCard(
                    steps: steps, combo: store.hotKeyLabel, tryPanel: tryPanel,
                    setShortcut: { store.openSettingsOverlay(tab: .general) },
                    connect: { store.openSettingsOverlay(tab: .sync) },
                    dismiss: { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { store.dismissStarterSteps() } }
                )
                .padding(.horizontal, 4)
                .padding(.bottom, 8)
            }
            if list.isEmpty && !(store.route == .inbox && store.entries.isEmpty && store.filter == nil) { emptyList }
        }
        .padding(.horizontal, 8)
        .paperListRow()
        ForEach(list) { row in
            VStack(spacing: 0) {
                switch row {
                case .header(let section):
                    // 「今天」打头时标签行已经够了
                    if row.id != list.first?.id || section.title != "今天" {
                        ListSectionHeader(section: section, expanded: isExpanded(section)) {
                            if case .todo(let group) = section.style { store.toggleTodoGroup(group) }
                        }
                    }
                case .entry(let entry, let showsTime):
                    EntryRow(store: store, entry: entry, isSelected: selected == entry.id, showsTime: showsTime,
                             delete: { deleting = entry }, pickTime: { retiming = entry },
                             undone: { buoy.undone() })
                        .background { rowProbe(entry.id) }
                }
            }
            .padding(.horizontal, 8)
            .paperListRow()
        }
        // 底部留给输入条；行少时纸面照样铺满，能把海收起来
        Color.clear.frame(height: max(84, size.height - Fold.barHeight - 48 - minimumHeight(list)))
            .accessibilityHidden(true)
            .paperListRow()
    }

    /// 列表最少有多高。按最矮的行估，宁可多留空白，也要能滚到海面完全收起。
    private func minimumHeight(_ list: [ListRow]) -> CGFloat {
        list.enumerated().reduce(0) { height, item in
            switch item.element {
            case .entry: height + 56
            // 打头的「今天」不显示
            case .header(let section): height + (item.offset == 0 && section.title == "今天" ? 0 : 30)
            }
        }
    }

    @ViewBuilder private var emptyList: some View {
        if store.route == .bookmarks {
            ListEmptyState(icon: .mark, title: "还没有书签", detail: "点书签图标，之后都在这里",
                           action: "返回收件箱") { store.navigate(.inbox) }
        } else if store.route == .archive {
            ListEmptyState(icon: .archive, title: "归档里还没有内容", detail: "读完、做完的可以放到这里",
                           action: "返回收件箱") { store.navigate(.inbox) }
        } else if let kind = store.filter {
            let copy = kind.emptyCopy
            ListEmptyState(kind: kind, title: copy.title, detail: copy.example, action: copy.action) { startCapture(kind) }
                .id(kind)
        } else if SeaPlan.due(store.entries, now: Date()).isEmpty {
            ListEmptyState(title: "收件箱清空了", detail: "处理过的都在归档里，随时能找回",
                           action: "查看归档") { store.navigate(.archive) }
        }
    }

    private func isExpanded(_ section: ListSection) -> Bool {
        if case .todo(let group) = section.style { return store.expandedTodoGroups.contains(group) }
        return true
    }

    // MARK: - 右纸

    private func isOpen(_ entry: Entry?) -> Bool {
        !store.composing && store.route != .review && !store.paneClosed && entry != nil && store.current?.id == entry?.id
    }

    private func rightPage(width: CGFloat, split: CGFloat, height: CGFloat, head: SeaHead) -> RightPage {
        if store.composing {
            return .up {
                CaptureView(store: store, voice: voice, draft: draft, page: true,
                            close: { store.endComposing() }, showInbox: {})
            }
        }
        if store.route == .review {
            return .down { ReviewHeading(store: store, paneWidth: width) } content: { ReviewView(store: store) }
        }
        if store.entries.isEmpty, store.route == .inbox {
            // 用过的人清空了收件箱，不再重新介绍，海面上也就不写欢迎的标题
            guard WelcomeView.introduces(store.library.settings.onboarding) else {
                return .down { WelcomeView(session: session, store: store, start: startCapture) }
            }
            return .down {
                WelcomeHeading()
                    .padding(.leading, max(24, (width - 560) / 2))
                    .padding(.top, 40)
            } content: {
                WelcomeView(session: session, store: store, start: startCapture, headingOnSea: true)
            }
        }
        guard !store.paneClosed, let entry = store.current else {
            let calendar = Calendar.current
            let days = store.entries.map { calendar.startOfDay(for: $0.createdAt) }
            let today = calendar.startOfDay(for: Date())
            let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
            return .down {
                CalmPane(today: days.count { $0 == today }, yesterday: days.count { $0 == yesterday },
                         hotKey: store.hotKeyLabel)
            }
        }
        let detail = DetailView(store: store, entry: entry)
            .modifier(MarkReadAfterDisplay(store: store, id: entry.id))
            .id(entry.id)
        guard entry.kind == .task else { return .up { detail } }
        let fromSea: Bool = if case .due(let first, _, _) = head { first.id == entry.id } else { false }
        return .down {
            SeaTodoHeader(store: store, entry: entry, paneWidth: width, seaHeight: height,
                          slideFrom: fromSea ? 20 - split - SeaTodoHeader.leading(paneWidth: width) : nil,
                          onDelete: { deleting = entry })
                .id(entry.id)
        } content: {
            detail
        }
    }

    private func rightColumn(_ page: RightPage, width: CGFloat, height: CGFloat, sea: CGFloat) -> some View {
        let top = page.up ? 0 : sea
        let radius: CGFloat = page.up ? 0 : 22
        let shape = UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius, style: .continuous)
        return ZStack(alignment: .topLeading) {
            if let header = page.header {
                header.frame(width: width, height: sea, alignment: .topLeading)
                    .transition(.opacity)
            }
            page.content
                .frame(width: width, height: height - top)
                .background(Palette.paper)
                .clipShape(shape)
                .overlay(alignment: .leading) {
                    // 升起时和左纸之间要有一道分界
                    if page.up { Rectangle().fill(Palette.line).frame(width: 1) }
                }
                .offset(y: top)
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }

    private func divider(split: CGFloat, height: CGFloat) -> some View {
        Color.clear
            .frame(width: 9, height: height - Fold.barHeight)
            .contentShape(Rectangle())
            .cursor(.resizeLeftRight)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if dragStart == nil { dragStart = split }
                        var direct = Transaction()
                        direct.disablesAnimations = true
                        withTransaction(direct) {
                            userSplit = HomeSplit.drag(from: dragStart ?? split, by: value.translation.width)
                        }
                    }
                    .updating($draggingSplit) { _, active, _ in active = true }
            )
            .onChange(of: draggingSplit) { if !draggingSplit { dragStart = nil } }
            .onTapGesture(count: 2) {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { userSplit = nil }
            }
            .offset(x: split - 4, y: Fold.barHeight)
    }

    // MARK: - 回执

    /// 单独一句话的回执不带句号，几句话的照原样。
    static func toastText(_ notice: String) -> String {
        notice.hasSuffix("。") && notice.count(where: { $0 == "。" }) == 1 ? String(notice.dropLast()) : notice
    }

    @ViewBuilder
    private func receipts(head: SeaHead) -> some View {
        let quiet = store.showSeekOverlay || store.showSettingsOverlay || session.pendingDefaultImport != nil
        VStack(alignment: .leading, spacing: 8) {
            // 做完最后一条时海面上已经写着「撤销完成」
            if !quiet, let receipt = store.reminderReceipt, !(receipt.completed && head == .done) {
                ReceiptToast(message: receipt.message() + (store.remindersMayStillRing(receipt.entryId) ? "，等待同步，旧提醒仍可能响" : ""),
                             actionTitle: "撤销", id: receipt.id.uuidString, seconds: 4) {
                    undo(receipt)
                } expire: {
                    if store.reminderReceipt?.id == receipt.id { store.reminderReceipt = nil }
                }
            }
            if !quiet, let id = store.archivedUndo {
                let title = store.entries.first { $0.id == id }?.displayTitle ?? ""
                ReceiptToast(message: "归档了「\(title.count > 14 ? title.prefix(14) + "…" : title[...])」",
                             actionTitle: "撤销", id: id.uuidString, seconds: 5) {
                    store.undoArchive()
                    Task { await store.sync() }
                } expire: {
                    if store.archivedUndo == id { store.archivedUndo = nil }
                }
            }
            if !quiet, store.storageError == nil, let notice = store.notice, notice != store.saveFailure {
                ReceiptToast(message: Self.toastText(notice), actionTitle: "关闭", id: notice,
                             seconds: Store.isSavedNotice(notice) ? 2.2 : 3.6) {
                    store.notice = nil
                } expire: {
                    if store.notice == notice { store.notice = nil }
                }
            }
        }
        .padding(.leading, 14)
        .padding(.bottom, 68)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.21), value: store.reminderReceipt?.id)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.21), value: store.archivedUndo)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.21), value: store.notice)
    }

    // MARK: - 动作

    private func reminder(_ entry: Entry, _ status: Reminder.Status, _ date: Date?) {
        if store.changeReminder(entry, status, date: date) != nil { Task { await store.sync() } }
    }

    private func undo(_ receipt: ReminderReceipt) {
        guard store.undoReminder(receipt) else { return }
        buoy.undone()
        Task { await store.sync() }
    }

    private func move(_ step: Int) -> Bool {
        guard !store.composing, store.route != .review, !store.showSeekOverlay, !store.showSettingsOverlay,
              session.pendingDefaultImport == nil
        else { return false }
        // 右栏收起时，第一下方向键先打开当前这条
        if store.paneClosed, let current = store.current {
            store.select(current.id)
            return true
        }
        return store.moveSelection(step)
    }

    private func escape() -> Bool {
        guard !store.composing, !store.showSeekOverlay, !store.showSettingsOverlay, session.pendingDefaultImport == nil
        else { return false }
        if store.categoryScope != nil { store.closeCategory() }
        else if store.route != .inbox { store.navigate(.inbox) }
        else if !store.paneClosed { store.paneClosed = true }
        else { return false }
        return true
    }

    private func startCapture(_ kind: Kind) {
        let blank = draft.text.isEmpty && draft.attachments.isEmpty && voice.audioId == nil
        draft.begin(kind, link: kind == .article && blank ? ClipboardLink.read() : nil, hasAudio: voice.audioId != nil)
        store.compose()
    }

    /// 打开书写页并直接开始录音；离开页面时录音照样留着。
    private func record() {
        store.compose()
        Task {
            await voice.start()
            // 等权限时用户可能已经走了
            if !store.composing && voice.recording { voice.finishRecording() }
        }
    }

    // MARK: - 收下后的圆点

    private func captured() {
        let origin = store.captureOrigin
        store.captureOrigin = nil
        flight = nil
        guard !reduceMotion else { return }
        guard let origin, let entry = store.library.entries.last, !entry.deleted else {
            buoy.dip(side: 1)
            return
        }
        flight = Flight(captureCount: store.captureCount, entryId: entry.id, kind: entry.kind,
                        from: CGPoint(x: origin.midX, y: origin.midY))
    }

    @ViewBuilder private func rowProbe(_ id: UUID) -> some View {
        if let flight, flight.entryId == id {
            CaptureLandingProbe(flightID: flight.id) { point in
                guard self.flight?.id == flight.id, self.flight?.to == nil else { return }
                self.flight?.to = point
            }
        }
    }
}

enum HomeSplit {
    static func standard(in windowWidth: CGFloat) -> CGFloat { windowWidth < 1100 ? 320 : 352 }

    static func drag(from width: CGFloat, by translation: CGFloat) -> CGFloat {
        min(430, max(300, width + translation))
    }
}

/// 复位时两张纸和海景共用呈现中的分隔位置，拖动则直接采用手势位置。
private struct HomeSplitLayout<Content: View>: View, Animatable {
    var width: CGFloat
    @ViewBuilder let content: (CGFloat) -> Content

    var animatableData: CGFloat {
        get { width }
        set { width = newValue }
    }

    var body: some View { content(width) }
}

struct Flight: Equatable {
    let id = UUID()
    let captureCount: Int
    let entryId: UUID
    let kind: Kind
    let from: CGPoint
    var to: CGPoint?

    @MainActor
    func play(isCurrent: () -> Bool, dip: () -> Void, finish: () -> Void) async {
        // 行在可见范围外时只有点头，仍跟着这次本机保存的回执。
        try? await Task.sleep(for: .milliseconds(530))
        guard !Task.isCancelled, isCurrent() else { return }
        dip()
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled, isCurrent() else { return }
        finish()
    }
}

/// 从「收下」飞到新那一行图标上的圆点。
private struct FlightDot: View {
    let flight: Flight
    @State private var progress: CGFloat = 0

    var body: some View {
        if let to = flight.to {
            KindGlyph(glyph: flight.kind.glyph, color: Palette.onFill, size: 19)
                .frame(width: 36, height: 36)
                .background(Palette.fill, in: Circle())
                .modifier(AlongCurve(progress: progress, from: flight.from, to: to))
                .onAppear {
                    withAnimation(.timingCurve(0.2, 0, 0.4, 1, duration: 0.62)) { progress = 1 }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct AlongCurve: ViewModifier, Animatable {
    var progress: CGFloat
    let from: CGPoint
    let to: CGPoint

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let t = progress, u = 1 - t
        let control = CGPoint(x: from.x + (to.x - from.x) * 0.36, y: min(from.y, to.y) - 90)
        content
            .position(x: u * u * from.x + 2 * u * t * control.x + t * t * to.x,
                      y: u * u * from.y + 2 * u * t * control.y + t * t * to.y)
            .opacity(t > 0.86 ? Double((1 - t) / 0.14) : 1)
    }
}

/// 到点自己收起的回执；鼠标停在上面时不走时间。
private struct ReceiptToast: View {
    let message: String
    let actionTitle: String
    let id: String
    let seconds: Double
    let action: () -> Void
    let expire: () -> Void
    @State private var hovering = false

    var body: some View {
        Toast(message: message, actionTitle: actionTitle, action: action)
            .frame(maxWidth: 480, alignment: .leading)
            .onHover { hovering = $0 }
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: "\(id)-\(hovering)") {
                guard !hovering else { return }
                try? await Task.sleep(for: .seconds(seconds))
                if !Task.isCancelled { expire() }
            }
    }
}
