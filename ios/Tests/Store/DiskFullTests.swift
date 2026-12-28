#if os(iOS)
import Foundation
import XCTest
@testable import Fubiao

/// 空间不足。只有 `python3 ios/acceptance.py nospace` 会跑：它把 `Tests/NoSpace/nospace.c` 注入应用进程，
/// 开关文件在时本应用的写入按额度报 `ENOSPC`。平时没有这个环境变量，整组跳过。
final class DiskFullTests: XCTestCase {
    private var flag = ""
    private var temporary: URL!
    private var library: URL { temporary.appendingPathComponent("library", isDirectory: true) }
    private var handoff: ShareHandoff!
    private let clock = UploadClock()
    /// 从现在起步：原件的时间戳是真实时间，时钟设在将来会触发「七天没人认领」的清理。
    private let offset = Date().timeIntervalSince1970 - UploadClock().read().timeIntervalSince1970
    private var now: @Sendable () -> Date {
        let clock = clock, offset = offset
        return { clock.read().addingTimeInterval(offset) }
    }

    /// 能写的字节数从零开始放宽。
    private static let budgets = [0, 1_000, 4_000, 9_000, 20_000, 40_000, 70_000, 130_000, 210_000, 320_000, 600_000]

    override func setUpWithError() throws {
        flag = ProcessInfo.processInfo.environment["FUBIAO_NOSPACE"] ?? ""
        try XCTSkipIf(flag.isEmpty, "要注入空间不足才有意义")
        free()
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        handoff = ShareHandoff(root: temporary.appendingPathComponent("group"), library: "acceptance")
    }

    override func tearDown() async throws {
        guard !flag.isEmpty else { return }
        free()
        for one in opened {
            await one.media.shutDown()
            await one.store.close()
        }
        for one in spaceLibraries.all {
            await one.media.shutDown()
            await one.store.close()
        }
        try FileManager.default.removeItem(at: temporary)
    }

    // MARK: - 开关

    private func fill(_ budget: Int) {
        unlink(flag)
        XCTAssertTrue(FileManager.default.createFile(atPath: flag, contents: Data(String(budget).utf8)))
    }
    private func free() { unlink(flag) }
    private var refused: Int {
        (try? String(contentsOfFile: flag + ".hits", encoding: .utf8))?.split(separator: "\n").count ?? 0
    }

    /// 同一个操作在越来越宽的额度下反复做，直到成功。每次失败后放开空间核对现场；失败必须是注入造成的。
    private func squeeze(_ name: String, _ operation: () async throws -> Void,
                         intact: (Int) async throws -> Void) async throws {
        var failures = 0
        for budget in Self.budgets {
            let before = refused
            fill(budget)
            do {
                try await operation()
                free()
                print("空间不足 \(name)：失败 \(failures) 次，额度 \(budget) 时成功")
                XCTAssertGreaterThan(failures, 0, "\(name)：一次都没失败，注入没起作用")
                return
            } catch {
                free()
                failures += 1
                XCTAssertGreaterThan(refused, before, "\(name)：不是空间不足引起的失败 \(error)")
                try await intact(budget)
            }
        }
        try await operation()
        XCTAssertGreaterThan(failures, 0, "\(name)：一次都没失败，注入没起作用")
        print("空间不足 \(name)：失败 \(failures) 次，腾出空间后成功")
    }

    // MARK: - 资料库

    private var opened: [(store: SQLiteInboxStore, media: InboxMediaService)] = []
    private let engine = FullDiskEngine()

    private func open() throws -> (store: SQLiteInboxStore, media: InboxMediaService) {
        let store = try SQLiteInboxStore(file: library.appendingPathComponent("inbox.sqlite3"), reminders: ShelfReminders(),
                                         notificationPrefix: "isolated.", handoff: nil, now: now)
        let value = (store: store, media: InboxMediaService(store: store, engine: engine))
        opened.append(value)
        return value
    }

    private func source(_ label: String, bytes: Int = 100_000) throws -> URL {
        let url = temporary.appendingPathComponent(UUID().uuidString)
        var data = Data(label.utf8)
        data.append(Data(repeating: 7, count: bytes))
        try data.write(to: url)
        return url
    }

    private func attach(_ media: any InboxCaptureMedia, _ label: String) async throws -> InboxAttachment {
        try await media.importFile(try source(label), id: UUID(), kind: .file, filename: label + ".bin", mimeType: nil)
    }

