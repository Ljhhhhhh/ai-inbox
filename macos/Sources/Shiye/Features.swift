import Foundation
import UserNotifications

extension Store {
    func loadDetails(_ id: UUID) async {
        guard isActiveSpace, let api, let entry = entries.first(where: { $0.id == id }) else { return }
        do {
            if let snapshot = entry.snapshotId {
                let needsHydrate = entry.paragraphs.isEmpty
                    || (entry.paragraphs.contains(where: { $0.kind == nil }) && !hydratedSnapshots.contains(snapshot))
                    || (entry.author == nil && entry.sourceUrl != nil && !hydratedSnapshots.contains(snapshot))
                if needsHydrate {
                    hydratedSnapshots.insert(snapshot)
                    let data = try await api.request("GET", API.query("/items/\(id.wire)/snapshot", [
                        URLQueryItem(name: "snapshot_id", value: snapshot)
                    ]))
                    transaction { db in
                        if let row = db.entries.firstIndex(where: { $0.id == id && $0.snapshotId == snapshot && !$0.deleted }) {
                            db.entries[row].paragraphs = WireMapping.paragraphs(data)
                            if let author = data.string("author"), !author.isEmpty {
                                db.entries[row].author = author
                            }
                            if let site = data.string("site_name"), !site.isEmpty {
                                db.entries[row].siteName = site
                            }
                            if db.entries[row].extractionMessage == nil,
                               let note = data.string("coverage_note"), !note.isEmpty {
                                db.entries[row].extractionMessage = note
                            }
                        }
                    }
                }
            }
            if entry.version > 0, entry.messages.isEmpty {
                var after = 0
                while true {
                    let page = try await api.request("GET", "/items/\(id.wire)/messages?limit=200&after_seq=\(after)")
                    let messages = page.objects("messages")
                    guard transaction({ db in
                        for message in messages { _ = Self.apply(["entity_type": "message", "data": message], to: &db) }
                    }) else { return }
                    guard messages.count == 200, let next = messages.last?.number("seq"), next > after else { break }
                    after = next
                }
            }
        } catch { notice = "无法加载更多内容。\(error.localizedDescription)" }
    }

    func downloadAudio(_ id: UUID) async -> Bool {
        let destination = audioURL(id)
        if FileManager.default.fileExists(atPath: destination.path) { return true }
        guard let api else { notice = "录音尚未缓存在此设备。"; return false }
        do {
            let content = try await api.raw(WireRequest(method: "GET", path: "/attachments/\(id.wire)/content"))
            try content.write(to: destination, options: .atomic)
            return true
        } catch { notice = "录音暂不可用。\(error.localizedDescription)"; return false }
    }

    func retryMessage(_ message: Message, entry: Entry) {
        transaction { $0.intents.append(Intent(action: .retry, entryId: entry.id, message: message)) }
        Task { await sync() }
    }

    func stopSkill(_ entry: Entry) {
        transaction { db in
            if let row = db.entries.firstIndex(where: { $0.id == entry.id }) { db.entries[row].skill = .general }
            db.intents.append(Intent(action: .exitSkill, entryId: entry.id))
        }
        Task { await sync() }
    }

