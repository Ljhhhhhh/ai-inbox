import CryptoKit
import Foundation

extension Store {
    var api: API? {
        guard !authBlocked, let credentials, let url = try? API.endpoint(credentials.server),
              credentials.server == library.settings.server else { return nil }
        return API(base: url, token: credentials.token)
    }

    func pair(server: String, code: String, deviceName: String) async {
        guard !syncing else { return }
        syncing = true
        pairingError = nil
        defer { syncing = false }
        do {
            let url = try API.endpoint(server)
            let api = API(base: url)
            let info = try await api.request("GET", "/health")
            guard let serverId = info.string("server_id") else { throw ClientFailure(message: "无法识别服务端编号。") }
            if let previous = library.settings.serverId, previous != serverId {
                throw ClientFailure(message: "这个资料库已绑定另一台服务器。请为新服务器使用独立资料目录。")
            }
            let id = library.settings.deviceId ?? UUID()
            guard transaction({
                $0.settings.server = url.absoluteString
                $0.settings.deviceId = id
            }) else { return }
            let response = try await api.request("POST", "/pairing/claim", [
                "code": code.trimmingCharacters(in: .whitespacesAndNewlines), "device_id": id.wire,
                "device_name": deviceName, "platform": "macos", "app_version": "1.0.0",
                "timezone": TimeZone.current.identifier
            ])
            guard let token = response.string("token"), response.string("server_id") == serverId else {
                throw ClientFailure(message: "配对响应无法验证。")
            }
            let stored = Credentials(token: token, server: url.absoluteString)
            try CredentialStorage.save(stored, id: id, directory: isolated ? directory : nil)
            guard transaction({
                $0.settings.serverId = serverId
                $0.settings.isPrimary = response.object("device").flag("is_primary_reminder")
                $0.settings.lastReportedPermission = nil
            }) else { return }
            credentials = stored
            authBlocked = false
            syncStatus = nil
            Task { await sync() }
        } catch { pairingError = "没有连上。\(error.localizedDescription)" }
    }

    func disconnect() {
        guard !syncing, let id = library.settings.deviceId else { return }
        do {
            try CredentialStorage.clear(id: id, directory: isolated ? directory : nil)
            credentials = nil
            capabilities = nil
            authBlocked = false
            syncStatus = nil
            pairingError = nil
        } catch { syncStatus = "断开失败。\(error.localizedDescription)" }
    }

    func sync(automatic: Bool = false) async {
        guard !syncing, storageError == nil, let api else { return }
        if automatic, Date() < nextAutomaticSync { return }
        syncing = true
        defer { syncing = false }
        do {
            if capabilities == nil {
                do { capabilities = ServerCapabilities(try await api.request("GET", "/capabilities")) }
                catch let error as ServerFailure where error.status == 404 {
                    capabilities = ServerCapabilities(["ai": ["available": false, "reason": "服务器尚未提供能力清单。"]])
                }
            }
            while let intent = library.intents.first(where: isEligibleForPush) {
                do { try await push(intent, through: api) }
                catch let error as ServerFailure where error.code == "invalid_state" && isReminderRequest(intent) {
                    // 这类拒绝不带现值，先取服务器上的记录再生成冲突说明
                    let current = try await api.request("GET", "/items/\(intent.entryId.wire)")
                    guard applyConflict(error, intent: intent, current: current) else { throw error }
                }
                catch let error as ServerFailure where intent.action != .publish && ["version_conflict", "stale_plan", "item_deleted"].contains(error.code) {
                    guard applyConflict(error, intent: intent) else { throw error }
                } catch let error as ServerFailure where !error.retryable && error.status != 401 && error.status != 429 {
                    guard holdFailed(intent, error: error.localizedDescription) else { throw error }
                } catch let error as ClientFailure {
                    guard holdFailed(intent, error: error.localizedDescription) else { throw error }
                }
            }
            try await pull(api)
            updateSettings { $0.lastSync = Date() }
            syncStatus = nil
            if Self.isSavedNotice(notice) { notice = nil }
            retryDelay = 2
            nextAutomaticSync = Date().addingTimeInterval(4)
            removeTombstoneAudio()
            await refreshNotifications()
        } catch let failure as ServerFailure {
            if failure.status == 401 {
                authBlocked = true
                syncStatus = "\(failure.message) 请重新配对，本机资料和队列已保留。"
            } else {
                syncStatus = "\(failure.message) 本机资料和队列已保留。"
                nextAutomaticSync = failure.retryable || failure.status == 429
                    ? Date().addingTimeInterval(failure.retryAfter ?? retryDelay + Double.random(in: 0...0.5))
                    : .distantFuture
                retryDelay = min(300, retryDelay * 2)
            }
        } catch {
            syncStatus = "同步中断。\(error.localizedDescription) 本机资料和队列已保留。"
            nextAutomaticSync = Date().addingTimeInterval(retryDelay + Double.random(in: 0...0.5))
            retryDelay = min(300, retryDelay * 2)
        }
    }

