import Foundation

/// 账号页的文字和额度换算，和安卓说法一致。不出现任何金额。
enum AccountText {
    struct Quota: Equatable, Identifiable {
        var id: String { label }
        let label: String
        let value: String
        let fraction: Double
        let exhausted: Bool
    }

    struct Alert: Equatable {
        let title: String
        let detail: String
    }

    static func bytes(_ count: Int64) -> String {
        let value = Double(max(0, count))
        func decimal(_ number: Double, _ unit: String) -> String {
            let tenths = Int((number * 10).rounded())
            return tenths % 10 == 0 ? "\(tenths / 10) \(unit)" : "\(tenths / 10).\(tenths % 10) \(unit)"
        }
        if value >= 1_073_741_824 { return decimal(value / 1_073_741_824, "GB") }
        if value >= 1_048_576 { return decimal(value / 1_048_576, "MB") }
        if value >= 1024 { return "\(Int((value / 1024).rounded())) KB" }
        return "\(Int(value)) B"
    }

    private static func quota(_ label: String, _ used: Int64, _ limit: Int64, _ value: String) -> Quota {
        let fraction = limit > 0 ? min(1, max(0, Double(used) / Double(limit))) : used > 0 ? 1 : 0
        return Quota(label: label, value: value, fraction: fraction, exhausted: limit > 0 && used >= limit)
    }

    static func quotas(_ status: AccountStatus) -> [Quota] {
        let used = status.used, limits = status.limits
        return [
            quota("今日模型调用", Int64(used.dailyModelCalls), Int64(limits.dailyModelCalls),
                  "\(used.dailyModelCalls) / \(limits.dailyModelCalls) 次"),
            quota("今日链接解析", Int64(used.dailySocialCalls), Int64(limits.dailySocialCalls),
                  "\(used.dailySocialCalls) / \(limits.dailySocialCalls) 次"),
            quota("本月语音转写", Int64(used.monthlyTranscribeMinutes), Int64(limits.monthlyTranscribeMinutes),
                  "\(used.monthlyTranscribeMinutes) / \(limits.monthlyTranscribeMinutes) 分钟"),
            quota("附件空间", used.storageBytes, limits.storageBytes,
                  "\(bytes(used.storageBytes)) / \(bytes(limits.storageBytes))")
        ]
    }

    static func time(_ date: Date, zone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "zh_CN")
        format.timeZone = zone
        format.dateFormat = "M 月 d 日 HH:mm"
        return format.string(from: date)
    }

    static func alert(_ status: AccountStatus, zone: TimeZone = .current) -> Alert? {
        let daily = status.dailyResetsAt.map { time($0, zone: zone) } ?? "次日 00:00"
        let monthly = status.monthlyResetsAt.map { time($0, zone: zone) } ?? "下月 1 日"
        let carryOn = "收录、全文搜索和提醒照常，恢复后可手动重试。"
        if status.servicePaused {
            return Alert(title: "服务本月暂停智能处理", detail: "\(monthly)恢复。\(carryOn)")
        }
        if status.monthlyAllowanceUsedUp {
            return Alert(title: "本月智能处理额度已用完", detail: "\(monthly)恢复。\(carryOn)")
        }
        let full = quotas(status).map(\.exhausted)
        let lines = [
            ("今日模型调用已用完", "今日模型调用已用完，\(daily)恢复"),
            ("今日链接解析已用完", "今日链接解析已用完，\(daily)恢复"),
            ("本月语音转写已用完", "本月语音转写已用完，\(monthly)恢复"),
            ("附件空间已用完", "附件空间已用完，清理回收站或删掉不需要的附件后可继续上传")
        ]
        let hit = zip(lines, full).filter(\.1).map(\.0)
        guard let first = hit.first else { return nil }
        let suffix = full.prefix(3).contains(true) ? carryOn : "文字和链接照常收录、搜索和提醒。"
        return Alert(title: first.0, detail: hit.map(\.1).joined(separator: "；") + "。" + suffix)
    }

    static func pendingTitle(_ pending: PendingUploads) -> String {
        let count = pending.records + pending.recordings
        return count > 0 ? "还有 \(count) 条没传上去" : "还有没发出去的内容"
    }

    static func pendingDetail(_ pending: PendingUploads) -> String {
        var parts: [String] = []
        if pending.records > 0 { parts.append("\(pending.records) 条记录") }
        if pending.attachments > 0 { parts.append("\(pending.attachments) 个没传完的原件") }
        if pending.recordings > 0 { parts.append("\(pending.recordings) 段还没收进记录的录音或文件") }
        if pending.hasDraft { parts.append("写了一半还没发出去的内容") }  // 草稿，或对话里没发出去的话
        let list = parts.joined(separator: "、")
        let lead = list.isEmpty ? "" : "包含\(list.first?.isNumber == true ? " " : "")\(list)。"
        // 没有要传的记录时，等多久都不会自己传上去。
        let advice = pending.records > 0 ? "建议先传完再退出；如果现在退出，" : "这些不会自己传上去。如果现在退出，"
        let after = pending.records > 0 ? "等你重新登录再继续传。" : "重新登录这个账号后还在。"
        return lead + advice + "它们会留在这个账号的隔离空间里，换别人登录也看不到，" + after
    }

    static func moveTitle(_ content: LocalContent) -> String {
        let count = content.records + content.recordings
        return count > 0 ? "把本机的 \(count) 条放进这个账号吗？" : "把本机的草稿放进这个账号吗？"
    }

    static func moveDetail(_ content: LocalContent) -> String {
        var parts: [String] = []
        if content.records > 0 { parts.append("\(content.records) 条内容") }
        if content.recordings > 0 { parts.append("\(content.recordings) 段还没存成记录的录音") }
        if content.hasDraft { parts.append("一份草稿") }
        return "登录前你在这台手机上留了 \(parts.joined(separator: "、"))。为免误合并别人的记录，不会自动上传。"
    }

    static func keepNote(_ content: LocalContent) -> String {
        let count = content.records + content.recordings
        let what = count > 0 ? "这 \(count) 条" : "这份草稿"
        return "选「先留在本机」时，\(what)只留在未登录的本机空间，不会传给这个账号。"
    }
}
