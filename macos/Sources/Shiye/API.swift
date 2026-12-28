import CoreFoundation
import CryptoKit
import Foundation

typealias JSON = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String? { self[key] as? String }
    func number(_ key: String) -> Int? { self[key] as? Int }
    func flag(_ key: String) -> Bool { self[key] as? Bool ?? false }
    func object(_ key: String) -> JSON { self[key] as? JSON ?? [:] }
    func objects(_ key: String) -> [JSON] { self[key] as? [JSON] ?? [] }
    func uuid(_ key: String) -> UUID? { string(key).flatMap(UUID.init(uuidString:)) }
    func date(_ key: String) -> Date? { string(key).flatMap(API.parseDate) }
}

extension UUID {
    var wire: String { uuidString.lowercased() }
}

struct ServerFailure: LocalizedError {
    var status: Int
    var code: String
    var message: String
    var retryable: Bool
    var retryAfter: TimeInterval?
    var details: JSON
    var errorDescription: String? { message }

    /// 按契约分类：明确不可自动重试的错误码（含 `storage_full`、`output_truncated`、各类超额等）永不自动重试。
    var isAutoRetryable: Bool {
        guard !ServiceErrorCode.isNonAutoRetryable(code) else { return false }
        return retryable
    }
}

struct ClientFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct API {
    let base: URL
    var token: String?
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 90
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static func endpoint(_ text: String) throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: trimmed), let host = parts.host?.lowercased(),
              !host.isEmpty, parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.scheme == "https" || (parts.scheme == "http" && ["127.0.0.1", "localhost", "[::1]", "::1"].contains(host)),
              parts.path.isEmpty || parts.path == "/" else {
            throw ClientFailure(message: "请输入 HTTPS 服务地址，本机测试可用 http://127.0.0.1:18741。")
        }
        parts.path = ""
        guard let url = parts.url else { throw ClientFailure(message: "服务器地址不正确。") }
        return url
    }

    static func timestamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    static func parseDate(_ value: String) -> Date? {
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return precise.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    static func json(_ fields: JSON) throws -> Data {
        try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
    }

    static func wire(_ method: String, _ path: String, _ fields: JSON? = nil) throws -> WireRequest {
        WireRequest(method: method, path: path, body: try fields.map(json))
    }

    static func query(_ path: String, _ fields: [URLQueryItem]) -> String {
        var parts = URLComponents()
        parts.path = path
        parts.queryItems = fields
        return parts.string ?? path
    }

    func request(_ method: String, _ path: String, _ fields: JSON? = nil, id: UUID? = nil) async throws -> JSON {
        try await send(Self.wire(method, path, fields), id: id)
    }

    func send(_ wire: WireRequest, id: UUID? = nil, headers: [String: String] = [:]) async throws -> JSON {
        let data = try await raw(wire, id: id, headers: headers)
        guard let fields = try JSONSerialization.jsonObject(with: data) as? JSON else {
            throw ClientFailure(message: "服务器返回的格式无法识别。")
        }
        return fields
    }

    func raw(_ wire: WireRequest, id: UUID? = nil, headers: [String: String] = [:]) async throws -> Data {
        let (data, response) = try await Self.session.data(for: makeRequest(wire, id: id, headers: headers))
        try Self.validate(response) { data }
        return data
    }

    func export(to destination: URL) async throws {
        let request = try makeRequest(WireRequest(method: "GET", path: "/export"), id: nil,
                                      headers: ["Accept": "application/zip"])
        let (temporary, response) = try await Self.session.download(for: request)
        let files = FileManager.default
        defer { try? files.removeItem(at: temporary) }
        try Self.validate(response) {
            let handle = try? FileHandle(forReadingFrom: temporary)
            defer { try? handle?.close() }
            return (try? handle?.read(upToCount: 64 * 1024)) ?? Data()
        }
        guard response.mimeType == "application/zip" else {
            throw ClientFailure(message: "服务端没有返回 ZIP 文件。")
        }
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".shiye-\(UUID().wire).zip")
        defer { try? files.removeItem(at: staging) }
        try files.moveItem(at: temporary, to: staging)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: staging, options: .usingNewMetadataOnly)
        } else {
            try files.moveItem(at: staging, to: destination)
        }
    }

    private func makeRequest(_ wire: WireRequest, id: UUID?, headers: [String: String]) throws -> URLRequest {
        guard let url = URL(string: base.absoluteString + "/v1" + wire.path) else {
            throw ClientFailure(message: "请求地址无效。")
        }
        var request = URLRequest(url: url)
        request.httpMethod = wire.method
        request.httpBody = wire.body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if wire.body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let id { request.setValue(id.wire, forHTTPHeaderField: "Idempotency-Key") }
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }

    private static func validate(_ response: URLResponse, errorData: () -> Data) throws {
        guard let http = response as? HTTPURLResponse else { throw ClientFailure(message: "未收到 HTTP 回执。") }
        guard (200..<300).contains(http.statusCode) else {
            let envelope = (try? JSONSerialization.jsonObject(with: errorData())) as? JSON ?? [:]
            let failure = envelope.object("error")
            let code = failure.string("code") ?? ""
            let retryable: Bool
            if ServiceErrorCode.isNonAutoRetryable(code) {
                retryable = false
            } else if let flag = failure["retryable"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() {
                retryable = flag.boolValue
            } else {
                retryable = [502, 503, 504].contains(http.statusCode)
            }
            let rawMessage = failure.string("message")
                ?? ServiceErrorCode.fallbackMessage(for: code)
                ?? "服务器返回 HTTP \(http.statusCode)。"
            throw ServerFailure(status: http.statusCode, code: code,
                                message: SecretRedaction.sanitize(rawMessage),
                                retryable: retryable,
                                retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init),
                                details: failure.object("details"))
        }
    }
}

