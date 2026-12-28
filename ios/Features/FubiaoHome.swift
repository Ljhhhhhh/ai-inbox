import SwiftUI
import UIKit

/// 浮标 iPhone 主界面。不传 `sync` 就是纯本机模式；`syncRevision` 变化表示应用刚同步或导入过；
/// 不传 `media` 就没有录音和附件入口。两个请求按各自的 `id` 只办一次。
/// `local` 放界面自己的草稿和说明；多账号时按账号给不同的一份，并随账号换掉整个视图。
struct FubiaoHome: View {
    @State private var model: HomeModel
    @State private var recorder: VoiceRecorder
    @State private var player: AudioPlayer
    @State private var files: AttachmentFiles
    @State private var sync: SyncModel?
    private let syncRevision: Int
    private let widgetRequest: WidgetRequest?
    private let notificationRequest: NotificationRequest?
    @State private var handled: Set<UUID> = []
    @State private var command: HomeCommand?
    @State private var path: [HomeRoute] = []
    @State private var rescheduling: RescheduleTarget?
    @State private var timing: TimeTarget?
    /// 改期浮层收下去以后再打开时间页。
    @State private var queuedTiming: TimeTarget?
    @State private var menu: RowMenuTarget?
    @State private var started = false
    @AppStorage(Appearance.key) private var appearance = Appearance.system
    @Environment(\.scenePhase) private var scenePhase

    init(store: any InboxStore, sync: (any PairingSync)? = nil, syncRevision: Int = 0,
         media: (any InboxCaptureMedia)? = nil, widgetRequest: WidgetRequest? = nil,
         notificationRequest: NotificationRequest? = nil, local: UserDefaults = .standard) {
        let model = HomeModel(store: store, media: media, local: local, undoWindow: { Self.undoWindow })
        _model = State(initialValue: model)
        _recorder = State(initialValue: VoiceRecorder(model: model, microphone: .system))
        let files = AttachmentFiles(media: media, sync: sync)
        _files = State(initialValue: files)
        _player = State(initialValue: AudioPlayer(files: files))
        _sync = State(initialValue: sync.map(SyncModel.init))
        self.syncRevision = syncRevision
        self.widgetRequest = widgetRequest
        self.notificationRequest = notificationRequest
    }

    private struct Requests: Equatable {
        var widget: UUID?
        var notification: UUID?
        var ready: Bool
    }

    private static var undoWindow: TimeInterval { UIAccessibility.isVoiceOverRunning ? 20 : 4 }

