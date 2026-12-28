import Foundation
import Security

enum SyncFailure: LocalizedError {
    case invalidAddress, invalidCode, expiredPreview, differentLibrary, credentials, invalidResponse, busy
    case http(Int, String, RemoteItem?, [UUID])

    var errorDescription: String? {
        switch self {
        case .invalidAddress: return "请输入 HTTPS 服务器地址。"
        case .invalidCode: return "配对码无效或已过期。"
        case .expiredPreview: return "请重新核对配对信息。"
        case .differentLibrary: return "服务器与本机绑定的资料库不同。"
        case .credentials: return "本机钥匙串暂不可用，请解锁设备后重试。"
        case .invalidResponse: return "服务器返回无法识别的数据。"
        case .busy: return "同步正在进行，请稍后再试。"
        case let .http(status, code, _, _):
            if let message = ServiceErrorCode.message(for: code) { return message }
            if code == "pairing_code_invalid" { return "配对码无效或已过期。" }
            if status == 401 { return "设备需要重新配对。" }
            return "服务器暂时无法执行此操作（\(status)）。"
        }
    }
}

protocol SyncTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
    /// 要看 `Retry-After` 的请求走这里。
    func exchange(_ request: URLRequest) async throws -> (data: Data, status: Int, retryAfter: Int?)
    /// 大文件直接落到磁盘，不整个进内存。返回状态码。
    func download(_ request: URLRequest, to destination: URL) async throws -> Int
}

extension SyncTransport {
    func exchange(_ request: URLRequest) async throws -> (data: Data, status: Int, retryAfter: Int?) {
        let (data, status) = try await send(request)
        return (data, status, nil)
    }

    func download(_ request: URLRequest, to destination: URL) async throws -> Int {
        let (data, status) = try await send(request)
        if (200..<300).contains(status) { try data.write(to: destination, options: .atomic) }
        return status
    }
}

private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct HTTPSyncTransport: SyncTransport {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 15
        // The request timeout bounds silence; a slow link may need minutes for one 8 MiB chunk.
        configuration.timeoutIntervalForResource = 600
        session = URLSession(configuration: configuration, delegate: RefuseRedirects(), delegateQueue: nil)
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let answer = try await exchange(request)
        return (answer.data, answer.status)
    }

    func exchange(_ request: URLRequest) async throws -> (data: Data, status: Int, retryAfter: Int?) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SyncFailure.invalidResponse }
        return (data, http.statusCode, http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init))
    }

    /// 不用系统的下载任务：它中途失败后把半个文件留在应用的 tmp 里，也不告诉是哪一个。
    func download(_ request: URLRequest, to destination: URL) async throws -> Int {
        let partial = destination.appendingPathExtension("part")
        guard FileManager.default.createFile(atPath: partial.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? FileManager.default.removeItem(at: partial) }
        let sink = FileSink(try FileHandle(forWritingTo: partial))
        defer { try? sink.file.close() }
        let task = session.dataTask(with: request)
        task.delegate = sink
        // 取消可能赶在开始等结果之前，完成回调也就可能先到；结果由 sink 记着。
        let status = try await withTaskCancellationHandler {
            task.resume()
            return try await sink.status()
        } onCancel: { task.cancel() }
        if (200..<300).contains(status) {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: partial, to: destination)
        }
        return status
    }
}

