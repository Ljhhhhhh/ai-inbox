import XCTest
@testable import Fubiao

/// 导出和附件的临时文件：中途取消、应用被杀之后都不能留下。
final class LeftoverFilesTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("leftover-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private var left: [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }

    /// 下载放进单独的任务里等：卡住时这条用例报超时，而不是整轮停住。
    private func failure(of download: Task<Error?, Never>) async -> Error? {
        let returned = expectation(description: "下载返回了")
        Task { _ = await download.value; returned.fulfill() }
        await fulfillment(of: [returned], timeout: 5)
        return await download.value
    }

    private func download(from server: StalledServer) -> Task<Error?, Never> {
        let file = folder.appendingPathComponent("export.zip")
        let request = URLRequest(url: server.url)
        return Task {
            do { _ = try await HTTPSyncTransport().download(request, to: file); return nil } catch { return error }
        }
    }

    func testDownloadCancelledBeforeItStartsReturnsAtOnce() async throws {
        let server = try StalledServer()
        defer { server.stop() }
        let file = folder.appendingPathComponent("export.zip")
        let request = URLRequest(url: server.url)
        let task = Task { () -> Error? in
            while !Task.isCancelled { await Task.yield() }
            do { _ = try await HTTPSyncTransport().download(request, to: file); return nil } catch { return error }
        }
        task.cancel()
        let error = await failure(of: task)
        XCTAssertEqual((error as? URLError)?.code, .cancelled)
        XCTAssertEqual(left, [])
    }

    func testDownloadCancelledHalfwayLeavesNoPartialFile() async throws {
        let server = try StalledServer()
        defer { server.stop() }
        let task = download(from: server)
        let partial = folder.appendingPathComponent("export.zip.part").path
        for _ in 0..<500 where ((try? FileManager.default.attributesOfItem(atPath: partial))?[.size] as? Int ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(left, ["export.zip.part"], "取消前已经写下了一部分")
        task.cancel()
        let error = await failure(of: task)
        XCTAssertEqual((error as? URLError)?.code, .cancelled)
        XCTAssertEqual(left, [])
    }

    /// 完成回调先到、后开始等，也要拿到结果。
    func testResultThatArrivedFirstIsStillDelivered() async throws {
        let file = folder.appendingPathComponent("sink")
        XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: nil))
        let sink = FileSink(try FileHandle(forWritingTo: file))
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: URL(string: "http://127.0.0.1:9")!)
        sink.urlSession(session, task: task, didCompleteWithError: URLError(.cancelled))
        let waiting = Task { () -> Error? in
            do { _ = try await sink.status(); return nil } catch { return error }
        }
        let error = await failure(of: waiting)
        XCTAssertEqual((error as? URLError)?.code, .cancelled)
    }

    @MainActor func testReopeningClearsTemporaryCopiesAndKeepsTheRealThings() async throws {
        let fm = FileManager.default
        let root = folder.appendingPathComponent("root"), temporary = folder.appendingPathComponent("tmp")
        let shelf = TokenShelf()
        var environment = SpaceEnvironment(root: root, appID: "app.leftover", reminders: UploadReminders(),
                                           credentials: { TokenShelf.Credentials(shelf: shelf, account: $0) },
                                           temporary: temporary)
        environment.transport = AccountsServer()
        environment.engine = { UnavailableRecordingEngine() }
        environment.defaults = UserDefaults(suiteName: folder.appendingPathComponent("default.prefs").path)!
        environment.suitePrefix = folder.appendingPathComponent("space.").path

        // 上次留下的：导出到一半、附件预览、海报、拍照时的临时目录。
        let leftovers = ["export/fubiao-export.zip.part", "preview/\(UUID().uuidString)/a.pdf", "share/fubiao.png",
                         "\(UUID().uuidString)/拍照.jpg"]
        // 不该动的：资料库旁的原件和录音，和 tmp 里别的东西。
        let kept = [root.appendingPathComponent("CaptureMedia-v1/ready/\(UUID().uuidString)/草稿附件.jpg"),
                    root.appendingPathComponent("CaptureMedia-v1/recordings/\(UUID().uuidString)/audio.caf"),
                    temporary.appendingPathComponent("system-cache/data")]
        for file in leftovers.map({ temporary.appendingPathComponent($0) }) + kept {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("内容".utf8).write(to: file)
        }

        let spaces = AccountSpaces(environment)
        _ = try await spaces.library()

        XCTAssertEqual(try fm.contentsOfDirectory(atPath: temporary.path), ["system-cache"])
        for file in kept { XCTAssertEqual(try Data(contentsOf: file), Data("内容".utf8), file.lastPathComponent) }
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("inbox.sqlite3").path))
    }
}

/// 只发响应头和半个正文，然后一直不说话。
private final class StalledServer {
    let url: URL
    private let listener: Int32

    init() throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, length) == 0 && listen(listener, 4) == 0 && getsockname(listener, $0, &length) == 0
            }
        }
        guard bound else { throw URLError(.cannotConnectToHost) }
        self.listener = listener
        url = URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/export")!
        Thread.detachNewThread {
            var clients: [Int32] = []
            while case let client = accept(listener, nil, nil), client >= 0 {
                var buffer = [UInt8](repeating: 0, count: 4096)
                _ = read(client, &buffer, buffer.count)
                let reply = Array("HTTP/1.1 200 OK\r\nContent-Length: 200000\r\n\r\n".utf8) + [UInt8](repeating: 7, count: 100_000)
                _ = reply.withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
                clients.append(client)
            }
            clients.forEach { _ = close($0) }
        }
    }

    func stop() {
        shutdown(listener, SHUT_RDWR)
        close(listener)
    }
}
