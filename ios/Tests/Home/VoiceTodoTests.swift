import XCTest
@testable import Fubiao

@MainActor
final class AttachmentFilesTests: XCTestCase {
    private let attachment = FakeMedia.attachment("合同.pdf", kind: .file)

    func testDownloadFailureCanBeRetried() async {
        let service = FakePairingSync()
        await service.fail(FakePairingSync.Refused())
        let files = AttachmentFiles(media: nil, sync: service)
        var reloads = 0
        files.onDownloaded = { reloads += 1 }

        let first = await files.url(for: attachment, missing: true)
        XCTAssertNil(first)
        XCTAssertEqual(files.failed, [attachment.id])
        XCTAssertTrue(files.downloading.isEmpty)
        XCTAssertEqual(reloads, 0)

        await service.fail(nil)
        let second = await files.url(for: attachment, missing: true)
        XCTAssertNotNil(second)
        XCTAssertTrue(files.failed.isEmpty)
        XCTAssertEqual(reloads, 1)
    }

    func testLocalOriginalDoesNotReload() async {
        let files = AttachmentFiles(media: nil, sync: FakePairingSync())
        var reloads = 0
        files.onDownloaded = { reloads += 1 }
        let url = await files.url(for: attachment, missing: false)
        XCTAssertNotNil(url)
        XCTAssertEqual(reloads, 0)
    }

    func testPreviewCopyKeepsTheNameAndLeavesTheOriginalAlone() throws {
        let original = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("原件".utf8).write(to: original)
        defer { try? FileManager.default.removeItem(at: original) }

        let copy = try AttachmentFiles.previewCopy(of: original, named: "报价/二版.pdf", id: UUID())
        XCTAssertEqual(copy.lastPathComponent, "报价_二版.pdf")
        try Data("画了几笔".utf8).write(to: copy)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "原件")

        let dots = try AttachmentFiles.previewCopy(of: original, named: "..", id: UUID())
        XCTAssertEqual(dots.lastPathComponent, "附件")
    }
}

@MainActor
final class VoiceTodoTests: XCTestCase {
    private func proposal(_ action: String, pending: Bool = false) -> InboxVoiceProposal {
        InboxVoiceProposal(id: UUID(), sourceItemID: UUID(), action: action, excerpt: "改到周五", targetID: UUID(), targets: [],
                           currentReminderAt: nil, proposedReminderAt: nil, proposedStatus: nil, note: "带上合同",
                           needsTimeInput: false, reason: nil, revision: 1, sourceRevision: 1, targetVersion: nil,
                           reminderVersion: nil, pending: pending)
    }

    func testUnknownActionsCannotBeApplied() {
        XCTAssertNil(VoiceTodoText.verb("merge"))
        XCTAssertNil(VoiceTodoText.verb("select_target"))
        XCTAssertEqual(VoiceTodoText.change(proposal("merge"), dates: HomeFixture.dates), "这个版本还认不出的改动：merge")
        XCTAssertEqual(VoiceTodoText.change(proposal("append_note"), dates: HomeFixture.dates), "补一句：带上合同")
    }

    func testListSaysWhenAChangeWaitsForTheUser() {
        var item = HomeFixture.item("给妈妈打电话", kind: .task)
        item.proposals = [proposal("complete", pending: true)]
        XCTAssertEqual(HomeList.reminderNote(item, now: .distantPast), "")
        item.proposals = [proposal("complete")]
        XCTAssertEqual(HomeList.reminderNote(item, now: .distantPast), "有一处改动等你确认")
        item.proposals = [proposal("complete"), proposal("drop")]
        XCTAssertEqual(HomeList.reminderNote(item, now: .distantPast), "有 2 处改动等你确认")
        item.proposals = []
        item.taskStatus = "paused"
        XCTAssertEqual(HomeList.row(item, dates: HomeFixture.dates).excerpt, "这件事先放着")
    }

    func testRefusedChoiceExplainsAndReloads() async {
        let service = FakePairingSync(SyncFixture.connected())
        let model = SyncModel(service: service)
        var reloads = 0
        model.onRecordsChanged = { reloads += 1 }
        await service.fail(InboxActionError.changed)

        let done = await model.act { try await $0.retryTranscription(itemID: UUID()) }
        XCTAssertFalse(done)
        XCTAssertEqual(model.problem, InboxActionError.changed.errorDescription)
        XCTAssertEqual(reloads, 1)
    }
}

final class TitleTests: XCTestCase {
    private func row(_ text: String, title: String?, kind: InboxKind = .note) -> HomeRow {
        var item = HomeFixture.item(text, kind: kind)
        item.title = title
        return HomeList.row(item, dates: HomeFixture.dates)
    }

    func testGivenTitleWinsAndIsNotRepeated() {
        let article = row("https://example.com/a", title: "潮汐怎么形成", kind: .article)
        XCTAssertEqual(article.title, "潮汐怎么形成")
        XCTAssertEqual(article.excerpt, "example.com")
        let bare = row("https://example.com/a", title: nil, kind: .article)
        XCTAssertEqual(bare.title, "example.com")
        XCTAssertEqual(bare.excerpt, "", "大字已经是域名")

        XCTAssertEqual(row("周末计划\n去爬山", title: "周末计划").excerpt, "去爬山")
        XCTAssertEqual(row("周末计划去爬山，然后吃火锅", title: "周末计划去爬山…").excerpt, "")
        XCTAssertEqual(row("第一行\n第二行", title: "另起的标题").excerpt, "第一行 第二行")
        XCTAssertEqual(row("第一行\n第二行", title: "  ").title, "第一行")
    }

    func testPlaceholderVoiceTitleGivesWayToTheDuration() {
        var item = HomeFixture.item("", kind: .note)
        item.title = "语音记录"
        item.attachments = [FakeMedia.attachment(milliseconds: 12_000)]
        XCTAssertEqual(HomeList.title(of: item), "录音 0:12")
    }

    func testSearchFindsTheGivenTitle() {
        var item = HomeFixture.item("https://example.com/a", kind: .article)
        item.title = "潮汐怎么形成"
        XCTAssertEqual(HomeList.search([item], query: "潮汐", dates: HomeFixture.dates).map(\.title), ["潮汐怎么形成"])
    }
}
