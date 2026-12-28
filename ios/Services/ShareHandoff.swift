import CryptoKit
import Foundation

#if os(iOS)
enum LocalProfile: String {
    case development, acceptance, personal

    static var current: Self? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "FubiaoLibrary") as? String else { return nil }
        return Self(rawValue: value)
    }

    var appID: String {
        switch self {
        case .development: return "app.fubiao.ios.dev"
        case .acceptance: return "app.fubiao.ios.acceptance"
        case .personal: return "app.fubiao.ios"
        }
    }
}
#endif

// Only this format and directory code is shared with the extension. No database or token access.

/// 第一版清单：一段文字或一个链接。旧扩展还会写它，主应用继续能读。
struct ShareEnvelope: Codable, Equatable, Sendable {
    let version: Int
    let id: UUID
    let library: String
    let capturedAt: Date
    let text: String
}

/// 清单里的一个原件。磁盘上按 `id` 存放，原始文件名只用来展示，不参与拼路径。
struct ShareItemFile: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    var kind: String  // image / file / audio，读不懂的按 file
    var filename: String
    var mimeType: String
    var byteCount: Int64
    var sha256: String
}

/// 第二版清单：一次分享成一条记录。原文、链接和备注分开放。
struct ShareManifest: Codable, Equatable, Sendable {
    var version = ShareHandoff.version
    let id: UUID
    let library: String
    let capturedAt: Date
    var title: String? = nil
    var texts: [String] = []
    var links: [String] = []
    var files: [ShareItemFile] = []
    var note: String? = nil
    var selectedKind: String? = nil  // 只记手选的类型
    var reflection: String? = nil
    var space: String? = nil         // 收下时的本机空间标识，不含邮箱；nil 是默认空间

    /// 正文只来自分享来的内容：文字原样保留，文字里没带上的链接接在后面。
    var composedText: String {
        var parts = texts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var seen = Set<String>()
        let extra = links.filter { link in seen.insert(link).inserted && !parts.contains { $0.contains(link) } }
        if !extra.isEmpty { parts.append(extra.joined(separator: "\n")) }
        return parts.joined(separator: "\n\n")
    }

    var itemCount: Int { texts.count + links.count + files.count }
}

enum ShareSubmission: Equatable, Sendable {
    case legacy(ShareEnvelope)
    case current(ShareManifest)
    /// 更新版本写的清单。原样保留，等应用更新。
    case newer(Int)
}

enum HandoffError: LocalizedError, Equatable {
    case unavailable, invalid, incomplete, differentLibrary, tooMany, tooLarge, emptyFile, textTooLong, storage

    var errorDescription: String? {
        switch self {
        case .unavailable: return "分享空间暂时不可用，请检查 App Group 配置。"
        case .invalid: return "无法读取这份分享，已保留原件。"
        case .incomplete: return "有分享尚未导入，原件已保留。"
        case .differentLibrary: return "这份分享属于另一个资料库。"
        case .tooMany: return "一次最多收 \(ShareHandoff.maxItems) 件。"
        case .tooLarge: return "超过 200 MiB。"
        case .emptyFile: return "是空文件。"
        case .textTooLong: return "文字超过 20 万字，收不下。"
        case .storage: return "手机没能写下来，请检查可用空间。"
        }
    }
}

struct ShareHandoff: Sendable {
    static let version = 2
    static let maxBytes = 1_048_576  // 第一版清单的正文上限
    static let maxItems = 20
    static let maxFileBytes: Int64 = 200 * 1024 * 1024
    static let maxTextLength = 200_000
    /// 这么久没人动过的半成品才清掉。扩展一次会话远短于此。
    static let stagingLifetime: TimeInterval = 24 * 60 * 60
    private static let maxManifestBytes = 8 * 1024 * 1024
    private static let chunk = 256 * 1024

    let root: URL
    let library: String

    #if os(iOS)
    static func configured() throws -> Self {
        let bundle = Bundle.main
        guard let profile = LocalProfile.current,
              let group = bundle.object(forInfoDictionaryKey: "FubiaoAppGroup") as? String,
              bundle.bundleIdentifier == profile.appID || bundle.bundleIdentifier == profile.appID + ".share",
              group == "group." + profile.appID + ".share",
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { throw HandoffError.unavailable }
        return Self(root: container.appendingPathComponent("ShareInbox-v1", isDirectory: true), library: profile.rawValue)
    }
    #endif

