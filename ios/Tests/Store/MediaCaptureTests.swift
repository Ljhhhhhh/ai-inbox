import AVFoundation
import XCTest
@testable import Fubiao

private actor MediaTestReminders: ReminderCenter {
    func access(request: Bool) async throws -> ReminderAccess { .allowed }
    func inventory() -> ReminderInventory { .init(pending: [], delivered: []) }
    func remove(pending: Set<String>, delivered: Set<String>) {}
    func schedule(id: String, at date: Date) {}
}

private extension SQLiteInboxStore {
    // The connection is confined to the actor; tests must not reach around it.
    func execute(_ sql: String) throws { try db.exec(sql) }
}

private final class MediaTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_850_000_000)
    func read() -> Date { lock.withLock { date } }
    func advance(_ seconds: Double) { lock.withLock { date.addTimeInterval(seconds) } }
}

private actor FakeRecordingEngine: RecordingEngine {
    var allowed = true
    var elapsed: TimeInterval = 2
    private var running = false
    private var interrupted: (@Sendable () -> Void)?
    private var content = Data("synthetic-audio".utf8)

    func configure(allowed: Bool = true, elapsed: TimeInterval = 2, content: Data? = nil) {
        self.allowed = allowed
        self.elapsed = elapsed
        if let content { self.content = content }
    }
    func requestPermission() async -> Bool { allowed }
    func start(writingTo file: URL, interrupted: @escaping @Sendable () -> Void) async throws {
        try content.write(to: file)
        running = true
        self.interrupted = interrupted
    }
    func reading() -> RecordingReading? { running ? .init(elapsed: elapsed, level: 0.5) : nil }
    func stop() { running = false }
    func interrupt(notify: Bool) {
        running = false
        if notify { interrupted?() }
    }
}

/// Holds a copy in progress until released, the way a very large original would.
private final class StagingGate: @unchecked Sendable {
    private let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var held = true
    func block() {
        guard lock.withLock({ held }) else { return }
        entered.signal()
        _ = release.wait(timeout: .now() + 10)
    }
    func waitUntilEntered() -> Bool { entered.wait(timeout: .now() + 5) == .success }
    func open() {
        lock.withLock { held = false }
        release.signal()
        release.signal()
    }
}

final class MediaCaptureTests: XCTestCase {
    private var root: URL!
    private var file: URL { root.appendingPathComponent("library/inbox.sqlite") }
    private var media: URL { root.appendingPathComponent("library/CaptureMedia-v1") }
    private let clock = MediaTestClock()
    private let engine = FakeRecordingEngine()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("library"), withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func open() throws -> (SQLiteInboxStore, InboxMediaService) {
        let clock = clock
        let store = try SQLiteInboxStore(file: file, reminders: MediaTestReminders(), notificationPrefix: "isolated.",
                                         now: { clock.read() })
        addTeardownBlock { await store.close() }
        return (store, InboxMediaService(store: store, engine: engine))
    }

    private func source(_ text: String, name: String = "原件.txt") throws -> URL {
        let folder = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func importText(_ service: InboxMediaService, _ text: String, id: UUID = UUID()) async throws -> InboxAttachment {
        try await service.importFile(source(text), id: id, kind: .file, filename: nil, mimeType: nil)
    }

    private func assertThrows(_ expected: CaptureMediaError, file: StaticString = #filePath, line: UInt = #line,
                              _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch let error as CaptureMediaError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
        }
    }

