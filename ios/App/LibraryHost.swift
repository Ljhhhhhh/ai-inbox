#if os(iOS)
import Foundation

/// 当前空间的那一套对象。收到 `.accountSpaceChanged` 后整套丢掉，重新向 `LibraryHost` 取。
struct LocalLibrary {
    let space: AccountSpaceID
    let store: SQLiteInboxStore
    let media: InboxMediaService
    let handoff: ShareHandoff?
    let importer: ShareImporter?
    let sync: any PairingSync
    /// 页面草稿放这里，传给 `FubiaoHome(local:)`。默认空间是 `.standard`，账号空间是自己的 suite。
    let local: UserDefaults
}

/// 界面和通知动作共用这一份资料库。打不开不记住失败，下次再试。
@MainActor final class LibraryHost {
    static let shared = LibraryHost()
    private var opened: (spaces: AccountSpaces, handoff: ShareHandoff?)?

    private func open() throws -> (spaces: AccountSpaces, handoff: ShareHandoff?) {
        if let opened { return opened }
        let bundle = Bundle.main
        guard let profile = LocalProfile.current, bundle.bundleIdentifier == profile.appID,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil || profile == .acceptance
        else { throw StoreError.invalidConfiguration }
        let fm = FileManager.default
        let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let root = support.appendingPathComponent("Fubiao/" + profile.rawValue, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var environment = SpaceEnvironment(root: root, appID: profile.appID, reminders: AppleReminderCenter(),
                                           credentials: { KeychainSyncCredentials(scope: profile.appID, account: $0) },
                                           temporary: FileManager.default.temporaryDirectory)
        environment.handoff = try? ShareHandoff.configured()  // 交接件只由 ShareImporter 导入
        environment.allowLoopback = profile == .acceptance
        environment.appVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1"
        let journal = ReminderJournal.app(profile.appID)
        environment.removed = { journal.purge($0) }
        let value = (spaces: AccountSpaces(environment), handoff: environment.handoff)
        opened = value
        return value
    }

    /// 登录、退出、注销、导出和移入。
    func accounts() throws -> any AccountAccess { try open().spaces }

    func library() async throws -> LocalLibrary {
        let (spaces, handoff) = try open()
        let library = try await spaces.library()
        return LocalLibrary(space: library.space, store: library.store, media: library.media, handoff: handoff,
                            importer: library.importer, sync: library.sync,
                            local: library.suite.map { UserDefaults(suiteName: $0)! } ?? .standard)
    }
}
#endif
