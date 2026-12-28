import Foundation

enum InboxAttachmentKind: String, Codable, Sendable { case audio, image, file }

struct InboxAttachment: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let kind: InboxAttachmentKind
    let filename: String
    let mimeType: String
    let byteCount: Int64
    let sha256: String
    let durationMilliseconds: Int?
}

enum CaptureReflection: String, Codable, Sendable { case saveOnly, requestReflection }

struct CaptureRecovery: Codable, Equatable, Sendable, Identifiable {
    enum Origin: String, Codable, Sendable { case importFile, recording, interruptedRecording }
    var id: UUID { attachment.id }
    let attachment: InboxAttachment
    let origin: Origin
    let reflection: CaptureReflection?
    /// Offer recovery when true: recordings, and originals kept after their record was deleted elsewhere.
    /// An unreferenced import is false; it may belong to a share that is still being imported.
    var needsAttention = false
}

extension CaptureRecovery {
    // Manifests written before `needsAttention` do not carry it.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        attachment = try values.decode(InboxAttachment.self, forKey: .attachment)
        origin = try values.decode(Origin.self, forKey: .origin)
        reflection = try values.decodeIfPresent(CaptureReflection.self, forKey: .reflection)
        needsAttention = try values.decodeIfPresent(Bool.self, forKey: .needsAttention) ?? false
    }
}

struct InboxRecording: Equatable, Identifiable, Sendable {
    let id: UUID
    let elapsed: TimeInterval
    let level: Float
}

/// An import/recording is staged durably before it is referenced by a draft.
protocol InboxCaptureMedia: Sendable {
    func importFile(_ url: URL, id: UUID, kind: InboxAttachmentKind, filename: String?, mimeType: String?) async throws -> InboxAttachment
    /// Every original no draft or record refers to. Besides what needs attention this includes files of a
    /// share import still in progress, so check `needsAttention` before offering recovery.
    /// Also removes imports left unreferenced for seven days; recordings are only removed by the user.
    func recoverableMedia() async throws -> [CaptureRecovery]
    func discardMedia(_ id: UUID) async throws
    func localFile(for attachment: InboxAttachment) async throws -> URL
    func startRecording() async throws -> UUID
    func currentRecording() async -> InboxRecording?
    func finishRecording(_ id: UUID, reflection: CaptureReflection) async throws -> InboxAttachment
    func cancelRecording(_ id: UUID) async throws
    func setReflection(on itemID: UUID, to choice: CaptureReflection) async throws -> InboxSnapshot
}

enum CaptureMediaError: LocalizedError {
    case invalidFile, missing, tooLarge, tooMany, changed, inUse, recording, permission, tooShort, unavailable, expiredChoice

    var errorDescription: String? {
        switch self {
        case .invalidFile: return "无法读取这个文件，请重新选择。"
        case .missing: return "原件暂时无法读取，请检查存储后重试。"
        case .tooLarge: return "单个附件不能超过 200 MiB。"
        case .tooMany: return "一条记录最多可收下 20 个附件。"
        case .changed: return "同一导入标识的原件发生变化，请重新选择。"
        case .inUse: return "这份原件仍被草稿或记录使用。"
        case .recording: return "录音状态已变化，请重新打开录音面板。"
        case .permission: return "麦克风权限未打开，可在系统设置中开启。"
        case .tooShort: return "录音太短，请再录一次。"
        case .unavailable: return "当前环境无法录音。"
        case .expiredChoice: return "这条收下的选择已结束。"
        }
    }
}
