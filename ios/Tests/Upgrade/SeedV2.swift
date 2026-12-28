// 库版本 2（83c1f5b）：已配对、允许同步，有传过的和待传的记录，还没有附件。
import XCTest
@testable import Fubiao

final class UpgradeSeedTests: XCTestCase {
    private func open() throws -> SQLiteInboxStore {
        try SQLiteInboxStore(file: Seed.database(), reminders: AppleReminderCenter(),
                             notificationPrefix: Seed.appID + ".reminder.", handoff: nil)
    }

    private func capture(_ store: SQLiteInboxStore, _ name: String, remind: Bool = false) async throws -> String {
        var draft = InboxDraft(text: Seed.text(name))
        if remind { draft.reminderAt = Date().addingTimeInterval(86_400) }
        _ = try await store.apply(.capture(id: UUID(), draft: draft))
        return draft.text
    }

    func testSeed() async throws {
        try await Seed.prepare()
        let store = try open()
        let sync = InboxSyncService(store: store, credentialScope: Seed.appID)
        let preview = try await sync.previewPairing(address: Seed.environment["FUBIAO_SEED_SERVER"]!,
                                                    code: Seed.environment["FUBIAO_SEED_CODE"]!)
        _ = try await sync.confirmPairing(preview, deviceName: "升级测试机", enableReminders: true)
        _ = try await sync.setAuthorization(.allowStorageOnly)
        let sent = try await capture(store, "已传")
        try await Task.sleep(for: .seconds(6))  // 撤销期过后才发送
        _ = try await sync.syncNow()
        var records = [sent: ""]
        records[try await capture(store, "有提醒", remind: true)] = ""
        records[try await capture(store, "无提醒")] = ""
        try await store.saveDraft(InboxDraft(text: Seed.text("草稿")))
        try ShareHandoff(root: Seed.handoffRoot, library: Seed.library).publish(
            ShareEnvelope(version: 1, id: UUID(), library: Seed.library, capturedAt: Date(), text: Seed.text("分享")))
        _ = try await store.resumeReminders()
        try await Seed.finish(["records": records, "synced": [sent], "draft": Seed.text("草稿"),
                               "draftOriginal": "", "share": [Seed.text("分享"): ""]])
    }

    func testRefusesNewer() async throws {
        try await Seed.prepare()
        XCTAssertThrowsError(try open())
        try await Seed.finish([:])
    }
}
