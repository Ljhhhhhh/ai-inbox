import Foundation
import SQLite3

// One conversation per record: what the server said, plus what is still waiting to be sent from here.

/// A message or a skill start that the server has not confirmed yet.
struct LocalMessage: Codable {
    let id: UUID
    let replyID: UUID
    var text: String = ""
    var skillID: String? = nil
    var attachments: [InboxAttachment] = []
    var at: Date
    var itemIDs: [UUID]? = nil          // a question limited to these records
    var includeKnowledge: Bool? = nil
}

extension SQLiteInboxStore {
    static let messageIntents: Set<String> = ["message", "skill", "ask"]  // refused ones wait for the user

    func chatMediaOwner(_ id: UUID) -> String { "chat:" + id.uuidString }
    func chatDraftOwner(_ id: UUID) -> String { "chatdraft:" + id.uuidString }

    // MARK: - 写到一半的话
    // 草稿在 `cache` 里按记录编号放着（kind='chatdraft'），附件归 `chatdraft:<记录编号>`。

    func chatDraft(_ itemID: UUID) throws -> TalkDraft {
        try storedChatDraft(syncTarget(itemID)) ?? TalkDraft()
    }

    @discardableResult
    func editChatDraft(_ itemID: UUID, _ change: TalkDraft.Change) throws -> TalkDraft {
        try db.transaction {
            let target = try syncTarget(itemID)
            var draft = try storedChatDraft(target) ?? TalkDraft()
            let old = draft.attachments
            draft.apply(change)
            // 记录已经删掉时不再落新内容，免得留下没人认领的草稿。
            if !draft.text.isEmpty || !draft.attachments.isEmpty, try record(target) == nil { throw StoreError.stale }
            let owner = chatDraftOwner(target)
            try moveMedia(draft.attachments.filter { !old.contains($0) }, to: owner, from: [])
            for gone in old where !draft.attachments.contains(gone) {
                try db.exec("UPDATE media_assets SET owner=NULL WHERE id=? AND owner=?",
                            [.text(gone.id.uuidString), .text(owner)])
                mediaFiles.touch(gone.id, at: now())
            }
            try putChatDraft(draft, target)
            return draft
        }
    }

    func storedChatDraft(_ target: UUID) throws -> TalkDraft? {
        try db.rows("SELECT payload FROM cache WHERE kind='chatdraft' AND id=?", [.text(target.uuidString)]) {
            try SQLite.decode(TalkDraft.self, $0)
        }.first
    }

    func deleteChatDraft(_ target: UUID) throws {
        try db.exec("DELETE FROM cache WHERE kind='chatdraft' AND id=?", [.text(target.uuidString)])
    }

    private func putChatDraft(_ draft: TalkDraft, _ target: UUID) throws {
        if draft.text.isEmpty && draft.attachments.isEmpty { try deleteChatDraft(target) }
        else { try cache(draft, "chatdraft", id: target.uuidString, parent: target) }
    }

    /// 记录换成了服务器的编号。原件的归属由 `reassignMedia` 一起改。调用方持有事务。
    func moveChatDraft(from source: UUID, to target: UUID) throws {
        guard let moving = try storedChatDraft(source) else { return }
        var kept = try storedChatDraft(target)
        kept?.prepend(moving.text, moving.attachments)
        try putChatDraft(kept ?? moving, target)
        try deleteChatDraft(source)
    }

    /// 记录不是用户在这里删掉的：草稿原件只在本机，留给找回。调用方持有事务。
    func retainChatDraftMedia(_ itemID: UUID) throws {
        try db.exec("UPDATE media_assets SET owner='retained' WHERE owner=?", [.text(chatDraftOwner(itemID))])
    }

    func saveMessages(_ values: [RemoteMessage]) throws {
        for value in values {
            try cache(value, "message", id: value.id.uuidString, parent: value.itemId, sort: Double(value.seq))
        }
    }

    func remoteMessages(of item: UUID) throws -> [RemoteMessage] {
        try cached(RemoteMessage.self, "message", parent: item)
    }

