import Foundation

/// 本机空间的目录和指针。默认空间就是原来的库目录，不搬家；每个账号在 `accounts/<uuid>/` 里，
/// 库、附件、草稿、待传、游标和缓存都在各自目录内。目录名只来自解析过的 UUID。
struct AccountSpaceFiles: Sendable {
    let root: URL

    struct Pointer: Codable, Equatable {
        var current = AccountSpaceID.standard
        var removing: [UUID] = []  // 账号目录还没删干净的，下次启动接着删
        var moving: UUID? = nil    // 默认空间内容正在移入的账号
    }

    struct Profile: Codable, Equatable {
        let accountID: UUID
        var email: String?
        var server: URL
        var serverID: UUID
        var deviceID: UUID
        var postponedMove: Bool? = nil
    }

    private var pointerFile: URL { root.appendingPathComponent("space.json") }
    private var accounts: URL { root.appendingPathComponent("accounts", isDirectory: true) }
    private var trash: URL { root.appendingPathComponent("trash", isDirectory: true) }

    func directory(_ space: AccountSpaceID) -> URL {
        switch space {
        case .standard: return root
        case .account: return accounts.appendingPathComponent(space.key, isDirectory: true)
        }
    }

    func database(_ space: AccountSpaceID) -> URL { directory(space).appendingPathComponent("inbox.sqlite3") }

    func prepare(_ space: AccountSpaceID) throws {
        try FileManager.default.createDirectory(at: directory(space), withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    }

    /// 读不出或指向不存在的账号时按默认空间打开；账号目录原样留着。
    func pointer() -> Pointer {
        guard var value = read(Pointer.self, pointerFile) else { return Pointer() }
        if case .account(let id) = value.current, profile(id) == nil { value.current = .standard }
        return value
    }

    func save(_ pointer: Pointer) throws { try write(pointer, to: pointerFile) }

    func profile(_ id: UUID) -> Profile? {
        read(Profile.self, directory(.account(id)).appendingPathComponent("account.json"))
    }

    func save(_ profile: Profile) throws {
        try prepare(.account(profile.accountID))
        try write(profile, to: directory(.account(profile.accountID)).appendingPathComponent("account.json"))
    }

    func status(_ id: UUID) -> AccountStatus? {
        read(AccountStatus.self, directory(.account(id)).appendingPathComponent("status.json"))
    }

    func save(_ status: AccountStatus) throws {
        try write(status, to: directory(.account(status.accountID)).appendingPathComponent("status.json"))
    }

    /// 先整个改名挪开，晚到的写入碰不到半删的目录。
    func delete(_ id: UUID) throws {
        let source = directory(.account(id))
        if FileManager.default.fileExists(atPath: source.path) {
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: source, to: trash.appendingPathComponent(UUID().uuidString))
            #if ACCEPTANCE && os(iOS)
            crashPoint("cleanup.trash")
            #endif
        }
        sweepTrash()
    }

    func sweepTrash() { try? FileManager.default.removeItem(at: trash) }

    private func read<T: Decodable>(_ type: T.Type, _ file: URL) -> T? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private func write<T: Encodable>(_ value: T, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// 界面放在 UserDefaults 里的本机草稿。默认空间用 `.standard`，每个账号一个 suite（名字只带账号编号），
/// 换账号读不到别的账号的。账号内容不要写进别的 UserDefaults。
struct SpaceDrafts: @unchecked Sendable {
    let standard: UserDefaults
    let suitePrefix: String

    func suite(_ space: AccountSpaceID) -> String? {
        if case .account = space { return suitePrefix + space.key }
        return nil
    }

    private func defaults(_ space: AccountSpaceID) -> UserDefaults {
        suite(space).map { UserDefaults(suiteName: $0)! } ?? standard
    }

    private func stored(_ space: AccountSpaceID) -> [String: Any] {
        suite(space).map { standard.persistentDomain(forName: $0) ?? [:] } ?? standard.dictionaryRepresentation()
    }

    /// 写了还没发出去的字：没问出去的问题，以及按记录编号放着的编辑和补正文。
    /// 返回有没有未发的提问，和带草稿的记录（记录已经不在的草稿打不开，由调用方排除）。
    func unsent(_ space: AccountSpaceID) -> (asking: Bool, records: [UUID]) {
        let values = stored(space)
        let asking = values["ask.draft"] != nil || values["ask.draft.scoped"] != nil
        let records = values.compactMap { key, value -> UUID? in
            if key.hasPrefix("edit.draft.") { return UUID(uuidString: String(key.dropFirst("edit.draft.".count))) }
            guard key.hasPrefix("manual.draft."), (value as? String)?.isEmpty == false else { return nil }
            return UUID(uuidString: String(key.dropFirst("manual.draft.".count)))
        }
        return (asking, records)
    }

    /// 记录和原件移进账号时带走它们的草稿和说明；账号里已经有的不覆盖，做两遍结果一样。
    func move(record: UUID?, attachments: [UUID], from source: AccountSpaceID, to target: AccountSpaceID) {
        let from = defaults(source), into = defaults(target)
        if let record {
            let id = record.uuidString
            let curated = stored(source).keys.filter { $0 == "curate." + id || $0.hasPrefix("curate." + id + ".") }
            for key in ["edit.draft." + id, "manual.draft." + id, "manual.draft." + id + ".partial",
                        "read.position." + id] + curated {
                guard let value = from.object(forKey: key) else { continue }
                if into.object(forKey: key) == nil { into.set(value, forKey: key) }
                from.removeObject(forKey: key)
            }
            // 对话里「记成待办」的记号按消息编号存，编号全局唯一，整批带走。
            for (key, value) in stored(source) where key.hasPrefix("talk.todo.") {
                if into.object(forKey: key) == nil { into.set(value, forKey: key) }
                from.removeObject(forKey: key)
            }
        }
        let notes = "attachment.location"  // 附件编号 → 「仍含位置」这类说明
        var old = from.dictionary(forKey: notes) ?? [:], new = into.dictionary(forKey: notes) ?? [:]
        let moving = attachments.map(\.uuidString).filter { old[$0] != nil }
        guard !moving.isEmpty else { return }
        for key in moving where new[key] == nil { new[key] = old[key] }
        moving.forEach { old[$0] = nil }
        into.set(new, forKey: notes)
        from.set(old, forKey: notes)
    }

    func remove(_ space: AccountSpaceID) {
        if let suite = suite(space) { standard.removePersistentDomain(forName: suite) }
    }
}
