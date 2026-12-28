import CryptoKit
import Foundation

struct MediaFiles: Sendable {
    static let maximum = Int64(200 * 1024 * 1024)
    let root: URL

    private var ready: URL { root.appendingPathComponent("ready", isDirectory: true) }
    private var work: URL { root.appendingPathComponent("writing", isDirectory: true) }
    var recordings: URL { root.appendingPathComponent("recordings", isDirectory: true) }

    private func entry(_ id: UUID) -> URL { ready.appendingPathComponent(id.uuidString, isDirectory: true) }

    /// Bytes of an attachment being fetched from the server, kept so an interrupted download resumes.
    var downloads: URL { root.appendingPathComponent("downloads", isDirectory: true) }
    func partial(_ id: UUID) -> URL { downloads.appendingPathComponent(id.uuidString + ".part") }

    func removeStaleDownloads(before cutoff: Date) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: downloads, includingPropertiesForKeys: Array(keys))) ?? []
        for file in files where (try? file.resourceValues(forKeys: keys).contentModificationDate).map({ $0 < cutoff }) == true {
            try? FileManager.default.removeItem(at: file)
        }
    }

    func recordingFolder(_ id: UUID) -> URL { recordings.appendingPathComponent(id.uuidString, isDirectory: true) }

    // The extension comes from the stored filename so playback and previews can identify the format.
    private static func originalName(_ filename: String) -> String {
        let ext = (filename as NSString).pathExtension.lowercased()
        let safe = !ext.isEmpty && ext.count <= 10 && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return safe ? "original." + ext : "original"
    }

    func original(_ attachment: InboxAttachment) -> URL {
        entry(attachment.id).appendingPathComponent(Self.originalName(attachment.filename))
    }

    // The manifest date records when an original last became unreferenced.
    func touch(_ id: UUID, at date: Date) {
        try? FileManager.default.setAttributes([.modificationDate: date],
                                               ofItemAtPath: entry(id).appendingPathComponent("manifest.json").path)
    }

    func touchedAt(_ id: UUID) -> Date? {
        let path = entry(id).appendingPathComponent("manifest.json").path
        return (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    func chunk(_ attachment: InboxAttachment, offset: Int64, length: Int) throws -> Data {
        let input = try FileHandle(forReadingFrom: checkFile(attachment))
        defer { try? input.close() }
        try input.seek(toOffset: UInt64(offset))
        guard let data = try input.read(upToCount: length), !data.isEmpty else { throw CaptureMediaError.missing }
        return data
    }

    // Unfinished copies left by a killed process. Call only while no import is running.
    func removeUnfinished() { try? FileManager.default.removeItem(at: work) }

    func createDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    }

    func stage(_ source: URL, id: UUID, kind: InboxAttachmentKind, filename: String, mimeType: String,
               duration: Int? = nil, origin: CaptureRecovery.Origin = .importFile,
               reflection: CaptureReflection? = nil, expected: InboxAttachment? = nil) throws -> CaptureRecovery {
        let fm = FileManager.default
        let temp = work.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try createDirectory(temp)
        defer { try? fm.removeItem(at: temp) }
        try createDirectory(ready)
        let filename = expected?.filename ?? filename
        let output = temp.appendingPathComponent(Self.originalName(filename))
        guard fm.createFile(atPath: output.path, contents: nil,
                            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) else {
            throw CaptureMediaError.invalidFile
        }

        let writer = try FileHandle(forWritingTo: output)
        let (size, digest): (Int64, String)
        do {
            (size, digest) = try transfer(source, to: writer)
            try writer.synchronize()
            try writer.close()
        } catch {
            try? writer.close()
            throw error
        }

        if let expected, expected.sha256 != digest || expected.byteCount != size || expected.kind != kind {
            throw CaptureMediaError.changed
        }
        let attachment = expected ?? InboxAttachment(id: id, kind: kind, filename: filename, mimeType: mimeType,
                                         byteCount: size, sha256: digest, durationMilliseconds: duration)
        let recovery = CaptureRecovery(attachment: attachment, origin: origin, reflection: reflection)
        let manifest = temp.appendingPathComponent("manifest.json")
        try JSONEncoder().encode(recovery).write(to: manifest, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        let manifestHandle = try FileHandle(forWritingTo: manifest)
        defer { try? manifestHandle.close() }
        try manifestHandle.synchronize()

        do {
            try fm.moveItem(at: temp, to: entry(id))
        } catch {
            guard let existing = try? read(id), existing.attachment.sha256 == digest,
                  existing.attachment.kind == kind, existing.attachment.byteCount == size else {
                if fm.fileExists(atPath: entry(id).path) { throw CaptureMediaError.changed }
                throw error
            }
            do { try validate(existing.attachment) } catch {
                // Same identity and digest: restore a lost or damaged original from this verified copy.
                let target = original(existing.attachment)
                try? fm.removeItem(at: target)
                try fm.moveItem(at: temp.appendingPathComponent(Self.originalName(filename)), to: target)
                try validate(existing.attachment)
            }
            return existing
        }
        return recovery
    }

    func availableIDs() throws -> [UUID] {
        try createDirectory(ready)
        return try FileManager.default.contentsOfDirectory(at: ready, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .compactMap { UUID(uuidString: $0.lastPathComponent) }
    }

    func read(_ id: UUID) throws -> CaptureRecovery {
        let directory = entry(id)
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw CaptureMediaError.missing }
        let manifest = directory.appendingPathComponent("manifest.json")
        let info = try manifest.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? Int.max) < 16_384 else {
            throw CaptureMediaError.invalidFile
        }
        let value = try JSONDecoder().decode(CaptureRecovery.self, from: Data(contentsOf: manifest))
        guard value.id == id else { throw CaptureMediaError.changed }
        return value
    }

    func checkFile(_ attachment: InboxAttachment) throws -> URL {
        let file = original(attachment)
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize.map(Int64.init) == attachment.byteCount else {
            throw CaptureMediaError.missing
        }
        return file
    }

    func validate(_ attachment: InboxAttachment) throws {
        let (size, digest) = try transfer(checkFile(attachment), to: nil)
        guard size == attachment.byteCount, digest == attachment.sha256 else { throw CaptureMediaError.changed }
    }

    func remove(_ id: UUID) throws {
        let directory = entry(id)
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    private func transfer(_ source: URL, to output: FileHandle?) throws -> (Int64, String) {
        guard source.isFileURL else { throw CaptureMediaError.invalidFile }
        let info = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw CaptureMediaError.invalidFile }
        if let size = info.fileSize, size > Self.maximum { throw CaptureMediaError.tooLarge }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        var bytes: Int64 = 0
        var hash = SHA256()
        while let chunk = try input.read(upToCount: 128 * 1024), !chunk.isEmpty {
            bytes += Int64(chunk.count)
            guard bytes <= Self.maximum else { throw CaptureMediaError.tooLarge }
            try output?.write(contentsOf: chunk)
            hash.update(data: chunk)
        }
        guard bytes > 0 else { throw CaptureMediaError.invalidFile }
        return (bytes, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }
}