    private func isEligibleForPush(_ intent: Intent) -> Bool {
        let blocked = library.failedIntents.contains {
            $0.entryId == intent.entryId && $0.action == .upsert && $0.previous == nil
        }
        return !blocked
    }

    private func pull(_ api: API) async throws {
        var hasMore = true
        var reset = false
        var orphaned: [JSON] = []
        while hasMore {
            do {
                // Older builds dropped `read` flags. Start from the beginning and mark the
                // backfill only when its first page and cursor are committed.
                let requestCursor = library.settings.readBackfilled == true ? library.settings.cursor ?? "" : ""
                let path = API.query("/sync/changes", [
                    URLQueryItem(name: "cursor", value: requestCursor),
                    URLQueryItem(name: "limit", value: "200"), URLQueryItem(name: "wait_seconds", value: "0")
                ])
                let page = try await api.request("GET", path)
                guard let cursor = page.string("next_cursor") else { throw ClientFailure(message: "同步游标缺失。") }
                // Apply parent records first, while preserving order inside each entity type.
                let changes = page.objects("changes")
                let ordered = changes.filter { $0.string("entity_type") == "item" } +
                    orphaned + changes.filter { $0.string("entity_type") != "item" }
                orphaned = []
                guard transaction({ db in
                    for change in ordered {
                        if !Self.apply(change, to: &db) { orphaned.append(change) }
                    }
                    if orphaned.isEmpty {
                        db.settings.cursor = cursor
                        db.settings.readBackfilled = true
                    }
                }) else { throw ClientFailure(message: "同步数据未能落盘，游标已保留。") }
                hasMore = page.flag("has_more")
                // If a parent occurs on a later page, use the server cursor in memory until all have landed.
                if !orphaned.isEmpty {
                    try await resolveOrphans(orphaned, api: api, cursor: cursor)
                    orphaned = []
                }
            } catch let e as ServerFailure where e.code == "cursor_expired" && !reset {
                reset = true
                guard transaction({ db in
                    let pending = Set(db.intents.map(\.entryId))
                    db.entries.removeAll { $0.version > 0 && !pending.contains($0.id) }
                    db.remoteEntries = []
                    db.settings.cursor = nil
                }) else { throw ClientFailure(message: "无法重建同步缓存。") }
            }
        }
        selectIfMissing()
        let removed = Set(library.entries.filter(\.deleted).map(\.id))
        searchHits.removeAll { removed.contains($0.entryId) }
        if let answer = searchAnswer, answer.citations.contains(where: { removed.contains($0.entryId) }) {
            searchAnswer = StandingAnswer(text: "引用的记录已删除。可重新提问以更新依据。",
                                        citations: [], questionId: answer.questionId)
        }
    }

    private func resolveOrphans(_ changes: [JSON], api: API, cursor: String) async throws {
        let ids = Set(changes.compactMap { $0.object("data").uuid("item_id") })
        for id in ids {
            do {
                let record = try await api.request("GET", "/items/\(id.wire)")
                guard transaction({ Self.merge(record, into: &$0) }) else {
                    throw ClientFailure(message: "关联条目未能落盘。")
                }
            } catch let e as ServerFailure where e.status == 404 || e.status == 410 {
                guard transaction({ Self.tombstone(id, in: &$0) }) else { throw e }
            }
        }
        guard transaction({ db in
            for change in changes { _ = Self.apply(change, to: &db) }
            db.settings.cursor = cursor
            db.settings.readBackfilled = true
        }) else { throw ClientFailure(message: "同步游标未能落盘。") }
    }