struct ServerCapabilities {
    struct Knowledge {
        let target: KnowledgeTarget
        let available: Bool
        let location: String?
        let reason: String?
    }
    let aiAvailable: Bool
    let aiProvider: String?
    let aiModel: String?
    let aiInferenceLocation: String?
    let aiDataSent: String?
    let aiReason: String?
    let knowledge: [Knowledge]

    init(_ json: JSON) {
        let ai = json.object("ai")
        aiAvailable = ai.flag("available")
        aiProvider = ai.string("provider")
        aiModel = ai.string("model")
        aiInferenceLocation = ai.string("inference_location")
        aiDataSent = ai.string("data_sent")
        aiReason = ai.string("reason")
        knowledge = json.objects("knowledge").compactMap {
            guard let target = $0.string("target").flatMap(KnowledgeTarget.init(rawValue:)) else { return nil }
            return Knowledge(target: target, available: $0.flag("available") && $0.flag("writable"),
                             location: $0.string("location"), reason: $0.string("reason"))
        }
    }
}

struct ReviewCard: Identifiable, Codable, Equatable {
    let id: UUID
    let kind: String
    let reason: String
    let insight: String?
    let items: [Citation]

    init?(_ json: JSON) {
        guard let id = json.uuid("id") else { return nil }
        self.id = id
        kind = json.string("kind") ?? ""
        reason = json.string("reason") ?? ""
        insight = json.string("insight")
        items = json.objects("items").compactMap(WireMapping.citation)
    }
}

