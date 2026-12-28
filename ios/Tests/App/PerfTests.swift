#if os(iOS) && ACCEPTANCE
import Observation
import SwiftUI
import UIKit
import XCTest
@testable import Fubiao

/// 大资料库下的应用内耗时。只有 `python3 ios/perf.py` 会跑（优化编译、模拟器），平时跳过。
/// 量的是应用自己的代码和界面，不经过界面测试框架；结果行 `PERF 名称 数值`。
@MainActor final class PerfTests: XCTestCase {
    private var count = 0
    private var samples = 5
    private var root: URL!
    private var stores: [SQLiteInboxStore] = []
    private var opened = OpenedLibraries()

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        count = Int(environment["FUBIAO_PERF_COUNT"] ?? "") ?? 0
        try XCTSkipIf(count == 0, "用 ios/perf.py 跑")
        samples = Int(environment["FUBIAO_PERF_SAMPLES"] ?? "") ?? 5
        root = FileManager.default.temporaryDirectory.appendingPathComponent("perf-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        guard root != nil else { return }
        for library in opened.all {
            await library.media.shutDown()
            await library.store.close()
        }
        for store in stores { await store.close() }
        try FileManager.default.removeItem(at: root)
    }

    // MARK: - 造库

    private static let sentence = "交接单只留未闭环的事项，写清负责人和下一步。"

