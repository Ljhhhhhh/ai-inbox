import SwiftUI

/// 服务器从话里听出来的时间，和后来的录音要对已有待办做的改动。用户点了才算数。
struct VoiceTodoSection: View {
    let model: HomeModel
    let item: InboxItem
    var sync: SyncModel?
    /// 正在给哪一条挑时间。
    @State private var timing: InboxVoiceProposal?
    /// 只说这一页上刚做的选择哪里没成，写在点过的那一块里。
    @State private var problem: (id: UUID, text: String)?

    private var idle: Bool { sync?.work == nil && !item.actionQueued }
    private var offline: Bool { sync?.status?.block == .offline }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if item.actionQueued {
                Text(offline ? "你的选择在本机排队，连上网再发出。别的设备上原来的提醒仍可能响。" : "你的选择在等服务器确认。")
                    .tideFont(13).foregroundStyle(Tide.sub)
            }
            if let notice = item.actionNotice {
                Text(notice).tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
            }
            if let status = VoiceTodoText.status(item.taskStatus) {
                Text(status).tideFont(13.5, .semibold).foregroundStyle(Tide.sub)
            }
            if let note = item.deadlineNote, !note.isEmpty {
                Text("说过的期限：\(note)。没有定提醒。").tideFont(13.5).foregroundStyle(Tide.body)
            }
            if item.transcript?.state == .failed && sync?.paired == true {
                TidePill(title: "重试转写", primary: false, enabled: idle) {
                    choose(item.id) { try await $0.retryTranscription(itemID: item.id) }
                }
                .accessibilityIdentifier("detail.retranscribe")
                failure(item.id)
            }
            if let suggestion = item.reminderSuggestion, item.completedAt == nil, item.reminderAt == nil, !item.setAside {
                suggested(suggestion)
            }
            ForEach(item.proposals) { card($0) }
            if !item.supplements.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("后来补充").tideFont(12.5, .semibold).foregroundStyle(Tide.teal)
                    ForEach(Array(item.supplements.enumerated()), id: \.offset) { _, text in
                        Text(text).tideFont(15).foregroundStyle(Tide.body).textSelection(.enabled)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Tide.mint, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(item: $timing) { proposal in
            ProposalTimeSheet(initial: proposal.proposedReminderAt) { date in
                timing = nil
                if let date { apply(proposal, at: date) }
            }
        }
    }

    private func suggested(_ suggestion: InboxReminderSuggestion) -> some View {
        let passed = suggestion.remindAt <= model.dates.now
        return box {
            Text("听到一个时间：\(model.dates.headline(suggestion.remindAt))").tideFont(15, .semibold).foregroundStyle(Tide.ink)
            Text("原话「\(suggestion.sourceText)」。\(suggestion.explanation)").tideFont(13.5).foregroundStyle(Tide.sub)
            if passed { Text("这个时间已经过了，需要的话另选一个。").tideFont(13.5).foregroundStyle(Tide.rust) }
            HStack(spacing: 8) {
                if !passed && item.kind == .task {
                    TidePill(title: "定下提醒", enabled: idle && !model.busy.contains(item.id)) {
                        Task { await model.reschedule(item.id, to: suggestion.remindAt) }
                    }
                    .accessibilityIdentifier("suggestion.confirm")
                }
                if sync != nil {
                    TidePill(title: "不用提醒", primary: false, enabled: idle) {
                        choose(item.id) { try await $0.dismissReminderSuggestion(itemID: item.id) }
                    }
                    .accessibilityIdentifier("suggestion.dismiss")
                }
            }
            failure(item.id)
        }
    }

    private func card(_ proposal: InboxVoiceProposal) -> some View {
        let needsTarget = proposal.targetID == nil
        let target = proposal.targets.first { $0.id == proposal.targetID }
        let usable = idle && !proposal.pending && sync != nil
        return box {
            Text("你说：「\(proposal.excerpt)」").tideFont(14).foregroundStyle(Tide.body)
            Text(VoiceTodoText.change(proposal, dates: model.dates)).tideFont(15, .semibold).foregroundStyle(Tide.ink)
            if let target { Text("对象：\(target.title)").tideFont(13.5).foregroundStyle(Tide.sub) }
            if let reason = proposal.reason, !reason.isEmpty { Text(reason).tideFont(13.5).foregroundStyle(Tide.sub) }
            if needsTarget {
                Text("要改哪一件？").tideFont(13.5, .semibold).foregroundStyle(Tide.ink)
                ForEach(proposal.targets) { choice in
                    TidePill(title: choice.reminderAt.map { "\(choice.title)（\(model.dates.headline($0))）" } ?? choice.title,
                             primary: false, enabled: usable, fullWidth: true) {
                        choose(proposal.id) { try await $0.selectVoiceTarget(proposal, target: choice.id) }
                    }
                    .accessibilityIdentifier("proposal.target")
                }
            }
            HStack(spacing: 8) {
                if !needsTarget, let verb = VoiceTodoText.verb(proposal.action) {
                    let expired = proposal.proposedReminderAt.map { $0 <= model.dates.now } == true
                    TidePill(title: proposal.needsTimeInput || expired ? "选时间" : verb, enabled: usable) {
                        if proposal.needsTimeInput || expired { timing = proposal } else { apply(proposal, at: nil) }
                    }
                    .accessibilityIdentifier("proposal.apply")
                    if proposal.proposedReminderAt != nil && !proposal.needsTimeInput && !expired {
                        TidePill(title: "改时间", primary: false, enabled: usable) { timing = proposal }
                    }
                }
                TidePill(title: "不改", primary: false, enabled: usable) {
                    choose(proposal.id) { try await $0.rejectVoiceProposal(proposal) }
                }
                .accessibilityIdentifier("proposal.reject")
            }
            if proposal.pending { Text("已经选过，等服务器确认。").tideFont(13).foregroundStyle(Tide.sub) }
            failure(proposal.id)
        }
    }

    private func apply(_ proposal: InboxVoiceProposal, at date: Date?) {
        choose(proposal.id) { try await $0.applyVoiceProposal(proposal, remindAt: date) }
    }

    private func choose(_ id: UUID, _ action: @escaping (any PairingSync) async throws -> Void) {
        guard let sync else { return }
        problem = nil
        Task {
            if !(await sync.act(action)), let text = sync.problem { problem = (id, text) }
        }
    }

    @ViewBuilder private func failure(_ id: UUID) -> some View {
        if let problem, problem.id == id {
            Text(problem.text).tideFont(13.5, .semibold).foregroundStyle(Tide.rust)
        }
    }

    private func box(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Tide.raised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Tide.stroke, lineWidth: 1))
    }
}

private struct ProposalTimeSheet: View {
    let done: (Date?) -> Void
    @State private var date: Date

    init(initial: Date?, done: @escaping (Date?) -> Void) {
        self.done = done
        let fallback = Date().addingTimeInterval(3600)
        _date = State(initialValue: max(initial ?? fallback, Date().addingTimeInterval(60)))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                DatePicker("提醒时间", selection: $date, in: Date()...)
                    .datePickerStyle(.graphical)
                    .tint(Tide.teal)
                    .environment(\.locale, Locale(identifier: "zh_CN"))
                TidePill(title: "就这个时间", fullWidth: true) { done(date) }
                    .accessibilityIdentifier("proposal.time.confirm")
                TidePill(title: "先不定", primary: false, fullWidth: true) { done(nil) }
            }
            .padding(Tide.pageMargin)
        }
        .background(Tide.raised.ignoresSafeArea())
        .presentationDetents([.large])
    }
}
