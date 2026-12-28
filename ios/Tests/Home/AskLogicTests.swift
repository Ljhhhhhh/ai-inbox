import Foundation
import XCTest
@testable import Fubiao

final class AskLogicTests: XCTestCase {
    private func status(connected: Bool = true, authorization: SyncAuthorization = .allowStorageOnly,
                        block: SyncBlock? = nil, processing: Bool = true) -> SyncStatus {
        let connection = SyncConnection(address: URL(string: "https://example.invalid")!, serverID: UUID(),
                                        deviceID: UUID(), platform: "ios", enablesReminders: false)
        var status = SyncStatus(connection: connected ? connection : nil, authorization: authorization, block: block)
        status.processingAllowed = processing
        return status
    }

    private func hit(_ id: UUID, field: String = "body", snippet: String = "一段话", paragraph: String? = nil) -> SearchHit {
        SearchHit(itemID: id, title: "标题", field: field, snippet: snippet, paragraphID: paragraph)
    }

    func testFourStatesEachSayWhy() {
        XCTAssertEqual(ServerGate.of(nil), .unpaired)
        XCTAssertEqual(ServerGate.of(status(connected: false)), .unpaired)
        XCTAssertEqual(ServerGate.of(status(block: .needsPairing)), .reconnect)
        XCTAssertEqual(ServerGate.of(status(block: .differentLibrary)), .blocked)
        XCTAssertEqual(ServerGate.of(status(authorization: .declined)), .notAuthorized)
        XCTAssertEqual(ServerGate.of(status(processing: false)), .noConsent)
        XCTAssertEqual(ServerGate.of(status(block: .offline)), .offline)
        XCTAssertEqual(ServerGate.of(status()), .ready)
        for gate in [ServerGate.unpaired, .reconnect, .blocked, .notAuthorized, .noConsent] {
            XCTAssertFalse(gate.canAsk)
            XCTAssertNotNil(gate.askNotice)
        }
        // 离线可以先存本机，但要说明。
        XCTAssertTrue(ServerGate.offline.canAsk)
        XCTAssertNotNil(ServerGate.offline.askNotice)
        XCTAssertNil(ServerGate.ready.askNotice)
        XCTAssertFalse(ServerGate.unpaired.canSearchOnline)
        XCTAssertFalse(ServerGate.notAuthorized.canSearchOnline)
        XCTAssertTrue(ServerGate.noConsent.canSearchOnline)
        // 取服务器上的原件不要求处理授权，要求连得上、没停发。
        for blocked in [status(connected: false), status(block: .needsPairing), status(block: .differentLibrary),
                        status(authorization: .declined), status(block: .offline)] {
            XCTAssertNotNil(blocked.downloadBlocker)
        }
        for open in [status(), status(processing: false), status(authorization: .awaitingDecision)] {
            XCTAssertNil(open.downloadBlocker)
        }
        XCTAssertNil(status(block: .unsupportedProtection).downloadBlocker, "旧服务器仍可下载原件")
    }

    func testLateAnswerForAnOldQueryIsDropped() {
        var session = SearchSession()
        let old = UUID(), new = UUID()
        session.start("海")
        session.takeLocal([hit(old)], for: "海")
        session.searching(for: "海")
        session.start("海边 ")
        XCTAssertNil(session.local)
        session.takeRemote([hit(old)], for: "海")
        session.takeLocal([hit(old)], for: "海")
        XCTAssertTrue(session.hits.isEmpty)
        XCTAssertEqual(session.online, .off)
        session.takeLocal([hit(new)], for: "海边")
        XCTAssertEqual(session.hits.map(\.itemID), [new])
    }

    func testOnlineResultsSupplementWithoutDuplicates() {
        var session = SearchSession()
        let both = UUID(), localOnly = UUID(), remoteOnly = UUID()
        session.start("海")
        session.takeLocal([hit(both), hit(localOnly)], for: "海")
        XCTAssertEqual(session.hits.map(\.itemID), [both, localOnly])
        session.searching(for: "海")
        XCTAssertEqual(session.status(.ready), "正在向服务器查找…")
        session.takeRemote([hit(remoteOnly), hit(both, field: "snapshot", paragraph: "p2")], for: "海")
        XCTAssertEqual(session.hits.map(\.itemID), [remoteOnly, both, localOnly])
        XCTAssertEqual(session.hits[1].paragraphID, "p2")
        XCTAssertEqual(session.status(.ready), "找到 3 条记录")
        // 记录变了重查同一个词，旧结果不闪掉。
        session.start("海")
        XCTAssertEqual(session.hits.count, 3)
    }