enum WireMapping {
    static func entry(_ json: JSON, existing: Entry?) -> Entry? {
        guard let id = json.uuid("id") else { return nil }
        var entry = existing ?? Entry(id: id, kind: .note, title: "", originalText: "")
        entry.kind = json.string("type").flatMap(Kind.init(rawValue:)) ?? entry.kind
        entry.title = json.string("title") ?? entry.title
        entry.originalText = json.string("raw_text") ?? entry.originalText
        entry.bodyText = json.string("body_text")
        let speech = json.object("transcription")
        let speechError = speech.object("error")
        let speechErrorCode = speechError.string("code")
        entry.serverTranscription = speech.string("state").map {
            ServerTranscription(state: $0, text: speech.string("text"), provider: speech.string("provider"),
                                error: speechError.string("message") ?? ServiceErrorCode.fallbackMessage(for: speechErrorCode),
                                errorCode: speechErrorCode)
        }
        entry.captureNotes = json.objects("capture_notes").compactMap { $0.string("text") }
        let source = json.object("source")
        let sourceUrl = source.string("url").flatMap(URL.init(string:))
        if let rawKind = source.string("kind") {
            entry.source = Source(rawValue: rawKind) ?? (sourceUrl != nil ? .web : entry.source)
        }
        entry.sourceUrl = sourceUrl
        entry.author = source.string("author")
        entry.siteName = source.string("site_name")
        entry.archived = json.flag("archived")
        entry.bookmarked = json.flag("bookmarked")
        entry.read = json["read"] as? Bool
        entry.deleted = json.string("deleted_at") != nil
        entry.createdAt = json.date("captured_at") ?? entry.createdAt
        entry.timezone = json.string("timezone") ?? entry.timezone
        entry.version = json.number("version") ?? entry.version
        entry.audioId = json.objects("attachments").first { $0.string("kind") == "audio" }?.uuid("id") ?? entry.audioId
        let decodedAtts = json.objects("attachments").compactMap(attachment)
        if !decodedAtts.isEmpty { entry.attachments = decodedAtts }
        let extraction = json.object("extraction")
        let snapshotId = extraction.string("snapshot_id")
        if entry.snapshotId != snapshotId, !entry.paragraphs.isEmpty { entry.paragraphs = [] }
        entry.snapshotId = snapshotId
        entry.coverage = extraction.string("coverage")
        let extractionState = extraction.string("state")
        let extractionMessage = extraction.string("message")
        let extractionErrorCode = extraction.string("error_code")
        entry.extractionState = extractionState
        entry.extractionMessage = extractionMessage
        entry.extractionErrorCode = extractionErrorCode
        let analysis = json.object("analysis")
        entry.reading = analysis.isEmpty ? nil : Reading(judgment: analysis.string("verdict_label") ?? "内容提炼",
            reason: analysis.string("reason") ?? "", summary: analysis.string("summary") ?? "",
            recommendations: analysis.objects("recommended_sections").compactMap {
                guard let id = $0.string("paragraph_id") else { return nil }
                return Recommendation(paragraphId: id, reason: $0.string("reason") ?? "")
            },
            oneLine: analysis.string("one_line"),
            category: analysis.string("category"),
            keyPoints: (analysis["key_points"] as? [String])?.filter { !$0.isEmpty },
            assessments: analysis.objects("assessments").compactMap {
                guard let label = $0.string("label"), let levelLabel = $0.string("level_label") else { return nil }
                return Assessment(dimension: $0.string("dimension") ?? "", label: label, level: $0.string("level") ?? "",
                                  levelLabel: levelLabel, reason: $0.string("reason") ?? "",
                                  higherIsBetter: $0["higher_is_better"] as? Bool)
            })
        let processing = json.object("processing")
        let processingState = processing.string("state") ?? ""
        entry.processingPending = ["queued", "running", "retrying"].contains(processingState)
        let processingErrorObj = processing.object("error")
        let processingErrorCode = processingErrorObj.string("code")
        let processingMessage = processingErrorObj.string("message") ?? ServiceErrorCode.fallbackMessage(for: processingErrorCode)
        if processingState == "failed" {
            entry.processingErrorCode = processingErrorCode ?? (extractionState == "failed" ? extractionErrorCode : nil)
            entry.processingError = processingMessage
                ?? (extractionState == "failed" ? (extractionMessage ?? ServiceErrorCode.fallbackMessage(for: extractionErrorCode)) : "处理失败")
        } else if !entry.processingPending, let processingMessage {
            entry.processingErrorCode = processingErrorCode
            entry.processingError = processingMessage
        } else if extractionState == "failed" {
            entry.processingErrorCode = processingErrorCode ?? extractionErrorCode
            entry.processingError = processingMessage ?? extractionMessage ?? ServiceErrorCode.fallbackMessage(for: extractionErrorCode)
        } else {
            entry.processingErrorCode = nil
            entry.processingError = nil
        }
        entry.skill = json.object("conversation").string("active_skill").flatMap(Skill.init(rawValue:)) ?? .general
        let task = json.object("task")
        entry.taskStatus = entry.kind == .task ? task.string("status") : nil
        if entry.kind == .task {
            let candidate = task.object("candidate")
            let plan = task.object("reminder")
            if task.string("status") == "done" {
                entry.reminder = reminder(plan, fallback: entry.reminder)
                entry.reminder?.status = .completed
            } else if ["scheduled", "due"].contains(plan.string("status") ?? "") {
                entry.reminder = reminder(plan, fallback: entry.reminder)
            } else if let date = candidate.date("remind_at") {
                entry.reminder = Reminder(status: .proposed, date: date, timezone: candidate.string("timezone") ?? entry.timezone)
            } else {
                entry.reminder = reminder(plan, fallback: nil)
                entry.reminder?.status = .undated
            }
            entry.reminder?.deadlineNote = task.string("deadline_note")
            entry.reminder?.dismissedCandidateKey = task.string("dismissed_candidate_key")
            entry.reminder?.ambiguousSource = task.string("ambiguous_source")
            if let arr = task["ambiguous_times"] as? [String], !arr.isEmpty {
                entry.reminder?.ambiguousTimes = arr
            }
        } else { entry.reminder = nil }
        entry.transcriptRevision = json.number("transcript_revision")
        entry.agentName = json.object("created_by_agent").string("name")
        let supps = json.objects("supplements").compactMap { s -> TaskSupplement? in
            guard let id = s.string("id"), let text = s.string("text") else { return nil }
            return TaskSupplement(id: id, sourceItemId: s.uuid("source_item_id"), text: text, createdAt: s.date("created_at"))
        }
        entry.supplements = supps.isEmpty ? nil : supps
        let props = json.objects("voice_proposals").compactMap(Self.voiceProposal)
        entry.voiceProposals = props.isEmpty ? nil : props
        return entry
    }

