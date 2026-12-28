import SwiftUI
import UIKit

#if ACCEPTANCE
struct HomePerformanceProbe {
    let pagerAppeared: (PagerProxy, Binding<HomeTab>) -> Void
    let toastLaidOut: (UUID) -> Void
}

extension EnvironmentValues {
    @Entry var homePerformanceProbe: HomePerformanceProbe? = nil
}
#endif

/// 首页要推出去的几个地方。
enum HomeRoute: Hashable {
    case detail(UUID)
    case search
    case settings
    case connect
    case invite
    case pending
    case conflict(UUID)
    case judge(UUID)
    case snapshot(UUID, paragraph: String? = nil)
    case ask(AskScope, prefill: String)
    case answer(UUID)
    case talk(UUID, message: UUID?)
    case curate(CurationSource)
    case share(UUID)
    case edit(UUID)
    case manual(UUID)
}

/// 小组件等外部请求要首页做的事，同一个 `id` 只办一次。
struct HomeCommand: Equatable {
    enum Kind { case home, write, record, recordNow }
    let id: UUID
    let kind: Kind
}

/// 要选时间的对象。
enum TimeTarget: Identifiable, Equatable {
    case draft
    case item(UUID)

    var id: String {
        switch self {
        case .draft: "draft"
        case .item(let id): id.uuidString
        }
    }
}

/// 只让用到收起量的那一层跟着逐帧刷新，列表不重算。
private struct SeaShift: ViewModifier {
    let sea: SeaController
    let factor: CGFloat
    func body(content: Content) -> some View { content.offset(y: -sea.offset * factor) }
}

struct HomeScreen: View {
    let model: HomeModel
    let recorder: VoiceRecorder
    let player: AudioPlayer
    var command: HomeCommand?
    /// 同步有要说的事时顶上出一句；一切正常是 nil。
    var syncNotice: SyncText.Notice?
    /// 首页在最上层且应用在前台，浮标才出帧。
    let active: Bool
    let open: (HomeRoute) -> Void
    let reschedule: (UUID) -> Void
    let pickTime: (TimeTarget) -> Void
    /// 时间页或改期浮层盖着。
    let covered: Bool
    /// 长按一条记录；`fromSea` 是海面上那件，`anchor` 是窗口坐标下的位置。
    var more: (UUID, _ fromSea: Bool, _ anchor: CGRect?) -> Void = { _, _, _ in }

    @State private var sea = SeaController()
    @State private var buoy = BuoyDriver()
    @State private var position = PagerPosition()
    @State private var pager = PagerProxy()
    @State private var anchors = SeaAnchors()
    @State private var tab = HomeTab.all
    @State private var doneCollapsed = true
    @State private var rows = HomeRowCache()
    @State private var writing = false
    @State private var writingAdds = false
    @State private var showingRecovery = false
    @AccessibilityFocusState(for: .voiceOver) private var composerFocus: ComposerFocus?
    @State private var handledCommand: UUID?
    @State private var hiddenRow: UUID?
    @State private var dot: FlyingDot?
    @State private var dotGlyph = TideGlyph.idea
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var boatArrived = false
    @State private var composerHeight: CGFloat = 70
    /// 列表在纸面里的起点；提示条出现时飞行落点跟着下移。
    @State private var pagerTop: CGFloat = 54
    /// 海面文字块的实测高度；初值是「今天没有要提醒的事」那一块，首帧不跳。
    @State private var headlineHeight: CGFloat = 88

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    #if ACCEPTANCE
    @Environment(\.homePerformanceProbe) private var performanceProbe
    #endif

    private let barHeight = SeaLayout.topBar
    private var headlineTop: CGFloat { barHeight + 4 }
    private var capturePanelOpen: Bool { writing || recorder.recording }
    private var seaCovered: Bool { covered || capturePanelOpen || recorder.prompt != nil || showingRecovery }