    /// 原件读得出来且内容与记下的摘要一致。
    private func whole(_ store: SQLiteInboxStore, _ attachments: [InboxAttachment],
                       file: StaticString = #filePath, line: UInt = #line) async {
        for one in attachments {
            guard let url = try? await store.localMediaFile(one), let data = try? Data(contentsOf: url) else {
                return XCTFail("原件读不出来 \(one.filename)", file: file, line: line)
            }
            XCTAssertEqual(Int64(data.count), one.byteCount, file: file, line: line)
        }
    }

    // MARK: - 收录

    func testCaptureKeepsTheDraftAndSavesNothingUntilThereIsRoom() async throws {
        let (store, media) = try open()
        _ = try await store.apply(.capture(id: UUID(), draft: InboxDraft(text: "原来就有")))
        let draft = InboxDraft(text: String(repeating: "满盘时写的。", count: 2_000),
                               attachments: [try await attach(media, "草稿附件")])
        try await store.saveDraft(draft)
        let id = UUID()
        try await squeeze("收下") {
            _ = try await store.apply(.capture(id: id, draft: draft))
        } intact: { budget in
            let now = try await store.load()
            XCTAssertEqual(now.items.map(\.text), ["原来就有"], "额度 \(budget)：报了失败却已经收下")
            XCTAssertEqual(now.draft, draft, "额度 \(budget)：输入变了")
            await self.whole(store, now.draft.attachments)
        }
        let after = try await store.load()
        XCTAssertEqual(after.items.count, 2)
        XCTAssertEqual(after.items.filter { $0.id == id }.map(\.text), [draft.text])
        XCTAssertEqual(after.draft, InboxDraft())
        await whole(store, after.items.first { $0.id == id }?.attachments ?? [])
    }

    func testSavingADraftNeverDamagesThePreviousOne() async throws {
        let (store, _) = try open()
        try await store.saveDraft(InboxDraft(text: "上一版"))
        let next = InboxDraft(text: String(repeating: "新的一版。", count: 3_000))
        try await squeeze("存草稿") {
            try await store.saveDraft(next)
        } intact: { _ in
            let draft = try await store.load().draft
            XCTAssertEqual(draft.text, "上一版")
        }
        let draft = try await store.load().draft
        XCTAssertEqual(draft, next)
    }

    /// 满盘时重新打开应用，已经收下的内容要看得见。
    /// 还剩一点空间时能打开、能读；一个字节都不剩时 SQLite 建不出读库要用的索引文件，打开失败、
    /// 原样不动，腾出空间后照常。
    func testOpeningWithNoRoomLeavesTheLibraryIntact() async throws {
        let (first, media) = try open()
        let draft = InboxDraft(text: "带原件的记录", attachments: [try await attach(media, "附件")])
        _ = try await first.apply(.capture(id: UUID(), draft: draft))  // 带撤销凭证
        try await first.saveDraft(InboxDraft(text: "写到一半"))
        await media.shutDown()
        await first.close()
        clock.advance(3_600)  // 撤销期已过，打开时会清理它

        func readEverything() async throws {
            let (store, _) = try open()
            let snapshot = try await store.load()
            XCTAssertEqual(snapshot.items.map(\.text), ["带原件的记录"])
            XCTAssertEqual(snapshot.draft.text, "写到一半")
            await whole(store, snapshot.items.first?.attachments ?? [])
            await store.close()
        }
        defer { free() }
        fill(1_000)  // 清理过期撤销的那次写入放不下
        try await readEverything()
        XCTAssertGreaterThan(refused, 0, "清理没有碰到空间不足")
        let full = "手机存储空间满了，浮标暂时打不开。记录都还在，腾出一点空间后点「重新打开」。"
        fill(0)
        XCTAssertThrowsError(try open()) { error in
            guard case StoreError.database(13) = error else { return XCTFail(String(reflecting: error)) }
            XCTAssertEqual(openFailureMessage(error), full)
        }
        free()
        try await readEverything()

        // 索引和日志文件不在、又建不出来时，SQLite 只说“打不开”。
        for suffix in ["-shm", "-wal"] {
            try? FileManager.default.removeItem(at: library.appendingPathComponent("inbox.sqlite3" + suffix))
        }
        fill(0)
        XCTAssertThrowsError(try open()) { error in
            guard case StoreError.database(let status) = error else { return XCTFail(String(reflecting: error)) }
            XCTAssertEqual(status & 0xff, 14, "这一段要测的是“打不开”那一支")
            XCTAssertEqual(openFailureMessage(error), full)
        }
        free()
        try await readEverything()
    }

