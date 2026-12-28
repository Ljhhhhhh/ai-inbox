import Foundation

// Questions asked across records, and drafts for the external knowledge base.

extension SQLiteInboxStore {
    /// History, newest first, including what is still waiting to be sent from here.
    func questions() throws -> [AskedQuestion] {
        let queued = try queuedIntents()
        let deleted = Set(queued.filter { $0.intent == "unask" }.map(\.itemID))
        var result = try cached(RemoteQuestion.self, "question").map(\.local).filter { !deleted.contains($0.id) }
        for intent in queued where intent.intent == "ask" {
            guard let asked = intent.payload.message, !result.contains(where: { $0.id == asked.id }) else { continue }
            result.append(AskedQuestion(id: asked.id, question: asked.text,
                                        status: intent.issue?.message == nil ? "waiting" : "failed",
                                        errorMessage: intent.issue?.message, createdAt: asked.at))
        }
        return result.sorted { $0.createdAt > $1.createdAt }
    }

    func saveQuestion(_ value: RemoteQuestion) throws {
        try cache(value, "question", id: value.id.uuidString)
    }

    /// Saves a question or its deletion before anything is sent.
    func queueQuestion(_ intent: String, message: LocalMessage, request: SyncRequest?) throws {
        try db.transaction {
            if try queuedIntents(itemID: message.id).contains(where: { $0.intent == intent }) { return }
            if intent == "ask", try cached(RemoteQuestion.self, "question").contains(where: { $0.id == message.id }) { return }
            // Carries no record: the payload only needs somewhere to keep the words.
            let carrier = StoredItem(id: message.id, createdAt: message.at, kind: .note, text: "", reminderState: .none, revision: 0)
            var payload = PendingIntent(item: carrier, explicitKind: nil, timeZone: TimeZone.current.identifier)
            payload.message = message
            try db.exec("INSERT INTO outbox(operation_id,item_id,intent,payload,available_at,request) VALUES(?,?,?,?,?,?)", [
                .text((request?.key ?? UUID()).uuidString), .text(message.id.uuidString), .text(intent),
                .blob(try JSONEncoder().encode(payload)), .number(now().timeIntervalSince1970),
                try request.map { .blob(try JSONEncoder().encode($0)) } ?? .null
            ])
        }
    }

    /// Removes a question that never left this device. False when it may already be on the server.
    func withdrawQuestion(_ id: UUID) throws -> Bool {
        guard let intent = try queuedIntents(itemID: id).first(where: { $0.intent == "ask" }),
              intent.request == nil || intent.issue?.message != nil else { return false }
        try db.exec("DELETE FROM outbox WHERE operation_id=?", [.text(intent.id.uuidString)])
        return true
    }

    func forgetQuestion(_ id: UUID, operation: UUID) throws {
        try db.transaction {
            try db.exec("DELETE FROM cache WHERE kind='question' AND id=?", [.text(id.uuidString)])
            try db.exec("DELETE FROM outbox WHERE operation_id=? OR item_id=?",
                        [.text(operation.uuidString), .text(id.uuidString)])
        }
    }

    func saveDraft(_ value: RemoteDraft) throws {
        try cache(value, "draft", id: value.id.uuidString, sort: -value.updatedAt.timeIntervalSince1970)
    }

    func knowledgeDrafts(itemID: UUID?) throws -> [RemoteDraft] {
        let all = try cached(RemoteDraft.self, "draft")
        guard let itemID else { return all }
        return all.filter { draft in (draft.sources ?? []).contains { $0.itemId == itemID } }
    }

    /// Copies already written outside, so deleting the record can ask about them.
    func externalCopies(of item: UUID) throws -> [ExternalCopy] {
        try knowledgeDrafts(itemID: item).flatMap { draft in
            (draft.writes ?? []).filter { $0.status == "written" }.compactMap { write in
                write.externalRef.map { ExternalCopy(draftID: draft.id, target: write.target, reference: $0) }
            }
        }
    }
}