    var body: some View {
        let headline = model.headline
        let blank = model.isBlank
        // 有事要看时海面高，没事时矮。
        let quiet = headline.kind == .quiet && !blank

        ZStack(alignment: .bottom) {
            GeometryReader { geometry in
                main(geometry, headline: headline, blank: blank, quiet: quiet,
                     rest: SeaLayout.rest(quiet: quiet, headlineBottom: headlineTop + headlineHeight,
                                          width: geometry.seaWidth))
            }
            // 键盘只顶起写字面板，首页本身不动。
            .ignoresSafeArea(.keyboard)
            // 显式分组才能让外层隐藏同时作用于顶栏和 UIKit 的列表子树。
            .accessibilityElement(children: capturePanelOpen ? .ignore : .contain)
            .accessibilityHidden(capturePanelOpen)

            if writing {
                Tide.scrim.ignoresSafeArea()
                    .onTapGesture { closePanel() }
                    .transition(.opacity)
                    .accessibilityHidden(true)
                WritePanel(model: model, covered: covered, onClose: closePanel, onPickTime: { pickTime(.draft) },
                           onSubmit: submit, startsAdding: writingAdds)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom))
            }

            if let toast = model.visibleToast {
                receiptView(toast)
                    .padding(.bottom, writing ? 0 : composerHeight + 6)
                    .frame(maxHeight: .infinity, alignment: writing ? .top : .bottom)
                    .padding(.top, writing ? 8 : 0)
                    .transition(.opacity)
                    .accessibilityHidden(capturePanelOpen)
            }

            if let dot {
                FlyingDotView(dot: dot, glyph: dotGlyph).id(dot.id)
            }

