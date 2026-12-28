import Foundation

/// 按记录编号放在 `local` 里的草稿：记录删掉以后这些字没处可看，删定了就清掉。
///
/// 删没删定由资料库说了算。撤销期内、冲突没选完、删除还没被服务器接受、移进账号、并进别条，都不会给到这里。
enum DeletedDrafts {
    /// 记录另建了一条接替它：没写完的字和读到哪搬过去，新编号下已有的不覆盖。
    /// 知识库草稿对着服务器上旧记录的预览，不搬。
    static func carry(_ old: UUID, to new: UUID, in defaults: UserDefaults) {
        for (prefix, suffix) in [("edit.draft.", ""), ("manual.draft.", ""), ("manual.draft.", ".partial"),
                                 ("read.position.", "")] {
            let key = prefix + new.uuidString + suffix
            guard defaults.object(forKey: key) == nil,
                  let value = defaults.object(forKey: prefix + old.uuidString + suffix) else { continue }
            defaults.set(value, forKey: key)
        }
    }

    /// 编辑、补正文、读到哪、放进知识库。`curate.q.<问题>` 按问题存，不在内。
    static func clear(_ id: UUID, in defaults: UserDefaults) {
        let id = id.uuidString
        let exact: Set = ["edit.draft.\(id)", "manual.draft.\(id)", "manual.draft.\(id).partial",
                          "read.position.\(id)", "curate.\(id)"]
        for key in defaults.dictionaryRepresentation().keys where exact.contains(key) || key.hasPrefix("curate.\(id).") {
            defaults.removeObject(forKey: key)
        }
    }
}

extension HomeModel {
    /// 先搬、清偏好设置再销记号，中途被结束下次重做一遍结果一样。库读不了就不动。
    func sweepDeletedDrafts() async {
        guard let records, let deletions = try? await records.clearableDeletions() else { return }
        for deletion in deletions {
            if let new = deletion.movedTo { DeletedDrafts.carry(deletion.id, to: new, in: local) }
            DeletedDrafts.clear(deletion.id, in: local)
            try? await records.settleDeletion(deletion.id)
        }
    }
}