    func testRecordingStartsWhileALargeFileIsStillBeingCopied() async throws {
        let (store, _) = try open()
        let gate = StagingGate()
        let service = InboxMediaService(store: store, engine: engine, willStage: { gate.block() })
        let id = UUID()
        let file = try source("很大的原件")
        let copying = Task { try await service.importFile(file, id: id, kind: .file, filename: nil, mimeType: nil) }
        let entered = await Task.detached { gate.waitUntilEntered() }.value
        XCTAssertTrue(entered)

        let began = Date()
        let recording = try await service.startRecording()
        XCTAssertLessThan(Date().timeIntervalSince(began), 3, "the copy must not hold the service")
        try await service.cancelRecording(recording)

        // The same identity again, and a discard, both wait their turn behind the copy.
        async let repeated = service.importFile(file, id: id, kind: .file, filename: nil, mimeType: nil)
        let other = try source("同一标识的另一份内容")
        async let changed = service.importFile(other, id: id, kind: .file, filename: nil, mimeType: nil)
        try await Task.sleep(nanoseconds: 100_000_000)
        gate.open()
        let first = try await copying.value, second = try? await repeated
        var rejected: CaptureMediaError?
        do { _ = try await changed } catch { rejected = error as? CaptureMediaError }
        XCTAssertEqual(rejected, .changed)
        if let second { XCTAssertEqual(second, first) }
        let url = try await service.localFile(for: first)
        XCTAssertEqual(try Data(contentsOf: url), Data("很大的原件".utf8))
    }

    func testDiscardingDuringAnImportLeavesNothingBehind() async throws {
        let (store, _) = try open()
        let gate = StagingGate()
        let service = InboxMediaService(store: store, engine: engine, willStage: { gate.block() })
        let id = UUID()
        let file = try source("马上丢掉")
        let copying = Task { try await service.importFile(file, id: id, kind: .file, filename: nil, mimeType: nil) }
        let entered = await Task.detached { gate.waitUntilEntered() }.value
        XCTAssertTrue(entered)
        let discarding = Task { try await service.discardMedia(id) }
        try await Task.sleep(nanoseconds: 100_000_000)
        gate.open()
        _ = try await copying.value
        try await discarding.value
        let left = try await service.recoverableMedia()
        XCTAssertTrue(left.isEmpty)
    }

    func testImportIsIdempotentAndNeverOverwritesDifferentContent() async throws {
        let (_, service) = try open()
        let id = UUID()
        let first = try await importText(service, "第一版", id: id)
        XCTAssertEqual(first.mimeType, "text/plain")
        XCTAssertEqual(first.byteCount, 9)
        let again = try await importText(service, "第一版", id: id)
        XCTAssertEqual(again, first)
        await assertThrows(.changed) { _ = try await self.importText(service, "另一版", id: id) }
        let url = try await service.localFile(for: first)
        XCTAssertEqual(url.pathExtension, "txt")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "第一版")