    func retrieve(_ query: String, answer: Bool, externalKnowledge: Bool = false, includeKnowledge: Bool = false,
                  itemIds: [UUID]? = nil) async {
        let question = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !asking else { return }
        asking = true
        defer { asking = false }
        searchQuery = question
        searchAnswer = nil
        searchedKnowledge = externalKnowledge
        knowledgeMatches = []
        knowledgeUnavailable = []
        if externalKnowledge {
            searchHits = []
            await lookupKnowledge(question)
            return
        }
        searchHits = LocalSearch.citations(for: question, entries: entries)
        guard let api else {
            if answer {
                searchAnswer = StandingAnswer(
                    text: searchHits.isEmpty
                        ? "还没有连接服务器，不能生成回答。本机记录里也没有找到匹配的内容。"
                        : "还没有连接服务器，不能生成回答。以下是本机记录里的相关原句：",
                    citations: searchHits,
                    scope: "连接服务器后可以跨记录提问。"
                )
            }
            return
        }
        do {
            let path = API.query("/search", [.init(name: "q", value: question), .init(name: "mode", value: "hybrid"), .init(name: "archived", value: "all")])
            let result = try await api.request("GET", path)
            let remote = result.objects("hits").compactMap(WireMapping.citation)
            let local = searchHits
            searchHits = remote + local.filter { hit in !remote.contains { $0.id == hit.id } }
            guard answer else { return }
            let id = UUID()
            var body: JSON = ["id": id.wire, "question": question,
                "include_knowledge": includeKnowledge, "timezone": TimeZone.current.identifier]
            // 「接着问」只在上一答引用的记录里找。
            if let itemIds { body["item_ids"] = itemIds.map(\.wire) }
            let submitted = try await api.request("POST", "/questions", body, id: UUID())
            if let result = WireMapping.question(submitted) { searchAnswer = result; return }
            for _ in 0..<35 {
                try await Task.sleep(for: .seconds(1))
                guard isActiveSpace else { return }
                let data = try await api.request("GET", "/questions/\(id.wire)")
                guard isActiveSpace else { return }
                if let result = WireMapping.question(data) { searchAnswer = result; return }
            }
            askedQuestions.insert(AskedQuestion(id: id, text: question, date: Date()), at: 0)
            notice = "问答仍在处理。可从问答历史查看进度。"
        } catch {
            notice = "搜索或问答未完成。\(error.localizedDescription)"
        }
    }

    private func lookupKnowledge(_ question: String) async {
        guard let api else {
            knowledgeUnavailable = ["连接服务器后可查询知识库。"]
            return
        }
        guard question.count <= 500 else {
            knowledgeUnavailable = ["知识库关键词最多 500 个字符。"]
            return
        }
        do {
            let path = API.query("/knowledge/lookup", [.init(name: "q", value: question)])
            let result = try await api.request("GET", path)
            knowledgeMatches = result.objects("results").compactMap {
                guard let target = $0.string("target").flatMap(KnowledgeTarget.init(rawValue:)),
                      let title = $0.string("title"), let path = $0.string("path"),
                      let snippet = $0.string("snippet") else { return nil }
                return KnowledgeMatch(target: target, title: title, path: path, snippet: snippet)
            }
            knowledgeUnavailable = result.objects("unavailable").compactMap {
                guard let target = $0.string("target").flatMap(KnowledgeTarget.init(rawValue:)),
                      let reason = $0.string("reason") else { return nil }
                return target.label + "：" + reason
            }
        } catch { knowledgeUnavailable = [error.localizedDescription] }
    }

    func loadQuestionHistory() async {
        guard let api else { return }
        do {
            let data = try await api.request("GET", "/questions?limit=20")
            askedQuestions = data.objects("questions").compactMap {
                guard let id = $0.uuid("id"), let text = $0.string("question") else { return nil }
                return AskedQuestion(id: id, text: text, date: $0.date("created_at") ?? Date())
            }
        } catch { notice = error.localizedDescription }
    }

    func openQuestion(_ id: UUID) async {
        guard let api else { return }
        do {
            let result = try await api.request("GET", "/questions/\(id.wire)")
            searchQuery = result.string("question") ?? ""
            searchHits = []
            searchedKnowledge = false
            searchAnswer = WireMapping.question(result)
            if searchAnswer == nil { notice = "这条问答仍在处理。" }
        } catch { notice = error.localizedDescription }
    }

    func loadReview(quiet: Bool = false) async {
        guard isActiveSpace, library.settings.showReview, let api else { return }
        lastReviewAttempt = Date()
        let timezone = TimeZone.current.identifier
        let requestedAt = Date()
        do {
            let data = try await api.request("GET", API.query("/review/today", [
                .init(name: "timezone", value: timezone)
            ]))
            guard isActiveSpace, library.settings.showReview else { return }
            guard (library.dailyReview?.date ?? .distantPast) <= requestedAt else { return }
            let held = Set((library.intents + library.failedIntents).filter { $0.action == .reviewAction }.map(\.entryId))
            let cards = data.objects("cards").compactMap(ReviewCard.init).filter { !held.contains($0.id) }
            transaction { $0.dailyReview = DailyReview(date: Date(), timezone: timezone, cards: Array(cards.prefix(3))) }
        } catch { if !quiet { notice = "服务端回顾暂不可用。\(error.localizedDescription)" } }
    }

