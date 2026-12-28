#if DEBUG
import AppKit
import SwiftUI

/// `SHIYE_BOARD=seek-… / review-… / library-… / share-…`：索问、回顾、精选、分享的各种情况。
/// 只改隔离目录和本进程内存，不联网、不碰钥匙串。返回要整个换上的画面。
extension Fixtures {
    @MainActor static func seekBoard(_ board: String, store: Store) -> NSView? {
        guard store.fixture,
              ["seek-", "review-", "library-", "share-"].contains(where: board.hasPrefix) else { return nil }
        store.nextAutomaticSync = .distantFuture
        let now = Date()
        var entries = Fixtures.board("due")
        if let row = entries.firstIndex(where: { $0.title == "给王老师回电话" }) {
            entries[row].reminder?.date = now.addingTimeInterval(-20 * 60)
        }
        var passport = Entry(kind: .task, title: "把护照照片洗出来", originalText: "把护照照片洗出来")
        passport.reminder = Reminder(status: .undated, date: nil)
        passport.createdAt = now.addingTimeInterval(-3 * 86400)
        var slow = Entry(kind: .idea, title: "下次拍瀑布用慢门", originalText: "下次拍瀑布用慢门，带上减光镜和擦镜布")
        slow.createdAt = now.addingTimeInterval(-30 * 86400)
        entries += [passport, slow]
        _ = store.transaction { library in
            library.entries = entries
            library.intents = []
            library.settings.onboarding = nil
        }
        let photo = entries.first { $0.title == "海边摄影，试试把快门放慢" }!
        let idea = entries.first { $0.kind == .idea && $0.title.hasPrefix("周末") }!

        func paired() {
            let server = "https://shiye.example.invalid"
            _ = store.transaction {
                $0.settings.server = server
                $0.settings.serverId = "board"
                $0.settings.deviceId = UUID()
            }
            store.credentials = Credentials(token: "board", server: server)
            store.capabilities = ServerCapabilities([
                "ai": ["available": true],
                "knowledge": [
                    ["target": "obsidian", "available": true, "writable": true, "location": "摄影笔记"],
                    ["target": "basic_memory", "available": false, "writable": false, "reason": "这个目录现在是只读的。"]
                ]
            ])
        }
        let cites = [
            Citation(entryId: photo.id, paragraphId: "1", title: photo.title, source: "网页", quote: "半秒留得住浪的形状，八秒以上才会成雾"),
            Citation(entryId: slow.id, paragraphId: nil, title: slow.title, source: "手记", quote: "带上减光镜和擦镜布")
        ]
        let question = "拍海浪用多长的快门合适？"
        func answer(_ citations: [Citation], _ text: String, knowledge: [KnowledgeCitation]? = nil, failed: Bool? = nil) {
            store.searchQuery = question
            store.searchHits = citations
            store.searchAnswer = StandingAnswer(text: text, citations: citations, scope: nil, questionId: UUID(),
                                                points: nil, knowledge: knowledge, failed: failed)
        }
        let good = "想看清浪的形状用半秒左右，想拍成雾要八秒以上。你记过一条瀑布的想法，也提到先从慢门试起，但没有写具体档位。[1][2]"

        SeekBoard.current = SeekBoard()
        switch board {
        case "seek-open":
            paired()
            store.navigate(.search)
        case "seek-typing":
            paired()
            store.navigate(.search)
            SeekBoard.current.query = "慢门"
        case "seek-answer", "seek-knowledge", "seek-long":
            paired()
            store.navigate(.search)
            answer(cites, board == "seek-long" ? String(repeating: good, count: 8) : good, knowledge: board == "seek-knowledge"
                ? [KnowledgeCitation(id: 3, title: "曝光基础", path: "摄影笔记/曝光.md", quote: "曝光时间每增加一倍，进光量增加一档。")] : nil)
            SeekBoard.current.knowledge = board == "seek-knowledge"
        case "seek-asking":
            paired()
            store.navigate(.search)
            store.searchQuery = question
            store.asking = true
        case "seek-noevidence":
            paired()
            store.navigate(.search)
            answer([], "记录里只提到慢门和减光镜，没有写快门档位。")
            store.searchHits = [cites[0]]
        case "seek-nothing":
            paired()
            store.navigate(.search)
            SeekBoard.current.query = "冲浪板"
        case "seek-offline":
            store.navigate(.search)
        case "seek-offline-ask":
            store.navigate(.search)
            store.searchQuery = "慢门"
            store.searchHits = LocalSearch.citations(for: "慢门", entries: store.entries)
            store.searchAnswer = StandingAnswer(text: "还没有连接服务器，不能生成回答。以下是本机记录里的相关原句：",
                                                citations: store.searchHits)
        case "seek-failed":
            paired()
            store.navigate(.search)
            store.searchQuery = "慢门"
            store.searchHits = LocalSearch.citations(for: "慢门", entries: store.entries)
            SeekBoard.current.failure = "搜索或问答未完成。互联网连接似乎已断开。"
        case "seek-history":
            paired()
            store.navigate(.search)
            store.askedQuestions = [AskedQuestion(id: UUID(), text: question, date: now.addingTimeInterval(-3600)),
                                    AskedQuestion(id: UUID(), text: "上周记了哪些想法？", date: now.addingTimeInterval(-86400))]
            store.recentSeekQueries = ["慢门"]
            SeekBoard.current.history = true

        case "review-full", "review-completed":
            let relation = ReviewCard(["id": UUID().uuidString, "kind": "relation", "reason": "和那条想法说的是同一个阳台。",
                                       "insight": "花架挪到东边以后，薄荷也能活。",
                                       "items": [["item_id": idea.id.wire, "title": idea.title, "quote": "上午晒得到太阳"]]])
            let reread = entries.first { $0.title == "为什么老城区的路总是弯的" }!
            let card = ReviewCard(["id": UUID().uuidString, "kind": "revisit", "reason": "昨天收下，还没读过。",
                                   "items": [["item_id": reread.id.wire, "title": reread.title, "quote": "路跟着旧河道和地界走"]]])
            _ = store.transaction {
                $0.dailyReview = DailyReview(date: now, timezone: TimeZone.current.identifier,
                                             cards: [card, relation].compactMap { $0 })
            }
            ReviewBoard.strike = board == "review-completed"
            store.navigate(.review)
        case "review-done", "review-off":
            _ = store.transaction {
                $0.entries = []
                $0.settings.showReview = board == "review-done"
            }
            store.navigate(.review)

        case _ where board.hasPrefix("library-"):
            if board != "library-offline" { paired() }
            var draft = Excerpt(text: "半秒留得住浪的形状，八秒以上才会成雾。", citations: [cites[0]], target: .obsidian)
            var step = ExcerptView.Step.choose
            if board != "library-choose" && board != "library-offline" {
                draft.version = 1
                draft.hash = "board"
                draft.destination = "摄影笔记/慢门.md"
                draft.preview = " ## 快门档位\n 1/4 秒：水面有拖影\n+半秒留得住浪的形状，八秒以上才会成雾。\n+来自「海边摄影，试试把快门放慢」"
                step = board == "library-preview" ? .preview : .status
            }
            if board == "library-preview-failed" { draft.error = "目标库暂时打不开。"; step = .choose }
            if step == .status && board != "library-queued" {
                var stored = draft
                switch board {
                case "library-written": stored.writeStatus = "written"
                case "library-failed": stored.writeStatus = "failed"; stored.error = "磁盘空间不够，没有写入。"
                case "library-conflict": stored.writeStatus = "conflict"
                default: break
                }
                _ = store.transaction { $0.excerpts = [stored] }
            }
            return host(ExcerptView(store: store, initial: draft, step: step)
                .clipShape(RoundedRectangle(cornerRadius: 14)))

        default:
            var shared = photo
            shared.coverage = "full"
            shared.sourceUrl = URL(string: "https://example.com/slow-shutter")
            shared.reading?.summary = "想把海浪拍成雾，关键在减光。日落前后一小时光线够弱，不加滤镜也能到半秒。"
            shared.reading?.keyPoints = ["半秒留得住浪的形状，八秒以上才会成雾。", "脚架压低，挂上包，海风里更稳。", "先对焦，再装减光镜。"]
            if board == "share-long" {
                shared.reading?.keyPoints = Array(repeating: "先对焦，再装减光镜，装上以后关掉自动对焦，免得重新找焦点。", count: 30)
            }
            if board == "share-sensitive" {
                shared.sourceUrl = URL(string: "https://example.com/slow-shutter?signature=fixture-only&token=not-real#private")
            }
            if board == "share-title-long" {
                shared.title = String(repeating: "海边摄影，慢门记录浪的形状。", count: 6) + "标题末尾"
            }
            var parts = shared.shareParts
            if board == "share-idea" { parts = idea.shareParts }
            let style: PosterStyle = board == "share-night" ? .night : board == "share-plain" ? .plain : .sea
            if let directory = ProcessInfo.processInfo.environment["SHIYE_BOARD_OUTPUT"],
               let image = SharePoster.render(parts, style: style) {
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: directory).appendingPathComponent("poster-" + board.dropFirst(6) + ".png"))
            }
            return host(PosterPanel(parts: parts, style: style,
                                    previewReduceMotion: board == "share-reduced-motion", close: {})
                .clipShape(RoundedRectangle(cornerRadius: 14)))
        }
        return nil
    }

    /// 弹窗类画板：垫上遮罩色，放在窗口正中。
    @MainActor private static func host(_ view: some View) -> NSView {
        NSHostingView(rootView: ZStack {
            Palette.paper
            Palette.scrim
            view.shadow(color: Palette.shadow, radius: 20, y: 10)
        }
        .font(.ui(15))
        .foregroundStyle(Palette.ink)
        .tint(Palette.teal))
    }
}
#endif
