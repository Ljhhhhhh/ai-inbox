import Foundation
import Observation

/// 一个来源的知识库草稿：核对预览、确认写入、重试和撤回。只在线做；没点「放进去」之前不写任何外部文件。
@MainActor
@Observable
final class CurationSession {
    let source: CurationSource
    private(set) var targets: [KnowledgeTargetInfo]?
    private(set) var draft: KnowledgeDraft?
    private(set) var memo: CurationMemo
    private(set) var loaded = false
    private(set) var working = false
    var problem: String?

    private let assistant: (any InboxAssistant)?
    private let defaults: UserDefaults

    init(source: CurationSource, assistant: (any InboxAssistant)?, defaults: UserDefaults) {
        self.source = source
        self.assistant = assistant
        self.defaults = defaults
        memo = defaults.data(forKey: source.key).flatMap { try? JSONDecoder().decode(CurationMemo.self, from: $0) }
            ?? CurationMemo()
    }

    // MARK: 眼前的样子

    var writable: [String] { targets?.filter(\.writable).map(\.target) ?? [] }
    /// 没选过时，只有一处能写就先替他选上。
    var selected: [String] { memo.targets ?? draft?.targets ?? (writable.count == 1 ? writable : []) }
    var title: String { memo.title ?? draft?.title ?? "" }
    var text: String { memo.text ?? draft?.text ?? "" }
    var changeable: Bool { draft == nil || draft?.status == "draft" }
    var previewed: Bool { draft.map { CurationText.previewed($0, memo: memo, targets: selected) } ?? false }
    /// 预览和写入都要求选中的目标现在都能写。
    var canWrite: Bool { !selected.isEmpty && selected.allSatisfy(writable.contains) }

    // MARK: 本机记着的

    private func keep(_ change: (inout CurationMemo) -> Void) {
        change(&memo)
        if let data = try? JSONEncoder().encode(memo) { defaults.set(data, forKey: source.key) }
    }

    /// 重新开始一份新的。
    private func forget() {
        defaults.removeObject(forKey: source.key)
        memo = CurationMemo()
        draft = nil
    }

    func choose(_ target: String, _ on: Bool) {
        guard changeable, !working else { return }
        var next = selected.filter { $0 != target }
        if on { next.append(target) }
        keep { $0.targets = next }
    }

    func edit(title: String? = nil, text: String? = nil) {
        guard changeable, !working else { return }
        keep {
            if let title { $0.title = title == draft?.title ? nil : title }
            if let text { $0.text = text == draft?.text ? nil : text }
        }
    }

    // MARK: 读

    func load() async {
        defer { loaded = true }
        guard let assistant else { return }
        let saved = defaults.data(forKey: source.key) != nil
        if saved {
            draft = (try? await assistant.drafts(itemID: source.itemID))?.first { $0.id == memo.draft } ?? draft
        }
        do {
            targets = try await assistant.knowledgeTargets()
            problem = nil
        } catch {
            problem = SyncModel.describe(error, fallback: "读不到知识库设置，可能连不上服务器。什么都没写。")
        }
        if saved { await refresh() }
        if draft?.status == "cancelled" { forget() }
    }

    /// 读一次服务器上的最新样子和预览；取不到就留着手上的。
    @discardableResult
    func refresh() async -> Bool {
        guard let assistant, let found = try? await assistant.refreshDraft(memo.draft) else { return false }
        draft = found
        return true
    }

    // MARK: 核对与写入

    /// 建草稿或把改动交上去，再取回预览。这一步不写任何外部文件。
    func preview() async {
        guard !working, changeable, canWrite else { return }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft == nil else {
            problem = "内容空着，先写几个字。"
            return
        }
        let chosen = selected
        keep { $0.targets = chosen }
        await run("没能取到写入预览，什么都没写。") { assistant in
            var current: KnowledgeDraft
            if let draft = self.draft {
                current = draft
            } else {
                current = try await assistant.createDraft(self.memo.draft, itemID: self.source.itemID,
                                                          messageID: self.source.messageID,
                                                          questionID: self.source.questionID,
                                                          paragraphIDs: [], targets: chosen)
                self.draft = current
            }
            let title = self.memo.title ?? current.title, text = self.memo.text ?? current.text
            if title != current.title || text != current.text || Set(chosen) != Set(current.targets) {
                current = try await assistant.updateDraft(current, title: title, text: text, targets: chosen)
                self.draft = current
            }
            self.keep { $0.title = nil; $0.text = nil }
            await self.refresh()
        }
    }

    func confirm() async {
        guard !working, previewed, canWrite, let draft else { return }
        await run("没能确认写入，请核对后再试。") { self.draft = try await $0.confirmDraft(draft) }
    }

    /// 只重试没写成的目标。
    func retry() async {
        guard !working, let draft, CurationText.canRetry(draft) else { return }
        await run("没能重试，请再试一次。") { self.draft = try await $0.retryDraft(draft.id) }
    }

    func withdraw() async {
        guard !working, let draft, CurationText.canWithdraw(draft) else { return }
        await run("没能撤回，请再试一次。") { self.draft = try await $0.withdrawDraft(draft.id) }
    }

    /// 「先不放」。没确认过就不会写；服务器上的草稿能取消就取消，取消不了留着，下次还能接着看。
    func drop() async {
        guard !working else { return }
        working = true
        defer { working = false }
        guard let draft else {
            forget()
            return
        }
        if let assistant, (try? await assistant.cancelDraft(draft.id)) != nil { forget() }
    }

    /// 撤回以后想再放一次：另起一份。
    func startOver() {
        guard draft?.status == "withdrawn" else { return }
        let chosen = selected
        forget()
        keep { $0.targets = chosen }
    }

    private func run(_ fallback: String, _ work: (any InboxAssistant) async throws -> Void) async {
        guard let assistant else { return }
        working = true
        problem = nil
        defer { working = false }
        do { try await work(assistant) } catch InboxActionError.changed {
            // 别处改过，或目标文件在预览后变了：取最新的回来重新核对，手上的改动留着。
            await refresh()
            problem = "内容或目标文件有变化，请重新核对预览。什么都没覆盖。"
        } catch {
            // 回应可能丢了：以服务器上的实际状态为准。
            await refresh()
            problem = SyncModel.describe(error, fallback: fallback)
        }
    }
}
