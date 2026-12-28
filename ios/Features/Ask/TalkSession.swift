import Foundation
import Observation

/// 一条记录的对话：读、发、停、重试和换聊法。话先存进本机资料库的草稿，交出去时由资料库在同一步里清掉。
@MainActor
@Observable
final class TalkSession {
    let id: UUID
    private(set) var messages: [RecordMessage]?
    private(set) var detail: RecordDetail?
    private(set) var skills: [RecordSkill] = []
    private(set) var draft = TalkDraft()
    /// 草稿读出来之前不让打字，免得盖掉库里的。
    private(set) var ready = false
    private(set) var sending = false
    private(set) var importing = 0
    /// 结束聊法已经记下、服务器还没回应。
    private(set) var ending = false
    var problem: String?

    private let model: HomeModel
    private let assistant: (any InboxAssistant)?
    /// 草稿的写入按先后排着；`edits` 用来认出读回来的是不是旧内容。
    private var writing: Task<Bool, Never>?
    private var edits = 0
    /// 打的字没存进本机：留在框里，不让旧内容盖掉，也不发。
    private var unsaved = false

    init(model: HomeModel, assistant: (any InboxAssistant)?, id: UUID) {
        self.model = model
        self.assistant = assistant
        self.id = id
    }

    var item: InboxItem? { model.item(detail?.item.id ?? id) ?? model.item(id) ?? detail?.item }
    var target: UUID { item?.id ?? id }
    var replying: Bool { messages?.contains { !$0.fromUser && $0.isPending } == true }
    var activeSkill: RecordSkill? {
        guard let skill = detail?.activeSkill, !skill.isEmpty else { return nil }
        return skills.first { $0.id == skill } ?? RecordSkill(id: skill, name: "一种聊法", detail: "", interactive: true)
    }

    // MARK: 读

    /// 只读手机上的。
    func load() async {
        detail = await model.detail(target)
        if let assistant {
            do { messages = try await assistant.messages(target) } catch {
                problem = "暂时读不到这段对话。"
                messages = messages ?? []
            }
        } else {
            messages = []
        }
        await loadDraft()
        if detail?.activeSkill == nil { ending = false }
    }

    /// 草稿和对话分两步读：撤回、发送都在库里直接改草稿，每次读对话后跟着取。
    private func loadDraft() async {
        guard let records = model.records else {
            ready = true
            return
        }
        await flush()
        let before = edits
        do {
            let stored = try await records.chatDraft(target)
            if before == edits && !unsaved { draft = stored }
            ready = true
        } catch {
            problem = "草稿暂时读不出来。"
        }
    }

    /// 等前面打的字和附件都落到本机。
    func flush() async {
        _ = await writing?.value
    }

    /// 取聊法清单可能要联网，和读对话分开，不让它挡着页面。
    func loadSkills() async {
        guard let assistant, let found = try? await assistant.skills() else { return }
        skills = TalkText.skills(found, kind: item?.kind ?? .note)
    }

    /// 向服务器要最新的；取不到就用手机上的。
    func refresh() async {
        guard let assistant, (try? await assistant.refresh(target)) != nil else { return }
        await model.refreshItems()
        await load()
    }

    // MARK: 草稿

    /// 只交"这一处改了什么"，不整份覆盖，撤回放回来的话才不会被盖掉。返回值是有没有存进本机。
    @discardableResult
    private func edit(_ change: TalkDraft.Change) -> Task<Bool, Never> {
        var words = false
        if case .text = change {
            // 打字要马上看得见；附件存上了才出现。
            draft.apply(change)
            words = true
        }
        edits += 1
        let mine = edits, previous = writing, item = target
        let task = Task { () -> Bool in
            _ = await previous?.value
            guard let records = model.records else {
                if !words { draft.apply(change) }
                return true
            }
            do {
                var stored = try await records.editChatDraft(item, change)
                if words { unsaved = false }
                if mine == edits {
                    if unsaved { stored.text = draft.text }
                    draft = stored
                }
                return true
            } catch {
                if words { unsaved = true }
                problem = SyncModel.describe(error, fallback: "这一处没存进本机，请再试一次。")
                return false
            }
        }
        writing = task
        return task
    }

    // MARK: 发

    func type(_ text: String) {
        guard ready, !sending, text != draft.text else { return }
        edit(.text(text))
    }

    @discardableResult
    func send() async -> Bool {
        guard !sending, importing == 0, !draft.isEmpty else { return false }
        guard !replying else {
            problem = "上一句还没回完，等回完再发。"
            return false
        }
        sending = true
        await flush()
        // 发出去的编号要和库里草稿的一致，库才认得该清哪一份。
        let value = draft
        let words = value.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !unsaved, !value.isEmpty else {
            sending = false
            if unsaved { problem = "这句话还没存进本机，先不发。改一下再试。" }
            return false
        }
        guard words.unicodeScalars.count <= TalkText.limit else {
            sending = false
            problem = "超过 \(TalkText.limit) 字了，删短一些再发。"
            return false
        }
        let message = OutgoingMessage(itemID: target, text: words, attachments: value.attachments,
                                      id: value.id, replyID: value.replyID)
        // 没接记录接口的存储只有内存里这一份，交出去了就清。
        let delivered = await deliver(message, fallback: "没能发送，这句话还在。请再试一次。")
        if delivered, model.records == nil {
            draft = TalkDraft()
        }
        await load()
        return delivered
    }

