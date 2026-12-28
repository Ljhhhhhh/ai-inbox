import Foundation
import SQLite3

struct StoredItem: Codable {
    let id: UUID
    let createdAt: Date
    var kind: InboxKind
    var text: String
    var completedAt: Date?
    var reminderAt: Date?
    var reminderState: LocalReminderState
    var revision: Int
    var reminderRevision: Int? = nil
    var remoteReminderPlan: Int? = nil
    var attachments: [InboxAttachment]? = nil
    var reflection: CaptureReflection? = nil
    var shareNote: String? = nil
    /// The processing scope in force when this record was captured; nil means store only.
    var consent: String? = nil
    var remote: RemoteDetails? = nil
    var notice: String? = nil  // why a queued choice was not carried out
    var title: String? = nil   // a title edit the server has not confirmed yet
    var capturedTitle: String? = nil  // came with the capture; used while the server has none

    var planRevision: Int { reminderRevision ?? revision }

    var item: InboxItem {
        InboxItem(id: id, createdAt: createdAt, kind: kind, text: text, completedAt: completedAt,
                  reminderAt: reminderAt, reminderState: reminderState, revision: revision,
                  attachments: attachments ?? [], reflection: reflection, shareNote: shareNote,
                  processing: remote?.processing, activity: remote?.activity, transcript: remote?.transcript,
                  notDownloaded: Set(remote?.notDownloaded ?? []), title: title ?? remote?.title.flatMap { $0.isEmpty ? nil : $0 } ?? capturedTitle, taskStatus: remote?.taskStatus,
                  deadlineNote: remote?.deadlineNote, reminderSuggestion: reminderAt == nil ? remote?.suggestion : nil,
                  proposals: remote?.proposals ?? [], supplements: remote?.supplements ?? [],
                  actionQueued: remote?.queued ?? false, actionNotice: notice,
                  bookmarked: remote?.bookmarked ?? false, archived: remote?.archived ?? false, read: remote?.read,
                  unread: remote?.read == false && remote?.analysed == true && remote?.archived != true && kind == .article)
    }
}

struct UndoEntry: Codable {
    let itemID: UUID
    let revision: Int
    let before: StoredItem?
    var captured: InboxDraft?
    let draftRevision: Int?
    let operationID: UUID
    var window: TimeInterval? = nil
    var deletion: Bool? = nil
}

/// The fields one queued edit changes. Absent means untouched.
struct FieldChanges: Codable, Equatable {
    var title: String? = nil
    var note: String? = nil
    var type: String? = nil
    var bookmarked: Bool? = nil
    var archived: Bool? = nil
    var read: Bool? = nil
    var readParagraph: String? = nil
    var taskStatus: String? = nil
    var removeExternalCopies: Bool? = nil
    var content: String? = nil   // the original text the user supplied

    /// Words the user wrote. They are kept as a conflict rather than dropped.
    var hasText: Bool { title != nil || note != nil }

    var names: Set<String> {
        let present: [(String, Bool)] = [("title", title != nil), ("note", note != nil), ("type", type != nil),
                                         ("bookmarked", bookmarked != nil), ("archived", archived != nil),
                                         ("read", read != nil), ("read_paragraph_id", readParagraph != nil),
                                         ("status", taskStatus != nil)]
        return Set(present.filter(\.1).map(\.0))
    }
}

struct PendingIntent: Codable {
    var item: StoredItem
    let explicitKind: InboxKind?
    let timeZone: String
    var changes: FieldChanges? = nil
    var message: LocalMessage? = nil
}

