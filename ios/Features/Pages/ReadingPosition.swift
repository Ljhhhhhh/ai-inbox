import Foundation

/// 原文读到哪一段。段落号按顺序编（p1、p2…），原文换了版本，同一个号可能指向别的内容，所以连版本一起记。
/// 记在按账号区分的 `local` 里：服务端收到的阅读位置，Core 还没有读回来的字段。
enum ReadingPosition {
    static func key(_ id: UUID) -> String { "read.position.\(id.uuidString)" }

    /// 要记下的值。停在开头或第一段时为 nil：下次本来就从头看。
    static func value(_ top: String?, in snapshot: RecordSnapshot) -> String? {
        guard let top, let index = snapshot.paragraphs.firstIndex(where: { $0.id == top }), index > 0 else { return nil }
        return "\(snapshot.id.uuidString)/\(top)"
    }

    /// 上次停的段落。原文换过版本或那一段没有了就不跳。
    static func resume(_ saved: String?, in snapshot: RecordSnapshot) -> String? {
        let prefix = "\(snapshot.id.uuidString)/"
        guard let saved, saved.hasPrefix(prefix) else { return nil }
        let paragraph = String(saved.dropFirst(prefix.count))
        return value(paragraph, in: snapshot) == nil ? nil : paragraph
    }

    /// 手机上没有这份原文时的说法。
    static func missing(_ gate: ServerGate, storedOnly: Bool, failure: String?, hasLink: Bool) -> String {
        switch gate {
        case .unpaired: return "手机上没有保存这份原文，现在没连服务器。"
        case .reconnect: return "手机上没有这份原文。登录已失效，重新连接服务器后才能取。"
        case .blocked: return "手机上没有这份原文，现在这台服务器用不了。"
        case .notAuthorized: return "手机上没有这份原文。还没允许把记录发到服务器，没有去读它。"
        case .ready, .offline, .noConsent: break
        }
        if storedOnly { return "这条只存着，服务器没有去读它。允许处理后才有原文。" }
        if gate == .offline { return "离线时只能看手机上已保存的原文。" }
        return failure ?? (hasLink ? "这里没存下正文，可以打开原文看。" : "这里没存下正文。")
    }
}