    func actOnReview(_ card: ReviewCard, action: String) {
        if transaction({
            $0.intents.append(Intent(action: .reviewAction, entryId: card.id, reviewAction: action))
            $0.dailyReview?.cards.removeAll { $0.id == card.id }
            $0.dailyReview?.date = Date()
        }) { Task { await sync() } }
    }

    func stageExcerpt(text: String, citations: [Citation], questionId: UUID? = nil) {
        guard !citations.isEmpty else { return }
        excerptDraft = Excerpt(text: text, citations: citations, target: .obsidian, questionId: questionId)
    }

    func prepareExcerpt(_ excerpt: Excerpt) async -> Excerpt {
        var draft = excerpt
        guard !draft.text.unicodeScalars.contains(where: { $0.value == 0 }) else {
            draft.error = "摘录含空字符 U+0000，请修正后重新预览。"
            return draft
        }
        guard let api else {
            draft.error = "等待配对。连接后可校验写入位置和差异。"
            return draft
        }
        do {
            let source: JSON
            if let question = draft.questionId {
                source = ["question_id": question.wire]
            } else if let citation = draft.citations.first, let anchor = citation.paragraphId, anchor.hasPrefix("message-") {
                source = ["item_id": citation.entryId.wire, "message_id": String(anchor.dropFirst(8)).lowercased()]
            } else if let citation = draft.citations.first {
                source = ["item_id": citation.entryId.wire, "paragraph_ids": draft.citations.compactMap(\.paragraphId)]
            } else {
                throw ClientFailure(message: "摘录需要可追溯的记录或问答。")
            }
            let path = "/knowledge/drafts/\(draft.id.wire)"
            if let version = draft.version {
                let updated = try await api.request("PATCH", path, ["base_version": version, "text": draft.text,
                                                         "targets": [draft.target.rawValue]], id: UUID())
                draft.version = updated.number("version") ?? version
            } else {
                // A draft creation is side-effect free for the external target. Reopening can fetch an existing draft.
                do {
                    let created = try await api.request("POST", "/knowledge/drafts", ["id": draft.id.wire, "text": draft.text,
                        "targets": [draft.target.rawValue], "source": source], id: draft.id)
                    draft.version = created.number("version")
                } catch let error as ServerFailure where error.status == 409 {
                    let existing = try await api.request("GET", path)
                    guard let version = existing.number("version") else { throw error }
                    let updated = try await api.request("PATCH", path, ["base_version": version, "text": draft.text,
                                                             "targets": [draft.target.rawValue]], id: UUID())
                    draft.version = updated.number("version") ?? version
                }
            }
            let response = try await api.request("GET", path)
            Self.mergeExcerpt(response, into: &draft)
        } catch { draft.error = error.localizedDescription }
        return draft
    }

    @discardableResult
    func cancelExcerpt(_ excerpt: Excerpt) -> Bool {
        guard excerpt.version != nil else { return true }
        guard transaction({
            $0.intents.append(Intent(action: .cancelExcerpt, entryId: excerpt.id))
            $0.failedIntents.removeAll { $0.action == .publish && $0.excerpt?.id == excerpt.id }
            $0.excerpts.removeAll { $0.id == excerpt.id && $0.status == "needs_preview" }
        }) else { return false }
        Task { await sync() }
        return true
    }

    static func mergeExcerpt(_ data: JSON, into draft: inout Excerpt) {
        draft.version = data.number("version") ?? draft.version
        draft.status = data.string("status") ?? draft.status
        if let result = data.objects("previews").first(where: { $0.string("target") == draft.target.rawValue }) {
            draft.preview = result.string("diff")
            draft.hash = result.string("content_hash")
            draft.destination = result.string("path")
            draft.error = result.string("error") ?? result.object("error").string("message")
        }
        if let write = data.objects("writes").first(where: { $0.string("target") == draft.target.rawValue }) {
            draft.writeStatus = write.string("status")
            draft.error = write.string("error") ?? write.object("error").string("message") ?? draft.error
            draft.destination = write.string("external_ref") ?? draft.destination
        }
    }