actor SQLiteInboxStore: InboxStore {
    let db: SQLite
    nonisolated let mediaFiles: MediaFiles
    nonisolated let searcher: SearchReader
    private let handoff: ShareHandoff?
    let reminders: any ReminderCenter
    let now: @Sendable () -> Date
    let notificationPrefix: String
    nonisolated let space: AccountSpaceID
    let capacity: Int
    var generation = 0
    private var decoded: [String: (bytes: Data, row: StoredItem)] = [:]
    var mayRequestPermission = false
    var reconciliation: Task<Void, Error>?
    let reminderRetryDelays: [TimeInterval]
    var reminderRetries: [String: ReminderRetry] = [:]  // by notification identifier, which names one plan

    init(file: URL, reminders: any ReminderCenter, notificationPrefix: String, space: AccountSpaceID = .standard,
         capacity: Int = 64, handoff: ShareHandoff? = nil, reminderRetryDelays: [TimeInterval] = [0.5, 2, 8, 30],
         now: @escaping @Sendable () -> Date = { Date() }) throws {
        self.reminders = reminders
        self.notificationPrefix = notificationPrefix
        self.space = space
        self.capacity = capacity
        self.handoff = handoff
        self.reminderRetryDelays = reminderRetryDelays
        self.now = now
        mediaFiles = MediaFiles(root: file.deletingLastPathComponent().appendingPathComponent("CaptureMedia-v1", isDirectory: true))
        db = try SQLite(file: file)
        searcher = SearchReader(file: file)
        // 清理失败（比如空间满了）不能挡住打开：过期的撤销本来就不认。下次收下时还会清。
        try? db.exec("DELETE FROM undo WHERE expires <= ?", [.number(now().timeIntervalSince1970)])
    }

    /// 换空间时调用。之后这一份实例上的读写都失败，晚到的响应写不进任何地方。
    func close() async {
        reconciliation?.cancel()
        reminderRetries.values.forEach { $0.task?.cancel() }
        reminderRetries = [:]
        db.close()
        await searcher.close()
    }

    func captureSyncCopy(_ value: InboxDraft, consent: String?) throws -> UUID {
        let id = UUID()
        _ = try capture(id: id, draft: value, at: now(), available: now(), consent: consent)
        return id
    }

    func load() throws -> InboxSnapshot {
        // An invalid envelope must not hide existing records. The app also retries import
        // on activation and surfaces any remaining handoff failure separately.
        if let handoff { try? importCommitted(from: handoff) }
        try? purgeDeletions()
        return try snapshot()
    }

    func snapshot() throws -> InboxSnapshot {
        let items = try withActivity(records())
        return try InboxSnapshot(items: items.filter { !$0.archived }, draft: draft().value,
                                 archived: items.filter(\.archived))
    }

    /// 记录本身之外的两种状态：录音还没传上去，对话里的回复还没写完。
    private func withActivity(_ rows: [StoredItem]) throws -> [InboxItem] {
        let replies = try db.rows("""
            SELECT parent, json_extract(CAST(payload AS TEXT), '$.skillId') FROM cache
            WHERE kind='message' AND json_extract(CAST(payload AS TEXT), '$.role')='assistant'
            AND json_extract(CAST(payload AS TEXT), '$.status') IN ('queued','running')
            """) { statement in
                (sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? "",
                 sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? "")
            }
        let thinking = Dictionary(replies.map { ($0.0, $0.1) }, uniquingKeysWith: { first, _ in first })
        let uploading = Set(try queuedIntents().filter { $0.intent == "capture" && $0.issue == nil }.map(\.payload.item.id))
        return rows.map { row in
            var item = row.item
            if item.activity?.running != true, let skill = thinking[row.id.uuidString] {
                item.activity = InboxActivity(text: skill == "think" ? "正在思考" : "正在回复")
            } else if row.remote == nil, row.consent != nil, uploading.contains(row.id),
                      row.attachments?.contains(where: { $0.kind == .audio }) == true {
                item.activity = InboxActivity(text: "等待上传后处理", running: false)
            }
            return item
        }
    }

    func saveDraft(_ value: InboxDraft) throws {
        try db.transaction {
            if try draft().value != value {
                try replaceDraftMedia(value.attachments)
                try writeDraft(value)
            }
        }
    }

    func draft() throws -> (value: InboxDraft, revision: Int) {
        try db.rows("SELECT payload,revision FROM draft WHERE slot=1") {
            (try SQLite.decode(InboxDraft.self, $0), Int(sqlite3_column_int64($0, 1)))
        }.first ?? (InboxDraft(), 0)
    }

    func writeDraft(_ value: InboxDraft) throws {
        try db.exec("""
            INSERT INTO draft VALUES(1,1,?)
            ON CONFLICT(slot) DO UPDATE SET payload=excluded.payload,revision=draft.revision+1
            """, [.blob(try JSONEncoder().encode(value))])
    }

    /// Every write returns a snapshot, so a record is decoded again only when its stored bytes differ.
    func records() throws -> [StoredItem] {
        var kept = [String: (bytes: Data, row: StoredItem)](minimumCapacity: decoded.count)
        let rows = try db.rows("SELECT id,payload FROM items ORDER BY created DESC,id") { statement -> StoredItem in
            let id = String(cString: sqlite3_column_text(statement, 0))
            guard let bytes = sqlite3_column_blob(statement, 1) else { throw StoreError.damaged }
            let count = Int(sqlite3_column_bytes(statement, 1))
            if let known = decoded[id], known.bytes.count == count,
               known.bytes.withUnsafeBytes({ memcmp($0.baseAddress, bytes, count) == 0 }) {
                kept[id] = known
                return known.row
            }
            let row = try SQLite.decode(StoredItem.self, statement, 1)
            kept[id] = (Data(bytes: bytes, count: count), row)
            return row
        }
        decoded = kept
        return rows
    }

    func record(_ id: UUID) throws -> StoredItem? {
        try db.rows("SELECT payload FROM items WHERE id=?", [.text(id.uuidString)]) { try SQLite.decode(StoredItem.self, $0) }.first
    }

    func put(_ row: StoredItem) throws {
        try db.exec("""
            INSERT INTO items(id,created,payload) VALUES(?,?,?)
            ON CONFLICT(id) DO UPDATE SET payload=excluded.payload
            """, [.text(row.id.uuidString), .number(row.createdAt.timeIntervalSince1970), .blob(try JSONEncoder().encode(row))])
    }

    private func requireText(_ text: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StoreError.empty }
    }

    private func checkTime(_ date: Date?) throws {
        if let date, date <= now() { throw StoreError.pastTime }
    }

    func enqueue(_ item: StoredItem, intent: String, kind: InboxKind?, available: Date,
                 changes: FieldChanges? = nil) throws -> UUID {
        let id = UUID()
        let payload = PendingIntent(item: item, explicitKind: kind, timeZone: TimeZone.current.identifier, changes: changes)
        try db.exec("INSERT INTO outbox(operation_id,item_id,intent,payload,available_at,base_item) VALUES(?,?,?,?,?,?)", [
            .text(id.uuidString), .text(item.id.uuidString), .text(intent),
            .blob(try JSONEncoder().encode(payload)), .number(available.timeIntervalSince1970),
            try syncRemoteItem(item.id).map { .blob(try JSONEncoder().encode($0)) } ?? .null
        ])
        return id
    }

    private static func clipped(_ title: String?) -> String? {
        let value = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // The server counts characters the way Unicode scalars are counted.
        return value.isEmpty ? nil : String(String.UnicodeScalarView(value.unicodeScalars.prefix(500)))
    }

    private func capture(id: UUID, draft value: InboxDraft, at date: Date, available: Date, consent: String?,
                         usesAppDraft: Bool = true) throws -> (StoredItem, UUID)? {
        if try !db.rows("SELECT 1 FROM capture_ids WHERE id=?", [.text(id.uuidString)], { _ in true }).isEmpty { return nil }
        if value.attachments.isEmpty { try requireText(value.text) }
        try checkTime(value.reminderAt)
        let kind = CaptureKind.resolve(value)
        if value.reminderAt != nil && kind != .task { throw StoreError.wrongKind }
        let row = StoredItem(id: id, createdAt: date, kind: kind, text: value.text, reminderAt: value.reminderAt,
                             reminderState: value.reminderAt == nil ? .none : .pending, revision: 1,
                             attachments: value.attachments, reflection: value.reflection, shareNote: value.shareNote,
                             consent: consent, capturedTitle: Self.clipped(value.title))
        try moveMedia(value.attachments, to: itemMediaOwner(id), from: usesAppDraft ? ["draft"] : [])
        try db.exec("INSERT INTO capture_ids VALUES(?)", [.text(id.uuidString)])
        try put(row)
        return (row, try enqueue(row, intent: "capture", kind: value.selectedKind, available: available))
    }

    func apply(_ change: InboxChange) throws -> InboxReceipt {
        try apply(change, undoWindow: 4)
    }

    func apply(_ change: InboxChange, undoWindow: TimeInterval) throws -> InboxReceipt {
        let at = now()
        let until = at.addingTimeInterval(undoWindow.isFinite ? min(20, max(4, undoWindow)) : 4)
        var requestsPermission = false
        let receipt = try db.transaction {
            try db.exec("DELETE FROM undo WHERE expires<=?", [.number(at.timeIntervalSince1970)])
            let entry: UndoEntry
            switch change {
            case let .capture(id, value):
                guard let (row, op) = try capture(id: id, draft: value, at: at, available: until,
                                                  consent: try syncMetadata().processingConsent) else {
                    return InboxReceipt(snapshot: try snapshot(), undoID: nil)
                }
                let current = try draft()
                var revision: Int?
                if current.value == value || current.value == InboxDraft() {
                    try replaceDraftMedia([])
                    try writeDraft(InboxDraft())
                    revision = current.revision + 1
                }
                if revision == nil, !Set(current.value.attachments.map(\.id)).isDisjoint(with: value.attachments.map(\.id)) {
                    throw StoreError.stale
                }
                entry = UndoEntry(itemID: id, revision: row.revision, before: nil, captured: value,
                                  draftRevision: revision, operationID: op, window: until.timeIntervalSince(at))
                requestsPermission = row.reminderAt != nil
            case let .edit(item, _), let .complete(item), let .reschedule(item, _):
                guard let before = try record(item.id), before.revision == item.revision else { throw StoreError.stale }
                var row = before
                let intent: String
                switch change {
                case let .edit(_, text):
                    try requireText(text)
                    row.text = text
                    intent = "edit"
                case .complete:
                    guard row.kind == .task, row.completedAt == nil else { throw StoreError.wrongKind }
                    row.completedAt = at
                    row.reminderAt = nil
                    row.reminderRevision = row.revision + 1
                    intent = "complete"
                case let .reschedule(_, date):
                    guard row.kind == .task, row.completedAt == nil else { throw StoreError.wrongKind }
                    try checkTime(date)
                    row.reminderAt = date
                    if date != before.reminderAt { row.reminderRevision = row.revision + 1 }
                    requestsPermission = date != nil
                    intent = "reschedule"
                default: throw StoreError.damaged
                }
                if row.reminderRevision == nil { row.reminderRevision = before.planRevision }
                row.revision += 1
                if row.reminderAt != before.reminderAt { row.reminderState = row.reminderAt == nil ? .none : .pending }
                try put(row)
                let op = try enqueue(row, intent: intent, kind: nil, available: until)
                entry = UndoEntry(itemID: row.id, revision: row.revision, before: before,
                                  captured: nil, draftRevision: nil, operationID: op)
            }
            let token = UUID()
            try db.exec("INSERT INTO undo VALUES(?,?,?)", [.text(token.uuidString), .number(until.timeIntervalSince1970),
                                                         .blob(try JSONEncoder().encode(entry))])
            return InboxReceipt(snapshot: try snapshot(), undoID: token, undoUntil: until)
        }
        if receipt.undoID != nil { committedChange(requestPermission: requestsPermission) }
        return receipt
    }

    func undo(_ id: UUID) throws -> InboxSnapshot {
        let result = try db.transaction {
            guard let entry = try db.rows("SELECT payload FROM undo WHERE id=? AND expires>?",
                                          [.text(id.uuidString), .number(now().timeIntervalSince1970)],
                                          { try SQLite.decode(UndoEntry.self, $0) }).first else { throw StoreError.expired }
            guard try !db.rows("SELECT 1 FROM outbox WHERE operation_id=? AND request IS NULL",
                               [.text(entry.operationID.uuidString)], { _ in true }).isEmpty else { throw StoreError.stale }
            if entry.deletion == true, var before = entry.before {
                guard try record(entry.itemID) == nil else { throw StoreError.stale }
                before.revision = entry.revision + 1
                before.reminderRevision = before.revision
                before.reminderState = before.reminderAt == nil ? .none : .pending
                try put(before)
                try db.exec("DELETE FROM outbox WHERE operation_id=?", [.text(entry.operationID.uuidString)])
                try db.exec("DELETE FROM undo WHERE id=?", [.text(id.uuidString)])
                return try snapshot()
            }
            guard let current = try record(entry.itemID), current.revision == entry.revision else { throw StoreError.stale }
            if var before = entry.before {
                before.revision = current.revision + 1
                if before.reminderAt == current.reminderAt && before.completedAt == current.completedAt {
                    before.reminderRevision = current.planRevision
                    before.reminderState = current.reminderState
                } else {
                    before.reminderRevision = before.revision
                    before.reminderState = before.reminderAt == nil ? .none : .pending
                }
                try put(before)
            } else if let captured = entry.captured {
                try restoreDraft(captured, of: entry)
                try db.exec("DELETE FROM items WHERE id=?", [.text(entry.itemID.uuidString)])
                try retainChatDraftMedia(entry.itemID)
                try deleteChatDraft(entry.itemID)
            }
            try db.exec("DELETE FROM outbox WHERE operation_id=?", [.text(entry.operationID.uuidString)])
            try db.exec("DELETE FROM undo WHERE id=?", [.text(id.uuidString)])
            return try snapshot()
        }
        committedChange(requestPermission: false)
        return result
    }

    private func restoreDraft(_ captured: InboxDraft, of entry: UndoEntry) throws {
        let current = try draft()
        let owner: Set<String> = [itemMediaOwner(entry.itemID)]
        if let expected = entry.draftRevision, current.revision == expected {
            try moveMedia(captured.attachments, to: "draft", from: owner)
            try writeDraft(captured)
            return
        }
        // A voice or attachment-only capture can rejoin a newer draft without overwriting anything.
        guard !captured.attachments.isEmpty, captured.text.isEmpty, captured.reminderAt == nil,
              captured.shareNote == nil, captured.title == nil else { throw StoreError.stale }
        var merged = current.value
        merged.attachments += captured.attachments
        merged.reflection = captured.reflection ?? merged.reflection
        guard merged.attachments.count <= Self.maximumAttachments else { throw CaptureMediaError.tooMany }
        try moveMedia(captured.attachments, to: "draft", from: owner)
        try writeDraft(merged)
    }

    // The import receipt, item and operation commit together. Ack is a separate filesystem operation.
    func accept(_ envelope: ShareEnvelope, library: String) throws {
        guard envelope.version == 1, envelope.library == library else { throw StoreError.differentLibrary }
        try acceptShare(id: envelope.id, draft: InboxDraft(text: envelope.text), capturedAt: envelope.capturedAt)
    }

    func hasImported(_ id: UUID) throws -> Bool {
        try !db.rows("SELECT 1 FROM imports WHERE id=?", [.text(id.uuidString)], { _ in true }).isEmpty
    }

    func acceptShare(id: UUID, draft: InboxDraft, capturedAt: Date) throws {
        try db.transaction {
            if try hasImported(id) { return }
            guard try capture(id: id, draft: draft, at: capturedAt, available: now(),
                              consent: try syncMetadata().processingConsent, usesAppDraft: false) != nil else { throw StoreError.stale }
            try db.exec("INSERT INTO imports VALUES(?)", [.text(id.uuidString)])
        }
        if draft.reminderAt != nil { committedChange(requestPermission: true) }
    }

    func importCommitted(from handoff: ShareHandoff) throws {
        var hadFailure = false
        for url in try handoff.entries() {
            do {
                try accept(handoff.read(url), library: handoff.library)
                try FileManager.default.removeItem(at: url)
            } catch { hadFailure = true }
        }
        if hadFailure { throw HandoffError.incomplete }
    }

    func committedChange(requestPermission: Bool) {
        generation += 1
        finishDiscards()
        mayRequestPermission = mayRequestPermission || requestPermission
        // Local success never waits for a system permission sheet.
        Task {
            do { _ = try await reconcileReminders() } catch { logReminderFailure("reconcile", error) }
        }
    }

    func updateReminderStates(_ states: [UUID: LocalReminderState]) throws {
        try db.transaction {
            for (id, state) in states {
                if var row = try record(id), row.reminderState != state {
                    row.reminderState = state
                    try put(row)
                }
            }
        }
    }
}
