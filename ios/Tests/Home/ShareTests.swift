import XCTest
@testable import Fubiao

final class ShareContentTests: XCTestCase {
    private func detail(_ text: String, kind: InboxKind = .idea, note: String? = nil, title: String? = nil,
                        _ change: (inout RecordDetail) -> Void = { _ in }) -> RecordDetail {
        var item = HomeFixture.item(text, kind: kind)
        item.shareNote = note
        item.title = title
        var detail = RecordDetail(item: item, title: title ?? text, poster: PosterContent(title: title ?? text, text: text,
                                                                                         capturedAt: item.createdAt))
        detail.originalText = text
        change(&detail)
        return detail
    }

    private func ready(_ detail: RecordDetail, file: StaticString = #filePath, line: UInt = #line) throws -> ShareContent {
        guard case .ready(let content) = ShareContent.make(detail) else {
            XCTFail("应当可以分享：\(ShareContent.make(detail))", file: file, line: line)
            throw XCTSkip("无内容")
        }
        return content
    }

    private func reason(_ detail: RecordDetail) -> String {
        if case .unavailable(let why) = ShareContent.make(detail) { return why }
        return ""
    }

    func testNotesConversationAndJudgementsNeverLeave() throws {
        var analysis = RecordAnalysis(summary: "交接要写负责人", keyPoints: ["写清负责人", "他说：周五别告诉老王，这事先压着"])
        analysis.assessments = [.init(dimension: "clickbait", label: "标题党", level: "high", levelLabel: "高", reason: "夸大")]
        analysis.limitations = "只看了节选"
        let content = try ready(detail("值班交接清单", note: "周五别告诉老王，这事先压着") {
            $0.analysis = analysis
            $0.captureNotes = ["第二次收藏时写的私话"]
        })
        let out = content.plainText + content.posterTitle + content.omitted
        for secret in ["老王", "私话", "标题党", "夸大", "只看了节选"] {
            XCTAssertFalse(content.plainText.contains(secret), secret)
        }
        XCTAssertFalse(out.contains("老王"))
        XCTAssertEqual(content.points, ["写清负责人"])
        XCTAssertTrue(content.omitted.contains("省去那几句"))
    }

    func testNoteJoinedToTheBodyIsStrippedOrTheBodyIsLeftOut() throws {
        let tail = try ready(detail("公开的链接说明\n\n只给自己看", note: "只给自己看"))
        XCTAssertEqual(tail.body, "公开的链接说明")
        XCTAssertTrue(tail.omitted.contains("尾部"))
        let mixed = detail("开头\n只给自己看的话\n结尾", note: "只给自己看的话")
        XCTAssertTrue(reason(mixed).contains("混在一起"))
    }

    func testTitleCutFromANoteAndLinksOnlyInNotesStayPrivate() throws {
        let content = try ready(detail("正文内容", note: "提醒我给房东转账\nhttps://private.example.com/a", title: "给房东转账") {
            $0.source = RecordSource(kind: "web", url: URL(string: "https://private.example.com/a"))
        })
        XCTAssertEqual(content.title, "")
        XCTAssertEqual(content.source, "")
        XCTAssertEqual(content.body, "正文内容")
    }

    func testArticleSharesTitleSummaryPointsAndSourceButNotItsText() throws {
        let content = try ready(detail("https://example.com/a", kind: .article, title: "交接怎么写") {
            $0.source = RecordSource(kind: "web", url: URL(string: "https://example.com/a"))
            $0.analysis = RecordAnalysis(coverage: "partial", summary: "提炼的话", keyPoints: ["一", "二"],
                                         reason: "仅读到节选。")
        })
        XCTAssertEqual(content.body, "")
        XCTAssertEqual(content.posterTitle, "《交接怎么写》")
        XCTAssertEqual(content.defaultFields, [.title, .points, .source])
        XCTAssertEqual(content.partialNotice, "仅读到节选")
        XCTAssertEqual(content.selected(content.defaultFields).plainText,
                       "交接怎么写\n\n【要点】\n（仅读到节选）\n1. 一\n2. 二\n\n原文：https://example.com/a")
        // 只选标题时，部分读取的提示跟着提炼一起拿掉。
        XCTAssertEqual(content.selected([.title]).plainText, "交接怎么写")
    }