    /// Everything said about a record, in order.
    func messages(of item: UUID) throws -> [RecordMessage] {
        var result = try remoteMessages(of: item).map(\.local)
        for intent in try queuedIntents(itemID: item) {
            if let outgoing = intent.payload.message, Self.messageIntents.contains(intent.intent) {
                let failed = intent.issue?.message
                let status = failed == nil ? "waiting" : "failed"
                if intent.intent == "message", !result.contains(where: { $0.id == outgoing.id }) {
                    result.append(RecordMessage(id: outgoing.id, fromUser: true, skillID: outgoing.skillID, text: outgoing.text,
                                                status: status, errorMessage: failed, attachments: outgoing.attachments,
                                                createdAt: outgoing.at))
                }
                if !result.contains(where: { $0.id == outgoing.replyID }) {
                    result.append(RecordMessage(id: outgoing.replyID, fromUser: false, skillID: outgoing.skillID,
                                                status: status, errorMessage: failed, replyTo: outgoing.id,
                                                createdAt: outgoing.at))
                }
            } else if intent.intent == "cancel" || intent.intent == "retry", let path = intent.request?.path {
                for index in result.indices where path.contains(result[index].id.uuidString.lowercased()) {
                    result[index].status = intent.intent == "cancel" ? "stopping" : "waiting"
                    result[index].errorMessage = nil
                }
            }
        }
        return result
    }

    /// Saves what the user said together with its originals before anything is sent.
    func queueMessage(_ intent: String, itemID: UUID, message: LocalMessage) throws {
        try db.transaction {
            guard let row = try record(itemID) else { throw StoreError.stale }
            // 发的就是草稿：清草稿和排进待发在同一个事务里，任何时刻被杀都只在一处。
            if try storedChatDraft(itemID)?.id == message.id { try deleteChatDraft(itemID) }
            if try queuedIntents(itemID: itemID).contains(where: { $0.payload.message?.id == message.id }) { return }
            if try remoteMessages(of: itemID).contains(where: { $0.id == message.id }) { return }
            guard try !messages(of: itemID).contains(where: { !$0.fromUser && $0.isPending }) else {
                throw InboxActionError.replying
            }
            try moveMedia(message.attachments, to: chatMediaOwner(itemID), from: ["draft", chatDraftOwner(itemID)])
            var payload = PendingIntent(item: row, explicitKind: nil, timeZone: TimeZone.current.identifier)
            payload.message = message
            try db.exec("INSERT INTO outbox(operation_id,item_id,intent,payload,available_at) VALUES(?,?,?,?,?)", [
                .text(UUID().uuidString), .text(itemID.uuidString), .text(intent),
                .blob(try JSONEncoder().encode(payload)), .number(now().timeIntervalSince1970)
            ])
        }
    }

    /// Removes a message that was never sent. False when it may already be on its way.
    /// 用户的话和原件在同一个事务里回到草稿；固定回话和叫起聊法不算原话。
    func withdrawMessage(replyID: UUID, itemID: UUID) throws -> Bool {
        try db.transaction {
            // 记录已经在别处删掉：没发的话由冲突页决定去留，这里动它会连那个选择一起删掉。
            guard try record(itemID) != nil else { throw StoreError.stale }
            guard let intent = try queuedIntents(itemID: itemID).first(where: { $0.payload.message?.replyID == replyID }),
                  intent.request == nil || intent.issue?.message != nil else { return false }
            let words = intent.payload.message?.text ?? "", files = intent.payload.message?.attachments ?? []
            let restores = intent.intent == "message" && words != TalkDraft.pass && words != TalkDraft.rephrase
            for attachment in files {
                try db.exec("UPDATE media_assets SET owner=? WHERE id=?", [
                    restores ? .text(chatDraftOwner(itemID)) : .null, .text(attachment.id.uuidString)
                ])
            }
            if restores, !words.isEmpty || !files.isEmpty {
                var draft = try storedChatDraft(itemID) ?? TalkDraft()
                draft.prepend(words, files)
                try putChatDraft(draft, itemID)
            }
            try db.exec("DELETE FROM outbox WHERE operation_id=?", [.text(intent.id.uuidString)])
            return true
        }
    }

    /// Sends a refused message again, rebuilt under what is agreed now.
    func retryMessage(replyID: UUID, itemID: UUID) throws -> Bool {
        guard let intent = try queuedIntents(itemID: itemID).first(where: {
            $0.payload.message?.replyID == replyID && $0.issue?.message != nil
        }) else { return false }
        try db.exec("UPDATE outbox SET issue=NULL,request=NULL WHERE operation_id=?", [.text(intent.id.uuidString)])
        return true
    }

    /// The record whose conversation lists this attachment.
    func conversationAwaiting(_ attachment: InboxAttachment) throws -> UUID? {
        try cached(RemoteMessage.self, "message").first { message in
            (message.attachments ?? []).contains { $0.listed == attachment }
        }?.itemId
    }
}
