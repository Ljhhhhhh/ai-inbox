import Foundation
import SQLite3

struct SyncMetadata: Codable {
    var deviceID = UUID()
    var connection: SyncConnection?
    var paired = false
    var authorization: SyncAuthorization = .awaitingDecision
    var cursor = ""
    var scan = 0
    var rebuilding = false
    var lastSyncedAt: Date?
    var permission: String?
    var consent: String? = nil          // processing scope the user agreed to
    var consentChanged: Bool? = nil     // the server's processing changed since then

    var processingConsent: String? { authorization == .allowStorageOnly ? consent : nil }

    mutating func withdrawProcessing() {
        consent = nil
        consentChanged = nil
    }
}

struct QueuedIntent {
    let id: UUID
    let itemID: UUID
    let intent: String
    let payload: PendingIntent
    let available: Date
    let request: SyncRequest?
    let issue: SyncIssue?
    let base: RemoteItem?
}

struct SyncIssue: Codable {
    var message: String? = nil
    var remoteID: UUID? = nil
    var conflictID: UUID? = nil
    var deleted = false
    var localText: String? = nil
    var code: String? = nil      // a service limit the user may retry by hand
    var local: StoredItem? = nil // the row as it stood when another device's deletion removed it
    var typed: String? = nil     // words typed in its conversation and never sent, removed with it
    var typedFiles: [InboxAttachment]? = nil // files added to that unsent message
    var isConflict: Bool { remoteID != nil }
}

/// 别处删掉、等用户选的时候，手里还有哪些原件。
struct DeletedFiles {
    var record: [InboxAttachment]   // 记录的附件，原件在本机
    var missing: [InboxAttachment]  // 记录的附件，这台手机上没有原件，带不过去
    var message: [InboxAttachment]  // 排着没发出去的消息带的
    var typed: [InboxAttachment]    // 打了一半的那条带的
}

extension SQLiteInboxStore {
    func syncMetadata() throws -> SyncMetadata {
        if let saved = try db.rows("SELECT payload FROM sync_state", [], { try SQLite.decode(SyncMetadata.self, $0) }).first {
            return saved
        }
        let state = SyncMetadata()
        try saveSyncMetadata(state)
        return state
    }

    func saveSyncMetadata(_ metadata: SyncMetadata) throws {
        try db.exec("INSERT OR REPLACE INTO sync_state VALUES (1,?)", [.blob(try JSONEncoder().encode(metadata))])
    }

    func updateSyncMetadata(_ update: @Sendable (inout SyncMetadata) -> Void) throws {
        var state = try syncMetadata()
        update(&state)
        try saveSyncMetadata(state)
    }

    func queuedIntents(itemID: UUID? = nil) throws -> [QueuedIntent] {
        let filter = itemID == nil ? "" : " WHERE item_id=?"
        let values: [SQLite.Value] = itemID.map { [.text($0.uuidString)] } ?? []
        return try db.rows("SELECT operation_id,item_id,intent,payload,available_at,request,issue,base_item FROM outbox" +
                           filter + " ORDER BY sequence", values) { row in
            guard let id = UUID(uuidString: String(cString: sqlite3_column_text(row, 0))),
                  let itemID = UUID(uuidString: String(cString: sqlite3_column_text(row, 1))) else { throw StoreError.damaged }
            return QueuedIntent(
                id: id, itemID: itemID, intent: String(cString: sqlite3_column_text(row, 2)),
                payload: try SQLite.decode(PendingIntent.self, row, 3), available: Date(timeIntervalSince1970: sqlite3_column_double(row, 4)),
                request: try optionalDecode(SyncRequest.self, row, 5), issue: try optionalDecode(SyncIssue.self, row, 6),
                base: try optionalDecode(RemoteItem.self, row, 7)
            )
        }
    }

    private func optionalDecode<T: Decodable>(_ type: T.Type, _ row: OpaquePointer, _ index: Int32) throws -> T? {
        sqlite3_column_type(row, index) == SQLITE_NULL ? nil : try SQLite.decode(type, row, index)
    }

