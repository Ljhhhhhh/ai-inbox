#if os(iOS) && ACCEPTANCE
import SwiftUI
import UserNotifications
import Security

/// 账号流程还没有界面时的验收入口：`ios/acceptance_account.py` 用环境变量给出步骤，应用照做、
/// 写一份结果然后退出。走的是正式的 `LibraryHost`、钥匙串、系统通知和 App Group。只在 acceptance 包里。
struct AccountScenarioView: View {
    static var steps: [String]? {
        ProcessInfo.processInfo.environment["FUBIAO_SCENARIO"]?.split(separator: ",").map(String.init)
    }

    var body: some View {
        Text("验收场景运行中")
            .task {
                await AccountScenario().run(Self.steps ?? [])
                exit(0)
            }
    }
}

@MainActor private final class AccountScenario {
    private let environment = ProcessInfo.processInfo.environment
    private var signedIn: [String: String] = [:]  // 场景里的名字 -> 账号编号
    private let appID = "app.fubiao.ios.acceptance"

    func run(_ steps: [String]) async {
        var failure: String?
        for step in steps {
            do { try await perform(step) } catch { failure = step + ": " + String(describing: error); break }
        }
        var report = await report()
        report["error"] = failure
        report["signedIn"] = signedIn
        if let path = environment["FUBIAO_REPORT"],
           let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted]) {
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    private func email(_ name: String) -> String { name + "@example.invalid" }

    private func perform(_ step: String) async throws {
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        let value = parts.count > 1 ? parts[1] : ""
        if parts[0] == "reset" { return try reset() }  // 要在资料库打开之前
        if parts[0] == "permission" {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            return
        }
        let accounts = try LibraryHost.shared.accounts()
        switch parts[0] {
        case "accessibility": try await AccessibilityFixture.seed()
        case "login": try await signIn(accounts, value)
        case "loose": _ = try await importOriginal(value)  // 只导入，没收进记录和草稿
        case "edit":  // 一条记录改到一半
            let library = try await LibraryHost.shared.library()
            guard let item = try await library.store.load().items.first(where: { $0.text == value }) else {
                throw CocoaError(.fileNoSuchFile)
            }
            var edit = EditDraft()
            edit.set(.note, "改到一半:" + value, of: item)
            edit.store(item.id, in: library.local)
        case "talk":  // 一条记录的对话里打了一半的话，带一个还没发出的附件
            let library = try await LibraryHost.shared.library()
            guard let item = try await library.store.load().items.first(where: { $0.text == value }) else {
                throw CocoaError(.fileNoSuchFile)
            }
            let original = try await importOriginal("对话:" + value)
            _ = try await library.store.editChatDraft(item.id, .text("没发的话:" + value))
            _ = try await library.store.editChatDraft(item.id, .attach(original))
        case "capture", "draft":
            let library = try await LibraryHost.shared.library()
            let original = try await importOriginal(value)
            var draft = InboxDraft(text: value, attachments: [original])
            if parts[0] == "draft" {
                try await library.store.saveDraft(draft)
            } else {
                draft.reminderAt = Date().addingTimeInterval(86_400)
                _ = try await library.store.apply(.capture(id: UUID(), draft: draft))
            }
        case "pair":  // 自建服务器的配对，升级验收用
            guard let address = environment["FUBIAO_SERVER"], let code = environment["FUBIAO_PAIR_CODE"] else {
                throw CocoaError(.fileNoSuchFile)
            }
            let sync = try await LibraryHost.shared.library().sync
            let preview = try await sync.previewPairing(address: address, code: code)
            _ = try await sync.confirmPairing(preview, deviceName: "验收模拟器", enableReminders: true)
        case "allow": _ = try await LibraryHost.shared.library().sync.setAuthorization(.allowStorageOnly)
        case "consent":  // 允许服务器处理，提炼和问浮标才是开着的
            let sync = try await LibraryHost.shared.library().sync
            guard let offer = try await sync.status().processingOffer else { throw CocoaError(.featureUnsupported) }
            _ = try await sync.allowProcessing(offer)
        case "store": try await StoreFixture.seed()  // 商店截图的虚构资料
        case "sync":
            try await Task.sleep(for: .seconds(5))  // 撤销期过后才发送
            _ = try await LibraryHost.shared.library().sync.syncNow()
        case "move": _ = try await accounts.moveLocalContent()
        case "logout": _ = try await accounts.signOut(leavingPendingOnDevice: true)
        case "logoutclean":
            let result = try await accounts.signOut(leavingPendingOnDevice: false)
            guard case .signedOut = result else { throw CocoaError(.userCancelled) }
        case "delete":
            let result = try await accounts.deleteAccount(confirmation: "注销账号", email: email(value))
            guard result == .deleted else { throw CocoaError(.userCancelled) }
        case "share":  // 替分享扩展写交接件：扩展读同一份状态决定归哪个空间
            let handoff = try ShareHandoff.configured()
            // `FUBIAO_SHARE_FOR` 模拟换账号之前就读过状态、之后才写完的扩展。
            let space = environment["FUBIAO_SHARE_FOR"].flatMap(UUID.init(uuidString:)).map { AccountSpaceID.account($0).key }
            try handoff.commit(ShareManifest(id: UUID(), library: handoff.library, capturedAt: Date(), texts: [value],
                                             space: space))
        case "import": _ = await (try await LibraryHost.shared.library()).importer?.run()
        case "wait": try await Task.sleep(for: .seconds(3))
        default: throw CocoaError(.featureUnsupported)
        }
    }

    private func importOriginal(_ value: String) async throws -> InboxAttachment {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(("原件:" + value).utf8).write(to: file)
        return try await LibraryHost.shared.library().media.importFile(file, id: UUID(), kind: .file, filename: "原件.txt",
                                                                       mimeType: "text/plain")
    }

    private func signIn(_ accounts: any AccountAccess, _ name: String) async throws {
        guard let address = environment["FUBIAO_SERVER"], let mail = environment["FUBIAO_MAIL"] else {
            throw CocoaError(.fileNoSuchFile)
        }
        let invite = environment["FUBIAO_INVITE_" + name]
        let file = URL(fileURLWithPath: mail).appendingPathComponent("code-" + email(name))
        try? FileManager.default.removeItem(at: file)
        let server = try await accounts.probe(address: address)
        _ = try await accounts.requestEmailCode(server, email: email(name), inviteCode: invite)
        var code: String?
        for _ in 0..<200 where code == nil {
            code = try? String(contentsOf: file, encoding: .utf8)
            if code == nil { try await Task.sleep(for: .milliseconds(50)) }
        }
        let account = try await accounts.signIn(server, email: email(name), code: code ?? "", inviteCode: invite,
                                                deviceName: "验收模拟器", enableReminders: true)
        signedIn[name] = account.accountID.uuidString.lowercased()
    }

    private var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fubiao/acceptance", isDirectory: true)
    }

    private func reset() throws {
        try? FileManager.default.removeItem(at: support)
        if let handoff = try? ShareHandoff.configured() { try? FileManager.default.removeItem(at: handoff.root) }
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: appID + ".sync.v1"] as CFDictionary)
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
    }

    /// 钥匙串里只列条目名（服务器/账号/设备），不读令牌。
    private func keychain() -> [String] {
        var result: CFTypeRef?
        let query = [kSecClass: kSecClassGenericPassword, kSecAttrService: appID + ".sync.v1",
                     kSecReturnAttributes: true, kSecMatchLimit: kSecMatchLimitAll] as CFDictionary
        guard SecItemCopyMatching(query, &result) == errSecSuccess, let found = result as? [[String: Any]] else { return [] }
        return found.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }

    private func content(_ store: SQLiteInboxStore, _ attachments: [InboxAttachment]) async -> String {
        guard let first = attachments.first else { return "" }
        guard let url = try? await store.localMediaFile(first),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "MISSING" }
        return text
    }

    private func report() async -> [String: Any] {
        var report: [String: Any] = [:]
        do {
            let accounts = try LibraryHost.shared.accounts()
            let library = try await LibraryHost.shared.library()
            try await Task.sleep(for: .seconds(2))  // 重启后的续移和通知重新登记在后台做
            let account = await accounts.signedInAccount()
            report["space"] = account?.accountID.uuidString.lowercased() ?? "default"
            report["needsSignIn"] = account?.needsSignIn ?? false
            let snapshot = try await library.store.load()
            var records: [[String: String]] = []
            for item in snapshot.items + snapshot.archived {
                records.append(["text": item.text, "original": await content(library.store, item.attachments)])
            }
            report["records"] = records.sorted { $0["text"]! < $1["text"]! }
            var edits: [String: String] = [:]
            for item in snapshot.items + snapshot.archived {
                if let note = EditDraft.load(item.id, from: library.local).values[.note] { edits[item.text] = note }
            }
            report["edits"] = edits
            var talks: [String: [String]] = [:]
            for item in snapshot.items + snapshot.archived {
                let talk = try await library.store.chatDraft(item.id)
                guard !talk.text.isEmpty || !talk.attachments.isEmpty else { continue }
                var held = [talk.text]
                for one in talk.attachments { held.append(await content(library.store, [one])) }
                talks[item.text] = held
            }
            report["talks"] = talks
            var loose: [String] = []
            for one in try await library.media.recoverableMedia() { loose.append(await content(library.store, [one.attachment])) }
            report["loose"] = loose.sorted()
            report["draft"] = snapshot.draft.text
            report["draftOriginal"] = await content(library.store, snapshot.draft.attachments)
            let pending = try await accounts.pendingUploads()
            report["pendingRecords"] = pending.records
            report["recoverable"] = loose.count
        } catch { report["reportError"] = String(describing: error) }
        let files = FileManager.default
        report["accountFolders"] = ((try? files.contentsOfDirectory(atPath: support.appendingPathComponent("accounts").path)) ?? []).sorted()
        report["trash"] = files.fileExists(atPath: support.appendingPathComponent("trash").path)
        let pointer = (try? Data(contentsOf: support.appendingPathComponent("space.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        report["moving"] = pointer?["moving"] as? String ?? ""
        report["removing"] = pointer?["removing"] as? [String] ?? []
        report["keychain"] = keychain()
        report["notifications"] = await UNUserNotificationCenter.current().pendingNotificationRequests().map(\.identifier).sorted()
        if let handoff = try? ShareHandoff.configured() {
            report["handoffEntries"] = (try? handoff.entries().count) ?? 0
        }
        return report
    }
}
#endif