    /// 「先不答」「换个问法」：替用户说一句固定的话，不动草稿。
    func quick(_ text: String) async {
        guard !sending, !replying else { return }
        _ = await deliver(OutgoingMessage(itemID: target, text: text), fallback: "没能发送，请再试一次。")
        await load()
    }

    /// 松手或点了发送才发出去；被打断的录音只放进草稿。
    @discardableResult
    func voice(_ attachment: InboxAttachment, released: Bool) async -> Bool {
        if released, !sending, !replying {
            let message = OutgoingMessage(itemID: target, text: "", attachments: [attachment])
            let delivered = await deliver(message, fallback: "这段录音没发出去。")
            await load()
            // 发送途中出错时话可能已经存下了，那就在对话里，不用再放草稿。
            if delivered || messages?.contains(where: { $0.id == message.id }) == true { return true }
        }
        let before = problem
        if await edit(.attach(attachment)).value {
            let kept = "录音放在草稿里，还没发出去。"
            problem = released ? (before ?? "") + kept : "录音停了。" + kept
        } else {
            problem = "录音没放进草稿，原件还在本机，首页可以找回。"
            await model.refreshRecovery()
        }
        await load()
        return false
    }

    private func deliver(_ message: OutgoingMessage, fallback: String) async -> Bool {
        guard let assistant else {
            problem = "现在发不了，话还在。"
            return false
        }
        sending = true
        problem = nil
        let watcher = watching(message.id)
        defer {
            watcher.cancel()
            sending = false
        }
        do {
            try await assistant.send(message)
            return true
        } catch {
            problem = SyncModel.describe(error, fallback: fallback)
            return false
        }
    }

    /// 话和动作先落本机再同步；同步慢的时候边等边读，页面马上看得到，输入框也不占着。
    private func watching(_ sent: UUID? = nil) -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { return }
                await load()
                if let sent, messages?.contains(where: { $0.id == sent }) == true { sending = false }
            }
        }
    }

    // MARK: 附件

    func stage(_ file: URL, kind: InboxAttachmentKind, filename: String?, mimeType: String?,
               location: PhotoLocation.Outcome?) async {
        guard let media = model.media else { return }
        guard draft.attachments.count < 20 else {
            problem = "一句话最多带 20 个附件。"
            return
        }
        importing += 1
        defer { importing -= 1 }
        problem = nil
        do {
            let attachment = try await media.importFile(file, id: UUID(), kind: kind, filename: filename, mimeType: mimeType)
            if let location { PhotoLocation.remember(location, for: attachment.id, in: model.local) }
            _ = await edit(.attach(attachment)).value
        } catch {
            problem = SyncModel.describe(error, fallback: "这个附件没加上，请再试一次。")
        }
    }

    /// 录音只从这句话里拿掉，原件留给首页找回；相册和文件里的原件还在原处，副本删掉。
    func remove(_ attachmentID: UUID) async {
        guard !sending, let attachment = draft.attachments.first(where: { $0.id == attachmentID }) else { return }
        guard await edit(.detach(attachmentID)).value else { return }
        if attachment.kind == .audio {
            problem = "从这句话里拿掉了。录音还在本机，首页可以找回。"
            await model.refreshRecovery()
        } else {
            try? await model.media?.discardMedia(attachmentID)
        }
    }

    // MARK: 停、重试、换聊法

    /// 还没发出去的撤回来，资料库在同一步里把话和附件放回草稿；发出去的请服务器停。
    func stop(_ reply: RecordMessage) async {
        await act("没能停下，请再试一次。") { try await $0.stop(replyID: reply.id, itemID: self.target) }
    }

    func retry(_ reply: RecordMessage) async {
        await act("没能重试，请再试一次。") { try await $0.retry(replyID: reply.id, itemID: self.target) }
    }

    func start(_ skill: RecordSkill) async {
        guard !replying else {
            problem = "上一句还没回完，等回完再换。"
            return
        }
        await act("没能开始，请再试一次。") { try await $0.startSkill(skill.id, itemID: self.target) }
    }

    func end() async {
        if await act("没能结束这次聊法，请再试一次。", { try await $0.endSkill(itemID: self.target) }) {
            ending = detail?.activeSkill != nil
        }
    }

    @discardableResult
    private func act(_ fallback: String, _ work: (any InboxAssistant) async throws -> Void) async -> Bool {
        guard !sending, let assistant else { return false }
        sending = true
        problem = nil
        var done = true
        // 撤回会改草稿，先让打过的字落下。
        await flush()
        let watcher = watching()
        defer { watcher.cancel() }
        do { try await work(assistant) } catch {
            problem = SyncModel.describe(error, fallback: fallback)
            done = false
        }
        await model.refreshItems()
        await load()
        sending = false
        return done
    }
}
