import Foundation
import XCTest
@testable import Fubiao

enum HomeFixture {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        calendar.locale = Locale(identifier: "zh_CN")
        return calendar
    }()

    /// 2026-12-26 周六 10:00。
    static let now = date(26, 10)

    static func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    static var dates: HomeDates { HomeDates(now: now, calendar: calendar) }

    static func item(_ text: String, kind: InboxKind = .idea, created: Date = now, done: Date? = nil, remind: Date? = nil,
                     state: LocalReminderState = .none) -> InboxItem {
        InboxItem(id: UUID(), createdAt: created, kind: kind, text: text, completedAt: done, reminderAt: remind,
                  reminderState: state, revision: 1)
    }
}

/// 只在测试里用的内存存储：记下调用顺序，可以让某一步失败。
actor MemoryInboxStore: InboxStore {
    enum Failure: Error { case refused }

    private(set) var snapshot = InboxSnapshot()
    private(set) var savedDrafts: [InboxDraft] = []
    private(set) var captureIDs: [UUID] = []
    private(set) var undoWindows: [TimeInterval] = []
    /// 回执里的撤销期按这个值缩短，测过期不用真的等。
    private var lifetime: TimeInterval?
    private var failingApplies = 0
    private var beforeReconcile: (@Sendable () async -> Void)?
    private var undos: [UUID: InboxSnapshot] = [:]
    private var voiceUndos: [UUID: InboxDraft] = [:]
    private(set) var captured: [InboxDraft] = []
    func setReflection(_ choice: CaptureReflection, on id: UUID) -> InboxSnapshot {
        if let index = snapshot.items.firstIndex(where: { $0.id == id }) { snapshot.items[index].reflection = choice }
        return snapshot
    }

    init(items: [InboxItem] = []) {
        snapshot.items = items
    }

    func failNextApply() { failingApplies += 1 }
    func holdReconcile(_ wait: @escaping @Sendable () async -> Void) { beforeReconcile = wait }
    func expireUndoAfter(_ seconds: TimeInterval) { lifetime = seconds }

    func apply(_ change: InboxChange, undoWindow: TimeInterval) async throws -> InboxReceipt {
        undoWindows.append(undoWindow)
        var receipt = try await apply(change)
        receipt.undoUntil = Date().addingTimeInterval(lifetime ?? undoWindow)
        return receipt
    }

    func load() async throws -> InboxSnapshot { snapshot }

    func saveDraft(_ draft: InboxDraft) async throws {
        savedDrafts.append(draft)
        snapshot.draft = draft
    }

    func apply(_ change: InboxChange) async throws -> InboxReceipt {
        if case .capture(let id, _) = change { captureIDs.append(id) }
        if failingApplies > 0 {
            failingApplies -= 1
            throw Failure.refused
        }
        let before = snapshot
        switch change {
        case .capture(let id, let draft):
            captured.append(draft)
            snapshot.items.append(InboxItem(id: id, createdAt: HomeFixture.now, kind: HomeText.effectiveKind(draft),
                                            text: draft.text, completedAt: nil, reminderAt: draft.reminderAt,
                                            reminderState: draft.reminderAt == nil ? .none : .pending, revision: 1,
                                            attachments: draft.attachments, reflection: draft.reflection))
            // 同真存储：只清掉交上来的那份草稿，语音收下不动写到一半的字。
            if snapshot.draft == draft || snapshot.draft == InboxDraft() { snapshot.draft = InboxDraft() }
        case .edit(let item, let text):
            try update(item.id) { $0.copy(text: text) }
        case .complete(let item):
            try update(item.id) { $0.copy(completedAt: .some(HomeFixture.now), reminderAt: .some(nil)) }
        case .reschedule(let item, let date):
            try update(item.id) { $0.copy(reminderAt: .some(date)) }
        }
        let token = UUID()
        undos[token] = before
        if case .capture(_, let draft) = change { voiceUndos[token] = draft.text.isEmpty && !draft.attachments.isEmpty ? draft : nil }
        return InboxReceipt(snapshot: snapshot, undoID: token)
    }

    private func update(_ id: UUID, _ change: (InboxItem) -> InboxItem) throws {
        guard let index = snapshot.items.firstIndex(where: { $0.id == id }) else { throw Failure.refused }
        snapshot.items[index] = change(snapshot.items[index])
    }

    func undo(_ id: UUID) async throws -> InboxSnapshot {
        guard let before = undos.removeValue(forKey: id) else { throw Failure.refused }
        let current = snapshot.draft
        snapshot = before
        if let voice = voiceUndos.removeValue(forKey: id) {
            // 同真存储：草稿里已有新内容时把录音并进去，空草稿就还原成这段录音。
            var draft = current
            if draft == InboxDraft() { draft = voice } else { draft.attachments += voice.attachments }
            snapshot.draft = draft
        }
        return snapshot
    }

    /// 返回的是进来时的快照，模拟迟到的核对结果：调用方不能拿它覆盖后来写的内容。
    func reconcileReminders() async throws -> InboxSnapshot {
        let stale = snapshot
        await beforeReconcile?()
        return stale
    }
}

