import Foundation

actor InboxSyncService: PairingSync, InboxAssistant {
    private struct Candidate {
        let preview: PairingPreview
        let code: String
        let expiresAt: Date
    }

    let store: SQLiteInboxStore
    private let credential: any SyncCredentials
    private let transport: any SyncTransport
    private let allowLoopback: Bool
    private let account: UUID?  // nil in the default space
    private var candidate: Candidate?
    private var busy = false
    private var block: SyncBlock?
    private var server: RemoteCapability?  // last answer, used to explain held attachments
    // The notification service can take minutes to answer, so its work never holds up pairing or sync.
    private var reminderWork: Task<Void, Never>?
    private var reminderWorkWanted = false
    private var unverified = Set<UUID>()  // operations whose last upload failed verification
    private var withdrawn = Set<UUID>()   // sent with processing, unfinished when processing was withdrawn
    private var downloads: [UUID: Task<URL, any Error>] = [:]
    private static let downloadChunk: Int64 = 4 * 1024 * 1024
    private static let maximumChunk = 8 * 1024 * 1024
    private enum Upload { case done, withdrawn, unverified }

    init(store: SQLiteInboxStore, credential: any SyncCredentials, transport: any SyncTransport, allowLoopback: Bool = false) {
        self.store = store
        if case .account(let id) = store.space { account = id } else { account = nil }
        self.credential = credential
        self.transport = transport
        self.allowLoopback = allowLoopback
    }

    func previewPairing(address: String, code: String) async throws -> PairingPreview {
        let address = try normalized(address)
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (4...32).contains(code.count), code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            throw SyncFailure.invalidCode
        }
        let wire = SyncWire(transport: transport, address: address)
        let health: RemoteHealth = try await wire.call(.init("GET", "/health"))
        let state = try await store.syncMetadata()
        if let connection = state.connection, connection.serverID != health.serverId { throw SyncFailure.differentLibrary }
        let preview = PairingPreview(id: UUID(), address: address, serverID: health.serverId,
                                     platform: state.connection?.platform ?? (health.supportedPlatforms?.contains("ios") == true ? "ios" : "other"),
                                     waitingCount: try await store.queuedIntents().count)
        candidate = Candidate(preview: preview, code: code, expiresAt: Date().addingTimeInterval(600))
        return preview
    }

    func previewPairing(uri: URL) async throws -> PairingPreview {
        guard let parts = URLComponents(url: uri, resolvingAgainstBaseURL: false),
              parts.scheme == "shiye", parts.host == "pair", parts.user == nil, parts.password == nil,
              parts.path.isEmpty, parts.fragment == nil, let query = parts.queryItems,
              query.filter({ $0.name == "base_url" }).count == 1, query.filter({ $0.name == "code" }).count == 1,
              let address = query.first(where: { $0.name == "base_url" })?.value,
              let code = query.first(where: { $0.name == "code" })?.value else { throw SyncFailure.invalidAddress }
        return try await previewPairing(address: address, code: code)
    }

    func confirmPairing(_ preview: PairingPreview, deviceName: String, enableReminders: Bool) async throws -> SyncStatus {
        guard !busy else { throw SyncFailure.busy }
        busy = true
        defer { busy = false }
        guard let candidate, candidate.preview == preview, candidate.expiresAt > Date() else { throw SyncFailure.expiredPreview }
        var state = try await store.syncMetadata()
        if let connection = state.connection, connection.serverID != preview.serverID { throw SyncFailure.differentLibrary }
        var wire = SyncWire(transport: transport, address: preview.address, server: preview.serverID)
        let health = try await verify(wire, id: preview.serverID)
        let name = String(deviceName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        var fields: [String: Any] = [
            "code": candidate.code, "device_id": state.deviceID.uuidString, "device_name": name.isEmpty ? "iPhone" : name,
            "platform": preview.platform, "app_version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1",
            "timezone": TimeZone.current.identifier
        ]
        if health.supportedPlatforms != nil { fields["expected_server_id"] = preview.serverID.uuidString }
        // A multi-user server is only ever claimed from inside that account's own space.
        if health.login == .email {
            guard account != nil else { throw AccountError.useEmailLogin }
            fields["account_isolation"] = true
        }
        let claim: RemoteClaim = try await wire.call(.init("POST", "/pairing/claim", fields))
        guard claim.serverId == preview.serverID, claim.device.id == state.deviceID, claim.device.platform == preview.platform,
              !claim.token.isEmpty else { throw SyncFailure.differentLibrary }
        if let account, claim.accountId.flatMap(UUID.init(uuidString:)) != account { throw AccountError.accountMismatch }
        state.connection = SyncConnection(address: preview.address, serverID: claim.serverId, deviceID: state.deviceID,
                                          platform: claim.device.platform, enablesReminders: enableReminders)
        state.paired = false
        state.authorization = .awaitingDecision
        state.permission = nil
        state.withdrawProcessing()
        try await store.saveSyncMetadata(state)
        try credential.save(claim.token, server: claim.serverId, device: state.deviceID)
        wire.token = claim.token
        _ = try await verify(wire, id: preview.serverID)
        if claim.device.isPrimaryReminder != enableReminders {
            let device: RemoteDevice = try await wire.call(.init("PATCH", "/devices/me", ["is_primary_reminder": enableReminders]))
            guard device.id == state.deviceID, device.isPrimaryReminder == enableReminders else { throw SyncFailure.invalidResponse }
        }
        state.paired = true
        try await store.saveSyncMetadata(state)
        self.candidate = nil
        let capabilities: RemoteCapability? = try? await wire.call(.init("GET", "/capabilities"))
        server = capabilities
        block = capabilities?.processingPolicy == "storage_only_v1" ? nil : .unsupportedProtection
        scheduleReminderWork()
        return try await status()
    }

    func status() async throws -> SyncStatus {
        let state = try await store.syncMetadata()
        let reason: SyncBlock?
        if !state.paired { reason = .needsPairing }
        else if state.authorization == .declined { reason = .declined }
        else if state.authorization != .allowStorageOnly { reason = .needsApproval }
        else { reason = block }
        var result = SyncStatus(connection: state.connection, authorization: state.authorization, block: reason,
                                lastSyncedAt: state.lastSyncedAt)
        result.processingOffer = state.paired ? server?.offer : nil
        result.processingAllowed = state.paired && state.processingConsent != nil
        result.processingChanged = state.consentChanged == true
        for item in try await store.queuedIntents() {
            if let issue = item.issue, issue.isConflict {
                let target = issue.remoteID ?? item.itemID
                let remote = try await store.syncRemoteItem(target)
                let changes = item.payload.changes
                let field = issue.deleted ? "body_text" : changes?.note != nil ? "note" : changes?.title != nil ? "title" : "body_text"
                let mine = field == "note" ? changes?.note : field == "title" ? changes?.title : nil
                var conflict = SyncConflict(id: item.id, itemID: target,
                                            localText: mine ?? issue.localText ?? item.payload.item.text,
                                            serverText: remote.map { Self.words($0, field) }, serverDeleted: issue.deleted,
                                            serverVersion: remote?.version, reminderVersion: remote?.task?.reminder?.version,
                                            field: field, typed: issue.typed)
                if issue.deleted {
                    let files = try await store.deletedFiles(item)
                    conflict.files = files.record
                    conflict.missingFiles = files.missing
                    conflict.typedFiles = files.message + files.typed
                }
                result.conflicts.append(conflict)
            }
            let unreadable = Self.uploads(item) && item.payload.item.attachments?.contains(where: {
                (try? store.mediaFiles.checkFile($0)) == nil
            }) == true
            var held = unreadable ? CaptureMediaError.missing.errorDescription : Self.held(item, by: server)
            if held == nil, state.processingConsent == nil {
                if withdrawn.contains(item.id) { held = "处理授权已停用，这条记录的剩余内容留在本机。" }
                else if item.intent == "transcribe" { held = "重新转写需要先允许处理。" }
                else if ["reprocess", "manual", "message", "skill", "retry", "ask"].contains(item.intent) {
                    held = "需要先允许处理。"
                }
                else if item.intent == "edit" || item.payload.changes?.hasText == true,
                        try await store.syncRemoteItem(item.itemID)?.storageOnly == false {
                    held = "这条记录会被服务器处理，只存着时修改留在本机。"
                }
            }
            if held == nil, unverified.contains(item.id) { held = "附件上传后校验未通过，下次同步时重试。" }
            result.pending.append(.init(id: item.id, itemID: item.itemID, intent: item.intent,
                                        state: item.issue?.isConflict == true ? .conflict
                                        : item.issue?.message.map { .rejected($0) } ?? reason.map { .blocked($0) }
                                        ?? held.map { .rejected($0) } ?? .queued,
                                        canRetry: item.issue?.code != nil))
        }
        return result
    }

    func setAuthorization(_ choice: SyncAuthorization) async throws -> SyncStatus {
        try await store.updateSyncMetadata { state in
            if state.paired {
                state.authorization = choice
                state.withdrawProcessing()
            }
        }
        return try await status()
    }

    func allowProcessing(_ offer: ProcessingOffer) async throws -> SyncStatus {
        let state = try await store.syncMetadata()
        guard state.paired, let connection = state.connection else { throw SyncFailure.http(401, "not_paired", nil, []) }
        let wire = try await connectedWire(connection)
        let capabilities: RemoteCapability = try await wire.call(.init("GET", "/capabilities"))
        server = capabilities
        guard let scope = capabilities.processingScope else { throw ProcessingConsentError.unavailable }
        guard scope == offer.scope else { throw ProcessingConsentError.changed }
        try await store.updateSyncMetadata { state in
            guard state.paired else { return }
            state.authorization = .allowStorageOnly
            state.consent = scope
            state.consentChanged = nil
        }
        block = nil
        return try await status()
    }

    func allowProcessing(itemID: UUID) async throws -> SyncStatus {
        guard !busy else { throw SyncFailure.busy }
        busy = true
        defer { busy = false }
        let state = try await store.syncMetadata()
        guard state.paired, let scope = state.processingConsent, let connection = state.connection else {
            throw ProcessingConsentError.required
        }
        let target = try await store.syncTarget(itemID)
        if let capture = try await store.queuedIntents(itemID: target).first(where: { $0.intent == "capture" }) {
            guard try await store.consentUnsent(capture, scope: scope) else { throw SyncFailure.busy }
            return try await status()
        }
        let wire = try await connectedWire(connection)
        let capabilities: RemoteCapability = try await wire.call(.init("GET", "/capabilities"))
        server = capabilities
        guard try await confirmScope(capabilities) else { throw ProcessingConsentError.changed }
        var request = try SyncRequest("POST", "/items/" + target.uuidString.lowercased() + "/processing-consent",
                                      ["processing_scope": scope])
        request.agreed = scope
        do {
            let item: RemoteItem = try await wire.call(request)
            try await store.adoptRemote(item)
        } catch SyncFailure.http(_, "processing_scope_changed", _, _) {
            try await revokeChangedConsent()
            throw ProcessingConsentError.changed
        }
        return try await status()
    }

    /// Stops all uploads once the server would process differently from what was agreed.
    private func confirmScope(_ capabilities: RemoteCapability) async throws -> Bool {
        guard let agreed = try await store.syncMetadata().consent, capabilities.processingScope != agreed else { return true }
        try await revokeChangedConsent()
        return false
    }

    private func revokeChangedConsent() async throws {
        try await store.updateSyncMetadata {
            $0.authorization = .awaitingDecision
            $0.consent = nil
            $0.consentChanged = true
        }
    }

    func syncNow() async throws -> SyncStatus {
        if busy { return try await status() }
        busy = true
        defer { busy = false }
        block = nil
        let state = try await store.syncMetadata()
        guard state.paired, let connection = state.connection else { return try await status() }
        guard state.authorization == .allowStorageOnly else {
            // Nothing of the user's is sent; this only reads what a consent request has to show.
            if state.authorization == .awaitingDecision, let wire = try? await connectedWire(connection),
               let capabilities: RemoteCapability = try? await wire.call(.init("GET", "/capabilities")) {
                server = capabilities
            }
            return try await status()
        }
        do {
            let wire = try await connectedWire(connection)
            let capabilities: RemoteCapability = try await wire.call(.init("GET", "/capabilities"))
            let capable = capabilities.processingPolicy == "storage_only_v1"
            server = capabilities
            guard try await confirmScope(capabilities) else { return try await status() }
            if capable && !state.rebuilding {
                try await push(wire)
            } else if !capable { block = .unsupportedProtection }
            try await pull(wire)
            if capable, state.rebuilding { try await push(wire); try await pull(wire) }
            if capable {
                try await store.updateSyncMetadata {
                    if $0.authorization == .allowStorageOnly { $0.lastSyncedAt = Date() }
                }
                scheduleReminderWork()
            }
        } catch SyncFailure.http(401, _, _, _) {
            try await requirePairing()
        } catch SyncFailure.credentials {
            throw SyncFailure.credentials
        } catch SyncFailure.differentLibrary {
            block = .differentLibrary
        } catch SyncFailure.http(_, "different_library", _, _) {
            block = .differentLibrary
        } catch is URLError {
            block = .offline
        } catch {
            block = .serverUnavailable
        }
        return try await status()
    }

    func retryPending(_ id: UUID) async throws -> SyncStatus {
        guard !busy else { throw SyncFailure.busy }
        guard try await store.queuedIntents().contains(where: { $0.id == id && $0.issue?.code != nil }) else {
            return try await status()
        }
        try await store.clearSyncIssue(id)
        return try await syncNow()
    }

    // Independent of `busy`: playing a recording does not wait for a sync pass.
    func attachmentFile(_ attachment: InboxAttachment) async throws -> URL {
        if let running = downloads[attachment.id] { return try await running.value }
        let task = Task { () async throws -> URL in
            do { return try await store.localMediaFile(attachment) } catch {
                var awaiting = try await store.recordAwaiting(attachment)
                if awaiting == nil { awaiting = try await store.conversationAwaiting(attachment) }
                guard let item = awaiting else { throw error }
                return try await download(attachment, for: item)
            }
        }
        downloads[attachment.id] = task
        defer { downloads[attachment.id] = nil }
        return try await task.value
    }

    private func download(_ attachment: InboxAttachment, for item: UUID) async throws -> URL {
        guard attachment.byteCount <= MediaFiles.maximum else { throw CaptureMediaError.tooLarge }
        let state = try await store.syncMetadata()
        // Fetching sends nothing of the user's, so it only needs a pairing they have not declined.
        guard state.paired, state.authorization != .declined, let connection = state.connection else {
            throw SyncFailure.http(401, "not_paired", nil, [])
        }
        let files = store.mediaFiles
        let part = files.partial(attachment.id)
        try files.createDirectory(files.downloads)
        if !FileManager.default.fileExists(atPath: part.path),
           !FileManager.default.createFile(atPath: part.path, contents: nil,
                                           attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) {
            throw CaptureMediaError.missing
        }
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        var offset = Int64(try handle.seekToEnd())
        if offset > attachment.byteCount {
            try handle.truncate(atOffset: 0)
            offset = 0
        }
        do {
            let wire = try await connectedWire(connection)
            while offset < attachment.byteCount {
                let wanted = min(Self.downloadChunk, attachment.byteCount - offset)
                let data = try await wire.content(of: attachment.id, from: offset, length: wanted)
                // More than asked for is only usable when it is the whole file from the start.
                guard !data.isEmpty, Int64(data.count) <= wanted || (offset == 0 && Int64(data.count) == attachment.byteCount) else {
                    throw SyncFailure.invalidResponse
                }
                try handle.write(contentsOf: data)
                offset += Int64(data.count)
            }
        } catch SyncFailure.http(401, let code, _, _) {
            try await requirePairing()
            throw SyncFailure.http(401, code, nil, [])
        } catch SyncFailure.http(let status, _, _, _) where status == 404 || status == 410 {
            throw CaptureMediaError.missing
        }
        try handle.synchronize()
        let verified: CaptureRecovery
        do {
            verified = try files.stage(part, id: attachment.id, kind: attachment.kind, filename: attachment.filename,
                                       mimeType: attachment.mimeType, expected: attachment)
        } catch CaptureMediaError.changed {
            try? FileManager.default.removeItem(at: part)  // wrong bytes are never kept or resumed
            throw CaptureMediaError.changed
        }
        try? FileManager.default.removeItem(at: part)
        do { try await store.adoptDownload(verified, for: item) } catch {
            try? files.remove(attachment.id)
            throw error
        }
        return try await store.localMediaFile(attachment)
    }

    func dismissReminderSuggestion(itemID: UUID) async throws {
        let target = try await store.syncTarget(itemID)
        try await choose("dismiss", on: target,
                         .init("POST", "/items/" + target.uuidString.lowercased() + "/task-candidate/dismiss", [:]))
    }

    func retryTranscription(itemID: UUID) async throws {
        let target = try await store.syncTarget(itemID)
        guard let remote = try await store.syncRemoteItem(target) else { throw InboxActionError.unsynced }
        // Transcribing sends the recording out, which stored-only records never allow.
        guard !remote.storageOnly, let scope = try await store.syncMetadata().processingConsent else {
            throw ProcessingConsentError.required
        }
        var request = try SyncRequest("POST", "/items/" + target.uuidString.lowercased() + "/reprocess", ["stage": "transcribe"])
        request.agreed = scope
        try await choose("transcribe", on: target, request)
    }

    func selectVoiceTarget(_ proposal: InboxVoiceProposal, target: UUID) async throws {
        try await choose("proposal", on: proposal.sourceItemID, .init("POST", Self.path(proposal) + "/select-target", [
            "target_item_id": target.uuidString, "expected_proposal_revision": proposal.revision
        ]))
    }

    func applyVoiceProposal(_ proposal: InboxVoiceProposal, remindAt: Date?) async throws {
        guard let target = proposal.targetID, let version = proposal.targetVersion else { throw InboxActionError.changed }
        if let remindAt, remindAt <= store.now() { throw InboxActionError.timePassed }
        // Exactly what was previewed; the server refuses once any of it has moved.
        var fields: [String: Any] = [
            "target_item_id": target.uuidString, "proposal_revision": proposal.revision,
            "source_revision": proposal.sourceRevision, "base_target_version": version,
            "base_reminder_version": proposal.reminderVersion ?? 0
        ]
        if let remindAt {
            fields["remind_at"] = SyncWire.date(remindAt)
            fields["timezone"] = TimeZone.current.identifier
        }
        try await choose("proposal", on: proposal.sourceItemID, .init("POST", Self.path(proposal) + "/apply", fields))
    }

    func rejectVoiceProposal(_ proposal: InboxVoiceProposal) async throws {
        try await choose("proposal", on: proposal.sourceItemID, .init("POST", Self.path(proposal) + "/reject", [:]))
    }

    private static func path(_ proposal: InboxVoiceProposal) -> String {
        "/voice-proposals/" + proposal.id.uuidString.lowercased()
    }

    func choose(_ intent: String, on itemID: UUID, _ request: SyncRequest) async throws {
        let state = try await store.syncMetadata()
        guard state.paired, state.authorization == .allowStorageOnly else { throw InboxActionError.notSyncing }
        try await store.queueAction(intent, itemID: itemID, request: request)
        _ = try? await syncNow()  // offline or busy: it stays queued and goes with a later pass
    }

    private static func notice(for code: String) -> String {
        switch code {
        case "version_conflict": return InboxActionError.changed.errorDescription!
        case "time_passed": return InboxActionError.timePassed.errorDescription!
        case "capability_unavailable": return "服务器未配置语音转写。"
        case "processing_blocked": return "这条记录只存着，不会处理。"
        default: return ServiceErrorCode.message(for: code) ?? "这项操作已经不能执行，请按当前内容重新决定。"
        }
    }

    func invite() async throws -> PairingInvitation {
        let state = try await store.syncMetadata()
        guard !busy else { throw SyncFailure.busy }
        guard state.paired, let connection = state.connection else { throw SyncFailure.invalidCode }
        let wire = try await connectedWire(connection)
        let value: RemoteInvitation = try await wire.call(.init("POST", "/pairing/codes"))
        return PairingInvitation(code: value.code, uri: value.pairingUri, expiresAt: value.expiresAt)
    }

    func resolve(_ conflict: SyncConflict, choosing choice: SyncConflictChoice) async throws -> SyncStatus {
        guard !busy else { throw SyncFailure.busy }
        busy = true
        defer { busy = false }
        guard let intent = try await store.queuedIntents().first(where: { $0.id == conflict.id }), let issue = intent.issue,
              issue.remoteID == conflict.itemID,
              try await status().conflicts.contains(conflict) else { throw StoreError.stale }
        if issue.deleted {
            let text: String?
            switch choice {
            case .keepServer: text = nil
            case .keepLocal: text = conflict.localText
            case let .merge(value): text = value
            }
            try await store.discardConflict(intent, preserving: text)
            return try await status()
        }
        let state = try await store.syncMetadata()
        guard state.paired, state.authorization == .allowStorageOnly, let connection = state.connection else {
            return try await status()
        }
        let wire = try await connectedWire(connection)
        let capabilities: RemoteCapability = try await wire.call(.init("GET", "/capabilities"))
        server = capabilities
        guard capabilities.processingPolicy == "storage_only_v1" else {
            block = .unsupportedProtection
            return try await status()
        }
        guard try await confirmScope(capabilities) else { return try await status() }
        let path = "/items/" + conflict.itemID.uuidString.lowercased()
        let latest: RemoteItem = try await wire.call(.init("GET", path))
        let viewed = try await store.syncRemoteItem(conflict.itemID)
        guard latest.version == viewed?.version, Self.words(latest, conflict.field) == conflict.serverText,
              latest.task?.reminder?.version == viewed?.task?.reminder?.version else {
            try await store.rejectSync(intent, issue, remote: latest)
            throw StoreError.stale
        }
        if try await store.syncMetadata().authorization != .allowStorageOnly { return try await status() }
        if let id = issue.conflictID {
            var fields: [String: Any] = ["base_version": latest.version]
            var agreed: String?
            switch choice {
            case .keepServer: fields["choice"] = "keep_current"
            case .keepLocal: fields["choice"] = "use_copy"
            case let .merge(text):
                if !latest.storageOnly {
                    guard let scope = try await store.syncMetadata().processingConsent else { throw ProcessingConsentError.required }
                    agreed = scope
                }
                fields["choice"] = "merged"
                fields["text"] = text
            }
            var request = try SyncRequest("POST", path + "/conflicts/" + id.uuidString.lowercased() + "/resolve", fields)
            request.agreed = agreed
            try await store.queueConflictResolution(intent, request: request)
            try await push(wire)
        } else if case .keepServer = choice {
            try await store.acknowledge(intent, item: latest)
        } else if intent.intent == "patch", conflict.field != "body_text" {
            // A title has no server-side copy to resolve: send the chosen words again on the latest version.
            var text = conflict.localText
            if case let .merge(value) = choice { text = value }
            var agreed: String?
            if !latest.storageOnly {
                guard let scope = try await store.syncMetadata().processingConsent else { throw ProcessingConsentError.required }
                agreed = scope
            }
            var request = try SyncRequest("PATCH", path, ["base_version": latest.version, conflict.field: text])
            request.agreed = agreed
            try await store.queueConflictResolution(intent, request: request)
            try await push(wire)
        } else if intent.intent == "reschedule", case .keepLocal = choice {
            guard let request = try reminderRequest(intent, item: latest, key: UUID()) else {
                try await store.acknowledge(intent, item: latest)
                return try await status()
            }
            try await store.queueConflictResolution(intent, request: request)
            try await push(wire)
        } else { throw StoreError.stale }
        return try await status()
    }

    private static func words(_ item: RemoteItem, _ field: String) -> String {
        field == "note" ? item.note ?? "" : field == "title" ? item.title ?? "" : item.bodyText
    }

    private func normalized(_ raw: String) throws -> URL {
        try SyncWire.address(raw, allowLoopback: allowLoopback)
    }

    private func verify(_ wire: SyncWire, id: UUID) async throws -> RemoteHealth {
        let anonymous = SyncWire(transport: wire.transport, address: wire.address)
        let health: RemoteHealth = try await anonymous.call(.init("GET", "/health"))
        guard health.serverId == id else { throw SyncFailure.differentLibrary }
        return health
    }

    func connectedWire(_ connection: SyncConnection) async throws -> SyncWire {
        var wire = SyncWire(transport: transport, address: connection.address, server: connection.serverID)
        _ = try await verify(wire, id: connection.serverID)
        guard let token = try credential.read(server: connection.serverID, device: connection.deviceID) else {
            throw SyncFailure.http(401, "credentials_missing", nil, [])
        }
        wire.token = token
        return wire
    }

    func requirePairing() async throws {
        try await store.updateSyncMetadata {
            $0.paired = false
            $0.authorization = .awaitingDecision
            $0.withdrawProcessing()
        }
    }

    private func request(_ intent: QueuedIntent, target: UUID, current item: RemoteItem?, consent: String?) throws -> SyncRequest? {
        let path = "/items/" + target.uuidString.lowercased()
        let row = intent.payload.item
        switch intent.intent {
        case "capture":
            var fields: [String: Any] = [
                "id": row.id.uuidString, "text": row.text, "captured_at": SyncWire.date(row.createdAt),
                "timezone": intent.payload.timeZone
            ]
            // 本机猜的类型不上传：服务端会当成手选，录音转写完就不再判断是不是待办。
            if let chosen = intent.payload.explicitKind ?? (row.reminderAt == nil ? nil : .task) {
                fields["type"] = chosen.rawValue
            }
            // Only a record captured under consent is processed, and only while processing is still allowed.
            let agreed = consent == nil ? nil : row.consent
            if let agreed {
                fields["processing_scope"] = agreed
                fields["capture_mode"] = row.reflection == .requestReflection ? "think" : "save_only"
            } else {
                fields["processing_policy"] = "storage_only_v1"
                fields["capture_mode"] = "save_only"
            }
            fields["title"] = row.capturedTitle
            // A merged duplicate would answer with an existing record that lacks this note or these files.
            if let note = row.shareNote, !note.isEmpty {
                fields["note"] = note
                fields["allow_duplicate"] = true
            }
            if let attachments = row.attachments, !attachments.isEmpty {
                fields["allow_duplicate"] = true
                fields["attachments"] = attachments.map(Self.describe)
            }
            var capture = try SyncRequest("POST", "/items", fields, key: intent.id)
            capture.agreed = agreed
            return capture
        case "edit":
            guard let item, item.storageOnly || consent != nil else { return nil }
            var edit = try SyncRequest("PATCH", path, ["base_version": intent.base?.version ?? item.version,
                                                       "body_text": row.text], key: intent.id)
            edit.agreed = item.storageOnly ? nil : consent
            return edit
        case "complete":
            return try .init("POST", path + "/task-status", ["status": "done"], key: intent.id)
        case "task":
            guard item != nil, let status = intent.payload.changes?.taskStatus else { return nil }
            return try .init("POST", path + "/task-status", ["status": status], key: intent.id)
        case "patch":
            guard let item, let changes = intent.payload.changes,
                  !changes.hasText || item.storageOnly || consent != nil else { return nil }
            var fields: [String: Any] = ["base_version": intent.base?.version ?? item.version]
            fields["title"] = changes.title
            fields["note"] = changes.note
            fields["type"] = changes.type
            fields["bookmarked"] = changes.bookmarked
            fields["archived"] = changes.archived
            fields["read"] = changes.read
            fields["read_paragraph_id"] = changes.readParagraph
            var patch = try SyncRequest("PATCH", path, fields, key: intent.id)
            patch.agreed = changes.hasText && !item.storageOnly ? consent : nil
            return patch
        case "message":
            guard item != nil, let consent, let message = intent.payload.message else { return nil }
            var fields: [String: Any] = [
                "id": message.id.uuidString, "reply_id": message.replyID.uuidString, "text": message.text,
                "processing_scope": consent
            ]
            fields["skill_id"] = message.skillID
            fields["attachments"] = message.attachments.map(Self.describe)
            var send = try SyncRequest("POST", path + "/messages", fields, key: intent.id)
            send.agreed = consent
            return send
        case "skill":
            guard item != nil, let consent, let message = intent.payload.message, let skill = message.skillID else { return nil }
            var start = try SyncRequest("POST", path + "/skill", [
                "skill_id": skill, "reply_id": message.replyID.uuidString, "processing_scope": consent
            ], key: intent.id)
            start.agreed = consent
            return start
        case "ask":
            guard let consent, let asked = intent.payload.message else { return nil }
            var fields: [String: Any] = [
                "id": asked.id.uuidString, "question": asked.text, "include_knowledge": asked.includeKnowledge == true,
                "timezone": intent.payload.timeZone, "processing_scope": consent
            ]
            fields["item_ids"] = asked.itemIDs?.map(\.uuidString)
            var question = try SyncRequest("POST", "/questions", fields, key: intent.id)
            question.agreed = consent
            return question
        case "delete":
            let external = intent.payload.changes?.removeExternalCopies == true
            return try .init("DELETE", path + "?remove_external_copies=\(external)", key: intent.id)
        case "reschedule":
            guard let item else { return nil }
            return try reminderRequest(intent, item: intent.base ?? item, key: intent.id)
        default: throw SyncFailure.invalidResponse
        }
    }

    private static func describe(_ value: InboxAttachment) -> [String: Any] {
        var one: [String: Any] = [
            "id": value.id.uuidString, "kind": value.kind.rawValue, "filename": value.filename,
            "mime_type": value.mimeType, "byte_size": value.byteCount, "sha256": value.sha256
        ]
        if let duration = value.durationMilliseconds { one["duration_ms"] = duration }
        return one
    }

    private func reminderRequest(_ intent: QueuedIntent, item: RemoteItem, key: UUID) throws -> SyncRequest? {
        let path = "/items/" + item.id.uuidString.lowercased() + "/reminder"
        let version = item.task?.reminder?.version ?? 0
        if let date = intent.payload.item.reminderAt {
            return try .init("PUT", path, ["base_version": version, "remind_at": SyncWire.date(date),
                                          "timezone": intent.payload.timeZone], key: key)
        }
        guard let reminder = item.task?.reminder, ["scheduled", "due"].contains(reminder.status) else { return nil }
        return try .init("DELETE", path + "?base_version=\(version)", key: key)
    }

    private func push(_ wire: SyncWire) async throws {
        var deferred = Set<UUID>()
        withdrawn = []
        try await store.purgeDeletions()
        // A record deleted here sends nothing more. Once the undo time has passed only the deletion goes.
        deferred = try await store.holdForDeletion()
        while let intent = Self.next(try await store.queuedIntents(), skipping: deferred) {
            guard try await store.syncMetadata().authorization == .allowStorageOnly else { return }
            // A text-only upload would look synced while the originals stay behind. Hold the item and
            // everything queued after it until this server can take the attachments.
            if intent.issue != nil || intent.available > store.now() || Self.held(intent, by: server) != nil {
                deferred.insert(intent.itemID)
                continue
            }
            let target = try await store.syncTarget(intent.itemID)
            do {
                let current = try await store.syncRemoteItem(target)
                let consent = try await store.syncMetadata().processingConsent
                guard let planned = try intent.request ?? request(intent, target: target, current: current, consent: consent) else {
                    if intent.intent == "reschedule", current != nil { try await store.acknowledge(intent); continue }
                    deferred.insert(intent.itemID)
                    continue
                }
                var saved = try await store.prepareSyncRequest(intent, request: planned)
                let latestState = try await store.syncMetadata()
                guard latestState.authorization == .allowStorageOnly else { return }
                // A prepared write may predate the current choice about processing.
                let writesText = intent.intent == "edit" || intent.payload.changes?.hasText == true
                if saved.path != "/items", saved.agreed != nil || (writesText && current?.storageOnly == false) {
                    guard let scope = latestState.processingConsent else {
                        deferred.insert(intent.itemID)
                        continue
                    }
                    saved.agreed = scope
                    try await store.setSyncRequest(intent.id, saved)
                }
                if SQLiteInboxStore.isAction(intent.intent) {
                    let path = "/items/" + target.uuidString.lowercased()
                    // The suggestion the user declined may have been replaced since they saw it.
                    if intent.intent == "dismiss", let seen = intent.payload.item.remote?.suggestion?.remindAt {
                        let latest: RemoteItem = try await wire.call(.init("GET", path))
                        if let now = latest.task?.candidate?.remindAt, now != seen {
                            try await store.dropAction(intent, notice: InboxActionError.changed.errorDescription!)
                            continue
                        }
                    }
                    let _: RemoteAck = try await wire.call(saved)
                    // Only the server's own answer ends the waiting state; the following pull brings related records.
                    let current: RemoteItem = try await wire.call(.init("GET", path))
                    if intent.intent == "cancel" || intent.intent == "retry" { try await fetchMessages(target, wire) }
                    try await store.acknowledge(intent, item: current)
                } else if intent.intent == "skill" {
                    let started: RemoteSkillStart = try await wire.call(saved)
                    try await store.saveMessages([started.reply])
                    try await store.acknowledge(intent, item: started.item)
                } else if intent.intent == "message" {
                    let exchange: RemoteExchange = try await wire.call(saved)
                    var complete = true
                    let originals = intent.payload.message?.attachments ?? []
                    for attachment in originals {
                        if case .done = try await upload(attachment, wire, processed: true, item: intent.itemID) { continue }
                        complete = false
                        break
                    }
                    // The reply waits for every original, so the message stays queued until they are confirmed.
                    if complete {
                        var said = exchange.message
                        // The answer predates the upload; every original is confirmed by now.
                        if !originals.isEmpty { said.attachments = originals.map(RemoteAttachment.init(uploaded:)) }
                        try await store.saveMessages([said, exchange.reply])
                        try await store.acknowledge(intent)
                    } else {
                        deferred.insert(intent.itemID)
                    }
                } else if saved.path == "/items" {
                    let capture: RemoteCapture
                    if saved.agreed != nil, latestState.processingConsent == nil {
                        // Processing was withdrawn. Ask whether this record already arrived before sending anything.
                        do {
                            let existing: RemoteItem = try await wire.call(.init("GET", "/items/" + target.uuidString.lowercased()))
                            capture = RemoteCapture(item: existing, mergedFrom: nil)
                        } catch SyncFailure.http(404, _, _, _) {
                            try await store.setSyncRequest(intent.id, nil)  // never arrived: rebuild as store only
                            continue
                        }
                    } else {
                        capture = try await wire.call(saved)
                        guard saved.agreed.map({ capture.item.processingScope == $0 }) ?? capture.item.storageOnly else {
                            throw SyncFailure.invalidResponse
                        }
                    }
                    var item = capture.item
                    if let attachments = intent.payload.item.attachments, !attachments.isEmpty {
                        // The operation stays queued until every original is confirmed, so a restart resumes here.
                        guard attachments.allSatisfy({ local in
                            item.attachments?.contains(where: { Self.matches($0, local) }) == true
                        }) else {
                            try await store.setSyncIssue(intent.id, .init(message: "服务器上的这条记录没有这些附件，原件保留在本机。"))
                            deferred.insert(intent.itemID)
                            continue
                        }
                        unverified.remove(intent.id)
                        for attachment in attachments where !unverified.contains(intent.id) && !withdrawn.contains(intent.id) {
                            switch try await upload(attachment, wire, processed: !item.storageOnly, item: intent.itemID) {
                            case .done: break
                            case .withdrawn:
                                if try await store.syncMetadata().authorization != .allowStorageOnly { return }
                                withdrawn.insert(intent.id)
                            case .unverified: unverified.insert(intent.id)
                            }
                        }
                        if unverified.contains(intent.id) || withdrawn.contains(intent.id) {
                            deferred.insert(intent.itemID)
                            continue
                        }
                        let latest: RemoteItem = try await wire.call(.init("GET", "/items/" + item.id.uuidString.lowercased()))
                        item = latest
                    }
                    let next = intent.payload.item.reminderAt == nil ? nil : try reminderRequest(intent, item: item, key: UUID())
                    try await store.acknowledge(intent, item: item, mergedFrom: capture.mergedFrom, next: next)
                } else if intent.intent == "ask" {
                    let question: RemoteQuestion = try await wire.call(saved)
                    try await store.saveQuestion(question)
                    try await store.acknowledge(intent)
                } else if intent.intent == "unask" {
                    do { let _: RemoteAck = try await wire.call(saved) }
                    catch SyncFailure.http(let status, _, _, _) where status == 404 || status == 410 {}
                    try await store.forgetQuestion(intent.itemID, operation: intent.id)
                } else if intent.intent == "delete" {
                    let _: RemoteAck = try await wire.call(saved)
                    try await store.finishDeletion(target)
                } else if saved.path.contains("/reminder") {
                    let result: RemoteReminder = try await wire.call(saved)
                    try await store.acknowledge(intent, reminder: result)
                } else {
                    let result: RemoteItem = try await wire.call(saved)
                    try await store.acknowledge(intent, item: result)
                }
            } catch CaptureMediaError.missing {
                deferred.insert(intent.itemID)  // possibly a locked device: try again on the next pass
            } catch let error as CaptureMediaError {
                try await store.setSyncIssue(intent.id, .init(message: error.localizedDescription))
                deferred.insert(intent.itemID)
            } catch let SyncFailure.http(status, code, current, copies) {
                if code == "processing_scope_changed" {
                    // The server applied nothing; rebuild under whatever is agreed next.
                    if SQLiteInboxStore.messageIntents.contains(intent.intent) {
                        try await store.setSyncRequest(intent.id, nil)
                    }
                    try await revokeChangedConsent()
                    return
                }
                // A limit of the account or service never retries by itself and never stops other records.
                if ServiceErrorCode.neverAutoRetried.contains(code) {
                    if SQLiteInboxStore.isDisposable(intent), intent.intent != "delete" {
                        try await store.dropAction(intent, notice: Self.notice(for: code))
                    } else {
                        try await store.setSyncIssue(intent.id, .init(message: ServiceErrorCode.message(for: code), code: code))
                        deferred.insert(intent.itemID)
                    }
                    continue
                }
                // Anything without the user's words is dropped when refused, with the reason shown.
                if SQLiteInboxStore.isDisposable(intent), intent.intent != "delete", code != "different_library",
                   code == "capability_unavailable" || (status != 401 && status != 429 && status < 500) {
                    if let current { try await store.adoptRemote(current) }
                    try await store.dropAction(intent, notice: Self.notice(for: code))
                    continue
                }
                if status == 401 || status == 429 || status >= 500 || code == "different_library" {
                    if status == 429 || status >= 500 { try await store.delaySyncRequest(intent.id) }
                    throw SyncFailure.http(status, code, current, copies)
                }
                // What the user said or typed stays with the reason; it is not a conflict to merge.
                if intent.intent == "ask" || (code != "item_deleted" && status != 404 &&
                    (SQLiteInboxStore.messageIntents.contains(intent.intent) || intent.intent == "manual")) {
                    let message = code == "invalid_state" ? "服务器现在不能接收，稍后重试。"
                        : code == "processing_blocked" ? InboxActionError.storedOnly.errorDescription! : "服务器拒绝了此项，内容保留在本机。"
                    try await store.setSyncIssue(intent.id, .init(message: message))
                    if intent.intent == "manual" { deferred.insert(intent.itemID) }
                    continue
                }
                let deleted = code == "item_deleted" || status == 404
                if deleted || (status == 409 && ["version_conflict", "invalid_state", "stale_plan"].contains(code)) {
                    let latest: RemoteItem?
                    if deleted { latest = nil }
                    else {
                        let refreshed: RemoteItem = try await wire.call(.init("GET", "/items/" + target.uuidString.lowercased()))
                        latest = refreshed
                    }
                    try await store.rejectSync(intent, .init(remoteID: target, conflictID: copies.first, deleted: deleted), remote: latest)
                } else {
                    let message = code == "processing_blocked" ? "这条记录未受仅存储保护，内容保留在本机。" : "服务器拒绝了此项，内容保留在本机。"
                    try await store.setSyncIssue(intent.id, .init(message: message))
                }
                deferred.insert(intent.itemID)
            }
        }
    }

    // One head per item keeps its order. Records without originals go first so a large upload
    // does not hold up text.
    private static func next(_ queue: [QueuedIntent], skipping: Set<UUID>) -> QueuedIntent? {
        var seen = skipping
        // A refused message waits for the user without holding up later changes to the record.
        let heads = queue.filter { !($0.issue != nil && SQLiteInboxStore.messageIntents.contains($0.intent)) }
            .filter { seen.insert($0.itemID).inserted }
        return heads.first { !uploads($0) } ?? heads.first
    }

    private static func uploads(_ intent: QueuedIntent) -> Bool {
        intent.intent == "capture" && intent.payload.item.attachments?.isEmpty == false
            && (intent.request.map { $0.path == "/items" } ?? true)
    }

    private static func held(_ intent: QueuedIntent, by server: RemoteCapability?) -> String? {
        guard uploads(intent), let server else { return nil }
        guard server.storageOnlyAttachments == true else { return "服务器版本还不能只存着附件，整条记录留在本机。" }
        if let limit = server.limits?.maxAttachmentBytes,
           intent.payload.item.attachments?.contains(where: { $0.byteCount > limit }) == true {
            return "附件超过服务器上限（\(limit / 1_048_576) MiB），整条记录留在本机。"
        }
        return nil
    }

    private static func matches(_ remote: RemoteAttachment, _ local: InboxAttachment) -> Bool {
        remote.id == local.id && remote.byteSize == local.byteCount && remote.sha256.lowercased() == local.sha256
    }

    /// Sends one original from wherever the server says it stopped. Authorization is read before every chunk.
    private func upload(_ attachment: InboxAttachment, _ wire: SyncWire, processed: Bool, item: UUID) async throws -> Upload {
        let path = "/attachments/" + attachment.id.uuidString.lowercased()
        let size = max(1, min(Self.maximumChunk, server?.limits?.maxChunkBytes ?? Self.maximumChunk))
        var remote: RemoteAttachment = try await wire.call(.init("GET", path))
        var setbacks = 0
        while remote.state != "ready" {
            guard Self.matches(remote, attachment), remote.uploadedBytes < attachment.byteCount else {
                return .unverified
            }
            let chunk = try store.mediaFiles.chunk(attachment, offset: remote.uploadedBytes, length: size)
            let state = try await store.syncMetadata()
            // Bytes of a processed record are transcribed or read on arrival, so they need processing consent.
            guard state.authorization == .allowStorageOnly, !processed || state.processingConsent != nil,
                  try await !store.queuedIntents(itemID: item).contains(where: { $0.intent == "delete" })
            else { return .withdrawn }
            do {
                remote = try await wire.call(SyncRequest(chunk: chunk, at: remote.uploadedBytes, of: attachment.id))
            } catch let SyncFailure.http(_, code, _, _) where code == "offset_mismatch" || code == "checksum_mismatch" {
                // A damaged local original stops here; an intact one is worth sending again.
                if code == "checksum_mismatch" { try store.mediaFiles.validate(attachment) }
                setbacks += 1
                guard setbacks <= 2 else { return .unverified }
                remote = try await wire.call(.init("GET", path))
            }
        }
        return Self.matches(remote, attachment) ? .done : .unverified
    }

    private func pull(_ wire: SyncWire) async throws {
        var reset = false
        while true {
            let state = try await store.syncMetadata()
            guard state.authorization == .allowStorageOnly else { return }
            var query = URLComponents()
            query.queryItems = [.init(name: "cursor", value: state.cursor), .init(name: "limit", value: "100")]
            do {
                let page: RemotePage = try await wire.call(.init("GET", "/sync/changes?" + (query.percentEncodedQuery ?? "")))
                guard !page.hasMore || page.nextCursor != state.cursor else { throw SyncFailure.invalidResponse }
                try await store.applySyncPage(page)
                if !page.hasMore { return }
            } catch SyncFailure.http(410, "cursor_expired", _, _) where !reset {
                reset = true
                try await store.startSyncRebuild()
            }
        }
    }

    private func scheduleReminderWork() {
        reminderWorkWanted = true
        guard reminderWork == nil else { return }  // the running task picks the request up
        reminderWork = Task {
            while reminderWorkWanted {
                reminderWorkWanted = false
                await performReminderWork()
            }
            reminderWork = nil
        }
    }

    /// Waits for reminder reconciliation and delivery reports that are still running.
    func finishReminderWork() async { await reminderWork?.value }

    private func performReminderWork() async {
        do {
            _ = try await store.reconcileReminders()
            let state = try await store.syncMetadata()
            guard state.paired, state.authorization == .allowStorageOnly, let connection = state.connection,
                  server?.processingPolicy == "storage_only_v1" else { return }
            try await reportReminders(try await connectedWire(connection), connection: connection)
        } catch SyncFailure.http(401, _, _, _) {
            try? await requirePairing()
        } catch {
            // Local records and uploads are unaffected; the next sync tries again.
            logReminderFailure("report", error)
        }
    }

    private func reportReminders(_ wire: SyncWire, connection: SyncConnection) async throws {
        guard try await store.syncMetadata().authorization == .allowStorageOnly else { return }
        let snapshot = try await store.reconcileReminders()
        let access = try await store.reminders.access(request: false)
        let permission = access == .allowed ? "granted" : access == .denied ? "denied" : "unknown"
        let state = try await store.syncMetadata()
        if state.authorization == .allowStorageOnly && state.permission != permission {
            let _: RemoteDevice = try await wire.call(.init("PATCH", "/devices/me", ["notification_permission": permission]))
            try await store.updateSyncMetadata { $0.permission = permission }
        }
        guard connection.enablesReminders else { return }
        let items = Dictionary(uniqueKeysWithValues: (snapshot.items + snapshot.archived).map { ($0.id, $0) })
        for reminder in try await store.activeRemoteReminders() where reminder.status == "scheduled" && reminder.remindAt > store.now() {
            guard try await store.syncMetadata().authorization == .allowStorageOnly else { return }
            guard let item = items[reminder.itemId], item.completedAt == nil, let localAt = item.reminderAt,
                  abs(localAt.timeIntervalSince(reminder.remindAt)) < 1 else { continue }
            let report: String
            switch item.reminderState {
            case .registered: report = "registered"
            case .denied: report = "permission_denied"
            case .failed: report = "failed"
            default: report = "unregistered"
            }
            let previous = reminder.deliveries?.first { $0.deviceId == connection.deviceID && $0.planVersion == reminder.planVersion }
            guard previous?.state != report && previous?.state != "delivered" else { continue }
            do {
                let _: RemoteReminder = try await wire.call(.init("POST", "/reminders/" + reminder.id.uuidString.lowercased() + "/deliveries", [
                    "plan_version": reminder.planVersion, "state": report, "occurred_at": SyncWire.date(store.now())
                ]))
            } catch SyncFailure.http(409, "stale_plan", _, _) { continue }
        }
    }
}
