import XCTest
@testable import Fubiao

actor SilentReminderCenter: ReminderCenter {
    func access(request: Bool) -> ReminderAccess { .denied }
    func inventory() -> ReminderInventory { .init(pending: [], delivered: []) }
    func remove(pending: Set<String>, delivered: Set<String>) {}
    func schedule(id: String, at date: Date) {}
}

private struct Interrupted: Error {}

/// 在指定的第几次导入原件时中断。
private actor FaultyMedia: InboxCaptureMedia {
    private let real: InboxMediaService
    private var calls = 0
    var failOnCall: Int?
    private let before: @Sendable () async -> Void

    init(_ real: InboxMediaService, failOnCall: Int?, before: @escaping @Sendable () async -> Void = {}) {
        self.real = real
        self.failOnCall = failOnCall
        self.before = before
    }

    func importFile(_ url: URL, id: UUID, kind: InboxAttachmentKind, filename: String?,
                    mimeType: String?) async throws -> InboxAttachment {
        calls += 1
        if calls == failOnCall { throw Interrupted() }
        await before()
        return try await real.importFile(url, id: id, kind: kind, filename: filename, mimeType: mimeType)
    }

    func recoverableMedia() async throws -> [CaptureRecovery] { try await real.recoverableMedia() }
    func discardMedia(_ id: UUID) async throws { try await real.discardMedia(id) }
    func localFile(for attachment: InboxAttachment) async throws -> URL { try await real.localFile(for: attachment) }
    func startRecording() async throws -> UUID { try await real.startRecording() }
    func currentRecording() async -> InboxRecording? { await real.currentRecording() }
    func finishRecording(_ id: UUID, reflection: CaptureReflection) async throws -> InboxAttachment {
        try await real.finishRecording(id, reflection: reflection)
    }
    func cancelRecording(_ id: UUID) async throws { try await real.cancelRecording(id) }
    func setReflection(on itemID: UUID, to choice: CaptureReflection) async throws -> InboxSnapshot {
        try await real.setReflection(on: itemID, to: choice)
    }
}

private actor FaultyStore: ShareAccepting {
    enum Point { case beforeAccept, afterAccept }
    private let real: SQLiteInboxStore
    private let point: Point

    init(_ real: SQLiteInboxStore, failing point: Point) {
        self.real = real
        self.point = point
    }

    func hasImported(_ id: UUID) async throws -> Bool { try await real.hasImported(id) }

    func acceptShare(id: UUID, draft: InboxDraft, capturedAt: Date) async throws {
        if point == .beforeAccept { throw Interrupted() }
        try await real.acceptShare(id: id, draft: draft, capturedAt: capturedAt)
        throw Interrupted()
    }
}