/// 把收到的正文写进文件。回调在会话的串行队列上，等结果的一方在别处、谁先到都行，只交一次。
final class FileSink: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let file: FileHandle
    private var writeFailure: (any Error)?  // 只在回调队列上用
    private let lock = NSLock()
    private var waiter: CheckedContinuation<Int, any Error>?
    private var outcome: Result<Int, any Error>?

    init(_ file: FileHandle) { self.file = file }

    func status() async throws -> Int {
        try await withCheckedThrowingContinuation { waiter in
            let finished = lock.withLock {
                if outcome == nil { self.waiter = waiter }
                return outcome
            }
            if let finished { waiter.resume(with: finished) }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do { try file.write(contentsOf: data) } catch {
            writeFailure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let result: Result<Int, any Error>
        if let error = writeFailure ?? error { result = .failure(error) }
        else if let http = task.response as? HTTPURLResponse { result = .success(http.statusCode) }
        else { result = .failure(SyncFailure.invalidResponse) }
        let waiting = lock.withLock {
            outcome = result
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume(with: result)
    }
}

protocol SyncCredentials: Sendable {
    func read(server: UUID, device: UUID) throws -> String?
    func save(_ value: String, server: UUID, device: UUID) throws
    func remove(server: UUID, device: UUID) throws
}

struct KeychainSyncCredentials: SyncCredentials {
    let scope: String
    /// 账号空间的令牌按 服务器 + 账号 + 设备 存；默认空间沿用原来的键。
    var account: UUID? = nil

    private func query(_ server: UUID, _ device: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: scope + ".sync.v1",
         kSecAttrAccount as String: [server, account, device].compactMap { $0?.uuidString }.joined(separator: "/"),
         kSecAttrSynchronizable as String: false]
    }

    func read(server: UUID, device: UUID) throws -> String? {
        var search = query(server, device)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw SyncFailure.credentials
        }
        return value
    }

    func save(_ value: String, server: UUID, device: UUID) throws {
        var search = query(server, device)
        let data = Data(value.utf8)
        let status = SecItemUpdate(search as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw SyncFailure.credentials }
        search[kSecValueData as String] = data
        search[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(search as CFDictionary, nil) == errSecSuccess else { throw SyncFailure.credentials }
    }

    func remove(server: UUID, device: UUID) throws {
        let status = SecItemDelete(query(server, device) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SyncFailure.credentials }
    }
}

struct SyncRequest: Codable {
    let key: UUID
    let method: String
    let path: String
    let body: Data?
    var offset: Int64? = nil  // set for raw attachment chunks
    /// The processing scope this write is sent under; nil writes under the storage-only policy.
    var agreed: String? = nil

    init(chunk: Data, at offset: Int64, of attachment: UUID) {
        key = UUID()
        method = "PATCH"
        path = "/attachments/" + attachment.uuidString.lowercased() + "/content"
        body = chunk
        self.offset = offset
    }

    init(_ method: String, _ path: String, _ fields: [String: Any]? = nil, key: UUID = UUID()) throws {
        self.key = key
        self.method = method
        self.path = path
        body = try fields.map { try JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) }
    }
}

struct SyncWire: Sendable {
    let transport: any SyncTransport
    let address: URL
    var server: UUID? = nil
    var token: String? = nil

    func authorized(_ method: String, _ path: String) throws -> URLRequest {
        var parts = URLComponents(url: address, resolvingAgainstBaseURL: false)!
        parts.percentEncodedPath += "/v1" + path.split(separator: "?", maxSplits: 1)[0]
        if let query = path.split(separator: "?", maxSplits: 1).dropFirst().first { parts.percentEncodedQuery = String(query) }
        guard let url = parts.url else { throw SyncFailure.invalidAddress }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let server { request.setValue(server.uuidString.lowercased(), forHTTPHeaderField: "X-Shiye-Server-ID") }
        return request
    }

    /// Bytes of an attachment from `offset`, at most `length` of them.
    func content(of attachment: UUID, from offset: Int64, length: Int64) async throws -> Data {
        var request = try authorized("GET", "/attachments/" + attachment.uuidString.lowercased() + "/content")
        request.setValue("bytes=\(offset)-\(offset + length - 1)", forHTTPHeaderField: "Range")
        let (data, status) = try await transport.send(request)
        // A server or proxy ignoring the range sends the whole file, usable only from the start.
        guard status == 206 || (status == 200 && offset == 0) else {
            throw SyncFailure.http(status, "http_error", nil, [])
        }
        return data
    }