    func withdrawExcerpt(_ draft: Excerpt) async {
        guard let api else { notice = "连接服务器后可撤回。"; return }
        do {
            let result = try await api.request("POST", "/knowledge/drafts/\(draft.id.wire)/withdraw", [:], id: UUID())
            transaction { db in
                if let row = db.excerpts.firstIndex(where: { $0.id == draft.id }) { Self.mergeExcerpt(result, into: &db.excerpts[row]) }
            }
            await sync()
        } catch { notice = error.localizedDescription }
    }

    func retryExcerpt(_ draft: Excerpt) async {
        guard let api else { notice = "请先配对。"; return }
        do {
            let result = try await api.request("POST", "/knowledge/drafts/\(draft.id.wire)/retry", [:], id: UUID())
            transaction { db in
                if let row = db.excerpts.firstIndex(where: { $0.id == draft.id }) { Self.mergeExcerpt(result, into: &db.excerpts[row]) }
            }
            await sync()
        } catch { notice = error.localizedDescription }
    }

    func setPrimaryReminder(_ on: Bool = true) async {
        guard let api else { return }
        do {
            let response = try await api.request("PATCH", "/devices/me", ["is_primary_reminder": on], id: UUID())
            updateSettings { $0.isPrimary = response.flag("is_primary_reminder"); if on { $0.localNotifications = true } }
            await refreshNotifications()
        } catch { notice = error.localizedDescription }
    }

    func enableNotifications() async {
        guard !isolated, !fixture else { notificationStatus = "隔离资料库使用站内提醒。"; return }
        let center = UNUserNotificationCenter.current()
        do {
            let allowed = try await center.requestAuthorization(options: [.alert, .sound])
            updateSettings { $0.localNotifications = true }
            notificationStatus = allowed ? "系统通知已授权。" : "系统通知关闭，站内提醒可用。"
            await refreshNotifications()
        } catch { notificationStatus = "无法申请系统通知。\(error.localizedDescription)" }
    }

    func refreshNotifications(using scheduler: (any NotificationScheduling)? = nil) async {
        guard isActiveSpace else { return }
        guard scheduler != nil || (!fixture && !isolated && Bundle.main.bundleIdentifier != nil) else { return }
        guard !refreshingNotifications else {
            notificationsNeedRefresh = true
            return
        }
        refreshingNotifications = true
        let center = scheduler ?? SystemNotifications(center: UNUserNotificationCenter.current())
        repeat {
            notificationsNeedRefresh = false
            guard isActiveSpace else { break }
            await reconcileNotifications(center)
        } while notificationsNeedRefresh && isActiveSpace
        refreshingNotifications = false
    }

