import Foundation
import SQLite3

// Record details, edits, deletion and local search. Every write lands here first and is sent later.

extension SQLiteInboxStore: InboxRecords {
    func detail(_ id: UUID) throws -> RecordDetail? {
        guard let row = try record(syncTarget(id)) else { return nil }
        let remote = try syncRemoteItem(row.id)
        let item = row.item
        var detail = RecordDetail(item: item, title: Self.title(of: item), poster: PosterContent(
            title: Self.title(of: item), text: item.text, capturedAt: item.createdAt))
        detail.synced = remote != nil
        detail.externalCopies = try externalCopies(of: row.id)
        detail.originalText = remote?.rawText
        // Not on the server yet: the queued capture still holds the words as they were taken in.
        if remote == nil {
            detail.originalText = try queuedIntents(itemID: row.id).first { $0.intent == "capture" }?.payload.item.text
        }
        guard let remote else { return detail }
        detail.source = remote.source.flatMap { source in
            source.kind.map {
                RecordSource(kind: $0, url: Self.web(source.url), siteName: source.siteName, author: source.author,
                             publishedAt: source.publishedAt)
            }
        }
        detail.captureNotes = (remote.captureNotes ?? []).map(\.text)
        if let job = remote.processing, let state = job.state, state != "idle" {
            detail.processing = ProcessingProgress(stage: job.stage, state: state, message: job.error.flatMap { $0.message ?? ServiceErrorCode.message(for: $0.code) },
                                                   retryable: job.error?.retryable ?? false)
        }
        // Asked for here and not sent yet.
        let asked = try queuedIntents(itemID: row.id).contains { ["reprocess", "transcribe", "manual"].contains($0.intent) }
        if asked { detail.processing = ProcessingProgress(state: "waiting", message: "等待发送到服务器") }
        detail.extraction = remote.extraction.map {
            ContentExtraction(state: $0.state, coverage: $0.coverage, manual: $0.manual ?? false, message: $0.message,
                              errorCode: $0.errorCode)
        }
        detail.analysis = remote.analysis.map(Self.analysis)
        if let used = remote.analysis?.snapshotId, let current = remote.extraction?.snapshotId {
            detail.analysisStale = used != current
        }
        let reminder = try db.rows("SELECT payload FROM sync_reminders WHERE item_id=?", [.text(row.id.uuidString)]) {
            try SQLite.decode(RemoteReminder.self, $0)
        }.first ?? remote.task?.reminder
        detail.reminderHistory = reminder?.history?.map {
            ReminderChange(action: $0.action, remindAt: $0.remindAt, deviceID: $0.deviceId, at: $0.at)
        }
        detail.otherDeviceRings = try otherDeviceRings(row, reminder)
        detail.snapshot = try cached(RemoteSnapshot.self, "snapshot", parent: row.id)
            .first { $0.id == remote.extraction?.snapshotId }.map(\.local)
        detail.activeSkill = remote.conversation?.activeSkill
        detail.messageCount = remote.conversation?.messageCount ?? 0
        detail.poster.oneLine = detail.analysis.flatMap { $0.oneLine.isEmpty ? nil : $0.oneLine }
        detail.poster.keyPoints = detail.analysis?.keyPoints ?? []
        detail.poster.url = detail.source?.url
        detail.poster.siteName = detail.source?.siteName
        detail.poster.author = detail.source?.author
        return detail
    }

    /// Only what another device reported about the time shown here counts. Silence is not a "no": a device
    /// that has not synced yet may still register.
    private func otherDeviceRings(_ row: StoredItem, _ reminder: RemoteReminder?) throws -> Bool? {
        guard let reminder, ["scheduled", "due"].contains(reminder.status), let shown = row.reminderAt,
              abs(shown.timeIntervalSince(reminder.remindAt)) < 1,
              let here = try syncMetadata().connection?.deviceID else { return nil }
        let others = (reminder.deliveries ?? []).filter { $0.deviceId != here && $0.planVersion == reminder.planVersion }
        if others.contains(where: { ["registered", "delivered"].contains($0.state) }) { return true }
        return others.isEmpty ? nil : false
    }

