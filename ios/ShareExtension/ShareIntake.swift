import Foundation
import UniformTypeIdentifiers

/// 系统交来的一件东西读成了什么。文件已经流式复制进暂存目录。
enum SharePiece: Equatable, Sendable {
    case text(String)
    case link(String)
    case file(ShareItemFile)
}

/// 这一件收不下的原因。
enum ShareSkip: Error, Equatable, Sendable {
    case unsupported, unreadable, empty, tooLarge, tooMany, textTooLong, storage

    var message: String {
        switch self {
        case .unsupported: return "不支持这种内容"
        case .unreadable: return "读不到"
        case .empty: return "是空的"
        case .tooLarge: return "超过 200 MiB"
        case .tooMany: return "超出一次 \(ShareHandoff.maxItems) 件"
        case .textTooLong: return "文字超过 20 万字"
        case .storage: return "手机没能写下来"
        }
    }
}

/// 按提供者登记的类型决定怎么读。只看类型和名字，不读内容。
enum ShareRoute: Equatable {
    case file(type: String, kind: String)
    case fileURL
    case link
    case text(type: String)
    case unsupported

    static func choose(types identifiers: [String], suggestedName: String?) -> ShareRoute {
        let types = identifiers.compactMap { UTType($0) }
        // 照片和录音：挑最靠前的媒体类型。实况照片的打包类型不算图片，会落到它附带的静态图。
        for (type, kind) in [(UTType.image, "image"), (.movie, "file"), (.audio, "audio")] {
            if let match = types.first(where: { $0.conforms(to: type) }) { return .file(type: match.identifier, kind: kind) }
        }
        // PDF、压缩包、文档等实打实的文件。网页地址、文字和属性表另行处理。
        if let document = types.first(where: {
            ($0.conforms(to: .data) || $0.conforms(to: .content) || $0.conforms(to: .archive))
                && !$0.conforms(to: .url) && !$0.conforms(to: .text) && !$0.conforms(to: .propertyList)
                && !$0.conforms(to: .directory)
        }) {
            return .file(type: document.identifier, kind: "file")
        }
        let text = types.first { $0.conforms(to: .plainText) } ?? types.first { $0.conforms(to: .text) }
        // 「文件」里分享的文本文件同时登记内容类型和文件地址，要当文件收。
        if types.contains(where: { $0.conforms(to: .fileURL) }) {
            if let text { return .file(type: text.identifier, kind: "file") }
            return .fileURL
        }
        if types.contains(where: { $0.conforms(to: .url) }) { return .link }
        if let text {
            let named = !((suggestedName ?? "") as NSString).pathExtension.isEmpty
            if named || !text.conforms(to: .plainText) { return .file(type: text.identifier, kind: "file") }
            return .text(type: text.identifier)
        }
        return .unsupported
    }
}

/// 取消后，还在路上的复制结果要丢掉。
final class ShareCancel: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var progress: Progress?

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        let current: Progress? = lock.withLock {
            cancelled = true
            return progress
        }
        current?.cancel()
    }

    func track(_ next: Progress) {
        if lock.withLock({ progress = next; return cancelled }) { next.cancel() }
    }
}

/// 把一件提供者内容读进暂存目录。大文件只走系统的文件表示，从不整件进内存。
struct ShareIntake: Sendable {
    let handoff: ShareHandoff
    let submission: UUID
    var cancel = ShareCancel()

    func read(_ provider: NSItemProvider) async -> Result<SharePiece, ShareSkip> {
        do {
            let route = ShareRoute.choose(types: provider.registeredTypeIdentifiers, suggestedName: provider.suggestedName)
            let piece: SharePiece
            switch route {
            case let .file(type, kind): piece = try await file(provider, type: type, kind: kind)
            case .fileURL: piece = try await fileAddress(provider)
            case .link: piece = try await link(provider)
            case let .text(type): piece = try await text(provider, type: type)
            case .unsupported: return .failure(.unsupported)
            }
            guard !cancel.isCancelled else {
                handoff.discard(submission)
                return .failure(.unreadable)
            }
            return .success(piece)
        } catch {
            if cancel.isCancelled { handoff.discard(submission) }
            return .failure(Self.reason(error))
        }
    }

    static func reason(_ error: Error) -> ShareSkip {
        if let skip = error as? ShareSkip { return skip }
        switch error as? HandoffError {
        case .tooLarge: return .tooLarge
        case .emptyFile: return .empty
        case .storage: return .storage
        default: return .unreadable
        }
    }

    private func stage(_ url: URL, type: String, kind: String, suggestedName: String?) throws -> SharePiece {
        guard !cancel.isCancelled else { throw ShareSkip.unreadable }
        let uti = UTType(type)
        let name = Self.filename(suggested: suggestedName, source: url, type: uti)
        // 类型太笼统时按扩展名推断。
        let mime = uti?.preferredMIMEType
            ?? UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType
            ?? "application/octet-stream"
        return .file(try handoff.stage(url, submission: submission, kind: kind, filename: name, mimeType: mime))
    }

