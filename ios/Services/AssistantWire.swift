import Foundation

struct RemoteFailure: Codable, Equatable, Sendable {
    var code: String? = nil
    var message: String? = nil
    var retryable: Bool? = nil
}

struct RemoteMessage: Codable, Equatable, Sendable {
    struct Citation: Codable, Equatable, Sendable {
        var itemId: UUID? = nil
        var title: String? = nil
        var paragraphId: String? = nil
        var quote: String? = nil
    }
    struct Structured: Codable, Equatable, Sendable {
        var value: String? = nil
        var cost: String? = nil
        var feasibility: String? = nil
        var assumptions: [String]? = nil
        var risks: [String]? = nil
        var experiment: String? = nil
        var nextQuestion: String? = nil
        var decision: String? = nil
    }
    let id: UUID
    let itemId: UUID
    let seq: Int
    let role: String
    var kind: String? = nil
    var skillId: String? = nil
    var text: String
    var status: String
    var error: RemoteFailure? = nil
    var replyTo: UUID? = nil
    var attachments: [RemoteAttachment]? = nil
    var citations: [Citation]? = nil
    var structured: Structured? = nil
    var createdAt: Date

    var local: RecordMessage {
        RecordMessage(
            id: id, fromUser: role == "user", kind: kind ?? "text", skillID: skillId, text: text, status: status,
            errorMessage: error?.message, replyTo: replyTo,
            citations: (citations ?? []).map {
                .init(itemID: $0.itemId, title: $0.title ?? "", paragraphID: $0.paragraphId, quote: $0.quote ?? "")
            },
            conclusion: structured.map {
                .init(value: $0.value, cost: $0.cost, feasibility: $0.feasibility, assumptions: $0.assumptions ?? [],
                      risks: $0.risks ?? [], experiment: $0.experiment, nextQuestion: $0.nextQuestion, decision: $0.decision)
            },
            attachments: (attachments ?? []).compactMap(\.listed), createdAt: createdAt)
    }
}

extension RemoteAttachment {
    init(uploaded value: InboxAttachment) {
        self.init(id: value.id, byteSize: value.byteCount, sha256: value.sha256, state: "ready", uploadedBytes: value.byteCount,
                  kind: value.kind.rawValue, filename: value.filename, mimeType: value.mimeType,
                  durationMs: value.durationMilliseconds)
    }
}

struct RemoteMessages: Decodable { let messages: [RemoteMessage] }
struct RemoteExchange: Decodable { let message: RemoteMessage; let reply: RemoteMessage }
struct RemoteSkillStart: Decodable { let item: RemoteItem; let reply: RemoteMessage }

struct RemoteSkill: Codable, Sendable {
    let id: String
    let name: String
    var description: String? = nil
    var mode: String? = nil
    var appliesTo: [String]? = nil

    var local: RecordSkill {
        RecordSkill(id: id, name: name, detail: description ?? "", interactive: mode == "interactive", appliesTo: appliesTo ?? [])
    }
}
struct RemoteSkills: Decodable { let skills: [RemoteSkill] }

struct RemoteHit: Decodable {
    let itemId: UUID
    let title: String
    var archived: Bool? = nil
    let field: String
    var paragraphId: String? = nil
    var messageId: UUID? = nil
    let snippet: String
    var capturedAt: Date? = nil

    var local: SearchHit {
        SearchHit(itemID: itemId, title: title, field: field, snippet: snippet, archived: archived ?? false,
                  capturedAt: capturedAt, paragraphID: paragraphId, messageID: messageId)
    }
}
struct RemoteHits: Decodable { let hits: [RemoteHit] }

struct RemoteQuestion: Codable, Equatable, Sendable {
    struct Point: Codable, Equatable, Sendable {
        let text: String
        var kind: String? = nil
        var citations: [Int]? = nil
    }
    struct Citation: Codable, Equatable, Sendable {
        let n: Int
        var origin: String? = nil
        var itemId: UUID? = nil
        var title: String? = nil
        var field: String? = nil
        var paragraphId: String? = nil
        var messageId: UUID? = nil
        var quote: String? = nil
    }
    struct ReadScope: Codable, Equatable, Sendable { var note: String? = nil }
    let id: UUID
    var question: String
    var status: String
    var grounded: Bool? = nil
    var answer: String? = nil
    var points: [Point]? = nil
    var gap: String? = nil
    var citations: [Citation]? = nil
    var readScope: ReadScope? = nil
    var error: RemoteFailure? = nil
    var createdAt: Date

    var local: AskedQuestion {
        AskedQuestion(
            id: id, question: question, status: status, grounded: grounded, answer: answer,
            points: (points ?? []).map { .init(text: $0.text, isInference: $0.kind != "source", citations: $0.citations ?? []) },
            gap: gap,
            citations: (citations ?? []).map {
                SourceCitation(number: $0.n, fromKnowledge: $0.origin == "knowledge", itemID: $0.itemId, title: $0.title ?? "",
                               field: $0.field, paragraphID: $0.paragraphId, messageID: $0.messageId, quote: $0.quote ?? "")
            },
            readScope: readScope?.note, errorMessage: error?.message, createdAt: createdAt)
    }
}

struct RemoteDraft: Codable, Equatable, Sendable {
    struct Preview: Codable, Equatable, Sendable {
        let target: String
        var mode: String? = nil
        var path: String? = nil
        var diff: String? = nil
        var contentHash: String? = nil
        var error: RemoteFailure? = nil
    }
    struct Write: Codable, Equatable, Sendable {
        let target: String
        let status: String
        var externalRef: String? = nil
        var error: RemoteFailure? = nil
    }
    struct Source: Codable, Equatable, Sendable {
        var itemId: UUID? = nil
        var title: String? = nil
        var url: String? = nil
        var quote: String? = nil
    }
    let id: UUID
    let version: Int
    let status: String
    var title: String
    var text: String
    var targets: [String]
    var sources: [Source]? = nil
    var previews: [Preview]? = nil
    var writes: [Write]? = nil
    var updatedAt: Date

    var local: KnowledgeDraft {
        KnowledgeDraft(
            id: id, version: version, status: status, title: title, text: text, targets: targets,
            sources: (sources ?? []).map {
                .init(itemID: $0.itemId, title: $0.title ?? "", url: SQLiteInboxStore.web($0.url), quote: $0.quote ?? "")
            },
            previews: (previews ?? []).map {
                .init(target: $0.target, mode: $0.mode, path: $0.path, diff: $0.diff, contentHash: $0.contentHash,
                      errorMessage: $0.error?.message)
            },
            writes: (writes ?? []).map {
                .init(target: $0.target, status: $0.status, reference: $0.externalRef, errorMessage: $0.error?.message)
            },
            updatedAt: updatedAt)
    }
}
struct RemoteDrafts: Decodable { let drafts: [RemoteDraft] }

struct RemoteLookup: Decodable {
    struct Hit: Decodable { let target: String; let title: String; let path: String; let snippet: String }
    let results: [Hit]
}
