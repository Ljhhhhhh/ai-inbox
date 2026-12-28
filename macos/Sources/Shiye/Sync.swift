import CryptoKit
import Foundation

extension Store {
    var api: API? {
        guard !authBlocked, isActiveSpace, !diskWriteRevoked,
              let credentials, let url = try? API.endpoint(credentials.server),
              credentials.server == library.settings.server else { return nil }
        // 空间一旦绑定账号，绝不能用别的账号的令牌同步；默认空间也绝不能使用多用户令牌。
        if let expected = expectedAccountId {
            guard library.settings.accountId == expected,
                  credentials.accountId == expected else { return nil }
        } else {
            guard library.settings.accountId == nil,
                  credentials.accountId == nil else { return nil }
        }
        return API(base: url, token: credentials.token)
    }

    func pair(server: String, code: String, deviceName: String) async {
        guard !syncing, isActiveSpace, !diskWriteRevoked else { return }
        syncing = true
        pairingError = nil
        defer { syncing = false }
        var step = 1
        do {
            let url = try API.endpoint(server)
            let client = API(base: url)
            let health = try await client.fetchHealth()
            guard isActiveSpace, !diskWriteRevoked else { return }
            if health.loginMethod.isEmail && expectedAccountId == nil {
                throw ClientFailure(message: "请在「账号与同步」中连接多用户服务器。")
            }
            if let previous = library.settings.serverId, previous != health.serverId {
                throw ClientFailure(message: "这个资料库已绑定另一台服务器。请为新服务器使用独立资料目录。")
            }
            let id = library.settings.deviceId ?? UUID()
            guard transaction({
                $0.settings.server = url.absoluteString
                $0.settings.deviceId = id
            }) else { return }
            step = 3
            // 仅多用户服务带 account_isolation: true；单人服务不发送该字段以兼容旧版服务端。
            let claim = try await client.claimPairing(
                code: code,
                deviceId: id,
                deviceName: deviceName,
                includeAccountIsolation: health.loginMethod.isEmail
            )
            guard isActiveSpace, !diskWriteRevoked else { return }
            guard claim.serverId == health.serverId else {
                throw ClientFailure(message: "配对响应无法验证。")
            }
            guard claim.accountId == expectedAccountId else {
                throw ClientFailure(message: claim.accountId == nil
                    ? "该服务器为单人模式，与当前账号空间不匹配。"
                    : "该服务器为多用户服务，请通过账号空间切换登录。")
            }
            let stored = Credentials(token: claim.token, server: url.absoluteString, accountId: claim.accountId)
            try CredentialStorage.save(stored, id: id, directory: isolated ? directory : nil)
            guard transaction({
                $0.settings.serverId = health.serverId
                $0.settings.accountId = claim.accountId
                $0.settings.isPrimary = claim.isPrimaryReminder
                $0.settings.lastReportedPermission = nil
            }) else { return }
            credentials = stored
            authBlocked = false
            syncStatus = nil
            Task { await sync() }
        } catch {
            let codeName = (error as? ServerFailure)?.code
            pairingStep = codeName == "pairing_code_invalid" ? 2 : step
            let safeMessage = SecretRedaction.sanitize(error.localizedDescription, secrets: [code])
            pairingError = "没有连上。\(safeMessage)"
        }
    }

    @discardableResult
    func refreshAccount() async throws -> AccountInfo {
        guard let api else { throw ClientFailure(message: "尚未连接服务器。") }
        let info = try await api.fetchAccount()
        guard self.api?.token == api.token, self.api?.base == api.base else { throw SpaceDeactivatedError() }
        if let bound = library.settings.accountId ?? expectedAccountId, info.accountId != bound {
            authBlocked = true
            syncStatus = "服务器返回的账号与当前空间不一致，已暂停同步。"
            throw AccountSpaceError.accountMismatch
        }
        guard transaction({ $0.settings.accountInfo = info }) else {
            throw ClientFailure(message: storageError ?? "无法保存账号信息。")
        }
        accountInfo = info
        return info
    }

    func disconnect() {
        guard !syncing, isActiveSpace, let id = library.settings.deviceId else { return }
        do {
            try CredentialStorage.clear(id: id, directory: isolated ? directory : nil)
            credentials = nil
            capabilities = nil
            authBlocked = false
            syncStatus = nil
            pairingError = nil
            connectMode = .selfHosted
        } catch { syncStatus = "断开失败。\(error.localizedDescription)" }
    }

