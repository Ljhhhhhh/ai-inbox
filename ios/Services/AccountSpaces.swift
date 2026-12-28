import Foundation

/// 一个空间里打开着的那套对象。换空间后整套丢掉。
struct SpaceLibrary: Sendable {
    let space: AccountSpaceID
    let store: SQLiteInboxStore
    let media: InboxMediaService
    let sync: InboxSyncService
    let importer: ShareImporter?
    let gate: SpaceGate
    /// 界面本机草稿的 UserDefaults suite；默认空间是 nil，用 `.standard`。
    let suite: String?
}

struct SpaceEnvironment: @unchecked Sendable {
    /// Application Support/Fubiao/<profile>，默认空间的库就在这里。
    let root: URL
    let appID: String
    let reminders: any ReminderCenter
    let credentials: @Sendable (UUID?) -> any SyncCredentials
    /// 启动时会清掉这里的临时副本和 UUID 命名的目录，所以不给默认值：在 Mac 上跑测试时不能指到系统的临时目录。
    let temporary: URL
    var transport: any SyncTransport = HTTPSyncTransport()
    var engine: (@Sendable () -> any RecordingEngine)? = nil
    var handoff: ShareHandoff? = nil
    var defaults = UserDefaults.standard  // 默认空间的界面草稿
    var suitePrefix: String? = nil        // 账号 suite 的前缀，不给就用 `<appID>.space.`
    var allowLoopback = false
    var appVersion = "0.1"
    var now: @Sendable () -> Date = { Date() }
    /// 账号空间从本机删掉以后调用。
    var removed: @Sendable (AccountSpaceID) -> Void = { _ in }
    /// 每打开一个库调用一次，测试靠它握住引用，看连接是不是显式关掉的。
    var opened: @Sendable (SpaceLibrary) -> Void = { _ in }
}