    @ViewBuilder private func page(_ route: HomeRoute) -> some View {
        switch route {
        case .detail(let id):
            DetailPage(model: model, id: id, sync: sync, player: player, microphone: recorder.microphone,
                       open: open, reschedule: { rescheduling = RescheduleTarget(id: $0) })
        case .search:
            SearchPage(model: model, sync: sync, player: player, open: open,
                       more: { showMenu($0, anchor: $1) })
        case .settings:
            SettingsPage(model: model, sync: sync, open: open)
        case .connect:
            if let sync { AccountConnectGate { ConnectPage(model: sync, done: back) } }
        case .invite:
            if let sync { InvitePage(model: sync, connect: { open(.connect) }) }
        case .pending:
            if let sync { PendingPage(model: model, sync: sync, open: open) }
        case .conflict(let id):
            if let sync { ConflictPage(model: model, sync: sync, id: id, close: back) }
        case .judge(let id):
            JudgePage(model: model, id: id, sync: sync)
        case .snapshot(let id, let paragraph):
            SnapshotPage(model: model, id: id, sync: sync, paragraph: paragraph)
        case .ask(let scope, let prefill):
            AskPage(model: model, sync: sync, scope: scope, prefill: prefill, open: open, replace: replace)
        case .answer(let id):
            AnswerPage(model: model, sync: sync, player: player, id: id, open: open, replace: replace)
                .id(id)
        case .talk(let id, let message):
            ConversationPage(model: model, sync: sync, id: id, focus: message, player: player,
                             microphone: recorder.microphone, open: open)
        case .curate(let source):
            CurationPage(model: model, sync: sync, source: source, open: open)
        case .share(let id):
            SharePage(model: model, id: id)
        case .edit(let id):
            EditPage(model: model, id: id, reschedule: { rescheduling = RescheduleTarget(id: $0) })
        case .manual(let id):
            ManualPage(model: model, id: id, sync: sync)
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            HomeScreen(model: model, recorder: recorder, player: player, command: command,
                       syncNotice: SyncText.homeNotice(sync?.status),
                       active: path.isEmpty && scenePhase == .active,
                       open: open,
                       reschedule: { rescheduling = RescheduleTarget(id: $0) },
                       pickTime: { timing = $0 },
                       covered: rescheduling != nil || timing != nil || menu != nil,
                       more: { showMenu($0, fromSea: $1, anchor: $2) })
                .tideColumn()
                .navigationDestination(for: HomeRoute.self) { page($0).tideColumn() }
        }
        .tint(Tide.teal)
        .onAppear { appearance.apply() }
        .onChange(of: appearance) { appearance.apply() }
        .overlay {
            if let target = menu, let item = model.item(target.id) {
                RowMenuOverlay(
                    item: item,
                    row: HomeList.row(item, dates: model.dates),
                    dates: model.dates,
                    actions: RowAction.available(
                        for: item,
                        archived: model.archived.contains { $0.id == item.id },
                        canRetry: sync?.paired == true
                    ),
                    anchor: target.anchor,
                    onAction: { action in runMenuAction(target: target, action: action) },
                    onQuickTime: { date in Task { await model.reschedule(target.id, to: date) } },
                    onDismiss: { menu = nil }
                )
            }
        }
        .sheet(item: $rescheduling, onDismiss: {
            timing = queuedTiming
            queuedTiming = nil
        }) { target in
            RescheduleSheet(model: model, id: target.id, pickOther: {
                queuedTiming = .item(target.id)
                rescheduling = nil
            }, close: { rescheduling = nil })
            .tideColumn()
        }
        .fullScreenCover(item: $timing) { target in
            TimePage(model: model, target: target) { timing = nil }.tideColumn()
        }
        #if ACCEPTANCE
        // `ios/perf.py` 量冷启动：首页拿到记录、主线程空下来的时刻。
        .onChange(of: model.phase) {
            guard model.phase == .ready, let path = ProcessInfo.processInfo.environment["FUBIAO_PERF_READY"] else { return }
            DispatchQueue.main.async {
                DispatchQueue.main.async {
                    let ready = Date().timeIntervalSince1970
                    var info = task_vm_info_data_t()
                    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
                    _ = withUnsafeMutablePointer(to: &info) {
                        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                        }
                    }
                    try? Data("\(ready) \(info.ledger_phys_footprint_peak)".utf8)
                        .write(to: URL(fileURLWithPath: path), options: .atomic)
                }
            }
        }
        #endif
        .task {
            guard !started else { return }
            started = true
            sync?.onRecordsChanged = { [model] in await model.refreshItems() }
            files.onDownloaded = { [model] in await model.refreshItems() }
            await model.load()
            await sync?.refresh()
            await model.refreshRecovery()
        }
        .task(id: Requests(widget: widgetRequest?.id, notification: notificationRequest?.id,
                           ready: model.phase == .ready)) {
            guard model.phase == .ready else { return }
            await consumeRequests()
        }
        .onChange(of: sync?.status, initial: true) { model.reflectionAccess = .of(sync?.status) }
        // 后台补登记提醒有了结果。
        .onReceive(NotificationCenter.default.publisher(for: .inboxReminderStatesChanged).receive(on: RunLoop.main)) { _ in
            Task { await model.refreshItems() }
        }
        // 应用在别处同步或导入过：换记录和状态，草稿不动。
        .onChange(of: syncRevision) {
            Task {
                await model.refreshItems()
                await sync?.refresh()
                await model.refreshRecovery()
            }
        }
        .onChange(of: path.count) { _, count in model.moved(toDepth: count) }
        // 本机写过以后，待传状态跟着变；撤销期一过催一次发送。
        .task(id: model.writes) {
            guard model.writes > 0, let sync else { return }
            await sync.refresh()
            try? await Task.sleep(for: .seconds(Self.undoWindow + 0.5))
            // 另起任务：下一次写入取消这里的等待时，不能连带打断正在进行的发送。
            if !Task.isCancelled { Task { await sync.syncQuietly() } }
        }
        // 服务端还在处理时接着拉结果，越等越慢；没有在处理的就停。
        .task(id: model.processing && scenePhase == .active) {
            guard model.processing, scenePhase == .active, let sync else { return }
            var wait = 2.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                // 另起任务：停止轮询不能打断正在进行的同步。
                await Task { await sync.syncQuietly() }.value
                wait = min(wait * 1.3, 15)
            }
        }
        // 每到整分钟重新分一次「今天要做」和「到期」。
        .task {
            while !Task.isCancelled {
                let wait = 60 - Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
                try? await Task.sleep(for: .seconds(wait + 0.05))
                model.tick()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            model.tick()
        }
        .accountHooks(connected: sync?.paired ?? false) { [model, recorder, player] in
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            player.stop()
            recorder.keep()
            await recorder.closing?.value
            model.leaveHome()
            await model.commitAllEdits()
            model.flushDraft()
            await model.drain()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                guard started else { return }
                Task {
                    await model.refreshItems()
                    await sync?.refresh()
                    await model.refreshRecovery()
                }
            case .background:
                player.stop()
                // 正在录的照当时的选择收下。
                recorder.keep()
                model.leaveHome()
                saveBeforeSuspending()
            default:
                break
            }
        }
    }

    /// 盖着的浮层收掉；收起动画走完再做下一步，系统才肯弹新的。
    private func dismissCovers() async {
        guard rescheduling != nil || timing != nil || menu != nil else { return }
        menu = nil
        rescheduling = nil
        timing = nil
        queuedTiming = nil
        try? await Task.sleep(for: .milliseconds(600))
    }

    private func showMenu(_ id: UUID, fromSea: Bool = false, anchor: CGRect? = nil) {
        guard model.item(id) != nil else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        menu = RowMenuTarget(id: id, fromSea: fromSea, anchor: anchor)
    }

    private func runMenuAction(target: RowMenuTarget, action: RowAction) {
        guard let item = model.item(target.id) else { return }
        let id = target.id
        switch action {
        case .done: Task { await model.complete(id, fromSea: target.fromSea) }
        case .time: timing = .item(id)
        case .cancelReminder: Task { await model.reschedule(id, to: nil) }
        case .retry: Task { await retry(item) }
        case .toTask: Task { await model.setKind(id, .task) }
        case .toIdea: Task { await model.setKind(id, .idea) }
        case .archive(let value): Task { await model.setArchived(id, value) }
        case .share: open(.share(id))
        case .delete: Task { await model.delete(id, removeExternalCopies: false) }
        }
    }

    private func retry(_ item: InboxItem) async {
        guard let sync else { return }
        let stage = item.activity?.retryStage ?? "transcribe"
        let queued = await sync.act { service in
            if stage == "transcribe" {
                try await service.retryTranscription(itemID: item.id)
            } else if let assistant = service as? any InboxAssistant {
                try await assistant.reprocess(item.id, stage: stage)
            }
        }
        if queued { model.announce("已排队，等服务器处理") } else { model.fail(sync.problem ?? "没能排队，请再试一次。") }
        await model.refreshItems()
    }

    private func consumeRequests() async {
        if let request = widgetRequest, handled.insert(request.id).inserted, !recorder.recording {
            await dismissCovers()
            path = []
            let kind: HomeCommand.Kind = switch request.action {
            case .home: .home
            case .write: .write
            case .record: request.startsNow ? .recordNow : .record
            }
            command = HomeCommand(id: request.id, kind: kind)
        }
        if let request = notificationRequest, handled.insert(request.id).inserted, !recorder.recording {
            await dismissCovers()
            await model.refreshItems()
            switch request.action {
            case .open:
                path = [.detail(request.itemID)]
            case .pickTime:
                // 记录不在了就到详情页说明，那里有返回路径。
                if model.item(request.itemID) == nil {
                    path = [.detail(request.itemID)]
                } else {
                    path = []
                    command = HomeCommand(id: request.id, kind: .home)
                    timing = .item(request.itemID)
                }
            case .snoozed(let undoID, let until):
                path = []
                command = HomeCommand(id: request.id, kind: .home)
                model.showSnoozed(request.itemID, undoID: undoID, until: until)
            }
        }
    }

    private func open(_ route: HomeRoute) {
        guard path.last != route else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        path.append(route)
    }

    private func back() {
        if !path.isEmpty { path.removeLast() }
    }

    private func replace(_ route: HomeRoute) {
        if !path.isEmpty { path.removeLast() }
        path.append(route)
    }

    private func saveBeforeSuspending() {
        let task = UIApplication.shared.beginBackgroundTask()
        Task {
            await recorder.closing?.value
            await model.commitAllEdits()
            model.flushDraft()
            await model.drain()
            UIApplication.shared.endBackgroundTask(task)
        }
    }
}

struct RescheduleTarget: Identifiable {
    let id: UUID
}

struct RowMenuTarget: Identifiable, Equatable {
    let id: UUID
    /// 从海面上长按的：做完后海面照「完成」按钮那样说一句。
    let fromSea: Bool
    /// 窗口坐标下被长按那一行的位置；拿不到时居中浮出。
    let anchor: CGRect?
}