    func syncRemoteItem(_ id: UUID) throws -> RemoteItem? {
        try db.rows("SELECT payload FROM sync_items WHERE id=?", [.text(id.uuidString)]) { try SQLite.decode(RemoteItem.self, $0) }.first
    }

    func syncTarget(_ id: UUID) throws -> UUID {
        var current = id
        var visited = Set<UUID>()
        while visited.insert(current).inserted {
            let next = try db.rows("SELECT target FROM sync_redirects WHERE id=?", [.text(current.uuidString)]) {
                UUID(uuidString: String(cString: sqlite3_column_text($0, 0)))
            }.first ?? nil
            guard let next else { return current }
            current = next
        }
        throw StoreError.damaged
    }

    func prepareSyncRequest(_ intent: QueuedIntent, request: SyncRequest) throws -> SyncRequest {
        // Preserve the exact HTTP body, path and operation key before sending.
        if let existing = try db.rows("SELECT request FROM outbox WHERE operation_id=?", [.text(intent.id.uuidString)], {
            try optionalDecode(SyncRequest.self, $0, 0)
        }).first ?? nil { return existing }
        try db.exec("UPDATE outbox SET request=? WHERE operation_id=?", [
            .blob(try JSONEncoder().encode(request)), .text(intent.id.uuidString)
        ])
        return request
    }

    private func saveRemote(_ item: RemoteItem, scan: Int) throws {
        try db.exec("INSERT OR REPLACE INTO sync_items VALUES(?,?,?)", [
            .text(item.id.uuidString), .blob(try JSONEncoder().encode(item)), .number(Double(scan))
        ])
    }

    private func redirect(_ source: UUID, to target: UUID) throws {
        guard source != target else { return }
        try db.exec("INSERT OR REPLACE INTO sync_redirects VALUES(?,?)", [.text(source.uuidString), .text(target.uuidString)])
        try reassignMedia(from: source, to: target)
        try moveChatDraft(from: source, to: target)
        // Deleting the new record must not delete the older one the server merged it into.
        try db.exec("DELETE FROM outbox WHERE item_id=? AND intent='delete'", [.text(source.uuidString)])
        if var row = try record(target) {
            row.attachments = try ownedAttachments(target, preferring: row.attachments)
            try put(row)
        }
        try db.exec("DELETE FROM items WHERE id=?", [.text(source.uuidString)])
        try db.exec("UPDATE outbox SET item_id=? WHERE item_id=? AND request IS NULL", [.text(target.uuidString), .text(source.uuidString)])
    }

    func acknowledge(_ intent: QueuedIntent, item: RemoteItem? = nil, reminder: RemoteReminder? = nil,
                     mergedFrom: UUID? = nil, next: SyncRequest? = nil) throws {
        let target = try item?.id ?? reminder?.itemId ?? syncTarget(intent.itemID)
        try db.transaction {
            if let mergedFrom {
                try redirect(mergedFrom, to: target)
                try db.exec("UPDATE outbox SET item_id=? WHERE operation_id=?", [.text(target.uuidString), .text(intent.id.uuidString)])
            }
            let state = try syncMetadata()
            if let item { try saveRemote(item, scan: state.scan) }
            if let reminder { try saveRemoteReminder(reminder, scan: state.scan) }
            if let next {
                try db.exec("UPDATE outbox SET request=? WHERE operation_id=?", [
                    .blob(try JSONEncoder().encode(next)), .text(intent.id.uuidString)
                ])
            } else {
                try db.exec("DELETE FROM outbox WHERE operation_id=?", [.text(intent.id.uuidString)])
                if let remote = try syncRemoteItem(target) {
                    // Advance a dependent operation only after its preceding local write succeeds.
                    let dependents = try queuedIntents(itemID: target).filter { $0.request == nil }
                    for pending in dependents {
                        let sameField = intent.intent == pending.intent && (intent.intent != "patch" ||
                            !(intent.payload.changes?.names ?? []).isDisjoint(with: pending.payload.changes?.names ?? []))
                        if intent.intent == "capture" || sameField {
                            try db.exec("UPDATE outbox SET base_item=? WHERE operation_id=?", [
                                .blob(try JSONEncoder().encode(remote)), .text(pending.id.uuidString)
                            ])
                        }
                    }
                }
            }
            try projectRemote(target)
        }
        committedChange(requestPermission: false)
    }