    private func open(_ folder: URL) throws -> SQLiteInboxStore {
        let store = try SQLiteInboxStore(file: folder.appendingPathComponent("inbox.sqlite3"), reminders: PerfReminders(),
                                         notificationPrefix: "perf.")
        stores.append(store)
        return store
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func wire<T: Decodable>(_ type: T.Type, _ value: [String: Any]) throws -> T {
        try SyncWire.decoder().decode(type, from: JSONSerialization.data(withJSONObject: value))
    }

    /// 直接写表：经过存储接口造一万条比测量本身还久。一半长文章、两成待办；十分之一归档、带附件、定了提醒；
    /// 二十分之一有六句对话，五十分之一有打了一半的话，五分之一存过原文。
    private func seed(_ folder: URL) throws {
        let db = try SQLite(file: folder.appendingPathComponent("inbox.sqlite3"))
        let media = MediaFiles(root: folder.appendingPathComponent("CaptureMedia-v1", isDirectory: true))
        let encoder = JSONEncoder()
        let original = root.appendingPathComponent("original")
        try Data(repeating: 7, count: 20_000).write(to: original)
        let paragraphs = (0..<8).map {
            ["id": "p\($0)", "index": $0, "section_index": 0, "kind": "text",
             "text": String(repeating: Self.sentence, count: 6)] as [String: Any]
        }
        let start = Date().timeIntervalSince1970 - Double(count) * 600
        try db.transaction {
            for index in 0..<count {
                let id = UUID(), at = start + Double(index) * 600
                let kind: InboxKind = index % 2 == 0 ? .article : index % 10 == 1 || index % 10 == 3 ? .task : .idea
                let text = kind == .article ? String(repeating: Self.sentence, count: 40) : "合成记录 \(index)：" + Self.sentence
                var remote: [String: Any] = [
                    "id": id.uuidString, "version": 1, "type": kind == .article ? "article" : "note",
                    "title": "合成记录 \(index)", "body_text": text, "raw_text": text, "captured_at": "2026-12-20T02:00:00Z",
                    "archived": index % 10 == 9, "bookmarked": index % 25 == 0, "read": index % 3 != 0,
                    "processing_policy": "storage_only_v1"
                ]
                if kind == .article {
                    remote["source"] = ["kind": "web", "url": "https://example.com/\(index)", "site_name": "手记"]
                    remote["analysis"] = ["one_line": "只交接未闭环事项", "summary": String(text.prefix(200)),
                                          "key_points": ["写负责人", "写下一步", "隔天复查"]]
                }
                let value: RemoteItem = try wire(RemoteItem.self, remote)
                var row = StoredItem(id: id, createdAt: Date(timeIntervalSince1970: at), kind: kind, text: text,
                                     reminderState: .none, revision: 1, remote: value.details)
                if index % 10 == 1 { row.reminderAt = Date().addingTimeInterval(Double(index % 700) * 3_600 - 86_400) }
                if index % 30 == 3 { row.completedAt = Date(timeIntervalSince1970: at + 300) }
                if index % 10 == 4 {
                    let file = try media.stage(original, id: UUID(), kind: .file, filename: "附件\(index).bin",
                                               mimeType: "application/octet-stream")
                    row.attachments = [file.attachment]
                    try db.exec("INSERT INTO media_assets(id,payload,owner) VALUES(?,?,?)", [
                        .text(file.attachment.id.uuidString), .blob(try encoder.encode(file)), .text("item:" + id.uuidString)
                    ])
                }
                try db.exec("INSERT INTO items VALUES(?,?,?)", [.text(id.uuidString), .number(at), .blob(try encoder.encode(row))])
                try db.exec("INSERT INTO sync_items VALUES(?,?,0)", [.text(id.uuidString), .blob(try encoder.encode(value))])
                if index % 5 == 0 {
                    let snapshot: RemoteSnapshot = try wire(RemoteSnapshot.self, [
                        "id": UUID().uuidString, "item_id": id.uuidString, "coverage": "full", "paragraphs": paragraphs
                    ])
                    try db.exec("INSERT INTO cache VALUES('snapshot',?,?,0,?)", [
                        .text(UUID().uuidString), .text(id.uuidString), .blob(try encoder.encode(snapshot))
                    ])
                }
                if index % 20 == 2 {
                    for turn in 1...6 {
                        let message: RemoteMessage = try wire(RemoteMessage.self, [
                            "id": UUID().uuidString, "item_id": id.uuidString, "seq": turn,
                            "role": turn % 2 == 1 ? "user" : "assistant", "text": String(repeating: Self.sentence, count: 3),
                            "status": "succeeded", "created_at": "2026-12-20T03:00:00Z"
                        ])
                        try db.exec("INSERT INTO cache VALUES('message',?,?,?,?)", [
                            .text(message.id.uuidString), .text(id.uuidString), .number(Double(turn)),
                            .blob(try encoder.encode(message))
                        ])
                    }
                }
                if index % 50 == 6 {
                    var talk = TalkDraft()
                    talk.text = "打了一半的话"
                    try db.exec("INSERT INTO cache VALUES('chatdraft',?,?,0,?)", [
                        .text(id.uuidString), .text(id.uuidString), .blob(try encoder.encode(talk))
                    ])
                }
            }
        }
        try db.exec("PRAGMA wal_checkpoint(TRUNCATE)")
        db.close()
    }

    /// 一份造好的库，建过表结构。
    private func library(_ name: String) async throws -> URL {
        let folder = try folder(name)
        await (try open(folder)).close()
        try seed(folder)
        return folder
    }

    // MARK: - 计时

    private func report(_ name: String, _ value: Double) {
        print(String(format: "PERF %@ %.1f", name, value))
    }

    @discardableResult
    private func time<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T {
        let start = CACurrentMediaTime()
        let result = try await body()
        report(name, (CACurrentMediaTime() - start) * 1000)
        return result
    }

    @MainActor private final class RenderedHome {
        var pager: PagerProxy?
        var tab: Binding<HomeTab>?
        var laidOutToast: UUID?

        var probe: HomePerformanceProbe {
            HomePerformanceProbe(pagerAppeared: { [weak self] pager, tab in
                self?.pager = pager
                self?.tab = tab
            }, toastLaidOut: { [weak self] id in self?.laidOutToast = id })
        }
    }

    @MainActor private final class ReceiptClock { var time: CFTimeInterval? }

    /// 模型写回执代表事务已提交。挂了首页时，另外记下回执有布局和新行进入可见单元格的帧。
    private func capture(_ model: HomeModel, modelReceipt: String, home: RenderedHome? = nil) async throws {
        let previous = model.visibleToast?.id
        let receipt = ReceiptClock()
        withObservationTracking { _ = model.toast } onChange: {
            MainActor.assumeIsolated { receipt.time = CACurrentMediaTime() }
        }
        let start = CACurrentMediaTime()
        let saving = Task { @MainActor in await model.capture() }
        var received: CFTimeInterval?, listed: CFTimeInterval?
        var renderedItem: UUID?
        if let home {
            repeat {
                await Frames().wait(1)
                let frame = CACurrentMediaTime()
                guard let toast = model.visibleToast, toast.id != previous, let id = toast.itemID, toast.action == .captured,
                      home.laidOutToast == toast.id else { continue }
                if received == nil { received = frame }
                if home.pager?.hasVisibleRow(id) == true {
                    listed = frame
                    renderedItem = id
                }
            } while listed == nil && CACurrentMediaTime() - start < 10
        }
        let id = await saving.value
        let item = try XCTUnwrap(id, "收下没有返回记录编号")
        report(modelReceipt, (try XCTUnwrap(receipt.time) - start) * 1000)
        guard home != nil else { return }
        let appeared = try XCTUnwrap(received, "没有观测到对应回执的布局")
        let visible = try XCTUnwrap(listed, "新收下的记录没有进入当前标签的可见列表")
        XCTAssertEqual(renderedItem, item, "列表中进入可见区的是刚收下的记录")
        report("收下到界面出回执-ms", (appeared - start) * 1000)
        report("界面出回执到新行可见-ms", (visible - appeared) * 1000)
        report("收下到新行可见总耗时-ms", (visible - start) * 1000)
    }

    // MARK: - 打开、收下、滚动、查找

    func testHome() async throws {
        let seeded = try await library("local")
        if let out = ProcessInfo.processInfo.environment["FUBIAO_PERF_SEED_OUT"] {
            try FileManager.default.copyItem(at: seeded, to: URL(fileURLWithPath: out))  // 给冷启动用
        }
        // 刚打开、启动后的提醒核对还在跑的时候收下。每次用一份没核对过的库。
        for index in 0..<samples {
            let fresh = root.appendingPathComponent("fresh\(index)")
            try FileManager.default.copyItem(at: seeded, to: fresh)
            let store = try open(fresh)
            let model = HomeModel(store: store, media: InboxMediaService(store: store),
                                  local: UserDefaults(suiteName: fresh.appendingPathComponent("prefs").path)!)
            await model.load()
            await Task.yield()
            model.setText("刚打开就收下")
            try await capture(model, modelReceipt: "刚打开就收下-模型回执-ms")
            await model.drain()
            await store.close()
        }
        let store = try open(seeded)
        let model = HomeModel(store: store, media: InboxMediaService(store: store),
                              local: UserDefaults(suiteName: root.appendingPathComponent("prefs").path)!)
        for _ in 0..<samples { await time("读出全部记录-ms") { await model.load() } }
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.items.count + model.archived.count, count)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let files = AttachmentFiles(media: nil, sync: nil)
        let screen = HomeScreen(model: model, recorder: VoiceRecorder(model: model, microphone: .system),
                                player: AudioPlayer(files: files), syncNotice: nil, active: true, open: { _ in },
                                reschedule: { _ in }, pickTime: { _ in }, covered: false)
        let rendered = RenderedHome()
        await time("首页第一次排版-ms") {
            window.rootViewController = UIHostingController(rootView: screen.environment(\.homePerformanceProbe, rendered.probe))
            window.makeKeyAndVisible()
            await Frames().wait(3)
        }
        await Frames().wait(30)
        let tab = try XCTUnwrap(rendered.tab)
        // 「最近收下」上面还有今天要做的。用「想法」页，刚收下的普通文字就在首屏。
        tab.wrappedValue = .idea
        await Frames().wait(30)

        let captures = Int(ProcessInfo.processInfo.environment["FUBIAO_PERF_CAPTURES"] ?? "") ?? samples  // 抓调用栈时多收几条
        for index in 0..<captures {
            model.setText("性能收下 \(index)")
            model.chooseKind(.idea)
            rendered.laidOutToast = nil
            try await capture(model, modelReceipt: "收下到模型回执-ms", home: rendered)
            await model.drain()
            await Frames().wait(20)
        }
        tab.wrappedValue = .all
        await Frames().wait(30)

        let table = try XCTUnwrap(Self.tables(window).first { table in
            abs(table.convert(table.bounds, to: window).minX) < 1 && table.numberOfRows(inSection: 0) > 0
        }, "没找到首页列表")
        for _ in 0..<samples {
            let top = -table.adjustedContentInset.top
            table.setContentOffset(CGPoint(x: 0, y: top), animated: false)
            await Frames().wait(20)
            var left = 180
            let gaps = await Frames().run {
                let bottom = max(table.contentSize.height - table.bounds.height, top)
                table.setContentOffset(CGPoint(x: 0, y: min(table.contentOffset.y + 40, bottom)), animated: false)
                left -= 1
                return left > 0
            }
            XCTAssertGreaterThan(table.contentOffset.y - top, 3_000, "列表没有真的滚起来")
            report("滚动180帧里掉帧数", Double(gaps.filter { $0 > 0.025 }.count))
            report("滚动最长一帧-ms", (gaps.max() ?? 0) * 1000)
        }

        for (name, word) in [("查找罕见词-ms", "合成记录 \(count - 9)"), ("查找常见词-ms", "负责人"), ("查找没有的词-ms", "不存在的词")] {
            for _ in 0..<samples { _ = try await time(name) { try await store.search(word) } }
        }
        // 打字时上一次查找被取消：主线程不该跟着卡。
        let everything = model.items + model.archived
        _ = await time("主线程上扫全部记录-ms") { HomeList.search(everything, query: "不存在的词", dates: model.dates) }
        for _ in 0..<samples {
            var done = false
            let frames = Task { @MainActor in await Frames().run { !done } }
            let looking = Task { @MainActor in await SearchPage.localHits("不存在的词", in: model) }
            try await Task.sleep(for: .milliseconds(60))
            looking.cancel()
            _ = await looking.value
            await Frames().wait(3)
            done = true
            report("查找被打断时最长一帧-ms", (await frames.value.max() ?? 0) * 1000)
        }
        report("内存占用-MB", Self.footprint())
    }

