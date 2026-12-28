import Foundation

enum SyncBlock: Equatable, Sendable {
    case needsApproval, declined, unsupportedProtection, differentLibrary, needsPairing
    case offline, serverUnavailable
}

struct PairingPreview: Equatable, Sendable {
    let id: UUID
    let address: URL
    let serverID: UUID
    let platform: String
    let waitingCount: Int
}

struct SyncConnection: Codable, Equatable, Sendable {
    let address: URL
    let serverID: UUID
    let deviceID: UUID
    let platform: String
    let enablesReminders: Bool
}

enum SyncAuthorization: String, Codable, Equatable, Sendable {
    case awaitingDecision
    case declined
    /// Allow the selected library to receive records under the server's verified storage-only policy.
    case allowStorageOnly
}

struct SyncPendingItem: Equatable, Identifiable, Sendable {
    enum State: Equatable, Sendable { case queued, blocked(SyncBlock), conflict, rejected(String) }
    let id: UUID
    let itemID: UUID
    let intent: String
    let state: State
    /// 额度、空间或输出上限挡下的项目：原件和文字都在本机，给「重试」按钮，调 `retryPending`。
    var canRetry = false
}

struct SyncConflict: Equatable, Identifiable, Sendable {
    let id: UUID
    let itemID: UUID
    let localText: String
    let serverText: String?
    let serverDeleted: Bool
    var serverVersion: Int? = nil
    var reminderVersion: Int? = nil
    var field = "body_text"      // body_text, note or title: which words the two texts are
    var typed: String? = nil     // deleted elsewhere: words typed in its conversation and never sent
    var typedFiles: [InboxAttachment] = []      // 对话里没发出去的附件
    var files: [InboxAttachment] = []           // 记录在别处删掉时，保留能带走的记录附件
    var missingFiles: [InboxAttachment] = []    // 这台手机上没有原件、带不过去的
}

enum SyncConflictChoice: Sendable {
    case keepServer, keepLocal, merge(String)
}

/// One kind of outside processing the server is currently configured to do.
struct ProcessingProvider: Equatable, Sendable, Identifiable {
    var id: String { purpose }
    let purpose: String       // analysis, vision, transcription, embedding, link_fetch; show unknown values as is
    let provider: String
    let model: String?
    let location: String?     // where it runs, as described by the server
    let dataSent: String?     // what leaves the server, nil when nothing does
}

/// What the user is asked to agree to. `scope` changes whenever a provider or address changes.
struct ProcessingOffer: Equatable, Sendable {
    let scope: String
    let providers: [ProcessingProvider]
}

enum ProcessingConsentError: LocalizedError {
    case unavailable, changed, required

    var errorDescription: String? {
        switch self {
        case .unavailable: return "服务器版本还不支持按授权处理，内容仍按只存着同步。"
        case .changed: return "服务器的处理方式已变化，请重新核对后再允许。"
        case .required: return "这条记录会被服务器处理，允许处理后才能提交。"
        }
    }
}

struct SyncStatus: Equatable, Sendable {
    var connection: SyncConnection?
    var authorization: SyncAuthorization = .awaitingDecision
    var block: SyncBlock? = .needsPairing
    var pending: [SyncPendingItem] = []
    var conflicts: [SyncConflict] = []
    var lastSyncedAt: Date?
    // Processing is a second grant on top of `.allowStorageOnly`, which keeps meaning "may sync".
    var processingOffer: ProcessingOffer? = nil  // nil when the server cannot do this or has not answered yet
    var processingAllowed = false                // new records are sent with the agreed scope
    var processingChanged = false                // the agreed offer changed; nothing uploads until confirmed
}

struct PairingInvitation: Equatable, Sendable {
    let code: String
    let uri: URL
    let expiresAt: Date
}

/// Pairing previews are short-lived and contain no code or credentials. UI confirms a preview before claiming.
protocol PairingSync: Sendable {
    func previewPairing(address: String, code: String) async throws -> PairingPreview
    func previewPairing(uri: URL) async throws -> PairingPreview
    func confirmPairing(_ preview: PairingPreview, deviceName: String, enableReminders: Bool) async throws -> SyncStatus
    func status() async throws -> SyncStatus
    /// `.declined` and `.allowStorageOnly` both withdraw any processing consent.
    func setAuthorization(_ choice: SyncAuthorization) async throws -> SyncStatus
    /// Sync and let the server process records captured from now on, exactly as `offer` describes.
    /// Throws `ProcessingConsentError.changed` when the offer is out of date.
    func allowProcessing(_ offer: ProcessingOffer) async throws -> SyncStatus
    /// Explicit request for one record that is stored only, or held because the offer changed.
    /// Requires consent to the current offer.
    func allowProcessing(itemID: UUID) async throws -> SyncStatus
    /// The original on this device. One listed in `InboxItem.notDownloaded` is downloaded and its digest
    /// verified first; reload the items afterwards. An interrupted download resumes on the next call.
    func attachmentFile(_ attachment: InboxAttachment) async throws -> URL
    // Choices about synced records. Each is saved first and then sent, so it also works offline: the items
    // show it as waiting until the server confirms. If the record moved on meanwhile, nothing changes and
    // `InboxItem.actionNotice` says why, next to the refreshed preview. Reload the items after each call.
    // A queued reschedule offline means the old reminder may still ring elsewhere; say so.
    /// "Don't remind me": the task stays and this suggestion is not offered again.
    func dismissReminderSuggestion(itemID: UUID) async throws
    /// Sends the recording for transcription again. Throws `ProcessingConsentError.required` without consent.
    func retryTranscription(itemID: UUID) async throws
    func selectVoiceTarget(_ proposal: InboxVoiceProposal, target: UUID) async throws
    /// Applies exactly the previewed change; `remindAt` overrides or supplies the time.
    func applyVoiceProposal(_ proposal: InboxVoiceProposal, remindAt: Date?) async throws
    /// Keeps the recording and leaves the task as it is, for good.
    func rejectVoiceProposal(_ proposal: InboxVoiceProposal) async throws
    func syncNow() async throws -> SyncStatus
    /// 用户按了「重试」：把 `canRetry` 的项目重新放回待传并同步一次。
    func retryPending(_ id: UUID) async throws -> SyncStatus
    func resolve(_ conflict: SyncConflict, choosing choice: SyncConflictChoice) async throws -> SyncStatus
    func invite() async throws -> PairingInvitation
}

extension PairingSync {
    func retryPending(_ id: UUID) async throws -> SyncStatus { try await syncNow() }
    func allowProcessing(_ offer: ProcessingOffer) async throws -> SyncStatus { throw ProcessingConsentError.unavailable }
    func allowProcessing(itemID: UUID) async throws -> SyncStatus { throw ProcessingConsentError.unavailable }
    func attachmentFile(_ attachment: InboxAttachment) async throws -> URL { throw CaptureMediaError.missing }
    func dismissReminderSuggestion(itemID: UUID) async throws { throw InboxActionError.notSyncing }
    func retryTranscription(itemID: UUID) async throws { throw InboxActionError.notSyncing }
    func selectVoiceTarget(_ proposal: InboxVoiceProposal, target: UUID) async throws { throw InboxActionError.notSyncing }
    func applyVoiceProposal(_ proposal: InboxVoiceProposal, remindAt: Date?) async throws { throw InboxActionError.notSyncing }
    func rejectVoiceProposal(_ proposal: InboxVoiceProposal) async throws { throw InboxActionError.notSyncing }
}