    private func saveRemoteReminder(_ reminder: RemoteReminder, scan: Int) throws {
        try db.exec("INSERT OR REPLACE INTO sync_reminders VALUES(?,?,?)", [
            .text(reminder.id.uuidString), .text(reminder.itemId.uuidString), .blob(try JSONEncoder().encode(reminder))
        ])
        if var item = try syncRemoteItem(reminder.itemId), item.task != nil {
            item.task?.reminder = reminder
            try saveRemote(item, scan: scan)
        }
    }

    func startSyncRebuild() throws {
        try db.transaction {
            var state = try syncMetadata()
            state.scan += 1
            state.cursor = ""
            state.rebuilding = true
            try db.exec("DELETE FROM sync_reminders")
            try db.exec("DELETE FROM cache WHERE kind IN ('message','question','draft')")  // the new cursor sends them again
            try saveSyncMetadata(state)
        }
    }

    func applySyncPage(_ page: RemotePage) throws {
        try db.transaction {
            var state = try syncMetadata()
            var touched = Set<UUID>()
            for change in page.changes {
                switch (change.entityType, change.op) {
                case ("item", "upsert"):
                    guard var item = change.item, item.id == change.entityId else { throw SyncFailure.invalidResponse }
                    if item.task?.reminder == nil, item.task?.status == "open" {
                        let reminder = try db.rows("SELECT payload FROM sync_reminders WHERE item_id=?", [.text(item.id.uuidString)]) {
                            try SQLite.decode(RemoteReminder.self, $0)
                        }.first
                        item.task?.reminder = reminder
                    }
                    try saveRemote(item, scan: state.scan)
                    if let reminder = item.task?.reminder { try saveRemoteReminder(reminder, scan: state.scan) }
                    touched.insert(item.id)
                case ("item", "delete"):
                    let id = change.entityId
                    if let target = change.mergedInto {
                        try redirect(id, to: target)
                        touched.insert(target)
                    } else {
                        try markRemoteDeletion(id)
                    }
                case ("reminder", "upsert"):
                    guard let reminder = change.reminder, reminder.id == change.entityId else { throw SyncFailure.invalidResponse }
                    try saveRemoteReminder(reminder, scan: state.scan)
                    touched.insert(reminder.itemId)
                case ("message", "upsert"):
                    if let message = change.message { try saveMessages([message]) }
                case ("question", "upsert"):
                    if let question = change.question { try saveQuestion(question) }
                case ("knowledge_draft", "upsert"):
                    if let draft = change.draft { try saveDraft(draft) }
                case ("message", "delete"), ("question", "delete"), ("knowledge_draft", "delete"):
                    let kind = change.entityType == "knowledge_draft" ? "draft" : change.entityType
                    try db.exec("DELETE FROM cache WHERE kind=? AND id=?", [.text(kind), .text(change.entityId.uuidString)])
                case ("reminder", "delete"):
                    let id = change.entityId
                    let owner = try db.rows("SELECT payload FROM sync_reminders WHERE id=?", [.text(id.uuidString)]) {
                        try SQLite.decode(RemoteReminder.self, $0).itemId
                    }.first
                    try db.exec("DELETE FROM sync_reminders WHERE id=?", [.text(id.uuidString)])
                    if let owner, var item = try syncRemoteItem(owner), item.task?.reminder?.id == id {
                        item.task?.reminder = nil
                        try saveRemote(item, scan: state.scan)
                        touched.insert(owner)
                    }
                default: break
                }
            }
            if state.rebuilding && !page.hasMore {
                let missing = try db.rows("SELECT payload FROM sync_items WHERE seen<>?", [.number(Double(state.scan))]) {
                    try SQLite.decode(RemoteItem.self, $0).id
                }
                for id in missing { try markRemoteDeletion(id) }
                state.rebuilding = false
            }
            for id in touched { try projectRemote(id) }
            state.cursor = page.nextCursor
            try saveSyncMetadata(state)
        }
        committedChange(requestPermission: false)
    }