    static func apply(_ change: JSON, to db: inout Library) -> Bool {
        let entity = change.string("entity_type") ?? ""
        let data = change.object("data")
        switch entity {
        case "item":
            if change.string("op") == "delete", let id = change.uuid("entity_id") { tombstone(id, in: &db) }
            else { merge(data, into: &db) }
        case "message", "reminder":
            if change.string("op") == "delete" {
                guard let id = change.uuid("entity_id") else { return true }
                if entity == "message" {
                    for i in db.entries.indices { db.entries[i].messages.removeAll { $0.id == id } }
                }
                return true
            }
            guard let parent = data.uuid("item_id") else { return true }
            guard let row = db.entries.firstIndex(where: { $0.id == parent }) else { return false }
            if entity == "message" {
                guard !db.entries[row].deleted, let message = WireMapping.message(data) else { return true }
                db.entries[row].messages.removeAll { $0.id == message.id }
                db.entries[row].messages.append(message)
                db.entries[row].messages.sort {
                    if $0.seq == $1.seq { return $0.createdAt < $1.createdAt }
                    return ($0.seq ?? Int.max) < ($1.seq ?? Int.max)
                }
            } else if !db.intents.contains(where: { reminderChange($0) && $0.entryId == parent }) {
                db.entries[row].reminder = WireMapping.reminder(data, fallback: db.entries[row].reminder)
            }
        case "knowledge_draft":
            guard let id = data.uuid("id"), !["draft", "cancelled"].contains(data.string("status") ?? "draft") else {
                return true
            }
            if let index = db.excerpts.firstIndex(where: { $0.id == id }) {
                guard (data.number("version") ?? 0) >= (db.excerpts[index].version ?? 0) else { return true }
                Self.mergeExcerpt(data, into: &db.excerpts[index])
            } else if let name = (data["targets"] as? [String])?.first,
                      let target = KnowledgeTarget(rawValue: name) {
                var excerpt = Excerpt(id: id, text: data.string("text") ?? "",
                                      citations: data.objects("sources").compactMap(WireMapping.citation), target: target)
                Self.mergeExcerpt(data, into: &excerpt)
                db.excerpts.append(excerpt)
            }
        default: break
        }
        return true
    }

    static func merge(_ json: JSON, into db: inout Library) {
        guard let id = json.uuid("id") else { return }
        if json.string("deleted_at") != nil { tombstone(id, in: &db); return }
        let local = db.entries.first { $0.id == id }
        let baseline = db.remoteEntries.first { $0.id == id } ?? local
        guard var remote = WireMapping.entry(json, existing: baseline) else { return }
        if let local, local.snapshotId == remote.snapshotId { remote.paragraphs = local.paragraphs }
        db.remoteEntries.removeAll { $0.id == id }
        var shadow = remote
        shadow.paragraphs = []
        shadow.messages = []
        db.remoteEntries.append(shadow)
        remote.messages = local?.messages ?? []
        remote.originalBeforeCorrection = local?.originalBeforeCorrection
        if let unsynced = db.failedIntents.first(where: { $0.entryId == id && $0.action == .upsert && $0.previous == nil }),
           let original = unsynced.entry?.originalText {
            remote.originalText = original
        }
        remote.snoozedUntil = local?.snoozedUntil
        remote.dismissedProposal = local?.dismissedProposal
        let pending = db.intents.filter { $0.entryId == id && $0.action == .upsert }
        for intent in pending {
            guard let value = intent.entry, let old = intent.previous else { continue }
            if value.kind != old.kind { remote.kind = value.kind }
            if value.title != old.title { remote.title = value.title }
            if value.archived != old.archived { remote.archived = value.archived }
            if value.bookmarked != old.bookmarked { remote.bookmarked = value.bookmarked }
            if value.read != old.read, remote.read != nil { remote.read = value.read }
            if value.taskStatus != old.taskStatus { remote.taskStatus = value.taskStatus }
            if value.bodyText != old.bodyText { remote.bodyText = value.bodyText }
            if value.supplementalText != old.supplementalText {
                remote.paragraphs = value.paragraphs
                remote.supplementalText = value.supplementalText
                remote.reading = nil
            }
            if reminderChange(intent) { remote.reminder = value.reminder }
            if value.deleted { remote.deleted = true }
        }
        if let dismissed = remote.dismissedProposal, remote.reminder?.status == .proposed,
           let date = remote.reminder?.date, abs(date.timeIntervalSince(dismissed)) < 1 {
            remote.reminder?.status = .undated
            remote.reminder?.date = nil
        }
        if let row = db.entries.firstIndex(where: { $0.id == id }) { db.entries[row] = remote }
        else { db.entries.append(remote) }
    }

