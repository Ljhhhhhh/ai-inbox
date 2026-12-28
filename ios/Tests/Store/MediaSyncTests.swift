import CryptoKit
import XCTest
@testable import Fubiao

final class UploadCredentials: SyncCredentials, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?
    func read(server: UUID, device: UUID) throws -> String? { lock.withLock { token } }
    func save(_ value: String, server: UUID, device: UUID) throws { lock.withLock { token = value } }
    func remove(server: UUID, device: UUID) throws { lock.withLock { token = nil } }
}

actor UploadReminders: ReminderCenter {
    func access(request: Bool) async throws -> ReminderAccess { .allowed }
    func inventory() -> ReminderInventory { .init(pending: [], delivered: []) }
    func remove(pending: Set<String>, delivered: Set<String>) {}
    func schedule(id: String, at date: Date) {}
}

final class UploadClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_850_000_000)
    func read() -> Date { lock.withLock { date } }
    func advance(_ seconds: Double) { lock.withLock { date.addTimeInterval(seconds) } }
}

/// A storage-only server holding items and attachment bytes, with injectable failures.
actor UploadServer: SyncTransport {
    let id: UUID
    init(id: UUID = UUID()) { self.id = id }
    var supportsAttachments = true
    var dropAfterChunk: Int?        // the connection dies after this many accepted chunks
    var rejectChecksum = 0
    var withholdAttachments = false
    var onChunk: (@Sendable () async -> Void)?
    private(set) var items: [String: [String: Any]] = [:]
    private(set) var files: [String: Data] = [:]
    private var expected: [String: [String: Any]] = [:]
    private(set) var captures: [[String: Any]] = []
    private(set) var captureBodies: [String] = []   // every attempt, as received
    private(set) var chunks: [(String, Int, Int)] = []
    private(set) var writes: [String] = []
    private var changes: [[String: Any]] = []
    private var replies: [String: Data] = [:]
    private var owners: [String: String] = [:]
    private let now = "2026-12-26T02:00:00Z"
    var scope: String?              // nil behaves like a server without processing consent
    var loseRequest = false         // the next capture never arrives
    var loseReply = false           // the next capture is stored but its answer is lost
    private(set) var policies: [(String, String?, String?)] = []  // write, policy header, scope header
    private var deleted = Set<String>()
    private(set) var ranges: [String] = []
    var corruptDownload = false
    var dropDownloadAfter: Int?

    var actionFailure: (Int, String)?  // the next choice is refused with this
    var offline = false
    private(set) var actions: [(String, [String: Any])] = []
    private(set) var patches: [[String: Any]] = []
    private(set) var patchAttempts: [String] = []   // key and body of every PATCH, as received
    var loseEditReply = false
    private(set) var removals: [String] = []
    private(set) var talk: [String: [[String: Any]]] = [:]
    private(set) var posts: [[String: Any]] = []
    private(set) var manual: [[String: Any]] = []
    private var answers: [String: Data] = [:]
    private(set) var searches: [String] = []
    private(set) var asked: [String: [String: Any]] = [:]
    private(set) var drafts: [String: [String: Any]] = [:]
    private(set) var confirmed: [[String: Any]] = []
    var previewStale = false
    func makePreviewStale() { previewStale = true }
    func confirmedBodies() -> Data { try! JSONSerialization.data(withJSONObject: confirmed) }
    func askedBodies() -> Data { try! JSONSerialization.data(withJSONObject: Array(asked.values)) }

    func answer(_ id: UUID, _ update: [String: Any]) {
        var value = asked[id.uuidString.lowercased()]!
        value.merge(update) { _, new in new }
        asked[id.uuidString.lowercased()] = value
        changes.append(["entity_type": "question", "entity_id": id.uuidString, "op": "upsert", "data": value])
    }

    private func library(_ request: URLRequest, _ parts: [String]) throws -> (Data, Int)? {
        let method = request.httpMethod ?? "GET"
        switch (method, parts[1]) {
        case ("GET", "search"):
            searches.append(request.url!.query!)
            return try json(["query": "q", "mode_used": "fulltext", "semantic_available": false, "hits": items.keys.sorted().map {
                ["item_id": $0, "item_type": "note", "title": "命中", "archived": false, "field": "body", "snippet": "片段",
                 "matched_by": ["fulltext"], "score": 1, "captured_at": now]
            }])
        case ("POST", "questions") where parts.count == 2:
            var body = try fields(request)
            guard body["processing_scope"] as? String == scope else { return try error(409, "processing_scope_changed") }
            body["status"] = "queued"
            body["created_at"] = now
            asked[(body["id"] as! String).lowercased()] = body
            return try json(body, 202)
        case ("GET", "questions"):
            guard let value = asked[parts[2]] else { return try error(404, "not_found") }
            return try json(value)
        case ("POST", "questions"):
            asked[parts[2]]!["status"] = "queued"
            return try json(asked[parts[2]]!, 202)
        case ("DELETE", "questions"):
            guard let value = asked.removeValue(forKey: parts[2]) else { return try error(404, "not_found") }
            return try json(value)
        case ("GET", "knowledge") where parts[2] == "lookup":
            return try json(["results": [["target": "obsidian", "title": "旧笔记", "path": "a.md", "snippet": "片段"]],
                             "unavailable": []])
        case ("GET", "knowledge"):
            if parts.count == 3 { return try json(["drafts": Array(drafts.values)]) }
            guard let value = drafts[parts[3]] else { return try error(404, "not_found") }
            return try json(value)
        case ("POST", "knowledge") where parts.count == 3:
            let body = try fields(request)
            let source = body["source"] as! [String: Any]
            let value: [String: Any] = [
                "id": body["id"]!, "version": 1, "status": "draft", "title": "核对项", "text": "摘取的文字",
                "targets": body["targets"]!, "updated_at": now, "created_at": now,
                "sources": [["item_id": source["item_id"] ?? NSNull(), "title": "来源", "quote": "原话"]],
                "previews": [["target": "obsidian", "mode": "create", "path": "核对项.md", "diff": "+摘取的文字",
                              "content_hash": "h1", "error": NSNull()]],
                "writes": [["target": "obsidian", "status": "pending", "external_ref": NSNull()]]
            ]
            drafts[(body["id"] as! String).lowercased()] = value
            return try json(value, 201)
        case ("PATCH", "knowledge"):
            let body = try fields(request)
            var value = drafts[parts[3]]!
            value["title"] = body["title"]
            value["text"] = body["text"]
            value["version"] = value["version"] as! Int + 1
            drafts[parts[3]] = value
            return try json(value)
        case ("POST", "knowledge"):
            var value = drafts[parts[3]]!
            if parts[4] == "confirm" {
                confirmed.append(try fields(request))
                if previewStale { return try error(409, "version_conflict") }
                value["status"] = "synced"
                value["writes"] = [["target": "obsidian", "status": "written", "external_ref": "核对项.md"]]
            } else {
                value["status"] = parts[4] == "withdraw" ? "withdrawn" : parts[4] == "cancel" ? "cancelled" : "writing"
                if parts[4] == "withdraw" { value["writes"] = [["target": "obsidian", "status": "withdrawn"]] }
            }
            drafts[parts[3]] = value
            return try json(value, 202)
        default: return nil
        }
    }
    func postBodies() -> Data { try! JSONSerialization.data(withJSONObject: posts) }
    func manualBodies() -> Data { try! JSONSerialization.data(withJSONObject: manual) }

    func say(_ itemID: UUID, _ id: UUID, role: String, text: String, status: String = "succeeded",
             extra: [String: Any] = [:]) {
        var list = talk[itemID.uuidString.lowercased()] ?? []
        var message: [String: Any] = ["id": id.uuidString, "item_id": itemID.uuidString, "seq": list.count + 1, "role": role,
                                      "kind": "text", "text": text, "status": status, "created_at": now]
        message.merge(extra) { _, new in new }
        if let index = list.firstIndex(where: { $0["id"] as! String == id.uuidString }) {
            message["seq"] = list[index]["seq"]
            list[index] = message
        } else { list.append(message) }
        talk[itemID.uuidString.lowercased()] = list
        changes.append(["entity_type": "message", "entity_id": id.uuidString, "op": "upsert", "data": message])
    }

    private func exchange(_ request: URLRequest, _ parts: [String]) throws -> (Data, Int)? {
        let method = request.httpMethod ?? "GET"
        if parts.count > 3, parts[1] == "messages" {
            actions.append(("/v1/messages/" + parts[2] + "/" + parts[3], [:]))
            for (item, list) in talk {
                for message in list where (message["id"] as! String).lowercased() == parts[2] {
                    say(UUID(uuidString: item)!, UUID(uuidString: parts[2])!, role: "assistant", text: "",
                        status: parts[3] == "cancel" ? "cancelled" : "queued")
                }
            }
            return try json(["ok": true])
        }
        if method == "GET", parts.count == 2, parts[1] == "skills" {
            return try json(["skills": [["id": "think", "name": "想一想", "description": "", "mode": "one_shot",
                                         "applies_to": ["idea"], "version": 1]]])
        }
        guard parts.count > 3, parts[1] == "items" else { return nil }
        let itemID = parts[2].lowercased()
        switch (method, parts[3]) {
        case ("GET", "messages"): return try json(["messages": talk[itemID] ?? []])
        case ("GET", "snapshot"):
            return try json(["id": items[itemID]!["snapshot"] as! String, "item_id": parts[2], "coverage": "full",
                             "paragraphs": [["id": "p1", "index": 1, "section_index": 1, "kind": "text", "text": "原文段落"]]])
        case ("POST", "messages"), ("POST", "skill"):
            let key = request.value(forHTTPHeaderField: "Idempotency-Key")!
            if let answer = answers[key] { return (answer, 202) }
            let body = try fields(request)
            posts.append(body)
            if let (status, code) = actionFailure { actionFailure = nil; return try error(status, code) }
            guard body["processing_scope"] as? String == scope else { return try error(409, "processing_scope_changed") }
            let owner = UUID(uuidString: itemID)!, reply = UUID(uuidString: body["reply_id"] as! String)!
            var result: [String: Any] = [:]
            if parts[3] == "messages" {
                let id = UUID(uuidString: body["id"] as! String)!
                let attachments = body["attachments"] as? [[String: Any]] ?? []
                for one in attachments {
                    let file = (one["id"] as! String).lowercased()
                    if expected[file] == nil { expected[file] = one; files[file] = Data(); owners[file] = itemID }
                }
                say(owner, id, role: "user", text: body["text"] as! String,
                    extra: ["attachments": attachments.map { attachment(($0["id"] as! String).lowercased()) }])
                result["message"] = talk[itemID]!.last!
            } else {
                result["item"] = items[itemID]!
            }
            say(owner, reply, role: "assistant", text: "", status: "queued")
            result["reply"] = talk[itemID]!.last!
            let answer = try json(result, 202)
            answers[key] = answer.0
            return answer
        case ("DELETE", "skill"):
            actions.append(("/v1/items/" + itemID + "/skill", [:]))
            return try json(items[itemID]!)
        case ("PUT", "manual-content"):
            manual.append(try fields(request))
            if let (status, code) = actionFailure { actionFailure = nil; return try error(status, code) }
            return try json(items[itemID]!)
        case ("POST", "processing"):
            actions.append(("/v1/items/" + itemID + "/processing/cancel", [:]))
            return try json(items[itemID]!)
        default: return nil
        }
    }
    func patchBodies() -> Data { try! JSONSerialization.data(withJSONObject: patches) }

    func refuseNextAction(_ status: Int, _ code: String) { actionFailure = (status, code) }
    func setOffline(_ on: Bool) { offline = on }
    func actionPaths() -> [String] { actions.map(\.0) }
    func actionBody(_ index: Int) -> Data { try! JSONSerialization.data(withJSONObject: actions[index].1) }
    /// Changes a record on "another device".
    func change(_ id: UUID, _ update: [String: Any]) {
        let key = id.uuidString.lowercased()
        var value = items[key]!
        value.merge(update) { _, new in new }
        value["version"] = value["version"] as! Int + 1
        items[key] = value
        changes.append(["entity_type": "item", "entity_id": id.uuidString, "op": "upsert", "data": value])
    }
    private func act(_ request: URLRequest, _ path: String, itemID: String, update: ([String: Any]) -> [String: Any]) throws -> (Data, Int) {
        actions.append((path, try fields(request)))
        if let (status, code) = actionFailure { actionFailure = nil; return try error(status, code) }
        guard let item = items[itemID] else { return try error(410, "item_deleted") }
        change(UUID(uuidString: itemID)!, update(item))
        return try json(["ok": true])
    }

    func corruptDownloads(_ on: Bool) { corruptDownload = on }
    func dropDownloads(after count: Int?) { dropDownloadAfter = count }
    /// A record made on another device whose originals are on the server.
    func seed(_ id: UUID, attachments: [(UUID, Data)]) {
        for (attachment, data) in attachments {
            let key = attachment.uuidString.lowercased()
            expected[key] = ["byte_size": data.count, "kind": "audio", "filename": "voice.m4a", "mime_type": "audio/mp4",
                             "sha256": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()]
            files[key] = data
            owners[key] = id.uuidString.lowercased()
        }
        seed(id, text: "别的设备记的", extra: ["attachments": attachments.map { attachment($0.0.uuidString.lowercased()) }])
    }

    func offer(_ value: String?) { scope = value }
    func loseNextRequest() { loseRequest = true }
    func loseNextReply() { loseReply = true }
    func loseNextEditReply() { loseEditReply = true }
    /// Bytes of an earlier attempt arriving late.
    func land(_ attachment: UUID, _ data: Data) { files[attachment.uuidString.lowercased()]!.append(data) }
    func item(_ id: UUID) -> [String: Any]? { items[id.uuidString.lowercased()] }
    /// A record made on another device: neither stored only nor bound to a scope.
    func seed(_ id: UUID, text: String, extra: [String: Any] = [:]) {
        var value = makeItem(id.uuidString, text: text, attachments: [])
        value["processing_policy"] = nil
        value.merge(extra) { _, new in new }
        items[id.uuidString.lowercased()] = value
        changes.append(["entity_type": "item", "entity_id": id.uuidString, "op": "upsert", "data": value])
    }

    func configure(supportsAttachments: Bool) { self.supportsAttachments = supportsAttachments }
    func drop(after count: Int?) { dropAfterChunk = count }
    func corruptNext(_ count: Int) { rejectChecksum = count }
    func withhold() { withholdAttachments = true }
    func onNextChunk(_ action: @escaping @Sendable () async -> Void) { onChunk = action }
    func delete(_ itemID: UUID) {
        items.removeValue(forKey: itemID.uuidString.lowercased())
        deleted.insert(itemID.uuidString.lowercased())
        changes.append(["entity_type": "item", "entity_id": itemID.uuidString, "op": "delete"])
    }
    func merge(_ source: UUID, into target: UUID) {
        items.removeValue(forKey: source.uuidString.lowercased())
        items[target.uuidString.lowercased()] = makeItem(target.uuidString, text: "合并后的记录", attachments: [])
        changes.append(["entity_type": "item", "entity_id": target.uuidString, "op": "upsert",
                        "data": items[target.uuidString.lowercased()]!])
        changes.append(["entity_type": "item", "entity_id": source.uuidString, "op": "delete", "merged_into": target.uuidString])
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let path = try XCTUnwrap(request.url?.path)
        let method = request.httpMethod ?? "GET"
        if method != "GET" {
            writes.append(method + " " + path)
            policies.append((method + " " + path, request.value(forHTTPHeaderField: "X-Shiye-Processing-Policy"),
                             request.value(forHTTPHeaderField: "X-Shiye-Processing-Scope")))
        }
        let parts = path.split(separator: "/").map(String.init)
        if offline { throw URLError(.notConnectedToInternet) }
        if let answer = try library(request, parts) { return answer }
        if let answer = try exchange(request, parts) { return answer }
        if method == "POST", parts.dropFirst().first == "voice-proposals" {
            let proposal = parts[2]
            let source = items.first { entry in
                (entry.value["voice_proposals"] as? [[String: Any]])?.contains { ($0["id"] as! String).lowercased() == proposal } == true
            }
            guard let source else { return try error(404, "not_found") }
            return try act(request, path, itemID: source.key) { item in
                var list = item["voice_proposals"] as! [[String: Any]]
                if parts[3] == "select-target" {
                    list[0]["target_item_id"] = (try? fields(request))?["target_item_id"]
                    list[0]["revision"] = list[0]["revision"] as! Int + 1
                } else {
                    list[0]["status"] = parts[3] == "apply" ? "applied" : "rejected"
                }
                return ["voice_proposals": list]
            }
        }
        if method == "POST", parts.count > 3, parts.dropFirst().first == "items", ["task-candidate", "reprocess"].contains(parts[3]) {
            return try act(request, path, itemID: parts[2].lowercased()) { item in
                if parts[3] == "reprocess" { return ["transcription": ["state": "pending"]] }
                var task = item["task"] as! [String: Any]
                task["candidate"] = nil
                return ["task": task]
            }
        }
        if method == "PUT", parts.count > 3, parts.dropFirst().first == "items", parts[3] == "reminder" {
            let key = parts[2].lowercased()
            guard let item = items[key] else { return try error(410, "item_deleted") }
            let body = try fields(request)
            let reminder: [String: Any] = ["id": UUID().uuidString, "item_id": parts[2], "version": 1, "plan_version": 1,
                                           "status": "scheduled", "remind_at": body["remind_at"]!, "deliveries": []]
            var task = item["task"] as? [String: Any] ?? ["status": "open"]
            task["reminder"] = reminder
            change(UUID(uuidString: key)!, ["type": "task", "task": task])
            return try json(reminder)
        }
        if method == "POST", parts.count > 3, parts.dropFirst().first == "items", parts[3] == "task-status" {
            return try act(request, path, itemID: parts[2].lowercased()) { item in
                var task = item["task"] as! [String: Any]
                task["status"] = (try? fields(request))?["status"]
                return ["task": task]
            }
        }
        switch (method, parts.dropFirst().first ?? "") {
        case (_, "health"): return try json(["server_id": id.uuidString, "supported_platforms": ["ios"]])
        case (_, "pairing"):
            let body = try fields(request)
            return try json(["token": "synthetic", "server_id": id.uuidString, "device": device(body["device_id"] as! String)], 201)
        case (_, "capabilities"):
            var value: [String: Any] = ["processing_policy": "storage_only_v1",
                                        "limits": ["max_attachment_bytes": 1000, "max_chunk_bytes": 4]]
            if supportsAttachments { value["storage_only_attachments"] = true }
            value["knowledge"] = [["target": "obsidian", "available": true, "label": "Obsidian", "location": "库",
                                   "readable": true, "writable": true, "reason": NSNull()]]
            if let scope {
                value["processing_scope"] = scope
                value["processing_providers"] = [["purpose": "analysis", "provider": "openai_compatible", "model": "m",
                                                  "location": "云端", "data_sent": "这条记录的正文"]]
            }
            return try json(value)
        case (_, "devices"):
            return try json(device(UUID().uuidString))
        case (_, "sync"):
            // Like the real server, a change carries the entity as it is now.
            let page = changes.map { change -> [String: Any] in
                guard change["entity_type"] as? String == "message", var data = change["data"] as? [String: Any],
                      let files = data["attachments"] as? [[String: Any]] else { return change }
                data["attachments"] = files.map { attachment(($0["id"] as! String).lowercased()) }
                return change.merging(["data": data]) { _, new in new }
            }
            changes = []
            return try json(["changes": page, "next_cursor": UUID().uuidString, "has_more": false])
        case ("POST", "items") where parts.count > 3:  // processing-consent
            let itemID = parts[2].lowercased()
            guard var item = items[itemID] else { return try error(404, "not_found") }
            let agreed = try fields(request)["processing_scope"] as? String
            guard agreed == scope else { return try error(409, "processing_scope_changed") }
            item["processing_policy"] = nil
            item["processing_scope"] = agreed
            item["version"] = item["version"] as! Int + 1
            items[itemID] = item
            return try json(item)
        case ("PATCH", "items"):
            let itemID = parts[2].lowercased()
            guard var item = items[itemID] else { return try error(404, "not_found") }
            // Like the real server, only words need the agreed scope.
            let words = try !Set(fields(request).keys).isDisjoint(with: ["body_text", "title", "note"])
            if words && item["processing_policy"] == nil && item["processing_scope"] == nil {
                guard let header = request.value(forHTTPHeaderField: "X-Shiye-Processing-Scope") else {
                    return try error(403, "processing_blocked")
                }
                guard header == scope else { return try error(409, "processing_scope_changed") }
            }
            let operation = try XCTUnwrap(request.value(forHTTPHeaderField: "Idempotency-Key"))
            patchAttempts.append(operation + " " + String(decoding: request.httpBody ?? Data(), as: UTF8.self))
            if let reply = replies[operation] { return (reply, 200) }
            let body = try fields(request)
            patches.append(body)
            if let (status, code) = actionFailure { actionFailure = nil; return try error(status, code) }
            for (name, value) in body where name != "base_version" { item[name] = value }
            item["version"] = item["version"] as! Int + 1
            items[itemID] = item
            // The change reaches the feed, and a repeated key gets this same answer.
            changes.append(["entity_type": "item", "entity_id": itemID, "op": "upsert", "data": item])
            let answer = try json(item)
            replies[operation] = answer.0
            if loseEditReply { loseEditReply = false; throw URLError(.networkConnectionLost) }
            return answer
        case ("POST", "items"):
            // Like the real server, a repeated operation key replays the first answer.
            let operation = try XCTUnwrap(request.value(forHTTPHeaderField: "Idempotency-Key"))
            captureBodies.append(String(decoding: request.httpBody ?? Data(), as: UTF8.self))
            if let reply = replies[operation] { return (reply, 201) }
            if loseRequest { loseRequest = false; throw URLError(.timedOut) }
            let body = try fields(request)
            captures.append(body)
            // Like the real server, the same link without new content joins the existing record.
            if body["allow_duplicate"] as? Bool != true, (body["text"] as! String).hasPrefix("http"),
               let existing = items.values.first(where: { $0["body_text"] as? String == body["text"] as? String }) {
                return try json(["item": existing, "merged_from": body["id"]!, "result": "duplicate"])
            }
            let itemID = (body["id"] as! String).lowercased()
            let attachments = withholdAttachments ? [] : body["attachments"] as? [[String: Any]] ?? []
            for one in attachments {
                let key = (one["id"] as! String).lowercased()
                if expected[key] == nil { expected[key] = one; files[key] = Data(); owners[key] = itemID }
            }
            items[itemID] = makeItem(body["id"] as! String, text: body["text"] as! String,
                                     attachments: attachments.map { ($0["id"] as! String).lowercased() })
            if let agreed = body["processing_scope"] as? String {
                items[itemID]!["processing_policy"] = nil
                items[itemID]!["processing_scope"] = agreed
            }
            let answer = try json(["item": items[itemID]!, "result": "created"], 201)
            replies[operation] = answer.0
            if loseReply { loseReply = false; throw URLError(.networkConnectionLost) }
            return answer
        case ("DELETE", "items"):
            let itemID = parts[2].lowercased()
            removals.append(itemID + "?" + (request.url?.query ?? ""))
            guard items[itemID] != nil else { return try error(404, "not_found") }
            delete(UUID(uuidString: itemID)!)
            return try json(["item_id": itemID, "external_copies": []])
        case ("GET", "items"):
            let itemID = parts[2].lowercased()
            guard var item = items[itemID] else {
                return try deleted.contains(itemID) ? error(410, "item_deleted") : error(404, "not_found")
            }
            item["attachments"] = (item["attachments"] as! [[String: Any]]).map { attachment(($0["id"] as! String).lowercased()) }
            items[itemID] = item
            return try json(item)
        case ("GET", "attachments") where parts.count > 3:  // content
            let range = try XCTUnwrap(request.value(forHTTPHeaderField: "Range"))
            if let limit = dropDownloadAfter, ranges.count >= limit { throw URLError(.networkConnectionLost) }
            ranges.append(range)
            let bounds = range.dropFirst("bytes=".count).split(separator: "-").map { Int($0)! }
            guard let data = files[parts[2]] else { return try error(404, "not_found") }
            var slice = Data(data[bounds[0]...min(bounds[1], data.count - 1)])
            if corruptDownload { slice = Data(slice.map { $0 ^ 1 }) }
            return (slice, 206)
        case ("GET", "attachments"):
            guard expected[parts[2]] != nil else { return try error(404, "not_found") }
            guard items[owners[parts[2]]!] != nil else { return try error(410, "item_deleted") }
            return try json(attachment(parts[2]))
        case ("PATCH", "attachments"):
            let key = parts[2]
            if let limit = dropAfterChunk, chunks.count >= limit { throw URLError(.networkConnectionLost) }
            let offset = Int(request.value(forHTTPHeaderField: "Upload-Offset")!)!
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/octet-stream")
            let body = try XCTUnwrap(request.httpBody)
            guard offset == files[key]!.count else { return try error(409, "offset_mismatch") }
            chunks.append((key, offset, body.count))
            files[key]!.append(body)
            if files[key]!.count == expected[key]!["byte_size"] as! Int, rejectChecksum > 0 {
                rejectChecksum -= 1
                files[key] = Data()
                return try error(422, "checksum_mismatch")
            }
            if let action = onChunk { onChunk = nil; await action() }
            return try json(attachment(key))
        default: return try error(404, "not_found")
        }
    }

    private func fields(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }
    private func device(_ id: String) -> [String: Any] {
        ["id": id, "platform": "ios", "is_primary_reminder": true, "is_current": true]
    }
    private func attachment(_ key: String) -> [String: Any] {
        let size = expected[key]!["byte_size"] as! Int
        var value: [String: Any] = ["id": key, "byte_size": size, "sha256": expected[key]!["sha256"]!,
                                    "uploaded_bytes": files[key]!.count, "state": files[key]!.count == size ? "ready" : "pending"]
        for name in ["kind", "filename", "mime_type", "duration_ms"] { value[name] = expected[key]![name] }
        return value
    }
    private func makeItem(_ id: String, text: String, attachments: [String]) -> [String: Any] {
        ["id": id, "version": 1, "type": "note", "body_text": text, "captured_at": now, "archived": false,
         "processing_policy": "storage_only_v1", "attachments": attachments.map { attachment($0) }]
    }
    private func error(_ status: Int, _ code: String) throws -> (Data, Int) {
        try json(["error": ["code": code]], status)
    }
    private func json(_ value: Any, _ status: Int = 200) throws -> (Data, Int) {
        (try JSONSerialization.data(withJSONObject: value), status)
    }
}