    private func markRemoteDeletion(_ id: UUID) throws {
        let value = SQLite.Value.text(id.uuidString)
        // 删掉前本机看到的样子。没传的修改都叠在这一行上，包括下面要丢掉的那些待办。
        let local = try record(id)
        let draft = try storedChatDraft(id)
        try db.exec("DELETE FROM cache WHERE parent=?", [value])
        try db.exec("DELETE FROM sync_items WHERE id=?", [value])
        try db.exec("DELETE FROM sync_reminders WHERE item_id=?", [value])
        // Choices about a record that no longer exists have nothing left to apply to, and a record the user
        // deleted here too leaves nothing to decide.
        let deletedHere = try queuedIntents(itemID: id).contains { $0.intent == "delete" }
        for intent in try queuedIntents(itemID: id) where deletedHere || Self.isDisposable(intent) {
            try db.exec("DELETE FROM outbox WHERE operation_id=?", [.text(intent.id.uuidString)])
        }
        var waiting = try queuedIntents(itemID: id)
        // 只打了半句、没有别的待办时也得用户自己定：挂一条不发送的待办承载这个选择。
        if waiting.isEmpty, !deletedHere, draft?.isEmpty == false, let local {
            _ = try enqueue(local, intent: "draft", kind: nil, available: now())
            waiting = try queuedIntents(itemID: id)
        }
        if let first = waiting.first {
            // 原件只要还在本机就先不动，等用户选。
            try discardSentChatMedia(id, keeping: waiting.flatMap { $0.payload.message?.attachments ?? [] })
            let words = waiting.compactMap { $0.payload.message?.text ?? $0.payload.changes?.content }.filter { !$0.isEmpty }
            let latest = waiting.last(where: { $0.intent == "edit" })?.payload.item.text ?? words.last
                ?? waiting.last?.payload.item.text
            try setSyncIssue(first.id, .init(remoteID: id, deleted: true, localText: latest,
                                             local: local ?? waiting.compactMap { $0.issue?.local }.first,
                                             typed: draft?.text ?? waiting.compactMap { $0.issue?.typed }.first,
                                             typedFiles: draft?.attachments ?? waiting.compactMap { $0.issue?.typedFiles }.first))
        } else {
            // 没有要选的事，照旧直接清。记录行已经不在、话还在时（走不到这里才对），原件留给找回。
            if !deletedHere { try retainChatDraftMedia(id) }
            try discardItemMedia(id)
        }
        try db.exec("DELETE FROM items WHERE id=?", [value])
        try markGone(id)
    }

    func setSyncIssue(_ id: UUID, _ issue: SyncIssue) throws {
        try db.exec("UPDATE outbox SET issue=? WHERE operation_id=?", [.blob(try JSONEncoder().encode(issue)), .text(id.uuidString)])
    }

    func clearSyncIssue(_ id: UUID) throws {
        try db.exec("UPDATE outbox SET issue=NULL WHERE operation_id=?", [.text(id.uuidString)])
    }

    func delaySyncRequest(_ id: UUID) throws {
        try db.exec("UPDATE outbox SET available_at=max(available_at,?) WHERE operation_id=?", [
            .number(now().addingTimeInterval(30).timeIntervalSince1970), .text(id.uuidString)
        ])
    }

    func rejectSync(_ intent: QueuedIntent, _ issue: SyncIssue, remote: RemoteItem?) throws {
        try db.transaction {
            if issue.deleted {
                try markRemoteDeletion(intent.itemID)
                return
            }
            if let remote { try saveRemote(remote, scan: syncMetadata().scan) }
            try setSyncIssue(intent.id, issue)
            try projectRemote(intent.itemID)
        }
        committedChange(requestPermission: false)
    }

