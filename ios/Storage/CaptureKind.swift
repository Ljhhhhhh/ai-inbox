import Foundation

enum CaptureKind {
    private static let links = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func resolve(_ draft: InboxDraft) -> InboxKind {
        if let selected = draft.selectedKind { return selected }
        if draft.reminderAt != nil { return .task }
        let text = draft.text
        if !draft.attachments.isEmpty, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .note }
        if links?.matches(in: text, range: NSRange(text.startIndex..., in: text)).contains(where: { hit in
            guard let range = Range(hit.range, in: text), let url = hit.url,
                  let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  url.host != nil, url.user == nil, url.password == nil else { return false }
            return text[range].lowercased().hasPrefix(scheme + "://")
        }) == true { return .article }
        let negated = #"不用提醒|不要提醒|别提醒|如果|也许|可能|要不要|[？?]"#
        if text.range(of: negated, options: .regularExpression) != nil { return .idea }
        let request = #"提醒我|记得|别忘了|别忘记|^\s*(待办|TODO)(?:[:：\s]|$)"#
        if text.range(of: request, options: [.regularExpression, .caseInsensitive]) != nil { return .task }
        if text.range(of: #"已经|昨天|前天"#, options: .regularExpression) != nil { return .idea }
        let clock = #"(?:今天|明天|后天|凌晨|早上|上午|中午|下午|傍晚|晚上|明早|今晚|明晚)\s*(?:[01]?[0-9]|2[0-3]|十[一二]?|[一二两三四五六七八九])(?:点|[:：][0-5][0-9])"#
        let interval = #"(?<![0-9])[1-9][0-9]{0,3}\s*(?:分钟|小时)后"#
        if text.range(of: clock, options: .regularExpression) != nil ||
            text.range(of: interval, options: .regularExpression) != nil { return .task }
        return .idea
    }
}