final class MediaSyncTests: XCTestCase {
    private var root: URL!
    private let clock = UploadClock()
    private let server = UploadServer()
    private let credentials = UploadCredentials()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func open() throws -> (SQLiteInboxStore, InboxSyncService, InboxMediaService) {
        let clock = clock
        let store = try SQLiteInboxStore(file: root.appendingPathComponent("inbox.sqlite"), reminders: UploadReminders(),
                                         notificationPrefix: "isolated.", now: { clock.read() })
        addTeardownBlock { await store.close() }
        return (store, InboxSyncService(store: store, credential: credentials, transport: server),
                InboxMediaService(store: store, engine: UnavailableRecordingEngine()))
    }

    private func paired() async throws -> (SQLiteInboxStore, InboxSyncService, InboxMediaService) {
        let (store, sync, media) = try open()
        let preview = try await sync.previewPairing(address: "https://isolated.invalid", code: "ABCD-1234")
        _ = try await sync.confirmPairing(preview, deviceName: "测试", enableReminders: true)
        _ = try await sync.setAuthorization(.allowStorageOnly)
        return (store, sync, media)
    }

    private func attach(_ media: InboxMediaService, _ text: String) async throws -> InboxAttachment {
        let file = root.appendingPathComponent(UUID().uuidString + ".txt")
        try Data(text.utf8).write(to: file)
        return try await media.importFile(file, id: UUID(), kind: .file, filename: "附件.txt", mimeType: nil)
    }