    private func reconcileNotifications(_ center: any NotificationScheduling) async {
        guard isActiveSpace else { return }
        let authorization = await center.authorization()
        guard isActiveSpace else { return }
        let allowed = authorization == .authorized || authorization == .provisional
        let permission = allowed ? "granted" : authorization == .denied ? "denied" : "unknown"
        if let api, permission != library.settings.lastReportedPermission || library.settings.isPrimary == nil {
            do {
                let device = try await api.request("PATCH", "/devices/me", ["notification_permission": permission,
                    "timezone": TimeZone.current.identifier], id: UUID())
                updateSettings { $0.lastReportedPermission = permission; $0.isPrimary = device.flag("is_primary_reminder") }
            } catch { notificationStatus = "通知权限上报待同步。" }
        }
        if let api, Date() >= nextDeviceRefresh {
            do {
                let response = try await api.request("GET", "/devices")
                if let current = response.objects("devices").first(where: { $0.flag("is_current") }) {
                    let primary = current.flag("is_primary_reminder")
                    if primary != library.settings.isPrimary { updateSettings { $0.isPrimary = primary } }
                    // 服务器记的权限和本机不一致（比如另一份程序用同一身份报过），下一轮重新上报
                    if let known = current.string("notification_permission"), known != permission,
                       library.settings.lastReportedPermission != nil {
                        updateSettings { $0.lastReportedPermission = nil }
                        notificationsNeedRefresh = true
                    }
                }
                nextDeviceRefresh = Date().addingTimeInterval(25)
            } catch { notificationStatus = "提醒设置待同步。" }
        }
        let standalone = library.settings.serverId == nil
        let localOn = library.settings.localNotifications && (standalone || (credentials != nil && library.settings.isPrimary == true))
        notificationStatus = localOn && allowed ? "Mac 系统通知已授权。" : "站内提醒可用，Mac 系统通知未启用。"
        let pending = await center.pending().filter { Self.notificationEntryId($0) != nil }
        guard isActiveSpace else { return }
        var keep: Set<String> = []
        for entry in entries where entry.kind == .task {
            guard isActiveSpace else { return }
            let offlineEdit = credentials != nil && localOn && allowed && entry.reminder?.status == .scheduled &&
                library.intents.contains { $0.entryId == entry.id && Self.reminderChange($0) }
            if offlineEdit {
                keep.formUnion(pending.filter { Self.notificationEntryId($0) == entry.id })
                continue
            }
            guard let plan = entry.reminder, plan.status == .scheduled, let date = plan.date, date > Date(),
                  standalone || plan.id != nil else { continue }
            guard let key = Self.notificationKey(entry) else { continue }
            guard localOn else { continue }
            if !allowed {
                if authorization == .denied { await reportDelivery(entry, state: "permission_denied", key: key) }
                continue
            }
            let old = pending.filter { Self.notificationEntryId($0) == entry.id && $0 != key }
            center.remove(old)
            if !pending.contains(key) {
                let content = UNMutableNotificationContent()
                content.title = entry.title
                content.body = displayDate(date, timezone: plan.timezone)
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
                do { try await center.add(UNNotificationRequest(identifier: key, content: content, trigger: trigger)) }
                catch {
                    notificationStatus = "Mac 提醒登记失败，站内提醒可用。"
                    await reportDelivery(entry, state: "failed", key: key)
                    continue
                }
            }
            keep.insert(key)
            await reportDelivery(entry, state: "registered", key: key)
        }
        guard isActiveSpace else { return }
        center.remove(pending.filter { !keep.contains($0) })
        let delivered = await center.delivered()
        guard isActiveSpace else { return }
        for key in delivered { await reportDelivered(key) }
        guard isActiveSpace else { return }
        // 在手机或别处完成、取消、改期后，撤掉本机已经弹出的旧通知。
        center.remove(delivered.filter { key in
            guard let id = Self.notificationEntryId(key) else { return false }
            guard let entry = entries.first(where: { $0.id == id }), entry.reminder?.status == .scheduled else { return true }
            return Self.notificationKey(entry) != key
        })
    }

    func reportDelivered(_ key: String) async {
        guard isActiveSpace else { return }
        guard let id = Self.notificationEntryId(key), let entry = entries.first(where: { $0.id == id }),
              entry.reminder?.status == .scheduled, Self.notificationKey(entry) == key else { return }
        await reportDelivery(entry, state: "delivered", key: key)
    }

    static func notificationKey(_ entry: Entry) -> String? {
        guard let plan = entry.reminder, let date = plan.date else { return nil }
        return entry.id.wire + ":" + (plan.planVersion.map(String.init) ?? API.timestamp(date))
    }

    static func notificationEntryId(_ key: String) -> UUID? {
        guard let delimiter = key.firstIndex(of: ":") else { return nil }
        return UUID(uuidString: String(key[..<delimiter]))
    }

    private func reportDelivery(_ entry: Entry, state: String, key: String) async {
        guard library.notifiedPlans[key] != state, library.notifiedPlans[key] != "delivered" else { return }
        guard let api, let id = entry.reminder?.id, let version = entry.reminder?.planVersion else {
            if credentials == nil { transaction { $0.notifiedPlans[key] = state } }
            return
        }
        do {
            _ = try await api.request("POST", "/reminders/\(id.wire)/deliveries", ["plan_version": version, "state": state,
                "occurred_at": API.timestamp(Date())], id: UUID())
            transaction { $0.notifiedPlans[key] = state }
        } catch { notificationStatus = "Mac 通知状态待同步。\(error.localizedDescription)" }
    }
}