    func edit(_ item: InboxItem, _ edit: RecordEdit, undoWindow: TimeInterval) throws -> InboxReceipt {
        try undoable(item, window: undoWindow) { row, until in
            var changes = FieldChanges()
            var details = row.remote ?? RemoteDetails()
            var intent = "patch"
            switch edit {
            case let .title(value):
                let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, title.unicodeScalars.count <= 500 else { throw StoreError.empty }
                changes.title = title
                row.title = title
            case let .note(value):
                changes.note = value
                row.shareNote = value.isEmpty ? nil : value
            case let .kind(kind):
                guard kind != row.kind else { return nil }
                changes.type = kind.rawValue
                row.kind = kind
                details.taskStatus = kind == .task ? "open" : nil
                if kind != .task {
                    row.completedAt = nil
                    row.reminderAt = nil
                }
            case let .bookmarked(value):
                changes.bookmarked = value
                details.bookmarked = value
            case let .archived(value):
                changes.archived = value
                details.archived = value
            case let .taskStatus(status):
                guard row.kind == .task, ["open", "paused", "dropped"].contains(status) else { throw StoreError.wrongKind }
                changes.taskStatus = status
                details.taskStatus = status
                row.completedAt = nil
                if status != "open" { row.reminderAt = nil }
                intent = "task"
            }
            row.remote = details
            return try enqueue(row, intent: intent, kind: nil, available: until, changes: changes)
        }
    }

    /// One revision, one queued operation and one undo entry, committed together.
    private func undoable(_ item: InboxItem, window: TimeInterval,
                          _ change: (inout StoredItem, Date) throws -> UUID?) throws -> InboxReceipt {
        let at = now()
        let until = at.addingTimeInterval(window.isFinite ? min(20, max(4, window)) : 4)
        let receipt = try db.transaction {
            try db.exec("DELETE FROM undo WHERE expires<=?", [.number(at.timeIntervalSince1970)])
            guard let before = try record(item.id), before.revision == item.revision else { throw StoreError.stale }
            var row = before
            row.revision += 1
            row.reminderRevision = before.planRevision
            row.notice = nil
            guard let operation = try change(&row, until) else { return InboxReceipt(snapshot: try snapshot(), undoID: nil) }
            if row.reminderAt != before.reminderAt || row.completedAt != before.completedAt {
                row.reminderRevision = row.revision
                row.reminderState = row.reminderAt == nil ? .none : .pending
            }
            try put(row)
            return try receipt(UndoEntry(itemID: row.id, revision: row.revision, before: before, captured: nil,
                                         draftRevision: nil, operationID: operation), until: until)
        }
        if receipt.undoID != nil { committedChange(requestPermission: false) }
        return receipt
    }

    private func receipt(_ entry: UndoEntry, until: Date) throws -> InboxReceipt {
        let token = UUID()
        try db.exec("INSERT INTO undo VALUES(?,?,?)", [.text(token.uuidString), .number(until.timeIntervalSince1970),
                                                     .blob(try JSONEncoder().encode(entry))])
        return InboxReceipt(snapshot: try snapshot(), undoID: token, undoUntil: until)
    }

    func delete(_ item: InboxItem, removeExternalCopies: Bool, undoWindow: TimeInterval) throws -> InboxReceipt {
        let at = now()
        let until = at.addingTimeInterval(undoWindow.isFinite ? min(20, max(4, undoWindow)) : 4)
        let result = try db.transaction {
            try db.exec("DELETE FROM undo WHERE expires<=?", [.number(at.timeIntervalSince1970)])
            guard let before = try record(item.id), before.revision == item.revision else { throw StoreError.stale }
            let operation = try enqueue(before, intent: "delete", kind: nil, available: until,
                                        changes: FieldChanges(removeExternalCopies: removeExternalCopies))
            try db.exec("DELETE FROM items WHERE id=?", [.text(before.id.uuidString)])
            var entry = UndoEntry(itemID: before.id, revision: before.revision, before: before, captured: nil,
                                  draftRevision: nil, operationID: operation)
            entry.deletion = true
            return try receipt(entry, until: until)
        }
        committedChange(requestPermission: false)
        return result
    }