    static func tombstone(_ id: UUID, in db: inout Library) {
        if let index = db.entries.firstIndex(where: { $0.id == id }) {
            let old = db.entries[index]
            db.entries[index] = Entry(id: id, kind: old.kind, title: "", originalText: "",
                                      audioId: old.audioId, deleted: true, version: old.version)
        } else {
            db.entries.append(Entry(id: id, kind: .note, title: "", originalText: "", deleted: true))
        }
        db.remoteEntries.removeAll { $0.id == id }
        db.dailyReview?.cards.removeAll { card in card.items.contains { $0.entryId == id } }
        db.intents.removeAll { $0.entryId == id }
        db.failedIntents.removeAll { $0.entryId == id }
        db.conflicts.removeValue(forKey: id.wire)
    }

    static func onlyReadDiffers(_ entry: Entry?, _ previous: Entry) -> Bool {
        guard var edited = entry, edited.read != previous.read else { return false }
        edited.read = previous.read
        return edited == previous
    }

    static func reminderChange(_ intent: Intent) -> Bool {
        guard intent.action == .upsert, let entry = intent.entry, let previous = intent.previous else { return false }
        return entry.reminder != previous.reminder && entry.kind == .task
    }

    private func isReminderRequest(_ intent: Intent) -> Bool {
        guard intent.action == .upsert, intent.previous != nil,
              let path = (try? intent.wire ?? wire(for: intent))?.path else { return false }
        return path.contains("/reminder") || path.hasSuffix("/task-status")
    }

    private func applyConflict(_ error: ServerFailure, intent: Intent, current fetched: JSON? = nil) -> Bool {
        let current = fetched ?? error.details.object("current")
        let reminderRequest = isReminderRequest(intent)
        let remote = library.remoteEntries.first { $0.id == intent.entryId }
        let saved = transaction { db in
            db.intents.removeAll { $0.id == intent.id }
            if error.code == "item_deleted" {
                Self.tombstone(intent.entryId, in: &db)
                return
            }
            if error.code == "stale_plan" || current.uuid("item_id") == intent.entryId,
               let row = db.entries.firstIndex(where: { $0.id == intent.entryId }) {
                let reminder = WireMapping.reminder(current, fallback: remote?.reminder ?? db.entries[row].reminder)
                db.entries[row].reminder = reminder
            } else {
                Self.merge(current, into: &db)
            }
            guard var local = intent.entry,
                  let server = db.entries.first(where: { $0.id == intent.entryId }), !server.deleted else { return }
            if reminderRequest {
                // 要取消的提醒服务器上本来就没有，不需要用户再处理
                if local.reminder?.status == .undated, server.kind == .task, !Self.isClosed(server),
                   server.reminder?.status != .scheduled { return }
                local.reminderConflict = error.message
                local.reminder?.version = server.reminder?.version
            }
            // 已读标记后写生效，没有需要用户处理的冲突
            if let previous = intent.previous, Self.onlyReadDiffers(intent.entry, previous) { return }
            db.conflicts[intent.entryId.wire] = local
        }
        if saved { notice = error.message }
        return saved
    }

    func holdFailed(_ intent: Intent, error: String) -> Bool {
        transaction { db in
            var held = db.intents.first { $0.id == intent.id } ?? intent
            held.error = error
            db.intents.removeAll { $0.id == intent.id }
            db.failedIntents.append(held)
            if let message = intent.message, let row = db.entries.firstIndex(where: { $0.id == intent.entryId }),
               let index = db.entries[row].messages.firstIndex(where: { $0.id == message.id }) {
                db.entries[row].messages[index].status = "failed"
                db.entries[row].messages[index].error = error
            }
            if let excerptId = intent.excerpt?.id, let row = db.excerpts.firstIndex(where: { $0.id == excerptId }) {
                db.excerpts[row].error = error
                db.excerpts[row].status = "needs_preview"
            }
        }
    }

