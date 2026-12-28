import UniformTypeIdentifiers
import XCTest
@testable import Fubiao

final class ShareIntakeTests: XCTestCase {
    private var root: URL!
    private var handoff: ShareHandoff!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("fubiao-intake-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        handoff = ShareHandoff(root: root.appendingPathComponent("group"), library: "acceptance")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func file(_ name: String, _ content: String = "内容") throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(content.utf8).write(to: url)
        return url
    }

    private func provider(_ types: [(String, URL?)], name: String? = nil) -> NSItemProvider {
        let provider = NSItemProvider()
        for (type, url) in types {
            provider.registerFileRepresentation(forTypeIdentifier: type, fileOptions: [], visibility: .all) { done in
                done(url, false, url == nil ? CocoaError(.fileReadNoSuchFile) : nil)
                return nil
            }
        }
        provider.suggestedName = name
        return provider
    }

    private func web(_ value: String) -> NSItemProvider { NSItemProvider(object: NSURL(string: value)!) }
    private func words(_ value: String) -> NSItemProvider { NSItemProvider(object: value as NSString) }

    private func committed() throws -> ShareManifest {
        let entry = try XCTUnwrap(handoff.entries().first)
        guard case let .current(manifest) = try handoff.read(submissionAt: entry) else {
            throw HandoffError.invalid
        }
        return manifest
    }

    // MARK: - 三种来源登记的类型

    func testSafariTypes() {
        XCTAssertEqual(ShareRoute.choose(types: ["public.url"], suggestedName: nil), .link)
        XCTAssertEqual(ShareRoute.choose(types: ["public.plain-text"], suggestedName: nil), .text(type: "public.plain-text"))
        XCTAssertEqual(ShareRoute.choose(types: ["public.url", "public.plain-text"], suggestedName: "网页标题"), .link)
        XCTAssertEqual(ShareRoute.choose(types: ["com.adobe.pdf", "public.url"], suggestedName: nil),
                       .file(type: "com.adobe.pdf", kind: "file"), "网页里的 PDF 收原件")
        XCTAssertEqual(ShareRoute.choose(types: web("https://example.com").registeredTypeIdentifiers, suggestedName: nil), .link)
        let selected = words("选中的话").registeredTypeIdentifiers
        guard case .text = ShareRoute.choose(types: selected, suggestedName: nil) else { return XCTFail("\(selected)") }
    }

    func testPhotosTypes() {
        XCTAssertEqual(ShareRoute.choose(types: ["public.jpeg"], suggestedName: "IMG_0001"),
                       .file(type: "public.jpeg", kind: "image"))
        XCTAssertEqual(ShareRoute.choose(types: ["public.heic", "public.jpeg"], suggestedName: "IMG_0002"),
                       .file(type: "public.heic", kind: "image"))
        XCTAssertEqual(ShareRoute.choose(types: ["com.apple.live-photo-bundle", "public.heic"], suggestedName: nil),
                       .file(type: "public.heic", kind: "image"))
        XCTAssertEqual(ShareRoute.choose(types: ["com.apple.quicktime-movie"], suggestedName: nil),
                       .file(type: "com.apple.quicktime-movie", kind: "file"))
        XCTAssertEqual(ShareRoute.choose(types: ["public.png", "public.file-url"], suggestedName: nil),
                       .file(type: "public.png", kind: "image"))
    }

    func testFilesAppTypes() {
        XCTAssertEqual(ShareRoute.choose(types: ["com.adobe.pdf", "public.file-url"], suggestedName: "合同"),
                       .file(type: "com.adobe.pdf", kind: "file"))
        XCTAssertEqual(ShareRoute.choose(types: ["public.plain-text", "public.file-url"], suggestedName: "笔记"),
                       .file(type: "public.plain-text", kind: "file"), "文本文件不当成一段文字")
        XCTAssertEqual(ShareRoute.choose(types: ["public.file-url"], suggestedName: nil), .fileURL)
        XCTAssertEqual(ShareRoute.choose(types: ["public.zip-archive"], suggestedName: nil),
                       .file(type: "public.zip-archive", kind: "file"))
        XCTAssertEqual(ShareRoute.choose(types: ["public.mp3", "public.file-url"], suggestedName: nil),
                       .file(type: "public.mp3", kind: "audio"))
        XCTAssertEqual(ShareRoute.choose(types: ["public.plain-text"], suggestedName: "notes.txt"),
                       .file(type: "public.plain-text", kind: "file"))
        XCTAssertEqual(ShareRoute.choose(types: ["public.folder"], suggestedName: nil), .unsupported)
        XCTAssertEqual(ShareRoute.choose(types: [], suggestedName: nil), .unsupported)
    }