    func call<T: Decodable>(_ value: SyncRequest, as _: T.Type = T.self) async throws -> T {
        var request = try authorized(value.method, value.path)
        if value.method != "GET" {
            request.setValue(value.key.uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key")
            if let agreed = value.agreed {
                request.setValue(agreed, forHTTPHeaderField: "X-Shiye-Processing-Scope")
            } else {
                request.setValue("storage_only_v1", forHTTPHeaderField: "X-Shiye-Processing-Policy")
            }
        }
        if let body = value.body {
            request.httpBody = body
            request.setValue(value.offset == nil ? "application/json" : "application/octet-stream",
                             forHTTPHeaderField: "Content-Type")
        }
        if let offset = value.offset { request.setValue(String(offset), forHTTPHeaderField: "Upload-Offset") }
        let (data, status) = try await transport.send(request)
        let decoder = Self.decoder()
        guard (200..<300).contains(status) else {
            let error = try? decoder.decode(RemoteError.self, from: data).error
            throw SyncFailure.http(status, error?.code ?? "http_error", error?.details?.current, error?.details?.conflictIds ?? [])
        }
        return try decoder.decode(T.self, from: data)
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { value in
            let string = try value.singleValueContainer().decode(String.self)
            let parser = ISO8601DateFormatter()
            parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = parser.date(from: string) { return date }
            parser.formatOptions = [.withInternetDateTime]
            guard let date = parser.date(from: string) else { throw SyncFailure.invalidResponse }
            return date
        }
        return decoder
    }

    static func date(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    /// 只认 HTTPS；验收构建另外允许回环地址上的 HTTP。
    static func address(_ raw: String, allowLoopback: Bool) throws -> URL {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
              let host = parts.host?.lowercased(), !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.percentEncodedQuery == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) != false,
              scheme == "https" || (allowLoopback && scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)),
              !parts.percentEncodedPath.contains("%"), !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { throw SyncFailure.invalidAddress }
        parts.scheme = scheme
        parts.host = host
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        guard let url = parts.url else { throw SyncFailure.invalidAddress }
        return url
    }
}

struct RemoteHealth: Decodable {
    let serverId: UUID
    let supportedPlatforms: [String]?
    var loginMethod: String? = nil

    var login: ServerLogin {
        switch loginMethod {
        case nil, "pairing": return .pairingCode
        case "email": return .email
        case let other?: return .unsupported(other)
        }
    }
}
struct RemoteCapability: Decodable {
    struct Limits: Decodable { let maxAttachmentBytes: Int64; let maxChunkBytes: Int }
    let processingPolicy: String?
    var storageOnlyAttachments: Bool? = nil
    var limits: Limits? = nil
    var processingScope: String? = nil
    var processingProviders: [Provider]? = nil
    var knowledge: [Knowledge]? = nil

    struct Knowledge: Decodable {
        let target: String
        let label: String
        var location: String? = nil
        var writable: Bool? = nil
        var reason: String? = nil
    }

    struct Provider: Decodable {
        let purpose: String
        let provider: String
        let model: String?
        let location: String?
        let dataSent: String?
    }

    var offer: ProcessingOffer? {
        processingScope.map { scope in
            ProcessingOffer(scope: scope, providers: (processingProviders ?? []).map {
                ProcessingProvider(purpose: $0.purpose, provider: $0.provider, model: $0.model,
                                   location: $0.location, dataSent: $0.dataSent)
            })
        }
    }
}

struct RemoteAttachment: Codable, Equatable, Sendable {
    let id: UUID
    let byteSize: Int64
    let sha256: String
    let state: String
    let uploadedBytes: Int64
    var kind: String? = nil
    var filename: String? = nil
    var mimeType: String? = nil
    var durationMs: Int? = nil
    var extractedText: String? = nil  // what the server read in an image or file