        // A lost original can be restored by the same content, never by different content.
        try FileManager.default.removeItem(at: url)
        await assertThrows(.missing) { _ = try await service.localFile(for: first) }
        await assertThrows(.changed) { _ = try await self.importText(service, "另一版", id: id) }
        _ = try await importText(service, "第一版", id: id)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "第一版")
    }

    func testRejectsUnsafeSourcesAndKeepsNamesAsMetadata() async throws {
        let (_, service) = try open()
        let original = try source("内容")
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        await assertThrows(.invalidFile) {
            _ = try await service.importFile(link, id: UUID(), kind: .file, filename: nil, mimeType: nil)
        }
        await assertThrows(.invalidFile) {
            _ = try await service.importFile(self.source(""), id: UUID(), kind: .file, filename: nil, mimeType: nil)
        }
        let value = try await service.importFile(original, id: UUID(), kind: .file, filename: "../../x\n.txt",
                                                 mimeType: "not a type")
        XCTAssertEqual(value.filename, ".._.._x.txt")
        XCTAssertEqual(value.mimeType, "text/plain")
        let stored = try await service.localFile(for: value)
        XCTAssertTrue(stored.standardizedFileURL.path.contains("CaptureMedia-v1/ready/" + value.id.uuidString))
    }

    func testDraftReferenceProtectsOriginalAndRemovalMakesItRecoverable() async throws {
        let (store, service) = try open()
        let value = try await importText(service, "附件")
        var recoverable = try await service.recoverableMedia()
        XCTAssertEqual(recoverable.map(\.attachment), [value])
        try await store.saveDraft(.init(text: "带附件", attachments: [value]))
        recoverable = try await service.recoverableMedia()
        XCTAssertTrue(recoverable.isEmpty)
        await assertThrows(.inUse) { try await service.discardMedia(value.id) }

        let (reopened, next) = try open()
        let restored = try await reopened.load().draft
        XCTAssertEqual(restored.attachments, [value])
        try await reopened.saveDraft(.init(text: "带附件"))
        recoverable = try await next.recoverableMedia()
        XCTAssertEqual(recoverable.map(\.attachment), [value])
        try await next.discardMedia(value.id)
        recoverable = try await next.recoverableMedia()
        XCTAssertTrue(recoverable.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: media.appendingPathComponent("ready/" + value.id.uuidString).path))
    }

    func testCaptureReplayAndUndoRestoreTheSameOriginal() async throws {
        let (store, service) = try open()
        let value = try await importText(service, "附件")
        let draft = InboxDraft(attachments: [value])
        try await store.saveDraft(draft)
        let id = UUID()
        let receipt = try await store.apply(.capture(id: id, draft: draft))
        XCTAssertEqual(receipt.snapshot.items.first?.attachments, [value])
        XCTAssertEqual(receipt.snapshot.items.first?.kind, .note)
        XCTAssertEqual(receipt.snapshot.draft, InboxDraft())
        await assertThrows(.inUse) { try await service.discardMedia(value.id) }

        let (reopened, next) = try open()
        let replay = try await reopened.apply(.capture(id: id, draft: draft))
        XCTAssertNil(replay.undoID)
        XCTAssertEqual(replay.snapshot.items.count, 1)
        let undone = try await reopened.undo(XCTUnwrap(receipt.undoID))
        XCTAssertEqual(undone.draft, draft)
        XCTAssertTrue(undone.items.isEmpty)
        let url = try await next.localFile(for: value)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "附件")
    }

    func testUndoOfVoiceCaptureKeepsNewerTypedDraft() async throws {
        let (store, service) = try open()
        try await store.saveDraft(.init(text: "没写完"))
        let id = try await service.startRecording()
        let audio = try await service.finishRecording(id, reflection: .saveOnly)
        let receipt = try await store.apply(.capture(id: UUID(), draft: .init(attachments: [audio], reflection: .saveOnly)))
        XCTAssertEqual(receipt.snapshot.draft.text, "没写完")
        let undone = try await store.undo(XCTUnwrap(receipt.undoID))
        XCTAssertEqual(undone.draft.text, "没写完")
        XCTAssertEqual(undone.draft.attachments, [audio])
        XCTAssertEqual(undone.draft.reflection, .saveOnly)
        XCTAssertTrue(undone.items.isEmpty)
    }

    func testRecordingFinishTooShortCancelAndPermission() async throws {
        let (_, service) = try open()
        await engine.configure(allowed: false)
        await assertThrows(.permission) { _ = try await service.startRecording() }
        var current = await service.currentRecording()
        XCTAssertNil(current)

        await engine.configure()
        let id = try await service.startRecording()
        current = await service.currentRecording()
        XCTAssertEqual(current, InboxRecording(id: id, elapsed: 2, level: 0.5))
        await assertThrows(.recording) { _ = try await service.startRecording() }
        let audio = try await service.finishRecording(id, reflection: .requestReflection)
        XCTAssertEqual(audio.id, id)
        XCTAssertEqual(audio.kind, .audio)
        XCTAssertEqual(audio.mimeType, "audio/aac")
        XCTAssertEqual(audio.durationMilliseconds, 2000)
        var recoverable = try await service.recoverableMedia()
        XCTAssertEqual(recoverable, [CaptureRecovery(attachment: audio, origin: .recording, reflection: .requestReflection,
                                                     needsAttention: true)])
        try await service.discardMedia(id)

        await engine.configure(elapsed: 0.3)
        let short = try await service.startRecording()
        await assertThrows(.tooShort) { _ = try await service.finishRecording(short, reflection: .saveOnly) }

        await engine.configure()
        let cancelled = try await service.startRecording()
        try await service.cancelRecording(cancelled)
        try await service.cancelRecording(cancelled)
        recoverable = try await service.recoverableMedia()
        XCTAssertTrue(recoverable.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: media.appendingPathComponent("recordings").path), [])
    }

    func testInterruptionSealsWithoutPollingAndFinishKeepsOneCopy() async throws {
        let (_, service) = try open()
        let id = try await service.startRecording()
        await engine.interrupt(notify: true)
        var recoverable: [CaptureRecovery] = []
        for _ in 0..<200 where recoverable.isEmpty {
            try await Task.sleep(nanoseconds: 5_000_000)
            recoverable = try await service.recoverableMedia()
        }
        XCTAssertEqual(recoverable.map(\.origin), [.interruptedRecording])
        let current = await service.currentRecording()
        XCTAssertNil(current)
        let audio = try await service.finishRecording(id, reflection: .saveOnly)
        XCTAssertEqual(audio, recoverable.first?.attachment)
        recoverable = try await service.recoverableMedia()
        XCTAssertEqual(recoverable.map(\.reflection), [.saveOnly])

        let second = try await service.startRecording()
        _ = await service.currentRecording()
        await engine.interrupt(notify: false)
        let stopped = await service.currentRecording()
        XCTAssertNil(stopped)
        recoverable = try await service.recoverableMedia()
        XCTAssertEqual(Set(recoverable.map(\.id)), [id, second])
    }

    func testKilledProcessRecoversPartialAACOnce() async throws {
        let full = try adts(seconds: 3)
        await engine.configure(content: full.prefix(full.count / 2))
        let (_, service) = try open()
        let id = try await service.startRecording()

        // The process dies: a new service finds the folder and seals what reached disk.
        let (_, next) = try open()
        let recovered = try await next.recoverableMedia()
        XCTAssertEqual(recovered.map(\.id), [id])
        XCTAssertEqual(recovered.first?.origin, .interruptedRecording)
        let duration = try XCTUnwrap(recovered.first?.attachment.durationMilliseconds)
        XCTAssertTrue((500..<2500).contains(duration), "\(duration)")
        let url = try await next.localFile(for: XCTUnwrap(recovered.first).attachment)
        XCTAssertEqual(url.pathExtension, "m4a")
        XCTAssertEqual(recovered.first?.attachment.mimeType, "audio/mp4")
        XCTAssertEqual(recovered.first?.attachment.filename, "voice.m4a")
        let header = try Data(contentsOf: url).prefix(12)
        XCTAssertEqual(String(decoding: header.suffix(8).prefix(4), as: UTF8.self), "ftyp")
        XCTAssertNoThrow(try AVAudioPlayer(contentsOf: url))
        let again = try await next.recoverableMedia()
        XCTAssertEqual(again, recovered)
    }

    func testExitAfterStoringButBeforeCleanupKeepsOneCopy() async throws {
        await engine.configure(content: try adts(seconds: 2))
        let (_, service) = try open()
        let id = try await service.startRecording()
        let audio = try await service.finishRecording(id, reflection: .saveOnly)
        XCTAssertEqual(audio.mimeType, "audio/mp4")
        let folder = media.appendingPathComponent("recordings/" + id.uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try adts(seconds: 2).write(to: folder.appendingPathComponent("audio.aac"))
        let (_, next) = try open()
        let recoverable = try await next.recoverableMedia()
        XCTAssertEqual(recoverable.map(\.attachment), [audio])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testOlderManifestWithoutAttentionFlagStillDecodes() throws {
        let old = #"{"attachment":{"id":"5B0F8A57-2F0C-4F57-9A56-0C0B7A1D2E31","kind":"audio","filename":"voice.m4a","#
            + #""mimeType":"audio/mp4","byteCount":3,"sha256":"00"},"origin":"recording"}"#
        let value = try JSONDecoder().decode(CaptureRecovery.self, from: Data(old.utf8))
        XCTAssertFalse(value.needsAttention)
        XCTAssertEqual(value.origin, .recording)
    }

    func testReflectionChangeRestartsReceiptAndExpires() async throws {
        let (store, service) = try open()
        let id = try await service.startRecording()
        let audio = try await service.finishRecording(id, reflection: .requestReflection)
        let item = UUID()
        let receipt = try await store.apply(.capture(id: item, draft: .init(attachments: [audio], reflection: .requestReflection)))

        clock.advance(3)
        let changed = try await service.setReflection(on: item, to: .saveOnly)
        XCTAssertEqual(changed.items.first?.reflection, .saveOnly)
        var queued = try await store.queuedIntents()
        XCTAssertEqual(queued.first?.available, clock.read().addingTimeInterval(4))
        XCTAssertEqual(queued.first?.payload.item.reflection, .saveOnly)

        clock.advance(3)
        let undone = try await store.undo(XCTUnwrap(receipt.undoID))
        XCTAssertEqual(undone.draft.reflection, .saveOnly)
        XCTAssertEqual(undone.draft.attachments, [audio])

        let later = UUID()
        _ = try await store.apply(.capture(id: later, draft: undone.draft))
        clock.advance(5)
        await assertThrows(.expiredChoice) { _ = try await service.setReflection(on: later, to: .requestReflection) }
        queued = try await store.queuedIntents()
        XCTAssertEqual(queued.first?.payload.item.reflection, .saveOnly)
    }

    func testRecoversOrphanFileAndFinishesInterruptedDiscard() async throws {
        let (store, service) = try open()
        let value = try await importText(service, "落盘后进程退出")
        try await store.execute("DELETE FROM media_assets")
        var recoverable = try await service.recoverableMedia()
        XCTAssertEqual(recoverable.map(\.attachment), [value])
        try await store.execute("UPDATE media_assets SET discarding=1")
        recoverable = try await service.recoverableMedia()
        XCTAssertTrue(recoverable.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: media.appendingPathComponent("ready").path), [])
    }

    func testShareImportWithOriginalsCommitsOnceAndLeavesAppDraft() async throws {
        let (store, service) = try open()
        try await store.saveDraft(.init(text: "正在写"))
        let value = try await importText(service, "分享来的文件")
        let id = UUID()
        let shared = InboxDraft(attachments: [value], shareNote: "备注")
        try await store.acceptShare(id: id, draft: shared, capturedAt: clock.read())
        let (reopened, next) = try open()
        _ = try await importText(next, "分享来的文件", id: value.id)
        try await reopened.acceptShare(id: id, draft: shared, capturedAt: clock.read())
        let result = try await reopened.load()
        XCTAssertEqual(result.items.map(\.id), [id])
        XCTAssertEqual(result.items.first?.attachments, [value])
        XCTAssertEqual(result.items.first?.shareNote, "备注")
        XCTAssertEqual(result.draft.text, "正在写")
    }

    func testVersionTwoLibraryUpgradesWithoutLoss() async throws {
        let (store, _) = try open()
        _ = try await store.apply(.capture(id: UUID(), draft: .init(text: "升级前的记录")))
        try await store.execute("DROP TABLE media_assets")
        try await store.execute("PRAGMA user_version=2")
        let (reopened, service) = try open()
        let result = try await reopened.load()
        XCTAssertEqual(result.items.map(\.text), ["升级前的记录"])
        _ = try await importText(service, "升级后可收附件")
    }

    private func adts(seconds: Double) throws -> Data {
        let url = root.appendingPathComponent("tone.aac")
        do {
            let output = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1
            ])
            let count = AVAudioFrameCount(44_100 * seconds)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: count))
            buffer.frameLength = count
            let samples = try XCTUnwrap(buffer.floatChannelData)[0]
            for i in 0..<Int(count) { samples[i] = Float.random(in: -0.3...0.3) }
            try output.write(from: buffer)
        }
        let data = try Data(contentsOf: url)
        XCTAssertEqual(data.first, 0xFF, "expected an ADTS stream")
        return data
    }
}
