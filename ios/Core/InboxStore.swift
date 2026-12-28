import Foundation

// 本机首页的读写边界。网络响应单独解码，未知类型在映射时按笔记展示。
enum InboxKind: String, Codable, CaseIterable, Sendable {
    case article, idea, task, note
}

struct InboxDraft: Codable, Equatable, Sendable {
    var text = ""
    var selectedKind: InboxKind? = nil  // nil 表示尚未手选
    var reminderAt: Date? = nil         // 仅保存用户明确选定的时间
    var reminderSuppressed: Bool? = nil // 本条明确选择「不用提醒」，旧草稿未记录
    var attachments: [InboxAttachment] = []
    var reflection: CaptureReflection? = nil
    var shareNote: String? = nil
    var title: String? = nil            // a title that came with shared content, at most 500 characters
}

extension InboxDraft {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        text = try values.decodeIfPresent(String.self, forKey: .text) ?? ""
        selectedKind = try values.decodeIfPresent(InboxKind.self, forKey: .selectedKind)
        reminderAt = try values.decodeIfPresent(Date.self, forKey: .reminderAt)
        reminderSuppressed = try values.decodeIfPresent(Bool.self, forKey: .reminderSuppressed)
        attachments = try values.decodeIfPresent([InboxAttachment].self, forKey: .attachments) ?? []
        reflection = try values.decodeIfPresent(CaptureReflection.self, forKey: .reflection)
        shareNote = try values.decodeIfPresent(String.self, forKey: .shareNote)
        title = try values.decodeIfPresent(String.self, forKey: .title)
    }
}

enum LocalReminderState: String, Codable, Sendable {
    case none, pending, registered, denied, failed
}

/// How the server treats a record. nil until it has been sent with a known policy.
enum InboxProcessing: String, Codable, Sendable { case storageOnly, allowed, needsConfirmation }

struct InboxTranscript: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case pending, succeeded, failed, unavailable }
    let state: State
    let text: String?
    let message: String?  // reason to show for failed and unavailable
}

/// 列表上的处理状态。`running` 时转圈，并且前台要接着同步。
struct InboxActivity: Codable, Hashable, Sendable {
    let text: String
    var running = true
    /// 服务端处理失败时能重跑的环节。
    var retryStage: String? = nil
}

struct InboxItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let createdAt: Date
    let kind: InboxKind
    let text: String
    let completedAt: Date?
    let reminderAt: Date?
    let reminderState: LocalReminderState
    let revision: Int
    var attachments: [InboxAttachment] = []
    var reflection: CaptureReflection? = nil
    var shareNote: String? = nil
    var processing: InboxProcessing? = nil
    var activity: InboxActivity? = nil
    var transcript: InboxTranscript? = nil
    /// Attachments added on another device whose bytes are not here yet. Fetch with `attachmentFile(_:)`.
    var notDownloaded: Set<UUID> = []
    // Filled from the server once the record has synced.
    var title: String? = nil
    var taskStatus: String? = nil  // open, done, paused, dropped
    var deadlineNote: String? = nil  // a due date as said, never scheduled
    var reminderSuggestion: InboxReminderSuggestion? = nil
    var proposals: [InboxVoiceProposal] = []  // pending changes this record asked for
    var supplements: [String] = []  // additions confirmed from later recordings
    var actionQueued = false        // a choice about this record is waiting to be sent
    var actionNotice: String? = nil  // why the last queued choice was not carried out
    var bookmarked = false
    var archived = false
    var read: Bool? = nil            // nil: the server has no read state, offer no unread marks
    var unread = false               // show the unread mark: an analysed, unread, unarchived article
}

struct InboxSnapshot: Equatable, Sendable {
    var items: [InboxItem] = []      // archived records are in `archived`
    var draft = InboxDraft()
    var archived: [InboxItem] = []
}

enum InboxChange: Sendable {
    case capture(id: UUID, draft: InboxDraft)
    case edit(item: InboxItem, text: String)
    case complete(item: InboxItem)
    case reschedule(item: InboxItem, date: Date?)
}

struct InboxReceipt: Sendable {
    let snapshot: InboxSnapshot
    let undoID: UUID?
    var undoUntil: Date? = nil
}

extension Notification.Name {
    /// A background retry changed what `reminderState` says. Reload the items to show it.
    static let inboxReminderStatesChanged = Notification.Name("app.fubiao.inbox.reminderStatesChanged")
}

protocol InboxStore: Sendable {
    func load() async throws -> InboxSnapshot
    func saveDraft(_ draft: InboxDraft) async throws
    // 收下和清空对应草稿一起提交。只有成功返回后才允许展示回执。
    func apply(_ change: InboxChange) async throws -> InboxReceipt
    func apply(_ change: InboxChange, undoWindow: TimeInterval) async throws -> InboxReceipt
    // 过时的撤销不得覆盖更新的内容或草稿。
    func undo(_ id: UUID) async throws -> InboxSnapshot
    func reconcileReminders() async throws -> InboxSnapshot
}

extension InboxStore {
    func apply(_ change: InboxChange, undoWindow: TimeInterval) async throws -> InboxReceipt {
        try await apply(change)
    }
}
