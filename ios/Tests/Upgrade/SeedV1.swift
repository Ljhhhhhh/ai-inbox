// 库版本 1（502cbf1）：还没有配对和附件。
import XCTest
@testable import Fubiao

final class UpgradeSeedTests: XCTestCase {
    private func open() throws -> SQLiteInboxStore {
        try SQLiteInboxStore(file: Seed.database(), reminders: AppleReminderCenter(),
                             notificationPrefix: Seed.appID + ".reminder.", handoff: nil)
    }

    func testSeed() async throws {
        try await Seed.prepare()
        let store = try open()
        var records: [String: String] = [:]
        for (name, remind) in [("有提醒", true), ("无提醒", false)] {
            var draft = InboxDraft(text: Seed.text(name))
            if remind { draft.reminderAt = Date().addingTimeInterval(86_400) }
            _ = try await store.apply(.capture(id: UUID(), draft: draft))
            records[draft.text] = ""
        }
        try await store.saveDraft(InboxDraft(text: Seed.text("草稿")))
        try ShareHandoff(root: Seed.handoffRoot, library: Seed.library).publish(
            ShareEnvelope(version: 1, id: UUID(), library: Seed.library, capturedAt: Date(), text: Seed.text("分享")))
        _ = try await store.resumeReminders()
        try await Seed.finish(["records": records, "synced": [String](), "draft": Seed.text("草稿"),
                               "draftOriginal": "", "share": [Seed.text("分享"): ""]])
    }

    func testRefusesNewer() async throws {
        try await Seed.prepare()
        XCTAssertThrowsError(try open())
        try await Seed.finish([:])
    }
}
