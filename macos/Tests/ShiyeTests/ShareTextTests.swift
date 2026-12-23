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
}

final class SharePosterTests: XCTestCase {
    @MainActor func testPosterGrowsWithContentAndCodeScans() throws {
        var entry = Entry(kind: .article, title: "AI 写的组件为啥总那么丑？间距全靠蒙。", originalText: "")
        entry.source = .x
        entry.sourceUrl = URL(string: "https://x.com/a")
        entry.coverage = "partial"
        entry.reading = Reading(judgment: "内容提炼", reason: "仅读到部分正文。",
                                summary: "帖文认为问题在于间距靠蒙，做法是把大厂间距规范直接给 AI 参考。", recommendations: [],
                                category: "产品设计", keyPoints: ["间距要有依据", "按 8pt 网格排列"])
        let short = try XCTUnwrap(SharePoster.render(entry))
        XCTAssertEqual(short.width, 1080)

        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        let codes = detector?.features(in: CIImage(cgImage: short)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        XCTAssertEqual(codes, [PosterView.repository])

        if let path = ProcessInfo.processInfo.environment["SHIYE_POSTER_OUT"] {
            try NSBitmapImageRep(cgImage: short).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        entry.reading?.keyPoints = Array(repeating: "很长的要点，需要换行显示，海报高度要跟着变长。", count: 12)
        XCTAssertGreaterThan(try XCTUnwrap(SharePoster.render(entry)).height, short.height)
    }
}