    /// How a finished attachment appears in a local record; nil while the other device is still uploading.
    var listed: InboxAttachment? {
        guard state == "ready", let kind, let filename, let mimeType else { return nil }
        return InboxAttachment(id: id, kind: InboxAttachmentKind(rawValue: kind) ?? .file, filename: filename,
                               mimeType: mimeType, byteCount: byteSize, sha256: sha256.lowercased(),
                               durationMilliseconds: durationMs)
    }
}
struct RemoteDevice: Decodable { let id: UUID; let platform: String; let isPrimaryReminder: Bool; let isCurrent: Bool }
struct RemoteDevices: Decodable { let devices: [RemoteDevice] }
struct RemoteClaim: Decodable { let token: String; let device: RemoteDevice; let serverId: UUID; var accountId: String? = nil }
struct RemoteInvitation: Decodable { let code: String; let expiresAt: Date; let pairingUri: URL }
struct RemoteCapture: Decodable { let item: RemoteItem; let mergedFrom: UUID? }

struct RemoteReminder: Codable, Equatable, Sendable {
    struct Delivery: Codable, Equatable, Sendable {
        let deviceId: UUID
        let planVersion: Int
        let state: String
    }
    let id: UUID
    let itemId: UUID
    let version: Int
    let planVersion: Int
    let status: String
    let remindAt: Date
    let deliveries: [Delivery]?
    var history: [Event]? = nil

    struct Event: Codable, Equatable, Sendable {
        let action: String
        var remindAt: Date? = nil
        var deviceId: UUID? = nil
        let at: Date
    }
}

/// What the server knows about a record beyond its text, as last seen.
struct RemoteDetails: Codable, Equatable, Sendable {
    var processing: InboxProcessing?
    var transcript: InboxTranscript?
    var title: String?
    var taskStatus: String?
    var deadlineNote: String?
    var suggestion: InboxReminderSuggestion?
    var proposals: [InboxVoiceProposal] = []
    var supplements: [String] = []
    var notDownloaded: [UUID] = []  // entries of the attachments whose bytes are only on the server
    var queued = false              // a choice about this record is in the outbox
    var bookmarked: Bool? = nil
    var archived: Bool? = nil
    var read: Bool? = nil           // nil: the server has no read state
    var analysed: Bool? = nil       // a summary is ready and nothing is being redone
    var activity: InboxActivity? = nil
}

struct RemoteAck: Decodable {}

struct RemoteItem: Codable, Equatable, Sendable {
    struct TaskState: Codable, Equatable, Sendable {
        var status: String
        var completedAt: Date?
        var reminder: RemoteReminder?
        var candidate: Candidate? = nil
        var deadlineNote: String? = nil
    }
    struct Candidate: Codable, Equatable, Sendable {
        let remindAt: Date
        let timezone: String
        let sourceText: String
        let explanation: String
    }
    struct Supplement: Codable, Equatable, Sendable { let text: String }
    struct Proposal: Codable, Equatable, Sendable {
        struct Target: Codable, Equatable, Sendable { let itemId: UUID; let title: String; let reminderAt: Date? }
        struct Preview: Codable, Equatable, Sendable {
            var status: String? = nil
            var remindAt: Date? = nil
            var noteText: String? = nil
        }
        let id: UUID
        let sourceItemId: UUID
        let sourceRevision: Int
        let revision: Int
        let action: String
        let status: String
        let targetItemId: UUID?
        let candidateTargets: [Target]?
        let excerpt: String
        let beforeState: Preview?
        let afterState: Preview?
        let targetVersion: Int?
        let reminderVersion: Int?
        let needsTimeInput: Bool?
        let reason: String?

