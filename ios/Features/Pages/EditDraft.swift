import Foundation

/// 编辑页的草稿：只记改过的字段和改之前的样子，退出或应用被系统结束后还在。
struct EditDraft: Codable, Equatable {
    enum Field: String, Codable, CaseIterable {
        case title, body, note, kind

        var label: String {
            switch self {
            case .title: "标题"
            case .body: "记录文字"
            case .note: "备注"
            case .kind: "类型"
            }
        }
    }

    enum Problem: LocalizedError, Equatable {
        case emptyTitle, longTitle, longText, nul, emptyBody

        var errorDescription: String? {
            switch self {
            case .emptyTitle: "标题不能留空。"
            case .longTitle: "标题最多 500 字。"
            case .longText: "记录文字和备注各最多 20 万字。"
            case .nul: "文字含有空字符，请改好再存。"
            case .emptyBody: "正文不能为空。"
            }
        }
    }

    private(set) var values: [Field: String] = [:]
    private var base: [Field: String] = [:]

    static func current(_ field: Field, of item: InboxItem) -> String {
        switch field {
        case .title: item.title ?? ""
        case .body: item.text
        case .note: item.shareNote ?? ""
        case .kind: item.kind.rawValue
        }
    }

    func value(_ field: Field, of item: InboxItem) -> String { values[field] ?? Self.current(field, of: item) }

    mutating func set(_ field: Field, _ value: String, of item: InboxItem) {
        if base[field] == nil { base[field] = Self.current(field, of: item) }
        values[field] = value
    }

    /// 和开始改时不一样的字段。
    var changed: [Field] { Field.allCases.filter { field in values[field].map { $0 != base[field] } ?? false } }

    /// 改到一半，别处把同一个字段改成了别的样子。
    func conflicts(with item: InboxItem) -> [Field] {
        changed.filter { field in
            let now = Self.current(field, of: item)
            return now != base[field] && now != values[field]
        }
    }

    /// 要写进存储的部分；已经是现在这个样子的不再写。
    func changes(to item: InboxItem) throws -> RecordChanges {
        var result = RecordChanges()
        for field in changed {
            guard var value = values[field] else { continue }
            if value.contains("\0") { throw Problem.nul }
            if field == .title { value = value.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard value != Self.current(field, of: item) else { continue }
            switch field {
            case .title:
                if value.isEmpty { throw Problem.emptyTitle }
                if value.unicodeScalars.count > 500 { throw Problem.longTitle }
                result.title = value
            case .body:
                if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && item.attachments.isEmpty {
                    throw Problem.emptyBody
                }
                if value.unicodeScalars.count > 200_000 { throw Problem.longText }
                result.text = value
            case .note:
                if value.unicodeScalars.count > 200_000 { throw Problem.longText }
                result.note = value
            case .kind:
                result.kind = InboxKind(rawValue: value)
            }
        }
        return result
    }

    private static func key(_ id: UUID) -> String { "edit.draft.\(id.uuidString)" }

    static func load(_ id: UUID, from defaults: UserDefaults) -> EditDraft {
        defaults.data(forKey: key(id)).flatMap { try? JSONDecoder().decode(EditDraft.self, from: $0) } ?? EditDraft()
    }

    func store(_ id: UUID, in defaults: UserDefaults) {
        if changed.isEmpty {
            defaults.removeObject(forKey: Self.key(id))
        } else if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.key(id))
        }
    }

    static func clear(_ id: UUID, in defaults: UserDefaults) { defaults.removeObject(forKey: key(id)) }
}