    private func capture(_ store: SQLiteInboxStore, _ draft: InboxDraft) async throws -> UUID {
        let id = UUID()
        _ = try await store.apply(.capture(id: id, draft: draft))
        clock.advance(10)
        return id
    }

    private func key(_ value: InboxAttachment) -> String { value.id.uuidString.lowercased() }

    func testOldServerKeepsAttachmentRecordsLocalWhileTextGoes() async throws {
        await server.configure(supportsAttachments: false)
        let (store, sync, media) = try await paired()
        let value = try await attach(media, "0123456789")
        _ = try await capture(store, .init(text: "带附件", attachments: [value]))
        _ = try await capture(store, .init(text: "纯文字"))
        let status = try await sync.syncNow()
        let captures = await server.captures
        XCTAssertEqual(captures.map { $0["text"] as? String }, ["纯文字"])
        XCTAssertEqual(status.pending.count, 1)
        guard case let .rejected(reason) = status.pending.first?.state else { return XCTFail("held") }
        XCTAssertTrue(reason.contains("留在本机"))

        await server.configure(supportsAttachments: true)
        let after = try await sync.syncNow()
        XCTAssertTrue(after.pending.isEmpty)
        let files = await server.files
        XCTAssertEqual(files[key(value)], Data("0123456789".utf8))
    }