    func retryHeld(_ id: UUID) {
        transaction { db in
            guard let index = db.failedIntents.firstIndex(where: { $0.id == id }) else { return }
            let intent = db.failedIntents.remove(at: index)
            if intent.action == .upsert && intent.previous == nil { db.intents.insert(intent, at: 0) }
            else { db.intents.append(intent) }
        }
        Task { await sync() }
    }

    func removeTombstoneAudio() {
        for entry in library.entries where entry.deleted {
            guard let id = entry.audioId,
                  !entries.contains(where: { $0.audioId == id }) else { continue }
            try? FileManager.default.removeItem(at: audioURL(id))
        }
    }

    static func isClosed(_ entry: Entry) -> Bool {
        entry.kind == .task && (entry.reminder?.status == .completed || ["dropped", "paused"].contains(entry.taskStatus ?? ""))
    }

    static func isReminderDraft(_ draft: Entry, server: Entry) -> Bool {
        if draft.reminderConflict != nil { return true }
        // 旧版本留下的冲突副本没有标记：只有提醒不同
        return draft.reminder != nil && draft.reminder != server.reminder && !recordDraftDiffers(draft, server: server)
    }

    static func recordDraftDiffers(_ draft: Entry, server: Entry) -> Bool {
        draft.kind != server.kind || draft.archived != server.archived || (draft.bookmarked ?? false) != (server.bookmarked ?? false)
    }

    static func serverState(_ entry: Entry) -> String {
        if entry.kind != .task { return "已改为\(entry.kind.label)（不再是待办）" }
        if entry.reminder?.status == .completed { return "已完成" }
        if isClosed(entry) { return "已取消事项" }
        if entry.reminder?.status == .scheduled, let date = entry.reminder?.date {
            return "已改期至 " + displayDate(date, timezone: entry.reminder?.timezone ?? entry.timezone)
        }
        return entry.reminder?.id == nil ? "无提醒" : "已取消提醒"
    }

    /// `redo` 为空表示本机草稿已无事可做，不提供按钮。
    static func reminderDraftSummary(_ draft: Entry, server: Entry) -> (draft: String, server: String, redo: String?) {
        let wanted = draft.reminder
        let text: String
        let redo: String?
        switch wanted?.status {
        case .completed:
            text = "标为完成"
            redo = server.kind == .task && server.reminder?.status == .completed ? nil : "采用本地草稿"
        case .scheduled:
            text = "改期至 " + (wanted?.date.map { displayDate($0, timezone: wanted?.timezone ?? draft.timezone) } ?? "")
            redo = wanted?.date == nil ? nil : isClosed(server) ? "重新打开并采用本地草稿" : "采用本地草稿"
        default:
            text = "取消提醒"
            redo = server.kind == .task && !isClosed(server) && server.reminder?.status == .scheduled ? "采用本地草稿" : nil
        }
        return (text, serverState(server), redo)
    }

    func resolve(_ id: UUID, useLocal: Bool) {
        guard let conflict = library.conflicts[id.wire], var current = entries.first(where: { $0.id == id }) else { return }
        if useLocal {
            if Self.isReminderDraft(conflict, server: current) {
                if !redoReminder(conflict, on: current) { return }
            } else if Self.recordDraftDiffers(conflict, server: current) {
                current.kind = conflict.kind
                current.autoKind = false
                current.archived = conflict.archived
                current.bookmarked = conflict.bookmarked
                if current.kind != .task { current.reminder = nil }
                if !put(current) { return }
            }
        }
        transaction { $0.conflicts.removeValue(forKey: id.wire) }
    }

