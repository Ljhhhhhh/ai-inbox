import Foundation

// 对话、索问、精选，以及其他需要服务器的动作。读缓存离线可用；外发须有授权，不能发时照实抛错。

struct RecordMessage: Equatable, Sendable, Identifiable {
    struct Citation: Equatable, Sendable {
        var itemID: UUID? = nil
        var title = ""
        var paragraphID: String? = nil
        var quote = ""
    }
    /// `grill_me`, `value_feasibility` and `conclusion` results; absent parts stay empty.
    struct Conclusion: Equatable, Sendable {
        var value: String? = nil
        var cost: String? = nil
        var feasibility: String? = nil
        var assumptions: [String] = []
        var risks: [String] = []
        var experiment: String? = nil
        var nextQuestion: String? = nil
        var decision: String? = nil      // only ever the user's own words
    }
    let id: UUID
    let fromUser: Bool
    var kind = "text"                    // text, question, analysis, conclusion
    var skillID: String? = nil
    var text = ""
    /// waiting (saved here, not sent yet), queued, running, stopping (asked to stop), succeeded, failed, cancelled.
    var status = "succeeded"
    var errorMessage: String? = nil
    var replyTo: UUID? = nil
    var citations: [Citation] = []
    var conclusion: Conclusion? = nil
    var attachments: [InboxAttachment] = []
    var createdAt: Date
    var isPending: Bool { ["waiting", "queued", "running", "stopping"].contains(status) }
}

struct RecordSkill: Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    let detail: String
    let interactive: Bool        // false: one reply and done
    var appliesTo: [String] = []
}

struct OutgoingMessage: Sendable {
    let id: UUID                 // keep it when resending so nothing is said twice
    let replyID: UUID
    let itemID: UUID
    var text: String
    var skillID: String? = nil
    var attachments: [InboxAttachment] = []

    init(itemID: UUID, text: String, skillID: String? = nil, attachments: [InboxAttachment] = [],
         id: UUID = UUID(), replyID: UUID = UUID()) {
        self.id = id
        self.replyID = replyID
        self.itemID = itemID
        self.text = text
        self.skillID = skillID
        self.attachments = attachments
    }
}

struct SourceCitation: Equatable, Sendable {
    let number: Int
    var fromKnowledge = false        // from the external knowledge base, not from a record
    var itemID: UUID? = nil
    var title = ""
    var field: String? = nil
    var paragraphID: String? = nil
    var messageID: UUID? = nil
    var quote = ""
}

struct AskedQuestion: Equatable, Sendable, Identifiable {
    struct Point: Equatable, Sendable {
        let text: String
        let isInference: Bool        // false: taken from a source
        let citations: [Int]
    }
    let id: UUID
    let question: String
    /// waiting (saved here), queued, running, succeeded, failed, cancelled, invalidated (a source was deleted).
    var status = "waiting"
    var grounded: Bool? = nil        // false: show `gap` instead of an answer
    var answer: String? = nil
    var points: [Point] = []
    var gap: String? = nil
    var citations: [SourceCitation] = []
    var readScope: String? = nil     // what was actually read
    var errorMessage: String? = nil
    var createdAt: Date
}

struct KnowledgeTargetInfo: Equatable, Sendable, Identifiable {
    var id: String { target }
    let target: String               // obsidian, basic_memory
    let label: String
    var location: String? = nil
    var writable = false
    var reason: String? = nil        // why it cannot be used
}

struct KnowledgeDraft: Equatable, Sendable, Identifiable {
    struct Preview: Equatable, Sendable {
        let target: String
        var mode: String? = nil      // create, update, unchanged
        var path: String? = nil
        var diff: String? = nil
        var contentHash: String? = nil
        var errorMessage: String? = nil
    }
    struct Write: Equatable, Sendable {
        let target: String
        let status: String           // pending, written, failed, withdrawn, conflict
        var reference: String? = nil
        var errorMessage: String? = nil
    }
    struct Source: Equatable, Sendable {
        var itemID: UUID? = nil
        var title = ""
        var url: URL? = nil
        var quote = ""
    }
    let id: UUID
    var version = 1
    var status = "draft"             // draft, writing, synced, partial, failed, cancelled, withdrawing, withdrawn
    var title = ""
    var text = ""
    var targets: [String] = []
    var sources: [Source] = []
    var previews: [Preview] = []
    var writes: [Write] = []
    var updatedAt: Date
}

struct KnowledgeHit: Equatable, Sendable {
    let target: String
    let title: String
    let path: String
    let snippet: String
}

/// What the server is needed for. Cached reads work offline; everything else says why it cannot.
/// Actions on records are saved first and sent when possible. Knowledge writes are never queued: what is
/// written must be exactly the preview the user just saw.
protocol InboxAssistant: Sendable {
    // Records. `refresh` fetches the record, its original text and its conversation; it sends no content.
    func refresh(_ itemID: UUID) async throws
    func reprocess(_ itemID: UUID, stage: String) async throws          // extract, analyze, transcribe
    func cancelProcessing(_ itemID: UUID) async throws
    func supplementContent(_ itemID: UUID, title: String?, text: String, partial: Bool) async throws

