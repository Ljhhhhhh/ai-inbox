import Foundation

/// 对话里能脱离界面算清楚的部分。说法照安卓 TalkLogic.kt、ThinkPages.kt；只说有证据的话。
enum TalkText {
    /// 「先不答」和「换个问法」替用户发出去的话。服务端按普通回答处理，界面上不当成用户的原话。
    static let pass = TalkDraft.pass
    static let rephrase = TalkDraft.rephrase
    /// 和存储、服务端一样按 Unicode 标量算。
    static let limit = 20_000

    /// 对话里的一条。`note` 是这一问后来怎么了，空着表示照常。
    struct Line: Identifiable {
        let message: RecordMessage
        var note = ""
        var id: UUID { message.id }
    }

    /// 按钮替用户说的话收进上一问的说明里，不单独占一条。前面没有浮标的话可以挂时原样留着。
    static func lines(_ messages: [RecordMessage]) -> [Line] {
        messages.reduce(into: []) { result, message in
            let note = !message.fromUser || !message.attachments.isEmpty ? ""
                : message.text == pass ? "这题没答，换了一题"
                : message.text == rephrase ? "这题没答，换了个问法" : ""
            // 没发出去的要留在原处，好让人撤回或重试。
            if !note.isEmpty, message.status == "succeeded", let asked = result.last,
               !asked.message.fromUser, asked.note.isEmpty {
                result[result.count - 1].note = note
            } else {
                result.append(Line(message: message, note: note))
            }
        }
    }

    /// 追问由服务端拼成「承接的话，换行，问题」。拆开后问题可以单独突出；没有承接的话时第一项为空。
    static func splitAsk(_ text: String) -> (lead: String, ask: String) {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard lines.count > 1, let ask = lines.last, ask.hasSuffix("？") || ask.hasSuffix("?") else {
            return ("", text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (lines.dropLast().joinToLines(), ask)
    }

    /// 眼下这一问：最新一条是浮标问完了的问题。
    static func currentQuestion(_ messages: [RecordMessage]) -> RecordMessage? {
        guard let last = messages.last, !last.fromUser, last.kind == "question", last.status == "succeeded" else { return nil }
        return last
    }

    /// 最新一条是整理好的结论时，先只看结论，聊过的话收起来。
    static func latestConclusion(_ messages: [RecordMessage]) -> RecordMessage? {
        guard let last = messages.last, !last.fromUser, last.kind == "conclusion", last.status == "succeeded" else { return nil }
        return last
    }

    /// 没答完时占位的那句话。`local`：这句还在本机，没有交给服务器。
    static func waiting(_ status: String, gate: ServerGate) -> String {
        switch status {
        case "waiting": gate == .ready ? "已存本机，等待发送" : "已存本机，连上后发送"
        case "running": "浮标在想"
        case "stopping": "已请求停止，等服务器回应"
        default: "等浮标回话"
        }
    }

    /// 能不能把话交出去。离线时先存本机。
    static func canSend(_ gate: ServerGate, storedOnly: Bool) -> Bool {
        !storedOnly && (gate == .ready || gate == .offline)
    }

    /// 回话条上方的说明；能直接发时为 nil。
    static func notice(_ gate: ServerGate, storedOnly: Bool) -> String? {
        switch gate {
        case .unpaired: "还没连接服务器，聊不了。写下的话先留在这台手机上。"
        case .reconnect: "登录已失效，重新连接服务器后才能发。写下的话还在。"
        case .blocked: "现在这台服务器用不了，不能发。写下的话还在。"
        case .notAuthorized: "要先允许把记录发到服务器，才能聊。"
        case _ where storedOnly: "这条记录只存着，允许处理后才能聊。"
        case .noConsent: "聊一聊要服务器处理内容，先在设置里允许处理。"
        case .offline: "离线，话先存在本机，连上网就会发送。"
        case .ready: nil
        }
    }

    /// 能手动叫起来的聊法。主动思考在收下时自动做，不在这里重复放。
    static func skills(_ all: [RecordSkill], kind: InboxKind) -> [RecordSkill] {
        all.filter { $0.id != "think" && ($0.appliesTo.isEmpty || $0.appliesTo.contains(kind.rawValue)) }
    }

    static func hint(replying: Bool, asked: Bool) -> String {
        replying ? "可以先写下一句" : asked ? "回答这个问题" : "写一句"
    }

    static func detailHint(kind: InboxKind, replying: Bool) -> String {
        if replying { return "可以先写下一句" }
        return (kind == .idea || kind == .note) ? "接着聊" : "问问这一页"
    }
}

private extension Sequence where Element == String {
    func joinToLines() -> String { joined(separator: "\n") }
}