    func sync(automatic: Bool = false) async {
        guard !syncing, isActiveSpace, !diskWriteRevoked, storageError == nil, let api else { return }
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
            while isActiveSpace, !diskWriteRevoked, let intent = library.intents.first(where: isEligibleForPush) {
                do { try await push(intent, through: api) }
                catch is SpaceDeactivatedError {
                    return
                }
                catch let error as ServerFailure where error.code == "invalid_state" && isReminderRequest(intent)
                    && !isRecordConflict(intent.entryId) { // 记录冲突还在时不能顶掉它的副本
                    // 这类拒绝不带现值，先取服务器上的记录再生成冲突说明
                    let current = try await api.request("GET", "/items/\(intent.entryId.wire)")
                    guard applyConflict(error, intent: intent, current: current) else { throw error }
                }
                catch let error as ServerFailure where intent.wire?.path.hasPrefix("/voice-proposals/") == true && ["version_conflict", "invalid_state", "time_passed"].contains(error.code) {
                    let refreshedProposal = WireMapping.voiceProposal(error.details.object("proposal"))
                    let refreshedTarget = error.details.object("current")
                    guard transaction({ db in
                        db.intents.removeAll { $0.id == intent.id }
                        if let idx = db.entries.firstIndex(where: { $0.id == intent.entryId }),
                           var props = db.entries[idx].voiceProposals {
                            let pid = refreshedProposal?.id ?? UUID(uuidString: intent.wire?.path
                                .replacingOccurrences(of: "/voice-proposals/", with: "")
                                .components(separatedBy: "/").first ?? "")
                            if let pid, let pidx = props.firstIndex(where: { $0.id == pid }) {
                                if var updated = refreshedProposal {
                                    updated.localPendingAction = nil
                                    props[pidx] = updated
                                } else {
                                    props[pidx].localPendingAction = nil
                                    props[pidx].reason = error.message
                                }
                            }
                            db.entries[idx].voiceProposals = props
                        }
                        if !refreshedTarget.isEmpty { Self.merge(refreshedTarget, into: &db) }
                    }) else { throw error }
                    notice = error.message
                }
                catch let error as ServerFailure where intent.action != .publish && ["version_conflict", "stale_plan", "item_deleted"].contains(error.code) {
                    guard applyConflict(error, intent: intent) else { throw error }
                } catch let error as ServerFailure where !error.isAutoRetryable && error.status != 401
                    && !(error.status == 429 && (error.code == "rate_limited" || error.code.isEmpty)) {
                    // 包含 storage_full、output_truncated 与各类超额：原件和失败记录留在队列外，绝不堵住后续条目。
                    guard holdFailed(intent, error: error.localizedDescription, code: error.code) else { throw error }
                } catch let error as ClientFailure {
                    guard holdFailed(intent, error: error.localizedDescription) else { throw error }
                }
            }
            guard isActiveSpace, !diskWriteRevoked else { return }
            try await pull(api)
            guard isActiveSpace, !diskWriteRevoked else { return }
            updateSettings { $0.lastSync = Date() }
            syncStatus = nil
            if Self.isSavedNotice(notice) { notice = nil }
            retryDelay = 2
            nextAutomaticSync = Date().addingTimeInterval(4)
            removeTombstoneAudio()
            await refreshNotifications()
        } catch is SpaceDeactivatedError {
            return
        } catch let failure as ServerFailure {
            guard isActiveSpace, !diskWriteRevoked else { return }
            let message = SecretRedaction.sanitize(failure.message, secrets: [api.token])
            if failure.status == 401 {
                authBlocked = true
                if expectedAccountId == nil {
                    connectMode = .selfHosted
                    syncStatus = "\(message) 请重新配对，本机资料和队列已保留。"
                } else {
                    connectMode = .email
                    syncStatus = "\(message) 请重新登录，本机资料和队列已保留。"
                }
            } else {
                syncStatus = "\(message) 本机资料和队列已保留。"
                nextAutomaticSync = (failure.isAutoRetryable || (failure.status == 429 && (failure.code == "rate_limited" || failure.code.isEmpty)))
                    ? Date().addingTimeInterval(failure.retryAfter ?? retryDelay + Double.random(in: 0...0.5))
                    : .distantFuture
                retryDelay = min(300, retryDelay * 2)
            }
        } catch {
            guard isActiveSpace, !diskWriteRevoked else { return }
            let safeError = SecretRedaction.sanitize(error.localizedDescription, secrets: [credentials?.token])
            syncStatus = "同步中断。\(safeError) 本机资料和队列已保留。"
            nextAutomaticSync = Date().addingTimeInterval(retryDelay + Double.random(in: 0...0.5))
            retryDelay = min(300, retryDelay * 2)
        }
    }

    private func isEligibleForPush(_ intent: Intent) -> Bool {
        let blocked = library.failedIntents.contains {
            $0.entryId == intent.entryId && $0.action == .upsert && $0.previous == nil
        }
        return !blocked && !waitsForResolution(intent)
    }

    /// 记录冲突还没选版本时，本条的记录修改、分析和提醒先不发，选服务器版本时才撤得回。
    /// 书签、已读、待办状态和删除照常发送。
    private func waitsForResolution(_ intent: Intent) -> Bool {
        guard isRecordConflict(intent.entryId), intent.entry?.deleted != true else { return false }
        if intent.action == .analyze { return true }
        if let fields = recordFields(intent) { return !Self.isFlagsOnly(fields) }
        guard intent.action == .upsert, let path = (intent.wire ?? (try? wire(for: intent)))?.path else { return false }
        // 服务器还不认为它是待办时（改类型的请求也在等），状态请求会被拒绝
        if path.hasSuffix("/task-status") {
            return library.remoteEntries.first { $0.id == intent.entryId }?.kind != .task
        }
        return path.contains("/reminder")
    }

    func isRecordConflict(_ id: UUID) -> Bool {
        guard let draft = library.conflicts[id.wire] else { return false }
        if library.conflictPatches?[id.wire] != nil { return true }
        guard let server = library.entries.first(where: { $0.id == id }) else { return false }
        return !Self.isReminderDraft(draft, server: server)
    }

    private func pull(_ api: API) async throws {
        var hasMore = true
        var reset = false
        var orphaned: [JSON] = []
        while hasMore && isActiveSpace && !diskWriteRevoked {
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
        db.conflictPatches?[id.wire] = nil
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
            let sent = db.intents.first { $0.id == intent.id }?.wire ?? intent.wire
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
            if !reminderRequest, let sent, Self.recordFields(sent, of: intent.entryId) != nil {
                if db.conflictPatches == nil { db.conflictPatches = [:] }
                db.conflictPatches?[intent.entryId.wire] = sent
            }
        }
        if saved { notice = error.message }
        return saved
    }

    func holdFailed(_ intent: Intent, error: String, code: String? = nil) -> Bool {
        transaction { db in
            var held = db.intents.first { $0.id == intent.id } ?? intent
            held.error = error
            held.errorCode = code
            db.intents.removeAll { $0.id == intent.id }
            db.failedIntents.append(held)
            if let message = intent.message, let row = db.entries.firstIndex(where: { $0.id == intent.entryId }),
               let index = db.entries[row].messages.firstIndex(where: { $0.id == message.id }) {
                db.entries[row].messages[index].status = "failed"
                db.entries[row].messages[index].error = error
                db.entries[row].messages[index].errorCode = code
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
            var intent = db.failedIntents.remove(at: index)
            intent.error = nil
            intent.errorCode = nil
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
        guard let conflict = library.conflicts[id.wire], let current = entries.first(where: { $0.id == id }) else { return }
        if isRecordConflict(id) {
            if useLocal { keepRecordEdits(current) } else { discardRecordEdits(current) }
        } else if useLocal {
            redoReminder(conflict, on: current)
        } else {
            transaction { $0.conflicts.removeValue(forKey: id.wire) }
        }
    }

    // MARK: 记录冲突

    private static func isFlagsOnly(_ fields: JSON) -> Bool { Set(fields.keys).isSubset(of: ["bookmarked", "read"]) }

    /// 记录修改请求改了哪些字段（不含 base_version）；别的请求返回 nil。
    private static func recordFields(_ wire: WireRequest, of id: UUID) -> JSON? {
        guard wire.method == "PATCH", wire.path == "/items/\(id.wire)", let body = wire.body,
              var fields = (try? JSONSerialization.jsonObject(with: body)) as? JSON else { return nil }
        fields["base_version"] = nil
        return fields
    }

    private func recordFields(_ intent: Intent) -> JSON? {
        guard intent.action == .upsert, intent.previous != nil,
              let wire = intent.wire ?? (try? wire(for: intent)) else { return nil }
        return Self.recordFields(wire, of: intent.entryId)
    }

    private func pendingRecordEdits(_ id: UUID) -> [(intent: Intent, fields: JSON)] {
        library.intents.filter { $0.entryId == id }.compactMap { intent in
            recordFields(intent).map { (intent, $0) }
        }
    }

    private static func overlay(_ fields: JSON, on entry: inout Entry) {
        if let kind = fields.string("type").flatMap(Kind.init(rawValue:)) {
            entry.kind = kind
            entry.autoKind = false
            if kind != .task { entry.reminder = nil }
        }
        if let title = fields.string("title") { entry.title = title }
        if let body = fields.string("body_text") { entry.bodyText = body }
        if let archived = fields["archived"] as? Bool { entry.archived = archived }
        if let bookmarked = fields["bookmarked"] as? Bool { entry.bookmarked = bookmarked }
        if let read = fields["read"] as? Bool { entry.read = read }
    }

    /// 服务器上已知的最新记录字段，不叠加本机待传的修改。
    private func serverCopy(_ current: Entry) -> Entry {
        library.remoteEntries.first { $0.id == current.id } ?? current
    }

    private func rejectedFields(_ id: UUID, server: Entry) -> JSON {
        if let sent = library.conflictPatches?[id.wire], let fields = Self.recordFields(sent, of: id) { return fields }
        // 旧版本的副本没记请求，只认卡片上写明的类型和归档
        guard let draft = library.conflicts[id.wire] else { return [:] }
        var fields: JSON = [:]
        if draft.kind != server.kind { fields["type"] = draft.kind.rawValue }
        if draft.archived != server.archived { fields["archived"] = draft.archived }
        return fields
    }

    /// 同一字段只保留本机最后一次编辑。`rejected` 是被拒绝那次仍需重发的部分，`pending` 是排在后面的记录修改。
    private func keptEdits(_ id: UUID, server: Entry) -> (rejected: JSON, pending: [(intent: Intent, fields: JSON)]) {
        var covered: Set<String> = []
        var pending: [(intent: Intent, fields: JSON)] = []
        for edit in pendingRecordEdits(id).reversed() {
            let survivors = edit.fields.filter { !covered.contains($0.key) }
            covered.formUnion(edit.fields.keys)
            // 单独的书签、已读按自己的顺序原样发送
            if !Self.isFlagsOnly(edit.fields) { pending.append((edit.intent, survivors)) }
        }
        return (rejectedFields(id, server: server).filter { !covered.contains($0.key) }, pending.reversed())
    }

    /// 冲突卡片的两边。`local` 是重做本机修改后的样子。
    func conflictSides(_ current: Entry) -> (local: Entry, server: Entry) {
        let server = serverCopy(current)
        let kept = keptEdits(current.id, server: server)
        var local = server
        Self.overlay(kept.rejected, on: &local)
        for edit in kept.pending { Self.overlay(edit.fields, on: &local) }
        return (local, server)
    }

    /// 每项修改留在原来的队列位置，改成基于最新服务器版本的请求，并换新的操作 ID。
    private func keepRecordEdits(_ current: Entry) {
        let id = current.id
        let server = serverCopy(current)
        let kept = keptEdits(id, server: server)
        func request(_ fields: JSON) throws -> Intent? {
            guard !fields.isEmpty else { return nil }
            var previous = server
            previous.reminder = current.reminder
            var edited = previous
            Self.overlay(fields, on: &edited)
            var body = fields
            body["base_version"] = server.version
            return Intent(action: .upsert, entryId: id, entry: edited, previous: previous,
                          wire: try API.wire("PATCH", "/items/\(id.wire)", body))
        }
        do {
            let first = try request(kept.rejected)
            let later = try kept.pending.map { (old: $0.intent.id, new: try request($0.fields)) }
            var shown = current
            Self.overlay(kept.rejected, on: &shown)
            for edit in kept.pending { Self.overlay(edit.fields, on: &shown) }
            if shown.kind == .task, shown.reminder == nil {
                shown.reminder = library.conflicts[id.wire]?.reminder ?? Reminder()
            }
            transaction { db in
                db.conflicts.removeValue(forKey: id.wire)
                db.conflictPatches?[id.wire] = nil
                for edit in later {
                    guard let index = db.intents.firstIndex(where: { $0.id == edit.old }) else { continue }
                    if let new = edit.new { db.intents[index] = new } else { db.intents.remove(at: index) }
                }
                if let first {
                    db.intents.insert(first, at: db.intents.firstIndex { $0.entryId == id } ?? db.intents.endIndex)
                }
                if let row = db.entries.firstIndex(where: { $0.id == id }) { db.entries[row] = shown }
            }
        } catch { notice = "保存失败。\(error.localizedDescription)" }
    }

    /// 放弃被拒绝的修改和排在后面的记录修改；提醒、书签和已读照常发送。
    private func discardRecordEdits(_ current: Entry) {
        let id = current.id
        let server = serverCopy(current)
        let edits = pendingRecordEdits(id)
        let dropped = edits.filter { !Self.isFlagsOnly($0.fields) }
        var keys = Set(rejectedFields(id, server: server).keys)
        for edit in dropped { keys.formUnion(edit.fields.keys) }
        for edit in edits where Self.isFlagsOnly(edit.fields) { keys.subtract(edit.fields.keys) }
        var removed = Set(dropped.map(\.intent.id))
        var restored = current
        if keys.contains("type") {
            restored.kind = server.kind
            restored.reminder = server.kind == .task ? current.reminder ?? server.reminder : nil
            // 改类型时顺带排的提炼一起撤掉；用户点名要的思考方式保留
            removed.formUnion(library.intents.filter {
                $0.entryId == id && $0.action == .analyze && ($0.skill ?? .general) == .general
            }.map(\.id))
            restored.processingPending = server.processingPending
            // 排队中的提醒仍会发送，并让它重新成为待办
            if let reminder = library.intents.last(where: {
                $0.entryId == id && !removed.contains($0.id) && Self.reminderChange($0)
            })?.entry?.reminder {
                restored.kind = .task
                restored.reminder = reminder
            }
        }
        if keys.contains("title") { restored.title = server.title }
        if keys.contains("body_text") { restored.bodyText = server.bodyText }
        if keys.contains("archived") { restored.archived = server.archived }
        if keys.contains("bookmarked") { restored.bookmarked = server.bookmarked }
        if keys.contains("read") { restored.read = server.read }
        transaction { db in
            db.conflicts.removeValue(forKey: id.wire)
            db.conflictPatches?[id.wire] = nil
            db.intents.removeAll { removed.contains($0.id) }
            if let row = db.entries.firstIndex(where: { $0.id == id }) { db.entries[row] = restored }
        }
    }

    /// 按服务器现值重新排队本机草稿。已结束的事项只有在用户点了“重新打开”后才会先提交打开。
    private func redoReminder(_ draft: Entry, on server: Entry) {
        func dismiss(_ db: inout Library) { db.conflicts.removeValue(forKey: server.id.wire) }
        guard Self.reminderDraftSummary(draft, server: server).redo != nil, let wanted = draft.reminder else {
            transaction { dismiss(&$0) }
            return
        }
        let item = "/items/\(server.id.wire)"
        let version = server.reminder?.version ?? wanted.version ?? 0
        var requests: [(String, String, JSON?)] = []
        switch wanted.status {
        case .scheduled:
            guard let date = wanted.date else {
                transaction { dismiss(&$0) }
                return
            }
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
        guard let wires = try? requests.map({ try API.wire($0.0, $0.1, $0.2) }) else { return }
        transaction { db in
            guard let row = db.entries.firstIndex(where: { $0.id == server.id }) else { return }
            db.entries[row] = edited
            db.intents += wires.map { Intent(action: .upsert, entryId: server.id, entry: edited, previous: server, wire: $0) }
            dismiss(&db)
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
                if let ctx = entry.captureContextItemId { fields["capture_context_item_id"] = ctx.wire }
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
                guard isActiveSpace, !diskWriteRevoked else { throw SpaceDeactivatedError() }
                try await upload(id, url: audioURL(id), through: api)
            }
            for att in intent.entry?.attachments ?? [] where att.id != intent.entry?.audioId {
                guard isActiveSpace, !diskWriteRevoked else { throw SpaceDeactivatedError() }
                try await upload(att.id, url: attachmentURL(att.id), through: api)
            }
        }
        if intent.action == .reply, let atts = intent.message?.attachments {
            for att in atts {
                guard isActiveSpace, !diskWriteRevoked else { throw SpaceDeactivatedError() }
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
            if wire.path.hasPrefix("/voice-proposals/") {
                let propJson = response.object("proposal").isEmpty ? response : response.object("proposal")
                if var updated = WireMapping.voiceProposal(propJson),
                   let idx = db.entries.firstIndex(where: { $0.id == intent.entryId }) {
                    updated.localPendingAction = nil
                    var props = db.entries[idx].voiceProposals ?? []
                    if let pidx = props.firstIndex(where: { $0.id == updated.id }) {
                        props[pidx] = updated
                    } else {
                        props.append(updated)
                    }
                    db.entries[idx].voiceProposals = props
                }
                let targetJson = response.object("target")
                if !targetJson.isEmpty { Self.merge(targetJson, into: &db) }
                return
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
            guard isActiveSpace, !diskWriteRevoked else { throw SpaceDeactivatedError() }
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
