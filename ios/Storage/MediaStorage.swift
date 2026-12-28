import CryptoKit
import Foundation
import SQLite3

// The database owns which draft or item refers to a staged original. Files without an owner are recoverable.
// "retained" originals were never uploaded and lost their record to another device's change. They are
// listed for recovery and only the user removes them.
struct MediaRecord {
    let value: CaptureRecovery
    let owner: String?
    let discarding: Bool
}

extension SQLiteInboxStore {
    static let maximumAttachments = 20
    static let abandonedImportAge: TimeInterval = 7 * 24 * 3600

    func itemMediaOwner(_ id: UUID) -> String { "item:" + id.uuidString }

    func mediaRecord(_ id: UUID) throws -> MediaRecord? {
        try db.rows("SELECT payload,owner,discarding FROM media_assets WHERE id=?", [.text(id.uuidString)]) {
            MediaRecord(value: try SQLite.decode(CaptureRecovery.self, $0),
                        owner: sqlite3_column_text($0, 1).map { String(cString: $0) },
                        discarding: sqlite3_column_int($0, 2) != 0)
        }.first
    }

    /// Returns the canonical record. A repeated identity never replaces different content.
    func registerMedia(_ value: CaptureRecovery) throws -> CaptureRecovery {
        try db.transaction {
            if let old = try mediaRecord(value.id) {
                let a = old.value.attachment, b = value.attachment
                guard !old.discarding, a.sha256 == b.sha256, a.byteCount == b.byteCount, a.kind == b.kind else {
                    throw CaptureMediaError.changed
                }
                mediaFiles.touch(value.id, at: now())
                return old.value
            }
            _ = try mediaFiles.checkFile(value.attachment)
            try insertMedia(value)
            return value
        }
    }

    private func insertMedia(_ value: CaptureRecovery) throws {
        try db.exec("INSERT INTO media_assets(id,payload) VALUES(?,?)",
                    [.text(value.id.uuidString), .blob(try JSONEncoder().encode(value))])
        mediaFiles.touch(value.id, at: now())
    }

    private func mediaIDs(where clause: String, _ values: [SQLite.Value] = []) throws -> [UUID] {
        try db.rows("SELECT id FROM media_assets WHERE " + clause + " ORDER BY rowid", values) {
            UUID(uuidString: String(cString: sqlite3_column_text($0, 0)))
        }.compactMap { $0 }
    }

    func setMediaReflection(_ id: UUID, _ choice: CaptureReflection) throws -> InboxAttachment? {
        guard let old = try mediaRecord(id), !old.discarding else { return nil }
        let value = CaptureRecovery(attachment: old.value.attachment, origin: old.value.origin, reflection: choice)
        try db.exec("UPDATE media_assets SET payload=? WHERE id=?",
                    [.blob(try JSONEncoder().encode(value)), .text(id.uuidString)])
        return value.attachment
    }

    func replaceDraftMedia(_ attachments: [InboxAttachment]) throws {
        for id in Set(try mediaIDs(where: "owner='draft'")).subtracting(attachments.map(\.id)) { mediaFiles.touch(id, at: now()) }
        try db.exec("UPDATE media_assets SET owner=NULL WHERE owner='draft'")
        try moveMedia(attachments, to: "draft", from: [])
    }

    // Callers hold the surrounding transaction.
    func moveMedia(_ attachments: [InboxAttachment], to owner: String, from allowed: Set<String>) throws {
        guard attachments.count <= Self.maximumAttachments else { throw CaptureMediaError.tooMany }
        guard Set(attachments.map(\.id)).count == attachments.count else { throw CaptureMediaError.changed }
        for attachment in attachments {
            guard let record = try mediaRecord(attachment.id), !record.discarding else { throw CaptureMediaError.missing }
            guard record.value.attachment == attachment else { throw CaptureMediaError.changed }
            guard record.owner == nil || record.owner == "retained" || record.owner == owner
                    || allowed.contains(record.owner!) else {
                throw CaptureMediaError.inUse
            }
            if owner != "draft" { _ = try mediaFiles.checkFile(attachment) }
            try db.exec("UPDATE media_assets SET owner=? WHERE id=?", [.text(owner), .text(attachment.id.uuidString)])
        }
    }

    /// Marking precedes deleting, so an interrupted discard finishes on the next pass.
    func discardMedia(_ id: UUID) throws {
        try db.transaction {
            if let record = try mediaRecord(id), let owner = record.owner, owner != "retained" { throw CaptureMediaError.inUse }
            try db.exec("UPDATE media_assets SET discarding=1 WHERE id=?", [.text(id.uuidString)])
        }
        try mediaFiles.remove(id)
        try db.exec("DELETE FROM media_assets WHERE id=? AND discarding=1", [.text(id.uuidString)])
    }

