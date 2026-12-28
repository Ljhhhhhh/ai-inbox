import Foundation
import SQLite3

// Local search reads on a connection of its own. The database is in WAL mode, so a long search never makes a
// capture or a draft save wait; it sees the library as it was when it started.

actor SearchReader {
    private let file: URL
    private var database: SQLite?
    private var probe: (@Sendable () -> Void)?  // tests hold a search here, part way through
    private var closed = false

    init(file: URL) { self.file = file }

    func onFirstRecord(_ action: (@Sendable () -> Void)?) { probe = action }

    func close() {
        closed = true
        database?.close()
        database = nil
    }

    private func connection() throws -> SQLite {
        guard !closed else { throw StoreError.closed }
        if let database { return database }
        let opened = try SQLite(reading: file)
        database = opened
        return opened
    }

    func search(_ query: String) throws -> [SearchHit] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return [] }
        let db = try connection()
        return try db.reading {
            var said: [String: [(UUID, String)]] = [:]
            _ = try db.rows("SELECT payload FROM cache WHERE kind='message' ORDER BY sort,id") { row in
                let message = try SQLite.decode(RemoteMessage.self, row)
                said[message.itemId.uuidString, default: []].append((message.id, message.local.text))
            }
            _ = try db.rows("SELECT item_id,payload FROM outbox WHERE intent='message' ORDER BY sequence") { row in
                let item = String(cString: sqlite3_column_text(row, 0))
                guard let message = try SQLite.decode(PendingIntent.self, row, 1).message,
                      said[item]?.contains(where: { $0.0 == message.id }) != true else { return }
                said[item, default: []].append((message.id, message.text))
            }
            let snapshotted = Set(try db.rows("SELECT DISTINCT parent FROM cache WHERE kind='snapshot'") {
                sqlite3_column_text($0, 0).map { String(cString: $0) } ?? ""
            })
            // One record is decoded at a time.
            return try db.rows("""
                SELECT i.payload,s.payload,i.id FROM items i LEFT JOIN sync_items s ON s.id=i.id
                ORDER BY i.created DESC,i.id
                """) { row -> SearchHit? in
                try Task.checkCancellation()  // the next keystroke has made this answer useless
                if let probe {
                    self.probe = nil
                    probe()
                }
                let item = try SQLite.decode(StoredItem.self, row).item
                let remote = sqlite3_column_type(row, 1) == SQLITE_NULL ? nil : try SQLite.decode(Searched.self, row, 1)
                let id = String(cString: sqlite3_column_text(row, 2))
                var fields: [(String, String, String?, UUID?)] = [("title", item.title ?? "", nil, nil),
                                                                  ("body", item.text, nil, nil),
                                                                  ("note", item.shareNote ?? "", nil, nil)]
                fields += (item.supplements + (remote?.captureNotes ?? []).map(\.text)).map { ("note", $0, nil, nil) }
                fields.append(("transcript", item.transcript?.text ?? "", nil, nil))
                if let analysis = remote?.analysis {
                    fields += ([analysis.oneLine, analysis.summary].compactMap { $0 } + (analysis.keyPoints ?? []))
                        .map { ("analysis", $0, nil, nil) }
                }
                fields += (remote?.attachments ?? []).compactMap(\.extractedText).map { ("attachment", $0, nil, nil) }
                fields += item.attachments.map { ("attachment", $0.filename, nil, nil) }
                fields += (said[id] ?? []).map { ("message", $0.1, nil, $0.0) }
                if snapshotted.contains(id) {
                    let snapshots = try db.rows("SELECT payload FROM cache WHERE parent=? AND kind='snapshot' ORDER BY sort,id",
                                                [.text(id)]) { try SQLite.decode(RemoteSnapshot.self, $0) }
                    for snapshot in snapshots {
                        fields += snapshot.paragraphs.map { ("snapshot", $0.text, $0.id, nil) }
                    }
                }
                // Every word has to appear somewhere in the record. The first one decides which part is shown.
                guard let found = fields.first(where: { Self.has($0.1, terms[0]) }),
                      terms.dropFirst().allSatisfy({ term in fields.contains { Self.has($0.1, term) } }) else { return nil }
                return SearchHit(itemID: item.id, title: SQLiteInboxStore.title(of: item), field: found.0,
                                 snippet: Self.snippet(found.1, around: terms[0]), archived: item.archived,
                                 capturedAt: item.createdAt, paragraphID: found.2, messageID: found.3)
            }.compactMap { $0 }
        }
    }

    /// The parts of `RemoteItem` that are searched; decoding only these is noticeably quicker.
    private struct Searched: Decodable {
        struct Note: Decodable { let text: String }
        struct Summary: Decodable {
            var oneLine: String?
            var summary: String?
            var keyPoints: [String]?
        }
        struct Original: Decodable { var extractedText: String? }
        var captureNotes: [Note]?
        var analysis: Summary?
        var attachments: [Original]?
    }

    /// Chinese characters have no case, accents or widths, so comparing bytes finds the same matches far faster.
    static func has(_ text: String, _ term: String) -> Bool {
        guard term.unicodeScalars.allSatisfy({ (0x3400...0x9FFF).contains($0.value) }) else {
            return text.localizedStandardContains(term)
        }
        var text = text, term = term
        return text.withUTF8 { all in
            term.withUTF8 { wanted in memmem(all.baseAddress, all.count, wanted.baseAddress, wanted.count) != nil }
        }
    }

    private static func snippet(_ text: String, around term: String) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard let range = flat.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return String(flat.prefix(80))
        }
        let start = flat.index(range.lowerBound, offsetBy: -20, limitedBy: flat.startIndex) ?? flat.startIndex
        return (start == flat.startIndex ? "" : "…") + String(flat[start...].prefix(80))
    }
}
