import XCTest
@testable import Fubiao

/// 测量进程实际占用（phys_footprint），用来确认大文件复制不整件进内存。
func memoryFootprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return status == KERN_SUCCESS ? info.phys_footprint : 0
}

final class ShareHandoffTests: XCTestCase {
    private var root: URL!
    private var handoff: ShareHandoff!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("fubiao-share-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        handoff = ShareHandoff(root: root.appendingPathComponent("group"), library: "acceptance")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func source(_ name: String, _ content: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(content.utf8).write(to: url)
        return url
    }

    /// 稀疏文件：只占一个块，读出来是指定长度的零。
    private func sparse(_ name: String, bytes: Int64) throws -> URL {
        let url = root.appendingPathComponent(name)
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(bytes))
        try handle.close()
        return url
    }

    private func manifest(_ id: UUID = UUID(), texts: [String] = [], links: [String] = [],
                          files: [ShareItemFile] = []) -> ShareManifest {
        ShareManifest(id: id, library: "acceptance", capturedAt: Date(timeIntervalSinceReferenceDate: 800_000_000.123),
                      texts: texts, links: links, files: files)
    }

    private func committedURL(_ id: UUID) -> URL {
        handoff.root.appendingPathComponent("committed").appendingPathComponent(id.uuidString)
    }

    func testCommitMakesFilesVisibleOnlyAfterRename() throws {
        let id = UUID()
        let file = try handoff.stage(source("a.txt", "原件"), submission: id, kind: "file", filename: "夜班.txt",
                                     mimeType: "text/plain")
        XCTAssertEqual(file.byteCount, 6)
        XCTAssertEqual(file.sha256.count, 64)
        XCTAssertTrue(try handoff.entries().isEmpty, "提交前不可见")

        var value = manifest(id, texts: ["看看 https://example.com/a"], links: ["https://example.com/a", "https://example.com/b"],
                             files: [file])
        value.note = "备注另存"
        value.selectedKind = "article"
        value.reflection = "requestReflection"
        try handoff.commit(value)

        let entry = try XCTUnwrap(handoff.entries().first)
        XCTAssertEqual(entry.lastPathComponent, id.uuidString)
        XCTAssertEqual(try handoff.read(submissionAt: entry), .current(value))
        XCTAssertEqual(try Data(contentsOf: handoff.verify(file, in: entry)), Data("原件".utf8))
        XCTAssertEqual(value.composedText, "看看 https://example.com/a\n\nhttps://example.com/b")
        XCTAssertFalse(FileManager.default.fileExists(atPath: handoff.stagedFile(file.id, submission: id).path))
    }

    func testRepeatedCommitIsOneSubmissionAndDifferentContentIsRefused() throws {
        let value = manifest(texts: ["一次"])
        try handoff.commit(value)
        try handoff.commit(value)
        XCTAssertEqual(try handoff.entries().count, 1)
        var other = value
        other.texts = ["换了内容"]
        XCTAssertThrowsError(try handoff.commit(other))
        XCTAssertEqual(try handoff.read(submissionAt: committedURL(value.id)), .current(value))
    }

    func testTwentyItemsFitAndTwentyFirstIsRefused() throws {
        let id = UUID()
        let files = try (0..<20).map { index in
            try handoff.stage(source("f\(index)", "内容\(index)"), submission: id, kind: "file",
                              filename: "f\(index)", mimeType: "application/octet-stream")
        }
        try handoff.commit(manifest(id, files: files))
        XCTAssertEqual(try handoff.entries().count, 1)

        let second = UUID()
        let many = try (0..<21).map { index in
            try handoff.stage(source("g\(index)", "内容"), submission: second, kind: "file",
                              filename: "g\(index)", mimeType: "application/octet-stream")
        }
        XCTAssertThrowsError(try handoff.commit(manifest(second, files: many))) {
            XCTAssertEqual($0 as? HandoffError, .tooMany)
        }
        XCTAssertThrowsError(try handoff.commit(manifest(texts: ["文字"], files: files))) {
            XCTAssertEqual($0 as? HandoffError, .tooMany, "文字和链接也占件数")
        }
        XCTAssertEqual(try handoff.entries().count, 1)
    }

    func testSizeBoundaryIsExactAndCopyDoesNotLoadWholeFile() throws {
        let id = UUID()
        let exact = try sparse("exact.bin", bytes: ShareHandoff.maxFileBytes)
        let before = memoryFootprint()
        var peak = before
        let done = DispatchSemaphore(value: 0)
        let box = StageBox()
        let handoff = self.handoff!
        DispatchQueue.global().async {
            box.result = Result { try handoff.stage(exact, submission: id, kind: "file", filename: "exact.bin",
                                                    mimeType: "application/octet-stream") }
            done.signal()
        }
        while done.wait(timeout: .now() + .milliseconds(5)) == .timedOut { peak = max(peak, memoryFootprint()) }
        let file = try XCTUnwrap(box.result).get()
        XCTAssertEqual(file.byteCount, ShareHandoff.maxFileBytes)
        let grown = Int64(peak) - Int64(before)
        print("FUBIAO-MEMORY 200MiB stage: before=\(before) peak=\(peak) grown=\(grown)")
        XCTAssertLessThan(grown, 40 * 1024 * 1024, "复制过程占用不应随文件大小增长")
        try handoff.commit(manifest(id, files: [file]))

        let over = try sparse("over.bin", bytes: ShareHandoff.maxFileBytes + 1)
        XCTAssertThrowsError(try handoff.stage(over, submission: UUID(), kind: "file", filename: "over.bin",
                                               mimeType: "application/octet-stream")) {
            XCTAssertEqual($0 as? HandoffError, .tooLarge)
        }
        XCTAssertThrowsError(try handoff.stage(sparse("zero", bytes: 0), submission: UUID(), kind: "file",
                                               filename: "zero", mimeType: "application/octet-stream")) {
            XCTAssertEqual($0 as? HandoffError, .emptyFile)
        }
    }

    func testSourceSymlinkIsRefused() throws {
        let target = try source("target", "别处的内容")
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertThrowsError(try handoff.stage(link, submission: UUID(), kind: "file", filename: "link",
                                               mimeType: "text/plain"))
    }

    func testCancelRemovesStagingOnly() throws {
        let kept = manifest(texts: ["已提交"])
        try handoff.commit(kept)
        let id = UUID()
        _ = try handoff.stage(source("a", "草稿"), submission: id, kind: "file", filename: "a", mimeType: "text/plain")
        handoff.discard(id)
        let staging = handoff.root.appendingPathComponent("staging/" + id.uuidString)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        XCTAssertEqual(try handoff.entries().count, 1)
    }

    private func committedWithFile() throws -> (ShareManifest, ShareItemFile, URL) {
        let id = UUID()
        let file = try handoff.stage(source("payload", "原件内容"), submission: id, kind: "file", filename: "payload",
                                     mimeType: "text/plain")
        let value = manifest(id, files: [file])
        try handoff.commit(value)
        return (value, file, committedURL(id))
    }

    private func assertRefusedAndKept(_ directory: URL, _ expected: HandoffError = .invalid,
                                      line: UInt = #line) {
        XCTAssertThrowsError(try handoff.read(submissionAt: directory), line: line) {
            XCTAssertEqual($0 as? HandoffError, expected, line: line)
        }
        var info = stat()
        XCTAssertEqual(lstat(directory.path, &info), 0, "原件必须保留", line: line)
    }

    private func rewriteManifest(_ directory: URL, _ edit: (inout [String: Any]) -> Void) throws {
        let url = directory.appendingPathComponent("manifest.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        edit(&object)
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }

    func testMissingFileIsRefused() throws {
        let (_, file, directory) = try committedWithFile()
        try FileManager.default.removeItem(at: handoff.fileURL(in: directory, file.id))
        assertRefusedAndKept(directory)
    }

    func testSymlinkedFileIsRefused() throws {
        let (_, file, directory) = try committedWithFile()
        let outside = try source("outside", "原件内容")
        let url = handoff.fileURL(in: directory, file.id)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: outside)
        assertRefusedAndKept(directory)
    }

    func testSymlinkedFilesDirectoryAndSubmissionAreRefused() throws {
        let (value, _, directory) = try committedWithFile()
        let files = directory.appendingPathComponent("files")
        let moved = root.appendingPathComponent("moved-files")
        try FileManager.default.moveItem(at: files, to: moved)
        try FileManager.default.createSymbolicLink(at: files, withDestinationURL: moved)
        assertRefusedAndKept(directory)

        let real = root.appendingPathComponent("real-submission")
        try FileManager.default.moveItem(at: directory, to: real)
        try FileManager.default.createSymbolicLink(at: committedURL(value.id), withDestinationURL: real)
        assertRefusedAndKept(committedURL(value.id))
    }

    func testPathTraversalAndCorruptionAreRefused() throws {
        let (_, file, directory) = try committedWithFile()
        let original = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        func restore() throws { try original.write(to: directory.appendingPathComponent("manifest.json")) }

        for name in ["../../escape", "/etc/passwd", "..", ""] {
            try rewriteManifest(directory) { object in
                var files = object["files"] as! [[String: Any]]
                files[0]["filename"] = name
                object["files"] = files
            }
            assertRefusedAndKept(directory)
            try restore()
        }
        try rewriteManifest(directory) { object in
            var files = object["files"] as! [[String: Any]]
            files[0]["id"] = "../../x"
            object["files"] = files
        }
        assertRefusedAndKept(directory)

        try Data("{broken".utf8).write(to: directory.appendingPathComponent("manifest.json"))
        assertRefusedAndKept(directory)
        try restore()

        // 大小没变、内容被改：结构检查通过，导入前的摘要核对挡下。
        try Data("原件内宠".utf8).write(to: handoff.fileURL(in: directory, file.id))
        XCTAssertThrowsError(try handoff.verify(file, in: directory))
    }

    func testDeclaredOversizeAndForeignLibraryAreRefused() throws {
        let (value, _, directory) = try committedWithFile()
        try rewriteManifest(directory) { object in
            var files = object["files"] as! [[String: Any]]
            files[0]["byteCount"] = ShareHandoff.maxFileBytes + 1
            object["files"] = files
        }
        assertRefusedAndKept(directory, .tooLarge)
        try rewriteManifest(directory) { $0["library"] = "personal" }
        assertRefusedAndKept(directory, .differentLibrary)
        XCTAssertThrowsError(try ShareHandoff(root: handoff.root, library: "personal").commit(manifest(value.id, texts: ["x"])))
    }

    func testNewerVersionIsPreservedAndReported() throws {
        let value = manifest(texts: ["以后版本"])
        try handoff.commit(value)
        let directory = committedURL(value.id)
        try rewriteManifest(directory) { object in
            object["version"] = 9
            object["brandNewField"] = ["a": 1]
        }
        XCTAssertEqual(try handoff.read(submissionAt: directory), .newer(9))
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
    }

    func testFirstVersionManifestStillReads() throws {
        let envelope = ShareEnvelope(version: 1, id: UUID(), library: "acceptance", capturedAt: Date(), text: "旧扩展写的")
        try handoff.publish(envelope)
        let entry = try XCTUnwrap(handoff.entries().first)
        XCTAssertEqual(try handoff.read(submissionAt: entry), .legacy(envelope))
        XCTAssertEqual(try handoff.read(entry), envelope)
    }

    func testStagingCleanupKeepsWhatWasRecentlyWritten() throws {
        let old = UUID(), fresh = UUID()
        _ = try handoff.stage(source("a", "旧"), submission: old, kind: "file", filename: "a", mimeType: "text/plain")
        let live = try handoff.stage(source("b", "新"), submission: fresh, kind: "file", filename: "b", mimeType: "text/plain")
        let past = Date().addingTimeInterval(-2 * ShareHandoff.stagingLifetime)
        let oldWork = handoff.root.appendingPathComponent("staging/" + old.uuidString)
        let freshWork = handoff.root.appendingPathComponent("staging/" + fresh.uuidString)
        for work in [oldWork, freshWork] {
            var paths = [work.path]
            paths += (FileManager.default.subpaths(atPath: work.path) ?? []).map { work.path + "/" + $0 }
            for path in paths.reversed() {
                try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: path)
            }
        }
        // 目录是旧的，里面有个文件刚写过：还在用。
        try FileManager.default.setAttributes([.modificationDate: Date()],
                                              ofItemAtPath: handoff.stagedFile(live.id, submission: fresh).path)
        XCTAssertEqual(handoff.cleanStaging(), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldWork.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshWork.path))
    }

    func testPairedStateIsOnlyABoolean() throws {
        XCTAssertFalse(handoff.paired)
        try handoff.writePaired(true)
        XCTAssertTrue(handoff.paired)
        let data = try Data(contentsOf: handoff.root.appendingPathComponent("state.json"))
        XCTAssertEqual(String(data: data, encoding: .utf8), #"{"paired":true}"#)
        try handoff.writePaired(false)
        XCTAssertFalse(handoff.paired)
    }
}

private final class StageBox: @unchecked Sendable {
    var result: Result<ShareItemFile, Error>?
}