    // MARK: - 同步拉取

    func testSyncPull() async throws {
        let folder = try folder("paired")
        let store = try open(folder)
        let server = UploadServer()
        let sync = InboxSyncService(store: store, credential: UploadCredentials(), transport: server)
        let preview = try await sync.previewPairing(address: "https://isolated.invalid", code: "ABCD-1234")
        _ = try await sync.confirmPairing(preview, deviceName: "性能", enableReminders: true)
        _ = try await sync.setAuthorization(.allowStorageOnly)
        try seed(folder)
        let ids = (0..<100).map { _ in UUID() }
        for id in ids { await server.seed(id, text: "别处记的") }
        _ = try await sync.syncNow()
        for index in 0..<samples {
            for id in ids { await server.change(id, ["body_text": "别处改的第 \(index) 次"]) }
            _ = try await time("同步拉取100条变更-ms") { try await sync.syncNow() }
            await sync.finishReminderWork()
        }
        let text = try await store.detail(ids[0])?.item.text
        XCTAssertEqual(text, "别处改的第 \(samples - 1) 次", "变更没有真的拉下来")
    }

    // MARK: - 切换和移入账号

    private func spaces(_ folder: URL, _ server: AccountsServer) -> AccountSpaces {
        let tokens = TokenShelf()
        var environment = SpaceEnvironment(root: folder, appID: "app.perf", reminders: PerfReminders(),
                                           credentials: { TokenShelf.Credentials(shelf: tokens, account: $0) },
                                           temporary: folder.appendingPathComponent("tmp"))
        environment.transport = server
        environment.engine = { UnavailableRecordingEngine() }
        environment.defaults = UserDefaults(suiteName: folder.appendingPathComponent("default.prefs").path)!
        environment.suitePrefix = folder.appendingPathComponent("space.").path
        let opened = opened
        environment.opened = { opened.add($0) }
        return AccountSpaces(environment)
    }