    private func projectRemote(_ id: UUID) throws {
        guard let remote = try syncRemoteItem(id) else { return }
        if remote.deletedAt != nil {
            try markRemoteDeletion(id)
            return
        }
        let pending = try queuedIntents(itemID: id)
        if pending.contains(where: { $0.intent == "delete" }) {
            try db.exec("DELETE FROM items WHERE id=?", [.text(id.uuidString)])
            return
        }
        let old = try record(id)
        if pending.contains(where: { $0.intent == "capture" }), old != nil, remote.task?.status != "done" { return }
        let task = remote.task
        // Edits still waiting to be sent win over what the server last said, field by field.
        var changes = FieldChanges()
        for intent in pending where intent.intent == "patch" || intent.intent == "task" {
            guard let next = intent.payload.changes else { continue }
            changes.title = next.title ?? changes.title
            changes.note = next.note ?? changes.note
            changes.type = next.type ?? changes.type
            changes.bookmarked = next.bookmarked ?? changes.bookmarked
            changes.archived = next.archived ?? changes.archived
            changes.read = next.read ?? changes.read
            changes.taskStatus = next.taskStatus ?? changes.taskStatus
        }
        let kind = InboxKind(rawValue: changes.type ?? remote.type) ?? .note
        let status = kind == .task ? changes.taskStatus ?? task?.status ?? "open" : nil
        let complete = status == "done" ? task?.completedAt ?? remote.capturedAt : nil
        let open = status == "open" && task?.status == "open"
        let reminder = task?.reminder
        var date = open && ["scheduled", "due"].contains(reminder?.status ?? "") ? reminder?.remindAt : nil
        // A time set here counts even while the change that made this a task is still waiting.
        if status == "open", let latest = pending.last(where: { $0.intent == "reschedule" }), latest.issue?.isConflict != true {
            date = latest.payload.item.reminderAt
        }
        let finished = kind == .task ? complete ?? pending.last(where: { $0.intent == "complete" })?.payload.item.completedAt : nil
        if finished != nil || (status != nil && status != "open") || kind != .task { date = nil }
        let text = pending.last(where: { $0.intent == "edit" })?.payload.item.text ?? remote.bodyText
        let remotePlan = date != nil ? reminder?.planVersion : nil
        let note = changes.note ?? remote.note.flatMap { $0.isEmpty ? nil : $0 } ?? (pending.isEmpty ? nil : old?.shareNote)
        let shareNote = note?.isEmpty == true ? nil : note
        // Originals held here come first; what other devices added is listed until it is downloaded.
        let owned = try ownedAttachments(id, preferring: old?.attachments) ?? []
        let held = Set(owned.map(\.id))
        let elsewhere = (remote.attachments ?? []).compactMap(\.listed).filter { !held.contains($0.id) }
        let attachments = owned.isEmpty && elsewhere.isEmpty ? nil : owned + elsewhere
        var details = remote.details
        details.notDownloaded = elsewhere.map(\.id)
        details.taskStatus = status
        details.bookmarked = changes.bookmarked ?? details.bookmarked
        details.archived = changes.archived ?? details.archived
        if details.read != nil { details.read = changes.read ?? details.read }
        for intent in pending where Self.isAction(intent.intent) { Self.overlay(intent, on: &details) }
        if let old, old.text == text, old.kind == kind, old.completedAt == finished, old.reminderAt == date,
           old.remoteReminderPlan == remotePlan, old.shareNote == shareNote, old.attachments ?? [] == attachments ?? [],
           old.remote == details, old.title == changes.title { return }
        let revision = (old?.revision ?? 0) + 1
        let preserve = old?.reminderAt == date && old?.completedAt == finished && old?.remoteReminderPlan == remotePlan
        try put(StoredItem(id: id, createdAt: remote.capturedAt, kind: kind, text: text, completedAt: finished,
                           reminderAt: date, reminderState: preserve ? old?.reminderState ?? .none : date == nil ? .none : .pending,
                           revision: revision, reminderRevision: preserve ? old?.planRevision : revision,
                           remoteReminderPlan: remotePlan, attachments: attachments, reflection: old?.reflection,
                           shareNote: shareNote, consent: old?.consent, remote: details, notice: old?.notice,
                           title: changes.title, capturedTitle: old?.capturedTitle))
    }

    // MARK: - Choices about synced records