    /// 按服务器现值重新排队本机草稿。已结束的事项只有在用户点了“重新打开”后才会先提交打开。
    private func redoReminder(_ draft: Entry, on server: Entry) -> Bool {
        guard Self.reminderDraftSummary(draft, server: server).redo != nil, let wanted = draft.reminder else { return true }
        let item = "/items/\(server.id.wire)"
        let version = server.reminder?.version ?? wanted.version ?? 0
        var requests: [(String, String, JSON?)] = []
        switch wanted.status {
        case .scheduled:
            guard let date = wanted.date else { return true }
            if Self.isClosed(server) { requests.append(("POST", item + "/task-status", ["status": "open"])) }
            requests.append(("PUT", item + "/reminder", ["base_version": version,
                "remind_at": API.timestamp(date), "timezone": wanted.timezone]))
        case .completed:
            if server.kind != .task { requests.append(("PATCH", item, ["base_version": server.version, "type": "task"])) }
            requests.append(("POST", item + "/task-status", ["status": "done"]))
        default:
            requests.append(("DELETE", item + "/reminder?base_version=\(version)", nil))
        }
        var edited = server
        edited.kind = .task
        edited.autoKind = false
        var reminder = server.reminder ?? Reminder()
        reminder.status = wanted.status
        reminder.date = wanted.date
        reminder.timezone = wanted.timezone
        edited.reminder = reminder
        guard let wires = try? requests.map({ try API.wire($0.0, $0.1, $0.2) }) else { return false }
        return transaction { db in
            guard let row = db.entries.firstIndex(where: { $0.id == server.id }) else { return }
            db.entries[row] = edited
            db.intents += wires.map { Intent(action: .upsert, entryId: server.id, entry: edited, previous: server, wire: $0) }
        }
    }