    func testInterruptedUploadResumesAfterRestartAndKeepsOriginal() async throws {
        let (store, sync, media) = try await paired()
        let value = try await attach(media, "0123456789")
        let item = try await capture(store, .init(attachments: [value]))
        await server.drop(after: 2)
        let broken = try await sync.syncNow()
        XCTAssertEqual(broken.block, .offline)
        XCTAssertEqual(broken.pending.count, 1)
        await assertOwned(media, value)

        await server.drop(after: nil)
        let (reopened, next, nextMedia) = try open()
        let done = try await next.syncNow()
        XCTAssertTrue(done.pending.isEmpty)
        let chunks = await server.chunks
        XCTAssertEqual(chunks.map(\.1), [0, 4, 8])
        XCTAssertEqual(chunks.map(\.2), [4, 4, 2])
        let captures = await server.captures
        XCTAssertEqual(captures.count, 1)
        XCTAssertEqual(captures.first?["text"] as? String, "")
        let snapshot = try await reopened.load()
        XCTAssertEqual(snapshot.items.map(\.id), [item])
        XCTAssertEqual(snapshot.items.first?.attachments, [value])
        let url = try await nextMedia.localFile(for: value)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "0123456789")

        // Later edits of an uploaded record are not held back by its attachment.
        _ = try await reopened.apply(.edit(item: XCTUnwrap(snapshot.items.first), text: "补一句"))
        clock.advance(10)
        _ = try await next.syncNow()
        let writes = await server.writes
        XCTAssertTrue(writes.contains { $0.hasPrefix("PATCH /v1/items/") })
    }

    func testWithdrawnAuthorizationStopsBeforeTheNextChunk() async throws {
        let (store, sync, media) = try await paired()
        let value = try await attach(media, "0123456789")
        _ = try await capture(store, .init(attachments: [value]))
        await server.onNextChunk { _ = try? await sync.setAuthorization(.declined) }
        let status = try await sync.syncNow()
        let chunks = await server.chunks
        XCTAssertEqual(chunks.count, 1)
        XCTAssertEqual(status.block, .declined)
        XCTAssertEqual(status.pending.count, 1)
    }

    func testChecksumMismatchRetriesButNeverClaimsSuccess() async throws {
        let (store, sync, media) = try await paired()
        let value = try await attach(media, "0123456789")
        _ = try await capture(store, .init(attachments: [value]))
        await server.corruptNext(100)
        let failed = try await sync.syncNow()
        XCTAssertEqual(failed.pending.count, 1)
        guard case let .rejected(reason) = failed.pending.first?.state else { return XCTFail("unverified") }
        XCTAssertTrue(reason.contains("校验"))
        await assertOwned(media, value)
        await server.corruptNext(1)
        let done = try await sync.syncNow()
        XCTAssertTrue(done.pending.isEmpty)
    }

    func testServerRecordWithoutTheAttachmentsKeepsThemPending() async throws {
        let (store, sync, media) = try await paired()
        let value = try await attach(media, "0123456789")
        _ = try await capture(store, .init(attachments: [value]))
        await server.withhold()
        let status = try await sync.syncNow()
        XCTAssertEqual(status.pending.count, 1)
        let chunks = await server.chunks
        XCTAssertTrue(chunks.isEmpty)
        await assertOwned(media, value)
    }

    func testDeletionRemovesUploadedOriginalsOnly() async throws {
        let (store, sync, media) = try await paired()
        let uploaded = try await attach(media, "已经传完")
        let first = try await capture(store, .init(attachments: [uploaded]))
        _ = try await sync.syncNow()
        await server.delete(first)
        _ = try await sync.syncNow()
        var snapshot = try await store.load()
        XCTAssertTrue(snapshot.items.isEmpty)
        var recoverable = try await media.recoverableMedia()
        XCTAssertTrue(recoverable.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("CaptureMedia-v1/ready/" + uploaded.id.uuidString).path))

        let unsent = try await attach(media, "0123456789")
        let second = try await capture(store, .init(text: "没传完", attachments: [unsent]))
        await server.drop(after: 0)
        _ = try await sync.syncNow()
        await server.drop(after: nil)
        await server.delete(second)
        let conflicted = try await sync.syncNow()
        let conflict = try XCTUnwrap(conflicted.conflicts.first)
        XCTAssertTrue(conflict.serverDeleted)
        _ = try await media.localFile(for: unsent)

        // Keeping the local version recreates the record with a new attachment identity.
        _ = try await sync.resolve(conflict, choosing: .keepLocal)
        snapshot = try await store.load()
        let copy = try XCTUnwrap(snapshot.items.first?.attachments.first)
        XCTAssertNotEqual(copy.id, unsent.id)
        XCTAssertEqual(copy.sha256, unsent.sha256)
        clock.advance(10)
        _ = try await sync.syncNow()
        let files = await server.files
        XCTAssertEqual(files[key(copy)], Data("0123456789".utf8))
        recoverable = try await media.recoverableMedia()
        XCTAssertTrue(recoverable.isEmpty)
    }

    func testAcceptingServerDeletionRemovesTheUnsentOriginalsOnlyOnceChosen() async throws {
        let (store, sync, media) = try await paired()
        let unsent = try await attach(media, "0123456789")
        let item = try await capture(store, .init(attachments: [unsent]))
        await server.drop(after: 0)
        _ = try await sync.syncNow()
        await server.drop(after: nil)
        await server.delete(item)
        let conflicted = try await sync.syncNow()
        clock.advance(30 * 24 * 3600)
        var recoverable = try await media.recoverableMedia()
        XCTAssertTrue(recoverable.isEmpty)
        _ = try await media.localFile(for: unsent)  // 还没选，原件不动

        _ = try await sync.resolve(XCTUnwrap(conflicted.conflicts.first), choosing: .keepServer)
        recoverable = try await media.recoverableMedia()
        XCTAssertTrue(recoverable.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("CaptureMedia-v1/ready/" + unsent.id.uuidString).path))
    }

    func testMergeKeepsOriginalsReachableOnTheTarget() async throws {
        let (store, sync, media) = try await paired()
        let value = try await attach(media, "合并前的原件")
        let source = try await capture(store, .init(attachments: [value]))
        _ = try await sync.syncNow()
        let target = UUID()
        await server.merge(source, into: target)
        _ = try await sync.syncNow()
        let snapshot = try await store.load()
        XCTAssertEqual(snapshot.items.map(\.id), [target])
        XCTAssertEqual(snapshot.items.first?.attachments, [value])
        _ = try await media.localFile(for: value)
    }

    func testAbandonedImportsExpireAfterSevenDaysButRecordingsStay() async throws {
        let (store, _, media) = try open()
        let abandoned = try await attach(media, "没进草稿")
        let drafted = try await attach(media, "草稿里")
        try await store.saveDraft(.init(attachments: [drafted]))
        let audio = root.appendingPathComponent("voice")
        try Data("录音".utf8).write(to: audio)
        let staged = try store.mediaFiles.stage(audio, id: UUID(), kind: .audio, filename: "voice.m4a",
                                                mimeType: "audio/mp4", origin: .recording)
        _ = try await store.registerMedia(staged)

        clock.advance(6 * 24 * 3600)
        var recoverable = try await media.recoverableMedia()
        XCTAssertEqual(recoverable.map(\.needsAttention), [false, true])
        clock.advance(2 * 24 * 3600)
        recoverable = try await media.recoverableMedia()
        XCTAssertEqual(recoverable.map(\.id), [staged.id])
        XCTAssertFalse(recoverable.contains { $0.attachment == abandoned })

        // Leaving the draft starts a new seven days.
        try await store.saveDraft(.init())
        recoverable = try await media.recoverableMedia()
        XCTAssertEqual(Set(recoverable.map(\.id)), [staged.id, drafted.id])
    }

    func testAttachmentsFromOtherDevicesDownloadVerifiedAndResume() async throws {
        let (store, sync, _) = try await paired()
        let id = UUID(), voice = UUID()
        let data = Data((0..<(9 * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        await server.seed(id, attachments: [(voice, data)])
        _ = try await sync.syncNow()
        var snapshot = try await store.load()
        var item = try XCTUnwrap(snapshot.items.first { $0.id == id })
        let listed = try XCTUnwrap(item.attachments.first)
        XCTAssertEqual(item.notDownloaded, [voice])
        XCTAssertEqual(listed.kind, .audio)

        await server.dropDownloads(after: 1)
        do {
            _ = try await sync.attachmentFile(listed)
            XCTFail("connection lost")
        } catch { XCTAssertTrue(error is URLError) }
        await server.dropDownloads(after: nil)
        let (_, restarted, _) = try open()
        let url = try await restarted.attachmentFile(listed)
        XCTAssertEqual(try Data(contentsOf: url), data)
        let ranges = await server.ranges
        XCTAssertEqual(ranges, ["bytes=0-4194303", "bytes=4194304-8388607", "bytes=8388608-9437183"])

        snapshot = try await store.load()
        item = try XCTUnwrap(snapshot.items.first { $0.id == id })
        XCTAssertEqual(item.attachments, [listed])
        XCTAssertTrue(item.notDownloaded.isEmpty)
        _ = try await sync.attachmentFile(listed)
        let after = await server.ranges
        XCTAssertEqual(after.count, 3, "a downloaded original is read locally")

        await server.delete(id)
        _ = try await sync.syncNow()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testDownloadWithTheWrongDigestIsNeverKept() async throws {
        let (store, sync, _) = try await paired()
        let id = UUID(), file = UUID()
        await server.seed(id, attachments: [(file, Data("别的设备的原件".utf8))])
        _ = try await sync.syncNow()
        let first = try await store.load().items.first
        let listed = try XCTUnwrap(first?.attachments.first)
        await server.corruptDownloads(true)
        do {
            _ = try await sync.attachmentFile(listed)
            XCTFail("digest mismatch")
        } catch { XCTAssertEqual(error as? CaptureMediaError, .changed) }
        let kept = try await store.load().items.first
        XCTAssertEqual(kept?.notDownloaded, [file])

        await server.corruptDownloads(false)
        let url = try await sync.attachmentFile(listed)
        XCTAssertEqual(try Data(contentsOf: url), Data("别的设备的原件".utf8))
    }

    private func assertOwned(_ media: InboxMediaService, _ value: InboxAttachment) async {
        do {
            try await media.discardMedia(value.id)
            XCTFail("original must stay referenced")
        } catch { XCTAssertEqual(error as? CaptureMediaError, .inUse) }
    }
}