    // MARK: - 读取

    func testReadsSafariPhotosAndFilesProviders() async throws {
        let intake = ShareIntake(handoff: handoff, submission: UUID())
        let link = await intake.read(web("https://example.com/a?b=1"))
        XCTAssertEqual(link, .success(.link("https://example.com/a?b=1")))
        let text = await intake.read(words("选中的话"))
        XCTAssertEqual(text, .success(.text("选中的话")))
        let pasted = await intake.read(words("https://example.com/only"))
        XCTAssertEqual(pasted, .success(.link("https://example.com/only")))
        let other = await intake.read(web("mailto:a@example.com"))
        XCTAssertEqual(other, .success(.text("mailto:a@example.com")))

        let photo = await intake.read(provider([("public.jpeg", try file("IMG_0001.jpeg", "照片"))], name: "IMG_0001"))
        guard case let .success(.file(image)) = photo else { return XCTFail("\(photo)") }
        XCTAssertEqual(image.filename, "IMG_0001.jpeg")
        XCTAssertEqual(image.mimeType, "image/jpeg")
        XCTAssertEqual(image.kind, "image")
        XCTAssertEqual(image.byteCount, 6)

        let pdf = try XCTUnwrap(NSItemProvider(contentsOf: file("合同.pdf", "%PDF-1.4")))
        let document = await intake.read(pdf)
        guard case let .success(.file(contract)) = document else { return XCTFail("\(document) \(pdf.registeredTypeIdentifiers)") }
        XCTAssertEqual(contract.filename, "合同.pdf")
        XCTAssertEqual(contract.mimeType, "application/pdf")
    }

    func testReadsBareFileAddressAndRefusesOurOwnDirectory() async throws {
        let intake = ShareIntake(handoff: handoff, submission: UUID())
        let url = try file("资料.bin", "abc")
        let bare = NSItemProvider(item: url as NSURL, typeIdentifier: UTType.fileURL.identifier)
        let result = await intake.read(bare)
        guard case let .success(.file(value)) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(value.filename, "资料.bin")

        try handoff.writePaired(true)
        let inside = NSItemProvider(item: handoff.root.appendingPathComponent("state.json") as NSURL,
                                    typeIdentifier: UTType.fileURL.identifier)
        let refused = await intake.read(inside)
        XCTAssertEqual(refused, .failure(.unreadable))
    }

