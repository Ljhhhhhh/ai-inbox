import Foundation

/// 一次要改的几项：编辑页存一次可能动类型、标题、备注和正文。
struct RecordChanges: Equatable {
    var kind: InboxKind?
    var title: String?
    var note: String?
    var text: String?
    var isEmpty: Bool { kind == nil && title == nil && note == nil && text == nil }
}

/// 详情页对一条记录的读和改。存储没给记录接口时这些入口都不出现。
extension HomeModel {
    var records: (any InboxRecords)? { store as? any InboxRecords }

    func detail(_ id: UUID) async -> RecordDetail? {
        guard let records else { return nil }
        return try? await records.detail(id)
    }

    @discardableResult
    func setArchived(_ id: UUID, _ value: Bool) async -> Bool {
        await change(id, .archived(value), done: value ? "归档了，搜索里还能找到" : "移回来了",
                     failure: value ? "没能归档，请再试一次。" : "没能移回来，请再试一次。")
    }

    @discardableResult
    func setBookmarked(_ id: UUID, _ value: Bool) async -> Bool {
        await change(id, .bookmarked(value), done: value ? "加了书签" : "取消了书签", failure: "没能保存书签。")
    }

    @discardableResult
    func setKind(_ id: UUID, _ kind: InboxKind) async -> Bool {
        await change(id, .kind(kind), done: kind == .task ? "改成待办了" : "改成想法了", failure: "没能改类型，请再试一次。")
    }

    @discardableResult
    func drop(_ id: UUID) async -> Bool {
        await change(id, .taskStatus("dropped"), done: "这件事取消了", failure: "没能取消，请再试一次。")
    }

    @discardableResult
    func reopen(_ id: UUID) async -> Bool {
        await change(id, .taskStatus("open"), done: "重新打开了", failure: "没能重新打开，请再试一次。")
    }

    /// 存上了才给回执；撤销走存储给的凭证。
    private func change(_ id: UUID, _ edit: RecordEdit, done: String, failure: String) async -> Bool {
        guard let records else { return false }
        let saved = await write(id, failure: failure, { item, window in
            try await records.edit(item, edit, undoWindow: window)
        }, then: { _, receipt in
            self.show(self.receiptToast(.edited, title: done, receipt: receipt, itemID: id))
        })
        if saved { Task { await reconcile() } }
        return saved
    }

    @discardableResult
    func delete(_ id: UUID, removeExternalCopies: Bool) async -> Bool {
        // 编辑框里没存的字先存下，撤销删除时才找得回来。
        guard let records, await commitEdit(id) else { return false }
        let saved = await write(id, failure: "没能删掉，请再试一次。", { item, window in
            try await records.delete(item, removeExternalCopies: removeExternalCopies, undoWindow: window)
        }, then: { _, receipt in
            self.forgetEdit(id)
            if self.justDone?.id == id { self.clearJustDone() }
            self.show(self.receiptToast(.edited, title: "删掉了", receipt: receipt, itemID: id))
        })
        if saved { Task { await reconcile() } }
        return saved
    }

    /// 已读不算一次修改，没有回执。服务器没给已读状态时什么都不做。
    @discardableResult
    func setRead(_ id: UUID, _ read: Bool, announcing: Bool = true) async -> Bool {
        guard let records, item(id)?.read != nil else { return false }
        do {
            try await records.setRead(id, read)
        } catch {
            if announcing { fail(read ? "没能标为已读。" : "没能标为未读。") }
            return false
        }
        await refreshItems()
        if announcing { announce(read ? "标为已读了" : "标为未读了") }
        return true
    }

    /// 编辑页的「保存修改」。逐项写入，中途失败时前几项已经存下，如实说。
    func save(_ id: UUID, _ changes: RecordChanges) async -> Bool {
        guard let records, !changes.isEmpty else { return false }
        var steps: [@MainActor (InboxItem, TimeInterval) async throws -> InboxReceipt] = []
        // 类型先改：改成待办以后其他字段照旧。
        for edit in [changes.kind.map(RecordEdit.kind), changes.title.map(RecordEdit.title),
                     changes.note.map(RecordEdit.note)].compactMap({ $0 }) {
            steps.append { item, window in try await records.edit(item, edit, undoWindow: window) }
        }
        if let text = changes.text {
            let store = store
            steps.append { item, window in try await store.apply(.edit(item: item, text: text), undoWindow: window) }
        }
        for (index, step) in steps.enumerated() {
            let failure = index == 0 ? "没能保存修改，草稿还在。" : "只存上了一部分，草稿还在，再点一次保存。"
            guard await write(id, failure: failure, step, then: { _, _ in }) else { return false }
        }
        if changes.text != nil { forgetEdit(id) }
        announce("改好了，已存本机")
        Task { await reconcile() }
        return true
    }
}