final class ShareImporterTests: XCTestCase {
    private var root: URL!
    private var handoff: ShareHandoff!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("fubiao-import-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        handoff = ShareHandoff(root: root.appendingPathComponent("group"), library: "acceptance")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// 重开数据库，相当于杀掉应用再启动。
    private func open(_ name: String = "inbox") throws -> (SQLiteInboxStore, InboxMediaService) {
        let folder = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = try SQLiteInboxStore(file: folder.appendingPathComponent("inbox.sqlite3"),
                                         reminders: SilentReminderCenter(), notificationPrefix: "isolated.", handoff: nil)
        addTeardownBlock { await store.close() }
        return (store, InboxMediaService(store: store, engine: UnavailableRecordingEngine()))
    }

    private func share(files contents: [String] = [], texts: [String] = [], links: [String] = [],
                       note: String? = nil, kind: String? = nil, reflection: String? = nil,
                       title: String? = nil) throws -> ShareManifest {
        let id = UUID()
        let files = try contents.enumerated().map { index, content in
            let url = root.appendingPathComponent("source-\(id.uuidString)-\(index)")
            try Data(content.utf8).write(to: url)
            return try handoff.stage(url, submission: id, kind: index == 0 ? "image" : "file",
                                     filename: index == 0 ? "照片.jpg" : "文件\(index).pdf",
                                     mimeType: index == 0 ? "image/jpeg" : "application/pdf")
        }
        var manifest = ShareManifest(id: id, library: "acceptance", capturedAt: Date(timeIntervalSinceReferenceDate: 800_000_000),
                                     texts: texts, links: links, files: files)
        manifest.title = title
        manifest.note = note
        manifest.selectedKind = kind
        manifest.reflection = reflection
        try handoff.commit(manifest)
        return manifest
    }

    private func assertImportedOnce(_ manifest: ShareManifest, _ store: SQLiteInboxStore, _ media: InboxMediaService,
                                    line: UInt = #line) async throws {
        let snapshot = try await store.load()
        XCTAssertEqual(snapshot.items.map(\.id), [manifest.id], line: line)
        XCTAssertEqual(snapshot.items.first?.attachments.map(\.id), manifest.files.map(\.id), line: line)
        for attachment in snapshot.items.first?.attachments ?? [] {
            let file = try await media.localFile(for: attachment)
            XCTAssertEqual(try Data(contentsOf: file).count, Int(attachment.byteCount), line: line)
        }
        XCTAssertTrue(try handoff.entries().isEmpty, "提交后交接件应清掉", line: line)
        let recoverable = try await media.recoverableMedia()
        XCTAssertTrue(recoverable.isEmpty, "不应留下无主原件", line: line)
        let queued = try await store.queuedIntents(itemID: manifest.id)
        XCTAssertEqual(queued.count, 1, line: line)
    }

    func testSharedTitleSurvivesImportAndReopen() async throws {
        let manifest = try share(links: ["https://example.com/a"], title: "一篇网页的标题")
        let (store, media) = try open()
        let report = await ShareImporter(handoff: handoff, store: store, media: media).run()
        XCTAssertEqual(report, ShareImportReport(imported: 1))
        let (reopened, _) = try open()
        let item = try await reopened.load().items.first
        XCTAssertEqual(item?.title, "一篇网页的标题")
        XCTAssertEqual(item?.text, "https://example.com/a", "标题不混进原文")
    }

    func testImportsOneRecordKeepingOriginalTextAndNoteApart() async throws {
        let manifest = try share(files: ["图", "pdf"], texts: ["分享的原文"], links: ["https://example.com/a"],
                                 note: "我的备注", kind: "task", reflection: "requestReflection")
        let (store, media) = try open()
        let report = await ShareImporter(handoff: handoff, store: store, media: media).run()
        XCTAssertEqual(report, ShareImportReport(imported: 1))
        XCTAssertNil(report.message)
        let loaded = try await store.load()
        let item = try XCTUnwrap(loaded.items.first)
        XCTAssertEqual(item.text, "分享的原文\n\nhttps://example.com/a")
        XCTAssertEqual(item.shareNote, "我的备注")
        XCTAssertEqual(item.kind, .task)
        XCTAssertNil(item.reminderAt, "分享里的内容不自动定提醒")
        XCTAssertEqual(item.reflection, .requestReflection)
        XCTAssertEqual(item.createdAt, manifest.capturedAt)
        XCTAssertEqual(item.attachments.map(\.filename), ["照片.jpg", "文件1.pdf"])
        XCTAssertEqual(item.attachments.map(\.kind), [.image, .file])
        try await assertImportedOnce(manifest, store, media)
    }

    func testAttachmentOnlyShareKeepsEmptyText() async throws {
        let manifest = try share(files: ["只有图"])
        let (store, media) = try open()
        let report = await ShareImporter(handoff: handoff, store: store, media: media).run()
        XCTAssertEqual(report, ShareImportReport(imported: 1))
        let loaded = try await store.load()
        XCTAssertEqual(loaded.items.first?.text, "")
        XCTAssertEqual(loaded.items.first?.kind, .note)
        try await assertImportedOnce(manifest, store, media)
    }

    func testEveryInterruptedStepResumesIntoExactlyOneRecord() async throws {
        enum Step { case firstFile, secondFile, thirdFile, beforeAccept, afterAccept }
        for step in [Step.firstFile, .secondFile, .thirdFile, .beforeAccept, .afterAccept] {
            let manifest = try share(files: ["一", "二", "三"], texts: ["原文"])
            let name = "db-\(step)"
            do {
                let (store, media) = try open(name)
                let failingMedia = FaultyMedia(media, failOnCall: [Step.firstFile: 1, .secondFile: 2, .thirdFile: 3][step])
                var failingStore: any ShareAccepting = store
                if step == .beforeAccept { failingStore = FaultyStore(store, failing: .beforeAccept) }
                if step == .afterAccept { failingStore = FaultyStore(store, failing: .afterAccept) }
                let report = await ShareImporter(handoff: handoff, store: failingStore, media: failingMedia).run()
                XCTAssertEqual(report.failed, 1, "\(step)")
                XCTAssertEqual(try handoff.entries().count, 1, "\(step)：中断时交接件必须保留")
                let count = try await store.load().items.count
                XCTAssertEqual(count, step == .afterAccept ? 1 : 0, "\(step)")
            }
            let (store, media) = try open(name)
            let importer = ShareImporter(handoff: handoff, store: store, media: media)
            let report = await importer.run()
            XCTAssertEqual(report.remaining, 0, "\(step)")
            try await assertImportedOnce(manifest, store, media)
            let again = await importer.run()
            XCTAssertEqual(again, ShareImportReport(), "\(step)")
        }
    }

    func testHalfRemovedHandoffAfterCommitIsCleanedNotReimported() async throws {
        let manifest = try share(files: ["一"])
        let (store, media) = try open()
        _ = await ShareImporter(handoff: handoff, store: FaultyStore(store, failing: .afterAccept), media: media).run()
        let directory = try XCTUnwrap(handoff.entries().first)
        try FileManager.default.removeItem(at: directory.appendingPathComponent("manifest.json"))
        let report = await ShareImporter(handoff: handoff, store: store, media: media).run()
        XCTAssertEqual(report, ShareImportReport())
        try await assertImportedOnce(manifest, store, media)
    }

    /// 首页先显示、导入在后台跑，靠的是导入卡住时主库照常读写。
    func testSlowImportLeavesReadingAndCapturingAvailable() async throws {
        let manifest = try share(files: ["很大的附件"])
        let (store, media) = try open()
        let (entered, enter) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        let slow = FaultyMedia(media, failOnCall: nil) {
            enter.yield()
            for await _ in gate { break }
        }
        let importer = ShareImporter(handoff: handoff, store: store, media: slow)
        let running = Task { await importer.run() }
        for await _ in entered { break }

        let typed = UUID()
        var draft = InboxDraft()
        draft.text = "导入还没完时记的一句"
        _ = try await store.apply(.capture(id: typed, draft: draft))
        let during = try await store.load()
        XCTAssertEqual(during.items.map(\.id), [typed])
        XCTAssertEqual(try handoff.entries().count, 1, "导完之前交接件还在")

        release.yield()
        let report = await running.value
        XCTAssertEqual(report, ShareImportReport(imported: 1))
        let after = try await store.load()
        XCTAssertEqual(Set(after.items.map(\.id)), [typed, manifest.id])
    }

    func testConcurrentAndRepeatedRunsWriteOnce() async throws {
        let manifest = try share(files: ["一", "二"], texts: ["原文"])
        let (store, media) = try open()
        let importer = ShareImporter(handoff: handoff, store: store, media: media)
        async let first = importer.run()
        async let second = importer.run()
        async let third = importer.run()
        let reports = await [first, second, third]
        XCTAssertEqual(reports.map(\.imported).reduce(0, +), 1)
        XCTAssertEqual(reports.map(\.remaining).reduce(0, +), 0)
        try await assertImportedOnce(manifest, store, media)
        // 扩展对同一编号再提交一次（导入后才回来点了第二下）：凭证挡住。
        let source = root.appendingPathComponent("again")
        try Data("一".utf8).write(to: source)
        var copy = manifest
        copy.files = [try handoff.stage(source, submission: manifest.id, id: manifest.files[0].id, kind: "image",
                                        filename: "照片.jpg", mimeType: "image/jpeg")]
        try handoff.commit(copy)
        let report = await importer.run()
        XCTAssertEqual(report, ShareImportReport())
        try await assertImportedOnce(manifest, store, media)
    }

    func testOneBadSubmissionDoesNotBlockTheOthers() async throws {
        let good = try share(files: ["好的"])
        let broken = try share(files: ["坏的"])
        let newer = try share(texts: ["以后版本"])
        let committed = handoff.root.appendingPathComponent("committed")
        try FileManager.default.removeItem(at: handoff.fileURL(in: committed.appendingPathComponent(broken.id.uuidString),
                                                               broken.files[0].id))
        try Data(#"{"version":3,"id":"x"}"#.utf8)
            .write(to: committed.appendingPathComponent(newer.id.uuidString + "/manifest.json"))
        let foreign = ShareHandoff(root: handoff.root, library: "personal")
        let other = ShareManifest(id: UUID(), library: "personal", capturedAt: Date(), texts: ["陌生库"])
        try foreign.commit(other)

        let (store, media) = try open()
        let report = await ShareImporter(handoff: handoff, store: store, media: media).run()
        XCTAssertEqual(report, ShareImportReport(imported: 1, newer: 1, foreign: 1, damaged: 1))
        XCTAssertEqual(report.remaining, 3)
        XCTAssertEqual(report.message, "还有 3 份分享没进来，原件已保留：1 份来自更新版本，请更新浮标，1 份属于另一个资料库，1 份不完整或读不了。")
        let ids = try await store.load().items.map(\.id)
        XCTAssertEqual(ids, [good.id], "陌生库的内容不能写进来")
        XCTAssertEqual(Set(try handoff.entries().map(\.lastPathComponent)),
                       [broken.id.uuidString, newer.id.uuidString, other.id.uuidString])
    }

    func testFirstVersionManifestImports() async throws {
        let envelope = ShareEnvelope(version: 1, id: UUID(), library: "acceptance", capturedAt: Date(), text: "旧扩展写的")
        try handoff.publish(envelope)
        let (store, media) = try open()
        let report = await ShareImporter(handoff: handoff, store: store, media: media).run()
        XCTAssertEqual(report, ShareImportReport(imported: 1))
        let loaded = try await store.load()
        XCTAssertEqual(loaded.items.map(\.text), ["旧扩展写的"])
        XCTAssertTrue(try handoff.entries().isEmpty)
    }
}