/// 假的录音和原件存取：录到的东西只在内存里。
actor FakeMedia: InboxCaptureMedia {
    struct Refused: LocalizedError {
        var errorDescription: String? { "录音太短，没有存下。" }
    }
    struct Expired: LocalizedError {
        var errorDescription: String? { "提示已经过期。" }
    }

    let store: MemoryInboxStore
    private(set) var active: UUID?
    private(set) var finished: [(id: UUID, reflection: CaptureReflection)] = []
    private(set) var cancelled: [UUID] = []
    private(set) var discarded: [UUID] = []
    private var interrupted = false
    private var tooShort = false
    private var expired = false
    private var startGate: (@Sendable () async -> Void)?
    var recoverable: [CaptureRecovery] = []

    init(store: MemoryInboxStore) { self.store = store }

    static func attachment(_ name: String = "voice.m4a", kind: InboxAttachmentKind = .audio, id: UUID = UUID(),
                           milliseconds: Int? = 12_000) -> InboxAttachment {
        InboxAttachment(id: id, kind: kind, filename: name, mimeType: kind == .audio ? "audio/mp4" : "application/pdf",
                        byteCount: 10, sha256: "0", durationMilliseconds: kind == .audio ? milliseconds : nil)
    }

    func interrupt() { interrupted = true }
    func failShort() { tooShort = true }
    func expireChoice() { expired = true }
    func holdStart(_ wait: @escaping @Sendable () async -> Void) { startGate = wait }
    func leave(_ value: [CaptureRecovery]) { recoverable = value }

    func importFile(_ url: URL, id: UUID, kind: InboxAttachmentKind, filename: String?,
                    mimeType: String?) async throws -> InboxAttachment {
        Self.attachment(filename ?? url.lastPathComponent, kind: kind, id: id)
    }

    func recoverableMedia() async throws -> [CaptureRecovery] { recoverable }

    func discardMedia(_ id: UUID) async throws {
        discarded.append(id)
        recoverable.removeAll { $0.id == id }
    }

    func localFile(for attachment: InboxAttachment) async throws -> URL { URL(fileURLWithPath: "/dev/null") }

    func startRecording() async throws -> UUID {
        await startGate?()
        let id = UUID()
        active = id
        return id
    }

    func currentRecording() async -> InboxRecording? {
        guard let active, !interrupted else { return nil }
        return InboxRecording(id: active, elapsed: 3, level: 0.25)
    }

    func finishRecording(_ id: UUID, reflection: CaptureReflection) async throws -> InboxAttachment {
        active = nil
        if tooShort { throw Refused() }
        finished.append((id, reflection))
        return Self.attachment(id: id)
    }

    func cancelRecording(_ id: UUID) async throws {
        active = nil
        cancelled.append(id)
    }

    func setReflection(on itemID: UUID, to choice: CaptureReflection) async throws -> InboxSnapshot {
        if expired { throw Expired() }
        return await store.setReflection(choice, on: itemID)
    }
}

private extension InboxItem {
    /// 改过的副本，版本号加一。
    func copy(text: String? = nil, completedAt: Date?? = nil, reminderAt: Date?? = nil) -> InboxItem {
        InboxItem(id: id, createdAt: createdAt, kind: kind, text: text ?? self.text,
                  completedAt: completedAt ?? self.completedAt, reminderAt: reminderAt ?? self.reminderAt,
                  reminderState: reminderState, revision: revision + 1)
    }
}
