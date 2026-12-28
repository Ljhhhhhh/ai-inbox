import Foundation

/// 一次写进本机的提醒改动，撤销时用。
struct ReminderReceipt: Equatable, Identifiable {
    let id = UUID()
    let entryId: UUID
    let before: Entry
    let after: Reminder
    /// 这次改动排进待传队列的请求。
    let intents: [UUID]
    let day: Date
    var completed: Bool { after.status == .completed }

    func message(now: Date = Date()) -> String {
        switch after.status {
        case .completed: "做完了一条"
        case .scheduled: "改到" + (after.date.map { QuickTime.phrase($0, now: now) } ?? "")
        default: before.reminder?.status == .scheduled ? "取消了提醒" : "不提醒了"
        }
    }
}

extension Store {
    /// 改提醒。写进本机成功才有回执；没写成时什么都不变，原因在 `notice`。
    @discardableResult
    func changeReminder(_ entry: Entry, _ status: Reminder.Status, date: Date? = nil, now: Date = Date()) -> ReminderReceipt? {
        guard let before = entries.first(where: { $0.id == entry.id }) else { return nil }
        let known = Set(library.intents.map(\.id))
        setReminder(before, status: status, date: date)
        guard let after = entries.first(where: { $0.id == entry.id })?.reminder, after != before.reminder else { return nil }
        let receipt = ReminderReceipt(entryId: before.id, before: before, after: after,
                                      intents: library.intents.map(\.id).filter { !known.contains($0) }, day: now)
        reminderReceipt = receipt
        let group = TodoGroup.of(before, now: now)
        if status == .completed, group == .overdue || group == .today { finishedReceipt = receipt }
        return receipt
    }

    /// 撤销一次提醒改动。请求还没发出就整个拿掉，原样还原；已经发出就按契约补发。
    @discardableResult
    func undoReminder(_ receipt: ReminderReceipt) -> Bool {
        guard let current = entries.first(where: { $0.id == receipt.entryId }), let reminder = current.reminder else { return false }
        let replaced = reminderReceipt.map { $0.entryId == receipt.entryId && $0.id != receipt.id } ?? false
        let lastMine = library.intents.lastIndex { receipt.intents.contains($0.id) }
        let laterChange = lastMine.map { index in
            library.intents.dropFirst(index + 1).contains { $0.entryId == receipt.entryId && Self.reminderChange($0) }
        } ?? false
        let unchanged = !replaced && !laterChange && reminder.status == receipt.after.status && reminder.date == receipt.after.date
        guard unchanged else {
            notice = "这条待办后来又改过了，没有撤销。"
            return false
        }
        let mine = library.intents.filter { receipt.intents.contains($0.id) }
        let unsent = !syncing && mine.count == receipt.intents.count
            && mine.contains { $0.wire == nil && $0.previous != nil }
        let done: Bool
        if unsent {
            done = transaction { db in
                guard let row = db.entries.firstIndex(where: { $0.id == receipt.entryId }) else { return }
                db.intents.removeAll { receipt.intents.contains($0.id) }
                db.entries[row].reminder = receipt.before.reminder
                db.entries[row].autoKind = receipt.before.autoKind
                db.entries[row].dismissedProposal = receipt.before.dismissedProposal
            }
        } else {
            done = sendBack(receipt, current: current)
        }
        guard done else { return false }
        if reminderReceipt?.id == receipt.id { reminderReceipt = nil }
        if finishedReceipt?.entryId == receipt.entryId { finishedReceipt = nil }
        Task { await refreshNotifications() }
        return true
    }

    private func sendBack(_ receipt: ReminderReceipt, current: Entry) -> Bool {
        let old = receipt.before.reminder
        if receipt.completed {
            reopen(current)
            guard let opened = entries.first(where: { $0.id == current.id }), !Self.isClosed(opened) else { return false }
            // 「按这个时间提醒？」在服务端还留着候选，本机改回去就行
            if let old, old.status == .proposed {
                return transaction { db in
                    guard let row = db.entries.firstIndex(where: { $0.id == opened.id }) else { return }
                    db.entries[row].reminder = old
                    db.entries[row].reminder?.id = opened.reminder?.id
                    db.entries[row].reminder?.version = opened.reminder?.version
                }
            }
            guard old?.status == .scheduled, old?.date != nil else { return true }
            // 提醒版本号留空：重新打开的回执带回现值后再发。
            var previous = opened
            previous.reminder?.version = nil
            var restored = opened
            restored.reminder = old
            restored.reminder?.version = nil
            return transaction { db in
                guard let row = db.entries.firstIndex(where: { $0.id == restored.id }) else { return }
                db.entries[row] = restored
                db.intents.append(Intent(action: .upsert, entryId: restored.id, entry: restored, previous: previous))
            }
        }
        if old?.status == .scheduled {
            var restored = current
            restored.reminder = old
            restored.reminder?.id = current.reminder?.id
            restored.reminder?.version = current.reminder?.version
            return put(restored)
        }
        // 原来没有提醒：取消刚设的。服务端不能把它还原成「建议时间」。
        setReminder(current, status: .undated)
        return entries.first { $0.id == current.id }?.reminder?.status == .undated
    }

    /// 本机改了时间但别的设备还不知道时，要照实说旧提醒可能会响。
    func remindersMayStillRing(_ id: UUID) -> Bool {
        everPaired && (api == nil || syncStatus != nil)
            && library.intents.contains { $0.entryId == id && $0.action == .upsert }
    }

    func reminderPresentation(_ entry: Entry, now: Date) -> ReminderPresentation {
        let paired = everPaired
        let local = Self.notificationKey(entry).flatMap { library.notifiedPlans[$0] }
        let waiting = library.intents.filter { $0.entryId == entry.id && Self.reminderChange($0) }
        let old = waiting.first?.previous?.reminder
        var card = ReminderPresentation.make(
            reminder: entry.reminder, fallbackTimezone: entry.timezone, paired: paired,
            pendingSync: paired && !waiting.isEmpty,
            setupState: paired ? entry.reminder?.setupState : local,
            thisDeviceReminds: !paired || library.settings.isPrimary == true,
            oldDate: old?.status == .scheduled ? old?.date : nil, taskStatus: entry.taskStatus, now: now)
        if library.conflicts[entry.id.wire] != nil {
            card.status = isRecordConflict(entry.id) ? "两台设备都改过" : "提醒有冲突"
            card.tone = .rust
            card.icon = .merge
            card.relative = "在下面核对后再决定"
        }
        // 写盘失败时界面停在原来的时间上，要说清没改成
        if saveFailure != nil || storageError != nil {
            card.status = "没存进本机"
            card.tone = .rust
            card.icon = .warn
            card.relative = "本机暂时存不进去，时间没改"
        }
        return card
    }
}