    private var committed: URL { root.appendingPathComponent("committed", isDirectory: true) }
    private var staging: URL { root.appendingPathComponent("staging", isDirectory: true) }

    private func makeDirectory(_ url: URL) throws {
        var attributes: [FileAttributeKey: Any] = [:]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: attributes)
    }

    // MARK: - 扩展写入

    private func work(_ id: UUID) -> URL { staging.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func files(in directory: URL) -> URL { directory.appendingPathComponent("files", isDirectory: true) }

    func fileURL(in directory: URL, _ id: UUID) -> URL { files(in: directory).appendingPathComponent(id.uuidString) }

    func stagedFile(_ id: UUID, submission: UUID) -> URL { fileURL(in: work(submission), id) }

    /// 把来源给的文件分块复制进暂存目录，同时算大小和摘要。整件从不进内存。
    func stage(_ source: URL, submission: UUID, id: UUID = UUID(), kind: String,
               filename: String, mimeType: String) throws -> ShareItemFile {
        let directory = files(in: work(submission))
        try makeDirectory(directory)
        let destination = directory.appendingPathComponent(id.uuidString)
        try? FileManager.default.removeItem(at: destination)
        do {
            let (count, hash) = try Self.stream(source, to: destination)
            return ShareItemFile(id: id, kind: kind, filename: Self.cleanFilename(filename),
                                 mimeType: mimeType, byteCount: count, sha256: hash)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// 取消或放弃：只删暂存，已提交的不碰。
    func discard(_ submission: UUID) {
        try? FileManager.default.removeItem(at: work(submission))
    }

    /// 清单和原件都落盘以后同卷改名进 committed。返回之后才能说「已存本机」。
    /// 同一编号重复提交同一份内容算成功，内容不同则拒绝。
    func commit(_ manifest: ShareManifest) throws {
        try validate(manifest)
        let fm = FileManager.default
        let destination = committed.appendingPathComponent(manifest.id.uuidString, isDirectory: true)
        let source = work(manifest.id)
        var manifest = manifest
        if case let .current(earlier)? = try? read(submissionAt: destination) {
            manifest.space = earlier.space  // 重试仍算收下时的那个空间
        } else if manifest.space == nil {
            manifest.space = state.space
        }
        if fm.fileExists(atPath: destination.path) {
            guard try read(submissionAt: destination) == .current(manifest) else { throw HandoffError.invalid }
            try? fm.removeItem(at: source)
            return
        }
        try makeDirectory(source)
        try makeDirectory(committed)
        try checkFiles(manifest, in: source)
        let data = try JSONEncoder().encode(manifest)
        guard data.count <= Self.maxManifestBytes else { throw HandoffError.textTooLong }
        let url = source.appendingPathComponent("manifest.json")
        try data.write(to: url, options: .atomic)
        try Self.sync(url)
        if !manifest.files.isEmpty { try Self.sync(files(in: source)) }
        try Self.sync(source)
        do {
            try fm.moveItem(at: source, to: destination)
        } catch {
            guard (try? read(submissionAt: destination)) == .current(manifest) else { throw HandoffError.storage }
        }
        try Self.sync(committed)
    }

    /// 第一版写法。旧扩展的行为，测试和版本错位都要用。
    func publish(_ envelope: ShareEnvelope) throws {
        try validate(envelope)
        let fm = FileManager.default
        let source = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try makeDirectory(source)
        defer { try? fm.removeItem(at: source) }
        try makeDirectory(committed)
        let destination = committed.appendingPathComponent(envelope.id.uuidString, isDirectory: true)
        let url = source.appendingPathComponent("manifest.json")
        try JSONEncoder().encode(envelope).write(to: url, options: .atomic)
        try Self.sync(url)
        try Self.sync(source)
        do {
            try fm.moveItem(at: source, to: destination)
        } catch {
            // Retrying after a successful rename reuses the same durable submission.
            guard (try? read(destination)) == envelope else { throw error }
        }
        try Self.sync(committed)
    }

    // MARK: - 主应用读取

    func entries() throws -> [URL] {
        try makeDirectory(committed)
        return try FileManager.default.contentsOfDirectory(at: committed, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// 只读第一版清单。
    func read(_ directory: URL) throws -> ShareEnvelope {
        guard case let .legacy(envelope) = try read(submissionAt: directory) else { throw HandoffError.invalid }
        return envelope
    }

    /// 读任意版本并核对结构。任何一项不对都抛错，原件原样留着。
    func read(submissionAt directory: URL) throws -> ShareSubmission {
        guard Self.type(of: directory) == S_IFDIR, let id = UUID(uuidString: directory.lastPathComponent)
        else { throw HandoffError.invalid }
        let url = directory.appendingPathComponent("manifest.json")
        guard Self.type(of: url) == S_IFREG,
              let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.maxManifestBytes
        else { throw HandoffError.invalid }
        let data = try Data(contentsOf: url)
        struct Header: Decodable { let version: Int }
        let version: Int
        do { version = try JSONDecoder().decode(Header.self, from: data).version } catch { throw HandoffError.invalid }
        switch version {
        case 1:
            guard let envelope = try? JSONDecoder().decode(ShareEnvelope.self, from: data), envelope.id == id
            else { throw HandoffError.invalid }
            try validate(envelope)
            return .legacy(envelope)
        case Self.version:
            guard let manifest = try? JSONDecoder().decode(ShareManifest.self, from: data), manifest.id == id
            else { throw HandoffError.invalid }
            try validate(manifest)
            try checkFiles(manifest, in: directory)
            return .current(manifest)
        case let other where other > Self.version:
            return .newer(other)
        default:
            throw HandoffError.invalid
        }
    }

    /// 导入前重新算一遍摘要，和清单对不上就不收。
    func verify(_ file: ShareItemFile, in directory: URL) throws -> URL {
        let url = fileURL(in: directory, file.id)
        let (count, hash) = try Self.stream(url, to: nil)
        guard count == file.byteCount, hash == file.sha256 else { throw HandoffError.invalid }
        return url
    }

    /// 导入成功后才调用。
    func remove(_ directory: URL) throws {
        guard directory.deletingLastPathComponent().lastPathComponent == "committed" else { throw HandoffError.invalid }
        try FileManager.default.removeItem(at: directory)
    }

    /// 扩展在复制途中被杀会留下半成品。只清很久没人动过的，正在写的文件修改时间是新的。
    @discardableResult
    func cleanStaging(now: Date = Date(), lifetime: TimeInterval = ShareHandoff.stagingLifetime) -> Int {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        guard let works = try? fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var removed = 0
        for work in works {
            var newest = (try? work.resourceValues(forKeys: keys))?.contentModificationDate ?? now
            let walker = fm.enumerator(at: work, includingPropertiesForKeys: Array(keys))
            while let child = walker?.nextObject() as? URL {
                if let date = (try? child.resourceValues(forKeys: keys))?.contentModificationDate { newest = max(newest, date) }
            }
            guard now.timeIntervalSince(newest) > lifetime, (try? fm.removeItem(at: work)) != nil else { continue }
            removed += 1
        }
        return removed
    }

    // MARK: - 给扩展看的非敏感状态

    private struct SharedState: Codable {
        var paired = false
        var space: String? = nil
    }
    private var stateFile: URL { root.appendingPathComponent("state.json") }
    private var state: SharedState {
        (try? JSONDecoder().decode(SharedState.self, from: Data(contentsOf: stateFile))) ?? SharedState()
    }

    private func write(_ state: SharedState) throws {
        try makeDirectory(root)
        try JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
    }

    /// 读不到按没配对处理，不显示思考选项。
    var paired: Bool { state.paired }

    func writePaired(_ paired: Bool) throws {
        var value = state
        guard value.paired != paired else { return }
        value.paired = paired
        try write(value)
    }

    /// 换空间时由主应用写。配对状态随之作废，等主应用按新空间重新写。
    func writeSpace(_ space: String) throws {
        guard (state.space ?? "default") != space else { return }
        try write(SharedState(paired: false, space: space))
    }

    /// 账号注销后，当时分给它、还没收进的交接件一起删掉。
    func removeEntries(of space: String) {
        for directory in (try? entries()) ?? [] {
            if case let .current(manifest)? = try? read(submissionAt: directory), manifest.space == space {
                try? remove(directory)
            }
        }
    }

    // MARK: - 核对

    private func validate(_ envelope: ShareEnvelope) throws {
        guard envelope.version == 1,
              !envelope.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              envelope.text.utf8.count <= Self.maxBytes else { throw HandoffError.invalid }
        guard envelope.library == library else { throw HandoffError.differentLibrary }
    }

    private func validate(_ manifest: ShareManifest) throws {
        guard manifest.version == Self.version else { throw HandoffError.invalid }
        guard manifest.library == library else { throw HandoffError.differentLibrary }
        guard manifest.itemCount <= Self.maxItems else { throw HandoffError.tooMany }
        guard manifest.composedText.count <= Self.maxTextLength, (manifest.note?.count ?? 0) <= Self.maxTextLength
        else { throw HandoffError.textTooLong }
        guard !manifest.files.isEmpty || !manifest.composedText.isEmpty,
              manifest.links.allSatisfy(Self.isWebLink),
              Set(manifest.files.map(\.id)).count == manifest.files.count else { throw HandoffError.invalid }
        for file in manifest.files {
            guard file.filename == Self.cleanFilename(file.filename), !file.mimeType.isEmpty, file.mimeType.count <= 200,
                  file.sha256.count == 64, file.sha256.allSatisfy(\.isHexDigit)
            else { throw HandoffError.invalid }
            guard file.byteCount > 0 else { throw HandoffError.emptyFile }
            guard file.byteCount <= Self.maxFileBytes else { throw HandoffError.tooLarge }
        }
    }

    /// 缺件、链接、大小不符都算坏。
    private func checkFiles(_ manifest: ShareManifest, in directory: URL) throws {
        guard !manifest.files.isEmpty else { return }
        guard Self.type(of: files(in: directory)) == S_IFDIR else { throw HandoffError.invalid }
        for file in manifest.files {
            var info = stat()
            guard lstat(fileURL(in: directory, file.id).path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  Int64(info.st_size) == file.byteCount else { throw HandoffError.invalid }
        }
    }

    static func isWebLink(_ value: String) -> Bool {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased() else { return false }
        return ["http", "https"].contains(scheme) && url.host != nil
    }

    /// 只留最后一段名字，过长时保住扩展名。
    static func cleanFilename(_ name: String) -> String {
        var value = String(name.split(separator: "/", omittingEmptySubsequences: true).last ?? "")
            .replacingOccurrences(of: "\0", with: "")
        if value.isEmpty || value == "." || value == ".." { return "文件" }
        guard value.count > 255 else { return value }
        let ext = (value as NSString).pathExtension
        value = ext.isEmpty || ext.count > 32 ? String(value.prefix(255))
            : String((value as NSString).deletingPathExtension.prefix(254 - ext.count)) + "." + ext
        return value
    }

    /// 不跟随链接的文件类型；不存在返回 0。
    private static func type(of url: URL) -> mode_t {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info.st_mode & S_IFMT : 0
    }

    // MARK: - 分块读写

    /// 边读边算摘要；给了目的地就同时写出并落盘。超限立即停。
    private static func stream(_ source: URL, to destination: URL?) throws -> (Int64, String) {
        let input = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard input >= 0 else { throw HandoffError.invalid }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw HandoffError.invalid }
        guard info.st_size > 0 else { throw HandoffError.emptyFile }
        guard Int64(info.st_size) <= maxFileBytes else { throw HandoffError.tooLarge }
        var output: Int32 = -1
        if let destination {
            output = open(destination.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
            guard output >= 0 else { throw HandoffError.storage }
        }
        defer { if output >= 0 { close(output) } }

        var hasher = SHA256()
        var total: Int64 = 0
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: chunk, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            let count = Darwin.read(input, buffer.baseAddress, chunk)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw HandoffError.invalid
            }
            total += Int64(count)
            guard total <= maxFileBytes else { throw HandoffError.tooLarge }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer[0..<count]))
            guard output >= 0 else { continue }
            var written = 0
            while written < count {
                let n = Darwin.write(output, buffer.baseAddress! + written, count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw HandoffError.storage
                }
                written += n
            }
        }
        if output >= 0 { guard fsync(output) == 0 else { throw HandoffError.storage } }
        return (total, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    /// 文件和目录都要 fsync，改名才算数。
    private static func sync(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw HandoffError.storage }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw HandoffError.storage }
    }
}