    private func signIn(_ spaces: AccountSpaces) async throws {
        let probe = try await spaces.probe(address: "https://accounts.example.invalid")
        _ = try await spaces.signIn(probe, email: "perf@example.invalid", code: AccountsServer.code, inviteCode: nil,
                                    deviceName: "性能", enableReminders: false)
    }

    func testSwitching() async throws {
        let folder = try await library("switching")
        let running = spaces(folder, AccountsServer())
        _ = try await running.library().store.load()
        for _ in 0..<samples {
            try await time("登录切到空账号-ms") {
                try await signIn(running)
                _ = try await running.library().store.load()
            }
            try await time("退出切回大资料库-ms") {
                _ = try await running.signOut(leavingPendingOnDevice: true)
                _ = try await running.library().store.load()
            }
        }
    }

    func testMoving() async throws {
        let moves = Int(ProcessInfo.processInfo.environment["FUBIAO_PERF_MOVES"] ?? "") ?? samples
        let pristine = try await library("pristine")
        for index in 0..<moves {
            let folder = root.appendingPathComponent("moving\(index)")
            try FileManager.default.copyItem(at: pristine, to: folder)
            let running = spaces(folder, AccountsServer())
            _ = try await running.library()
            try await signIn(running)
            let model = AccountModel(access: { running })
            model.movable = try await running.localContentToMove()
            XCTAssertNotNil(model.movable)
            var switchCount = 0
            model.beforeSwitch = { switchCount += 1 }
            var done = false
            var busyFrames = 0
            var idleFrames = 0
            let frames = Task { @MainActor in
                await Frames().run {
                    guard !done else { return false }
                    if model.busy { busyFrames += 1 } else { idleFrames += 1 }
                    return true
                }
            }
            await time("移入账号-ms") {
                let moving = Task { @MainActor in
                    await model.move()
                    done = true
                }
                await Frames().wait(1)
                XCTAssertTrue(model.busy)
                await model.move()
                await moving.value
            }
            report("移入期间最长一帧-ms", (await frames.value.max() ?? 0) * 1000)
            XCTAssertGreaterThan(busyFrames, 0)
            XCTAssertEqual(idleFrames, 0, "移入还没返回时，按钮不能重新启用")
            XCTAssertEqual(switchCount, 1, "重复点移入时，只启动一次")
            XCTAssertFalse(model.busy)
            XCTAssertEqual(model.notice, "已移入 \(count) 条。")
        }
    }

