import Foundation

/// 链接、时间词和默认类型的识别，照安卓 Models.kt `Capture` 与 HomeLogic.kt。全部是纯函数。
enum HomeText {
    private static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    private static func match(_ re: NSRegularExpression, _ text: String) -> [String?]? {
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let range = m.range(at: i)
            return range.location == NSNotFound ? nil : ns.substring(with: range)
        }
    }

    // MARK: 链接

    private static let links = regex(#"https?://[^\s<>《》“”]+"#, .caseInsensitive)
    private static let trailing = CharacterSet(charactersIn: "。，！？.,)）")

    static func link(in text: String) -> String? {
        guard var found = match(links, text)?[0] else { return nil }
        while let last = found.unicodeScalars.last, trailing.contains(last) { found.unicodeScalars.removeLast() }
        return found.isEmpty ? nil : found
    }

    static func host(of link: String) -> String {
        URL(string: link)?.host?.lowercased() ?? ""
    }

    static func sourceName(of link: String) -> String {
        switch host(of: link) {
        case "mp.weixin.qq.com": "公众号"
        case "twitter.com", "www.twitter.com", "mobile.twitter.com", "x.com", "www.x.com", "mobile.x.com", "t.co", "fxtwitter.com", "vxtwitter.com": "X"
        case "github.com", "www.github.com": "GitHub"
        case "xiaohongshu.com", "www.xiaohongshu.com", "xhslink.com", "xhslink.cn", "rednote.com", "www.rednote.com": "小红书"
        case "douyin.com", "www.douyin.com", "iesdouyin.com", "www.iesdouyin.com", "v.douyin.com": "抖音"
        case "bilibili.com", "www.bilibili.com", "m.bilibili.com", "b23.tv": "B站"
        default: "网页"
        }
    }

    // MARK: 时间词

    private static let timeWords = regex(#"(\d{1,4}\s*(分钟|小时)后)|((今天|明天|后天)\s*)?(今晚|明晚|明早|凌晨|早上|上午|中午|下午|傍晚|晚上)\s*((\d{1,2}|十二|十一|十|九|八|七|六|五|四|三|两|二|一)\s*([:：]\d{2}|点(半|\d{1,2}分?)?))?|(今天|明天|后天)\s*(\d{1,2}|十二|十一|十|九|八|七|六|五|四|三|两|二|一)\s*([:：]\d{2}|点(半|\d{1,2}分?)?)|\d{1,2}([:：]\d{2}|点(半|\d{1,2}分?)?)"#)
    private static let clock = regex(#"[:：]\d{2}|点|(分钟|小时)后"#)
    private static let relative = regex(#"(\d{1,4})\s*(分钟|小时)后"#)
    private static let clockTime = regex(#"(今天|明天|后天)?\s*(凌晨|早上|上午|中午|下午|傍晚|晚上)?\s*(\d{1,2})(?:[:：](\d{2})|点(半|\d{1,2})?)"#)
    private static let spokenHour = regex("(?<=今天|明天|后天|凌晨|早上|上午|中午|下午|傍晚|晚上)\\s*(十二|十一|十|九|八|七|六|五|四|三|两|二|一)点")
    private static let spokenHours = ["十二": 12, "十一": 11, "十": 10, "九": 9, "八": 8, "七": 7, "六": 6,
                                      "五": 5, "四": 4, "三": 3, "两": 2, "二": 2, "一": 1]

    /// 「下午三点」换成「下午3点」。只认跟在日子或时段后面的数字。
    private static func arabicHours(_ text: String) -> String {
        let normalized = text.replacingOccurrences(of: "今晚", with: "今天晚上")
            .replacingOccurrences(of: "明晚", with: "明天晚上")
            .replacingOccurrences(of: "明早", with: "明天早上")
        let ns = normalized as NSString
        var result = normalized
        for m in spokenHour.matches(in: normalized, range: NSRange(location: 0, length: ns.length)).reversed() {
            let word = ns.substring(with: m.range(at: 1))
            guard let hour = spokenHours[word], let range = Range(m.range, in: result) else { continue }
            result.replaceSubrange(range, with: "\(hour)点")
        }
        return result
    }

    /// 文字里说的时间；只返回将来的时间。
    static func suggestedTime(_ text: String, now: Date, calendar: Calendar) -> Date? {
        let sentence = arabicHours(text)
        if let found = match(relative, sentence), let amount = Int(found[1] ?? ""), amount > 0 {
            return calendar.date(byAdding: found[2] == "分钟" ? .minute : .hour, value: amount, to: now)
        }
        let days = sentence.contains("后天") ? 2 : sentence.contains("明天") ? 1 : 0
        let found = match(clockTime, sentence)
        let dayPart = ["凌晨", "早上", "上午", "中午", "下午", "傍晚", "晚上"].first { sentence.contains($0) }
        let hour = found.flatMap { Int($0[3] ?? "") }
        let minuteText = found.flatMap { $0[4] ?? $0[5] }
        let minute = minuteText.map { $0 == "半" ? 30 : Int($0) ?? 0 } ?? 0
        let adjusted: Int
        if let hour, (1...11).contains(hour), let dayPart, ["中午", "下午", "傍晚", "晚上"].contains(dayPart) {
            adjusted = hour + 12
        } else if let hour {
            adjusted = hour
        } else {
            switch dayPart {
            case "凌晨": adjusted = 2
            case "早上", "上午": adjusted = 9
            case "中午": adjusted = 12
            case "下午": adjusted = 15
            case "傍晚": adjusted = 18
            case "晚上": adjusted = 20
            default: return nil
            }
        }
        guard (0...23).contains(adjusted), (0...59).contains(minute),
              let day = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now)),
              let value = calendar.date(bySettingHour: adjusted, minute: minute, second: 0, of: day),
              value > now else { return nil }
        return value
    }

    /// 文字里写明了钟点（或多少分钟后），不只是「下午」这样的时段。
    static func hasExplicitTime(_ text: String) -> Bool {
        guard let span = match(timeWords, text)?[0] else { return false }
        return match(clock, span) != nil
    }

    // MARK: 默认类型

    /// 面板上高亮、收下后落库的类型。规则只有存储端 `CaptureKind` 一份，预览和保存结果不会分叉。
    static func effectiveKind(_ draft: InboxDraft) -> InboxKind { CaptureKind.resolve(draft) }
}

/// 改动的说法。认不出的动作原样写出，不给应用按钮。
extension HomeText {
    /// 提醒记录的一行；认不出来的动作不显示。
    static func historyWord(_ change: ReminderChange, dates: HomeDates, dropped: Bool = false) -> String? {
        let at = change.remindAt.map { dates.headline($0) }
        switch change.action {
        case "confirmed": return at.map { "定在 \($0)" }
        case "rescheduled": return at.map { "改到 \($0)" }
        case "cancelled": return dropped ? "取消了这件事" : "取消了提醒"
        default: return nil
        }
    }
}

enum VoiceTodoText {
    static func change(_ proposal: InboxVoiceProposal, dates: HomeDates) -> String {
        let to = proposal.proposedReminderAt.map(dates.headline)
        return switch proposal.action {
        case "select_target": "先选要改哪一件"
        case "reschedule":
            if let to { "提醒改到\(to)" + (proposal.currentReminderAt.map { "（原来\(dates.headline($0))）" } ?? "") }
            else { "改提醒时间，时间要你来定" }
        case "confirm_reminder": to.map { "定在\($0)提醒" } ?? "定一个提醒，时间要你来定"
        case "cancel_reminder": "取消提醒"
        case "append_note": "补一句：\(proposal.note ?? "")"
        case "complete": "标成做完"
        case "pause": "先放一放"
        case "drop": "这件不做了"
        case "reopen": "重新打开这件事"
        default: "这个版本还认不出的改动：\(proposal.action)"
        }
    }

    static func verb(_ action: String) -> String? {
        switch action {
        case "reschedule": "改时间提醒"
        case "confirm_reminder": "定下提醒"
        case "cancel_reminder": "取消提醒"
        case "append_note": "补上"
        case "complete": "标成做完"
        case "pause": "放一放"
        case "drop": "不做了"
        case "reopen": "重新打开"
        default: nil
        }
    }

    static func status(_ taskStatus: String?) -> String? {
        switch taskStatus {
        case "paused": "这件事先放着"
        case "dropped": "这件事不做了"
        default: nil
        }
    }
}
