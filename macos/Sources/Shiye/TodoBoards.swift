#if DEBUG
import AppKit
import SwiftUI

/// `SHIYE_BOARD=todo-<名字>`：待办头的各种情况、选时间和说一句。只在隔离样例里写入。
extension Store {
    static let todoBoards = ["today", "later", "nodate", "overdue", "proposed", "proposed-expired", "ambiguous", "done",
                             "offline", "conflict", "savefail", "registering", "denied", "failed",
                             "picker-day", "picker-dusk", "picker-night", "picker-capture", "picker-capture-six", "picker-sheet-six",
                             "voice-bar", "voice-waiting",
                             "voice-reschedule", "voice-choose", "voice-changed", "voice-complete", "voice-idea"]

    /// 返回非 nil 时换掉整个窗口内容（选时间和说一句的样子不在主窗口里）。
    func showTodoBoard(_ name: String) -> NSView? {
        guard fixture else { return nil }
        let now = Date()
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: now)
        // 今天还没到的提醒：离现在两小时，但不跨到明天
        let soon = ReminderPick.minute(min(now.addingTimeInterval(2 * 3600 + 14 * 60),
                                           calendar.date(bySettingHour: 23, minute: 59, second: 0, of: start) ?? now))
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.date(bySettingHour: 15, minute: 0, second: 0, of: start) ?? now) ?? now

        if name.hasPrefix("picker-capture") || name == "picker-sheet-six" {
            let calendar = TodoTime.calendar(TimeZone.current.identifier)
            let current = ReminderPick.monthStart(now, calendar: calendar)
            let nextSix = (0..<12).compactMap { calendar.date(byAdding: .month, value: $0, to: current) }
                .first { ReminderPick.weeks(month: $0, calendar: calendar).count == 6 } ?? tomorrow
            let lastDay = calendar.range(of: .day, in: .month, for: nextSix)?.count ?? 1
            let last = calendar.date(byAdding: .day, value: lastDay - 1, to: nextSix) ?? tomorrow
            let selected = name == "picker-capture" ? tomorrow : (calendar.date(byAdding: .hour, value: 15, to: last) ?? last)
            if name == "picker-sheet-six" {
                return NSHostingView(rootView: ZStack {
                    Palette.field
                    ReminderPickerSheet(title: "给王老师回电话", existing: selected, confirm: { _ in })
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                })
            }
            // 和随手记里的用法一样：窄浮层、可以不提醒
            return NSHostingView(rootView: ReminderDial(value: selected, fromText: true, now: now, calendar: calendar,
                                                        compact: true, set: { _ in }, clear: {})
                .capturePopover()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.field))
        }
        if name.hasPrefix("picker-") {
            let hour = name == "picker-day" ? 16 : name == "picker-dusk" ? 18 : 21
            let minute = name == "picker-night" ? 0 : name == "picker-dusk" ? 15 : 30
            let value = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: tomorrow) ?? tomorrow
            return NSHostingView(rootView: ZStack {
                Palette.field
                ReminderPickerSheet(title: "给王老师回电话", existing: value, confirm: { _ in })
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            })
        }
        if name == "voice-bar" {
            return NSHostingView(rootView: VStack(alignment: .leading, spacing: 18) {
                VoiceBar(phase: .rest)
                VoiceBar(phase: .recording, seconds: 4,
                         levels: (0..<24).map { abs(sin(Double($0) * 1.7) * cos(Double($0) * 0.6)) })
                VoiceBar(phase: .failed("没存好，录音还留着"))
                VoiceBar(phase: .waiting("听到了，正在对时间"))
                VoiceBar(phase: .waiting("录音已存本机，连上服务器后再对时间"))
            }
            .frame(width: 520)
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.paper)
            .foregroundStyle(Palette.ink))
        }

        func task(_ title: String, _ reminder: Reminder, _ text: String? = nil) -> Entry {
            var entry = Entry(kind: .task, title: title, originalText: text ?? title)
            entry.reminder = reminder
            entry.createdAt = now.addingTimeInterval(-3600)
            entry.version = 1
            return entry
        }
        var reminder = Reminder(status: .scheduled, date: soon, history: ["12 月 26 日 09:18 · 确认 " + displayDate(soon)])
        var main = task("给王老师回电话", reminder, "给王老师回电话，聊一下下周家长会的时间")
        let other = task("取干洗的衬衫", Reminder(status: .scheduled, date: ReminderPick.minute(soon.addingTimeInterval(600))))
        var extra: [Entry] = []
        var paired = false
        var setup: String?

        switch name {
        case "later":
            reminder.date = tomorrow
        case "nodate":
            main.title = "把护照照片洗出来"
            main.originalText = main.title
            reminder = Reminder()
        case "overdue":
            reminder.date = ReminderPick.minute(now.addingTimeInterval(-20 * 60))
        case "proposed":
            main.title = "下班前把合同发给小陈"
            reminder.status = .proposed
        case "proposed-expired":
            reminder.status = .proposed
            reminder.date = ReminderPick.minute(now.addingTimeInterval(-3600))
        case "ambiguous":
            main.title = "去物业拿门禁卡"
            main.originalText = "明天下午去物业拿门禁卡"
            reminder = Reminder(ambiguousSource: "下午", ambiguousTimes: ["14:00", "15:30", "17:00"])
        case "done":
            reminder.status = .completed
        case "offline":
            paired = true
        case "registering":
            paired = true
        case "denied":
            paired = true
            setup = "permission_denied"
        case "failed":
            paired = true
            setup = "failed"
        default:
            break
        }
        reminder.setupState = setup
        main.reminder = reminder

        if name.hasPrefix("voice-") {
            var source = Entry(kind: name == "voice-idea" ? .idea : .note, title: "语音记录", originalText: "改到明天下午三点",
                               source: .voice)
            source.captureContextItemId = main.id
            source.audioId = UUID()
            source.createdAt = now
            source.version = 1
            if name == "voice-waiting" {
                source.serverTranscription = ServerTranscription(state: "pending", text: nil, provider: nil, error: nil)
            } else {
                var proposal = VoiceProposal(
                    id: UUID(), sourceItemId: source.id, sourceRevision: 1,
                    action: name == "voice-complete" ? "complete" : "reschedule", status: "pending",
                    targetItemId: main.id, excerpt: "改到明天下午三点",
                    beforeState: VoiceProposalState(remindAt: soon), afterState: VoiceProposalState(remindAt: tomorrow),
                    targetVersion: 1)
                if name == "voice-choose" {
                    proposal.targetItemId = nil
                    proposal.candidateTargets = [
                        VoiceCandidateTarget(itemId: main.id, title: main.title, version: 1, reminderVersion: 1,
                                             reminderAt: soon, status: "open"),
                        VoiceCandidateTarget(itemId: other.id, title: "给王阿姨回个电话", version: 1, reminderVersion: 0,
                                             status: "open"),
                    ]
                }
                if name == "voice-changed" { proposal.reason = "另一台设备刚改过这条待办。" }
                if name == "voice-complete" { main.title = "取干洗的衬衫"; proposal.excerpt = "衬衫拿回来了" }
                source.voiceProposals = [proposal]
            }
            extra = [source]
        }

        transaction { db in
            db.entries = [main, other] + extra
            db.intents = []
            db.failedIntents = []
            db.conflicts = [:]
            db.settings.onboarding = nil
            db.settings.serverId = paired ? "fixture" : nil
            db.settings.isPrimary = true
            if name == "offline" {
                var before = main
                before.reminder?.date = ReminderPick.minute(soon.addingTimeInterval(-3600))
                db.intents = [Intent(action: .upsert, entryId: main.id, entry: main, previous: before)]
            }
            if name == "conflict" {
                var server = main
                server.title = "给王老师回电话，改到下周"
                server.originalText = server.title
                server.version = 3
                db.remoteEntries = [server]
                db.entries = [server, other]
                db.conflicts[main.id.wire] = main
                db.conflictPatches = [main.id.wire: WireRequest(method: "PATCH", path: "/items/\(main.id.wire)",
                    body: Data(#"{"title":"给王老师回电话","base_version":1}"#.utf8))]
            }
        }
        if name == "savefail" { saveFailure = "保存失败。磁盘空间不足。" }
        open(extra.first?.id ?? main.id)
        return nil
    }
}
#endif
