import Foundation
import os

private let reminderLog = Logger(subsystem: "app.fubiao.ios", category: "reminders")

/// Records the error category only, never record content.
func logReminderFailure(_ stage: String, _ error: any Error) {
    reminderLog.error("\(stage, privacy: .public) failed: \(errorCode(error), privacy: .public)")
}

/// 只有类别和码，不带内容和路径。库的错误给 SQLite 结果码：桥接成 NSError 会丢掉它。
func errorCode(_ error: any Error) -> String {
    if case StoreError.database(let status) = error { return "sqlite \(status)" }
    let value = error as NSError
    return "\(value.domain) \(value.code)"
}

struct ReminderRetry {
    var used = 0
    var task: Task<Void, Never>?
}

extension SQLiteInboxStore {
    func resumeReminders() async throws -> InboxSnapshot {
        // An explicit plan can outlive the process that was about to ask for permission.
        mayRequestPermission = true
        // Returning to the app is a new chance for plans that used up their retries.
        reminderRetries = reminderRetries.filter { $0.value.used < reminderRetryDelays.count }
        return try await reconcileReminders()
    }

    func reconcileReminders() async throws -> InboxSnapshot {
        if reconciliation == nil {
            reconciliation = Task {
                defer { reconciliation = nil }
                while true {
                    let start = generation
                    let wantsPermission = mayRequestPermission
                    mayRequestPermission = false
                    try await reconcileOnce(generation: start, request: wantsPermission)
                    if start == generation && !mayRequestPermission { return }
                }
            }
        }
        try await reconciliation?.value
        return try load()
    }

    private func reconcileOnce(generation start: Int, request: Bool) async throws {
        let active = try records().filter { $0.completedAt == nil && $0.reminderAt != nil }
        let now = now()
        let future = active.filter { $0.reminderAt! > now }.sorted {
            ($0.reminderAt!, $0.id.uuidString) < ($1.reminderAt!, $1.id.uuidString)
        }
        let enabled = try syncMetadata().connection?.enablesReminders != false
        var access: ReminderAccess?
        do { access = try await reminders.access(request: enabled && request && !future.isEmpty) }
        catch { logReminderFailure("access", error) }
        let inventory = await reminders.inventory()
        guard start == generation else {
            mayRequestPermission = mayRequestPermission || request
            return
        }
        func identifier(_ row: StoredItem) -> String {
            notificationPrefix + row.id.uuidString + "." + String(row.planRevision)
        }
        let owned = inventory.pending.filter { $0.hasPrefix(notificationPrefix) }
        let budget = max(0, capacity - inventory.pending.subtracting(owned).count)
        let planned = enabled && access == .allowed ? Array(future.prefix(budget)) : []
        let wanted = Set(planned.map(identifier))
        let keepDelivered = Set(enabled ? active.map(identifier) : [])
        let obsoleteDelivered = inventory.delivered.filter { $0.hasPrefix(notificationPrefix) && !keepDelivered.contains($0) }
        await reminders.remove(pending: owned.subtracting(wanted), delivered: obsoleteDelivered)
        var attempted = Set<String>()
        for row in planned {
            guard start == generation else { return }
            let id = identifier(row)
            if !owned.contains(id), let date = row.reminderAt, date > self.now() {
                attempted.insert(id)
                do { try await reminders.schedule(id: id, at: date) }
                catch { logReminderFailure("schedule", error) }
            }
        }
        let actual = await reminders.inventory().pending
        guard start == generation else { return }
        // A retry ends once its plan is registered, changed, completed, deleted, past or refused.
        let live = Set(enabled && access != .denied ? active.filter { $0.reminderAt! > self.now() }.map(identifier) : [])
        for (id, retry) in reminderRetries where !live.contains(id) || actual.contains(id) {
            retry.task?.cancel()
            reminderRetries[id] = nil
        }
        var states: [UUID: LocalReminderState] = [:]
        for row in active {
            let id = identifier(row)
            if !enabled || row.reminderAt.map({ $0 <= self.now() }) == true { states[row.id] = LocalReminderState.none }
            else if access == .denied { states[row.id] = .denied }
            else if access == .allowed && actual.contains(id) && wanted.contains(id) { states[row.id] = .registered }
            else if access == nil || attempted.contains(id) || reminderRetries[id] != nil {
                states[row.id] = retrying(id) ? .pending : .failed
            } else { states[row.id] = .pending }
        }
        try updateReminderStates(states)
    }

    /// Starts the backoff for a plan that could not be registered. False once the attempts are used up.
    private func retrying(_ id: String) -> Bool {
        if let retry = reminderRetries[id] { return retry.used < reminderRetryDelays.count }
        reminderRetries[id] = ReminderRetry()
        guard !reminderRetryDelays.isEmpty else { return false }
        reminderRetries[id]?.task = Task {
            for delay in reminderRetryDelays {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                reminderRetries[id]?.used += 1
                generation += 1  // a pass already running must look again
                do { _ = try await reconcileReminders() } catch { logReminderFailure("retry", error) }
                NotificationCenter.default.post(name: .inboxReminderStatesChanged, object: nil)
                if reminderRetries[id] == nil { return }
            }
        }
        return true
    }
}