    // MARK: - Deletions waiting to be sent

    /// Once the undo time has passed, a deletion replaces everything else queued for that record. One the
    /// server never heard about needs no request, so its originals go now.
    func purgeDeletions() throws {
        let due = try queuedIntents().filter { $0.intent == "delete" && $0.available <= now() }
        guard !due.isEmpty else { return }
        try db.transaction {
            for deletion in due {
                let others = try queuedIntents(itemID: deletion.itemID).filter { $0.id != deletion.id }
                // A prepared capture may have reached the server, so only an unprepared one is certainly local.
                let localOnly = try syncRemoteItem(deletion.itemID) == nil
                    && others.allSatisfy { $0.request == nil }
                    && others.contains { $0.intent == "capture" }
                for other in others { try db.exec("DELETE FROM outbox WHERE operation_id=?", [.text(other.id.uuidString)]) }
                if localOnly { try forget(deletion.itemID) }
            }
        }
        finishDiscards()
    }

    /// Records whose deletion can still be undone: nothing about them is sent meanwhile.
    func holdForDeletion() throws -> Set<UUID> {
        Set(try queuedIntents().filter { $0.intent == "delete" && $0.available > now() }.map(\.itemID))
    }

    func finishDeletion(_ id: UUID) throws {
        try db.transaction { try forget(id) }
        committedChange(requestPermission: false)
    }

    private func forget(_ id: UUID) throws {
        let value = SQLite.Value.text(id.uuidString)
        for sql in ["DELETE FROM outbox WHERE item_id=?", "DELETE FROM sync_items WHERE id=?",
                    "DELETE FROM sync_reminders WHERE item_id=?", "DELETE FROM cache WHERE parent=?",
                    "DELETE FROM items WHERE id=?"] {
            try db.exec(sql, [value])
        }
        try markGone(id)
        try discardItemMedia(id)
    }

    // MARK: - Records deleted for good

    /// 和删除同一个事务。合并和移进账号不记：那不是删掉。已有记号不覆盖，免得丢掉记下的新编号。
    func markGone(_ id: UUID) throws {
        try db.exec("INSERT OR IGNORE INTO cache VALUES('gone',?,NULL,0,?)", [.text(id.uuidString), .blob(Data("1".utf8))])
    }

    /// 在记号上记下接替它的新记录。
    func markGone(_ id: UUID, movedTo copy: UUID) throws {
        try db.exec("INSERT OR REPLACE INTO cache VALUES('gone',?,NULL,0,?)",
                    [.text(id.uuidString), .blob(Data(copy.uuidString.utf8))])
    }

    /// 删定了、界面可以清掉按编号放着的草稿的记录。还有待办（冲突没选完、删除没被接受）的先不给；
    /// 记录又回来了的记号作废。
    func clearableDeletions() throws -> [DeletedRecord] {
        try db.exec("DELETE FROM cache WHERE kind='gone' AND id IN (SELECT id FROM items)")
        return try db.rows("SELECT id,payload FROM cache WHERE kind='gone' AND id NOT IN (SELECT item_id FROM outbox)") { row in
            UUID(uuidString: String(cString: sqlite3_column_text(row, 0))).map {
                DeletedRecord(id: $0, movedTo: UUID(uuidString: String(cString: sqlite3_column_text(row, 1))))
            }
        }.compactMap { $0 }
    }

    func settleDeletion(_ id: UUID) throws {
        try db.exec("DELETE FROM cache WHERE kind='gone' AND id=?", [.text(id.uuidString)])
    }

    // MARK: - Reading state. Not an edit: no revision change and nothing to undo.

