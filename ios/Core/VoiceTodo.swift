import Foundation

/// A time the server read out of what was said or written. It is not a reminder until the user confirms it:
/// confirm with `InboxChange.reschedule(item:date:)`, or decline with `dismissReminderSuggestion`.
struct InboxReminderSuggestion: Codable, Equatable, Sendable {
    let remindAt: Date
    let timeZone: String
    let sourceText: String    // the words the time was read from
    let explanation: String
}

/// A change to an existing task that a later recording asked for. Nothing changes until it is applied.
struct InboxVoiceProposal: Codable, Equatable, Sendable, Identifiable {
    struct Target: Codable, Equatable, Sendable, Identifiable {
        let id: UUID
        let title: String
        let reminderAt: Date?
    }
    let id: UUID
    let sourceItemID: UUID    // the recording that asked
    /// select_target, reschedule, confirm_reminder, cancel_reminder, append_note, complete, pause, drop,
    /// reopen. Show unknown values without an apply button.
    let action: String
    let excerpt: String       // the user's own words
    let targetID: UUID?       // nil: the user picks one of `targets` first
    let targets: [Target]
    let currentReminderAt: Date?
    let proposedReminderAt: Date?
    let proposedStatus: String?
    let note: String?         // what append_note would add
    let needsTimeInput: Bool  // ask for a time and pass it to apply
    let reason: String?
    // The state this preview was built from; applying fails once any of it has changed.
    let revision: Int
    let sourceRevision: Int
    let targetVersion: Int?
    let reminderVersion: Int?
    /// The user has chosen; the server has not confirmed yet. Disable its buttons and say it is waiting.
    var pending = false
}

enum InboxActionError: LocalizedError {
    case notSyncing, unsynced, changed, timePassed, storedOnly, replying

    var errorDescription: String? {
        switch self {
        case .notSyncing: return "需要配对并允许同步后才能操作。"
        case .unsynced: return "这条记录还有改动没同步，同步后再试。"
        case .changed: return "内容已有变化，请按刷新后的结果重新确认。"
        case .timePassed: return "这个时间已过，请换个时间。"
        case .storedOnly: return "这条记录只存着，允许处理后才能使用。"
        case .replying: return "上一条回复还在生成，停止或等它完成后再发。"
        }
    }
}
