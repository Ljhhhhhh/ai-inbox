import CryptoKit
import Foundation
import SQLite3

/// 待传摘要，以及默认空间内容移进账号空间用到的读写。移动按条进行：目标提交成功才删来源，
/// 同一条移两遍只留一份。
struct MovingRecord {
    struct Intent {
        let operation: String
        let intent: String
        let payload: Data
        let available: Double
    }

    let id: UUID
    let created: Double
    let payload: Data
    let intents: [Intent]
    let media: [MovingMedia]
    let chatDraft: Data?
    let imported: Bool
}

struct MovingMedia {
    let id: UUID
    let payload: Data
    let owner: String?
}

extension SQLiteInboxStore {
    // MARK: - 待传

    func pendingUploads() throws -> PendingUploads {
        let intents = try queuedIntents()
        var result = PendingUploads(records: Set(intents.map(\.itemID)).count)
        result.attachments = intents.reduce(0) { count, one in
            count + (one.intent == "capture" ? one.payload.item.attachments?.count ?? 0 : one.payload.message?.attachments.count ?? 0)
        }
        result.recordings = try recordingFolders().count + recoverableMediaRecords().count
        // 对话里没发出去的话也算；记录已经删掉的打不开，不算。
        let talking = try !db.rows("SELECT 1 FROM cache WHERE kind='chatdraft' AND id IN (SELECT id FROM items) LIMIT 1",
                                   [], { _ in true }).isEmpty
        result.hasDraft = try draft().value != InboxDraft() || talking
        return result
    }

    /// 查待传和关库之间不留空隙：查过之后进不来新内容。有待传且不强制时什么都不关。
    func closeIfUploaded(evenIfPending: Bool, pageDraft: Bool) async throws -> PendingUploads {
        var pending = try pendingUploads()
        pending.hasDraft = pending.hasDraft || pageDraft
        if pending.isEmpty || evenIfPending { await close() }
        return pending
    }

