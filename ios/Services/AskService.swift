import Foundation

// Online search, questions and the external knowledge base.

extension InboxSyncService {
    /// The query is the user's own content, so it needs sync authorization. Without processing consent the server
    /// is asked for full text only, which keeps the query away from any embedding provider.
    func searchOnline(_ query: String) async throws -> [SearchHit] {
        let value = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        guard !value.isEmpty else { return [] }
        let wire = try await writingWire()
        let consented = try await store.syncMetadata().processingConsent != nil
        var parts = URLComponents()
        parts.queryItems = [.init(name: "q", value: value), .init(name: "mode", value: consented ? "hybrid" : "fulltext"),
                            .init(name: "archived", value: "all"), .init(name: "limit", value: "30")]
        // A plus sign left bare would arrive as a space.
        let path = "/search?" + (parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        let found: RemoteHits = try await reading { try await wire.call(.init("GET", path)) }
        let removed = try await store.holdForDeletion()
        return found.hits.map(\.local).filter { !removed.contains($0.itemID) }
    }

    func questions() async throws -> [AskedQuestion] {
        try await store.questions()
    }

    func ask(_ id: UUID, question: String, itemIDs: [UUID]?, includeKnowledge: Bool) async throws {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.unicodeScalars.count <= 2000 else { throw StoreError.empty }
        let state = try await store.syncMetadata()
        guard state.paired, state.authorization == .allowStorageOnly else { throw InboxActionError.notSyncing }
        guard state.processingConsent != nil else { throw ProcessingConsentError.required }
        var scoped: [UUID]? = nil
        if let itemIDs {
            var targets: [UUID] = []
            for id in itemIDs {
                let target = try await store.syncTarget(id)
                guard let remote = try await store.syncRemoteItem(target) else { throw InboxActionError.unsynced }
                guard !remote.storageOnly else { throw InboxActionError.storedOnly }
                targets.append(target)
            }
            scoped = targets
        }
        var message = LocalMessage(id: id, replyID: id, text: text, at: store.now())
        message.itemIDs = scoped
        message.includeKnowledge = includeKnowledge
        try await store.queueQuestion("ask", message: message, request: nil)
        _ = try? await syncNow()
    }

    func refreshQuestion(_ id: UUID) async throws -> AskedQuestion {
        if try await store.queuedIntents(itemID: id).isEmpty {
            let wire = try await readingWire()
            let value: RemoteQuestion = try await reading {
                try await wire.call(.init("GET", "/questions/" + id.uuidString.lowercased()))
            }
            try await store.saveQuestion(value)
        }
        guard let question = try await store.questions().first(where: { $0.id == id }) else { throw StoreError.stale }
        return question
    }

    func retryQuestion(_ id: UUID) async throws {
        guard try await store.syncMetadata().processingConsent != nil else { throw ProcessingConsentError.required }
        if try await store.retryMessage(replyID: id, itemID: id) {
            _ = try? await syncNow()
            return
        }
        let wire = try await writingWire()
        let value: RemoteQuestion = try await reading {
            try await wire.call(.init("POST", "/questions/" + id.uuidString.lowercased() + "/retry", [:]))
        }
        try await store.saveQuestion(value)
    }

    func deleteQuestion(_ id: UUID) async throws {
        if try await store.withdrawQuestion(id) { return }
        try await store.queueQuestion("unask", message: LocalMessage(id: id, replyID: id, at: store.now()),
                                      request: .init("DELETE", "/questions/" + id.uuidString.lowercased()))
        _ = try? await syncNow()
    }

    // MARK: - Knowledge. Online only: what is written is exactly what was just previewed.

    func knowledgeTargets() async throws -> [KnowledgeTargetInfo] {
        let wire = try await readingWire()
        let capabilities: RemoteCapability = try await reading { try await wire.call(.init("GET", "/capabilities")) }
        return (capabilities.knowledge ?? []).map {
            KnowledgeTargetInfo(target: $0.target, label: $0.label, location: $0.location, writable: $0.writable ?? false,
                                reason: $0.reason)
        }
    }

    func drafts(itemID: UUID?) async throws -> [KnowledgeDraft] {
        var target: UUID? = nil
        if let itemID { target = try await store.syncTarget(itemID) }
        if let wire = try? await readingWire() {
            let path = "/knowledge/drafts" + (target.map { "?item_id=" + $0.uuidString.lowercased() } ?? "")
            if let list: RemoteDrafts = try? await wire.call(.init("GET", path)) {
                for draft in list.drafts { try await store.saveDraft(draft) }
            }
        }
        return try await store.knowledgeDrafts(itemID: target).map(\.local)
    }

    func createDraft(_ id: UUID, itemID: UUID?, messageID: UUID?, questionID: UUID?, paragraphIDs: [String],
                     targets: [String]) async throws -> KnowledgeDraft {
        var source: [String: Any] = ["paragraph_ids": paragraphIDs]
        if let itemID {
            let target = try await store.syncTarget(itemID)
            guard let remote = try await store.syncRemoteItem(target) else { throw InboxActionError.unsynced }
            guard !remote.storageOnly else { throw InboxActionError.storedOnly }
            source["item_id"] = target.uuidString
        }
        source["message_id"] = messageID?.uuidString
        source["question_id"] = questionID?.uuidString
        // The server takes one kind of source; a message or an answer is more specific than its record.
        if messageID != nil || questionID != nil { source["item_id"] = nil }
        return try await draft("POST", "", ["id": id.uuidString, "targets": targets, "source": source])
    }

    func refreshDraft(_ id: UUID) async throws -> KnowledgeDraft {
        let wire = try await readingWire()
        let value: RemoteDraft = try await reading {
            try await wire.call(.init("GET", "/knowledge/drafts/" + id.uuidString.lowercased()))
        }
        try await store.saveDraft(value)
        return value.local
    }

    func updateDraft(_ draft: KnowledgeDraft, title: String, text: String, targets: [String]) async throws -> KnowledgeDraft {
        try await self.draft("PATCH", "/" + draft.id.uuidString.lowercased(),
                             ["base_version": draft.version, "title": title, "text": text, "targets": targets])
    }

    func confirmDraft(_ draft: KnowledgeDraft) async throws -> KnowledgeDraft {
        var hashes: [String: String] = [:]
        for preview in draft.previews where draft.targets.contains(preview.target) { hashes[preview.target] = preview.contentHash }
        return try await self.draft("POST", "/" + draft.id.uuidString.lowercased() + "/confirm",
                                    ["base_version": draft.version, "content_hashes": hashes])
    }

    func cancelDraft(_ id: UUID) async throws -> KnowledgeDraft {
        try await draft("POST", "/" + id.uuidString.lowercased() + "/cancel", [:])
    }

    func retryDraft(_ id: UUID) async throws -> KnowledgeDraft {
        try await draft("POST", "/" + id.uuidString.lowercased() + "/retry", [:])
    }

    func withdrawDraft(_ id: UUID) async throws -> KnowledgeDraft {
        try await draft("POST", "/" + id.uuidString.lowercased() + "/withdraw", [:])
    }

    func lookupKnowledge(_ query: String) async throws -> [KnowledgeHit] {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return [] }
        let wire = try await writingWire()
        var parts = URLComponents()
        parts.queryItems = [.init(name: "q", value: value), .init(name: "limit", value: "5")]
        let path = "/knowledge/lookup?" + (parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        let found: RemoteLookup = try await reading { try await wire.call(.init("GET", path)) }
        return found.results.map { .init(target: $0.target, title: $0.title, path: $0.path, snippet: $0.snippet) }
    }

    private func draft(_ method: String, _ path: String, _ fields: [String: Any]) async throws -> KnowledgeDraft {
        let request = try SyncRequest(method, "/knowledge/drafts" + path, fields)
        let wire = try await writingWire()
        do {
            let value: RemoteDraft = try await reading { try await wire.call(request) }
            try await store.saveDraft(value)
            return value.local
        } catch SyncFailure.http(409, _, _, _) {
            throw InboxActionError.changed
        } catch SyncFailure.http(403, "processing_blocked", _, _) {
            throw InboxActionError.storedOnly
        }
    }

    /// Sending anything of the user's needs sync authorization.
    private func writingWire() async throws -> SyncWire {
        let state = try await store.syncMetadata()
        guard state.paired, state.authorization == .allowStorageOnly else { throw InboxActionError.notSyncing }
        return try await readingWire()
    }
}