    func setRead(_ id: UUID, _ read: Bool) throws {
        try mark(id) { row, changes in
            guard let current = row.remote?.read, current != read else { return false }
            row.remote?.read = read
            changes.read = read
            return true
        }
    }

    func saveReadPosition(_ id: UUID, paragraph: String) throws {
        try mark(id) { row, changes in
            guard row.remote?.read != nil, !paragraph.isEmpty, paragraph.unicodeScalars.count <= 50 else { return false }
            changes.readParagraph = paragraph
            return true
        }
    }

    private func mark(_ id: UUID, _ change: (inout StoredItem, inout FieldChanges) -> Bool) throws {
        let changed = try db.transaction {
            guard var row = try record(syncTarget(id)) else { return false }
            var changes = FieldChanges()
            guard change(&row, &changes) else { return false }
            try put(row)
            // Unsent marks of the same field are replaced, so scrolling does not pile up requests.
            for queued in try queuedIntents(itemID: row.id)
            where queued.intent == "patch" && queued.request == nil && queued.payload.changes?.names == changes.names {
                try db.exec("DELETE FROM outbox WHERE operation_id=?", [.text(queued.id.uuidString)])
            }
            _ = try enqueue(row, intent: "patch", kind: nil, available: now(), changes: changes)
            return true
        }
        if changed { committedChange(requestPermission: false) }
    }

    // MARK: - Local search

    nonisolated func search(_ query: String) async throws -> [SearchHit] {
        try await searcher.search(query)
    }

    func recentSearches() throws -> [String] {
        try cached([String].self, "recent").first ?? []
    }

    func addRecentSearch(_ query: String) throws {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        let recent = [value] + (try recentSearches()).filter { $0 != value }
        try cache(Array(recent.prefix(10)), "recent", id: "recent")
    }

    func clearRecentSearches() throws {
        try db.exec("DELETE FROM cache WHERE kind='recent'")
    }

    // MARK: - Cached server data

    func cache<T: Encodable>(_ value: T, _ kind: String, id: String, parent: UUID? = nil, sort: Double = 0) throws {
        try db.exec("INSERT OR REPLACE INTO cache VALUES(?,?,?,?,?)", [
            .text(kind), .text(id), parent.map { .text($0.uuidString) } ?? .null, .number(sort),
            .blob(try JSONEncoder().encode(value))
        ])
    }

    func cached<T: Decodable>(_ type: T.Type, _ kind: String, parent: UUID? = nil) throws -> [T] {
        let filter = parent == nil ? "" : " AND parent=?"
        let values: [SQLite.Value] = [.text(kind)] + (parent.map { [.text($0.uuidString)] } ?? [])
        return try db.rows("SELECT payload FROM cache WHERE kind=?" + filter + " ORDER BY sort,id", values) {
            try SQLite.decode(type, $0)
        }
    }

    // MARK: - Projections

    static func title(of item: InboxItem) -> String {
        if let title = item.title, !title.isEmpty { return title }
        let line = item.text.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }
        return String((line.map(String.init) ?? item.attachments.first?.filename ?? "记录").prefix(80))
    }

    /// Only web addresses are ever offered for opening.
    static func web(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        return url
    }

    private static func analysis(_ value: RemoteItem.Analysis) -> RecordAnalysis {
        RecordAnalysis(
            coverage: value.coverage ?? "full", oneLine: value.oneLine ?? "", summary: value.summary ?? "",
            category: value.category, keyPoints: value.keyPoints ?? [],
            assessments: (value.assessments ?? []).map {
                .init(dimension: $0.dimension, label: $0.label, level: $0.level, levelLabel: $0.levelLabel,
                      reason: $0.reason, higherIsBetter: $0.higherIsBetter)
            },
            relations: (value.relations ?? []).map { .init(itemID: $0.itemId, title: $0.title, reason: $0.reason) },
            limitations: value.limitations ?? "", reason: value.reason ?? "",
            repository: value.repository.map {
                .init(purpose: $0.purpose, conditions: $0.conditions, limitations: $0.limitations)
            })
    }
}