    // Conversation. One reply at a time per record. Sending, retrying and asking throw
    // `ProcessingConsentError.required` without processing consent, `InboxActionError.storedOnly` for a
    // stored-only record and `.replying` while a reply is running.
    func messages(_ itemID: UUID) async throws -> [RecordMessage]       // cached, offline
    func skills() async throws -> [RecordSkill]                         // cached
    func send(_ message: OutgoingMessage) async throws
    func stop(replyID: UUID, itemID: UUID) async throws
    func retry(replyID: UUID, itemID: UUID) async throws
    func startSkill(_ skillID: String, itemID: UUID) async throws
    func endSkill(itemID: UUID) async throws

    // Search and questions.
    func searchOnline(_ query: String) async throws -> [SearchHit]
    func questions() async throws -> [AskedQuestion]                    // cached history, newest first
    func ask(_ id: UUID, question: String, itemIDs: [UUID]?, includeKnowledge: Bool) async throws
    func refreshQuestion(_ id: UUID) async throws -> AskedQuestion
    func retryQuestion(_ id: UUID) async throws
    func deleteQuestion(_ id: UUID) async throws

    // Knowledge. Nothing is written outside until `confirmDraft`.
    func knowledgeTargets() async throws -> [KnowledgeTargetInfo]
    func drafts(itemID: UUID?) async throws -> [KnowledgeDraft]         // cached
    func createDraft(_ id: UUID, itemID: UUID?, messageID: UUID?, questionID: UUID?, paragraphIDs: [String],
                     targets: [String]) async throws -> KnowledgeDraft
    func refreshDraft(_ id: UUID) async throws -> KnowledgeDraft        // also refreshes the previews
    func updateDraft(_ draft: KnowledgeDraft, title: String, text: String, targets: [String]) async throws -> KnowledgeDraft
    /// Writes what `draft.previews` showed; throws when anything changed since, so it is reviewed again.
    func confirmDraft(_ draft: KnowledgeDraft) async throws -> KnowledgeDraft
    func cancelDraft(_ id: UUID) async throws -> KnowledgeDraft
    func retryDraft(_ id: UUID) async throws -> KnowledgeDraft
    func withdrawDraft(_ id: UUID) async throws -> KnowledgeDraft
    func lookupKnowledge(_ query: String) async throws -> [KnowledgeHit]
}

/// For fakes in interface tests: conform to this and write only the methods under test. Real types conform to
/// `InboxAssistant` itself, so the compiler checks that nothing silently falls back to these.
protocol InboxAssistantStub: InboxAssistant {}

extension InboxAssistantStub {
    func refresh(_ itemID: UUID) async throws { throw InboxActionError.notSyncing }
    func reprocess(_ itemID: UUID, stage: String) async throws { throw InboxActionError.notSyncing }
    func cancelProcessing(_ itemID: UUID) async throws { throw InboxActionError.notSyncing }
    func supplementContent(_ itemID: UUID, title: String?, text: String, partial: Bool) async throws { throw InboxActionError.notSyncing }
    func messages(_ itemID: UUID) async throws -> [RecordMessage] { [] }
    func skills() async throws -> [RecordSkill] { [] }
    func send(_ message: OutgoingMessage) async throws { throw InboxActionError.notSyncing }
    func stop(replyID: UUID, itemID: UUID) async throws { throw InboxActionError.notSyncing }
    func retry(replyID: UUID, itemID: UUID) async throws { throw InboxActionError.notSyncing }
    func startSkill(_ skillID: String, itemID: UUID) async throws { throw InboxActionError.notSyncing }
    func endSkill(itemID: UUID) async throws { throw InboxActionError.notSyncing }
    func searchOnline(_ query: String) async throws -> [SearchHit] { throw InboxActionError.notSyncing }
    func questions() async throws -> [AskedQuestion] { [] }
    func ask(_ id: UUID, question: String, itemIDs: [UUID]?, includeKnowledge: Bool) async throws { throw InboxActionError.notSyncing }
    func refreshQuestion(_ id: UUID) async throws -> AskedQuestion { throw InboxActionError.notSyncing }
    func retryQuestion(_ id: UUID) async throws { throw InboxActionError.notSyncing }
    func deleteQuestion(_ id: UUID) async throws { throw InboxActionError.notSyncing }
    func knowledgeTargets() async throws -> [KnowledgeTargetInfo] { [] }
    func drafts(itemID: UUID?) async throws -> [KnowledgeDraft] { [] }
    func createDraft(_ id: UUID, itemID: UUID?, messageID: UUID?, questionID: UUID?, paragraphIDs: [String],
                     targets: [String]) async throws -> KnowledgeDraft { throw InboxActionError.notSyncing }
    func refreshDraft(_ id: UUID) async throws -> KnowledgeDraft { throw InboxActionError.notSyncing }
    func updateDraft(_ draft: KnowledgeDraft, title: String, text: String,
                     targets: [String]) async throws -> KnowledgeDraft { throw InboxActionError.notSyncing }
    func confirmDraft(_ draft: KnowledgeDraft) async throws -> KnowledgeDraft { throw InboxActionError.notSyncing }
    func cancelDraft(_ id: UUID) async throws -> KnowledgeDraft { throw InboxActionError.notSyncing }
    func retryDraft(_ id: UUID) async throws -> KnowledgeDraft { throw InboxActionError.notSyncing }
    func withdrawDraft(_ id: UUID) async throws -> KnowledgeDraft { throw InboxActionError.notSyncing }
    func lookupKnowledge(_ query: String) async throws -> [KnowledgeHit] { throw InboxActionError.notSyncing }
}
