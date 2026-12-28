import Combine
import Foundation
import UserNotifications

extension AccountSpaceID {
    /// 默认空间即根目录（与历史版本完全一致）；多用户账号空间放在 `Accounts/<account_id>` 下。
    func directory(under root: URL) -> URL {
        switch self {
        case .default:
            return root
        case .account(let id):
            return root
                .appendingPathComponent("Accounts", isDirectory: true)
                .appendingPathComponent(id, isDirectory: true)
        }
    }
}

/// 原子写入的活动空间指针文件（`<root>/active-space.json`）。缺失时视为默认空间，保证旧版无缝升级。
enum ActiveSpacePointer {
    private struct Record: Codable {
        var space: AccountSpaceID
    }

    static func fileURL(under root: URL) -> URL {
        root.appendingPathComponent("active-space.json")
    }

    static func read(under root: URL) throws -> AccountSpaceID {
        let file = fileURL(under: root)
        guard FileManager.default.fileExists(atPath: file.path) else {
            return .default
        }
        let data = try Data(contentsOf: file)
        return try JSONDecoder().decode(Record.self, from: data).space
    }

    static func write(_ space: AccountSpaceID, under root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let file = fileURL(under: root)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Record(space: space))
        let staging = root.appendingPathComponent(".active-space-\(UUID().wire)")
        defer { try? FileManager.default.removeItem(at: staging) }
        guard FileManager.default.createFile(atPath: staging.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
        guard rename(staging.path, file.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}

/// 归属于设备的偏好（外观主题、全局快捷键），切换账号空间时保留不丢，不碰系统 UserDefaults。
struct DevicePreferences: Codable, Equatable {
    var themeMode: ThemeMode?
    var hotKeyCode: UInt32
    var hotKeyModifiers: UInt32
    var hotKeyEnabled: Bool

    init(from settings: Settings) {
        themeMode = settings.themeMode
        hotKeyCode = settings.hotKeyCode
        hotKeyModifiers = settings.hotKeyModifiers
        hotKeyEnabled = settings.hotKeyEnabled
    }

    func apply(to settings: inout Settings) {
        if let themeMode { settings.themeMode = themeMode }
        settings.hotKeyCode = hotKeyCode
        settings.hotKeyModifiers = hotKeyModifiers
        settings.hotKeyEnabled = hotKeyEnabled
    }

    static func fileURL(under root: URL) -> URL {
        root.appendingPathComponent("device-preferences.json")
    }

    static func read(under root: URL) -> DevicePreferences? {
        let file = fileURL(under: root)
        guard FileManager.default.fileExists(atPath: file.path),
              let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(DevicePreferences.self, from: data)
    }

    static func write(_ prefs: DevicePreferences, under root: URL) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let file = fileURL(under: root)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(prefs) {
            try? data.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }
}

/// 每个账号空间独立落盘的未发送草稿（随手记草稿、追问草稿、正文编辑草稿）。
struct SpaceDrafts: Codable, Equatable {
    var capture: CaptureDraftSnapshot = CaptureDraftSnapshot()
    var replies: [String: DetailDrafts.Reply] = [:]
    var edits: [String: String] = [:]

    var isEmpty: Bool {
        capture.isEmpty && replies.isEmpty && edits.isEmpty
    }

    static func fileURL(in directory: URL) -> URL {
        directory.appendingPathComponent("drafts.json")
    }

    static func read(in directory: URL) -> SpaceDrafts {
        let file = fileURL(in: directory)
        guard FileManager.default.fileExists(atPath: file.path),
              let data = try? Data(contentsOf: file),
              let decoded = try? JSONDecoder().decode(SpaceDrafts.self, from: data) else {
            return SpaceDrafts()
        }
        return decoded
    }

    static func write(_ drafts: SpaceDrafts, in directory: URL) throws {
        let file = fileURL(in: directory)
        if drafts.isEmpty {
            do {
                try FileManager.default.removeItem(at: file)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                return
            }
            return
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let staged = directory.appendingPathComponent(".drafts-\(UUID().wire).tmp")
        let descriptor = open(staged.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { try? FileManager.default.removeItem(at: staged) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: encoder.encode(drafts))
        try handle.close()
        guard rename(staged.path, file.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

struct PendingUploadSummary: Equatable {
    let space: AccountSpaceID
    let queuedIntents: Int
    let failedIntents: Int
    let pendingEntries: Int
    var hasDrafts = false

    var totalPending: Int { queuedIntents + failedIntents }
}

struct DefaultSpaceImportResult: Equatable {
    let targetAccountId: String
    let importedEntryCount: Int
    let skippedDuplicateCount: Int
    let copiedFileCount: Int
}

/// 登录后发现默认空间存在未绑定服务器的本机内容时，挂起在 `AccountSession` 上的待确认状态。
/// 切换空间会重建 `MainView`，放在 `AccountSession` 上可保证确认弹层不丢失。
struct PendingDefaultImport: Equatable {
    let accountId: String
    var email: String?
    let itemCount: Int
    let audioCount: Int
}

enum AccountSpaceError: LocalizedError, Equatable {
    case invalidAccountId
    case accountMismatch
    case serverMismatch
    case cannotDeleteDefaultSpace
    case pendingUploadsRequireConfirmation(count: Int)
    case unsavedDrafts
    case accountDeletedLocalCleanupFailed
    case corruptSpaceCannotVerifyPending
    case targetSpaceNotFound
    case defaultSpaceAlreadyBound
    case spaceStorageCorrupted

    var errorDescription: String? {
        switch self {
        case .invalidAccountId:
            return "账号编号无效。"
        case .accountMismatch:
            return "认领结果与登录账号不一致，已中止，未写入任何数据。"
        case .serverMismatch:
            return "该账号空间已绑定另一台服务器，不能混用。"
        case .cannotDeleteDefaultSpace:
            return "默认空间不能删除。"
        case .pendingUploadsRequireConfirmation(let count):
            return "该空间还有 \(count) 项未传完的内容，需要确认后才能删除。"
        case .unsavedDrafts:
            return "还有草稿留在这台 Mac。请取消后重新退出，选择保留草稿。"
        case .accountDeletedLocalCleanupFailed:
            return "服务器已注销账号，本机资料未能全部清除。请退出当前账号，或联系支持处理残留资料。"
        case .corruptSpaceCannotVerifyPending:
            return "无法核对未传完的内容数量，需要明确确认后才能删除。"
        case .targetSpaceNotFound:
            return "目标账号空间不存在。"
        case .defaultSpaceAlreadyBound:
            return "默认空间已绑定单人服务器，拒绝移入多用户账号。"
        case .spaceStorageCorrupted:
            return "本机资料库读取失败，无法继续当前操作。"
        }
    }
}

/// 测试用中断点，用于模拟移入或切换中途进程被杀后的恢复场景。
enum SpaceTestInterrupt: Error {
    case beforePointerFlip
    case afterImportFileCopy
    case afterImportTargetCommit
}

/// 内部错误：切换空间时正在执行的上传被安全中止，队列留待下次继续。
struct SpaceDeactivatedError: LocalizedError {
    var errorDescription: String? { "账号状态已变化，请重试。" }
}

private final class WeakStoreBox {
    weak var store: Store?
    init(_ store: Store) { self.store = store }
}

/// 管理当前活动的账号空间、Store、录音草稿、输入草稿、通知隔离与空间生命周期。
@MainActor
final class AccountSession: ObservableObject {
    let rootDirectory: URL
    let fixture: Bool
    let isolated: Bool
    private(set) var captureDraft: CaptureDraft
    let detailDrafts: DetailDrafts

    @Published private(set) var activeSpace: AccountSpaceID
    @Published private(set) var store: Store
    @Published private(set) var voice: VoiceCapture
    @Published private(set) var authenticating = false
    /// 登录后待用户确认是否移入的默认空间本机内容；保存在 session 上以跨越 `MainView` 重建。
    @Published var pendingDefaultImport: PendingDefaultImport?

    /// 测试可注入假通知中心；为 nil 时在非隔离运行中自动使用系统 UNUserNotificationCenter。
    var notificationScheduler: (any NotificationScheduling)?
    /// 供 AppController 挂接：切换前关闭浮窗、切换后重绑窗口/菜单栏/通知代理。
    var onBeforeSpaceSwitch: (() -> Void)?
    var onAfterSpaceSwitch: ((Store, VoiceCapture) -> Void)?

    /// 按规范化目录路径追踪历史打开过的 Store，切回旧空间前收回旧实例写盘权，防止在途请求覆盖新实例。
    private var openedStores: [URL: WeakStoreBox] = [:]
    private var captureChanges: AnyCancellable?
    private var pendingDraftSave: Task<Void, Never>?
    private var savedDrafts = SpaceDrafts()
    private(set) var switchingSpace = false
    private var deletingAccount = false

    init(rootDirectory: URL, fixture: Bool = false, isolated: Bool = true,
         captureDraft: CaptureDraft? = nil,
         detailDrafts: DetailDrafts? = nil,
         notificationScheduler: (any NotificationScheduling)? = nil) {
        self.rootDirectory = rootDirectory
        self.fixture = fixture
        self.isolated = isolated
        self.captureDraft = captureDraft ?? CaptureDraft()
        self.detailDrafts = detailDrafts ?? DetailDrafts.shared
        self.notificationScheduler = notificationScheduler

        let initialSpace = (try? ActiveSpacePointer.read(under: rootDirectory)) ?? .default
        self.activeSpace = initialSpace
        let dir = initialSpace.directory(under: rootDirectory)
        let initialStore = Store(directory: dir, fixture: fixture && initialSpace == .default,
                                 isolated: isolated, expectedAccountId: initialSpace.accountId)
        self.store = initialStore
        self.voice = VoiceCapture(store: initialStore)
        self.openedStores[dir.standardizedFileURL] = WeakStoreBox(initialStore)
        if initialStore.storageError == nil {
            self.restoreDrafts(for: initialSpace)
        } else {
            self.captureDraft.reset()
            self.detailDrafts.reset()
        }
    }

    /// 列出已存在的多用户账号空间（按 account_id 排序）。
    func listAccountSpaces() -> [AccountSpaceID] {
        let accountsDir = rootDirectory.appendingPathComponent("Accounts", isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: accountsDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        return items.compactMap { url -> AccountSpaceID? in
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir, let id = AccountSpaceID.normalizeAccountId(url.lastPathComponent) else { return nil }
            return .account(id)
        }.sorted { ($0.accountId ?? "") < ($1.accountId ?? "") }
    }

    // MARK: - 协议层入口（登录、认领、刷新账号信息）

    func probeServer(_ server: String) async throws -> ServerHealth {
        let url = try API.endpoint(server)
        return try await API(base: url).fetchHealth()
    }

    func requestEmailCode(server: String, email: String, inviteCode: String? = nil) async throws -> EmailCodeReceipt {
        do {
            let url = try API.endpoint(server)
            return try await API(base: url).requestEmailCode(email: email, inviteCode: inviteCode)
        } catch {
            throw SecretRedaction.sanitizeError(error, secrets: [email, inviteCode])
        }
    }

    func verifyEmailCode(server: String, email: String, code: String,
                         inviteCode: String? = nil) async throws -> EmailVerifyReceipt {
        do {
            let url = try API.endpoint(server)
            return try await API(base: url).verifyEmailCode(email: email, code: code, inviteCode: inviteCode)
        } catch {
            throw SecretRedaction.sanitizeError(error, secrets: [email, code, inviteCode])
        }
    }

    /// 完整邮箱验证码登录：验证验证码 → 用配对码认领（带 `account_isolation: true`）→ 核对 `account_id` → 切入对应账号空间。
    @discardableResult
    func loginWithEmail(server: String, email: String, code: String, inviteCode: String? = nil,
                        deviceName: String,
                        interruptBeforePointerFlip: Bool = false) async throws -> AccountSpaceID {
        guard !authenticating, !switchingSpace else { throw SpaceDeactivatedError() }
        authenticating = true
        defer { authenticating = false }
        let origin = store
        let verified = try await verifyEmailCode(server: server, email: email, code: code, inviteCode: inviteCode)
        guard store === origin, origin.isActiveSpace else { throw SpaceDeactivatedError() }
        do {
            return try await claimAndActivate(
                server: server,
                pairingCode: verified.code,
                expectedAccountId: verified.accountId,
                deviceName: deviceName,
                displayEmail: email,
                interruptBeforePointerFlip: interruptBeforePointerFlip
            )
        } catch {
            throw SecretRedaction.sanitizeError(error, secrets: [email, code, inviteCode, verified.code])
        }
    }

    /// 用配对码认领并进入对应空间。
    /// - 多用户服务带 `account_isolation: true`，按返回的 `account_id` 切入独立空间；若提供了 `expectedAccountId` 且不一致则中止且不写任何数据。
    /// - 单人服务不发送 `account_isolation`，`account_id` 为空时沿用默认空间与现有规则。
    @discardableResult
    func completeLogin(server: String, pairingCode: String, expectedAccountId: String? = nil,
                       deviceName: String,
                       displayEmail: String? = nil,
                       pairingDeviceId: UUID? = nil,
                       interruptBeforePointerFlip: Bool = false) async throws -> AccountSpaceID {
        guard !authenticating, !switchingSpace else { throw SpaceDeactivatedError() }
        authenticating = true
        defer { authenticating = false }
        return try await claimAndActivate(server: server, pairingCode: pairingCode, expectedAccountId: expectedAccountId,
                                         deviceName: deviceName, displayEmail: displayEmail,
                                         pairingDeviceId: pairingDeviceId,
                                         interruptBeforePointerFlip: interruptBeforePointerFlip)
    }

    private func claimAndActivate(server: String, pairingCode: String, expectedAccountId: String?,
                                  deviceName: String, displayEmail: String?,
                                  pairingDeviceId: UUID? = nil,
                                  interruptBeforePointerFlip: Bool) async throws -> AccountSpaceID {
        let origin = store
        let normalizedExpected: String?
        if let expectedAccountId {
            guard let normalized = AccountSpaceID.normalizeAccountId(expectedAccountId) else {
                throw AccountSpaceError.invalidAccountId
            }
            normalizedExpected = normalized
        } else {
            normalizedExpected = nil
        }

        do {
            let url = try API.endpoint(server)
            let client = API(base: url)
            let health = try await client.fetchHealth()
            guard store === origin, origin.isActiveSpace else { throw SpaceDeactivatedError() }
            let isMultiUser = health.loginMethod.isEmail || normalizedExpected != nil

            let candidateDeviceId: UUID
            if let expected = normalizedExpected {
                let targetDir = AccountSpaceID.account(expected).directory(under: rootDirectory)
                let existing = try readExistingLibraryIfPresent(in: targetDir)
                if let boundAccount = existing?.settings.accountId, boundAccount != expected {
                    throw AccountSpaceError.accountMismatch
                }
                if let boundServer = existing?.settings.serverId, boundServer != health.serverId {
                    throw AccountSpaceError.serverMismatch
                }
                candidateDeviceId = existing?.settings.deviceId ?? pairingDeviceId ?? UUID()
            } else if !isMultiUser {
                let defaultDir = AccountSpaceID.default.directory(under: rootDirectory)
                let existing = try readExistingLibraryIfPresent(in: defaultDir)
                if let boundServer = existing?.settings.serverId, boundServer != health.serverId {
                    throw AccountSpaceError.serverMismatch
                }
                if existing?.settings.accountId != nil {
                    throw AccountSpaceError.accountMismatch
                }
                candidateDeviceId = existing?.settings.deviceId ?? pairingDeviceId ?? UUID()
            } else {
                candidateDeviceId = pairingDeviceId ?? UUID()
            }

            if pairingDeviceId != nil { origin.pairingStep = 3 }
            let claim = try await client.claimPairing(
                code: pairingCode,
                deviceId: candidateDeviceId,
                deviceName: deviceName,
                includeAccountIsolation: isMultiUser
            )
            guard store === origin, origin.isActiveSpace else { throw SpaceDeactivatedError() }

            guard claim.serverId == health.serverId else {
                throw ClientFailure(message: "配对响应无法验证。")
            }
            if isMultiUser && claim.accountId == nil { throw AccountSpaceError.accountMismatch }
            if let expected = normalizedExpected {
                guard claim.accountId == expected else {
                    throw AccountSpaceError.accountMismatch
                }
            }

            let targetSpace: AccountSpaceID = claim.accountId.map { .account($0) } ?? .default
            let targetDir = targetSpace.directory(under: rootDirectory)
            let existingTarget = try readExistingLibraryIfPresent(in: targetDir)

            // 二次核对目标空间绑定：绝不允许把不同账号或不同服务器的令牌写入已有空间。
            if let targetAccount = targetSpace.accountId {
                if let boundAccount = existingTarget?.settings.accountId, boundAccount != targetAccount {
                    throw AccountSpaceError.accountMismatch
                }
            } else if existingTarget?.settings.accountId != nil {
                throw AccountSpaceError.accountMismatch
            }
            if let boundServer = existingTarget?.settings.serverId, boundServer != claim.serverId {
                throw AccountSpaceError.serverMismatch
            }

            let oldDeviceId = existingTarget?.settings.deviceId
            let credentials = Credentials(token: claim.token, server: url.absoluteString, accountId: claim.accountId)

            // 1. 先准备目标空间数据与凭证（原子写入）；若此处失败，当前空间与活动指针完全不受影响。
            if targetSpace == activeSpace {
                try CredentialStorage.save(credentials, id: claim.deviceId, directory: isolated ? targetDir : nil)
                guard store.transaction({ db in
                    db.settings.server = url.absoluteString
                    db.settings.serverId = claim.serverId
                    db.settings.accountId = claim.accountId
                    db.settings.deviceId = claim.deviceId
                    db.settings.isPrimary = claim.isPrimaryReminder
                    db.settings.lastReportedPermission = nil
                }) else {
                    throw ClientFailure(message: store.storageError ?? "无法保存连接信息。")
                }
                store.credentials = credentials
                store.authBlocked = false
                store.syncStatus = nil
                store.pairingError = nil
                if let oldDeviceId, oldDeviceId != claim.deviceId, !isolated {
                    try? CredentialStorage.clear(id: oldDeviceId, directory: nil)
                }
            } else {
                try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try FileManager.default.createDirectory(at: targetDir.appendingPathComponent("Audio"),
                                                        withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try CredentialStorage.save(credentials, id: claim.deviceId, directory: isolated ? targetDir : nil)

                var nextLibrary = existingTarget ?? Library()
                if existingTarget == nil {
                    nextLibrary.settings.onboarding = Onboarding()
                    DevicePreferences(from: store.library.settings).apply(to: &nextLibrary.settings)
                }
                nextLibrary.settings.server = url.absoluteString
                nextLibrary.settings.serverId = claim.serverId
                nextLibrary.settings.accountId = claim.accountId
                nextLibrary.settings.deviceId = claim.deviceId
                nextLibrary.settings.isPrimary = claim.isPrimaryReminder
                nextLibrary.settings.lastReportedPermission = nil
                try writeLibraryAtomically(nextLibrary, to: targetDir)

                if let oldDeviceId, oldDeviceId != claim.deviceId, !isolated {
                    try? CredentialStorage.clear(id: oldDeviceId, directory: nil)
                }

                // 登录前位于默认空间且目标为多用户账号时，仅检测候选并挂起确认，绝不自动移入。
                let candidate: PendingDefaultImport? = (activeSpace == .default)
                    ? targetSpace.accountId.flatMap { unboundDefaultImportCandidate(for: $0, email: displayEmail) }
                    : nil

                // 2. 原子切换活动空间指针与内存状态。
                try await switchTo(targetSpace, interruptBeforePointerFlip: interruptBeforePointerFlip)
                if let candidate, activeSpace == targetSpace {
                    pendingDefaultImport = candidate
                }
            }

            if claim.accountId != nil {
                if let info = try? await store.refreshAccount(),
                   let pending = pendingDefaultImport,
                   pending.accountId == info.accountId,
                   (pending.email?.isEmpty ?? true),
                   let serverEmail = info.email, !serverEmail.isEmpty {
                    pendingDefaultImport?.email = serverEmail
                }
            }
            return targetSpace
        } catch {
            throw SecretRedaction.sanitizeError(error, secrets: [pairingCode])
        }
    }

    // MARK: - 空间切换（内存、草稿、录音、通知、浮窗、指针全隔离）

    func switchTo(_ target: AccountSpaceID, interruptBeforePointerFlip: Bool = false) async throws {
        guard !switchingSpace else { throw SpaceDeactivatedError() }
        guard target != activeSpace else { return }
        if case .account(let id) = target {
            guard AccountSpaceID.normalizeAccountId(id) == id else {
                throw AccountSpaceError.invalidAccountId
            }
        }

        try await switchTo(target, keepingDrafts: true, interruptBeforePointerFlip: interruptBeforePointerFlip)
    }

    private func switchTo(_ target: AccountSpaceID, keepingDrafts: Bool, interruptBeforePointerFlip: Bool = false,
                          clearingCredentials: Bool = false) async throws {
        guard !switchingSpace else { throw ClientFailure(message: "正在切换空间，请稍后再试。") }
        switchingSpace = true
        defer { switchingSpace = false }
        // 先保留设备级偏好与当前空间草稿
        if keepingDrafts { try persistDrafts() }
        let devicePrefs = DevicePreferences(from: store.library.settings)
        DevicePreferences.write(devicePrefs, under: rootDirectory)

        // 若目标空间目录已存在且 library.json 损坏，先拒绝或仅在合法时切换；此处保持可进入以便看到存储错误而不丢指针一致性
        if interruptBeforePointerFlip {
            throw SpaceTestInterrupt.beforePointerFlip
        }

        // 指针写不成时，仍留在原空间。写成后同步换掉内存空间，再等待系统通知清理。
        try ActiveSpacePointer.write(target, under: rootDirectory)
        var credentialCleanupError: Error?
        if clearingCredentials {
            do {
                try clearCurrentCredentials()
            } catch {
                if (try? ActiveSpacePointer.write(activeSpace, under: rootDirectory)) != nil { throw error }
                // 无法退回原指针时，内存仍随已提交的指针切换，并在目标空间提示清理失败。
                credentialCleanupError = error
            }
        }

        // 停止当前空间的录音、转写和回放，关闭浮窗与临时文件，撤销在途剪贴板请求。
        voice.prepareForSpaceSwitch()
        onBeforeSpaceSwitch?()
        Clipboard.latestRequest += 1
        removeTempOpenCopies()

        store.deactivate()

        // 清空旧草稿，为目标空间创建新的 Store、录音与随手记对象。
        captureChanges = nil
        pendingDraftSave?.cancel()
        captureDraft.flush = nil
        captureDraft.reset()
        captureDraft = CaptureDraft()
        detailDrafts.reset()
        savedDrafts = SpaceDrafts()

        let targetDir = target.directory(under: rootDirectory)
        if let previous = openedStores[targetDir.standardizedFileURL]?.store {
            previous.revokeDiskOwnership()
        }

        let nextStore = Store(directory: targetDir, fixture: false, isolated: isolated,
                              expectedAccountId: target.accountId)
        if nextStore.storageError == nil {
            var updatedSettings = nextStore.library.settings
            devicePrefs.apply(to: &updatedSettings)
            if updatedSettings != nextStore.library.settings {
                nextStore.updateSettings { devicePrefs.apply(to: &$0) }
            }
        }
        let nextVoice = VoiceCapture(store: nextStore)

        activeSpace = target
        store = nextStore
        voice = nextVoice
        openedStores[targetDir.standardizedFileURL] = WeakStoreBox(nextStore)
        if let pending = pendingDefaultImport, pending.accountId != target.accountId {
            pendingDefaultImport = nil
        }

        // 恢复草稿，重绑 UI 前先清理旧通知。
        if nextStore.storageError == nil { restoreDrafts(for: target) }
        await clearAllShiyeNotifications()
        onAfterSpaceSwitch?(nextStore, nextVoice)
        await nextStore.refreshNotifications(using: notificationScheduler)
        if let credentialCleanupError {
            nextStore.notice = "未能清除原账号在这台 Mac 上的登录凭据。"
            throw credentialCleanupError
        }
    }

    // MARK: - 退出登录与删除空间的三个独立接口（本期不自动调用删除）

    /// 1) 列出指定空间（默认当前空间）还没传完的内容数量。
    func pendingUploadSummary(for space: AccountSpaceID? = nil) throws -> PendingUploadSummary {
        let target = space ?? activeSpace
        let library: Library
        if target == activeSpace {
            if store.storageError != nil { throw AccountSpaceError.corruptSpaceCannotVerifyPending }
            library = store.library
        } else {
            let dir = target.directory(under: rootDirectory)
            library = try readExistingLibraryIfPresent(in: dir) ?? Library()
        }
        let entries = Set((library.intents + library.failedIntents).map(\.entryId))
        let hasDrafts = target == activeSpace
            ? voice.recording || voice.audioId != nil || !captureDraft.snapshot().isEmpty
                || !detailDrafts.replies.isEmpty || !detailDrafts.edits.isEmpty
            : !SpaceDrafts.read(in: target.directory(under: rootDirectory)).isEmpty
        return PendingUploadSummary(
            space: target,
            queuedIntents: library.intents.count,
            failedIntents: library.failedIntents.count,
            pendingEntries: entries.count,
            hasDrafts: hasDrafts
        )
    }

    func pendingUploadCount(for space: AccountSpaceID? = nil) throws -> Int {
        try pendingUploadSummary(for: space).totalPending
    }

    /// 2) 停用当前空间，回到默认空间，数据（记录、待传队列、附件、录音、草稿）原样保留。
    func deactivateCurrentSpace(clearCredentials: Bool = true) async throws {
        guard !switchingSpace, !authenticating else { throw SpaceDeactivatedError() }
        guard activeSpace != .default else {
            if clearCredentials { try clearCurrentCredentials() }
            await clearAllShiyeNotifications()
            await store.refreshNotifications(using: notificationScheduler)
            return
        }
        try await switchTo(.default, keepingDrafts: true, clearingCredentials: clearCredentials)
    }

    private func clearCurrentCredentials() throws {
        guard let deviceId = store.library.settings.deviceId else { return }
        try CredentialStorage.clear(id: deviceId, directory: isolated ? store.directory : nil)
        store.credentials = nil
        store.capabilities = nil
        store.authBlocked = false
    }

    /// 3) 删除某个多用户账号空间。还有未传完内容时必须由调用方明确传入 `confirmPendingUploads: true`，否则拒绝删除。
    func deleteSpace(_ space: AccountSpaceID, confirmPendingUploads: Bool = false) async throws {
        guard case .account(let id) = space, AccountSpaceID.normalizeAccountId(id) == id else {
            throw AccountSpaceError.cannotDeleteDefaultSpace
        }
        let dir = space.directory(under: rootDirectory)
        guard !switchingSpace, !authenticating else { throw SpaceDeactivatedError() }
        if !confirmPendingUploads {
            guard let summary = try? pendingUploadSummary(for: space) else {
                throw AccountSpaceError.corruptSpaceCannotVerifyPending
            }
            if summary.totalPending > 0 {
                throw AccountSpaceError.pendingUploadsRequireConfirmation(count: summary.totalPending)
            }
            if summary.hasDrafts { throw AccountSpaceError.unsavedDrafts }
        }

        let existingDeviceId: UUID? = (space == activeSpace)
            ? store.library.settings.deviceId
            : (try? readExistingLibraryIfPresent(in: dir))?.settings.deviceId

        if pendingDefaultImport?.accountId == id {
            pendingDefaultImport = nil
        }
        if space == activeSpace {
            try await switchTo(.default, keepingDrafts: false)
        }
        if let previous = openedStores[dir.standardizedFileURL]?.store {
            previous.revokeDiskOwnership()
            openedStores.removeValue(forKey: dir.standardizedFileURL)
        }
        if let existingDeviceId { try CredentialStorage.clear(id: existingDeviceId, directory: isolated ? dir : nil) }
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    /// 彻底注销当前多用户账号：严格先等服务端 200 返回并校验 `account_id` 一致，
    /// 才彻底清除本机账号空间与凭证并切回默认空间；任何服务端或网络错误均绝不删除本机数据。
    @discardableResult
    func deleteCurrentAccount(confirm: String = "注销账号", email: String? = nil) async throws -> String {
        guard !deletingAccount, !authenticating, !switchingSpace else { throw SpaceDeactivatedError() }
        guard case .account(let expectedId) = activeSpace else {
            throw AccountSpaceError.cannotDeleteDefaultSpace
        }
        guard let api = store.api else {
            throw ClientFailure(message: "尚未连接服务器，无法注销账号。")
        }
        let origin = store
        let originalToken = store.credentials?.token
        deletingAccount = true
        defer { deletingAccount = false }
        let deletedId: String
        do {
            deletedId = try await api.deleteAccount(confirm: confirm, email: email)
        } catch {
            throw SecretRedaction.sanitizeError(error, secrets: [email, originalToken])
        }
        guard deletedId == expectedId else { throw AccountSpaceError.accountMismatch }
        do {
            guard store === origin, !switchingSpace else { throw SpaceDeactivatedError() }
            origin.authBlocked = true
            try await deleteSpace(.account(expectedId), confirmPendingUploads: true)
            pendingDefaultImport = nil
            return deletedId
        } catch {
            let failure = AccountSpaceError.accountDeletedLocalCleanupFailed
            if store !== origin { store.notice = failure.localizedDescription }
            throw failure
        }
    }

    // MARK: - 默认空间未绑定内容移入账号空间（中断可恢复、重复执行不重复入库、不丢附件；绝不自动调用）

    /// 检测默认空间是否存在未绑定服务器、可提示用户确认移入的本机内容。只读检测，绝不执行移入。
    func unboundDefaultImportCandidate(for accountId: String, email: String? = nil) -> PendingDefaultImport? {
        guard let normalized = AccountSpaceID.normalizeAccountId(accountId) else { return nil }
        let defaultDir = AccountSpaceID.default.directory(under: rootDirectory)
        let defaultLibrary: Library
        if activeSpace == .default {
            guard store.storageError == nil else { return nil }
            defaultLibrary = store.library
        } else {
            guard let decoded = try? readExistingLibraryIfPresent(in: defaultDir) else { return nil }
            defaultLibrary = decoded
        }
        guard defaultLibrary.settings.serverId == nil else { return nil }
        if let defaultDeviceId = defaultLibrary.settings.deviceId,
           (try? CredentialStorage.read(id: defaultDeviceId, directory: isolated ? defaultDir : nil)) != nil {
            return nil
        }
        let movable = defaultLibrary.entries.filter { !$0.deleted }
        guard !movable.isEmpty else { return nil }
        let audioCount = movable.reduce(0) { total, entry in
            let ids = collectFileIDs(for: [entry]).audio
            return total + (ids.isEmpty ? 0 : 1)
        }
        let cleanedEmail = email?.trimmingCharacters(in: .whitespacesAndNewlines)
        return PendingDefaultImport(
            accountId: normalized,
            email: (cleanedEmail?.isEmpty ?? true) ? nil : cleanedEmail,
            itemCount: movable.count,
            audioCount: audioCount
        )
    }

    /// 用户点击「放进这个账号」后执行：移入当前挂起的默认空间内容、清除挂起状态并触发同步。
    @discardableResult
    func confirmDefaultImport() async throws -> DefaultSpaceImportResult? {
        guard let pending = pendingDefaultImport else { return nil }
        let result = try importDefaultSpaceUnboundContent(into: pending.accountId)
        pendingDefaultImport = nil
        if activeSpace == .account(pending.accountId) {
            await store.sync()
        }
        return result
    }

    /// 用户点击「先留在本机」后执行：不移入、不上传，仅清除挂起状态。
    func deferDefaultImport() {
        pendingDefaultImport = nil
    }

    /// 将默认空间中未绑定服务器的内容移入指定多用户账号空间。
    /// - 默认空间已绑定单人服务器（有 `serverId` 或有效本机凭证）时直接拒绝。
    /// - 三阶段顺序执行：复制附件/录音/缩略图 → 原子写入目标 `library.json`（按条目 ID 去重）→ 原子清理默认空间记录与文件。
    @discardableResult
    func importDefaultSpaceUnboundContent(into accountId: String,
                                          interrupt: SpaceTestInterrupt? = nil) throws -> DefaultSpaceImportResult {
        guard let normalized = AccountSpaceID.normalizeAccountId(accountId) else {
            throw AccountSpaceError.invalidAccountId
        }
        let targetSpace = AccountSpaceID.account(normalized)
        let targetDir = targetSpace.directory(under: rootDirectory)
        let defaultDir = AccountSpaceID.default.directory(under: rootDirectory)

        guard FileManager.default.fileExists(atPath: targetDir.path) else {
            throw AccountSpaceError.targetSpaceNotFound
        }
        guard var targetLibrary = try readExistingLibraryIfPresent(in: targetDir) else {
            throw AccountSpaceError.targetSpaceNotFound
        }
        guard targetLibrary.settings.accountId == normalized else {
            throw AccountSpaceError.accountMismatch
        }

        let defaultLibraryOpt: Library?
        if activeSpace == .default {
            if store.storageError != nil { throw AccountSpaceError.spaceStorageCorrupted }
            defaultLibraryOpt = store.library
        } else {
            defaultLibraryOpt = try readExistingLibraryIfPresent(in: defaultDir)
        }
        guard var defaultLibrary = defaultLibraryOpt else {
            return DefaultSpaceImportResult(targetAccountId: normalized, importedEntryCount: 0,
                                            skippedDuplicateCount: 0, copiedFileCount: 0)
        }

        // 默认空间已绑定单人服务器时拒绝移入
        if defaultLibrary.settings.serverId != nil {
            throw AccountSpaceError.defaultSpaceAlreadyBound
        }
        if let defaultDeviceId = defaultLibrary.settings.deviceId,
           (try? CredentialStorage.read(id: defaultDeviceId, directory: isolated ? defaultDir : nil)) != nil {
            throw AccountSpaceError.defaultSpaceAlreadyBound
        }

        let movable = defaultLibrary.entries.filter { !$0.deleted }
        guard !movable.isEmpty else {
            return DefaultSpaceImportResult(targetAccountId: normalized, importedEntryCount: 0,
                                            skippedDuplicateCount: 0, copiedFileCount: 0)
        }
        let movableIds = Set(movable.map(\.id))

        // 阶段 1：先完整拷贝所有引用的录音、附件、缩略图到目标空间（不改任何 JSON，中断可重跑）
        let copiedFileCount = try copyReferencedFiles(for: movable, from: defaultDir, to: targetDir)
        if interrupt == .afterImportFileCopy {
            throw SpaceTestInterrupt.afterImportFileCopy
        }

        // 阶段 2：按条目 ID 与操作 ID 幂等合并进目标空间 `library.json`（原子写入）
        if activeSpace == targetSpace {
            if store.storageError != nil { throw AccountSpaceError.spaceStorageCorrupted }
            targetLibrary = store.library
        }
        let existingIds = Set(targetLibrary.entries.map(\.id))
        var importedCount = 0
        var skippedCount = 0

        for entry in movable {
            if existingIds.contains(entry.id) {
                skippedCount += 1
            } else {
                targetLibrary.entries.append(entry)
                importedCount += 1
            }
            let entryIntents = defaultLibrary.intents.filter { $0.entryId == entry.id }
            let entryFailed = defaultLibrary.failedIntents.filter { $0.entryId == entry.id }
            let existingIntentIds = Set(targetLibrary.intents.map(\.id))
            let existingFailedIds = Set(targetLibrary.failedIntents.map(\.id))

            for intent in entryIntents where !existingIntentIds.contains(intent.id) {
                targetLibrary.intents.append(intent)
            }
            for intent in entryFailed where !existingFailedIds.contains(intent.id) {
                targetLibrary.failedIntents.append(intent)
            }
            // 若旧默认空间中存在没有对应新建意图的本机条目，补一条确定性操作 ID 的新建意图，避免重复移入产生多条
            let hasCreateIntent = targetLibrary.intents.contains {
                $0.entryId == entry.id && $0.action == .upsert && $0.previous == nil
            } || targetLibrary.failedIntents.contains {
                $0.entryId == entry.id && $0.action == .upsert && $0.previous == nil
            }
            if !hasCreateIntent && entry.version == 0 {
                targetLibrary.intents.append(Intent(id: entry.id, action: .upsert, entryId: entry.id,
                                                    entry: entry, previous: nil))
            }
        }

        if activeSpace == targetSpace {
            let committed = store.transaction { db in db = targetLibrary }
            guard committed else { throw AccountSpaceError.spaceStorageCorrupted }
        } else {
            try writeLibraryAtomically(targetLibrary, to: targetDir)
        }

        if interrupt == .afterImportTargetCommit {
            throw SpaceTestInterrupt.afterImportTargetCommit
        }

        // 阶段 3：目标空间已安全落盘后，再原子移除默认空间里的已移入条目与意图，最后清理原附件文件
        let prefixes = Set(movableIds.map { $0.wire + ":" })
        defaultLibrary.entries.removeAll { movableIds.contains($0.id) }
        defaultLibrary.intents.removeAll { movableIds.contains($0.entryId) }
        defaultLibrary.failedIntents.removeAll { movableIds.contains($0.entryId) }
        for id in movableIds {
            defaultLibrary.conflicts.removeValue(forKey: id.wire)
            defaultLibrary.conflictPatches?[id.wire] = nil
        }
        defaultLibrary.notifiedPlans = defaultLibrary.notifiedPlans.filter { key, _ in
            !prefixes.contains(where: { key.hasPrefix($0) })
        }

        if activeSpace == .default {
            let committed = store.transaction { db in db = defaultLibrary }
            guard committed else { throw AccountSpaceError.spaceStorageCorrupted }
        } else {
            try writeLibraryAtomically(defaultLibrary, to: defaultDir)
        }

        removeMigratedSourceFiles(for: movable, remainingEntries: defaultLibrary.entries, in: defaultDir)

        return DefaultSpaceImportResult(
            targetAccountId: normalized,
            importedEntryCount: importedCount,
            skippedDuplicateCount: skippedCount,
            copiedFileCount: copiedFileCount
        )
    }

    // MARK: - 内部辅助

    func persistDrafts() throws {
        pendingDraftSave?.cancel()
        let snapshot = SpaceDrafts(
            capture: captureDraft.snapshot(),
            replies: Dictionary(uniqueKeysWithValues: detailDrafts.replies.map { ($0.key.wire, $0.value) }),
            edits: Dictionary(uniqueKeysWithValues: detailDrafts.edits.map { ($0.key.wire, $0.value) })
        )
        do {
            if store.storageError != nil {
                // 校验失败的目录可能属于其他账号，不能碰里面的草稿，也不能丢掉本次输入。
                guard snapshot.isEmpty else { throw AccountSpaceError.spaceStorageCorrupted }
            } else if snapshot != savedDrafts {
                try SpaceDrafts.write(snapshot, in: store.directory)
                savedDrafts = snapshot
            }
            if captureDraft.persistenceFailed { captureDraft.persistenceFailed = false }
        } catch {
            if !captureDraft.persistenceFailed { captureDraft.persistenceFailed = true }
            throw ClientFailure(message: "草稿没存进这台 Mac，输入还留在编辑框里。")
        }
    }

    private func restoreDrafts(for space: AccountSpaceID) {
        captureDraft.reset()
        detailDrafts.reset()
        let loaded = SpaceDrafts.read(in: space.directory(under: rootDirectory))
        savedDrafts = loaded
        captureDraft.restore(loaded.capture)
        for (key, value) in loaded.replies {
            if let uuid = UUID(uuidString: key) { detailDrafts.replies[uuid] = value }
        }
        for (key, value) in loaded.edits {
            if let uuid = UUID(uuidString: key) { detailDrafts.edits[uuid] = value }
        }
        let draft = captureDraft
        draft.flush = { [weak self, weak draft] in
            guard let self, let draft, self.captureDraft === draft else { return }
            try? self.persistDrafts()
        }
        captureChanges = draft.objectWillChange.sink { [weak self, weak draft] in
            guard let self else { return }
            self.pendingDraftSave?.cancel()
            self.pendingDraftSave = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let draft else { return }
                draft.flush?()
            }
        }
    }

    private func clearAllShiyeNotifications() async {
        guard let center = activeNotificationCenter() else { return }
        let pending = await center.pending().filter { Store.notificationEntryId($0) != nil }
        let delivered = await center.delivered().filter { Store.notificationEntryId($0) != nil }
        let all = Array(Set(pending + delivered))
        if !all.isEmpty { center.remove(all) }
    }

    private func activeNotificationCenter() -> (any NotificationScheduling)? {
        if let notificationScheduler { return notificationScheduler }
        guard !fixture, !isolated, Bundle.main.bundleIdentifier != nil else { return nil }
        return SystemNotifications(center: UNUserNotificationCenter.current())
    }

    private func removeTempOpenCopies() {
        let folder = Clipboard.openCopiesDirectory(isolatedUnder: isolated ? store.directory : nil)
        if FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func readExistingLibraryIfPresent(in directory: URL) throws -> Library? {
        let file = directory.appendingPathComponent("library.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do {
            return try JSONDecoder().decode(Library.self, from: Data(contentsOf: file))
        } catch {
            throw AccountSpaceError.spaceStorageCorrupted
        }
    }

    private func writeLibraryAtomically(_ library: Library, to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent("library.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(library).write(to: file, options: .atomic)
    }

    private func collectFileIDs(for entries: [Entry]) -> (audio: Set<UUID>, attachments: Set<UUID>) {
        var audio: Set<UUID> = []
        var attachments: Set<UUID> = []
        for entry in entries {
            if let aid = entry.audioId { audio.insert(aid) }
            for att in entry.attachments ?? [] {
                if att.kind == "audio" { audio.insert(att.id) }
                attachments.insert(att.id)
            }
            for msg in entry.messages {
                for att in msg.attachments ?? [] {
                    if att.kind == "audio" { audio.insert(att.id) }
                    attachments.insert(att.id)
                }
            }
        }
        return (audio, attachments)
    }

    private func copyReferencedFiles(for entries: [Entry], from sourceDir: URL, to targetDir: URL) throws -> Int {
        let ids = collectFileIDs(for: entries)
        var copied = 0
        for id in ids.audio {
            let src = sourceDir.appendingPathComponent("Audio").appendingPathComponent("\(id.wire).m4a")
            let dst = targetDir.appendingPathComponent("Audio").appendingPathComponent("\(id.wire).m4a")
            if try copyFileAtomicallyIfPresent(from: src, to: dst) { copied += 1 }
        }
        for id in ids.attachments {
            let srcAtt = sourceDir.appendingPathComponent("Attachments").appendingPathComponent(id.wire)
            let dstAtt = targetDir.appendingPathComponent("Attachments").appendingPathComponent(id.wire)
            if try copyFileAtomicallyIfPresent(from: srcAtt, to: dstAtt) { copied += 1 }

            let srcThumb = sourceDir.appendingPathComponent("Thumbnails").appendingPathComponent("\(id.wire).jpg")
            let dstThumb = targetDir.appendingPathComponent("Thumbnails").appendingPathComponent("\(id.wire).jpg")
            if try copyFileAtomicallyIfPresent(from: srcThumb, to: dstThumb) { copied += 1 }
        }
        return copied
    }

    private func copyFileAtomicallyIfPresent(from src: URL, to dst: URL) throws -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: src.path) else { return false }
        if fm.fileExists(atPath: dst.path) { return false }
        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let data = try Data(contentsOf: src, options: .mappedIfSafe)
        try data.write(to: dst, options: .atomic)
        return true
    }

    private func removeMigratedSourceFiles(for migrated: [Entry], remainingEntries: [Entry], in sourceDir: URL) {
        let migratedIDs = collectFileIDs(for: migrated)
        let keptIDs = collectFileIDs(for: remainingEntries)
        let fm = FileManager.default
        for id in migratedIDs.audio where !keptIDs.audio.contains(id) {
            try? fm.removeItem(at: sourceDir.appendingPathComponent("Audio").appendingPathComponent("\(id.wire).m4a"))
        }
        for id in migratedIDs.attachments where !keptIDs.attachments.contains(id) {
            try? fm.removeItem(at: sourceDir.appendingPathComponent("Attachments").appendingPathComponent(id.wire))
            try? fm.removeItem(at: sourceDir.appendingPathComponent("Thumbnails").appendingPathComponent("\(id.wire).jpg"))
        }
    }
}