    static func isAction(_ intent: String) -> Bool {
        ["dismiss", "transcribe", "proposal", "reprocess", "halt", "endskill", "cancel", "retry"].contains(intent)
    }

    /// Nothing the user wrote is lost when one of these cannot be carried out.
    static func isDisposable(_ intent: QueuedIntent) -> Bool {
        isAction(intent.intent) || intent.intent == "task" || intent.intent == "delete"
            || (intent.intent == "patch" && intent.payload.changes?.hasText != true)
    }

    private static func overlay(_ intent: QueuedIntent, on details: inout RemoteDetails) {
        details.queued = true
        switch intent.intent {
        case "dismiss": details.suggestion = nil
        case "proposal":
            for index in details.proposals.indices
            where intent.request?.path.contains(details.proposals[index].id.uuidString.lowercased()) == true {
                details.proposals[index].pending = true
            }
        default: break
        }
    }

    /// Saves the choice with the exact request before anything is sent. One choice per subject at a time.
    func queueAction(_ intent: String, itemID: UUID, request: SyncRequest) throws {
        try db.transaction {
            guard var row = try record(itemID), try syncRemoteItem(itemID) != nil else { throw InboxActionError.unsynced }
            let queued = try queuedIntents(itemID: itemID).filter { Self.isAction($0.intent) }
            if queued.contains(where: { $0.request?.path == request.path && $0.request?.body == request.body }) { return }
            let subject = (request.path as NSString).deletingLastPathComponent
            guard !queued.contains(where: { ($0.request?.path as NSString?)?.deletingLastPathComponent == subject }) else {
                throw InboxActionError.changed
            }
            let payload = PendingIntent(item: row, explicitKind: nil, timeZone: TimeZone.current.identifier)
            try db.exec("INSERT INTO outbox(operation_id,item_id,intent,payload,available_at,request) VALUES(?,?,?,?,?,?)", [
                .text(request.key.uuidString), .text(itemID.uuidString), .text(intent),
                .blob(try JSONEncoder().encode(payload)), .number(now().timeIntervalSince1970),
                .blob(try JSONEncoder().encode(request))
            ])
            var details = row.remote ?? RemoteDetails()
            for one in try queuedIntents(itemID: itemID) where Self.isAction(one.intent) { Self.overlay(one, on: &details) }
            row.remote = details
            row.notice = nil
            try put(row)
        }
        committedChange(requestPermission: false)
    }

    /// Text the user supplied for a record, saved with its request before anything is sent.
    func queueContent(itemID: UUID, text: String, request: SyncRequest) throws {
        try db.transaction {
            guard let row = try record(itemID) else { throw StoreError.stale }
            var payload = PendingIntent(item: row, explicitKind: nil, timeZone: TimeZone.current.identifier)
            payload.changes = FieldChanges(content: text)
            // Only the latest version of an unsent supplement is worth sending.
            try db.exec("DELETE FROM outbox WHERE item_id=? AND intent='manual'", [.text(itemID.uuidString)])
            try db.exec("INSERT INTO outbox(operation_id,item_id,intent,payload,available_at,request) VALUES(?,?,?,?,?,?)", [
                .text(request.key.uuidString), .text(itemID.uuidString), .text("manual"),
                .blob(try JSONEncoder().encode(payload)), .number(now().timeIntervalSince1970),
                .blob(try JSONEncoder().encode(request))
            ])
        }
        committedChange(requestPermission: false)
    }

    /// The server will never carry this choice out. Show why next to the current state.
    func dropAction(_ intent: QueuedIntent, notice: String) throws {
        try db.transaction {
            try db.exec("DELETE FROM outbox WHERE operation_id=?", [.text(intent.id.uuidString)])
            if var row = try record(intent.itemID) {
                row.notice = notice
                row.remote?.queued = false
                try put(row)
            }
            try projectRemote(intent.itemID)
        }
        committedChange(requestPermission: false)
    }

    /// Stores an item the server returned outside the outbox.
    func adoptRemote(_ item: RemoteItem) throws {
        try db.transaction {
            try saveRemote(item, scan: syncMetadata().scan)
            try projectRemote(item.id)
        }
        committedChange(requestPermission: false)
    }

