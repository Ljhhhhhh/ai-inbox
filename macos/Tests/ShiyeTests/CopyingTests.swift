import XCTest
@testable import Shiye

@MainActor
final class CopyingTests: XCTestCase {
    private var folder: URL!
    /// 每次都用新名字：几个测试进程同时跑时，同名剪贴板会互相清掉。
    private let board = NSPasteboard.withUniqueName()

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        board.clearContents()
    }

    override func tearDownWithError() throws {
        board.releaseGlobally()
        try? FileManager.default.removeItem(at: folder)
    }

    private func attachment(_ kind: String, _ filename: String, _ mime: String) -> Attachment {
        Attachment(kind: kind, filename: filename, mimeType: mime, byteSize: 1, sha256: "")
    }

    private func stored(_ data: Data) throws -> URL {
        let url = folder.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        return url
    }

    private func copiedFile() throws -> URL {
        try XCTUnwrap((board.readObjects(forClasses: [NSURL.self]) as? [URL])?.first)
    }

    func testImagePastesAsFileAndAsPicture() throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8,
                                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try Clipboard.write(attachment("image", "截图.png", "image/png"), from: try stored(png), to: board)

        XCTAssertEqual(try copiedFile().lastPathComponent, "截图.png")
        XCTAssertEqual(board.data(forType: .png), png)
        XCTAssertNotNil(board.data(forType: .tiff))
        XCTAssertNil(board.string(forType: .string))
    }

    func testSameFilenameDoesNotOverwriteEarlierCopy() throws {
        let first = try Clipboard.namedCopy(of: stored(Data("一".utf8)), for: attachment("file", "a.txt", "text/plain"))
        let second = try Clipboard.namedCopy(of: stored(Data("二".utf8)), for: attachment("file", "a.txt", "text/plain"))
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "一")
    }

    func testDotNamesStayInsideOwnFolder() throws {
        for name in ["..", ".", ""] {
            let copy = try Clipboard.namedCopy(of: stored(Data("x".utf8)), for: attachment("file", name, "text/plain"))
            XCTAssertEqual(copy.lastPathComponent, "附件")
        }
    }

    func testMissingAttachmentReportsFailureAndKeepsClipboard() async {
        let store = Store(directory: folder)
        Clipboard.write("原来的内容", to: board)
        let copied = await store.copyAttachment(attachment("file", "a.pdf", "application/pdf"), to: board)
        XCTAssertFalse(copied)
        XCTAssertEqual(board.string(forType: .string), "原来的内容")
        XCTAssertEqual(store.notice?.hasPrefix("复制文件失败"), true)
    }

    func testRecordCopyUsesOwnWords() {
        var task = Entry(kind: .task, title: "模型起的标题", originalText: "为什么是待提取呢")
        XCTAssertEqual(task.copyText, "为什么是待提取呢")
        task.originalText = ""
        XCTAssertEqual(task.copyText, "模型起的标题")

        let store = Store(directory: folder)
        store.copyContent(task, to: board)
        XCTAssertEqual(board.string(forType: .string), "模型起的标题")
        XCTAssertEqual(store.notice, "已复制内容")
    }

    func testArticleCopyCarriesBodyAndLink() {
        var article = Entry(kind: .article, title: "标题", originalText: "https://example.com/a")
        article.sourceUrl = URL(string: "https://example.com/a")
        article.bodyText = "第一段。\n\n第二段。"
        XCTAssertEqual(article.copyText, "标题\n\n第一段。\n\n第二段。\n\nhttps://example.com/a")
    }

    func testUnreachableBodyIsReportedAsPartial() async throws {
        var article = Entry(kind: .article, title: "标题", originalText: "https://example.com/a")
        article.sourceUrl = URL(string: "https://example.com/a")
        article.snapshotId = "snapshot"
        let store = Store(directory: folder)
        store.copyContent(article, to: board)
        for _ in 0..<100 where board.string(forType: .string) == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(board.string(forType: .string), "标题\n\nhttps://example.com/a")
        XCTAssertEqual(store.notice, "正文没有取到，只复制了标题和链接。")
    }
}

final class NothingToExtractTests: XCTestCase {
    func testArticleWithoutLinkOrBodyDoesNotClaimPendingExtraction() {
        var entry = Entry(kind: .article, title: "语音", originalText: "")
        entry.source = .voice
        entry.bodyText = "转写出的原话"
        XCTAssertTrue(entry.hasNothingToExtract)
        XCTAssertEqual(entry.statusLabel, "")
        XCTAssertEqual(RowMeta.make(entry, connected: true, syncFailed: false, now: Date()).parts.map(\.text), [entry.source.label])

        entry.sourceUrl = URL(string: "https://example.com/a")
        XCTAssertFalse(entry.hasNothingToExtract)
        XCTAssertEqual(entry.statusLabel, "待提取")
    }
}