    static func voiceProposal(_ p: JSON) -> VoiceProposal? {
        guard let id = p.uuid("id"), let src = p.uuid("source_item_id"),
              let action = p.string("action"), let status = p.string("status") else { return nil }
        let cands = p.objects("candidate_targets").compactMap { c -> VoiceCandidateTarget? in
            guard let cid = c.uuid("item_id"), let title = c.string("title") else { return nil }
            return VoiceCandidateTarget(
                itemId: cid, title: title, version: c.number("version") ?? 1,
                reminderVersion: c.number("reminder_version") ?? 0,
                reminderAt: c.date("reminder_at"), status: c.string("status") ?? "open",
                reason: c.string("reason")
            )
        }
        let bs = p.object("before_state")
        let af = p.object("after_state")
        return VoiceProposal(
            id: id, sourceItemId: src, sourceRevision: p.number("source_revision") ?? 0,
            revision: p.number("revision") ?? 1,
            action: action, status: status, targetItemId: p.uuid("target_item_id"),
            candidateTargets: cands, excerpt: p.string("excerpt") ?? "",
            beforeState: bs.isEmpty ? nil : VoiceProposalState(
                status: bs.string("status"), remindAt: bs.date("remind_at"),
                timezone: bs.string("timezone"), reminderState: bs.string("reminder_state"),
                noteText: bs.string("note_text"), deadlineNote: bs.string("deadline_note")
            ),
            afterState: af.isEmpty ? nil : VoiceProposalState(
                status: af.string("status"), remindAt: af.date("remind_at"),
                timezone: af.string("timezone"), reminderState: af.string("reminder_state"),
                noteText: af.string("note_text"), deadlineNote: af.string("deadline_note")
            ),
            targetVersion: p.number("target_version"),
            reminderVersion: p.number("reminder_version"),
            needsTimeInput: p.flag("needs_time_input"),
            reason: p.string("reason")
        )
    }

    static func reminder(_ json: JSON, fallback: Reminder?) -> Reminder {
        var r = fallback ?? Reminder()
        r.id = json.uuid("id") ?? r.id
        r.version = json.number("version") ?? r.version
        r.planVersion = json.number("plan_version") ?? r.planVersion
        r.setupState = json.string("setup_state")
        r.timezone = json.string("timezone") ?? r.timezone
        r.date = json.date("remind_at")
        switch json.string("status") {
        case "scheduled", "due": r.status = .scheduled
        case "completed": r.status = .completed
        default: r.status = .undated
        }
        // cancelled 在取消提醒和放弃事项时都会出现，用不替用户下结论的说法。
        let actions = ["confirmed": "已确认", "rescheduled": "已改期", "due": "提醒时间到了",
                       "completed": "已完成", "cancelled": "已取消提醒"]
        if !json.objects("history").isEmpty {
            r.history = json.objects("history").map {
                let time = $0.date("at").map { displayDate($0, timezone: r.timezone) } ?? ""
                let action = $0.string("action") ?? ""
                return "\(time) · \(actions[action] ?? "提醒已更新")"
            }
        }
        return r
    }