    func testFailedOnlineSearchKeepsLocalResultsAndSaysSo() {
        var session = SearchSession()
        session.start("海")
        session.takeLocal([hit(UUID())], for: "海")
        session.takeRemote(nil, for: "海")
        XCTAssertEqual(session.hits.count, 1)
        XCTAssertTrue(session.status(.ready).contains("暂时连不上"))
        XCTAssertTrue(session.status(.offline).contains("离线"))
        XCTAssertTrue(session.status(.unpaired).contains("还没连接服务器"))
        XCTAssertTrue(session.status(.notAuthorized).contains("还没允许发到服务器"))
    }

    func testScopeNeverWidens() {
        let good = UUID(), storedOnly = UUID()
        let mixed = AskScope.narrowed(to: [(good, true), (storedOnly, false)], query: "海")
        XCTAssertEqual(mixed.scope?.ids, [good])
        XCTAssertEqual(mixed.scope?.left, 1)
        XCTAssertTrue(mixed.scope?.line.contains("另有 1 条") == true)
        // 一条都交不了时不能退成翻全部。
        let none = AskScope.narrowed(to: [(storedOnly, false)], query: "海")
        XCTAssertNil(none.scope)
        XCTAssertNotNil(none.problem)
        let many = AskScope.narrowed(to: (0...AskScope.limit).map { _ in (UUID(), true) }, query: "海")
        XCTAssertNil(many.scope)
        XCTAssertNotNil(many.problem)
    }

    func testDraftsSurviveAndKeepTheirScope() {
        let suite = "ask-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let drafts = AskDrafts(defaults: defaults)
        let scope = AskScope(ids: [UUID()], query: "海")
        var draft = drafts.opening(scope, prefill: "海")
        draft.text = "海边那家店叫什么"
        drafts.save(draft)
        XCTAssertEqual(drafts.opening(scope, prefill: "海"), draft)
        XCTAssertNil(drafts.load(scoped: false))
        // 换了范围不沿用旧草稿的范围。
        XCTAssertEqual(drafts.opening(AskScope(ids: [UUID()]), prefill: "山").text, "山")
        XCTAssertEqual(drafts.opening(.all, prefill: "").scope, .all)
        draft.text = "  "
        drafts.save(draft)
        XCTAssertNil(drafts.load(scoped: true))
        let question = UUID()
        drafts.remember(scope: scope, for: question)
        XCTAssertEqual(drafts.scope(for: question), scope)
        XCTAssertEqual(drafts.scope(for: UUID()), .all)
    }

    func testSourcesAreNamedForWhatTheyAre() {
        func label(_ field: String?, knowledge: Bool = false) -> String {
            AskText.sourceLabel(SourceCitation(number: 1, fromKnowledge: knowledge, field: field))
        }
        XCTAssertEqual(label("snapshot"), "网页原文")
        XCTAssertEqual(label("analysis"), "提炼，不是原文")
        XCTAssertEqual(label("attachment"), "附件识别")
        XCTAssertEqual(label("transcript"), "录音转写")
        XCTAssertEqual(label("note"), "你的备注")
        XCTAssertEqual(label(nil, knowledge: true), "知识库")
        XCTAssertEqual(label("something_new"), "引用")
        XCTAssertEqual(AskText.snippet(hit(UUID(), field: "analysis", snippet: "要点")), "提炼：要点")
        XCTAssertNil(AskText.snippet(hit(UUID(), field: "title", snippet: "标题")))
        XCTAssertEqual(HitTarget.of(paragraphID: "p1", messageID: nil), .paragraph("p1"))
        let message = UUID()
        XCTAssertEqual(HitTarget.of(paragraphID: nil, messageID: message), .message(message))
        XCTAssertEqual(HitTarget.of(paragraphID: nil, messageID: nil), .record)
    }

    func testWaitingWordsMatchWhatActuallyHappened() {
        func question(_ state: String, error: String? = nil) -> AskedQuestion {
            AskedQuestion(id: UUID(), question: "问", status: state, errorMessage: error, createdAt: Date())
        }
        XCTAssertNil(AskText.waiting(question("succeeded"), gate: .ready))
        XCTAssertEqual(AskText.waiting(question("waiting"), gate: .offline)?.title, "问题已存本机，连上后发出去")
        XCTAssertEqual(AskText.waiting(question("running"), gate: .offline)?.title, "现在离线，连上网后再取回答")
        XCTAssertEqual(AskText.waiting(question("failed", error: "超时了"), gate: .ready)?.detail, "超时了")
        XCTAssertTrue(AskText.waiting(question("invalidated"), gate: .ready)?.title.contains("失效") == true)
        // 以后新增的状态按还没答完处理。
        XCTAssertTrue(AskText.stillRunning("reranking"))
        XCTAssertFalse(AskText.stillRunning("invalidated"))
        XCTAssertEqual(AskText.todoTitle("什么时候\n交房租"), "确认：什么时候 交房租")
    }
}