        var local: InboxVoiceProposal {
            InboxVoiceProposal(
                id: id, sourceItemID: sourceItemId, action: action, excerpt: excerpt, targetID: targetItemId,
                targets: (candidateTargets ?? []).map { .init(id: $0.itemId, title: $0.title, reminderAt: $0.reminderAt) },
                currentReminderAt: beforeState?.remindAt, proposedReminderAt: afterState?.remindAt,
                proposedStatus: afterState?.status, note: afterState?.noteText, needsTimeInput: needsTimeInput ?? false,
                reason: reason, revision: revision, sourceRevision: sourceRevision, targetVersion: targetVersion,
                reminderVersion: reminderVersion)
        }
    }
    let id: UUID
    let version: Int
    let type: String
    let bodyText: String
    var rawText: String? = nil
    var note: String? = nil
    let capturedAt: Date
    let deletedAt: Date?
    let archived: Bool?
    let processingPolicy: String?
    var task: TaskState?
    var attachments: [RemoteAttachment]? = nil
    var processingScope: String? = nil
    var processing: Job? = nil
    var transcription: Transcription? = nil
    var title: String? = nil
    var supplements: [Supplement]? = nil
    var voiceProposals: [Proposal]? = nil
    var source: Source? = nil
    var bookmarked: Bool? = nil
    var read: Bool? = nil
    var readParagraphId: String? = nil
    var captureNotes: [Supplement]? = nil
    var extraction: Extraction? = nil
    var analysis: Analysis? = nil
    var conversation: Conversation? = nil

    var details: RemoteDetails {
        RemoteDetails(
            processing: localProcessing, transcript: transcript, title: title, taskStatus: task?.status,
            deadlineNote: task?.deadlineNote,
            suggestion: task?.status == "open" ? task?.candidate.map {
                InboxReminderSuggestion(remindAt: $0.remindAt, timeZone: $0.timezone, sourceText: $0.sourceText,
                                        explanation: $0.explanation)
            } : nil,
            proposals: (voiceProposals ?? []).filter { $0.status == "pending" }.map(\.local),
            supplements: (supplements ?? []).map(\.text), bookmarked: bookmarked, archived: archived, read: read,
            analysed: analysis != nil && !["queued", "running", "retrying", "failed"].contains(processing?.state ?? ""),
            activity: activity)
    }

    struct Failure: Codable, Equatable, Sendable { let code: String; let message: String?; var retryable: Bool? = nil }
    struct Job: Codable, Equatable, Sendable { let error: Failure?; var stage: String? = nil; var state: String? = nil }
    struct Source: Codable, Equatable, Sendable {
        var kind: String? = nil
        var url: String? = nil
        var siteName: String? = nil
        var author: String? = nil
        var publishedAt: Date? = nil
    }
    struct Extraction: Codable, Equatable, Sendable {
        var state: String
        var coverage: String? = nil
        var snapshotId: UUID? = nil
        var manual: Bool? = nil
        var message: String? = nil
        var errorCode: String? = nil
    }
    struct Analysis: Codable, Equatable, Sendable {
        struct Assessment: Codable, Equatable, Sendable {
            let dimension: String
            let label: String
            let level: String
            let levelLabel: String
            let reason: String
            var higherIsBetter: Bool? = nil
        }
        struct Relation: Codable, Equatable, Sendable { let itemId: UUID; let title: String; let reason: String }
        struct Repository: Codable, Equatable, Sendable { let purpose: String; let conditions: String; let limitations: String }
        var snapshotId: UUID? = nil
        var coverage: String? = nil
        var oneLine: String? = nil
        var summary: String? = nil
        var category: String? = nil
        var keyPoints: [String]? = nil
        var assessments: [Assessment]? = nil
        var relations: [Relation]? = nil
        var limitations: String? = nil
        var reason: String? = nil
        var repository: Repository? = nil
    }
    struct Conversation: Codable, Equatable, Sendable { var messageCount: Int? = nil; var activeSkill: String? = nil }
    struct Transcription: Codable, Equatable, Sendable { let state: String; let text: String?; let error: Failure? }

    var storageOnly: Bool { processingPolicy == "storage_only_v1" }

