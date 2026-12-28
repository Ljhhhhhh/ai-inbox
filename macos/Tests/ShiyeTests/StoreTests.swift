import AVFoundation
import CryptoKit
import Foundation
import XCTest
import UserNotifications
@testable import Shiye

final class StoreTests: XCTestCase {
    private func profile() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("shiye-test-\(UUID().wire)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    @MainActor
    func testComposerKeepsPlaceAndLandsOnNewRecord() throws {
        let store = Store(directory: try profile(), isolated: true)
        XCTAssertTrue(store.capture("先记一条", kind: .note, audioId: nil, thoughtful: false))
        let first = try XCTUnwrap(store.current?.id)

        store.compose()
        XCTAssertTrue(store.composing)
        XCTAssertEqual(store.selection, first)
        store.select(first)
        XCTAssertFalse(store.composing)

        store.compose()
        store.navigate(.review)
        XCTAssertFalse(store.composing)

        store.compose()
        XCTAssertTrue(store.capture("要不要做夜班清单", kind: .idea, audioId: nil, thoughtful: true))
        XCTAssertFalse(store.composing)
        XCTAssertNotEqual(store.current?.id, first)
        XCTAssertEqual(store.tab, .discussion)
    }

    func testJudgmentConfigValidationAndAssessmentTone() throws {
        var config = try XCTUnwrap(JudgmentConfig([
            "version": 3,
            "assessment_dimensions": [["id": "clickbait", "name": "标题党", "description": "", "higher_is_better": false,
                                       "levels": ["标题相符", "略有夸大", "标题党"]], ["id": "broken"]],
            "categories": ["技术", "其他"],
        ]))
        XCTAssertEqual(config.dimensions.map(\.id), ["clickbait"])
        XCTAssertNil(config.problem)
        config.categories.append("技术")
        XCTAssertEqual(config.problem, "分类不能重复。")
        config.categories.removeLast()
        config.dimensions.append(.blank())
        XCTAssertEqual(config.problem, "有维度还没填名称。")
        XCTAssertTrue(config.dimensions[1].id.hasPrefix("custom_"))

        let bad = Assessment(dimension: "clickbait", label: "标题党", level: "high", levelLabel: "标题党", reason: "")
        XCTAssertEqual(bad.tone, -1)
        let custom = Assessment(dimension: "custom_x", label: "AI 味", level: "high", levelLabel: "AI 味重", reason: "",
                                higherIsBetter: false)
        XCTAssertEqual(custom.tone, -1)
        XCTAssertEqual(Assessment(dimension: "unknown", label: "?", level: "high", levelLabel: "?", reason: "").tone, 0)
    }

    func testJudgmentCategoryNotesFollowRenameAndRemoval() throws {
        var config = try XCTUnwrap(JudgmentConfig([
            "version": 1,
            "assessment_dimensions": [["id": "a", "name": "依据", "levels": ["低", "中", "高"]]],
            "categories": ["技术", "健康", "其他"],
            "category_notes": ["技术": "编程与架构", "健康": "运动睡眠"],
        ]))
        let saved = config
        config.rows[0].name = "开发"
        config.rows.remove(at: 1)
        XCTAssertEqual(config.patch["category_notes"] as? [String: String], ["开发": "编程与架构"])
        XCTAssertEqual(config.patch["categories"] as? [String], ["开发", "其他"])
        XCTAssertNotEqual(config, saved)
        config = saved
        XCTAssertEqual(config.rows.map(\.note), ["编程与架构", "运动睡眠", ""])
        config.rows[2].note = String(repeating: "长", count: 101)
        XCTAssertEqual(config.problem, "「其他」的分类说明超过 100 字。")

        // 旧服务端没有分类说明时不提交该字段
        let old = try XCTUnwrap(JudgmentConfig(["version": 1, "categories": ["其他"]]))
        XCTAssertNil(old.patch["category_notes"])
    }

    func testAnalysisAndAttachmentCitationsOpenTheRecord() throws {
        for (field, label) in [("analysis", "内容提炼"), ("attachment", "附件识别")] {
            let citation = try XCTUnwrap(WireMapping.citation([
                "n": 1, "item_id": UUID().wire, "field": field, "title": "t", "quote": "q",
            ]))
            XCTAssertNil(citation.paragraphId)
            XCTAssertEqual(citation.source, label)
        }
    }

    @MainActor
    func testEmptyServerReviewDoesNotRegenerateSyncedCardsAfterRestart() throws {
        let directory = try profile()
        let store = Store(directory: directory)
        XCTAssertTrue(store.capture("清点合成工具", kind: .task, audioId: nil, thoughtful: false))
        XCTAssertTrue(store.transaction {
            $0.settings.serverId = "synthetic-paired-server"
            $0.entries[0].version = 1
            $0.dailyReview = DailyReview(date: Date(), timezone: TimeZone.current.identifier, cards: [])
        })
        let reopened = Store(directory: directory)
        XCTAssertNotNil(reopened.todaysReview)
        XCTAssertTrue(reopened.remoteReview.isEmpty)
        XCTAssertTrue(reopened.localReviewCards.isEmpty)
        XCTAssertEqual(reopened.reviewCount, 0)
        // Crossing midnight while offline cannot regenerate server-dismissed records.
        XCTAssertTrue(reopened.transaction { $0.dailyReview?.date = Date().addingTimeInterval(-86400) })
        let nextDayOffline = Store(directory: directory)
        XCTAssertNil(nextDayOffline.todaysReview)
        XCTAssertEqual(nextDayOffline.reviewCount, 0)
        XCTAssertTrue(nextDayOffline.capture("离线新待办", kind: .task, audioId: nil, thoughtful: false))
        XCTAssertEqual(nextDayOffline.localReviewCards.map(\.title), ["离线新待办"])
    }

    @MainActor
    func testDeliveredNotificationIsWithdrawnOnceHandledElsewhere() async throws {
        let store = Store(directory: try profile())
        let center = TestNotificationCenter()
        store.updateSettings { $0.localNotifications = true }
        XCTAssertTrue(store.capture("两端提醒", kind: .task, audioId: nil, thoughtful: false))
        store.setReminder(try XCTUnwrap(store.current), status: .scheduled, date: Date().addingTimeInterval(86400))
        let key = try XCTUnwrap(store.current.flatMap(Store.notificationKey))
        center.shown = [key, "other-app-notice"]
        await store.refreshNotifications(using: center)
        XCTAssertEqual(center.shown, [key, "other-app-notice"])
        store.setReminder(try XCTUnwrap(store.current), status: .completed, date: nil)
        await store.refreshNotifications(using: center)
        XCTAssertEqual(center.shown, ["other-app-notice"])
    }

    @MainActor
    func testNotificationSchedulesReplacesCancelsAndFallsBackWhenDenied() async throws {
        let directory = try profile()
        let store = Store(directory: directory)
        let center = TestNotificationCenter()
        let due = Date().addingTimeInterval(86400)
        store.updateSettings { $0.localNotifications = true }
        XCTAssertTrue(store.capture("隔离提醒", kind: .task, audioId: nil, thoughtful: false))
        let entry = try XCTUnwrap(store.current)
        store.setReminder(entry, status: .scheduled, date: due)
        await store.refreshNotifications(using: center)
        let first = try XCTUnwrap(store.current.flatMap(Store.notificationKey))
        XCTAssertEqual(center.requests.keys.sorted(), [first])
        XCTAssertEqual(store.library.notifiedPlans[first], "registered")
        let trigger = try XCTUnwrap(center.requests[first]?.trigger as? UNTimeIntervalNotificationTrigger)
        XCTAssertEqual(trigger.nextTriggerDate()?.timeIntervalSince(due) ?? 100, 0, accuracy: 2)
        await store.refreshNotifications(using: center)
        XCTAssertEqual(center.added, 1)

        let reopened = Store(directory: directory)
        reopened.setReminder(entry, status: .scheduled, date: due.addingTimeInterval(3600))
        await reopened.refreshNotifications(using: center)
        let second = try XCTUnwrap(reopened.current.flatMap(Store.notificationKey))
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(center.requests.keys.sorted(), [second])
        await reopened.reportDelivered(first)
        XCTAssertEqual(reopened.library.notifiedPlans[first], "registered")

        center.permission = .denied
        await reopened.refreshNotifications(using: center)
        XCTAssertTrue(center.requests.isEmpty)
        XCTAssertEqual(reopened.library.notifiedPlans[second], "permission_denied")
        XCTAssertTrue(reopened.notificationStatus.contains("站内提醒可用"))
        XCTAssertEqual(reopened.current?.reminder?.status, .scheduled)
        center.permission = .authorized
        await reopened.refreshNotifications(using: center)
        XCTAssertEqual(center.requests.keys.sorted(), [second])
        reopened.setReminder(entry, status: .undated)
        await reopened.refreshNotifications(using: center)
        XCTAssertTrue(center.requests.isEmpty)
        XCTAssertEqual(Store(directory: directory).current?.reminder?.status, .undated)
    }

    @MainActor
    func testDurableOfflineCaptureAndConversationIsolation() async throws {
        let directory = try profile()
        let store = Store(directory: directory)
        XCTAssertTrue(store.capture("准备夜班试用", kind: nil, audioId: nil, thoughtful: false))
        let first = try XCTUnwrap(store.current)
        XCTAssertFalse(first.processingPending)
        XCTAssertTrue(store.capture("使用语音交接", kind: .idea, audioId: nil, thoughtful: true))
        let second = try XCTUnwrap(store.current)
        XCTAssertEqual(second.captureMode, "think")
        XCTAssertTrue(store.reply(second, text: "验证哪些流程？"))
        let recovered = Store(directory: directory)
        XCTAssertEqual(recovered.entries.count, 2)
        XCTAssertEqual(recovered.entries.first { $0.id == first.id }?.messages.count, 0)
        XCTAssertEqual(recovered.entries.first { $0.id == second.id }?.messages.map(\.text), ["验证哪些流程？"])
        XCTAssertEqual(recovered.library.intents, store.library.intents)
        XCTAssertEqual(recovered.entries.first { $0.id == first.id }?.originalText, "准备夜班试用")
    }

    @MainActor
    func testVoiceDraftRestoresAndKeepsDecodableAudioAfterSave() throws {
        let directory = try profile()
        let store = Store(directory: directory)
        let id = UUID()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1))
        let silence = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 6_000))
        silence.frameLength = silence.frameCapacity
        let samples = try XCTUnwrap(silence.floatChannelData?[0])
        for index in 0..<Int(silence.frameLength) { samples[index] = 0 }
        do {
            let recording = try AVAudioFile(forWriting: store.audioURL(id), settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24_000,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
            ])
            try recording.write(from: silence)
        }
        let draft = VoiceCapture(store: Store(directory: directory))
        XCTAssertEqual(draft.audioId, id)
        XCTAssertTrue(store.capture("修订后的合成转写", kind: .note, audioId: id, thoughtful: false))
        let reopened = Store(directory: directory)
        XCTAssertEqual(reopened.current?.audioId, id)
        XCTAssertEqual(reopened.current?.originalText, "修订后的合成转写")
        XCTAssertNil(VoiceCapture(store: reopened).audioId)
        let player = try AVAudioPlayer(contentsOf: reopened.audioURL(id))
        XCTAssertGreaterThan(player.duration, 0.2)
    }

    @MainActor
    func testSourceTypesAndImmutableOriginalOnSupplement() async throws {
        let store = Store(directory: try profile())
        let cases: [(String, Source)] = [
            ("mp.weixin.qq.com", .wechat), ("example.org", .web), ("x.com", .x), ("t.co", .x),
            ("github.com", .github), ("xiaohongshu.com", .xiaohongshu), ("xhslink.com", .xiaohongshu),
            ("www.douyin.com", .douyin), ("v.douyin.com", .douyin),
            ("www.bilibili.com", .bilibili), ("b23.tv", .bilibili),
        ]
        for (host, source) in cases {
            let text = "观察 https://\(host)/path"
            XCTAssertTrue(store.capture(text, kind: nil, audioId: nil, thoughtful: false))
            let entry = try XCTUnwrap(store.current)
            XCTAssertEqual(entry.source, source)
            XCTAssertEqual(entry.kind, .article)
            XCTAssertTrue(entry.processingPending)
            XCTAssertTrue(store.supplement(entry, with: "第一段\n\n正文原句", partial: true))
            XCTAssertEqual(store.current?.coverage, "partial")
            XCTAssertEqual(store.current?.originalText, text)
            XCTAssertEqual(store.current?.paragraphs.count, 2)
        }
        // Unknown future source enum values must decode safely as .web instead of failing.
        let unknown = try JSONDecoder().decode(Source.self, from: Data("\"future_platform\"".utf8))
        XCTAssertEqual(unknown, .web)
        let id = UUID()
        try Data([1, 2, 3]).write(to: store.audioURL(id))
        XCTAssertTrue(store.capture("", kind: nil, audioId: id, thoughtful: false))
        XCTAssertEqual(store.current?.source, .voice)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.audioURL(id).path))
    }

    @MainActor
    func testReminderCandidateAndReviewSnooze() async throws {
        let store = Store(directory: try profile())
        XCTAssertTrue(store.capture("明天下午提醒我核对试产清单。", kind: nil, audioId: nil, thoughtful: false))
        let entry = try XCTUnwrap(store.current)
        XCTAssertEqual(entry.reminder?.status, .proposed)
        XCTAssertEqual(Calendar.current.component(.hour, from: try XCTUnwrap(entry.reminder?.date)), 15)
        XCTAssertEqual(store.reviewEntries.count, 1)
        store.snoozeReview(entry)
        XCTAssertTrue(store.reviewEntries.isEmpty)
        store.setReminder(try XCTUnwrap(store.current), status: .scheduled, date: Date().addingTimeInterval(1200))
        XCTAssertEqual(store.current?.reminder?.status, .scheduled)
        store.setReminder(try XCTUnwrap(store.current), status: .completed)
        XCTAssertEqual(store.current?.reminder?.status, .completed)
        // A sheet opened before completion must not resurrect its stale copy.
        store.setReminder(entry, status: .scheduled, date: Date().addingTimeInterval(2400))
        XCTAssertEqual(store.current?.reminder?.status, .completed)
    }

    @MainActor
    func testCorruptStoreRefusesOverwriteAndKnowledgeNeedsConfirmation() async throws {
        let directory = try profile()
        let store = Store(directory: directory, fixture: true)
        let record = try XCTUnwrap(store.current)
        let cite = Citation(entryId: record.id, title: record.title, source: "原文", quote: "示例原句")
        store.stageExcerpt(text: "示例摘录", citations: [cite])
        XCTAssertEqual(store.library.excerpts.count, 0)
        XCTAssertEqual(store.library.intents.count, 0)
        store.excerptDraft = nil
        XCTAssertTrue(store.library.excerpts.isEmpty)
        let libraryURL = directory.appendingPathComponent("library.json")
        let corrupted = Data("broken".utf8)
        try corrupted.write(to: libraryURL)
        let failed = Store(directory: directory)
        XCTAssertNotNil(failed.storageError)
        XCTAssertFalse(failed.capture("不会覆盖旧文件", kind: nil, audioId: nil, thoughtful: false))
        XCTAssertEqual(try Data(contentsOf: libraryURL), corrupted)
    }

    @MainActor
    func testContractCapturedResponsesAndTombstones() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixtures = root.appendingPathComponent("contracts/fixtures")
        let files = try FileManager.default.contentsOfDirectory(at: fixtures, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertGreaterThanOrEqual(files.count, 11)
        var decodedItems = 0
        var knownErrors: Set<String> = []
        var changes = 0
        var tombstones = 0
        var decodedSnapshots = 0
        var decodedMessages = 0
        var library = Library()
        for file in files {
            let scenario = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? JSON)
            for step in scenario.objects("steps") {
                let response = step.object("response").object("body")
                let path = step.object("request").string("path") ?? ""
                if let code = response.object("error").string("code") { knownErrors.insert(code) }
                let item = response.object("item").isEmpty ? response : response.object("item")
                if item.string("raw_text") != nil {
                    let entry = try XCTUnwrap(WireMapping.entry(item, existing: nil), file.lastPathComponent)
                    XCTAssertEqual(entry.originalText, item.string("raw_text"))
                    if let reminder = entry.reminder, reminder.status == .proposed {
                        XCTAssertNil(reminder.id)
                    }
                    decodedItems += 1
                }
                if path.contains("/snapshot"), !response.objects("paragraphs").isEmpty {
                    XCTAssertEqual(WireMapping.paragraphs(response).count, response.objects("paragraphs").count)
                    decodedSnapshots += 1
                }
                for message in response.objects("messages") {
                    XCTAssertNotNil(WireMapping.message(message))
                    decodedMessages += 1
                }
                for change in response.objects("changes") {
                    _ = Store.apply(change, to: &library)
                    if change.string("entity_type") == "item", change.string("op") == "delete", let id = change.uuid("entity_id") {
                        XCTAssertTrue(library.entries.first { $0.id == id }?.deleted == true)
                        tombstones += 1
                    }
                    changes += 1
                }
            }
        }
        print("Contract scenarios: \(files.count), items: \(decodedItems), changes: \(changes), tombstones: \(tombstones), snapshots: \(decodedSnapshots), messages: \(decodedMessages)")
        XCTAssertGreaterThanOrEqual(decodedItems, 12)
        XCTAssertGreaterThan(changes, 0)
        XCTAssertGreaterThan(tombstones, 0)
        XCTAssertTrue(["version_conflict", "item_deleted", "device_revoked", "cursor_expired", "offset_mismatch"].allSatisfy(knownErrors.contains))
    }

    @MainActor
    func testNULCaptureRestartsWithoutTruncationAndCanBeCorrected() async throws {
        let directory = try profile()
        let exact = "  原文\u{0}含空字符\n "
        let store = Store(directory: directory)
        XCTAssertTrue(store.capture(exact, kind: .note, audioId: nil, thoughtful: false))
        XCTAssertTrue(store.library.intents.isEmpty)
        XCTAssertTrue(store.library.failedIntents.first?.error?.contains("U+0000") == true)
        let reopened = Store(directory: directory)
        let row = try XCTUnwrap(reopened.current)
        XCTAssertEqual(Array(row.originalText.utf8), Array(exact.utf8))
        XCTAssertEqual(Array(try XCTUnwrap(reopened.library.failedIntents.first?.entry?.originalText).utf8), Array(exact.utf8))
        XCTAssertFalse(reopened.correctFailedCapture(row, text: exact))
        XCTAssertTrue(reopened.correctFailedCapture(row, text: "已修正"))
        let corrected = Store(directory: directory)
        XCTAssertEqual(corrected.current?.originalText, "已修正")
        XCTAssertEqual(Array(try XCTUnwrap(corrected.current?.originalBeforeCorrection).utf8), Array(exact.utf8))
        XCTAssertEqual(corrected.library.intents.count, 1)
    }

    @MainActor
    func testCreateSendsTypeOnlyWhenTheUserChoseIt() throws {
        let directory = try profile()
        let store = Store(directory: directory)
        func voice() throws -> UUID {
            let id = UUID()
            try Data([1, 2, 3]).write(to: store.audioURL(id))
            return id
        }
        func captured(_ text: String, _ kind: Kind?, audio: UUID? = nil) throws -> UUID {
            XCTAssertTrue(store.capture(text, kind: kind, audioId: audio, thoughtful: false))
            return try XCTUnwrap(store.current?.id)
        }
        func created(_ id: UUID, in store: Store) throws -> JSON {
            let intent = try XCTUnwrap(store.library.intents.first { $0.entryId == id && $0.previous == nil })
            let body = try XCTUnwrap(try store.wire(for: intent)?.body)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? JSON)
        }
        let auto = [try captured("", nil, audio: voice()), try captured("提醒我核对样机", nil), try captured("记录一个念头", nil)]
        let note = try captured("核对样机", .note)
        let task = try captured("核对样机台账", .task)
        let spoken = try captured("", .task, audio: voice())
        // Offline display is still classified locally.
        XCTAssertEqual(store.entries.first { $0.id == auto[1] }?.kind, .task)
        let reopened = Store(directory: directory)
        for id in auto {
            XCTAssertNil(try created(id, in: reopened)["type"])
            XCTAssertNil(try created(id, in: reopened)["title"])
        }
        XCTAssertEqual(try created(note, in: reopened).string("type"), "note")
        XCTAssertEqual(try created(task, in: reopened).string("type"), "task")
        XCTAssertEqual(try created(task, in: reopened).string("title"), "核对样机台账")
        XCTAssertEqual(try created(spoken, in: reopened).string("type"), "task")
        XCTAssertNil(try created(spoken, in: reopened)["title"], "placeholder is not a user title")

        // Records queued by an earlier build have no marker and keep their type.
        var legacy = try XCTUnwrap(reopened.library.intents.first { $0.entryId == note })
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? JSON)
        var entry = fields.object("entry")
        entry.removeValue(forKey: "autoKind")
        fields["entry"] = entry
        legacy = try JSONDecoder().decode(Intent.self, from: JSONSerialization.data(withJSONObject: fields))
        let body = try XCTUnwrap(try reopened.wire(for: legacy)?.body)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: body) as? JSON)?.string("type"), "note")
    }

    @MainActor
    func testTypeDecidedBeforeFirstSyncReachesTheServer() throws {
        let store = Store(directory: try profile())
        func patches(_ id: UUID) throws -> [JSON] {
            try store.library.intents.filter { $0.entryId == id && $0.previous != nil }.compactMap {
                guard let wire = try $0.wire ?? store.wire(for: $0), let body = wire.body else { return nil }
                var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? JSON)
                fields["method"] = wire.method
                fields["path"] = wire.path
                return fields
            }
        }
        XCTAssertTrue(store.capture("记录一个念头", kind: nil, audioId: nil, thoughtful: false))
        let corrected = try XCTUnwrap(store.current)
        store.correctKind(corrected, .note)
        XCTAssertEqual(try patches(corrected.id).map { $0.string("type") }, ["note"])

        // The server may read this as an idea; completing it locally means it is a task.
        XCTAssertTrue(store.capture("提醒我核对样机", kind: nil, audioId: nil, thoughtful: false))
        let done = try XCTUnwrap(store.current)
        store.setReminder(done, status: .completed)
        store.setReminder(done, status: .completed)
        let sent = try patches(done.id)
        XCTAssertEqual(sent.map { $0.string("method") }, ["PATCH", "POST"])
        XCTAssertEqual(sent.first?.string("type"), "task")
        XCTAssertEqual(sent.first?.number("base_version"), 1)
        XCTAssertEqual(sent.last?.string("status"), "done")

        // Choosing 待办 for an existing record is an explicit type as well.
        XCTAssertTrue(store.capture("记录夹具状态", kind: .note, audioId: nil, thoughtful: false))
        let retyped = try XCTUnwrap(store.current)
        store.correctKind(retyped, .task)
        XCTAssertEqual(try patches(retyped.id).map { $0.string("type") }, ["task"])

        // An explicit choice needs no extra request.
        XCTAssertTrue(store.capture("核对样机台账", kind: .task, audioId: nil, thoughtful: false))
        let chosen = try XCTUnwrap(store.current)
        store.setReminder(chosen, status: .completed)
        XCTAssertEqual(try patches(chosen.id).map { $0.string("method") }, ["POST"])
    }

    func testServerURLAndWireDate() throws {
        XCTAssertEqual(try API.endpoint("http://127.0.0.1:18741/").absoluteString, Settings.localServer)
        XCTAssertEqual(try API.endpoint("https://example.com").absoluteString, "https://example.com")
        XCTAssertThrowsError(try API.endpoint("http://example.com"))
        XCTAssertThrowsError(try API.endpoint("https://user:pass@example.com"))
        XCTAssertNotNil(API.parseDate("2026-12-19T02:24:30Z"))
        XCTAssertNotNil(API.parseDate("2026-12-19T02:24:30.000Z"))
    }

    @MainActor
    func testSyncHTTPRetryClassification() async throws {
        let cases: [(label: String, response: SyncHTTPReply, delay: TimeInterval?)] = try [
            ("HTML 502", .html(502), 2),
            ("503 missing flag", .json(503, ["error": ["code": "gateway"]]), 2),
            ("504 numeric 0 is not false", .json(504, ["error": ["retryable": 0]]), 2),
            ("504 HTML", .html(504), 2),
            ("503 explicit false", .json(503, ["error": ["code": "capability_unavailable",
                                                          "message": "能力未配置", "retryable": false]]), nil),
            ("501 explicit true", .json(501, ["error": ["retryable": true]]), 2),
            ("501 with no flag", .html(501), nil),
            ("404 with no flag", .html(404), nil),
            ("401 even with true", .json(401, ["error": ["retryable": true]]), nil),
            ("429 with Retry-After", .html(429, retryAfter: 7), 7),
            ("429 without Retry-After", .html(429), 2),
        ]
        for test in cases {
            let server = try SyncHTTPFixture(in: profile(), replies: [test.response])
            let store = try syncHTTPStore(server)
            let lastSync = store.library.settings.lastSync
            let started = Date()
            await store.sync(automatic: true)
            let finished = Date()

            XCTAssertEqual(store.library.settings.cursor, "e.42", test.label)
            XCTAssertEqual(store.library.settings.lastSync, lastSync, test.label)
            XCTAssertNotNil(store.syncStatus, test.label)
            if test.response.status == 401 {
                XCTAssertTrue(store.authBlocked)
                XCTAssertTrue(store.syncStatus?.contains("请重新配对") == true)
            } else if let delay = test.delay {
                XCTAssertGreaterThanOrEqual(store.nextAutomaticSync, started.addingTimeInterval(delay), test.label)
                let jitter = test.response.retryAfter == nil ? 0.5 : 0
                XCTAssertLessThanOrEqual(store.nextAutomaticSync, finished.addingTimeInterval(delay + jitter), test.label)
                XCTAssertEqual(store.retryDelay, 4, test.label)
            } else {
                XCTAssertEqual(store.nextAutomaticSync, .distantFuture, test.label)
            }
            if test.label == "503 explicit false" {
                XCTAssertTrue(store.syncStatus?.hasPrefix("能力未配置") == true)
            }
            await store.sync(automatic: true)
            XCTAssertEqual(try server.requests().count, 1, test.label)
        }
    }

    @MainActor
    func testSyncHTTPPullRecoversAfterGatewayBackoff() async throws {
        let server = try SyncHTTPFixture(in: profile(), replies: [.html(502), .page("e.99")])
        let store = try syncHTTPStore(server)
        // An unresolvable local create and a subsequent edit exercise both queues during the pull.
        XCTAssertTrue(store.capture("原文\0保留", kind: .note, audioId: nil, thoughtful: false))
        var edited = try XCTUnwrap(store.entries.first)
        edited.title = "本地修改"
        XCTAssertTrue(store.put(edited))
        let pending = store.library.intents.map(\.id)
        let failed = store.library.failedIntents.map(\.id)
        let lastSync = store.library.settings.lastSync
        await store.sync(automatic: true)

        XCTAssertEqual(store.syncStatus, "服务器返回 HTTP 502。 本机资料和队列已保留。")
        XCTAssertEqual(store.library.settings.cursor, "e.42")
        XCTAssertEqual(store.library.settings.lastSync, lastSync)
        XCTAssertEqual(store.library.intents.map(\.id), pending)
        XCTAssertEqual(store.library.failedIntents.map(\.id), failed)
        XCTAssertEqual(store.entries.first?.originalText, "原文\0保留")
        await store.sync(automatic: true)
        XCTAssertEqual(try server.requests().count, 1)

        let remaining = store.nextAutomaticSync.timeIntervalSinceNow
        try await Task.sleep(for: .seconds(max(0, remaining) + 0.01))
        await store.sync(automatic: true)
        XCTAssertEqual(try server.requests().map(\.path), [syncPath("e.42"), syncPath("e.42")])
        XCTAssertEqual(store.library.settings.cursor, "e.99")
        XCTAssertGreaterThan(try XCTUnwrap(store.library.settings.lastSync), try XCTUnwrap(lastSync))
        XCTAssertNil(store.syncStatus)
        XCTAssertEqual(store.retryDelay, 2)
        XCTAssertEqual(store.library.intents.map(\.id), pending)
        XCTAssertEqual(store.library.failedIntents.map(\.id), failed)
    }

    @MainActor
    func testSyncHTTPPushReplaysGatewayFailureWithSameIDAndBody() async throws {
        let entryID = UUID()
        let original = "待传原文"
        let ack = try SyncHTTPReply.json(201, ["item": ["id": entryID.wire, "type": "note", "title": original,
                                                 "raw_text": original, "version": 1]])
        let server = try SyncHTTPFixture(in: profile(), replies: [.html(502), ack, .page("e.99")])
        let store = try syncHTTPStore(server)
        var entry = Entry.capture(original, kind: .note, audioId: nil, attachments: [])
        entry.id = entryID
        XCTAssertTrue(store.put(entry))
        let operation = try XCTUnwrap(store.library.intents.first)
        await store.sync(automatic: true)

        let retained = try XCTUnwrap(store.library.intents.first)
        XCTAssertEqual(retained.id, operation.id)
        XCTAssertNotNil(retained.wire)
        XCTAssertTrue(store.library.failedIntents.isEmpty)
        XCTAssertEqual(store.entries.first?.originalText, original)
        XCTAssertEqual(store.library.settings.cursor, "e.42")
        await store.sync(automatic: true)
        XCTAssertEqual(try server.requests().count, 1)

        store.nextAutomaticSync = .distantPast
        await store.sync(automatic: true)
        let requests = try server.requests()
        XCTAssertEqual(requests.map(\.path), ["/v1/items", "/v1/items", syncPath("e.42")])
        XCTAssertEqual(requests.prefix(2).map(\.operation), [operation.id.wire, operation.id.wire])
        XCTAssertEqual(requests.prefix(2).map(\.body), Array(repeating: retained.wire?.body?.base64EncodedString(), count: 2))
        XCTAssertTrue(store.library.intents.isEmpty)
        XCTAssertTrue(store.library.failedIntents.isEmpty)
        XCTAssertEqual(store.entries.first?.version, 1)
        XCTAssertNil(store.syncStatus)
    }

    @MainActor
    func testSyncHTTPOldLibraryBackfillCommitsCursorAfterSuccess() async throws {
        let itemID = UUID()
        let item: JSON = ["id": itemID.wire, "type": "article", "title": "合成文章", "version": 3, "read": true]
        let reminder: JSON = ["entity_type": "reminder", "op": "upsert",
                              "data": ["item_id": itemID.wire, "status": "scheduled"]]
        let server = try SyncHTTPFixture(in: profile(), replies: [
            .html(502), .page("e.99", changes: [reminder]), .html(502),
            .page("e.99", changes: [reminder]), .json(200, item), .page("e.101"),
        ])
        let store = try syncHTTPStore(server, backfilled: nil)
        let lastSync = store.library.settings.lastSync
        for _ in 0..<2 {
            store.nextAutomaticSync = .distantPast
            await store.sync(automatic: true)
            let reopened = Store(directory: store.directory)
            XCTAssertNil(reopened.library.settings.readBackfilled)
            XCTAssertEqual(reopened.library.settings.cursor, "e.42")
            XCTAssertEqual(reopened.library.settings.lastSync, lastSync)
            XCTAssertTrue(reopened.entries.isEmpty)
        }

        store.nextAutomaticSync = .distantPast
        await store.sync(automatic: true)
        let reopened = Store(directory: store.directory)
        XCTAssertEqual(reopened.library.settings.readBackfilled, true)
        XCTAssertEqual(reopened.library.settings.cursor, "e.99")
        XCTAssertEqual(reopened.entries.first?.read, true)
        store.nextAutomaticSync = .distantPast
        await store.sync(automatic: true)
        let itemPath = "/v1/items/\(itemID.wire)"
        XCTAssertEqual(try server.requests().map(\.path),
                       [syncPath(""), syncPath(""), itemPath, syncPath(""), itemPath, syncPath("e.99")])
        XCTAssertEqual(store.library.settings.cursor, "e.101")
    }

    @MainActor
    func testSyncHTTPTransportFailuresUseBackoff() async throws {
        for fault in ["reset", "refuse", "timeout"] {
            let server = try SyncHTTPFixture(in: profile(), replies: [.fault(fault)])
            let store = try syncHTTPStore(server)
            if fault != "timeout" {
                do {
                    _ = try await XCTUnwrap(store.api).request("GET", "/probe")
                    XCTFail("Expected transport error for \(fault)")
                } catch let error as URLError {
                    XCTAssertEqual(error.code, fault == "reset" ? .networkConnectionLost : .cannotConnectToHost)
                }
            }
            let lastSync = store.library.settings.lastSync
            let started = Date()
            await store.sync(automatic: true)
            if fault == "timeout" {
                // The fixture accepts the request and sends no bytes. URLSession times it out.
                XCTAssertGreaterThan(Date().timeIntervalSince(started), 20)
                XCTAssertFalse(try server.requests().isEmpty)
            }
            XCTAssertTrue(store.syncStatus?.hasPrefix("同步中断。") == true, fault)
            XCTAssertEqual(store.retryDelay, 4, fault)
            XCTAssertGreaterThan(store.nextAutomaticSync, Date(), fault)
            XCTAssertEqual(store.library.settings.cursor, "e.42", fault)
            XCTAssertEqual(store.library.settings.lastSync, lastSync, fault)
            let requestCount = try server.requests().count
            await store.sync(automatic: true)
            XCTAssertEqual(try server.requests().count, requestCount, fault)
        }
    }

    private func syncPath(_ cursor: String) -> String {
        "/v1/sync/changes?cursor=\(cursor)&limit=200&wait_seconds=0"
    }

    @MainActor
    private func syncHTTPStore(_ server: SyncHTTPFixture, backfilled: Bool? = true) throws -> Store {
        let store = Store(directory: try profile())
        XCTAssertTrue(store.transaction {
            $0.settings.server = server.url
            $0.settings.cursor = "e.42"
            $0.settings.lastSync = Date(timeIntervalSince1970: 1000)
            $0.settings.readBackfilled = backfilled
        })
        store.credentials = Credentials(token: "loopback-only", server: server.url)
        store.capabilities = ServerCapabilities([:])
        return store
    }

    @MainActor
    func testLiveTwoProfiles() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["SHIYE_LIVE_URL"], let codeFile = env["SHIYE_LIVE_CODE_FILE"] else {
            throw XCTSkip("Runs only with an isolated V1 server and one-time code file.")
        }
        let code = try XCTUnwrap(String(contentsOfFile: codeFile, encoding: .utf8).split(separator: "\n").first).description
        let firstDirectory = try profile()
        let first = Store(directory: firstDirectory)
        XCTAssertTrue(first.capture("明天下午提醒我核对合成清单。", kind: nil, audioId: nil, thoughtful: false))
        let entry = try XCTUnwrap(first.current)
        let recovered = Store(directory: firstDirectory)
        XCTAssertEqual(recovered.entries.first?.originalText, entry.originalText)
        await recovered.pair(server: url, code: code, deviceName: "Mac 隔离验收一")
        try await settle(recovered)
        let api = try XCTUnwrap(recovered.api)
        let remoteCode = try await api.request("POST", "/pairing/codes")
        let second = Store(directory: try profile())
        await second.pair(server: url, code: try XCTUnwrap(remoteCode.string("code")), deviceName: "Mac 隔离验收二")
        try await settle(second)
        XCTAssertEqual(second.entries.first { $0.id == entry.id }?.originalText, entry.originalText)
        XCTAssertEqual(second.entries.first { $0.id == entry.id }?.reminder?.status, .proposed)
        let time = Date().addingTimeInterval(7200)
        recovered.setReminder(try XCTUnwrap(recovered.entries.first { $0.id == entry.id }), status: .scheduled, date: time)
        await recovered.sync()
        await second.sync()
        let planA = try XCTUnwrap(recovered.entries.first { $0.id == entry.id }?.reminder)
        XCTAssertEqual(planA.status, .scheduled)
        XCTAssertEqual(planA.planVersion, 1)
        let stale = try XCTUnwrap(second.entries.first { $0.id == entry.id })
        XCTAssertEqual(stale.reminder?.planVersion, 1)
        recovered.setReminder(try XCTUnwrap(recovered.entries.first { $0.id == entry.id }), status: .scheduled, date: time.addingTimeInterval(3600))
        await recovered.sync()
        second.setReminder(stale, status: .scheduled, date: time.addingTimeInterval(5400))
        await second.sync()
        XCTAssertEqual(second.entries.first { $0.id == entry.id }?.reminder?.planVersion, 2)
        XCTAssertNotNil(second.library.conflicts[entry.id.wire])
        second.resolve(entry.id, useLocal: false)
        second.setReminder(try XCTUnwrap(second.entries.first { $0.id == entry.id }), status: .completed)
        await second.sync()
        await recovered.sync()
        XCTAssertEqual(recovered.entries.first { $0.id == entry.id }?.reminder?.status, .completed)

        let voiceId = UUID()
        let audio = Data(repeating: 0x2a, count: 2 * 1024 * 1024 + 150)
        try audio.write(to: recovered.audioURL(voiceId))
        XCTAssertTrue(recovered.capture("合成附件验收", kind: .note, audioId: voiceId, thoughtful: false))
        let audioEntry = try XCTUnwrap(recovered.current)
        let intent = try XCTUnwrap(recovered.library.intents.first { $0.entryId == audioEntry.id })
        let digest = SHA256.hash(data: audio).map { String(format: "%02x", $0) }.joined()
        let wire = try API.wire("POST", "/items", [
            "id": audioEntry.id.wire, "type": "note", "text": audioEntry.originalText,
            "captured_at": API.timestamp(audioEntry.createdAt), "timezone": audioEntry.timezone,
            "capture_mode": "save_only", "allow_duplicate": true,
            "attachments": [["id": voiceId.wire, "kind": "audio", "filename": "voice.m4a",
                "mime_type": "audio/mp4", "byte_size": audio.count, "sha256": digest]]
        ])
        XCTAssertTrue(recovered.transaction {
            if let index = $0.intents.firstIndex(where: { $0.id == intent.id }) { $0.intents[index].wire = wire }
        })
        _ = try await api.send(wire, id: intent.id)
        let chunk = WireRequest(method: "PATCH", path: "/attachments/\(voiceId.wire)/content", body: audio.prefix(1040))
        let partial = try await api.send(chunk, headers: ["Upload-Offset": "0", "Content-Type": "application/octet-stream"])
        XCTAssertEqual(partial.number("uploaded_bytes"), 1040)
        // Simulate a restart after the server received both the create and the first chunk.
        let reopened = Store(directory: firstDirectory)
        XCTAssertEqual(reopened.library.intents.first?.wire, wire)
        await reopened.sync()
        XCTAssertTrue(reopened.library.intents.isEmpty)
        let metadata = try await api.request("GET", "/attachments/\(voiceId.wire)")
        XCTAssertEqual(metadata.string("state"), "ready")
        XCTAssertEqual(metadata.number("uploaded_bytes"), audio.count)
        await second.sync()
        XCTAssertEqual(second.entries.first { $0.id == audioEntry.id }?.audioId, voiceId)
        let downloaded = await second.downloadAudio(voiceId)
        XCTAssertTrue(downloaded)
        XCTAssertEqual(try Data(contentsOf: second.audioURL(voiceId)), audio)

        reopened.delete(try XCTUnwrap(reopened.entries.first { $0.id == entry.id }))
        await reopened.sync()
        await second.sync()
        XCTAssertFalse(second.entries.contains { $0.id == entry.id })
        XCTAssertNotNil(second.library.settings.cursor)
        XCTAssertTrue(reopened.library.intents.isEmpty)
        let nextRemote = "第二资料库传入 " + UUID().wire
        XCTAssertTrue(second.capture(nextRemote, kind: .idea, audioId: nil, thoughtful: false))
        await second.sync()

        let invalidOriginal = "  将保留的 422 原文\n  "
        XCTAssertTrue(reopened.capture(invalidOriginal, kind: .note, audioId: nil, thoughtful: false))
        let blocked = try XCTUnwrap(reopened.current)
        let rejected = try XCTUnwrap(reopened.library.intents.first)
        let invalidRequest = try API.wire("POST", "/items", [
            "id": blocked.id.wire, "type": "note", "text": invalidOriginal,
            "captured_at": API.timestamp(blocked.createdAt), "timezone": "Invalid/Timezone"
        ])
        XCTAssertTrue(reopened.transaction {
            if let index = $0.intents.firstIndex(where: { $0.id == rejected.id }) { $0.intents[index].wire = invalidRequest }
        })
        XCTAssertTrue(reopened.reply(blocked, text: "跟随未提交条目的对话"))
        let healthy = "永久错误之后的正常条目 " + UUID().wire
        XCTAssertTrue(reopened.capture(healthy, kind: .idea, audioId: nil, thoughtful: false))
        await reopened.sync()
        XCTAssertTrue(reopened.library.failedIntents.contains { $0.id == rejected.id && $0.error?.isEmpty == false })
        XCTAssertTrue(reopened.library.intents.contains { $0.entryId == blocked.id && $0.action == .reply && $0.wire == nil })
        XCTAssertTrue(reopened.entries.contains { $0.originalText == nextRemote && $0.version > 0 })
        XCTAssertTrue(reopened.entries.contains { $0.originalText == healthy && $0.version > 0 })
        let after422 = Store(directory: firstDirectory)
        let rejectedEntry = try XCTUnwrap(after422.entries.first { $0.id == blocked.id })
        XCTAssertEqual(Array(rejectedEntry.originalText.utf8), Array(invalidOriginal.utf8))
        XCTAssertEqual(after422.library.failedIntents.first { $0.id == rejected.id }?.wire, invalidRequest)
        XCTAssertTrue(after422.correctFailedCapture(rejectedEntry, text: "修正后重新发送"))
        await after422.sync()
        XCTAssertTrue(after422.library.failedIntents.isEmpty)
        XCTAssertTrue(after422.library.intents.isEmpty)
        XCTAssertEqual(after422.entries.first { $0.id == blocked.id }?.originalBeforeCorrection, invalidOriginal)

        // 服务器记的通知权限被别处改掉后，自动报回本机的实际状态
        let center = TestNotificationCenter()
        await reopened.refreshNotifications(using: center)
        XCTAssertEqual(reopened.library.settings.lastReportedPermission, "granted")
        let ownAPI = try XCTUnwrap(reopened.api)
        _ = try await ownAPI.request("PATCH", "/devices/me", ["notification_permission": "unknown"], id: UUID())
        reopened.nextDeviceRefresh = .distantPast
        await reopened.refreshNotifications(using: center)
        let own = try await ownAPI.request("GET", "/devices").objects("devices").first { $0.flag("is_current") }
        XCTAssertEqual(own?.string("notification_permission"), "granted")

        let secondDevice = try XCTUnwrap(second.library.settings.deviceId)
        _ = try await api.request("DELETE", "/devices/\(secondDevice.wire)", id: UUID())
        XCTAssertTrue(second.capture("撤销后仍然本机可存", kind: .idea, audioId: nil, thoughtful: false))
        await second.sync()
        XCTAssertTrue(second.authBlocked)
        XCTAssertEqual(second.library.intents.count, 1)
    }

    @MainActor
    func testLiveArticleDialogueSearchAndKnowledge() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["SHIYE_LIVE_URL"], let codeFile = env["SHIYE_LIVE_FEATURE_CODE_FILE"],
              let fixtureURL = env["SHIYE_LIVE_ARTICLE_URL"], let vaultPath = env["SHIYE_LIVE_OBSIDIAN"] else {
            throw XCTSkip("Requires the isolated backend, loopback synthetic provider and empty test knowledge folder.")
        }
        let code = try XCTUnwrap(String(contentsOfFile: codeFile, encoding: .utf8).split(separator: "\n").first).description
        let store = Store(directory: try profile())
        await store.pair(server: server, code: code, deviceName: "Mac 全流程合成验收")
        try await settle(store)
        XCTAssertTrue(store.capabilities?.aiModel == "shiye-mac-fixture")
        let marker = UUID().wire
        let input = "夜班交接 http://" + fixtureURL + "/article?case=" + marker
        XCTAssertTrue(store.capture(input, kind: nil, audioId: nil, thoughtful: false))
        let articleId = try XCTUnwrap(store.current?.id)
        await store.sync()
        let analyzed = try await awaitEntry(in: store, id: articleId) { $0.reading != nil || $0.processingError != nil }
        XCTAssertNotNil(analyzed.reading, analyzed.processingError ?? "")
        await store.loadDetails(analyzed.id)
        let article = try XCTUnwrap(store.entries.first { $0.id == articleId })
        XCTAssertEqual(article.originalText, input)
        XCTAssertTrue(article.reading?.keyPoints?.first?.contains("负责人和复查时间") == true)

        XCTAssertTrue(store.capture("用语音做夜班交接，人工核对记录", kind: .idea, audioId: nil, thoughtful: false))
        let ideaId = try XCTUnwrap(store.current?.id)
        await store.sync()
        let quiet = try XCTUnwrap(store.entries.first { $0.id == ideaId })
        XCTAssertTrue(quiet.messages.isEmpty)
        store.requestAnalysis(quiet, skill: .grillMe)
        let first = try await awaitEntry(in: store, id: ideaId) { $0.messages.contains { $0.role == .assistant && $0.status == "succeeded" } }
        XCTAssertEqual(first.messages.last?.text.filter { $0 == "？" }.count, 1)
        XCTAssertTrue(store.reply(first, text: "负责核对的是夜班班长。"))
        let second = try await awaitEntry(in: store, id: ideaId) { $0.messages.filter { $0.role == .assistant && $0.status == "succeeded" }.count >= 2 }
        XCTAssertEqual(second.messages.map(\.role), [.assistant, .user, .assistant])
        XCTAssertEqual(second.messages.last?.text.filter { $0 == "？" }.count, 1)
        XCTAssertTrue(store.entries.first { $0.id == articleId }?.messages.isEmpty == true)
        store.requestAnalysis(second, skill: .feasibility)
        let feasibility = try await awaitEntry(in: store, id: ideaId) { $0.messages.last?.skill == .feasibility && $0.messages.last?.status == "succeeded" }
        XCTAssertTrue(feasibility.messages.last?.text.contains("先试一周") == true)

        await store.retrieve("每条夜班交接异常都要注明负责人和复查时间", answer: true)
        XCTAssertTrue(store.searchAnswer?.citations.contains { $0.entryId == articleId } == true)
        await store.retrieve("zqxqz-no-match-\(marker)", answer: true)
        XCTAssertEqual(store.searchAnswer?.citations.count, 0)
        XCTAssertNotNil(store.searchAnswer)
        let reviewAPI = try XCTUnwrap(store.api)
        let settings = try await reviewAPI.request("GET", "/settings")
        _ = try await reviewAPI.request("PATCH", "/settings", [
            "base_version": try XCTUnwrap(settings.number("version")), "relations_enabled": false
        ], id: UUID())
        XCTAssertTrue(store.capture("检查合成待办的略过状态", kind: .task, audioId: nil, thoughtful: false))
        let dismissEntry = try XCTUnwrap(store.current)
        XCTAssertTrue(store.capture("整理合成回顾中的无日期待办", kind: .task, audioId: nil, thoughtful: false))
        let reviewEntry = try XCTUnwrap(store.current)
        await store.sync()
        await store.loadReview()
        let reviewCard = try XCTUnwrap(store.remoteReview.first { $0.kind == "undated_task" && $0.items.contains { $0.entryId == reviewEntry.id } })
        let dismissCard = try XCTUnwrap(store.remoteReview.first { $0.items.contains { $0.entryId == dismissEntry.id } })
        store.actOnReview(reviewCard, action: "snooze")
        store.actOnReview(dismissCard, action: "dismiss")
        XCTAssertTrue(store.remoteReview.isEmpty)
        let reopened = Store(directory: store.directory)
        XCTAssertNotNil(reopened.todaysReview)
        XCTAssertEqual(reopened.reviewCount, 0)
        for _ in 0..<30 {
            await store.sync()
            if !store.library.intents.contains(where: { $0.action == .reviewAction }) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(store.library.failedIntents.contains { $0.action == .reviewAction })
        await store.loadReview()
        XCTAssertEqual(store.todaysReview?.cards, [])
        XCTAssertEqual(Store(directory: store.directory).reviewCount, 0)

        let cite = Citation(entryId: articleId, title: article.title, source: "提炼", quote: "每条夜班交接异常都要注明负责人和复查时间")
        let vault = URL(fileURLWithPath: vaultPath)
        func files() -> [URL] {
            let iterator = FileManager.default.enumerator(at: vault, includingPropertiesForKeys: nil)
            return (iterator?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "md" }
        }
        let before = Set(files())
        let cancelled = await store.prepareExcerpt(Excerpt(text: "不写入的样例 " + marker, citations: [cite], target: .obsidian))
        XCTAssertNotNil(cancelled.hash, cancelled.error ?? "")
        XCTAssertEqual(Set(files()), before)
        XCTAssertTrue(store.cancelExcerpt(cancelled))
        await store.sync()
        let api = try XCTUnwrap(store.api)
        let cancelledOnServer = try await api.request("GET", "/knowledge/drafts/\(cancelled.id.wire)")
        XCTAssertEqual(cancelledOnServer.string("status"), "cancelled")
        let knowledgeQuote = "隔离知识查询使用铜制校验尺"
        let committed = await store.prepareExcerpt(Excerpt(text: "隔离精选 " + marker + "\n" + knowledgeQuote, citations: [cite], target: .obsidian))
        XCTAssertNotNil(committed.hash, committed.error ?? "")
        XCTAssertTrue(store.confirm(committed))
        XCTAssertTrue(store.confirm(committed))
        for _ in 0..<30 {
            await store.sync()
            if store.library.excerpts.first(where: { $0.id == committed.id })?.status == "synced" { break }
            try await Task.sleep(for: .milliseconds(180))
        }
        XCTAssertEqual(store.library.excerpts.first(where: { $0.id == committed.id })?.status, "synced")
        let inserted = Set(files()).subtracting(before)
        XCTAssertEqual(inserted.count, 1)
        let markdown = try String(contentsOf: XCTUnwrap(inserted.first), encoding: .utf8)
        XCTAssertTrue(markdown.contains("隔离精选 " + marker))
        XCTAssertFalse(markdown.contains("不写入的样例"))

        await store.retrieve("隔离精选 " + marker, answer: false, externalKnowledge: true)
        XCTAssertTrue(store.searchedKnowledge)
        XCTAssertTrue(store.knowledgeMatches.contains { $0.target == .obsidian })
        XCTAssertTrue(store.knowledgeUnavailable.contains { $0.contains("Basic Memory") })

        await store.retrieve(knowledgeQuote, answer: true)
        XCTAssertTrue(store.searchAnswer?.knowledge?.isEmpty == true, store.notice ?? "问答未返回")
        await store.retrieve(knowledgeQuote, answer: true, includeKnowledge: true)
        XCTAssertTrue(store.searchAnswer?.knowledge?.contains { $0.quote == knowledgeQuote && $0.path.contains("Obsidian") } == true,
                      store.searchAnswer?.text ?? store.notice ?? "问答未返回")
        let secondaryCode = try await api.request("POST", "/pairing/codes")
        let knowledgePeer = Store(directory: try profile())
        await knowledgePeer.pair(server: server, code: try XCTUnwrap(secondaryCode.string("code")), deviceName: "Mac 精选回读验收")
        try await settle(knowledgePeer)
        let synced = try XCTUnwrap(knowledgePeer.library.excerpts.first { $0.id == committed.id })
        XCTAssertEqual(synced.status, "synced")
        XCTAssertNil(knowledgePeer.library.excerpts.first { $0.id == cancelled.id })

        let destination = store.directory.appendingPathComponent("export.zip")
        try await api.export(to: destination)
        let exported = try Data(contentsOf: destination)
        XCTAssertEqual(Array(exported.prefix(4)), [0x50, 0x4b, 3, 4])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", destination.path, "items.json"]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let items = try XCTUnwrap(try JSONSerialization.jsonObject(with: output.fileHandleForReading.readDataToEndOfFile()) as? [JSON])
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertTrue(items.contains { $0.string("raw_text") == input })

        await knowledgePeer.withdrawExcerpt(synced)
        for _ in 0..<30 {
            await knowledgePeer.sync()
            if knowledgePeer.library.excerpts.first(where: { $0.id == committed.id })?.status == "withdrawn" { break }
            try await Task.sleep(for: .milliseconds(180))
        }
        XCTAssertEqual(knowledgePeer.library.excerpts.first(where: { $0.id == committed.id })?.status, "withdrawn")
        XCTAssertEqual(Set(files()), before)
        await store.sync()
        XCTAssertEqual(store.library.excerpts.first(where: { $0.id == committed.id })?.status, "withdrawn")
    }

    @MainActor
    func testLiveServerSpeechPreservesEditedInputAndAttachment() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["SHIYE_LIVE_URL"], let codeFile = env["SHIYE_LIVE_VOICE_CODE_FILE"],
              let audioFile = env["SHIYE_LIVE_AUDIO"] else { throw XCTSkip("Requires isolated speech fixture service.") }
        let code = try XCTUnwrap(String(contentsOfFile: codeFile, encoding: .utf8).split(separator: "\n").first)
        let store = Store(directory: try profile())
        let voice = UUID()
        try FileManager.default.copyItem(at: URL(fileURLWithPath: audioFile), to: store.audioURL(voice))
        let draft = "手动核对的合成原文"
        XCTAssertTrue(store.capture(draft, kind: .note, audioId: voice, thoughtful: false))
        let id = try XCTUnwrap(store.current?.id)
        await store.pair(server: server, code: String(code), deviceName: "Mac 隔离服务器转写验收")
        try await settle(store)
        let record = try await awaitEntry(in: store, id: id) {
            ["succeeded", "failed", "unavailable"].contains($0.serverTranscription?.state ?? "")
        }
        XCTAssertEqual(record.serverTranscription?.state, "succeeded", record.serverTranscription?.error ?? "")
        XCTAssertEqual(record.serverTranscription?.provider, "openai_compatible/shiye-speech-fixture")
        XCTAssertEqual(record.serverTranscription?.text, "夜班交接，请核对负责人和复查时间。")
        XCTAssertEqual(record.originalText, draft)
        XCTAssertEqual(record.bodyText, draft)
        let reopened = Store(directory: store.directory)
        XCTAssertEqual(reopened.entries.first { $0.id == id }?.serverTranscription, record.serverTranscription)
        XCTAssertGreaterThan(try AVAudioPlayer(contentsOf: reopened.audioURL(voice)).duration, 3)
    }

    @MainActor
    func testVoiceClearedBlankDraftAndDurableQueueOrder() throws {
        let draft = CaptureDraft()
        XCTAssertFalse(draft.keepBlankBody)
        // No transcript, no-op edit, or whitespace without prior text must not request blank PATCH.
        draft.updateText("")
        XCTAssertFalse(draft.keepBlankBody)
        draft.updateText("   ")
        draft.updateText("")
        XCTAssertFalse(draft.keepBlankBody)
        draft.appendTranscript("   ")
        XCTAssertFalse(draft.keepBlankBody)

        // Machine transcript followed by explicit clearing sets keepBlankBody.
        draft.appendTranscript("本机转写文字")
        XCTAssertFalse(draft.keepBlankBody)
        draft.updateText("")
        XCTAssertTrue(draft.keepBlankBody)

        // Re-entering text or adopting new transcript clears the flag.
        draft.updateText("手动补充")
        XCTAssertFalse(draft.keepBlankBody)
        draft.updateText("  ")
        XCTAssertTrue(draft.keepBlankBody)
        draft.appendTranscript("再次转写")
        XCTAssertFalse(draft.keepBlankBody)
        draft.updateText("")
        XCTAssertTrue(draft.keepBlankBody)
        draft.resetClearingIfBlank()
        XCTAssertFalse(draft.keepBlankBody)

        let directory = try profile()
        let store = Store(directory: directory)
        let clearedAudio = UUID()
        let plainAudio = UUID()
        try Data([1, 2, 3]).write(to: store.audioURL(clearedAudio))
        try Data([4, 5, 6]).write(to: store.audioURL(plainAudio))

        XCTAssertTrue(store.capture("", kind: nil, audioId: clearedAudio, thoughtful: false, keepBlankBody: true))
        let clearedId = try XCTUnwrap(store.current?.id)
        XCTAssertTrue(store.capture("", kind: nil, audioId: plainAudio, thoughtful: false, keepBlankBody: false))
        let plainId = try XCTUnwrap(store.current?.id)

        let clearedIntents = store.library.intents.filter { $0.entryId == clearedId }
        let plainIntents = store.library.intents.filter { $0.entryId == plainId }
        XCTAssertEqual(clearedIntents.count, 2)
        XCTAssertNil(clearedIntents[0].previous)
        XCTAssertNotNil(clearedIntents[1].previous)
        XCTAssertEqual(clearedIntents[1].wire?.method, "PATCH")
        XCTAssertEqual(clearedIntents[1].wire?.path, "/items/\(clearedId.wire)")
        let patchJSON = try XCTUnwrap(clearedIntents[1].wire?.body.flatMap {
            try JSONSerialization.jsonObject(with: $0) as? JSON
        })
        XCTAssertEqual(patchJSON.number("base_version"), 1)
        XCTAssertEqual(patchJSON.string("body_text"), "")
        XCTAssertEqual(plainIntents.count, 1)
        XCTAssertNil(plainIntents[0].previous)

        // Order, operation IDs, and frozen PATCH payload survive process restart offline.
        let reopened = Store(directory: directory)
        let reloaded = reopened.library.intents.filter { $0.entryId == clearedId }
        XCTAssertEqual(reloaded.map(\.id), clearedIntents.map(\.id))
        XCTAssertEqual(reloaded.map(\.wire), clearedIntents.map(\.wire))
    }

    @MainActor
    func testLiveVoiceClearedBlankVsAutoFillAndRetry() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["SHIYE_LIVE_URL"], let codeFile = env["SHIYE_LIVE_BLANK_VOICE_CODE_FILE"],
              let audioFile = env["SHIYE_LIVE_AUDIO"] else { throw XCTSkip("Requires isolated speech fixture service.") }
        let code = try XCTUnwrap(String(contentsOfFile: codeFile, encoding: .utf8).split(separator: "\n").first)
        let directory = try profile()
        let store = Store(directory: directory)

        // Stage two offline voice records: one intentionally cleared, one untouched (auto-fill).
        let clearedVoice = UUID()
        let plainVoice = UUID()
        let audioData = try Data(contentsOf: URL(fileURLWithPath: audioFile))
        try audioData.write(to: store.audioURL(clearedVoice))
        try audioData.write(to: store.audioURL(plainVoice))

        let draft = CaptureDraft()
        draft.appendTranscript("待清空的本机转写")
        draft.updateText("")
        XCTAssertTrue(draft.keepBlankBody)
        XCTAssertTrue(store.capture(draft.text, kind: nil, audioId: clearedVoice, thoughtful: false,
                                    keepBlankBody: draft.keepBlankBody))
        let clearedId = try XCTUnwrap(store.current?.id)

        XCTAssertTrue(store.capture("", kind: nil, audioId: plainVoice, thoughtful: false, keepBlankBody: false))
        let plainId = try XCTUnwrap(store.current?.id)

        let queuedIds = store.library.intents.map(\.id)
        XCTAssertEqual(queuedIds.count, 3)

        // Simulate kill & restart while offline; verify exact intent order and IDs persist.
        let restarted = Store(directory: directory)
        XCTAssertEqual(restarted.library.intents.map(\.id), queuedIds)

        // Pair and let initial sync settle, OR first test response-loss replay on a third cleared voice item.
        await restarted.pair(server: server, code: String(code), deviceName: "Mac 清空留空隔离验收")
        try await settle(restarted)

        let clearedEntry = try await awaitEntry(in: restarted, id: clearedId) {
            ["succeeded", "failed", "unavailable"].contains($0.serverTranscription?.state ?? "")
        }
        let plainEntry = try await awaitEntry(in: restarted, id: plainId) {
            ["succeeded", "failed", "unavailable"].contains($0.serverTranscription?.state ?? "")
        }
        let expected = "夜班交接，请核对负责人和复查时间。"
        XCTAssertEqual(clearedEntry.serverTranscription?.state, "succeeded", clearedEntry.serverTranscription?.error ?? "")
        XCTAssertEqual(clearedEntry.serverTranscription?.text, expected)
        XCTAssertEqual(clearedEntry.bodyText, "")
        XCTAssertEqual(plainEntry.serverTranscription?.state, "succeeded", plainEntry.serverTranscription?.error ?? "")
        XCTAssertEqual(plainEntry.serverTranscription?.text, expected)
        XCTAssertEqual(plainEntry.bodyText, expected)

        let api = try XCTUnwrap(restarted.api)
        let remoteCleared = try await api.request("GET", "/items/\(clearedId.wire)")
        let remotePlain = try await api.request("GET", "/items/\(plainId.wire)")
        XCTAssertEqual(remoteCleared.string("body_text"), "")
        XCTAssertEqual(remotePlain.string("body_text"), expected)

        // Simulate response loss after server processed BOTH create and blank PATCH, then kill & retry.
        let replayVoice = UUID()
        try audioData.write(to: restarted.audioURL(replayVoice))
        XCTAssertTrue(restarted.capture("", kind: nil, audioId: replayVoice, thoughtful: false, keepBlankBody: true))
        let replayId = try XCTUnwrap(restarted.current?.id)
        let replayEntry = try XCTUnwrap(restarted.entries.first { $0.id == replayId })
        let replayIntents = restarted.library.intents.filter { $0.entryId == replayId }
        XCTAssertEqual(replayIntents.count, 2)
        let digest = SHA256.hash(data: audioData).map { String(format: "%02x", $0) }.joined()
        let createWire = try API.wire("POST", "/items", [
            "id": replayId.wire, "type": replayEntry.kind.rawValue, "text": "",
            "captured_at": API.timestamp(replayEntry.createdAt), "timezone": replayEntry.timezone,
            "capture_mode": "save_only", "allow_duplicate": true,
            "attachments": [["id": replayVoice.wire, "kind": "audio", "filename": "voice.m4a",
                             "mime_type": "audio/mp4", "byte_size": audioData.count, "sha256": digest]]
        ])
        XCTAssertTrue(restarted.transaction {
            if let index = $0.intents.firstIndex(where: { $0.id == replayIntents[0].id }) {
                $0.intents[index].wire = createWire
            }
        })
        let patchWire = try XCTUnwrap(replayIntents[1].wire)
        _ = try await api.send(createWire, id: replayIntents[0].id)
        _ = try await api.send(patchWire, id: replayIntents[1].id)

        // Reopen store before acknowledging either response; both intents remain queued with same IDs.
        let afterCrash = Store(directory: directory)
        XCTAssertEqual(afterCrash.library.intents.filter { $0.entryId == replayId }.map(\.id), replayIntents.map(\.id))
        await afterCrash.sync()
        XCTAssertTrue(afterCrash.library.intents.isEmpty)
        XCTAssertTrue(afterCrash.library.failedIntents.isEmpty)
        let replayed = try await awaitEntry(in: afterCrash, id: replayId) {
            ["succeeded", "failed", "unavailable"].contains($0.serverTranscription?.state ?? "")
        }
        XCTAssertEqual(replayed.serverTranscription?.state, "succeeded")
        XCTAssertEqual(replayed.serverTranscription?.text, expected)
        XCTAssertEqual(replayed.bodyText, "")
        let remoteReplayed = try await api.request("GET", "/items/\(replayId.wire)")
        XCTAssertEqual(remoteReplayed.string("body_text"), "")
    }

    @MainActor
    func testEveryUserEditOfASyncedRecordIsQueued() throws {
        let store = Store(directory: try profile())
        func synced(_ text: String, _ kind: Kind) throws -> Entry {
            XCTAssertTrue(store.capture(text, kind: kind, audioId: nil, thoughtful: false))
            let id = try XCTUnwrap(store.current?.id)
            XCTAssertTrue(store.transaction {
                $0.intents.removeAll()
                let row = $0.entries.firstIndex { $0.id == id }!
                $0.entries[row].version = 1
            })
            return try XCTUnwrap(store.entries.first { $0.id == id })
        }
        func sent() throws -> [JSON] {
            defer { _ = store.transaction { $0.intents.removeAll() } }
            return try store.library.intents.compactMap {
                guard let wire = try $0.wire ?? store.wire(for: $0) else { return nil }
                var fields = try wire.body.map { try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? JSON) } ?? [:]
                fields["request"] = wire.method + " " + wire.path.components(separatedBy: "/").dropFirst(3).joined(separator: "/")
                return fields
            }
        }
        for from in [Kind.idea, .note] {
            let entry = try synced("记录夹具状态 \(from.rawValue)", from)
            store.correctKind(entry, .task)
            let requests = try sent()
            XCTAssertEqual(requests.map { $0.string("type") }, ["task"])
            XCTAssertEqual(requests.map { $0.string("request") }, ["PATCH "])
        }
        // A suggested time in the text makes the local reminder "proposed".
        let dated = try synced("明天下午清点", .note)
        store.correctKind(dated, .task)
        XCTAssertEqual(store.entries.first { $0.id == dated.id }?.reminder?.status, .proposed)
        XCTAssertEqual(try sent().map { $0.string("type") }, ["task"])

        let both = try synced("一起修改", .note)
        var edited = both
        edited.kind = .task
        edited.title = "改过的标题"
        edited.bodyText = "改过的正文"
        edited.reminder = Reminder()
        XCTAssertTrue(store.put(edited))
        let together = try XCTUnwrap(try sent().first)
        XCTAssertEqual([together.string("type"), together.string("title"), together.string("body_text")], ["task", "改过的标题", "改过的正文"])

        let ready = try synced("改完立即设提醒", .note)
        store.correctKind(ready, .task)
        store.setReminder(ready, status: .scheduled, date: Date().addingTimeInterval(7200))
        XCTAssertEqual(try sent().map { $0.string("request") }, ["PATCH ", "PUT reminder"])

        // A copy held by an open menu must not overwrite what sync brought in meanwhile.
        let stale = try synced("旧副本", .idea)
        XCTAssertTrue(store.transaction {
            let row = $0.entries.firstIndex { $0.id == stale.id }!
            $0.entries[row].title = "转写后的标题"
            $0.entries[row].bodyText = "转写后的正文"
        })
        store.archive(stale)
        store.correctKind(stale, .note)
        let fresh = try sent()
        XCTAssertFalse(fresh.contains { $0["title"] != nil || $0["body_text"] != nil })
        XCTAssertEqual(fresh.last?.string("type"), "note")

        let article = try synced("网页 https://example.org/a", .article)
        XCTAssertTrue(store.supplement(article, with: "同一段正文", partial: true))
        _ = try sent()
        XCTAssertTrue(store.supplement(article, with: "同一段正文", partial: false))
        XCTAssertEqual(try sent().map { $0.string("coverage") }, ["full"])
    }

    @MainActor
    func testReminderConflictCardStatesTheServerAndOffersOnlyWhatWorks() throws {
        let later = Date().addingTimeInterval(7200)
        func entry(_ kind: Kind, _ status: Reminder.Status?, task: String? = "open") -> Entry {
            var value = Entry(kind: kind, title: "清点", originalText: "清点")
            value.reminder = status.map { Reminder(status: $0, date: $0 == .scheduled ? later : nil, id: UUID(), version: 2) }
            value.taskStatus = kind == .task ? task : nil
            return value
        }
        let cases: [(Reminder.Status, Entry, String, String?)] = [
            (.scheduled, entry(.task, .completed, task: "done"), "已完成", "重新打开并采用本地草稿"),
            (.scheduled, entry(.task, .undated, task: "dropped"), "已取消事项", "重新打开并采用本地草稿"),
            (.scheduled, entry(.task, .undated), "已取消提醒", "采用本地草稿"),
            (.scheduled, entry(.note, nil), "已改为笔记（不再是待办）", "采用本地草稿"),
            (.completed, entry(.task, .completed, task: "done"), "已完成", nil),
            (.completed, entry(.task, .undated, task: "dropped"), "已取消事项", "采用本地草稿"),
            (.undated, entry(.task, .completed, task: "done"), "已完成", nil),
            (.undated, entry(.note, nil), "已改为笔记（不再是待办）", nil),
        ]
        for (wanted, server, state, button) in cases {
            let summary = Store.reminderDraftSummary(entry(.task, wanted), server: server)
            XCTAssertEqual(summary.server, state)
            XCTAssertEqual(summary.redo, button, "\(wanted) on \(state)")
        }
        XCTAssertTrue(Store.reminderDraftSummary(entry(.task, .scheduled), server: entry(.task, .scheduled)).server.hasPrefix("已改期至 "))
    }

    @MainActor
    func testDismissedSuggestionStaysDismissedAfterSync() throws {
        let store = Store(directory: try profile())
        XCTAssertTrue(store.capture("明天下午提醒我清点", kind: .task, audioId: nil, thoughtful: false))
        let entry = try XCTUnwrap(store.current)
        let date = try XCTUnwrap(entry.reminder?.date)
        store.setReminder(entry, status: .undated)
        let item: JSON = ["id": entry.id.wire, "version": 1, "type": "task", "title": "清点", "raw_text": entry.originalText,
                          "task": ["status": "open", "candidate": ["remind_at": API.timestamp(date), "timezone": entry.timezone]] as JSON]
        XCTAssertTrue(store.transaction { db in
            db.intents.removeAll()
            Store.merge(item, into: &db)
        })
        XCTAssertEqual(store.entries.first?.reminder?.status, .undated)
    }

    @MainActor
    func testLiveTypeBlankReminderConflictsAndRetype() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["SHIYE_LIVE_URL"], let codeFile = env["SHIYE_LIVE_EDIT_CODE_FILE"],
              let audioFile = env["SHIYE_LIVE_AUDIO"] else { throw XCTSkip("Requires isolated speech fixture service.") }
        let code = try XCTUnwrap(String(contentsOfFile: codeFile, encoding: .utf8).split(separator: "\n").first)
        let spoken = env["SHIYE_LIVE_SPEECH_TEXT"] ?? "夜班交接，请核对负责人和复查时间。"
        let directory = try profile()
        let store = Store(directory: directory)
        func captured(_ text: String, audio: UUID? = nil) throws -> Entry {
            XCTAssertTrue(store.capture(text, kind: nil, audioId: audio, thoughtful: false))
            return try XCTUnwrap(store.current)
        }
        // The Mac's offline guess differs from the server's for both of these.
        let action = try captured("整理供应商打样反馈")
        XCTAssertEqual(action.kind, .idea)
        let question = try captured("要不要明天下午再试一次？")
        XCTAssertEqual(question.kind, .task)
        let finished = try captured("要不要明天下午清点夹具？")
        store.setReminder(finished, status: .completed)
        let voiceId = UUID()
        try FileManager.default.copyItem(at: URL(fileURLWithPath: audioFile), to: store.audioURL(voiceId))
        let voice = try captured("", audio: voiceId)

        await store.pair(server: server, code: String(code), deviceName: "Mac 类型识别验收")
        try await settle(store)
        let heard = try await awaitEntry(in: store, id: voice.id) { $0.serverTranscription?.state == "succeeded" }
        XCTAssertTrue(store.library.failedIntents.isEmpty, store.library.failedIntents.first?.error ?? "")
        func row(_ store: Store, _ id: UUID) throws -> Entry { try XCTUnwrap(store.entries.first { $0.id == id }) }
        XCTAssertEqual(try row(store, action.id).kind, .task)
        XCTAssertEqual(try row(store, question.id).kind, .idea)
        XCTAssertNil(try row(store, question.id).reminder)
        XCTAssertEqual(try row(store, finished.id).kind, .task)
        XCTAssertEqual(try row(store, finished.id).reminder?.status, .completed)
        XCTAssertEqual(heard.bodyText, spoken)
        XCTAssertNotEqual(heard.title, "语音记录")

        // A second device sends the blank body after the transcript was filled in.
        let api = try XCTUnwrap(store.api)
        let before = try await api.request("GET", "/items/\(voice.id.wire)")
        XCTAssertEqual(before.string("type_source"), "auto")
        XCTAssertEqual(before.string("type"), heard.kind.rawValue)
        XCTAssertEqual(before.string("title"), heard.title)
        let pairing = try await api.request("POST", "/pairing/codes")
        let other = Store(directory: try profile())
        await other.pair(server: server, code: try XCTUnwrap(pairing.string("code")), deviceName: "第二设备")
        try await settle(other)
        XCTAssertEqual(try row(other, voice.id).title, heard.title)
        _ = try await XCTUnwrap(other.api).request("PATCH", "/items/\(voice.id.wire)",
                                                   ["base_version": 1, "body_text": ""], id: UUID())
        for device in [store, other] {
            await device.sync()
            let cleared = try row(device, voice.id)
            XCTAssertEqual(cleared.title, "语音记录")
            XCTAssertEqual(cleared.kind, .idea)
            XCTAssertNil(cleared.reminder)
            XCTAssertEqual(cleared.bodyText, "")
            XCTAssertEqual(cleared.serverTranscription?.text, spoken)
        }
        let after = try await api.request("GET", "/items/\(voice.id.wire)")
        XCTAssertEqual(after.string("title"), "语音记录")
        XCTAssertEqual(after.string("type"), "idea")
        XCTAssertEqual(after.number("version"), 2)
        print("Live type and blank: spoken kind=\(heard.kind.rawValue) title=\(heard.title) -> idea/语音记录")
        // One-time claims are rate limited, so the remaining scenarios share these two devices.
        try await checkReminderRejections(store, other: other)
        try await checkRetypeToTask(directory)
    }

    @MainActor
    private func checkReminderRejections(_ mac: Store, other: Store) async throws {
        let api = try XCTUnwrap(mac.api)
        func row(_ store: Store, _ id: UUID) throws -> Entry { try XCTUnwrap(store.entries.first { $0.id == id }) }
        let draftDate = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 9000).rounded())

        // confirmed: the Mac reschedules a stale plan (version_conflict). Without it: invalid_state.
        for (confirmed, adopt) in [(false, true), (true, true), (false, false)] {
            XCTAssertTrue(mac.capture("核对样机台账 \(UUID().wire)", kind: .task, audioId: nil, thoughtful: false))
            let id = try XCTUnwrap(mac.current?.id)
            await mac.sync()
            if confirmed {
                mac.setReminder(try row(mac, id), status: .scheduled, date: Date().addingTimeInterval(3600))
                await mac.sync()
            }
            await other.sync()
            other.setReminder(try row(other, id), status: .completed)
            await other.sync()
            mac.setReminder(try row(mac, id), status: .scheduled, date: draftDate)
            await mac.sync()
            XCTAssertTrue(mac.library.failedIntents.isEmpty, mac.library.failedIntents.first?.error ?? "")
            XCTAssertEqual(mac.library.conflicts[id.wire]?.reminder?.date, draftDate, "local change is kept")
            XCTAssertEqual(try row(mac, id).reminder?.status, .completed)
            XCTAssertNotNil(mac.notice)
            var remote = try await api.request("GET", "/items/\(id.wire)")
            XCTAssertEqual(remote.object("task").string("status"), "done", "nothing is reopened without a choice")

            mac.resolve(id, useLocal: adopt)
            await mac.sync()
            XCTAssertNil(mac.library.conflicts[id.wire])
            XCTAssertTrue(mac.library.failedIntents.isEmpty, mac.library.failedIntents.first?.error ?? "")
            remote = try await api.request("GET", "/items/\(id.wire)")
            XCTAssertEqual(remote.object("task").string("status"), adopt ? "open" : "done")
            XCTAssertEqual(remote.object("task").object("reminder").string("status"),
                           adopt ? "scheduled" : confirmed ? "completed" : nil)
            if adopt {
                XCTAssertEqual(remote.object("task").object("reminder").date("remind_at"), draftDate)
                XCTAssertEqual(try row(mac, id).reminder?.status, .scheduled)
            }
        }
    }

    @MainActor
    private func checkRetypeToTask(_ directory: URL) async throws {
        var store = Store(directory: directory)
        let api = try XCTUnwrap(store.api)
        func row(_ id: UUID) throws -> Entry { try XCTUnwrap(store.entries.first { $0.id == id }) }
        func idea(_ text: String) async throws -> UUID {
            XCTAssertTrue(store.capture(text + " " + UUID().wire, kind: .idea, audioId: nil, thoughtful: false))
            let id = try XCTUnwrap(store.current?.id)
            await store.sync()
            return id
        }
        func remote(_ id: UUID, _ type: String, reminder: String? = nil) async throws {
            await store.sync()
            XCTAssertTrue(store.library.intents.isEmpty)
            XCTAssertTrue(store.library.failedIntents.isEmpty, store.library.failedIntents.first?.error ?? "")
            XCTAssertTrue(store.library.conflicts.isEmpty)
            let item = try await api.request("GET", "/items/\(id.wire)")
            XCTAssertEqual(item.string("type"), type)
            XCTAssertEqual(item.string("type_source"), "user")
            XCTAssertEqual(item.object("task").object("reminder").string("status"), reminder)
            XCTAssertEqual(try row(id).kind.rawValue, type)
        }

        let online = try await idea("在线改分类")
        store.correctKind(try row(online), .task)
        try await remote(online, "task")

        let offline = try await idea("离线改分类")
        store.correctKind(try row(offline), .task)
        store = Store(directory: directory)
        try await remote(offline, "task")

        let lost = try await idea("响应丢失")
        store.correctKind(try row(lost), .task)
        let intent = try XCTUnwrap(store.library.intents.first)
        let wire = try XCTUnwrap(try store.wire(for: intent))
        XCTAssertTrue(store.transaction { $0.intents[0].wire = wire })
        _ = try await api.send(wire, id: intent.id)
        store = Store(directory: directory)
        try await remote(lost, "task")
        XCTAssertEqual(try row(lost).version, 2)

        let both = try await idea("标题正文和分类")
        var edited = try row(both)
        edited.kind = .task
        edited.title = "改过的标题"
        edited.bodyText = "改过的正文"
        edited.reminder = Reminder()
        XCTAssertTrue(store.put(edited))
        try await remote(both, "task")
        let saved = try await api.request("GET", "/items/\(both.wire)")
        XCTAssertEqual(saved.string("title"), "改过的标题")
        XCTAssertEqual(saved.string("body_text"), "改过的正文")

        let at = Date().addingTimeInterval(7200)
        let immediate = try await idea("改完立即设提醒")
        store.correctKind(try row(immediate), .task)
        store.setReminder(try row(immediate), status: .scheduled, date: at)
        try await remote(immediate, "task", reminder: "scheduled")

        // The server still holds the cancelled plan from the previous time it was a task.
        store.correctKind(try row(immediate), .note)
        try await remote(immediate, "note")
        store.correctKind(try row(immediate), .task)
        store.setReminder(try row(immediate), status: .scheduled, date: at.addingTimeInterval(3600))
        try await remote(immediate, "task", reminder: "scheduled")

        let undone = try await idea("确认后又取消")
        store.correctKind(try row(undone), .task)
        store.setReminder(try row(undone), status: .scheduled, date: at)
        store.setReminder(try row(undone), status: .undated)
        try await remote(undone, "task", reminder: "cancelled")
    }

    @MainActor
    private func awaitEntry(in store: Store, id: UUID, condition: (Entry) -> Bool) async throws -> Entry {
        for _ in 0..<45 {
            await store.sync()
            if let item = store.entries.first(where: { $0.id == id }), condition(item) { return item }
            try await Task.sleep(for: .milliseconds(180))
        }
        let item = store.entries.first { $0.id == id }
        throw ClientFailure(message: "Timed out waiting for item. Processing: \(item?.processingError ?? "none"); sync: \(store.syncStatus ?? "none"); messages: \(item?.messages.map { $0.status ?? "local" } ?? [])")
    }
    
    @MainActor
    private func settle(_ store: Store) async throws {
        for _ in 0..<60 {
            if store.library.settings.lastSync != nil { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("No sync receipt: \(store.syncStatus ?? "unknown")")
    }
}

@MainActor
private final class TestNotificationCenter: NotificationScheduling {
    var permission: UNAuthorizationStatus = .authorized
    var requests: [String: UNNotificationRequest] = [:]
    var added = 0

    func authorization() async -> UNAuthorizationStatus { permission }
    func pending() async -> [String] { Array(requests.keys) }
    var shown: [String] = []
    func delivered() async -> [String] { shown }
    func add(_ request: UNNotificationRequest) async throws {
        added += 1
        requests[request.identifier] = request
    }
    func remove(_ identifiers: [String]) {
        for id in identifiers { requests.removeValue(forKey: id) }
        shown.removeAll { identifiers.contains($0) }
    }
}

private struct SyncHTTPReply: Encodable {
    var status: Int = 200
    var contentType = "application/json"
    var body = ""
    var retryAfter: Int?
    var fault: String?

    static func html(_ status: Int, retryAfter: Int? = nil) -> Self {
        Self(status: status, contentType: "text/html", body: "<html><h1>\(status)</h1></html>", retryAfter: retryAfter)
    }

    static func json(_ status: Int, _ body: JSON) throws -> Self {
        Self(status: status, body: String(decoding: try API.json(body), as: UTF8.self))
    }

    static func page(_ cursor: String, changes: [JSON] = []) throws -> Self {
        try json(200, ["next_cursor": cursor, "changes": changes, "has_more": false])
    }

    static func fault(_ name: String) -> Self {
        Self(fault: name)
    }
}

private final class SyncHTTPFixture {
    struct Request: Decodable {
        let path: String
        let operation: String?
        let body: String?
    }

    let url: String
    private let log: URL
    private let process: Process

    init(in directory: URL, replies: [SyncHTTPReply]) throws {
        let config = directory.appendingPathComponent("replies.json")
        try JSONEncoder().encode(replies).write(to: config)
        log = directory.appendingPathComponent("requests.jsonl")
        try Data().write(to: log)
        process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-c", Self.script, config.path, log.path]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let port = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard UInt16(port) != nil else {
            if process.isRunning { process.terminate() }
            throw ClientFailure(message: "Could not start loopback sync fixture.")
        }
        url = "http://127.0.0.1:\(port)"
    }

    deinit {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }

    func requests() throws -> [Request] {
        try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map {
            try JSONDecoder().decode(Request.self, from: Data($0.utf8))
        }
    }

    private static let script = """
    import base64
    import errno
    import json
    import signal
    import socket
    import struct
    import sys
    import time
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    from pathlib import Path
    from threading import Lock

    replies = json.loads(Path(sys.argv[1]).read_text())
    log = Path(sys.argv[2])
    lock = Lock()
    count = 0

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def handle_request(self):
            global count
            body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
            with lock, log.open("a") as out:
                out.write(json.dumps(dict(path=self.path, operation=self.headers.get("Idempotency-Key"),
                                          body=base64.b64encode(body).decode() if body else None)) + "\\n")
                reply = replies[min(count, len(replies) - 1)]
                count += 1
            if reply.get("fault") == "reset":
                self.connection.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
                self.connection.close()
                return
            if reply.get("fault") == "timeout":
                time.sleep(60)
                return
            body = reply["body"].encode()
            self.send_response(reply["status"])
            self.send_header("Content-Type", reply["contentType"])
            self.send_header("Content-Length", str(len(body)))
            if "retryAfter" in reply:
                self.send_header("Retry-After", str(reply["retryAfter"]))
            self.end_headers()
            self.wfile.write(body)

        do_GET = do_POST = handle_request

    if replies[0].get("fault") == "refuse":
        # An unbound port refuses connections. A bound socket may drop them on macOS.
        with socket.socket() as candidate:
            candidate.bind(("127.0.0.1", 0))
            address = candidate.getsockname()
        with socket.socket() as probe:
            probe.settimeout(1)
            assert probe.connect_ex(address) == errno.ECONNREFUSED
        print(address[1], flush=True)
        signal.pause()
    else:
        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        print(server.server_port, flush=True)
        server.serve_forever()
    """
}