    func testSummaryOfOlderTextOrOneStillRunningIsNotShared() throws {
        for change: (inout RecordDetail) -> Void in [
            { $0.analysisStale = true },
            { $0.processing = ProcessingProgress(stage: "analyze", state: "running") },
            { $0.extraction = ContentExtraction(state: "failed") },
        ] {
            let content = try ready(detail("想法正文") {
                $0.analysis = RecordAnalysis(summary: "旧提炼", keyPoints: ["旧要点"])
                change(&$0)
            })
            XCTAssertEqual(content.fields, [.body])
        }
    }

    func testClearedBodyStaysCleared() {
        let cleared = detail("") {
            $0.originalText = "原来写过的话"
            $0.analysis = RecordAnalysis(summary: "原来写过的话的提炼")
        }
        XCTAssertEqual(reason(cleared), "你已经清空了这条记录的正文，没有可分享的内容。")
    }

    func testTitleRepeatingTheBodyIsKeptOnce() throws {
        let content = try ready(detail("核对负责人，再签字", title: "核对负责人…"))
        XCTAssertEqual(content.title, "")
        XCTAssertEqual(content.body, "核对负责人，再签字")
    }

    func testRecordsWithNothingPublicSayWhy() {
        XCTAssertEqual(reason(detail("", note: "只给自己")), "这条记录只有私人备注，不会带出去。")
        var item = HomeFixture.item("")
        item.attachments = [InboxAttachment(id: UUID(), kind: .file, filename: "a.m4a", mimeType: "audio/mp4",
                                            byteCount: 1, sha256: "", durationMilliseconds: 1)]
        let voice = RecordDetail(item: item, title: "语音", poster: PosterContent(title: "语音", text: "", capturedAt: item.createdAt))
        XCTAssertTrue(reason(voice).contains("原始录音不会自动带出"))
    }

    func testDeniedAlbumFallsBackToTheSystemSheetAndNeverSaysSent() {
        XCTAssertTrue(PosterSave.denied.sharesInstead)
        XCTAssertTrue(PosterSave.unsupported.sharesInstead)
        XCTAssertFalse(PosterSave.saved.sharesInstead)
        XCTAssertFalse(PosterSave.failed.sharesInstead)
        for outcome in [PosterSave.saved, .denied, .unsupported, .failed] {
            XCTAssertFalse(outcome.message.contains("发送"))
        }
    }
}

#if os(iOS)
import CoreImage
import UIKit

@MainActor
final class PosterImageTests: XCTestCase {
    private func content(source: String = "https://example.com/handover?day=5", body: String = "写清负责人和复查时间") -> ShareContent {
        ShareContent(title: "值班交接：先写负责人，再写复查时间", body: body, summary: "提炼的话",
                     points: ["一条要点", "另一条要点"], source: source)
    }

    private func decoded(_ image: UIImage) throws -> [String] {
        let picture = try XCTUnwrap(CIImage(image: image))
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                                options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        return detector.features(in: picture).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }

    private func attach(_ image: UIImage, _ name: String) {
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testEveryStyleExportsAtThreeTimesWithAReadableCode() throws {
        for style in PosterStyle.allCases {
            let export = try XCTUnwrap(PosterImage.render(content(), style: style, scale: 3))
            XCTAssertEqual(export.image.cgImage?.width, 1080, style.rawValue)
            XCTAssertEqual(try decoded(export.image), ["https://example.com/handover?day=5"], style.rawValue)
            XCTAssertFalse(export.cut)
            attach(export.image, "poster-\(style.rawValue)")
            // 预览只差倍数，版面和导出一样。
            let preview = try XCTUnwrap(PosterImage.render(content(), style: style, scale: 2))
            XCTAssertEqual(preview.image.size, export.image.size)
        }
    }

    func testWithoutAUsableLinkTheCodePointsToTheProject() throws {
        for source in ["", "file:///private/a", "https://example.com/" + String(repeating: "a", count: 600)] {
            let poster = try XCTUnwrap(PosterImage.render(content(source: source), style: .plain, scale: 3))
            XCTAssertEqual(try decoded(poster.image), [PosterLink.project])
        }
    }

    func testTextTooLongForOneImageSaysSo() throws {
        let long = String(repeating: "值班交接要写清负责人和复查时间。\n", count: 400)
        let poster = try XCTUnwrap(PosterImage.render(content(body: long), style: .sea, scale: 1))
        XCTAssertTrue(poster.cut)
        XCTAssertLessThanOrEqual(poster.image.size.height, 5000)
    }
}
#endif
