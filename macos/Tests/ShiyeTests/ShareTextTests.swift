import XCTest
@testable import Shiye

final class ShareTextTests: XCTestCase {
    private func article() -> Entry {
        var entry = Entry(kind: .article, title: "标题", originalText: "https://x.com/a")
        entry.sourceUrl = URL(string: "https://x.com/a")
        entry.coverage = "full"
        entry.reading = Reading(judgment: "内容提炼", reason: "", summary: "提炼。", recommendations: [], keyPoints: ["一", "二"])
        return entry
    }

    func testArticleCarriesSummaryPointsAndLink() {
        XCTAssertEqual(article().shareText(), "标题\n\n【内容提炼】\n提炼。\n\n【要点】\n1. 一\n2. 二\n\n原文：https://x.com/a")
        XCTAssertEqual(article().shareText(markdown: true),
                       "# 标题\n\n## 内容提炼\n提炼。\n\n## 要点\n1. 一\n2. 二\n\n原文：<https://x.com/a>")
    }

    func testPartialIsMarkedAndNoneDropsAnalysis() {
        var entry = article()
        entry.coverage = "partial"
        XCTAssertTrue(entry.shareText().contains("（仅读到部分正文，以下基于已取得的片段）"))
        entry.reading?.reason = "没有识别到口播，以下依据画面提炼。提炼只基于已取得的部分。"
        XCTAssertTrue(entry.shareText().contains("（没有识别到口播，以下依据画面提炼。提炼只基于已取得的部分）"))
        XCTAssertFalse(entry.shareText().contains("仅读到部分正文"))
        entry.extractionState = "partial"
        entry.extractionMessage = "没有识别到口播，以下依据画面提炼。"
        XCTAssertTrue(entry.shareText().contains("（没有识别到口播，以下依据画面提炼）"))
        entry.coverage = "full"
        entry.extractionState = "succeeded"
        entry.extractionMessage = "视频无音轨，以下依据画面提炼。"
        XCTAssertFalse(entry.shareText().contains("仅读到部分正文"))
        XCTAssertFalse(entry.shareText().contains("视频无音轨"))
        entry.coverage = "none"
        XCTAssertEqual(entry.shareText(), "标题\n\n原文：https://x.com/a")
    }

    func testIdeaCarriesBodyOnce() {
        XCTAssertEqual(Entry(kind: .idea, title: "周末做个…", originalText: "周末做个小工具").shareText(), "周末做个小工具")
    }

    func testOnlyArticlesAndIdeasAreShareable() {
        XCTAssertTrue(article().isShareable)
        XCTAssertFalse(Entry(kind: .task, title: "", originalText: "").isShareable)
        XCTAssertFalse(Entry(kind: .note, title: "", originalText: "").isShareable)
    }

    func testPrivateQueryAndFragmentStayOutOfTextAndMarkdown() {
        var entry = article()
        let original = "https://example.com/article?t%6Fken=fixture-token&sig=fixture-signature#fixture-fragment"
        let second = "https://example.org/context?key=fixture-key"
        entry.sourceUrl = URL(string: original)
        entry.originalText = original
        entry.title = ""
        entry.paragraphs = [Paragraph(id: "first", title: "", text: "🎞 原文 \(original)")]
        entry.reading?.summary = "另有 \(original) 和 \(second)"
        entry.reading?.keyPoints = ["点开 \(second)"]
        entry.coverage = "partial"
        entry.extractionState = "partial"
        entry.extractionMessage = "只读到 \(second)"

        let parts = entry.shareParts
        XCTAssertEqual(parts.source?.absoluteString, "https://example.com/article")
        XCTAssertTrue(parts.sourceAdjusted)
        XCTAssertEqual(parts.title, "🎞 原文 https://example.com/article")
        XCTAssertEqual(parts.summary, "另有 https://example.com/article 和 https://example.org/context")
        XCTAssertEqual(parts.partialNotice, "只读到 https://example.org/context")
        for markdown in [false, true] {
            XCTAssertFalse(parts.text(markdown: markdown).contains("fixture-"))
        }
        XCTAssertEqual(entry.originalText, original)
        XCTAssertEqual(entry.sourceUrl?.absoluteString, original)
    }

    func testIdeaLinksOmitPrivateHostsAndKeepPublicIdentifiers() {
        let idea = Entry(kind: .idea, title: "", originalText:
            "参考 http://127.1/path?secret=yes 和 https://www.youtube.com/watch?v=Video-ID&t=90&token=fixture")
        XCTAssertEqual(idea.shareText(), "参考 〔私有链接已省略〕 和 https://www.youtube.com/watch?v=Video-ID")
        let wechat = URL(string: "https://mp.weixin.qq.com/s?__biz=abc%3D%3D&mid=123&idx=1&sn=ABCD&pass_ticket=fixture")!
        let clean = ShareSource.publicURL(wechat)
        XCTAssertEqual(URLComponents(url: clean!, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name),
                       ["__biz", "mid", "idx", "sn"])
    }
}