    static func attachment(_ json: JSON) -> Attachment? {
        guard let id = json.uuid("id"), let kind = json.string("kind"),
              let filename = json.string("filename"), let mime = json.string("mime_type") else { return nil }
        return Attachment(id: id, kind: kind, filename: filename, mimeType: mime,
                          byteSize: json.number("byte_size") ?? 0, sha256: json.string("sha256") ?? "",
                          state: json.string("state") ?? "pending",
                          extractState: json.string("extract_state"),
                          extractedText: json.string("extracted_text"),
                          durationMs: json.number("duration_ms"))
    }

    static func message(_ json: JSON) -> Message? {
        guard let id = json.uuid("id"), let role = json.string("role").flatMap(Message.Role.init(rawValue:)) else { return nil }
        let atts = json.objects("attachments").compactMap(attachment)
        let errorObj = json.object("error")
        let errorCode = errorObj.string("code")
        return Message(id: id, role: role, text: json.string("text") ?? "",
                       skill: json.string("skill_id").flatMap(Skill.init(rawValue:)) ?? .general,
                       createdAt: json.date("created_at") ?? Date(), seq: json.number("seq"), status: json.string("status"),
                       error: errorObj.string("message") ?? ServiceErrorCode.fallbackMessage(for: errorCode),
                       errorCode: errorCode,
                       citations: json.objects("citations").compactMap(citation),
                       attachments: atts.isEmpty ? nil : atts)
    }

    static func citation(_ json: JSON) -> Citation? {
        guard let id = json.uuid("item_id") else { return nil }
        return Citation(entryId: id, paragraphId: json.string("paragraph_id") ?? json.uuid("message_id").map { "message-\($0.uuidString)" },
                        title: json.string("title") ?? "原始记录",
                        source: json.number("section_index").map { "第 \($0) 段" }
                            ?? ["analysis": "内容提炼", "attachment": "附件识别"][json.string("field") ?? ""] ?? "原始依据",
                        quote: json.string("quote") ?? json.string("snippet") ?? "", n: json.number("n"))
    }

    static func question(_ json: JSON) -> StandingAnswer? {
        guard let id = json.uuid("id"), ["succeeded", "failed", "invalidated"].contains(json.string("status") ?? "") else { return nil }
        let errorObj = json.object("error")
        let errorCode = errorObj.string("code")
        let fallbackError = errorObj.string("message") ?? ServiceErrorCode.fallbackMessage(for: errorCode)
        return StandingAnswer(text: json.string("answer") ?? json.string("gap") ?? fallbackError ?? "没有可用的依据。",
                              citations: json.objects("citations").compactMap(citation),
                              scope: json.object("read_scope").string("note"), questionId: id,
                              points: json.objects("points").compactMap {
                                  guard let text = $0.string("text") else { return nil }
                                  return ($0.string("kind") == "inference" ? "推论 · " : "原文 · ") + text
                              },
                              knowledge: json.objects("citations").compactMap { citation in
                                  guard citation.string("origin") == "knowledge", let n = citation.number("n"),
                                        let path = citation.string("external_ref"), let quote = citation.string("quote") else { return nil }
                                  return KnowledgeCitation(id: n, title: citation.string("title") ?? "知识库", path: path, quote: quote)
                              },
                              failed: json.string("status") == "succeeded" ? nil : true,
                              errorCode: errorCode)
    }

    static func paragraphs(_ json: JSON) -> [Paragraph] {
        let paragraphs = json.objects("paragraphs")
        var headings: [Int: String] = [:]
        for p in paragraphs where p.string("kind") == "heading" {
            if let section = p.number("section_index") { headings[section] = p.string("text") }
        }
        return paragraphs.compactMap {
            guard let id = $0.string("id"), let text = $0.string("text") else { return nil }
            let section = $0.number("section_index") ?? $0.number("index") ?? 1
            return Paragraph(id: id, title: headings[section] ?? "第 \(section) 段", text: text, sectionIndex: section, kind: $0.string("kind"))
        }
    }
}
