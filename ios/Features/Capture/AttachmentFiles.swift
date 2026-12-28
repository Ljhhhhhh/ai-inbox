import Foundation
import Observation

/// 取附件原件。别的设备上传的那些，点开才下载。
@MainActor
@Observable
final class AttachmentFiles {
    private(set) var downloading: Set<UUID> = []
    private(set) var failed: Set<UUID> = []
    /// 下载完以后记录要重读，`notDownloaded` 才会去掉它。
    @ObservationIgnored var onDownloaded: (() async -> Void)?
    @ObservationIgnored let media: (any InboxCaptureMedia)?
    @ObservationIgnored private let sync: (any PairingSync)?

    init(media: (any InboxCaptureMedia)?, sync: (any PairingSync)?) {
        self.media = media
        self.sync = sync
    }

    /// 失败时返回 nil，并记在 `failed` 里，再点一次就是重试。
    func url(for attachment: InboxAttachment, missing: Bool) async -> URL? {
        let id = attachment.id
        guard !downloading.contains(id) else { return nil }
        failed.remove(id)
        if missing { downloading.insert(id) }
        defer { downloading.remove(id) }
        do {
            let url: URL
            if let sync {
                url = try await sync.attachmentFile(attachment)
            } else if let media {
                url = try await media.localFile(for: attachment)
            } else {
                throw CancellationError()
            }
            if missing { await onDownloaded?() }
            return url
        } catch {
            failed.insert(id)
            return nil
        }
    }

    /// 预览用一份带原名的副本：标题看得懂，系统的标记功能也改不到原件。
    nonisolated static func previewCopy(of original: URL, named name: String, id: UUID) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("preview/" + id.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = name.replacingOccurrences(of: "/", with: "_")
        let copy = folder.appendingPathComponent([".", "..", ""].contains(safe) ? "附件" : safe)
        // APFS 上是写时复制，大文件也不占双份空间。
        try FileManager.default.copyItem(at: original, to: copy)
        return copy
    }
}
