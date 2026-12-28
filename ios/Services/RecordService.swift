import Foundation

// Server actions on one record and its conversation.

extension InboxSyncService {
    func refresh(_ itemID: UUID) async throws {
        let target = try await store.syncTarget(itemID)
        guard try await store.syncRemoteItem(target) != nil else { return }  // not sent yet: nothing to fetch
        let wire = try await readingWire()
        let path = "/items/" + target.uuidString.lowercased()
        let item: RemoteItem = try await reading { try await wire.call(.init("GET", path)) }
        try await store.adoptRemote(item)
        if let snapshot = item.extraction?.snapshotId {
            do {
                let value: RemoteSnapshot = try await reading {
                    try await wire.call(.init("GET", path + "/snapshot?snapshot_id=" + snapshot.uuidString.lowercased()))
                }
                try await store.cache(value, "snapshot", id: value.id.uuidString, parent: target)
            } catch SyncFailure.http(404, _, _, _) {}
        }
        if (item.conversation?.messageCount ?? 0) > 0 { try await fetchMessages(target, wire) }
    }

    func reprocess(_ itemID: UUID, stage: String) async throws {
        let (target, scope) = try await processable(itemID)
        guard try await store.syncRemoteItem(target) != nil else { throw InboxActionError.unsynced }
        var request = try SyncRequest("POST", "/items/" + target.uuidString.lowercased() + "/reprocess", ["stage": stage])
        request.agreed = scope
        try await choose(stage == "transcribe" ? "transcribe" : "reprocess", on: target, request)
    }

    func cancelProcessing(_ itemID: UUID) async throws {
        let target = try await store.syncTarget(itemID)
        try await choose("halt", on: target, .init("POST", "/items/" + target.uuidString.lowercased() + "/processing/cancel", [:]))
    }

    func supplementContent(_ itemID: UUID, title: String?, text: String, partial: Bool) async throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StoreError.empty }
        let (target, scope) = try await processable(itemID)
        guard try await store.syncRemoteItem(target) != nil else { throw InboxActionError.unsynced }
        var fields: [String: Any] = ["text": text, "coverage": partial ? "partial" : "full"]
        fields["title"] = title.flatMap { $0.isEmpty ? nil : $0 }
        var request = try SyncRequest("PUT", "/items/" + target.uuidString.lowercased() + "/manual-content", fields)
        request.agreed = scope
        try await store.queueContent(itemID: target, text: text, request: request)
        _ = try? await syncNow()
    }

    // MARK: - Conversation

    func messages(_ itemID: UUID) async throws -> [RecordMessage] {
        try await store.messages(of: store.syncTarget(itemID))
    }

    func skills() async throws -> [RecordSkill] {
        if let wire = try? await readingWire(), let list: RemoteSkills = try? await wire.call(.init("GET", "/skills")) {
            try await store.cache(list.skills, "skills", id: "skills")
        }
        return try await store.cached([RemoteSkill].self, "skills").first?.map(\.local) ?? []
    }

    func send(_ message: OutgoingMessage) async throws {
        guard !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !message.attachments.isEmpty else {
            throw StoreError.empty
        }
        let (target, _) = try await processable(message.itemID)
        try await store.queueMessage("message", itemID: target, message: LocalMessage(
            id: message.id, replyID: message.replyID, text: message.text, skillID: message.skillID,
            attachments: message.attachments, at: store.now()))
        _ = try? await syncNow()
    }

    func startSkill(_ skillID: String, itemID: UUID) async throws {
        let (target, _) = try await processable(itemID)
        try await store.queueMessage("skill", itemID: target, message: LocalMessage(
            id: UUID(), replyID: UUID(), skillID: skillID, at: store.now()))
        _ = try? await syncNow()
    }

    func endSkill(itemID: UUID) async throws {
        let target = try await store.syncTarget(itemID)
        try await choose("endskill", on: target, .init("DELETE", "/items/" + target.uuidString.lowercased() + "/skill"))
    }

    func stop(replyID: UUID, itemID: UUID) async throws {
        let target = try await store.syncTarget(itemID)
        if try await store.withdrawMessage(replyID: replyID, itemID: target) { return }
        try await choose("cancel", on: target, .init("POST", "/messages/" + replyID.uuidString.lowercased() + "/cancel", [:]))
    }

    func retry(replyID: UUID, itemID: UUID) async throws {
        let (target, _) = try await processable(itemID)
        if try await store.retryMessage(replyID: replyID, itemID: target) {
            _ = try? await syncNow()
            return
        }
        try await choose("retry", on: target, .init("POST", "/messages/" + replyID.uuidString.lowercased() + "/retry", [:]))
    }

    /// A model reads the record from here on, so it needs consent and a record that is not stored only.
    private func processable(_ itemID: UUID) async throws -> (UUID, String) {
        let state = try await store.syncMetadata()
        guard state.paired, state.authorization == .allowStorageOnly else { throw InboxActionError.notSyncing }
        guard let scope = state.processingConsent else { throw ProcessingConsentError.required }
        let target = try await store.syncTarget(itemID)
        if let remote = try await store.syncRemoteItem(target) {
            guard !remote.storageOnly else { throw InboxActionError.storedOnly }
        } else {
            guard let row = try await store.record(target) else { throw StoreError.stale }
            guard row.consent != nil else { throw InboxActionError.storedOnly }
        }
        return (target, scope)
    }

    func fetchMessages(_ item: UUID, _ wire: SyncWire) async throws {
        let list: RemoteMessages = try await reading {
            try await wire.call(.init("GET", "/items/" + item.uuidString.lowercased() + "/messages?after_seq=0&limit=500"))
        }
        try await store.saveMessages(list.messages)
    }

    /// Reading sends nothing of the user's, so it only needs a pairing they have not declined.
    func readingWire() async throws -> SyncWire {
        let state = try await store.syncMetadata()
        guard state.paired, state.authorization != .declined, let connection = state.connection else {
            throw InboxActionError.notSyncing
        }
        return try await connectedWire(connection)
    }

    func reading<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        do { return try await work() } catch SyncFailure.http(401, let code, _, _) {
            try await requirePairing()
            throw SyncFailure.http(401, code, nil, [])
        }
    }
}
