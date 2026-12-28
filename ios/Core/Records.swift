import Foundation

// 记录详情与编辑。读写都先落本机：`InboxRecords` 离线可用，需要服务器的动作在 `InboxAssistant`。
// 服务端的枚举值按字符串给出，遇到没见过的值按原样显示或忽略，不报错。

/// Everything a record page shows, built from what is on this device.
struct RecordDetail: Equatable, Sendable {
    let item: InboxItem                // text, note (`shareNote`), title, reminder, attachments, proposals...
    var title: String                  // the server's or the user's title, else the first line
    var source: RecordSource? = nil
    var captureNotes: [String] = []    // notes added when the same link was saved again
    var processing: ProcessingProgress? = nil   // nil when nothing is running, waiting or failed
    var extraction: ContentExtraction? = nil
    var analysis: RecordAnalysis? = nil         // a summary by the model; never present it as the original
    var analysisStale = false                   // the summary was made from an earlier version of the original
    var originalText: String? = nil             // what was captured, never edited; nil when this device lacks it
    var reminderHistory: [ReminderChange]? = nil   // oldest first; nil = unknown, not "never changed"
    var otherDeviceRings: Bool? = nil           // nil = unknown. Say another device will ring only when true.
    var snapshot: RecordSnapshot? = nil         // nil until `InboxAssistant.refresh` fetched it
    var activeSkill: String? = nil              // the interactive skill the conversation is in
    var messageCount = 0
    var externalCopies: [ExternalCopy] = []     // written knowledge copies; ask before deleting
    var synced = false                          // the server has this record; server actions need it
    var poster: PosterContent
}

/// One entry of the server's record of a reminder, as of the last sync.
struct ReminderChange: Equatable, Sendable {
    let action: String              // confirmed, rescheduled, cancelled...; ignore values you do not know
    var remindAt: Date? = nil
    var deviceID: UUID? = nil
    let at: Date
}

struct RecordSource: Equatable, Sendable {
    let kind: String            // wechat, web, x, github, xiaohongshu, douyin, bilibili, voice, text, image, file
    var url: URL? = nil         // only http and https
    var siteName: String? = nil
    var author: String? = nil
    var publishedAt: Date? = nil
}

struct ProcessingProgress: Equatable, Sendable {
    var stage: String? = nil    // transcribe, extract, analyze
    let state: String           // waiting (asked here, not sent), queued, running, retrying, failed, cancelled
    var message: String? = nil  // reason, ready to show
    var retryable = false
    var isRunning: Bool { ["waiting", "queued", "running", "retrying"].contains(state) }
}

struct ContentExtraction: Equatable, Sendable {
    let state: String               // not_applicable, pending, succeeded, partial, failed
    var coverage: String? = nil     // full, partial, none. Say so when partial.
    var manual = false              // the user supplied the text
    var message: String? = nil      // ready to show
    var errorCode: String? = nil    // login_required, timeout, empty_content... for guidance only
}

struct RecordAnalysis: Equatable, Sendable {
    struct Assessment: Equatable, Sendable, Identifiable {
        var id: String { dimension }
        let dimension: String
        let label: String            // show as given, do not translate
        let level: String            // low, medium, high
        let levelLabel: String
        let reason: String
        var higherIsBetter: Bool? = nil   // false: high is a warning sign
    }
    struct Relation: Equatable, Sendable {
        let itemID: UUID
        let title: String
        let reason: String
    }
    struct Repository: Equatable, Sendable {
        let purpose: String
        let conditions: String
        let limitations: String
    }
    var coverage = "full"
    var oneLine = ""
    var summary = ""
    var category: String? = nil
    var keyPoints: [String] = []
    var assessments: [Assessment] = []
    var relations: [Relation] = []
    var limitations = ""
    var reason = ""                  // non-empty when only part of the text was available
    var repository: Repository? = nil
}

struct RecordSnapshot: Equatable, Sendable {
    struct Paragraph: Equatable, Sendable, Identifiable {
        let id: String
        let index: Int
        let section: Int
        let kind: String    // text, heading, code, quote, list. Plain text, never HTML.
        let text: String
    }
    let id: UUID
    var title: String? = nil
    var siteName: String? = nil
    var url: URL? = nil
    var coverage = "full"
    var coverageNote: String? = nil
    var manual = false
    var paragraphs: [Paragraph] = []   // empty once the server has discarded the original after analysis
}

struct ExternalCopy: Equatable, Sendable, Identifiable {
    var id: String { draftID.uuidString + target }
    let draftID: UUID
    let target: String
    let reference: String
}

/// Only what may leave in a shared image. It has no field for notes, conversations or content judgements.
struct PosterContent: Equatable, Sendable {
    var title: String
    var text: String                 // the record's own body
    var oneLine: String? = nil       // the model's summary, label it as such
    var keyPoints: [String] = []
    var url: URL? = nil
    var siteName: String? = nil
    var author: String? = nil
    var capturedAt: Date
}

/// Changes besides the body (`InboxChange.edit`), completion and reminder times.
enum RecordEdit: Equatable, Sendable {
    case title(String)
    case note(String)
    case kind(InboxKind)
    case bookmarked(Bool)
    case archived(Bool)
    case taskStatus(String)          // open, paused, dropped; finish with `InboxChange.complete`
}