    static func filename(suggested: String?, source: URL, type: UTType?) -> String {
        let fallback = source.lastPathComponent
        guard let suggested, !suggested.isEmpty else { return fallback }
        guard (suggested as NSString).pathExtension.isEmpty else { return suggested }
        let ext = source.pathExtension.isEmpty ? type?.preferredFilenameExtension ?? "" : source.pathExtension
        return ext.isEmpty ? suggested : suggested + "." + ext
    }

    private func file(_ provider: NSItemProvider, type: String, kind: String) async throws -> SharePiece {
        var suggested = provider.suggestedName
        // 来源没给名字时，系统会把临时副本改成类型名。同时给了文件地址的，从地址里取原名。
        if (suggested ?? "").isEmpty, provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let original = try? await address(provider, type: UTType.fileURL.identifier), original.isFileURL {
            suggested = original.lastPathComponent
        }
        let name = suggested
        return try await withCheckedThrowingContinuation { continuation in
            // 系统给的临时文件只在这个回调里有效，就地分块复制完再返回。
            let progress = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                continuation.resume(with: Result {
                    guard let url else { throw error ?? ShareSkip.unreadable }
                    return try stage(url, type: type, kind: kind, suggestedName: name)
                })
            }
            cancel.track(progress)
        }
    }

    private func value(_ provider: NSItemProvider, type: String) async throws -> NSSecureCoding {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, error in
                if let item { continuation.resume(returning: item) }
                else { continuation.resume(throwing: error ?? ShareSkip.unreadable) }
            }
        }
    }

    /// 让系统按对象类型还原。直接取原始条目时，iOS 给的网址是一段属性表数据。
    private func object<T>(_ provider: NSItemProvider, _ type: T.Type) async -> T?
    where T: _ObjectiveCBridgeable, T._ObjectiveCType: NSItemProviderReading {
        guard provider.canLoadObject(ofClass: type) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: type) { value, _ in continuation.resume(returning: value) }
        }
    }

    private func address(_ provider: NSItemProvider, type: String) async throws -> URL {
        if let url = await object(provider, URL.self) { return url }
        let item = try await value(provider, type: type)
        if let url = item as? URL { return url }
        if let string = item as? String, let url = URL(string: string) { return url }
        if let data = item as? Data {
            if data.starts(with: Data("bplist".utf8)) {
                let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Any]
                if let string = list?.first as? String, let url = URL(string: string) { return url }
            } else if let url = URL(dataRepresentation: data, relativeTo: nil) {
                return url
            }
        }
        throw ShareSkip.unreadable
    }

    /// 只有一个文件地址的来源。目录不收。
    private func fileAddress(_ provider: NSItemProvider) async throws -> SharePiece {
        let url = try await address(provider, type: UTType.fileURL.identifier)
        guard url.isFileURL else { throw ShareSkip.unreadable }
        return try copy(url, suggestedName: provider.suggestedName)
    }

    private func copy(_ url: URL, suggestedName: String?) throws -> SharePiece {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // 不许来源指回我们自己的共享目录。
        guard !url.resolvingSymlinksInPath().path.hasPrefix(handoff.root.resolvingSymlinksInPath().path + "/")
        else { throw ShareSkip.unreadable }
        let type = UTType(filenameExtension: url.pathExtension) ?? .data
        let kind = type.conforms(to: .image) ? "image" : type.conforms(to: .audio) ? "audio" : "file"
        return try stage(url, type: type.identifier, kind: kind, suggestedName: suggestedName)
    }

    private func link(_ provider: NSItemProvider) async throws -> SharePiece {
        let url = try await address(provider, type: UTType.url.identifier)
        if url.isFileURL { return try copy(url, suggestedName: provider.suggestedName) }
        // 只收网页地址，其他协议的链接当文字。
        let value = url.absoluteString
        guard value.utf8.count <= ShareHandoff.maxTextLength else { throw ShareSkip.textTooLong }
        return ShareHandoff.isWebLink(value) ? .link(value) : .text(value)
    }

    private func text(_ provider: NSItemProvider, type: String) async throws -> SharePiece {
        let string: String
        let item: NSSecureCoding
        if let value = await object(provider, String.self) { item = value as NSString }
        else { item = try await value(provider, type: type) }
        if let value = item as? String { string = value }
        else if let value = item as? NSAttributedString { string = value.string }
        else if let data = item as? Data, data.count <= ShareHandoff.maxTextLength * 4,
                let value = String(data: data, encoding: .utf8) { string = value }
        else if let url = item as? URL, url.isFileURL { return try copy(url, suggestedName: provider.suggestedName) }
        else if item is Data { throw ShareSkip.textTooLong }
        else { throw ShareSkip.unreadable }
        guard string.count <= ShareHandoff.maxTextLength else { throw ShareSkip.textTooLong }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ShareSkip.empty }
        // 整段就是一个网址的，按链接记。
        return ShareHandoff.isWebLink(trimmed) && !trimmed.contains(where: \.isWhitespace) ? .link(trimmed) : .text(string)
    }
}
