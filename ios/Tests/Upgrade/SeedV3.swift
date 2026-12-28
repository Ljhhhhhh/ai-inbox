// 库版本 3（1a3275c）：在版本 2 的基础上有附件、带附件的草稿和带文件的第二版分享交接件。
import XCTest
@testable import Fubiao

final class UpgradeSeedTests: XCTestCase {
    private func open() throws -> SQLiteInboxStore {
        try SQLiteInboxStore(file: Seed.database(), reminders: AppleReminderCenter(),
                             notificationPrefix: Seed.appID + ".reminder.", handoff: nil)
    }

    private func draft(_ media: InboxMediaService, _ name: String) async throws -> InboxDraft {
        let text = Seed.text(name)
        let original = try await media.importFile(try Seed.original(text), id: UUID(), kind: .file,
                                                  filename: "原件.txt", mimeType: "text/plain")
        return InboxDraft(text: text, attachments: [original])
    }

    private func capture(_ store: SQLiteInboxStore, _ media: InboxMediaService, _ name: String,
                         remind: Bool = false) async throws -> String {
        var value = try await draft(media, name)
        if remind { value.reminderAt = Date().addingTimeInterval(86_400) }
        _ = try await store.apply(.capture(id: UUID(), draft: value))
        return value.text
    }

    func testSeed() async throws {
        try await Seed.prepare()
        let store = try open()
        let media = InboxMediaService(store: store)
        let sync = InboxSyncService(store: store, credentialScope: Seed.appID)
        let preview = try await sync.previewPairing(address: Seed.environment["FUBIAO_SEED_SERVER"]!,
                                                    code: Seed.environment["FUBIAO_SEED_CODE"]!)
        _ = try await sync.confirmPairing(preview, deviceName: "升级测试机", enableReminders: true)
        _ = try await sync.setAuthorization(.allowStorageOnly)
        var records: [String: String] = [:]
        let sent = try await capture(store, media, "已传")
        try await Task.sleep(for: .seconds(6))  // 撤销期过后才发送
        _ = try await sync.syncNow()
        records[sent] = "原件:" + sent
        for (name, remind) in [("有提醒", true), ("无提醒", false)] {
            let text = try await capture(store, media, name, remind: remind)
            records[text] = "原件:" + text
        }
        let kept = try await draft(media, "草稿")
        try await store.saveDraft(kept)

        let handoff = ShareHandoff(root: Seed.handoffRoot, library: Seed.library)
        let shared = Seed.text("分享"), id = UUID()
        let file = try handoff.stage(try Seed.original(shared), submission: id, kind: "file",
                                     filename: "原件.txt", mimeType: "text/plain")
        try handoff.commit(ShareManifest(id: id, library: Seed.library, capturedAt: Date(), texts: [shared], files: [file]))
        _ = try await store.resumeReminders()
        try await Seed.finish(["records": records, "synced": [sent], "draft": kept.text,
                               "draftOriginal": "原件:" + kept.text, "share": [shared: "原件:" + shared]])
    }

    func testRefusesNewer() async throws {
        try await Seed.prepare()
        XCTAssertThrowsError(try open())
        try await Seed.finish([:])
    }
}