    private func recordingFolders() throws -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: mediaFiles.recordings, includingPropertiesForKeys: nil)) ?? [])
            .filter { UUID(uuidString: $0.lastPathComponent) != nil }
    }

    // MARK: - 来源

    func movableContent() throws -> LocalContent {
        LocalContent(records: try movableItems().count,
                     recordings: try recordingFolders().count + recoverableMediaRecords().count,
                     hasDraft: try draft().value != InboxDraft())
    }

    func movableItems() throws -> [UUID] {
        try db.rows("SELECT id FROM items ORDER BY created,id") {
            UUID(uuidString: String(cString: sqlite3_column_text($0, 0)))
        }.compactMap { $0 }
    }

    private func blob(_ row: OpaquePointer, _ column: Int32) throws -> Data {
        guard let pointer = sqlite3_column_blob(row, column) else { throw StoreError.damaged }
        return Data(bytes: pointer, count: Int(sqlite3_column_bytes(row, column)))
    }

    private func media(where clause: String, _ values: [SQLite.Value]) throws -> [MovingMedia] {
        try db.rows("SELECT id,payload,owner FROM media_assets WHERE discarding=0 AND " + clause + " ORDER BY rowid", values) { row in
            guard let id = UUID(uuidString: String(cString: sqlite3_column_text(row, 0))) else { throw StoreError.damaged }
            return MovingMedia(id: id, payload: try blob(row, 1), owner: sqlite3_column_text(row, 2).map { String(cString: $0) })
        }
    }

    func movingRecord(_ id: UUID) throws -> MovingRecord? {
        let key = SQLite.Value.text(id.uuidString)
        guard let (created, payload) = try db.rows("SELECT created,payload FROM items WHERE id=?", [key], {
            (sqlite3_column_double($0, 0), try blob($0, 1))
        }).first else { return nil }
        let intents = try db.rows(
            "SELECT operation_id,intent,payload,available_at FROM outbox WHERE item_id=? ORDER BY sequence", [key]) { row in
            MovingRecord.Intent(operation: String(cString: sqlite3_column_text(row, 0)),
                                intent: String(cString: sqlite3_column_text(row, 1)),
                                payload: try blob(row, 2), available: sqlite3_column_double(row, 3))
        }
        return MovingRecord(id: id, created: created, payload: payload, intents: intents,
                            media: try media(where: "owner IN (?,?,?)", [
                                .text(itemMediaOwner(id)), .text(chatMediaOwner(id)), .text(chatDraftOwner(id))
                            ]),
                            chatDraft: try db.rows("SELECT payload FROM cache WHERE kind='chatdraft' AND id=?", [key]) {
                                try blob($0, 0)
                            }.first,
                            imported: try hasImported(id))
    }

    /// 没有归属的原件：没收进记录的导入和录音。
    func looseMedia() throws -> [MovingMedia] {
        _ = try recoverableMediaRecords()  // 先把落了盘、还没记行的原件记上
        return try media(where: "(owner IS NULL OR owner=?)", [.text("retained")])
    }

    func draftMedia() throws -> [MovingMedia] { try media(where: "owner=?", [.text("draft")]) }

    /// `capture_ids` 和 `imports` 留着：同一份分享不会又进默认空间。
    func forgetMoved(_ id: UUID?, media: [MovingMedia]) throws {
        try db.transaction {
            if let id {
                try db.exec("DELETE FROM items WHERE id=?", [.text(id.uuidString)])
                try db.exec("DELETE FROM outbox WHERE item_id=?", [.text(id.uuidString)])
                try deleteChatDraft(id)
            }
            for one in media { try db.exec("DELETE FROM media_assets WHERE id=?", [.text(one.id.uuidString)]) }
        }
        for one in media { try? mediaFiles.remove(one.id) }
    }

    func clearMovedDraft(_ media: [MovingMedia]) throws {
        // 写成空草稿而不是删行：版本号一直往上走，之后内容相同的草稿也不会被当成移过的那份。
        try writeDraft(InboxDraft())
        try forgetMoved(nil, media: media)
    }

    // MARK: - 目标

    // 复制原件和记行在目标库的同一次调用里做完，中间插不进别的扫描。进程死在两步之间时，重启后的
    // 扫描会先把原件记成无主行，所以写入时要补上归属；账号里已经有归属的行不动。
    private func take(_ media: MovingMedia, from source: MediaFiles) throws {
        try mediaFiles.adopt(media.id, from: source)
        try db.exec("""
            INSERT INTO media_assets(id,payload,owner) VALUES(?,?,?)
            ON CONFLICT(id) DO UPDATE SET payload=excluded.payload,owner=excluded.owner WHERE media_assets.owner IS NULL
            """, [.text(media.id.uuidString), .blob(media.payload), media.owner.map { .text($0) } ?? .null])
    }

    /// 移过的东西在 `capture_ids` 里有记号：账号里删掉或另行处理过的，重做时不会写回来。
    private func moved(_ key: String) throws -> Bool {
        try !db.rows("SELECT 1 FROM capture_ids WHERE id=?", [.text(key)], { _ in true }).isEmpty
    }

    private func markMoved(_ key: String) throws {
        try db.exec("INSERT OR IGNORE INTO capture_ids VALUES(?)", [.text(key)])
    }

    func adoptMoved(_ record: MovingRecord, from source: MediaFiles) throws {
        let key = SQLite.Value.text(record.id.uuidString)
        // 移过一次就不再复制原件，也不再写：用户在账号里删掉的记录和原件都不会复活。
        guard try db.rows("SELECT 1 FROM capture_ids WHERE id=? UNION SELECT 1 FROM items WHERE id=?", [key, key],
                          { _ in true }).isEmpty else { return }
        for one in record.media { try finishDiscard(one.id) }
        try db.transaction {
            for one in record.media { try take(one, from: source) }
            #if ACCEPTANCE && os(iOS)
            crashPoint("move.copied")
            #endif
            try db.exec("INSERT INTO items(id,created,payload) VALUES(?,?,?)", [key, .number(record.created), .blob(record.payload)])
            for one in record.intents {
                try db.exec("INSERT OR IGNORE INTO outbox(operation_id,item_id,intent,payload,available_at) VALUES(?,?,?,?,?)", [
                    .text(one.operation), key, .text(one.intent), .blob(one.payload), .number(one.available)
                ])
            }
            if let draft = record.chatDraft {
                try db.exec("INSERT OR REPLACE INTO cache VALUES('chatdraft',?,?,0,?)", [key, key, .blob(draft)])
            }
            try markMoved(record.id.uuidString)
            if record.imported { try db.exec("INSERT OR IGNORE INTO imports VALUES(?)", [key]) }
        }
    }

    func adoptLoose(_ media: MovingMedia, from source: MediaFiles) throws {
        let mark = "moved:" + media.id.uuidString
        guard try !moved(mark) else { return }
        try finishDiscard(media.id)
        try db.transaction {
            try take(media, from: source)
            #if ACCEPTANCE && os(iOS)
            crashPoint("move.loose-copied")
            #endif
            try markMoved(mark)
        }
    }

    /// false：这里已经有另一份草稿，没有覆盖，也没有复制原件。
    /// `revision` 是来源草稿的版本号，和内容一起认出「这一份已经移过」。
    func adoptDraft(_ value: InboxDraft, revision: Int, media: [MovingMedia], from source: MediaFiles) throws -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let digest = SHA256.hash(data: try encoder.encode(value)).map { String(format: "%02x", $0) }.joined()
        let mark = "moved:draft:\(revision):\(digest)"
        // 移过了：账号里可能已经提交、改掉或清空，不写第二遍。
        guard try !moved(mark) else { return true }
        let current = try draft().value
        guard current == InboxDraft() || current == value else { return false }
        for one in media { try finishDiscard(one.id) }
        try db.transaction {
            for one in media { try take(one, from: source) }
            #if ACCEPTANCE && os(iOS)
            crashPoint("move.draft-copied")
            #endif
            if current != value { try writeDraft(value) }
            try markMoved(mark)
        }
        return true
    }

    func finishMove() { committedChange(requestPermission: true) }
}

extension MediaFiles {
    /// 把另一个空间里的原件复制过来。已经在且完好就不动。
    func adopt(_ id: UUID, from other: MediaFiles) throws {
        if let existing = try? read(id), (try? validate(existing.attachment)) != nil { return }
        let value = try other.read(id)
        let source = try other.checkFile(value.attachment)
        _ = try stage(source, id: id, kind: value.attachment.kind, filename: value.attachment.filename,
                      mimeType: value.attachment.mimeType, origin: value.origin, reflection: value.reflection,
                      expected: value.attachment)
    }

    /// 没封存的录音目录整个挪过来。
    func adoptRecordings(from other: MediaFiles) throws -> Int {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: other.recordings, includingPropertiesForKeys: nil)) ?? []
        var moved = 0
        for folder in folders where UUID(uuidString: folder.lastPathComponent) != nil {
            try createDirectory(recordings)
            let destination = recordings.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: folder) }
            else { try fm.moveItem(at: folder, to: destination) }
            moved += 1
        }
        return moved
    }
}
