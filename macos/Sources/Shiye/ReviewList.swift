import Foundation

/// 标题下方只放和标题不一样的内容。
enum TitleEcho {
    /// 去掉和标题重复的部分；只剩重复时返回 nil。
    static func distinct(_ candidate: String?, from title: String) -> String? {
        func flat(_ value: String) -> String {
            value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        guard let candidate else { return nil }
        let text = flat(candidate)
        var head = flat(title)
        let clipped = head.hasSuffix("…")
        if clipped { head.removeLast() }
        guard !text.isEmpty, text != head else { return nil }
        // 很短的标题恰好是正文开头时，保留整段更通顺。
        if head.count >= 8 {
            if text.hasPrefix(head) {
                if clipped { return text }
                let tail = text.dropFirst(head.count).drop { $0.isWhitespace || $0.isPunctuation }
                return tail.isEmpty ? nil : String(tail)
            }
        }
        if text.count >= 8 && head.hasPrefix(text) { return nil }
        return text
    }
}

/// 今日回顾的分节。
struct ReviewSection: Identifiable {
    enum Group: Int, CaseIterable {
        case due, proposed, undated, reread, relation
        var title: String {
            switch self {
            case .due: "已到期"
            case .proposed: "时间待确认"
            case .undated: "还没有日期"
            case .reread: "值得重读"
            case .relation: "可能有关联"
            }
        }
    }

    enum Item: Identifiable {
        case due(Entry)
        case task(Entry)
        case remote(ReviewCard)
        case association(idea: Entry, article: Entry, evidence: Citation)

        var id: String {
            switch self {
            case .due(let entry): "due-\(entry.id)"
            case .task(let entry): "task-\(entry.id)"
            case .remote(let card): "remote-\(card.id)"
            case .association(let idea, let article, _): "association-\(idea.id)-\(article.id)"
            }
        }
    }

    let group: Group
    let items: [Item]
    var id: Int { group.rawValue }

    /// `entries` 是回顾里的待办；无日期和待确认的部分连同服务端卡片、关联发现一起最多三项。
    static func build(entries: [Entry], local: [Entry], remote: [ReviewCard],
                      association: (Entry, Entry, Citation)?) -> [ReviewSection] {
        var grouped: [Group: [Item]] = [:]
        for entry in entries where entry.reminder?.status == .scheduled {
            grouped[.due, default: []].append(.due(entry))
        }
        for card in remote {
            let group: Group = switch card.kind {
            case "unconfirmed_task": .proposed
            case "undated_task": .undated
            case "relation": .relation
            default: .reread
            }
            grouped[group, default: []].append(.remote(card))
        }
        let limit = (association == nil ? 3 : 2) - remote.count
        for entry in local.prefix(max(0, limit)) {
            grouped[entry.reminder?.status == .proposed ? .proposed : .undated, default: []].append(.task(entry))
        }
        if let (idea, article, evidence) = association {
            grouped[.relation, default: []].append(.association(idea: idea, article: article, evidence: evidence))
        }
        return Group.allCases.compactMap { group in grouped[group].map { ReviewSection(group: group, items: $0) } }
    }
}

/// 回顾里点「完成」后先等几秒再真正写入：已完成的待办不能改回，撤销只能发生在写入之前。
@MainActor
final class ReviewCompletion: ObservableObject {
    @Published private(set) var pending: Set<UUID> = []
    private var timers: [UUID: Task<Void, Never>] = [:]
    private let delay: Duration

    init(delay: Duration = .seconds(5)) { self.delay = delay }

    func complete(_ id: UUID, in store: Store) {
        guard !pending.contains(id) else { return }
        pending.insert(id)
        timers[id] = Task { [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.commit(id, in: store)
        }
    }

    func undo(_ id: UUID) {
        timers.removeValue(forKey: id)?.cancel()
        pending.remove(id)
    }

    /// 离开回顾页或退出应用时，还在等待的立即写入。
    func flush(in store: Store) {
        for id in pending { commit(id, in: store) }
    }

    private func commit(_ id: UUID, in store: Store) {
        guard pending.contains(id) else { return }
        undo(id)
        guard let entry = store.entries.first(where: { $0.id == id }) else { return }
        store.setReminder(entry, status: .completed)
        Task { await store.sync() }
    }
}

/// 空对话里的可点问题，与安卓 `Discussion.kt` 一致。
enum DiscussionPrompts {
    static func questions(for kind: Kind) -> [String] {
        kind == .article ? ["它适合解决什么问题？", "有哪些限制需要先知道？", "帮我列一个试用步骤"]
            : ["这件事最关键的前提是什么？", "有哪些风险需要先知道？", "帮我列下一步"]
    }
}