struct SearchHit: Equatable, Sendable, Identifiable {
    var id: String { "\(itemID.uuidString)/\(field)/\(paragraphID ?? "")/\(messageID?.uuidString ?? "")" }
    let itemID: UUID
    let title: String
    let field: String                // title, body, note, snapshot, transcript, message, analysis, attachment
    let snippet: String
    var archived = false
    var capturedAt: Date? = nil
    var paragraphID: String? = nil
    var messageID: UUID? = nil       // open the conversation
}

/// 对话里写到一半的一句话。同一句重发用同一对编号，内容一改就换新的，服务器不会收两遍。
/// 和它的附件一起由资料库记着：附件归草稿所有，不进「待找回」，也不会被清理。
struct TalkDraft: Codable, Equatable, Sendable {
    var id = UUID()
    var replyID = UUID()
    var text = ""
    var attachments: [InboxAttachment] = []

    /// 「先不答」「换个问法」替用户说的固定话，撤回时不当原话放回。
    static let pass = "先跳过这个问题，请问下一个。"
    static let rephrase = "请换个问法，还是问这个问题。"

    enum Change: Sendable {
        case text(String)
        case attach(InboxAttachment)
        case detach(UUID)
    }

    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty
    }

    mutating func apply(_ change: Change) {
        let old = self
        switch change {
        case .text(let value): text = value
        case .attach(let attachment):
            if !attachments.contains(where: { $0.id == attachment.id }) { attachments.append(attachment) }
        case .detach(let id): attachments.removeAll { $0.id == id }
        }
        if self != old { renumber() }
    }

    /// 撤回的话、或另一条记录并过来的草稿，接在现有内容前面。
    mutating func prepend(_ words: String, _ files: [InboxAttachment]) {
        text = [words, text].filter { !$0.isEmpty }.joined(separator: "\n")
        attachments = files + attachments.filter { one in !files.contains { $0.id == one.id } }
        renumber()
    }

    private mutating func renumber() {
        id = UUID()
        replyID = UUID()
    }
}

struct DeletedRecord: Equatable, Sendable {
    let id: UUID
    /// 别处删了记录、用户选保留本机版本时另建的那一条；没写完的字跟过去。
    var movedTo: UUID?
}

/// Reads and edits on this device. All of it works offline.
protocol InboxRecords: Sendable {
    /// Follows merged ids. nil once the record is deleted; the page offers a way back.
    func detail(_ id: UUID) async throws -> RecordDetail?
    /// Saved, then sent after the undo window. Undo with `InboxStore.undo(receipt.undoID)`.
    func edit(_ item: InboxItem, _ edit: RecordEdit, undoWindow: TimeInterval) async throws -> InboxReceipt
    /// Disappears at once; the server is told only after the undo window.
    func delete(_ item: InboxItem, removeExternalCopies: Bool, undoWindow: TimeInterval) async throws -> InboxReceipt
    /// Does nothing until the server has reported a read state (`InboxItem.read` is non-nil).
    func setRead(_ id: UUID, _ read: Bool) async throws
    func saveReadPosition(_ id: UUID, paragraph: String) async throws
    func chatDraft(_ itemID: UUID) async throws -> TalkDraft
    /// 一次只改一处并回报改完的草稿，不整份覆盖：撤回在同一个库里往草稿放话，不能被旧内容盖掉。
    /// 从草稿拿掉的原件变回无主，删掉还是留给找回由调用方决定。
    @discardableResult func editChatDraft(_ itemID: UUID, _ change: TalkDraft.Change) async throws -> TalkDraft
    /// Searches what is on this device, archived records included.
    func search(_ query: String) async throws -> [SearchHit]
    func recentSearches() async throws -> [String]
    func addRecentSearch(_ query: String) async throws
    func clearRecentSearches() async throws
    /// 删定了、界面可以清掉按编号放着的草稿的记录。清完用 `settleDeletion` 销记号，中途被结束下次再给。
    func clearableDeletions() async throws -> [DeletedRecord]
    func settleDeletion(_ id: UUID) async throws
}

/// For fakes in interface tests: conform to this and write only the methods under test. Real types conform to
/// `InboxRecords` itself, so the compiler checks that nothing silently falls back to these.
protocol InboxRecordsStub: InboxRecords {}

extension InboxRecordsStub {
    func detail(_ id: UUID) async throws -> RecordDetail? { nil }
    func edit(_ item: InboxItem, _ edit: RecordEdit, undoWindow: TimeInterval) async throws -> InboxReceipt {
        throw InboxActionError.notSyncing
    }
    func delete(_ item: InboxItem, removeExternalCopies: Bool, undoWindow: TimeInterval) async throws -> InboxReceipt {
        throw InboxActionError.notSyncing
    }
    func setRead(_ id: UUID, _ read: Bool) async throws {}
    func saveReadPosition(_ id: UUID, paragraph: String) async throws {}
    func chatDraft(_ itemID: UUID) async throws -> TalkDraft { TalkDraft() }
    func editChatDraft(_ itemID: UUID, _ change: TalkDraft.Change) async throws -> TalkDraft { TalkDraft() }
    func search(_ query: String) async throws -> [SearchHit] { [] }
    func recentSearches() async throws -> [String] { [] }
    func addRecentSearch(_ query: String) async throws {}
    func clearRecentSearches() async throws {}
    func clearableDeletions() async throws -> [DeletedRecord] { [] }
    func settleDeletion(_ id: UUID) async throws {}
}