final class SharePosterTests: XCTestCase {
    private func article(_ url: String = "https://example.com/slow-shutter?from=share&token=not-real#private") -> Entry {
        var entry = Entry(kind: .article, title: "AI 写的组件为啥总那么丑？间距全靠蒙。", originalText: "")
        entry.source = .x
        entry.sourceUrl = URL(string: url)
        entry.coverage = "partial"
        entry.captureNotes = ["绝密备注"]
        entry.reading = Reading(judgment: "内容提炼", reason: "仅读到部分正文。",
                                summary: "帖文认为问题在于间距靠蒙，做法是把大厂间距规范直接给 AI 参考。", recommendations: [],
                                category: "产品设计", keyPoints: ["间距要有依据", "按 8pt 网格排列"])
        return entry
    }

    private func codes(_ image: CGImage) -> [String] {
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        return detector?.features(in: CIImage(cgImage: image)).compactMap { ($0 as? CIQRCodeFeature)?.messageString } ?? []
    }

    private func export(_ image: CGImage, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["SHIYE_POSTER_OUT"] else { return }
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    @MainActor func testEveryStyleCarriesAScannableCodeForTheSource() throws {
        let entry = article()
        for style in PosterStyle.allCases {
            let image = try XCTUnwrap(SharePoster.render(entry.shareParts, style: style))
            try export(image, "poster-" + style.rawValue)
            XCTAssertEqual(image.width, 1080)
            XCTAssertEqual(codes(image), ["https://example.com/slow-shutter"], style.rawValue)
        }
    }

    @MainActor func testNoCodeWithoutAPublicLink() throws {
        var idea = Entry(kind: .idea, title: "周末把花架挪到东边", originalText: "周末把花架挪到东边，上午晒得到太阳。")
        for style in PosterStyle.allCases {
            let image = try XCTUnwrap(SharePoster.render(idea.shareParts, style: style))
            try export(image, "idea-" + style.rawValue)
            XCTAssertEqual(codes(image), [], style.rawValue)
        }
        idea.sourceUrl = URL(string: "http://192.168.0.8/note")
        XCTAssertEqual(codes(try XCTUnwrap(SharePoster.render(idea.shareParts, style: .plain))), [])
        // 去掉「原文出处」就没有码，也没有网站名。
        let parts = article().shareParts.keeping(summary: true, points: true, source: false)
        XCTAssertNil(parts.source)
        XCTAssertEqual(codes(try XCTUnwrap(SharePoster.render(parts, style: .sea))), [])
    }

    func testOnlyPublicLinksAreEncoded() {
        for url in ["https://example.com/a", "http://8.8.8.8/x", "https://sub.domain.cn/路径".addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed)!] {
            XCTAssertTrue(PosterLink.isPublic(URL(string: url)!), url)
        }
        for url in ["http://localhost:8000/a", "http://127.0.0.1", "http://10.0.0.2", "http://172.20.1.1", "http://100.100.1.1",
                    "http://nas.local/x", "http://router.lan", "http://intranet", "file:///tmp/a.png", "shiye://pair?code=1",
                    "https://user:secret@example.com/a", "http://127.1", "http://0177.0.0.1",
                    "http://0x7f000001", "http://nas.local./x"] {
            XCTAssertFalse(PosterLink.isPublic(URL(string: url)!), url)
        }
        XCTAssertNil(PosterLink.code(for: URL(string: "https://example.com/" + String(repeating: "a", count: 600))!))
    }

    func testChosenContentNeverCarriesNotes() {
        let parts = article().shareParts
        XCTAssertFalse(parts.text().contains("绝密备注"))
        let bare = parts.keeping(summary: false, points: false, source: false)
        XCTAssertEqual(bare.text(), bare.title)
        XCTAssertEqual(bare.partialNotice, "")
        XCTAssertTrue(parts.keeping(summary: false, points: true, source: false).text().contains("间距要有依据"))
        XCTAssertTrue(parts.keeping(summary: false, points: true, source: false).text().contains("仅读到部分正文"))
    }

    @MainActor func testLongContentExportsCompletely() throws {
        var entry = article()
        let short = try XCTUnwrap(SharePoster.render(entry.shareParts, style: .sea))
        entry.reading?.keyPoints = Array(repeating: "很长的要点，需要换行显示，海报高度要跟着变长。", count: 80) + ["最后一条要点"]
        let long = try XCTUnwrap(SharePoster.render(entry.shareParts, style: .sea))
        try export(long, "poster-long")
        XCTAssertGreaterThan(long.height, short.height * 3)
        // 二维码在最下面：还能扫出来说明整张图画完了。
        XCTAssertEqual(codes(long), ["https://example.com/slow-shutter"])
    }

    @MainActor func testLongTitleSurvivesPNGExport() throws {
        var entry = article()
        entry.title = String(repeating: "海边摄影，慢门记录浪的形状。", count: 6) + "标题末尾"
        let long = try XCTUnwrap(SharePoster.render(entry.shareParts, style: .plain))
        let short = try XCTUnwrap(SharePoster.render(article().shareParts, style: .plain))
        XCTAssertGreaterThan(long.height, short.height + 300)
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: long).representation(using: .png, properties: [:]))
        let decoded = try XCTUnwrap(NSBitmapImageRep(data: png)?.cgImage)
        XCTAssertEqual(decoded.height, long.height)
        XCTAssertEqual(codes(decoded), ["https://example.com/slow-shutter"])
        try export(decoded, "poster-title-long")
    }
}