    func setSyncRequest(_ id: UUID, _ request: SyncRequest?) throws {
        try db.exec("UPDATE outbox SET request=? WHERE operation_id=?", [
            try request.map { .blob(try JSONEncoder().encode($0)) } ?? .null, .text(id.uuidString)
        ])
    }

    /// Lets a record that has not been sent yet go out with processing. False once a request exists.
    func consentUnsent(_ intent: QueuedIntent, scope: String) throws -> Bool {
        guard intent.request == nil else { return false }
        var payload = intent.payload
        payload.item.consent = scope
        try db.transaction {
            try db.exec("UPDATE outbox SET payload=? WHERE operation_id=?", [
                .blob(try JSONEncoder().encode(payload)), .text(intent.id.uuidString)
            ])
            if var row = try record(intent.itemID) {
                row.consent = scope
                try put(row)
            }
        }
        return true
    }

    func discardConflict(_ item: QueuedIntent, preserving text: String?) throws {
        // 复制原件放在事务外：先记行、后写文件，中途停下副本也都有归属。
        if item.issue?.deleted == true, text != nil { try prepareKeptFiles(item) }
        try db.transaction {
            let target = try syncTarget(item.itemID)
            var replacement: UUID?
            if item.issue?.deleted == true {
                if let text {
                    replacement = try recreate(target, keeping: item, text: text)
                } else {
                    // 老版本把没传过的原件放进了「未收进」，按删除处理时一起清。
                    let files = try deletedFiles(item)
                    for one in files.message + files.typed {
                        try db.exec("UPDATE media_assets SET owner=NULL,discarding=1 WHERE id=? AND owner='retained'",
                                    [.text(one.id.uuidString)])
                    }
                }
                try discardItemMedia(target)
            }
            try db.exec("DELETE FROM outbox WHERE operation_id=?", [.text(item.id.uuidString)])
            if item.issue?.deleted == true {
                try db.exec("DELETE FROM outbox WHERE item_id=?", [.text(target.uuidString)])
            }
            try projectRemote(target)
            if let replacement { try markGone(target, movedTo: replacement) }
        }
        committedChange(requestPermission: false)
    }

    /// 删掉前本机那一行。老版本留下的冲突没存，用最后一条待办的快照。
    private static func localRow(_ item: QueuedIntent, _ waiting: [QueuedIntent]) -> StoredItem {
        item.issue?.local ?? waiting.last?.payload.item ?? item.payload.item
    }

    func deletedFiles(_ item: QueuedIntent) throws -> DeletedFiles {
        let target = try syncTarget(item.itemID)
        let waiting = try queuedIntents(itemID: target)
        let listed = Self.localRow(item, waiting).attachments ?? []
        let record = try ownedAttachments(target, preferring: listed) ?? []
        let held = Set(record.map(\.id))
        return DeletedFiles(
            record: record, missing: listed.filter { !held.contains($0.id) },
            message: try heldMedia(waiting.flatMap { $0.payload.message?.attachments ?? [] },
                                   owners: [chatMediaOwner(target), "retained"]),
            typed: try heldMedia(item.issue?.typedFiles ?? [], owners: [chatDraftOwner(target), "retained"]))
    }

    private func prepareKeptFiles(_ item: QueuedIntent) throws {
        let files = try deletedFiles(item)
        let owner = keptCopyOwner(try syncTarget(item.itemID))
        for original in files.record + files.message {
            try stageKeptCopy(of: original, as: Self.keptCopy(of: original, for: item.id), owner: owner)
        }
    }