    // MARK: -

    private static func tables(_ view: UIView) -> [UITableView] {
        (view as? UITableView).map { [$0] } ?? view.subviews.flatMap(tables)
    }

    private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return Double(info.phys_footprint) / 1_048_576
    }
}

/// 记得住登记过什么的通知中心。不记的话每条都算登记失败，核对会一直重试，量出来的是重试。
private actor PerfReminders: ReminderCenter {
    private var pending: Set<String> = []
    func access(request: Bool) async throws -> ReminderAccess { .allowed }
    func inventory() -> ReminderInventory { .init(pending: pending, delivered: []) }
    func remove(pending gone: Set<String>, delivered: Set<String>) { pending.subtract(gone) }
    func schedule(id: String, at date: Date) { pending.insert(id) }
}

/// 按屏幕刷新走步子，记每两帧之间实际隔了多久。主线程忙的时候间隔就拉长。
@MainActor private final class Frames: NSObject {
    private var step: (() -> Bool)?
    private var gaps: [CFTimeInterval] = []
    private var last: CFTimeInterval = 0
    private var finished: CheckedContinuation<[CFTimeInterval], Never>?

    func run(_ step: @escaping () -> Bool) async -> [CFTimeInterval] {
        self.step = step
        return await withCheckedContinuation { continuation in
            finished = continuation
            last = CACurrentMediaTime()
            CADisplayLink(target: self, selector: #selector(tick)).add(to: .main, forMode: .common)
        }
    }

    func wait(_ frames: Int) async {
        var left = frames
        _ = await run { left -= 1; return left > 0 }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        gaps.append(now - last)
        last = now
        if step?() == false {
            link.invalidate()
            finished?.resume(returning: gaps)
            finished = nil
        }
    }
}
#endif