            if let session = recorder.session {
                // 点空白不取消：录音只由手势和按钮结束。
                Tide.scrim.ignoresSafeArea()
                    .allowsHitTesting(session.mode == .tap)
                    .transition(.opacity)
                    .accessibilityHidden(true)
                VoicePanel(recorder: recorder, session: session, storageReason: storageReason)
                    // 按下就要看见，出现时不滑；收起仍滑下去。
                    .transition(reduceMotion ? .opacity : .asymmetric(insertion: .identity, removal: .move(edge: .bottom)))
            }
        }
        #if ACCEPTANCE
        .onAppear { performanceProbe?.pagerAppeared(pager, $tab) }
        #endif
        .animation(.easeOut(duration: 0.22), value: recorder.recording)
        .animation(.easeOut(duration: 0.22), value: writing)
        .animation(.easeOut(duration: 0.18), value: model.visibleToast?.id)
        .background(Tide.paper.ignoresSafeArea())
        .coordinateSpace(name: "home")
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: Binding(get: { recorder.prompt != nil }, set: { if !$0 { recorder.prompt = nil } })) {
            VoicePromptSheet(recorder: recorder, type: { openPanel() })
        }
        .sheet(isPresented: $showingRecovery) {
            RecoverySheet(model: model, player: player) { showingRecovery = false }
        }
        .onChange(of: command, initial: true) { handleCommand() }
        .onChange(of: recorder.recording) { _, recording in
            if recording {
                player.stop()
            } else {
                restoreComposerFocus(.voice)
            }
        }
        .onChange(of: writing) { _, open in
            if !open { restoreComposerFocus(writingAdds ? .attachments : .write) }
        }
        .onChange(of: recorder.prompt) { _, prompt in
            if prompt == nil { restoreComposerFocus(.voice) }
        }
        .onChange(of: model.voiceCaptures) {
            sea.snap()
            if tab.kind != nil { tab = .all }
            pager.scrollToTop()
            buoy.saved()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        .onAppear { setUp() }
        .onDisappear {
            buoy.configure(visible: false, reduceMotion: reduceMotion, lowPower: lowPower)
            sea.snap()
            model.leaveHome()
        }
        .onChange(of: active) {
            configureBuoy()
            if !active { sea.snap() }
        }
        .onChange(of: seaCovered) {
            configureBuoy()
            if seaCovered { sea.snap() }
        }
        .onChange(of: reduceMotion) { _, value in
            sea.setReducedMotion(value)
            configureBuoy()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            configureBuoy()
        }
    }

    @ViewBuilder private func receiptView(_ toast: HomeToast) -> some View {
        let view = ToastView(toast: toast, onUndo: { Task { await undo(toast) } }, onClose: { model.dismissToast(toast.id) },
                             onChangeReflection: { Task { await model.changeReflection(toast) } })
        #if ACCEPTANCE
        if let performanceProbe {
            view.background {
                // 同样大小的下一条回执也要收到一次布局通知。
                Color.clear.onGeometryChange(for: Bool.self) {
                    $0.size.width > 0 && $0.size.height > 0
                } action: { laidOut in
                    if laidOut { performanceProbe.toastLaidOut(toast.id) }
                }
                .id(toast.id)
            }
        } else {
            view
        }
        #else
        view
        #endif
    }

    @ViewBuilder
    private func main(_ geometry: GeometryProxy, headline: HomeHeadline, blank: Bool, quiet: Bool, rest: CGFloat) -> some View {
        let width = geometry.size.width
        let safeTop = geometry.safeAreaInsets.top
        let seaWidth = geometry.seaWidth
        let insets = geometry.safeAreaInsets
        // 内屏的状态图标竖在右侧：限宽加的边距左右一样，多出来的才是系统占的。
        let side = max(0, insets.trailing - insets.leading)
        let extra: CGFloat = quiet ? SeaLayout.quietExtra : 0
        let canvasHeight = SeaGeometry.height(paperTop: safeTop + rest, width: seaWidth) + extra
        let night: Double = colorScheme == .dark ? 1 : 0
        let justDone = headline.kind == .justDone
        let boatShown = SeaLayout.showsBoat(blank: blank, justDone: justDone, headlineBottom: headlineTop + headlineHeight,
                                            rest: rest, width: seaWidth)
        let carries = headline.carriesRecord && tab.carriesSeaRow && !blank

        ZStack(alignment: .topLeading) {
            SeaScene(width: seaWidth, height: canvasHeight, night: night, sunDrop: justDone ? 26 : 0, lamp: justDone ? 1 : 0,
                     boatOffset: boatShown ? (boatArrived ? 0 : -14) : SeaLayout.boatHidden(width: seaWidth, side: side),
                     showTerns: seaWidth <= SeaGeometry.widestFitted, clearTop: safeTop + barHeight, side: side)
                .seaBleed(width: width, insets)
                .offset(y: -safeTop)
                .modifier(SeaShift(sea: sea, factor: 0.5))
                .animation(reduceMotion ? nil : .easeInOut(duration: justDone ? 0.9 : 0.46), value: justDone)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.32), value: rest)

            BuoyLayer(driver: buoy, width: seaWidth, height: canvasHeight, paperTop: safeTop + rest,
                      seaExtra: extra, quiet: quiet, largeText: typeSize.isAccessibilitySize, night: night,
                      sunset: justDone ? 1 : 0, side: side)
                .seaBleed(width: width, insets)
                .offset(y: -safeTop)
                .modifier(SeaShift(sea: sea, factor: 0.5))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: rest)

            SeaTouch(driver: buoy, sea: sea, enabled: model.phase == .ready)
                .frame(width: seaWidth, height: rest - barHeight)
                .seaBleed(width: width, insets)
                .offset(y: barHeight)
                .modifier(SeaShift(sea: sea, factor: 0.5))

            if model.phase == .ready {
                SeaHeadlineView(headline: headline, welcomeDate: blank ? model.dates.seaDate() : nil, sea: sea,
                                carries: carries, busy: headline.itemID.map { model.busy.contains($0) } ?? false,
                                canUndo: model.justDoneUndo != nil,
                                anchors: anchors,
                                onOpen: { open(.detail($0)) },
                                onTodos: { tab = .task },
                                onComplete: { complete($0, fromSea: true) },
                                onReschedule: reschedule,
                                onUndo: { if let toast = model.justDoneUndo { Task { await undo(toast) } } },
                                onMore: { more($0, true, $1) })
                    .frame(width: max(150, width * 0.55 - 20), alignment: .leading)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { headlineHeight = $0 }
                    .padding(.leading, Tide.pageMargin)
                    .padding(.top, headlineTop)
                    .accessibilityHidden(capturePanelOpen)
            }

            paper(height: geometry.size.height - barHeight, headline: headline, blank: blank, carries: carries, rest: rest)
                .offset(y: rest)
                .modifier(SeaShift(sea: sea, factor: 1))
                .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.92), value: rest)

            PullSearchBanner(sea: sea)
                .offset(y: barHeight + 52)

            HomeTopBar(sea: sea, accessibilityCovered: capturePanelOpen,
                       onSearch: { open(.search) }, onSettings: { open(.settings) })

            if carries && !reduceMotion {
                SeaFlight(headline: headline, sea: sea, anchors: anchors, width: width, rowTop: barHeight + pagerTop)
            }

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                ComposerBar(model: model, recorder: recorder, focus: $composerFocus,
                            onOpen: { openPanel() }, onAdd: { openPanel(adding: true) })
                    // 列表不从输入条四周透出来。
                    .background(Tide.paper.ignoresSafeArea(edges: [.bottom, .horizontal]))
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
                    .opacity(writing ? 0 : 1)
                    .accessibilityHidden(capturePanelOpen)
            }
        }
        .onAppear { sea.setMax(rest - barHeight) }
        .onChange(of: rest) { _, value in sea.setMax(value - barHeight) }
        // 撤销掉最后一条后没有列表可下拉，直接放回海面。
        .onChange(of: blank) { _, value in
            if value { sea.settle(collapsed: false) }
        }
    }

    private func paper(height: CGFloat, headline: HomeHeadline, blank: Bool, carries: Bool, rest: CGFloat) -> some View {
        VStack(spacing: 0) {
            switch model.phase {
            case .loading:
                ProgressView("正在读取本机记录").tideFont(13.5).foregroundStyle(Tide.sub)
                    .frame(maxWidth: .infinity).padding(.top, 40)
                Spacer()
            case .failed(let message):
                TideState(glyph: .inbox, title: "读取失败", detail: message) {
                    TidePill(title: "再试一次") { Task { await model.load() } }
                }
                .padding(Tide.pageMargin)
                Spacer()
            case .ready where blank:
                welcome
            case .ready:
                HomeTypeTabs(selected: $tab, position: position)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .padding(.top, 6)
                notices
                HomePager(listings: listings(headline), selected: $tab, hiddenRow: hiddenRow,
                          bottomClearance: composerHeight + 8, sea: sea, position: position, proxy: pager,
                          onOpen: { open(.detail($0)) },
                          onComplete: { complete($0, fromSea: false) },
                          onToggleDone: { doneCollapsed.toggle() },
                          player: player,
                          onPlay: { id in Task { await player.play(itemID: id, in: model) } },
                          accessibilityCovered: capturePanelOpen,
                          onMore: { more($0, false, $1) })
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("paper")).minY } action: { pagerTop = $0 }
            }
        }
        .coordinateSpace(name: "paper")
        .frame(height: max(height, 0), alignment: .top)
        .frame(maxWidth: .infinity)
        .background(PaperBackground(sea: sea))
    }

    private func listings(_ headline: HomeHeadline) -> [HomeListing] {
        rows.listings(model.items, dates: model.dates, seaID: headline.carriesRecord ? headline.itemID : nil,
                      doneCollapsed: doneCollapsed)
    }

    @ViewBuilder private var notices: some View {
        let denied = model.items.contains { $0.completedAt == nil && $0.reminderAt != nil && $0.reminderState == .denied }
        VStack(spacing: 6) {
            recoveryNotice
            if let syncNotice {
                TideNotice(glyph: .history, title: syncNotice.title, isError: syncNotice.isError, actionTitle: "看看") {
                    open(syncNotice.opensPending ? .pending : .settings)
                }
                .accessibilityIdentifier("home.sync.notice")
            }
            if denied {
                TideNotice(glyph: .bell, title: "通知没开，到点不会响", actionTitle: "去打开") { openNotificationSettings() }
            }
            if model.draftUnsaved && !writing {
                TideNotice(glyph: .pen, title: "草稿还没存上", isError: true, actionTitle: "再存一次") { model.flushDraft() }
            }
        }
        .padding(.horizontal, 14)
    }

    private var storageReason: String? {
        if case .storageOnly(let reason) = model.reflectionAccess { reason } else { nil }
    }

    @ViewBuilder private var recoveryNotice: some View {
        if !model.recovery.isEmpty {
            TideNotice(glyph: model.recovery.allSatisfy { $0.attachment.kind == .audio } ? .mic : .file,
                       title: RecoverySheet.title(model.recovery), actionTitle: "看看") { showingRecovery = true }
        }
    }

    private var welcome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                recoveryNotice
                Text("先记一句就够了").tideFont(20, .semibold).foregroundStyle(Tide.ink).accessibilityAddTraits(.isHeader)
                Text("不用起标题、不用分类。内容先存在这台手机上。").tideFont(13.5).foregroundStyle(Tide.sub)
                TideGroup {
                    welcomeRow("记一个想法", .idea, kind: .idea)
                    welcomeRow("贴个链接", .link, kind: .article, divider: true)
                    welcomeRow("定一件要做的事", .task, kind: .task, divider: true)
                }
                AccountWelcomeCard { open(.connect) }
            }
            .padding(.horizontal, Tide.pageMargin)
            .padding(.top, 24)
            .padding(.bottom, composerHeight + 16)
        }
    }

    private func welcomeRow(_ title: String, _ glyph: TideGlyph, kind: InboxKind, divider: Bool = false) -> some View {
        TideRow(title: title, divider: divider, action: {
            model.chooseKind(kind)
            openPanel()
        }) {
            TideIcon(glyph, size: 18)
        }
    }

    // MARK: 动作

    private func setUp() {
        sea.setReducedMotion(reduceMotion)
        sea.onOpenSearch = { open(.search) }
        sea.onPaperMove = { [buoy] in buoy.paperMoved(to: $0) }
        configureBuoy()
        if !boatArrived {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 1.4)) { boatArrived = true }
        }
    }

    private func configureBuoy() {
        buoy.configure(visible: active && !seaCovered, reduceMotion: reduceMotion, lowPower: lowPower)
    }

    private func restoreComposerFocus(_ focus: ComposerFocus) {
        guard UIAccessibility.isVoiceOverRunning else { return }
        Task { @MainActor in
            await Task.yield()
            if active && !seaCovered { composerFocus = focus }
        }
    }

    private func openPanel(adding: Bool = false) {
        sea.snap()
        writingAdds = adding
        writing = true
    }

    private func handleCommand() {
        guard let command, command.id != handledCommand else { return }
        handledCommand = command.id
        // 正在录音时不打断。
        guard !recorder.recording else { return }
        showingRecovery = false
        recorder.prompt = nil
        switch command.kind {
        case .home:
            if writing { closePanel() }
            sea.settle(collapsed: false)
        case .write:
            openPanel()
        case .record, .recordNow:
            if writing { closePanel() }
            // 地址进来只到准备界面；组件按钮直接开始。
            if recorder.isAvailable {
                if command.kind == .record { recorder.prompt = .prepare } else { startWhenActive() }
            } else {
                openPanel()
                model.announce("这里现在录不了音，先写下来。")
            }
        }
    }

    /// 从组件冷启动时应用可能还没到前台，等到了再开麦；两秒还没到就停在准备界面。
    private func startWhenActive() {
        Task {
            for _ in 0..<40 where UIApplication.shared.applicationState != .active {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if UIApplication.shared.applicationState == .active {
                recorder.start(.tap)  // 没权限时它自己出说明
            } else {
                recorder.prompt = .prepare
            }
        }
    }

    private func closePanel() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        writing = false
        model.flushDraft()
    }

    private func complete(_ id: UUID, fromSea: Bool) {
        Task {
            if await model.complete(id, fromSea: fromSea) {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                buoy.done()
            }
        }
    }

    private func undo(_ toast: HomeToast) async {
        if await model.undo(toast), toast.action == .completed { buoy.undone() }
    }

    /// 存上了才收起面板、飞圆点、给回执。
    private func submit(from start: CGPoint) {
        let glyph = model.panelKind.glyph
        // 收起输入法组合中的文字，避免提交后又写回草稿。
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        Task {
            guard let id = await model.capture() else { return }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            writing = false
            await land(id, from: start, glyph: glyph)
        }
    }

    private func land(_ id: UUID, from start: CGPoint, glyph: TideGlyph) async {
        sea.snap()
        // 当前页看不到这条时回到「最近收下」。
        if let item = model.item(id), tab.kind != nil, tab.kind != item.kind { tab = .all }
        pager.scrollToTop()
        guard !reduceMotion else {
            buoy.saved()
            return
        }
        hiddenRow = id
        // 等列表排好新行、面板退下去。
        try? await Task.sleep(for: .milliseconds(90))
        if let target = pager.tileCenter(of: id) {
            dotGlyph = glyph
            dot = FlyingDot(from: start, to: target)
            try? await Task.sleep(for: .seconds(FlyingDot.land))
            buoy.saved()
        } else {
            buoy.saved()
        }
        hiddenRow = nil
        try? await Task.sleep(for: .seconds(FlyingDot.total - FlyingDot.land))
        dot = nil
    }
}