    /// 记录在别处删了、用户要留本机版本：另建一条，没传的本机修改都带上。要在清队列之前调用。
    private func recreate(_ target: UUID, keeping item: QueuedIntent, text: String) throws -> UUID {
        let waiting = try queuedIntents(itemID: target)
        let local = Self.localRow(item, waiting)
        // 用户没改给他看的那段字时，正文用本机记录的：那段字可能是没发出的话或补的正文，不能顶掉原正文。
        let shown = item.issue?.localText ?? item.payload.item.text
        let supplement = waiting.last { $0.intent == "manual" }?.payload.changes?.content
        var body = text != shown ? text
            : [local.text, supplement ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
        // 没发出的和打了一半的话放进新记录的对话草稿，发不发由用户定。「先不答」「换个问法」不是用户的话。
        let unsent = (waiting.filter { $0.intent == "message" }.map { $0.payload.message?.text } + [item.issue?.typed])
            .compactMap { $0 }.filter { !$0.isEmpty && $0 != TalkDraft.pass && $0 != TalkDraft.rephrase }
        let files = try deletedFiles(item)
        let attachments = files.record.map { Self.keptCopy(of: $0, for: item.id) }
        let sent = files.message.map { Self.keptCopy(of: $0, for: item.id) }
        for one in attachments + sent {
            try db.exec("UPDATE media_assets SET owner=NULL WHERE id=?", [.text(one.id.uuidString)])
        }
        // 一条草稿放不下的附件进「未收进」，不丢。
        let draftFiles = Array((sent + files.typed).prefix(Self.maximumAttachments))
        for one in (sent + files.typed).dropFirst(Self.maximumAttachments) {
            try db.exec("UPDATE media_assets SET owner='retained' WHERE id=?", [.text(one.id.uuidString)])
        }
        // 只有附件的记录、原件又不在本机时正文是空的，建不出记录，话也就留不下。
        if attachments.isEmpty && body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body = unsent.first ?? "别处删掉的记录"
        }
        let task = local.kind == .task
        // 过去的时间记不成新提醒。
        let reminder = task && local.completedAt == nil ? local.reminderAt.flatMap { $0 > now() ? $0 : nil } : nil
        let restored = InboxDraft(text: body, selectedKind: local.kind, reminderAt: reminder,
                                  attachments: attachments,
                                  reflection: item.payload.item.reflection,
                                  shareNote: local.shareNote,
                                  title: local.capturedTitle)
        let copy = try captureSyncCopy(restored, consent: item.payload.item.consent)

        if !unsent.isEmpty || !draftFiles.isEmpty {
            try moveMedia(draftFiles, to: chatDraftOwner(copy), from: [chatDraftOwner(target)])
            try cache(TalkDraft(text: unsent.joined(separator: "\n\n"), attachments: draftFiles),
                      "chatdraft", id: copy.uuidString, parent: copy)
        }

        guard var row = try record(copy) else { return copy }
        var changes = FieldChanges()
        var details = RemoteDetails()
        if let title = local.item.title, title != row.capturedTitle {
            row.title = title
            changes.title = title
        }
        if local.remote?.bookmarked == true { (details.bookmarked, changes.bookmarked) = (true, true) }
        if local.remote?.archived == true { (details.archived, changes.archived) = (true, true) }
        if local.remote?.read == true { (details.read, changes.read) = (true, true) }
        let paused = task ? local.remote?.taskStatus.flatMap { ["paused", "dropped"].contains($0) ? $0 : nil } : nil
        details.taskStatus = paused
        row.completedAt = task ? local.completedAt : nil
        if details != RemoteDetails() { row.remote = details }
        try put(row)
        if changes != FieldChanges() {
            _ = try enqueue(row, intent: "patch", kind: nil, available: now(), changes: changes)
        }
        if row.completedAt != nil {
            _ = try enqueue(row, intent: "complete", kind: nil, available: now())
        } else if let paused {
            _ = try enqueue(row, intent: "task", kind: nil, available: now(), changes: .init(taskStatus: paused))
        }
        return copy
    }

    func activeRemoteReminders() throws -> [RemoteReminder] {
        try db.rows("SELECT payload FROM sync_reminders") { try SQLite.decode(RemoteReminder.self, $0) }
    }
}

extension SQLiteInboxStore {
    func queueConflictResolution(_ intent: QueuedIntent, request: SyncRequest) throws {
        try db.exec("UPDATE outbox SET request=?, issue=NULL WHERE operation_id=?", [
            .blob(try JSONEncoder().encode(request)), .text(intent.id.uuidString)
        ])
    }
}