    func finishDiscard(_ id: UUID) throws {
        if try mediaRecord(id)?.discarding == true { try discardMedia(id) }
    }

    func finishDiscards() {
        for id in (try? mediaIDs(where: "discarding=1")) ?? [] { try? discardMedia(id) }
    }

    func recoverableMediaRecords(importing: Set<UUID> = []) throws -> [CaptureRecovery] {
        finishDiscards()
        // A process can end after the original is renamed into place and before its row is written.
        for id in try mediaFiles.availableIDs() where try mediaRecord(id) == nil {
            if let value = try? mediaFiles.read(id) { _ = try? registerMedia(value) }
        }
        let cutoff = now().addingTimeInterval(-Self.abandonedImportAge)
        mediaFiles.removeStaleDownloads(before: cutoff)
        for id in try mediaIDs(where: "owner IS NULL AND discarding=0") where !importing.contains(id) {
            if try mediaRecord(id)?.value.origin == .importFile, let at = mediaFiles.touchedAt(id), at < cutoff {
                try? discardMedia(id)
            }
        }
        return try db.rows("""
            SELECT payload,owner FROM media_assets WHERE (owner IS NULL OR owner='retained') AND discarding=0 ORDER BY rowid
            """) {
            var value = try SQLite.decode(CaptureRecovery.self, $0)
            value.needsAttention = value.origin != .importFile || sqlite3_column_type($0, 1) != SQLITE_NULL
            return value
        }
    }

    // MARK: - Ownership changes made by synchronization. Callers hold the transaction.

    func ownedAttachments(_ itemID: UUID, preferring existing: [InboxAttachment]?) throws -> [InboxAttachment]? {
        let owned = try mediaIDs(where: "owner=? AND discarding=0", [.text(itemMediaOwner(itemID))])
        let ordered = (existing ?? []).map(\.id).filter(owned.contains)
        let all = ordered + owned.filter { !ordered.contains($0) }
        let values = try all.compactMap { try mediaRecord($0)?.value.attachment }
        return values.isEmpty ? nil : values
    }

    func reassignMedia(from source: UUID, to target: UUID) throws {
        try db.exec("UPDATE media_assets SET owner=? WHERE owner=?",
                    [.text(itemMediaOwner(target)), .text(itemMediaOwner(source))])
        try db.exec("UPDATE media_assets SET owner=? WHERE owner=?",
                    [.text(chatMediaOwner(target)), .text(chatMediaOwner(source))])
        try db.exec("UPDATE media_assets SET owner=? WHERE owner=?",
                    [.text(chatDraftOwner(target)), .text(chatDraftOwner(source))])
    }

    /// Confirmed uploads follow the deletion. Files are removed after the transaction commits.
    func discardItemMedia(_ itemID: UUID) throws {
        try db.exec("UPDATE media_assets SET owner=NULL,discarding=1 WHERE owner IN (?,?,?,?)",
                    [.text(itemMediaOwner(itemID)), .text(chatMediaOwner(itemID)), .text(chatDraftOwner(itemID)),
                     .text(keptCopyOwner(itemID))])
    }

    // MARK: - 别处删掉、等用户选

    // 等着决定期间原件还挂在原记录名下：回收、清理和「未收进」都不碰有归属的原件。

    /// 选保留时给新记录备的副本，新记录建成前挂在这里。
    func keptCopyOwner(_ itemID: UUID) -> String { "kept:" + itemID.uuidString }

    /// 已经发出去的对话附件带不进新记录，随删除清掉；还没发出去的等用户选。
    func discardSentChatMedia(_ itemID: UUID, keeping unsent: [InboxAttachment]) throws {
        let keep = Set(unsent.map(\.id))
        for id in try mediaIDs(where: "owner=?", [.text(chatMediaOwner(itemID))]) where !keep.contains(id) {
            try db.exec("UPDATE media_assets SET owner=NULL,discarding=1 WHERE id=?", [.text(id.uuidString)])
        }
    }

    /// `attachments` 里本机还记着原件、归属在 `owners` 里的那些，按传入顺序。
    func heldMedia(_ attachments: [InboxAttachment], owners: Set<String>) throws -> [InboxAttachment] {
        try attachments.filter { one in
            guard let record = try mediaRecord(one.id), !record.discarding else { return false }
            return record.owner.map(owners.contains) == true
        }
    }