/// 本机空间和账号的唯一入口：打开当前空间、登录、切换、退出、注销和移入。
actor AccountSpaces: AccountAccess {
    /// 领取响应丢失时，同一配对码和同一设备编号可以再领一次。只在内存里。
    private struct Claim {
        let serverID: UUID
        let email: String
        let emailCode: String
        let pairingCode: String
        let accountID: UUID
        let deviceID: UUID
        let expiresAt: Date
    }

    private let environment: SpaceEnvironment
    private let files: AccountSpaceFiles
    private let drafts: SpaceDrafts
    private var opened: SpaceLibrary?
    private var claim: Claim?
    private var busy = false
    private var switching = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var recovered = false

    init(_ environment: SpaceEnvironment) {
        self.environment = environment
        files = AccountSpaceFiles(root: environment.root)
        drafts = SpaceDrafts(standard: environment.defaults,
                             suitePrefix: environment.suitePrefix ?? environment.appID + ".space.")
    }

    // MARK: - 当前空间

    func library() async throws -> SpaceLibrary {
        while switching { await withCheckedContinuation { waiting.append($0) } }
        if let opened { return opened }
        recover()
        let library = try activate(files.pointer().current)
        opened = library
        if case .account(let id) = library.space, files.pointer().moving == id {
            Task { _ = try? await self.moveLocalContent() }  // 上次移到一半
        }
        return library
    }

    func currentSpace() -> AccountSpaceID { opened?.space ?? files.pointer().current }

    private func open(_ space: AccountSpaceID, gate: SpaceGate) throws -> SpaceLibrary {
        try files.prepare(space)
        let prefix = environment.appID + ".reminder." + (space == .standard ? "" : space.key + ".")
        let store = try SQLiteInboxStore(
            file: files.database(space), reminders: GatedReminderCenter(inner: environment.reminders, gate: gate),
            notificationPrefix: prefix, space: space, now: environment.now)
        let media = environment.engine.map { InboxMediaService(store: store, engine: $0()) } ?? InboxMediaService(store: store)
        var account: UUID?
        if case .account(let id) = space { account = id }
        let sync = InboxSyncService(store: store, credential: environment.credentials(account),
                                    transport: GatedTransport(inner: environment.transport, gate: gate),
                                    allowLoopback: environment.allowLoopback)
        let importer = environment.handoff.map { ShareImporter(handoff: $0, store: store, media: media, space: space.key) }
        let library = SpaceLibrary(space: space, store: store, media: media, sync: sync, importer: importer, gate: gate,
                                   suite: drafts.suite(space))
        environment.opened(library)
        return library
    }

    private func activate(_ space: AccountSpaceID) throws -> SpaceLibrary {
        let library = try open(space, gate: SpaceGate())
        try? environment.handoff?.writeSpace(space.key)
        return library
    }

    /// 只关这个库的连接，不碰系统通知。
    private func shut(_ library: SpaceLibrary) async {
        await library.media.shutDown()
        await library.store.close()
    }

    private func close(_ library: SpaceLibrary) async {
        library.gate.close()
        await shut(library)
        await removeNotifications()
    }

    private func removeNotifications() async {
        let inventory = await environment.reminders.inventory()
        let prefixes = [environment.appID + ".reminder.", environment.appID + ".result."]
        let ours = { (id: String) in prefixes.contains { id.hasPrefix($0) } }
        await environment.reminders.remove(pending: inventory.pending.filter(ours), delivered: inventory.delivered.filter(ours))
    }

    private func hold() { switching = true }

    private func release() {
        switching = false
        waiting.forEach { $0.resume() }
        waiting = []
    }

    /// 指针写成功是唯一的生效点：之前被杀，重启还在原空间；之后被杀，重启在新空间。
    private func switchSpace(to pointer: AccountSpaceFiles.Pointer) async throws {
        hold()
        defer {
            release()
            NotificationCenter.default.post(name: .accountSpaceChanged, object: nil)
        }
        if let old = opened {
            opened = nil
            await close(old)
        } else {
            await removeNotifications()
        }
        #if ACCEPTANCE && os(iOS)
        crashPoint("switch.before-pointer")
        #endif
        try files.save(pointer)
        #if ACCEPTANCE && os(iOS)
        crashPoint("switch.after-pointer")
        #endif
        removeTemporaryCopies()
        let library = try activate(pointer.current)
        opened = library
        Task { [store = library.store] in _ = try? await store.resumeReminders() }
    }

    /// tmp 里放过用户内容的副本：附件预览、导出包、分享出去的海报。
    private func removeTemporaryCopies() {
        for folder in ["preview", "export", "share"] {
            try? FileManager.default.removeItem(at: environment.temporary.appendingPathComponent(folder))
        }
    }

    private func recover() {
        guard !recovered else { return }
        recovered = true
        // 上次在导出、分享或加附件途中被杀时留下的。这里早于本次打开资料库，还没有人往 tmp 写过东西。
        removeTemporaryCopies()
        // 写附件用的临时目录以 UUID 命名，用完即删。
        for name in (try? FileManager.default.contentsOfDirectory(atPath: environment.temporary.path)) ?? []
        where UUID(uuidString: name) != nil {
            try? FileManager.default.removeItem(at: environment.temporary.appendingPathComponent(name))
        }
        files.sweepTrash()
        var pointer = files.pointer()
        guard !pointer.removing.isEmpty else { return }
        for id in pointer.removing where pointer.current != .account(id) {
            if (try? discard(id)) != nil { pointer.removing.removeAll { $0 == id } }
        }
        try? files.save(pointer)
    }

    private func removeToken(_ id: UUID) throws {
        guard let profile = files.profile(id) else { return }
        try environment.credentials(id).remove(server: profile.serverID, device: profile.deviceID)
    }

    private func discard(_ id: UUID) throws {
        try removeToken(id)
        #if ACCEPTANCE && os(iOS)
        crashPoint("cleanup.token")
        #endif
        try files.delete(id)
        drafts.remove(.account(id))
        environment.removed(.account(id))
    }

    private func finishRemoval(_ id: UUID) {
        guard (try? discard(id)) != nil else { return }  // 下次启动接着删
        var pointer = files.pointer()
        pointer.removing.removeAll { $0 == id }
        try? files.save(pointer)
    }

    private func exclusively<T: Sendable>(_ work: () async throws -> T) async throws -> T {
        guard !busy else { throw AccountError.busy }
        busy = true
        defer { busy = false }
        return try await work()
    }

    // MARK: - 网络

    private func wire(_ address: URL, server: UUID? = nil, token: String? = nil, gate: SpaceGate? = nil) -> SyncWire {
        var wire = SyncWire(transport: gate.map { GatedTransport(inner: environment.transport, gate: $0) } ?? environment.transport,
                            address: address, server: server)
        wire.token = token
        return wire
    }

    private struct Refusal: Decodable {
        struct Body: Decodable { let code: String }
        let error: Body
    }

    /// 账号接口的请求。错误只带状态和错误码，不带请求里的任何内容。
    private func call<T: Decodable>(_ wire: SyncWire, _ method: String, _ path: String, _ fields: [String: Any]? = nil,
                                    as _: T.Type = T.self) async throws -> T {
        var request = try wire.authorized(method, path)
        if let fields {
            request.httpBody = try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if method != "GET" { request.setValue(UUID().uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key") }
        let answer: (data: Data, status: Int, retryAfter: Int?)
        do { answer = try await wire.transport.exchange(request) } catch { throw Self.unreachable(error) }
        guard (200..<300).contains(answer.status) else {
            throw Self.refused(answer.status, (try? SyncWire.decoder().decode(Refusal.self, from: answer.data))?.error.code,
                               retryAfter: answer.retryAfter)
        }
        do { return try SyncWire.decoder().decode(T.self, from: answer.data) } catch { throw AccountError.invalidResponse }
    }

    private static func unreachable(_ error: any Error) -> any Error {
        guard let error = error as? URLError else { return error }
        return error.code == .notConnectedToInternet || error.code == .networkConnectionLost
            ? AccountError.offline : AccountError.serverUnavailable
    }

    private static func refused(_ status: Int, _ code: String?, retryAfter: Int?) -> AccountError {
        switch code {
        case ServiceErrorCode.loginFailed, "pairing_code_invalid": return .loginFailed
        case ServiceErrorCode.clientUpgradeRequired: return .clientUpgradeRequired
        case "capability_unavailable": return .emailLoginUnavailable
        default: break
        }
        if status == 429 { return .rateLimited(retryAfter: retryAfter ?? 60) }
        if status == 401 { return .needsSignIn }
        if status == 422 { return .invalidEmail }
        return .serverUnavailable
    }

    private func health(_ address: URL) async throws -> RemoteHealth {
        try await call(wire(address), "GET", "/health")
    }

    // MARK: - 登录

    func probe(address: String) async throws -> ServerProbe {
        let url: URL
        do { url = try SyncWire.address(address, allowLoopback: environment.allowLoopback) }
        catch { throw AccountError.invalidAddress }
        let health = try await health(url)
        return ServerProbe(address: url, serverID: health.serverId, login: health.login)
    }

    /// 发验证码、占配对码之前先确认服务端已经支持 iPhone。
    private func requireService(_ server: ServerProbe) async throws {
        let health = try await health(server.address)
        guard health.serverId == server.serverID else { throw AccountError.differentLibrary }
        guard health.login == .email, health.supportedPlatforms?.contains("ios") == true else {
            throw AccountError.serverNotReady
        }
    }

    private static func address(_ email: String) throws -> String {
        let value = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty, value.count <= 254,
              !value.contains(where: \.isWhitespace) else { throw AccountError.invalidEmail }
        return value
    }

    private static func fields(_ email: String, _ invite: String?) -> [String: Any] {
        var fields: [String: Any] = ["email": email]
        let invite = invite?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !invite.isEmpty { fields["invite_code"] = invite }
        return fields
    }

    private struct CodeAccepted: Decodable { let expiresIn: Int }
    private struct Verified: Decodable { let code: String; let expiresAt: Date; let accountId: UUID }

    func requestEmailCode(_ server: ServerProbe, email: String, inviteCode: String?) async throws -> EmailCodeSent {
        let email = try Self.address(email)
        try await requireService(server)
        let accepted: CodeAccepted = try await call(wire(server.address), "POST", "/auth/email/code",
                                                    Self.fields(email, inviteCode))
        return EmailCodeSent(expiresIn: accepted.expiresIn)
    }

    func signIn(_ server: ServerProbe, email: String, code: String, inviteCode: String?,
                deviceName: String, enableReminders: Bool) async throws -> SignedInAccount {
        try await exclusively {
            let email = try Self.address(email)
            let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !code.isEmpty else { throw AccountError.loginFailed }
            _ = try await self.library()  // 当前空间先打开好
            try await requireService(server)
            var pending = claim.flatMap {
                $0.serverID == server.serverID && $0.email == email.lowercased() && $0.emailCode == code
                    && $0.expiresAt > environment.now() ? $0 : nil
            }
            if pending == nil {
                var fields = Self.fields(email, inviteCode)
                fields["code"] = code
                let verified: Verified = try await call(wire(server.address), "POST", "/auth/email/verify", fields)
                let known = files.profile(verified.accountId)
                if let known, known.serverID != server.serverID { throw AccountError.differentLibrary }
                pending = Claim(serverID: server.serverID, email: email.lowercased(), emailCode: code,
                                pairingCode: verified.code, accountID: verified.accountId,
                                deviceID: known?.deviceID ?? UUID(), expiresAt: verified.expiresAt)
                claim = pending
            }
            guard let pending else { throw AccountError.loginFailed }
            let name = String(deviceName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
            let claimed: RemoteClaim
            do {
                claimed = try await call(wire(server.address, server: server.serverID), "POST", "/pairing/claim", [
                    "code": pending.pairingCode, "device_id": pending.deviceID.uuidString,
                    "device_name": name.isEmpty ? "iPhone" : name, "platform": "ios",
                    "app_version": environment.appVersion, "timezone": TimeZone.current.identifier,
                    "expected_server_id": server.serverID.uuidString, "account_isolation": true
                ])
            } catch AccountError.loginFailed {
                claim = nil
                throw AccountError.loginFailed
            }
            guard claimed.serverId == server.serverID, claimed.device.id == pending.deviceID,
                  claimed.device.platform == "ios", !claimed.token.isEmpty,
                  claimed.accountId.flatMap(UUID.init(uuidString:)) == pending.accountID else {
                claim = nil
                throw AccountError.accountMismatch
            }
            let account = try await connect(claimed, pending, server: server, email: email, reminders: enableReminders)
            claim = nil
            return account
        }
    }

    private func connect(_ claimed: RemoteClaim, _ pending: Claim, server: ServerProbe, email: String,
                         reminders: Bool) async throws -> SignedInAccount {
        let id = pending.accountID, space = AccountSpaceID.account(id)
        let again = opened?.space == space ? opened : nil  // 原账号重新登录
        // 还没切过去的账号空间只写连接信息，不登记通知。
        let target = try again ?? open(space, gate: SpaceGate(closed: true))
        do {
            try await write(claimed, pending, server: server, email: email, reminders: reminders, into: target)
        } catch {
            if again == nil { await shut(target) }
            throw error
        }
        if again == nil {
            await shut(target)
            _ = await opened?.importer?.run()  // 离开前收完分给当前空间的分享
            var pointer = files.pointer()
            pointer.current = space
            pointer.removing.removeAll { $0 == id }
            try await switchSpace(to: pointer)
        } else {
            NotificationCenter.default.post(name: .accountSpaceChanged, object: nil)
        }
        return SignedInAccount(accountID: id, email: email, server: server.address)
    }

    private func write(_ claimed: RemoteClaim, _ pending: Claim, server: ServerProbe, email: String,
                       reminders: Bool, into target: SpaceLibrary) async throws {
        let id = pending.accountID
        var state = try await target.store.syncMetadata()
        if let connection = state.connection, connection.serverID != server.serverID { throw AccountError.differentLibrary }
        try environment.credentials(id).save(claimed.token, server: claimed.serverId, device: pending.deviceID)
        state.deviceID = pending.deviceID
        state.connection = SyncConnection(address: server.address, serverID: claimed.serverId, deviceID: pending.deviceID,
                                          platform: claimed.device.platform, enablesReminders: reminders)
        // 同一账号同一服务器：之前同意过的上传和处理授权继续有效；新账号仍是等用户决定。
        state.paired = false
        try await target.store.saveSyncMetadata(state)
        var profile = files.profile(id) ?? AccountSpaceFiles.Profile(
            accountID: id, email: email, server: server.address, serverID: claimed.serverId, deviceID: pending.deviceID)
        profile.email = email
        profile.server = server.address
        profile.deviceID = pending.deviceID
        try files.save(profile)
        if claimed.device.isPrimaryReminder != reminders {
            let device: RemoteDevice = try await call(
                wire(server.address, server: claimed.serverId, token: claimed.token), "PATCH", "/devices/me",
                ["is_primary_reminder": reminders])
            guard device.id == pending.deviceID, device.isPrimaryReminder == reminders else { throw AccountError.invalidResponse }
        }
        state.paired = true
        try await target.store.saveSyncMetadata(state)
    }

    // MARK: - 当前账号

    func signedInAccount() async -> SignedInAccount? {
        guard let library = try? await library(), case .account(let id) = library.space,
              let profile = files.profile(id) else { return nil }
        var missing = false
        do { missing = try environment.credentials(id).read(server: profile.serverID, device: profile.deviceID) == nil }
        catch {}  // 钥匙串暂时打不开不等于要重新登录
        let paired = (try? await library.store.syncMetadata().paired) ?? true
        return SignedInAccount(accountID: id, email: profile.email, server: profile.server, needsSignIn: missing || !paired)
    }

    private func current() async throws -> (SpaceLibrary, UUID, AccountSpaceFiles.Profile) {
        let library = try await library()
        guard case .account(let id) = library.space, let profile = files.profile(id) else { throw AccountError.notSignedIn }
        return (library, id, profile)
    }

    private func authorized(_ library: SpaceLibrary, _ profile: AccountSpaceFiles.Profile) async throws -> SyncWire {
        let paired = try await library.store.syncMetadata().paired
        guard paired, let token = try environment.credentials(profile.accountID)
            .read(server: profile.serverID, device: profile.deviceID) else { throw AccountError.needsSignIn }
        return wire(profile.server, server: profile.serverID, token: token, gate: library.gate)
    }

    private struct RemoteAccount: Decodable {
        let accountId: UUID
        let email: String?
        let plan: String
        let limits: AccountQuota
        let used: AccountQuota
        let dailyResetsAt: Date?
        let monthlyResetsAt: Date?
        let monthlyAllowanceUsedUp: Bool
        let servicePaused: Bool
    }

    func accountStatus() async throws -> AccountStatus {
        let (library, id, profile) = try await current()
        let remote: RemoteAccount
        do { remote = try await call(try await authorized(library, profile), "GET", "/account") }
        catch AccountError.needsSignIn {
            try await library.sync.requirePairing()
            throw AccountError.needsSignIn
        }
        guard remote.accountId == id else { throw AccountError.accountMismatch }
        let status = AccountStatus(
            accountID: id, email: remote.email ?? profile.email, plan: remote.plan, limits: remote.limits, used: remote.used,
            dailyResetsAt: remote.dailyResetsAt, monthlyResetsAt: remote.monthlyResetsAt,
            monthlyAllowanceUsedUp: remote.monthlyAllowanceUsedUp, servicePaused: remote.servicePaused,
            fetchedAt: environment.now())
        try? files.save(status)
        return status
    }

    func cachedAccountStatus() async -> AccountStatus? {
        guard case .account(let id) = currentSpace() else { return nil }
        return files.status(id)
    }

    func pendingUploads() async throws -> PendingUploads {
        let library = try await library()
        _ = await library.importer?.run()  // 分给这个账号、还在交接区的也算
        var pending = try await library.store.pendingUploads()
        let written = try await hasPageDraft(library)
        pending.hasDraft = pending.hasDraft || written
        return pending
    }

    /// 页面上写了一半的字也只在本机，退出前要算进去。
    private func hasPageDraft(_ library: SpaceLibrary) async throws -> Bool {
        let unsent = drafts.unsent(library.space)
        if unsent.asking { return true }
        for id in unsent.records {
            if try await library.store.record(id) != nil { return true }
        }
        return false
    }

    // MARK: - 退出和注销

    func signOut(leavingPendingOnDevice: Bool) async throws -> SignOutResult {
        try await exclusively {
            let (library, id, _) = try await current()
            var pending = try await pendingUploads()
            if !pending.isEmpty && !leavingPendingOnDevice { return .needsConfirmation(pending) }
            hold()
            defer {
                if switching {
                    release()
                    // 中途出错、旧库已经关了：界面要重新取一套。
                    if opened == nil { NotificationCenter.default.post(name: .accountSpaceChanged, object: nil) }
                }
            }
            library.gate.close()
            await library.media.shutDown()
            let written = try await hasPageDraft(library)
            pending = try await library.store.closeIfUploaded(evenIfPending: leavingPendingOnDevice, pageDraft: written)
            if !pending.isEmpty && !leavingPendingOnDevice {  // 查过之后又记了一条
                library.gate.reopen()
                await library.media.reopen()
                return .needsConfirmation(pending)
            }
            opened = nil
            try removeToken(id)
            var pointer = files.pointer()
            pointer.current = .standard
            if pointer.moving == id { pointer.moving = nil }
            if pending.isEmpty { pointer.removing.append(id) }
            try await switchSpace(to: pointer)
            if pending.isEmpty { finishRemoval(id) }
            return .signedOut(keptOnDevice: !pending.isEmpty)
        }
    }

    private struct Deleted: Decodable { let status: String; let accountId: UUID }

    func deleteAccount(confirmation: String, email: String?) async throws -> AccountDeletionResult {
        try await exclusively {
            let (library, id, profile) = try await current()
            guard confirmation == "注销账号" else { throw AccountError.confirmationMismatch }
            let wire = try await authorized(library, profile)
            _ = try await health(profile.server)  // 连不上就停在这里：什么都还没发
            var request = try wire.authorized("POST", "/account/delete")
            var fields = ["confirm": confirmation]
            fields["email"] = email?.trimmingCharacters(in: .whitespacesAndNewlines)
            request.httpBody = try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let answer: (data: Data, status: Int, retryAfter: Int?)
            do { answer = try await environment.transport.exchange(request) }
            catch let error as URLError where [.notConnectedToInternet, .cannotConnectToHost, .cannotFindHost,
                                               .dnsLookupFailed].contains(error.code) { throw AccountError.offline }
            catch { return .uncertain }
            switch answer.status {
            case 200..<300:
                guard let done = try? SyncWire.decoder().decode(Deleted.self, from: answer.data),
                      done.status == "deleted", done.accountId == id else { return .uncertain }
            case 400, 422: throw AccountError.confirmationMismatch
            case 429: throw AccountError.rateLimited(retryAfter: answer.retryAfter ?? 60)
            // 401 也可能是上一次已经删掉、响应丢了，不能据此清本机。
            case 401: return .uncertain
            case 503:
                let code = (try? SyncWire.decoder().decode(Refusal.self, from: answer.data))?.error.code
                if code == "capability_unavailable" { throw AccountError.serverUnavailable }
                return .uncertain
            case 500...: return .uncertain
            default: throw AccountError.serverUnavailable
            }
            var pointer = files.pointer()
            pointer.current = .standard
            if pointer.moving == id { pointer.moving = nil }
            pointer.removing.append(id)
            // 服务器已经删掉账号：先记下要清，再关库。这之后被杀，重启照样清。
            try files.save(pointer)
            try await switchSpace(to: pointer)
            environment.handoff?.removeEntries(of: AccountSpaceID.account(id).key)
            finishRemoval(id)
            return .deleted
        }
    }

    func exportArchive() async throws -> URL {
        let (library, _, profile) = try await current()
        var request = try await authorized(library, profile).authorized("GET", "/export")
        request.timeoutInterval = 600  // 服务端打包期间一直没有字节
        let folder = environment.temporary.appendingPathComponent("export", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("fubiao-export.zip")
        let status: Int
        do { status = try await GatedTransport(inner: environment.transport, gate: library.gate).download(request, to: file) }
        catch { throw Self.unreachable(error) }
        if status == 401 {
            try await library.sync.requirePairing()
            throw AccountError.needsSignIn
        }
        guard (200..<300).contains(status) else { throw AccountError.serverUnavailable }
        return file
    }

    // MARK: - 默认空间移入

    /// 打开默认空间做读写，不登记通知。当前就在默认空间时不能用。
    private func withStandard<T: Sendable>(_ work: (SpaceLibrary) async throws -> T) async throws -> T {
        let source = try open(.standard, gate: SpaceGate(closed: true))
        do {
            let result = try await work(source)
            await shut(source)
            return result
        } catch {
            await shut(source)
            throw error
        }
    }

    func localContentToMove() async throws -> LocalContent? {
        let library = try await library()
        guard case .account(let id) = library.space, let profile = files.profile(id) else { return nil }
        return try await withStandard { source in
            guard try await source.store.syncMetadata().connection == nil else { return nil }
            _ = await source.importer?.run()  // 登录前分享进来、还没收的
            var content = try await source.store.movableContent()
            content.postponed = profile.postponedMove == true
            return content.isEmpty ? nil : content
        }
    }

    func moveLocalContent() async throws -> MoveResult {
        try await exclusively {
            let (target, id, _) = try await current()
            var pointer = files.pointer()
            pointer.moving = id
            try files.save(pointer)
            let result = try await withStandard { source in try await move(source.store, into: target) }
            pointer.moving = nil
            try files.save(pointer)
            await target.store.finishMove()
            NotificationCenter.default.post(name: .accountSpaceChanged, object: nil)
            return result
        }
    }

    private func move(_ source: SQLiteInboxStore, into target: SpaceLibrary) async throws -> MoveResult {
        guard try await source.syncMetadata().connection == nil else { return MoveResult() }
        var result = MoveResult()
        for id in try await source.movableItems() {
            guard let record = try await source.movingRecord(id) else { continue }
            try await target.store.adoptMoved(record, from: source.mediaFiles)
            #if ACCEPTANCE && os(iOS)
            crashPoint("move.adopted")
            #endif
            drafts.move(record: id, attachments: record.media.map(\.id), from: .standard, to: target.space)
            #if ACCEPTANCE && os(iOS)
            crashPoint("move.page-draft")
            #endif
            try await source.forgetMoved(id, media: record.media)
            result.moved += 1
        }
        for one in try await source.looseMedia() {
            try await target.store.adoptLoose(one, from: source.mediaFiles)
            #if ACCEPTANCE && os(iOS)
            crashPoint("move.loose")
            #endif
            drafts.move(record: nil, attachments: [one.id], from: .standard, to: target.space)
            try await source.forgetMoved(nil, media: [one])
            result.moved += 1
        }
        result.moved += try target.store.mediaFiles.adoptRecordings(from: source.mediaFiles)
        let (draft, revision) = try await source.draft()
        if draft != InboxDraft() {
            let media = try await source.draftMedia()
            if try await target.store.adoptDraft(draft, revision: revision, media: media, from: source.mediaFiles) {
                #if ACCEPTANCE && os(iOS)
                crashPoint("move.draft")
                #endif
                drafts.move(record: nil, attachments: media.map(\.id), from: .standard, to: target.space)
                try await source.clearMovedDraft(media)
            } else {
                result.draftKept = true
            }
        }
        return result
    }

    func postponeMovingLocalContent() async throws {
        var (_, _, profile) = try await current()
        profile.postponedMove = true
        try files.save(profile)
    }
}