    func testAddingAnAttachmentLeavesTheSourceAlone() async throws {
        let (store, media) = try open()
        let picked = try source("选来的文件", bytes: 250_000)
        let original = try Data(contentsOf: picked)
        let id = UUID()
        try await squeeze("加附件") {
            _ = try await media.importFile(picked, id: id, kind: .file, filename: "选来的.bin", mimeType: nil)
        } intact: { _ in
            XCTAssertEqual(try Data(contentsOf: picked), original)
            let left = try await media.recoverableMedia()
            XCTAssertEqual(left.count, 0, "报了失败却留下了半个原件")
        }
        let left = try await media.recoverableMedia()
        XCTAssertEqual(left.map(\.attachment.id), [id])
        await whole(store, left.map(\.attachment))
    }

    // MARK: - 录音

    func testStartingARecordingWhileFullFailsCleanly() async throws {
        let (store, media) = try open()
        fill(0)
        do {
            _ = try await media.startRecording()
            XCTFail("没有空间时不该开始录音")
        } catch {}
        free()
        let left = try await media.recoverableMedia()
        XCTAssertEqual(left.count, 0)
        let recording = try await media.startRecording()  // 腾出空间后照常
        try await media.cancelRecording(recording)
        _ = store
    }

    func testSealingARecordingKeepsTheAudioUntilThereIsRoom() async throws {
        let (store, media) = try open()
        let id = try await media.startRecording()
        let folder = store.mediaFiles.recordingFolder(id)
        let audio = FullDiskEngine.content
        try await squeeze("录音封存") {
            _ = try await media.finishRecording(id, reflection: .saveOnly)
        } intact: { budget in
            let kept = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            XCTAssertTrue(kept.contains { (try? Data(contentsOf: $0)) == audio }, "额度 \(budget)：录音原件没了")
        }
        let left = try await media.recoverableMedia()
        XCTAssertEqual(left.map(\.attachment.id), [id])
        let sealed = try await store.localMediaFile(left[0].attachment)
        XCTAssertEqual(try Data(contentsOf: sealed), audio)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    /// 封存失败后杀掉应用，空间快满时重开不能丢录音，腾出空间后找得回来。
    func testAnUnsealedRecordingSurvivesRelaunchingWhileFull() async throws {
        var step = "开始录音"
        do {
            let (first, recorder) = try open()
            let id = try await recorder.startRecording()
            fill(0)
            step = "满盘封存"
            do {
                _ = try await recorder.finishRecording(id, reflection: .saveOnly)
                XCTFail("没有空间时不该封存成功")
            } catch {}
            step = "关库"
            await recorder.shutDown()
            await first.close()
            step = "快满时重开"
            fill(1_000)  // 一个字节都不剩时库打不开，见上一个用例
            let (store, media) = try open()
            step = "快满时找回"
            let whileFull = try await media.recoverableMedia()
            XCTAssertEqual(whileFull.count, 0)
            free()
            step = "腾出空间后找回"
            let left = try await media.recoverableMedia()
            XCTAssertEqual(left.map(\.attachment.id), [id])
            step = "读原件"
            let sealed = try await store.localMediaFile(left[0].attachment)
            XCTAssertEqual(try Data(contentsOf: sealed), FullDiskEngine.content)
        } catch { XCTFail("\(step)：\(String(reflecting: error))") }
    }

    // MARK: - 分享

    private func commitShare(_ id: UUID) throws -> ShareManifest {
        let files = try (1...2).map { index in
            try handoff.stage(try source("分享原件\(index)"), submission: id, kind: "file",
                              filename: "分享\(index).bin", mimeType: "application/octet-stream")
        }
        let manifest = ShareManifest(id: id, library: "acceptance", capturedAt: now(), texts: ["分享的话"], files: files)
        try handoff.commit(manifest)
        return manifest
    }

    func testImportingAShareKeepsTheEntryUntilItIsStored() async throws {
        let (store, media) = try open()
        let importer = ShareImporter(handoff: handoff, store: store, media: media)
        _ = try commitShare(UUID())
        struct NotImported: Error {}
        try await squeeze("分享导入") {
            guard await importer.run().imported == 1 else { throw NotImported() }
        } intact: { budget in
            XCTAssertEqual(try handoff.entries().count, 1, "额度 \(budget)：交接件没了")
            let items = try await store.load().items
            XCTAssertEqual(items.count, 0, "额度 \(budget)：报了失败却已经收下")
        }
        _ = await importer.run()
        let items = try await store.load().items
        XCTAssertEqual(items.map(\.text), ["分享的话"])
        XCTAssertEqual(items.first?.attachments.count, 2)
        await whole(store, items.first?.attachments ?? [])
        XCTAssertEqual(try handoff.entries().count, 0)
    }

    /// 分享面板这一侧：写不下时停在面板里说原因，不显示已收下。
    @MainActor func testTheSharePanelNeverSaysSavedWhenItCouldNotWrite() async throws {
        let session = ShareSession(handoff: handoff,
                                   providers: [NSItemProvider(contentsOf: try source("面板原件"))!])
        await session.load()
        XCTAssertTrue(session.canSave)
        struct NotSaved: Error {}
        try await squeeze("分享面板收下") {
            await session.save()
            guard case .saved = session.phase else { throw NotSaved() }
        } intact: { budget in
            XCTAssertEqual(session.phase, .editing, "额度 \(budget)")
            XCTAssertNotNil(session.error, "额度 \(budget)：没说原因")
            XCTAssertEqual(try handoff.entries().count, 0, "额度 \(budget)")
            XCTAssertTrue(session.canSave, "额度 \(budget)：不能再试了")
        }
        XCTAssertEqual(try handoff.entries().count, 1)
    }

    // MARK: - 别处删掉的记录

    /// 删除到达、选保留本机版本时盘满：原件一份不少，没有无主文件，腾出空间接着做。
    func testKeepingTheLocalVersionLosesNothingWhileFull() async throws {
        let (store, media) = try open()
        let remote = UploadServer()
        let sync = InboxSyncService(store: store, credential: UploadCredentials(), transport: remote)
        let preview = try await sync.previewPairing(address: "https://isolated.invalid", code: "ABCD-1234")
        _ = try await sync.confirmPairing(preview, deviceName: "测试", enableReminders: true)
        _ = try await sync.setAuthorization(.allowStorageOnly)
        // 假服务器单个附件上限 1000 字节。
        let original = try await media.importFile(try source("原件", bytes: 600), id: UUID(), kind: .file,
                                                  filename: "原件.bin", mimeType: nil)
        let id = UUID()
        _ = try await store.apply(.capture(id: id, draft: InboxDraft(text: "带附件", attachments: [original])))
        clock.advance(30)
        let uploaded = try await sync.syncNow()
        XCTAssertEqual(uploaded.pending.map(\.intent), [], "这条记录和附件应当先传完")
        await remote.setOffline(true)
        let row = try await store.detail(id)
        _ = try await store.apply(.edit(item: try XCTUnwrap(row).item, text: "改过的"), undoWindow: 4)
        clock.advance(30)
        await remote.delete(id)
        await remote.setOffline(false)

        struct NotYet: Error {}
        try await squeeze("别处删除到达") {
            guard try await !sync.syncNow().conflicts.isEmpty else { throw NotYet() }
        } intact: { budget in
            await whole(store, [original])
        }
        let status = try await sync.status()
        let conflict = try XCTUnwrap(status.conflicts.first)
        XCTAssertEqual(conflict.files, [original])

        try await squeeze("保留本机版本") {
            _ = try await sync.resolve(conflict, choosing: .keepLocal)
        } intact: { budget in
            let now = try await sync.status()
            XCTAssertEqual(now.conflicts, [conflict], "额度 \(budget)：选择没了")
            await whole(store, [original])
            let loose = try await media.recoverableMedia()
            XCTAssertEqual(loose, [], "额度 \(budget)：留下了无主文件")
        }
        let items = try await store.load().items
        XCTAssertEqual(items.map(\.text), ["改过的"])
        await whole(store, items.first?.attachments ?? [])
        let loose = try await media.recoverableMedia()
        XCTAssertEqual(loose, [])
        let ready = try FileManager.default.contentsOfDirectory(
            atPath: library.appendingPathComponent("CaptureMedia-v1/ready").path)
        XCTAssertEqual(Set(ready.compactMap(UUID.init(uuidString:))), Set(items.flatMap(\.attachments).map(\.id)))
    }

    // MARK: - 移入账号

    private let server = AccountsServer()
    private let tokens = TokenShelf()
    private let reminders = ShelfReminders()
    private let spaceLibraries = OpenedLibraries()

    private func spaces() -> AccountSpaces {
        let tokens = tokens
        var environment = SpaceEnvironment(root: library, appID: "app.test", reminders: reminders,
                                           credentials: { TokenShelf.Credentials(shelf: tokens, account: $0) },
                                           temporary: temporary.appendingPathComponent("tmp"))
        environment.transport = server
        environment.engine = { UnavailableRecordingEngine() }
        environment.handoff = handoff
        environment.defaults = UserDefaults(suiteName: temporary.appendingPathComponent("default.prefs").path)!
        environment.suitePrefix = temporary.appendingPathComponent("space.").path
        environment.now = now
        let opened = spaceLibraries
        environment.opened = { opened.add($0) }
        return AccountSpaces(environment)
    }

    private func standard() throws -> SQLiteInboxStore {
        try SQLiteInboxStore(file: library.appendingPathComponent("inbox.sqlite3"), reminders: ShelfReminders(),
                             notificationPrefix: "unused.")
    }

    func testMovingIntoAnAccountLosesNothingWhileFull() async throws {
        let running = spaces()
        let local = try await running.library()
        for name in ["甲", "乙", "丙"] {
            _ = try await local.store.apply(.capture(id: UUID(), draft: InboxDraft(
                text: name, attachments: [try await attach(local.media, name)])))
            clock.advance(10)
        }
        try await local.store.saveDraft(InboxDraft(text: "草稿", attachments: [try await attach(local.media, "草稿")]))
        let loose = try await attach(local.media, "散件")
        let probe = try await running.probe(address: "https://accounts.example.invalid")
        _ = try await running.signIn(probe, email: "a@example.invalid", code: AccountsServer.code, inviteCode: nil,
                                     deviceName: "测试机", enableReminders: true)

        func held(_ store: SQLiteInboxStore) async throws -> (records: [String], draft: String) {
            let snapshot = try await store.load()
            await whole(store, snapshot.items.flatMap(\.attachments) + snapshot.draft.attachments)
            return (snapshot.items.map(\.text), snapshot.draft.text)
        }
        try await squeeze("移入账号") {
            _ = try await running.moveLocalContent()
        } intact: { budget in
            let source = try self.standard()
            let before = try await held(source)
            await source.close()
            let after = try await held(try await running.library().store)
            XCTAssertEqual(Set(before.records + after.records), ["甲", "乙", "丙"], "额度 \(budget)：记录丢了")
            XCTAssertEqual(after.records.count, Set(after.records).count, "额度 \(budget)：账号里重复了")
            XCTAssertTrue(before.draft == "草稿" || after.draft == "草稿", "额度 \(budget)：草稿丢了")
        }
        let account = try await running.library()
        let moved = try await held(account.store)
        XCTAssertEqual(moved.records.sorted(), ["甲", "乙", "丙"].sorted())
        XCTAssertEqual(moved.draft, "草稿")
        let source = try standard()
        let left = try await held(source)
        await source.close()
        XCTAssertEqual(left.records, [])
        let recoverable = try await account.media.recoverableMedia()
        XCTAssertEqual(recoverable.map(\.attachment.id), [loose.id])
        await whole(account.store, recoverable.map(\.attachment))
    }
}

/// 录音引擎替身：开始时把一段内容写进文件，和真引擎一样受空间限制。
private actor FullDiskEngine: RecordingEngine {
    static let content = Data(repeating: 0x5a, count: 180_000)
    private var running = false

    func requestPermission() async -> Bool { true }
    func start(writingTo file: URL, interrupted: @escaping @Sendable () -> Void) async throws {
        try Self.content.write(to: file)
        running = true
    }
    func reading() -> RecordingReading? { running ? .init(elapsed: 3, level: 0.5) : nil }
    func stop() { running = false }
}
#endif