    /// 只照服务端报的状态说话：没在处理就不转圈。
    private var activity: InboxActivity? {
        guard localProcessing == .allowed else { return nil }
        let stage = processing?.stage
        switch processing?.state {
        case "queued", "running":
            return InboxActivity(text: stage == "transcribe" ? "正在听写和整理" : stage == "extract" ? "正在读取链接"
                : stage == "analyze" ? "正在提炼" : "正在处理")
        case "retrying": return InboxActivity(text: "这次没处理成，正在重试")
        case "failed":
            return InboxActivity(text: stage == "transcribe" ? "没转写出来，点开看看" : "没处理成，点开看看", running: false,
                                 retryStage: stage)
        default: return nil
        }
    }

    var localProcessing: InboxProcessing {
        if storageOnly { return .storageOnly }
        let codes = [processing?.error?.code, transcription?.error?.code]
        return processingScope != nil && codes.contains("processing_scope_changed") ? .needsConfirmation : .allowed
    }

    var transcript: InboxTranscript? {
        guard let transcription, let state = InboxTranscript.State(rawValue: transcription.state) else { return nil }
        return InboxTranscript(state: state, text: transcription.text, message: transcription.error?.message)
    }
}

struct RemotePage: Decodable {
    struct Change: Decodable {
        let entityType: String
        let entityId: UUID
        let op: String
        let mergedInto: UUID?
        let item: RemoteItem?
        let reminder: RemoteReminder?
        let message: RemoteMessage?
        let question: RemoteQuestion?
        let draft: RemoteDraft?

        init(from decoder: Decoder) throws {
            let value = try decoder.container(keyedBy: CodingKeys.self)
            entityType = try value.decode(String.self, forKey: .entityType)
            entityId = try value.decode(UUID.self, forKey: .entityId)
            op = try value.decode(String.self, forKey: .op)
            mergedInto = try value.decodeIfPresent(UUID.self, forKey: .mergedInto)
            item = entityType == "item" ? try value.decodeIfPresent(RemoteItem.self, forKey: .data) : nil
            reminder = entityType == "reminder" ? try value.decodeIfPresent(RemoteReminder.self, forKey: .data) : nil
            // A conversation that cannot be read must not stop records from syncing.
            message = entityType == "message" ? try? value.decode(RemoteMessage.self, forKey: .data) : nil
            question = entityType == "question" ? try? value.decode(RemoteQuestion.self, forKey: .data) : nil
            draft = entityType == "knowledge_draft" ? try? value.decode(RemoteDraft.self, forKey: .data) : nil
        }

        private enum CodingKeys: String, CodingKey { case entityType, entityId, op, mergedInto, data }
    }

    let changes: [Change]
    let nextCursor: String
    let hasMore: Bool
}

private struct RemoteError: Decodable {
    struct Body: Decodable {
        struct Details: Decodable {
            let current: RemoteItem?
            let conflictIds: [UUID]?

            private enum CodingKeys: String, CodingKey { case current, conflictIds }

            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                current = try? values.decode(RemoteItem.self, forKey: .current)
                conflictIds = try? values.decode([UUID].self, forKey: .conflictIds)
            }
        }
        let code: String
        let details: Details?
    }
    let error: Body
}

struct RemoteSnapshot: Codable, Equatable, Sendable {
    struct Paragraph: Codable, Equatable, Sendable {
        let id: String
        let index: Int
        let sectionIndex: Int
        let kind: String
        let text: String
    }
    let id: UUID
    let itemId: UUID
    var title: String? = nil
    var siteName: String? = nil
    var url: String? = nil
    var coverage: String? = nil
    var coverageNote: String? = nil
    var manual: Bool? = nil
    var paragraphs: [Paragraph]

    var local: RecordSnapshot {
        RecordSnapshot(id: id, title: title, siteName: siteName, url: SQLiteInboxStore.web(url), coverage: coverage ?? "full",
                       coverageNote: coverageNote, manual: manual ?? false,
                       paragraphs: paragraphs.map {
                           .init(id: $0.id, index: $0.index, section: $0.sectionIndex, kind: $0.kind, text: $0.text)
                       })
    }
}