    func wire(for intent: Intent) throws -> WireRequest? {
        let item = "/items/\(intent.entryId.wire)"
        switch intent.action {
        case .upsert:
            guard let entry = intent.entry else { return nil }
            guard let previous = intent.previous else {
                guard !entry.originalText.unicodeScalars.contains(where: { $0.value == 0 }) else {
                    throw ClientFailure(message: "原始输入含空字符 U+0000，已完整保存在本机。")
                }
                var fields: JSON = ["id": entry.id.wire, "text": entry.originalText,
                                    "captured_at": API.timestamp(entry.createdAt), "timezone": entry.timezone,
                                    "capture_mode": entry.captureMode ?? "save_only", "allow_duplicate": entry.kind != .article]
                if entry.autoKind != true {
                    fields["type"] = entry.kind.rawValue
                    // 只录音时的标题是占位词，留给服务端按转写命名
                    if entry.kind == .task, !entry.originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        fields["title"] = entry.title
                    }
                }
                if let source = entry.sourceUrl { fields["url"] = source.absoluteString }
                var wireAttachments: [JSON] = []
                if let audioId = entry.audioId {
                    let data = try Data(contentsOf: audioURL(audioId), options: .mappedIfSafe)
                    guard !data.isEmpty, data.count <= 200 * 1024 * 1024 else {
                        throw ClientFailure(message: "录音为空或超过 200 MiB，请保留本机副本并检查录音。")
                    }
                    let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    wireAttachments.append(["id": audioId.wire, "kind": "audio", "filename": "voice.m4a",
                                            "mime_type": "audio/mp4", "byte_size": data.count, "sha256": hash])
                }
                for att in entry.attachments ?? [] where att.id != entry.audioId {
                    wireAttachments.append(["id": att.id.wire, "kind": att.kind, "filename": att.filename,
                                            "mime_type": att.mimeType, "byte_size": att.byteSize, "sha256": att.sha256])
                }
                if !wireAttachments.isEmpty { fields["attachments"] = wireAttachments }
                return try API.wire("POST", "/items", fields)
            }
            if entry.deleted { return try API.wire("DELETE", item + "?remove_external_copies=false") }
            if let text = entry.supplementalText, text != previous.supplementalText || entry.coverage != previous.coverage {
                return try API.wire("PUT", item + "/manual-content", ["text": text, "coverage": entry.coverage ?? "full"])
            }
            if Self.reminderChange(intent), let reminder = entry.reminder {
                if reminder.status == .completed { return try API.wire("POST", item + "/task-status", ["status": "done"]) }
                let version = previous.reminder?.version ?? 0
                if reminder.status == .scheduled, let date = reminder.date {
                    return try API.wire("PUT", item + "/reminder", ["base_version": version,
                        "remind_at": API.timestamp(date), "timezone": reminder.timezone])
                }
                if reminder.status == .undated, version > 0, previous.reminder?.status == .scheduled {
                    return try API.wire("DELETE", item + "/reminder?base_version=\(version)")
                }
                // 没有对应的提醒请求时（改成待办、暂不设置建议时间），同一次修改里的字段继续发送
            }
            var changes: JSON = [:]
            if previous.kind != entry.kind { changes["type"] = entry.kind.rawValue }
            if previous.title != entry.title, !entry.title.isEmpty { changes["title"] = entry.title }
            if let body = entry.bodyText, body != previous.bodyText { changes["body_text"] = body }
            if previous.archived != entry.archived { changes["archived"] = entry.archived }
            if previous.bookmarked != entry.bookmarked { changes["bookmarked"] = entry.bookmarked ?? false }
            // 两边都有值，说明服务端认识这个字段；旧服务端会拒收未知字段
            if let read = entry.read, previous.read != nil, read != previous.read { changes["read"] = read }
            guard !changes.isEmpty else { return nil }
            changes["base_version"] = previous.version
            return try API.wire("PATCH", item, changes)
        case .analyze:
            if let skill = intent.skill, skill != .general {
                return try API.wire("POST", item + "/skill", ["skill_id": skill.rawValue])
            }
            let entry = entries.first { $0.id == intent.entryId }
            return try API.wire("POST", item + "/reprocess", ["stage": entry?.snapshotId == nil ? "extract" : "analyze"])
        case .reply:
            guard let message = intent.message else { return nil }
            var fields: JSON = ["id": message.id.wire, "text": message.text]
            if let skill = intent.skill, skill != .general { fields["skill_id"] = skill.rawValue }
            if let snapshot = intent.selectedSnapshot, let paragraph = intent.selectedParagraph, !paragraph.hasPrefix("message-") {
                fields["selection"] = ["snapshot_id": snapshot, "paragraph_ids": [paragraph]]
            }
            if let atts = message.attachments, !atts.isEmpty {
                fields["attachments"] = atts.map { att -> JSON in
                    ["id": att.id.wire, "kind": att.kind, "filename": att.filename,
                     "mime_type": att.mimeType, "byte_size": att.byteSize, "sha256": att.sha256]
                }
            }
            return try API.wire("POST", item + "/messages", fields)
        case .publish:
            guard let excerpt = intent.excerpt, let version = excerpt.version, let hash = excerpt.hash else { return nil }
            return try API.wire("POST", "/knowledge/drafts/\(excerpt.id.wire)/confirm",
                                ["base_version": version, "content_hashes": [excerpt.target.rawValue: hash]])
        case .cancelExcerpt:
            return try API.wire("POST", "/knowledge/drafts/\(intent.entryId.wire)/cancel", [:])
        case .retry:
            guard let message = intent.message else { return nil }
            return try API.wire("POST", "/messages/\(message.id.wire)/retry", [:])
        case .exitSkill:
            return try API.wire("DELETE", item + "/skill")
        case .reviewAction:
            guard let action = intent.reviewAction else { return nil }
            return try API.wire("POST", "/review/cards/\(intent.entryId.wire)/action", ["action": action])
        }
    }

    private func push(_ intent: Intent, through api: API) async throws {
        guard let wire = try intent.wire ?? wire(for: intent) else {
            guard transaction({ $0.intents.removeAll { $0.id == intent.id } }) else {
                throw ClientFailure(message: "未能保存待传状态。")
            }
            return
        }
        if intent.wire == nil {
            guard transaction({ db in
                db.intents.firstIndex(where: { $0.id == intent.id }).map { db.intents[$0].wire = wire }
            }) else { throw ClientFailure(message: "未能写入请求快照。") }
        }
        let response = try await api.send(wire, id: intent.id)
        if wire.path == "/items", response.uuid("merged_from") == nil,
           let original = intent.entry?.originalText, let received = response.object("item").string("raw_text"),
           !original.utf8.elementsEqual(received.utf8) {
            throw ClientFailure(message: "服务端回执中的原文与本机不同。本机原文已保留，请检查服务器。")
        }
        if wire.path == "/items", response.uuid("merged_from") == nil {
            if let id = intent.entry?.audioId {
                try await upload(id, url: audioURL(id), through: api)
            }
            for att in intent.entry?.attachments ?? [] where att.id != intent.entry?.audioId {
                try await upload(att.id, url: attachmentURL(att.id), through: api)
            }
        }
        if intent.action == .reply, let atts = intent.message?.attachments {
            for att in atts {
                try await upload(att.id, url: attachmentURL(att.id), through: api)
            }
        }
        let item = response.object("item").isEmpty && response.uuid("id") == intent.entryId && response.string("type") != nil
            ? response : response.object("item")
        let merged = response.uuid("merged_from")
        let desired = intent.entry
        guard transaction({ db in
            db.intents.removeAll { $0.id == intent.id }
            if let from = merged, let into = item.uuid("id") {
                db.entries.removeAll { $0.id == from }
                for position in db.intents.indices where db.intents[position].entryId == from && db.intents[position].wire == nil {
                    db.intents[position].entryId = into
                    db.intents[position].entry?.id = into
                    db.intents[position].previous?.id = into
                }
            }
            if wire.method == "DELETE", wire.path.contains("remove_external_copies") {
                Self.tombstone(intent.entryId, in: &db)
            }
            if !item.isEmpty {
                Self.merge(item, into: &db)
                if let id = item.uuid("id"), let version = item.number("version") {
                    for position in db.intents.indices where db.intents[position].entryId == id && db.intents[position].wire == nil {
                        if db.intents[position].previous?.version == desired?.version {
                            db.intents[position].previous?.version = version
                            db.intents[position].entry?.version = version
                        }
                    }
                }
            }
            // 改回待办时服务器可能还留着旧提醒的版本号，排队中的设置提醒要带上它
            if let version = item.object("task").object("reminder").number("version") {
                for position in db.intents.indices where db.intents[position].entryId == intent.entryId
                    && db.intents[position].wire == nil && db.intents[position].previous?.reminder?.version == nil {
                    db.intents[position].previous?.reminder?.version = version
                }
            }
            if response.uuid("item_id") == intent.entryId, wire.path.contains("/reminder") {
                let plan = WireMapping.reminder(response, fallback: desired?.reminder)
                let laterPending = db.intents.contains { $0.entryId == intent.entryId && Self.reminderChange($0) }
                if !laterPending, let index = db.entries.firstIndex(where: { $0.id == intent.entryId }) {
                    db.entries[index].reminder = plan
                }
                for position in db.intents.indices where db.intents[position].entryId == intent.entryId && db.intents[position].wire == nil {
                    if db.intents[position].previous?.reminder?.date == desired?.reminder?.date {
                        db.intents[position].previous?.reminder?.version = plan.version
                    }
                }
            }
            for key in ["message", "reply"] where !response.object(key).isEmpty {
                _ = Self.apply(["entity_type": "message", "data": response.object(key)], to: &db)
            }
            if intent.action == .publish, let id = intent.excerpt?.id, let index = db.excerpts.firstIndex(where: { $0.id == id }) {
                Self.mergeExcerpt(response, into: &db.excerpts[index])
            }
        }) else { throw ClientFailure(message: "服务器已响应，本机尚未记录回执。") }
        if merged == selection, let id = item.uuid("id") { selection = id }
        if let desired, desired.deleted, let id = desired.audioId { try? FileManager.default.removeItem(at: audioURL(id)) }
    }

    private func upload(_ id: UUID, url: URL, through api: API) async throws {
        let path = "/attachments/\(id.wire)"
        var state = try await api.request("GET", path)
        if state.string("state") == "ready" { return }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        while state.string("state") != "ready" {
            let offset = state.number("uploaded_bytes") ?? 0
            guard offset >= 0 else { throw ClientFailure(message: "服务器返回无效续传位置。") }
            try file.seek(toOffset: UInt64(offset))
            guard let chunk = try file.read(upToCount: 2 * 1024 * 1024), !chunk.isEmpty else {
                throw ClientFailure(message: "附件续传尚未完成，请检查原文件。")
            }
            do {
                state = try await api.send(WireRequest(method: "PATCH", path: path + "/content", body: chunk), headers: [
                    "Content-Type": "application/octet-stream", "Upload-Offset": String(offset)
                ])
                guard state.string("state") == "ready" || (state.number("uploaded_bytes") ?? 0) > offset else {
                    throw ClientFailure(message: "服务器未推进附件上传。")
                }
            } catch let failure as ServerFailure where failure.code == "offset_mismatch" {
                guard let current = failure.details.number("uploaded_bytes"), offset != current else { throw failure }
                state = ["uploaded_bytes": current]
            }
        }
    }
}
