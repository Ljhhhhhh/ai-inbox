import Foundation

/// 精选知识能脱离界面算清楚的部分。说法照安卓 ThinkMemoryPage.kt。
enum CurationSource: Hashable {
    case record(UUID)
    case message(item: UUID, message: UUID)
    case answer(UUID)

    var itemID: UUID? {
        switch self {
        case .record(let id): id
        case .message(let item, _): item
        case .answer: nil
        }
    }
    var messageID: UUID? { if case .message(_, let id) = self { id } else { nil } }
    var questionID: UUID? { if case .answer(let id) = self { id } else { nil } }

    var key: String {
        switch self {
        case .record(let id): "curate." + id.uuidString
        case .message(let item, let message): "curate." + item.uuidString + "." + message.uuidString
        case .answer(let id): "curate.q." + id.uuidString
        }
    }
}

/// 本机记着的：这个来源对应服务器上哪份草稿、选了哪些目标、还没交上去的改动。
/// 草稿编号先记下再发请求，回应丢了再点一次也还是同一份，不会写两遍。
struct CurationMemo: Codable, Equatable {
    var draft = UUID()
    var targets: [String]?
    var title: String?
    var text: String?
}

enum CurationText {
    static func title(_ status: String?) -> String {
        switch status {
        case "synced": "放好了"
        case "withdrawn": "副本撤回了"
        case "partial", "failed", "writing", "withdrawing": "知识库写入记录"
        default: "放进知识库前，看一眼"
        }
    }

    /// 草稿整体的进展；nil 表示还在改。
    static func progress(_ status: String) -> String? {
        switch status {
        case "writing": "正在写入"
        case "synced": "写好了"
        case "partial": "一部分写好了，没完成的可以重试。"
        case "failed": "写入没完成，摘录还在。"
        case "withdrawing": "正在撤回"
        case "withdrawn": "副本撤回了"
        default: nil
        }
    }

    static func write(_ write: KnowledgeDraft.Write) -> String {
        if let error = write.errorMessage, !error.isEmpty { return error }
        switch write.status {
        case "pending": return "等待写入"
        case "written": return "写好了"
        case "withdrawn": return "撤回了"
        case "conflict": return "文件在知识库里改过，已保留"
        case "failed": return "写入没完成"
        default: return "暂时读不到写入状态"
        }
    }

    /// 不能放的原因；能放时为 nil。授权过处理与否不影响写知识库，只看这条记录是否只存着。
    static func notice(_ gate: ServerGate, storedOnly: Bool) -> String? {
        if storedOnly { return "这条记录只存着，不能放进知识库。允许处理后再试。" }
        return switch gate {
        case .unpaired: "放进知识库要先连接服务器，知识库在服务器那边配置。现在什么都没写。"
        case .reconnect: "登录已失效，重新连接服务器后再放。现在什么都没写。"
        case .blocked: "现在这台服务器用不了，什么都没写。"
        case .notAuthorized: "要先允许把记录发到服务器，才能放进知识库。"
        case .offline: "离线，连上网才能核对预览和写入。现在不会写任何东西。"
        case .ready, .noConsent: nil
        }
    }

    /// 眼前这份内容是不是和刚核对过的预览一模一样。不一样就不给「放进去」。
    static func previewed(_ draft: KnowledgeDraft, memo: CurationMemo, targets: [String]) -> Bool {
        guard draft.status == "draft", !targets.isEmpty, Set(targets) == Set(draft.targets),
              memo.title == nil || memo.title == draft.title, memo.text == nil || memo.text == draft.text else { return false }
        return targets.allSatisfy { target in
            draft.previews.contains { $0.target == target && $0.errorMessage == nil && $0.contentHash != nil }
        }
    }

    static func canRetry(_ draft: KnowledgeDraft) -> Bool { ["partial", "failed"].contains(draft.status) }
    static func canWithdraw(_ draft: KnowledgeDraft) -> Bool {
        !["writing", "withdrawing"].contains(draft.status) && draft.writes.contains { $0.status == "written" }
    }
    static func running(_ status: String?) -> Bool { status == "writing" || status == "withdrawing" }
}