/// 纸面：上圆角随收起变平。
private struct PaperBackground: View {
    let sea: SeaController

    var body: some View {
        let radius = Tide.paperRadius * (1 - sea.progress)
        // 圆弧角同安卓；连续曲率角往下拖得太长，两侧会露出一截海水。
        UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius, style: .circular)
            .fill(Tide.paper)
            .ignoresSafeArea(edges: [.bottom, .horizontal])
    }
}

/// 海面的时间和标题飞进列表第一行：同一条过渡途中只在这里画一次。
private struct SeaFlight: View {
    let headline: HomeHeadline
    let sea: SeaController
    let anchors: SeaAnchors
    let width: CGFloat
    /// 第一行上沿（首页坐标，收起态）。
    let rowTop: CGFloat

    private func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * CGFloat(sea.progress) }

    var body: some View {
        let progress = CGFloat(sea.progress)
        if progress > 0.001 && progress < 0.999 && anchors.time.width > 0 {
            let t = progress
            // 落点：时间在行右上角，标题在图标底板右侧。
            let timeScale = mix(1, 12.5 / 48)
            let titleScale = mix(1, 16.0 / 17)
            let timeTarget = CGPoint(x: width - Tide.pageMargin - anchors.time.width * 12.5 / 48, y: rowTop + 12)
            let titleTarget = CGPoint(x: Tide.pageMargin + 56, y: rowTop + 12)
            ZStack(alignment: .topLeading) {
                Num(headline.time, size: 48)
                    .tracking(-1.4)
                    .foregroundStyle(t < 0.5 ? Tide.onSky : Tide.ink)
                    .fixedSize()
                    .scaleEffect(timeScale, anchor: .topLeading)
                    .offset(x: mix(anchors.time.minX, timeTarget.x), y: mix(anchors.time.minY, timeTarget.y))
                Text(headline.title)
                    .tideFont(17, .semibold)
                    .foregroundStyle(t < 0.5 ? Tide.onSky : Tide.ink)
                    .lineLimit(t < 0.5 ? 2 : 1)
                    .frame(width: anchors.title.width, alignment: .leading)
                    .scaleEffect(titleScale, anchor: .topLeading)
                    .offset(x: mix(anchors.title.minX, titleTarget.x), y: mix(anchors.title.minY, titleTarget.y))
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

@MainActor
func openNotificationSettings() {
    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
        UIApplication.shared.open(url)
    }
}