    /// 新记录要用新的附件编号（服务器还记着删掉的那份）。编号由这次选择和原件算出，重试落在同一份上。
    static func keptCopy(of original: InboxAttachment, for choice: UUID) -> InboxAttachment {
        var bytes = Array(SHA256.hash(data: Data((choice.uuidString + original.id.uuidString).utf8)).prefix(16))
        bytes[6] = bytes[6] & 0x0f | 0x40
        bytes[8] = bytes[8] & 0x3f | 0x80
        return InboxAttachment(id: bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) },
                               kind: original.kind, filename: original.filename, mimeType: original.mimeType,
                               byteCount: original.byteCount, sha256: original.sha256,
                               durationMilliseconds: original.durationMilliseconds)
    }

    /// 先记行、后复制文件：复制到一半被杀或空间不足，副本也有归属，重试接着做，选删除时一起清掉。
    func stageKeptCopy(of original: InboxAttachment, as copy: InboxAttachment, owner: String) throws {
        guard let old = try mediaRecord(original.id)?.value else { throw CaptureMediaError.missing }
        try db.transaction {
            if try mediaRecord(copy.id) == nil {
                try insertMedia(CaptureRecovery(attachment: copy, origin: old.origin, reflection: old.reflection))
                try db.exec("UPDATE media_assets SET owner=? WHERE id=?", [.text(owner), .text(copy.id.uuidString)])
            }
        }
        _ = try mediaFiles.stage(mediaFiles.checkFile(original), id: copy.id, kind: copy.kind, filename: copy.filename,
                                 mimeType: copy.mimeType, duration: copy.durationMilliseconds, origin: old.origin,
                                 reflection: old.reflection, expected: copy)
    }

    /// The record listing this attachment as not downloaded yet.
    func recordAwaiting(_ attachment: InboxAttachment) throws -> UUID? {
        try records().first { row in
            row.remote?.notDownloaded.contains(attachment.id) == true && row.attachments?.contains(attachment) == true
        }?.id
    }

    /// Takes ownership of a verified download, unless the record lost the attachment meanwhile.
    func adoptDownload(_ value: CaptureRecovery, for itemID: UUID) throws {
        try db.transaction {
            guard var row = try record(syncTarget(itemID)) else { throw CaptureMediaError.missing }
            let own = row.attachments?.contains(where: { $0.id == value.id }) == true
            guard try own || conversationAwaiting(value.attachment) == row.id else { throw CaptureMediaError.missing }
            if try mediaRecord(value.id) == nil { try insertMedia(value) }
            try db.exec("UPDATE media_assets SET owner=?,discarding=0 WHERE id=?",
                        [.text(own ? itemMediaOwner(row.id) : chatMediaOwner(row.id)), .text(value.id.uuidString)])
            row.remote?.notDownloaded.removeAll { $0 == value.id }
            try put(row)
        }
    }

    func localMediaFile(_ attachment: InboxAttachment) throws -> URL {
        guard let record = try mediaRecord(attachment.id), !record.discarding else { throw CaptureMediaError.missing }
        guard record.value.attachment == attachment else { throw CaptureMediaError.changed }
        return try mediaFiles.checkFile(attachment)
    }

    /// Only the capture whose receipt is still open can change. Its upload and undo restart together.
    func setReflection(on itemID: UUID, to choice: CaptureReflection) throws -> InboxSnapshot {
        try db.transaction {
            let at = now()
            let receipts = try db.rows("SELECT id,payload FROM undo WHERE expires>?", [.number(at.timeIntervalSince1970)]) {
                (String(cString: sqlite3_column_text($0, 0)), try SQLite.decode(UndoEntry.self, $0, 1))
            }
            guard let receipt = receipts.first(where: { $0.1.itemID == itemID && $0.1.captured != nil }),
                  var intent = try db.rows("SELECT payload FROM outbox WHERE operation_id=? AND request IS NULL",
                                           [.text(receipt.1.operationID.uuidString)],
                                           { try SQLite.decode(PendingIntent.self, $0) }).first,
                  var row = try record(itemID), row.revision == receipt.1.revision else {
                throw CaptureMediaError.expiredChoice
            }
            var entry = receipt.1
            row.reflection = choice
            intent.item.reflection = choice
            entry.captured?.reflection = choice
            try put(row)
            let until = at.addingTimeInterval(entry.window ?? 4).timeIntervalSince1970
            try db.exec("UPDATE outbox SET payload=?,available_at=? WHERE operation_id=?", [
                .blob(try JSONEncoder().encode(intent)), .number(until), .text(entry.operationID.uuidString)
            ])
            try db.exec("UPDATE undo SET expires=?,payload=? WHERE id=?",
                        [.number(until), .blob(try JSONEncoder().encode(entry)), .text(receipt.0)])
            return try snapshot()
        }
    }
}