    func testReasonsForWhatCannotBeRead() async throws {
        let intake = ShareIntake(handoff: handoff, submission: UUID())
        let missing = await intake.read(provider([("public.jpeg", nil)]))
        XCTAssertEqual(missing, .failure(.unreadable))
        let empty = await intake.read(provider([("public.jpeg", try file("empty.jpg", ""))]))
        XCTAssertEqual(empty, .failure(.empty))
        let blank = await intake.read(words("   \n"))
        XCTAssertEqual(blank, .failure(.empty))
        let long = await intake.read(words(String(repeating: "长", count: ShareHandoff.maxTextLength + 1)))
        XCTAssertEqual(long, .failure(.textTooLong))
        let big = root.appendingPathComponent("big.bin")
        XCTAssertTrue(FileManager.default.createFile(atPath: big.path, contents: nil))
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(ShareHandoff.maxFileBytes + 1))
        try handle.close()
        let over = await intake.read(provider([("public.data", big)]))
        XCTAssertEqual(over, .failure(.tooLarge))
    }

    // MARK: - 面板状态

    @MainActor private func session(_ providers: [NSItemProvider], title: String? = nil,
                                    contentText: String? = nil) async -> ShareSession {
        let session = ShareSession(handoff: handoff, providers: providers, title: title, contentText: contentText)
        await session.load()
        return session
    }

    @MainActor func testSafariPageSavesLinkWithNoteAndChosenKind() async throws {
        try handoff.writePaired(true)
        let session = await session([web("https://mp.weixin.qq.com/s/abc")], contentText: "一篇文章")
        XCTAssertEqual(session.title, "一篇文章")
        XCTAssertEqual(session.kind, .article)
        XCTAssertEqual(session.buttonTitle, "收下")
        session.note = "  晚上看  "
        session.think = false
        await session.save()
        XCTAssertEqual(session.phase, .saved(accepted: 1, skipped: 0))
        let manifest = try committed()
        XCTAssertEqual(manifest.links, ["https://mp.weixin.qq.com/s/abc"])
        XCTAssertEqual(manifest.texts, [], "页面标题只用来展示，不当正文")
        XCTAssertEqual(manifest.note, "晚上看")
        XCTAssertNil(manifest.selectedKind, "默认类型不冒充手选")
        XCTAssertEqual(manifest.reflection, "saveOnly")
    }

    @MainActor func testUnpairedRecordsNoThinkingChoice() async throws {
        let session = await session([words("记一句")])
        XCTAssertFalse(session.paired)
        session.selectedKind = .task
        await session.save()
        let manifest = try committed()
        XCTAssertNil(manifest.reflection)
        XCTAssertEqual(manifest.selectedKind, "task")
    }

    @MainActor func testPartialFailureSavesOnlyWhatWasReadAfterSayingSo() async throws {
        let session = await session([provider([("public.jpeg", try file("好.jpg"))]),
                                     provider([("public.jpeg", nil)], name: "坏")])
        XCTAssertEqual(session.acceptedCount, 1)
        XCTAssertEqual(session.skipped.map(\.reason), [.unreadable])
        XCTAssertEqual(session.buttonTitle, "只收能读的 1 件")
        XCTAssertEqual(session.kind, .note)
        await session.save()
        XCTAssertEqual(session.phase, .saved(accepted: 1, skipped: 1))
        XCTAssertEqual(try committed().files.count, 1)
    }

    @MainActor func testNothingReadableCannotBeSaved() async throws {
        let session = await session([provider([("public.jpeg", nil)]), provider([("public.folder", nil)])])
        XCTAssertTrue(session.blocked)
        XCTAssertFalse(session.canSave)
        await session.save()
        XCTAssertEqual(session.phase, .editing)
        XCTAssertTrue(try handoff.entries().isEmpty)
    }

    @MainActor func testTwentyFirstItemIsSkippedWithAReason() async throws {
        let providers = try (0..<21).map { provider([("public.data", try file("n\($0).bin"))]) }
        let session = await session(providers)
        XCTAssertEqual(session.acceptedCount, 20)
        XCTAssertEqual(session.skipped.map(\.reason), [.tooMany])
        await session.save()
        XCTAssertEqual(session.phase, .saved(accepted: 20, skipped: 1))
        XCTAssertEqual(try committed().files.count, 20)
    }

    @MainActor func testCancelWritesNothingAndClearsStaging() async throws {
        let session = await session([provider([("public.jpeg", try file("a.jpg"))])])
        XCTAssertEqual(session.files.count, 1)
        let work = handoff.root.appendingPathComponent("staging/" + session.submission.uuidString)
        XCTAssertTrue(FileManager.default.fileExists(atPath: work.path))
        session.cancel()
        await session.save()
        XCTAssertEqual(session.phase, .cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: work.path))
        XCTAssertTrue(try handoff.entries().isEmpty)
    }

    @MainActor func testFailedCommitKeepsEverythingForRetry() async throws {
        let session = await session([words("要留下的话")])
        session.note = "备注也要在"
        // committed 被一个同名文件占住，模拟写不下去。
        try FileManager.default.createDirectory(at: handoff.root, withIntermediateDirectories: true)
        let blocked = handoff.root.appendingPathComponent("committed")
        try Data().write(to: blocked)
        await session.save()
        XCTAssertEqual(session.phase, .editing)
        XCTAssertNotNil(session.error)
        XCTAssertEqual(session.note, "备注也要在")
        try FileManager.default.removeItem(at: blocked)
        await session.save()
        XCTAssertEqual(session.phase, .saved(accepted: 1, skipped: 0))
        XCTAssertEqual(try committed().note, "备注也要在")
    }

    @MainActor func testCaptionBesideFilesIsKeptButAFileNameIsNot() async throws {
        let picture = try file("IMG_9.jpg")
        let captioned = await session([provider([("public.jpeg", picture)])], contentText: "周末的海边")
        XCTAssertEqual(captioned.texts, ["周末的海边"])
        let named = await session([provider([("public.jpeg", picture)])], contentText: "IMG_9")
        XCTAssertEqual(named.texts, [])
    }
}
