import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Originals and recordings of one library. The app keeps a single instance.
actor InboxMediaService: InboxCaptureMedia {
    static let minimumDuration: TimeInterval = 0.6

    private struct RecordingState: Codable {
        var reflection: CaptureReflection? = nil
        var finishing = false
        var cancelled = false
    }

    private let store: SQLiteInboxStore
    private let files: MediaFiles
    private let engine: any RecordingEngine
    private var active: UUID?
    private var elapsed: TimeInterval = 0
    private var started = false
    private var stopping = false
    private var shutting = false
    private var closing: [UUID: Task<InboxAttachment, Error>] = [:]
    private var imports: [UUID: Task<InboxAttachment, any Error>] = [:]  // the latest import of each identity
    private let willStage: @Sendable () -> Void  // runs where an original is copied; tests hold it there

    init(store: SQLiteInboxStore) {
        #if os(iOS)
        self.init(store: store, engine: AppleRecordingEngine())
        #else
        self.init(store: store, engine: UnavailableRecordingEngine())
        #endif
    }

    init(store: SQLiteInboxStore, engine: any RecordingEngine, willStage: @escaping @Sendable () -> Void = {}) {
        self.store = store
        self.engine = engine
        self.willStage = willStage
        files = store.mediaFiles
        files.removeUnfinished()
    }

    func importFile(_ url: URL, id: UUID, kind: InboxAttachmentKind, filename: String?,
                    mimeType: String?) async throws -> InboxAttachment {
        guard !shutting else { throw StoreError.closed }
        // Imports of one identity run one after another, so each is compared with what the last one stored.
        let previous = imports[id]
        let task = Task {
            _ = await previous?.result
            return try await store(url, id: id, kind: kind, filename: filename, mimeType: mimeType)
        }
        imports[id] = task
        defer { if imports[id] == task { imports[id] = nil } }
        return try await task.value
    }

    private func store(_ url: URL, id: UUID, kind: InboxAttachmentKind, filename: String?,
                       mimeType: String?) async throws -> InboxAttachment {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try await store.finishDiscard(id)
        let known = try await store.mediaRecord(id)?.value
        let name = Self.safeName(filename ?? url.lastPathComponent)
        let type = Self.safeType(mimeType, filename: name)
        // Copying and hashing can take seconds; off the actor, so recording can start meanwhile.
        let staged = try await Task.detached(priority: .userInitiated) { [files, willStage] in
            willStage()
            return try files.stage(url, id: id, kind: kind, filename: name, mimeType: type,
                                   duration: kind == .audio ? Self.milliseconds(Self.duration(of: url)) : nil,
                                   expected: known?.attachment)
        }.value
        return try await store.registerMedia(staged).attachment
    }

    func recoverableMedia() async throws -> [CaptureRecovery] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: files.recordings, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            guard let id = UUID(uuidString: folder.lastPathComponent), id != active, closing[id] == nil else { continue }
            let state = readState(id)
            if state.cancelled { try? FileManager.default.removeItem(at: folder) }
            // A failed seal leaves the folder in place and is retried on the next pass.
            else { _ = try? await seal(id, origin: state.finishing ? .recording : .interruptedRecording) }
        }
        return try await store.recoverableMediaRecords(importing: Set(imports.keys))
    }

    func discardMedia(_ id: UUID) async throws {
        guard id != active, closing[id] == nil else { throw CaptureMediaError.inUse }
        _ = await imports[id]?.result  // a copy still being written must not reappear afterwards
        try await store.discardMedia(id)
        try? FileManager.default.removeItem(at: files.recordingFolder(id))
    }

    func localFile(for attachment: InboxAttachment) async throws -> URL {
        try await store.localMediaFile(attachment)
    }

    func startRecording() async throws -> UUID {
        guard !shutting else { throw StoreError.closed }
        guard active == nil, !stopping else { throw CaptureMediaError.recording }
        let id = UUID()
        active = id
        elapsed = 0
        started = false
        do {
            guard await engine.requestPermission() else { throw CaptureMediaError.permission }
            try files.createDirectory(files.recordingFolder(id))
            try writeState(id, RecordingState())
            guard !shutting else { throw StoreError.closed }  // the space changed while permission was asked
            try await engine.start(writingTo: audio(id)) { [weak self] in
                Task { await self?.sealInterrupted(id) }
            }
            started = true
        } catch {
            active = nil
            try? FileManager.default.removeItem(at: files.recordingFolder(id))
            throw error
        }
        return id
    }

    func currentRecording() async -> InboxRecording? {
        guard let id = active else { return nil }
        if let reading = await engine.reading() {
            guard active == id else { return nil }
            elapsed = reading.elapsed
            return InboxRecording(id: id, elapsed: reading.elapsed, level: reading.level)
        }
        // Permission or engine start may still be in flight.
        guard active == id, started else {
            return active == id ? InboxRecording(id: id, elapsed: 0, level: 0) : nil
        }
        await sealInterrupted(id)
        return nil
    }

    /// 换空间前的收尾：录到一半的录音封存在原空间，正在复制的原件等它落盘，之后不再接新的。
    func shutDown() async {
        shutting = true
        if let id = active { _ = try? await seal(id, origin: .interruptedRecording) }
        for task in closing.values { _ = try? await task.value }
        for task in imports.values { _ = await task.result }
    }

    /// 换空间没换成时继续用。
    func reopen() { shutting = false }

    /// The system ended capture: keep what was recorded, whether or not anyone is polling.
    private func sealInterrupted(_ id: UUID) async {
        guard active == id, started else { return }
        _ = try? await seal(id, origin: .interruptedRecording)
    }

    func finishRecording(_ id: UUID, reflection: CaptureReflection) async throws -> InboxAttachment {
        if active == id {
            if let reading = await engine.reading() { elapsed = reading.elapsed }
            guard active == id else { return try await finishRecording(id, reflection: reflection) }
            try? writeState(id, RecordingState(reflection: reflection, finishing: true))
            return try await seal(id, origin: .recording)
        }
        // Being sealed, already sealed by an interruption, or a retry after a failed write.
        if let running = closing[id] {
            _ = try await running.value
        } else if FileManager.default.fileExists(atPath: files.recordingFolder(id).path) {
            try writeState(id, RecordingState(reflection: reflection, finishing: true))
            _ = try await seal(id, origin: .recording)
        }
        guard let attachment = try await store.setMediaReflection(id, reflection) else { throw CaptureMediaError.recording }
        return attachment
    }

    /// Only an explicit cancel deletes audio.
    func cancelRecording(_ id: UUID) async throws {
        let folder = files.recordingFolder(id)
        if active == id {
            try? writeState(id, RecordingState(cancelled: true))
            active = nil
            stopping = true
            await engine.stop()
            stopping = false
            try FileManager.default.removeItem(at: folder)
            return
        }
        if let running = closing[id] { _ = try? await running.value }
        if FileManager.default.fileExists(atPath: folder.path) {
            try writeState(id, RecordingState(cancelled: true))
            try FileManager.default.removeItem(at: folder)
        }
        if try await store.mediaRecord(id) != nil { try await store.discardMedia(id) }
    }

    func setReflection(on itemID: UUID, to choice: CaptureReflection) async throws -> InboxSnapshot {
        try await store.setReflection(on: itemID, to: choice)
    }

    // One task per recording: every caller that arrives while it runs shares its result. The task is
    // recorded before suspending, so no other call can start a second copy.
    private func seal(_ id: UUID, origin: CaptureRecovery.Origin) async throws -> InboxAttachment {
        if let running = closing[id] { return try await running.value }
        let wasActive = active == id
        if wasActive {
            active = nil
            stopping = true
        }
        let task = Task {
            if wasActive {
                await self.engine.stop()
                self.stopping = false
            }
            return try await self.package(id, origin: origin)
        }
        closing[id] = task
        defer { closing[id] = nil }
        return try await task.value
    }

    private func package(_ id: UUID, origin: CaptureRecovery.Origin) async throws -> InboxAttachment {
        let folder = files.recordingFolder(id)
        // An earlier pass can end between storing the original and removing its folder. Repackaging
        // would produce different bytes for the same identity, so reuse what was stored.
        var stored = try await store.mediaRecord(id)?.value
        if stored == nil, let orphan = try? files.read(id), (try? files.validate(orphan.attachment)) != nil {
            stored = try await store.registerMedia(orphan)
        }
        if let stored {
            _ = try await store.localMediaFile(stored.attachment)
            try? FileManager.default.removeItem(at: folder)
            return stored.attachment
        }
        let raw = audio(id)
        let size = (try? raw.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let packed = folder.appendingPathComponent("voice.m4a")
        let repackaged = size > 0 ? await Self.repackage(raw, to: packed) : false
        let file = repackaged ? packed : raw
        let length = Self.duration(of: file) ?? (elapsed > 0 ? elapsed : nil)
        if size == 0 || (origin == .recording && (length ?? 0) < Self.minimumDuration) {
            try? FileManager.default.removeItem(at: folder)
            throw CaptureMediaError.tooShort
        }
        // Keep the untouched AAC when repackaging fails, and label it as such.
        let staged = try files.stage(file, id: id, kind: .audio, filename: repackaged ? "voice.m4a" : "voice.aac",
                                     mimeType: repackaged ? "audio/mp4" : "audio/aac",
                                     duration: Self.milliseconds(length), origin: origin,
                                     reflection: readState(id).reflection)
        let attachment = try await store.registerMedia(staged).attachment
        try? FileManager.default.removeItem(at: folder)
        return attachment
    }

    // Lossless: the AAC packets move into an MPEG-4 container that every client can play.
    private static func repackage(_ source: URL, to output: URL) async -> Bool {
        try? FileManager.default.removeItem(at: output)
        guard let session = AVAssetExportSession(asset: AVURLAsset(url: source),
                                                 presetName: AVAssetExportPresetPassthrough) else { return false }
        session.outputURL = output
        session.outputFileType = .m4a
        await session.export()
        guard session.status == .completed, let packed = duration(of: output), packed > 0 else { return false }
        return duration(of: source).map { packed >= $0 * 0.9 } ?? true
    }

    private func audio(_ id: UUID) -> URL { files.recordingFolder(id).appendingPathComponent("audio.aac") }

    private func stateFile(_ id: UUID) -> URL { files.recordingFolder(id).appendingPathComponent("state.json") }

    private func readState(_ id: UUID) -> RecordingState {
        (try? JSONDecoder().decode(RecordingState.self, from: Data(contentsOf: stateFile(id)))) ?? RecordingState()
    }

    private func writeState(_ id: UUID, _ state: RecordingState) throws {
        try JSONEncoder().encode(state).write(to: stateFile(id),
                                              options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private nonisolated static func duration(of file: URL) -> TimeInterval? {
        guard let audio = try? AVAudioFile(forReading: file), audio.fileFormat.sampleRate > 0 else { return nil }
        return Double(audio.length) / audio.fileFormat.sampleRate
    }

    private nonisolated static func milliseconds(_ seconds: TimeInterval?) -> Int? { seconds.map { Int(($0 * 1000).rounded()) } }

    // The server limits names to 255 characters. The name is metadata and never becomes a path.
    private static func safeName(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars where !CharacterSet.controlCharacters.contains(scalar) {
            scalars.append(scalar == "/" || scalar == "\\" ? "_" : scalar)
        }
        let name = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        if name.unicodeScalars.count <= 200 { return name.isEmpty ? "file" : name }
        let ext = (name as NSString).pathExtension
        let head = String(String.UnicodeScalarView(name.unicodeScalars.prefix(180)))
        return ext.isEmpty || ext.count > 10 ? head : head + "." + ext
    }

    private static func safeType(_ raw: String?, filename: String) -> String {
        let guess = UTType(filenameExtension: (filename as NSString).pathExtension)?.preferredMIMEType
        for candidate in [raw, guess].compactMap({ $0 }) where candidate.count <= 100 {
            if candidate.range(of: #"^[\w.+-]+/[\w.+-]+(;.*)?$"#, options: .regularExpression) != nil { return candidate }
        }
        return "application/octet-stream"
    }
}
