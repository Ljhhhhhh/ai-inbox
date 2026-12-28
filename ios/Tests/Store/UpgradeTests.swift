import XCTest
import SQLite3
@testable import Fubiao

// Libraries written by the code that shipped each earlier schema, dumped as SQL. Do not edit them to suit new code.
// v1: 2b56706, v2: 3ea5560, v3: ee28e4d. All text is synthetic.

private enum OldLibrary {
    static let v1 = #"""
        CREATE TABLE items (id TEXT PRIMARY KEY, created REAL NOT NULL, payload BLOB NOT NULL);
        CREATE TABLE draft (slot INTEGER PRIMARY KEY CHECK(slot=1), revision INTEGER NOT NULL, payload BLOB NOT NULL);
        CREATE TABLE capture_ids (id TEXT PRIMARY KEY);
        CREATE TABLE imports (id TEXT PRIMARY KEY);
        CREATE TABLE outbox ( sequence INTEGER PRIMARY KEY AUTOINCREMENT, operation_id TEXT UNIQUE NOT NULL, item_id TEXT NOT NULL, intent TEXT NOT NULL, payload BLOB NOT NULL, available_at REAL NOT NULL );
        CREATE TABLE undo (id TEXT PRIMARY KEY, expires REAL NOT NULL, payload BLOB NOT NULL);
        INSERT INTO items VALUES('00000000-0000-4000-8000-000000000001',1850000000.0,CAST('{"text":"升级前改过的记录","revision":2,"kind":"idea","reminderState":"none","id":"00000000-0000-4000-8000-000000000001","reminderRevision":1,"createdAt":871692800}' AS BLOB));
        INSERT INTO items VALUES('00000000-0000-4000-8000-000000000002',1850000060.0,CAST('{"reminderState":"registered","id":"00000000-0000-4000-8000-000000000002","reminderAt":871779260,"createdAt":871692860,"text":"升级前的待办","revision":1,"kind":"task"}' AS BLOB));
        INSERT INTO draft VALUES(1,3,CAST('{"text":"升级前没收下的草稿"}' AS BLOB));
        INSERT INTO capture_ids VALUES('00000000-0000-4000-8000-000000000001');
        INSERT INTO capture_ids VALUES('00000000-0000-4000-8000-000000000002');
        INSERT INTO outbox VALUES(1,'9C3B2F82-7C67-4A40-9E16-327D5873D1FB','00000000-0000-4000-8000-000000000001','capture',CAST('{"item":{"kind":"idea","id":"00000000-0000-4000-8000-000000000001","text":"升级前收下的记录","reminderState":"none","revision":1,"createdAt":871692800},"timeZone":"Asia\/Taipei"}' AS BLOB),1850000004.0);
        INSERT INTO outbox VALUES(2,'3CA82735-0119-4E23-8E24-01DEFECEB325','00000000-0000-4000-8000-000000000002','capture',CAST('{"explicitKind":"task","item":{"id":"00000000-0000-4000-8000-000000000002","reminderState":"pending","revision":1,"reminderAt":871779260,"kind":"task","text":"升级前的待办","createdAt":871692860},"timeZone":"Asia\/Taipei"}' AS BLOB),1850000064.0);
        INSERT INTO outbox VALUES(3,'8334F17C-C2C1-45CF-B983-6C2D761C03B2','00000000-0000-4000-8000-000000000001','edit',CAST('{"item":{"text":"升级前改过的记录","revision":2,"kind":"idea","reminderState":"none","id":"00000000-0000-4000-8000-000000000001","reminderRevision":1,"createdAt":871692800},"timeZone":"Asia\/Taipei"}' AS BLOB),1850000064.0);
        INSERT INTO undo VALUES('A924C250-ABE8-4CFB-A486-C062B2995C06',1850000064.0,CAST('{"itemID":"00000000-0000-4000-8000-000000000002","revision":1,"captured":{"text":"升级前的待办","reminderAt":871779260,"selectedKind":"task"},"draftRevision":2,"operationID":"3CA82735-0119-4E23-8E24-01DEFECEB325"}' AS BLOB));
        INSERT INTO undo VALUES('C97B8719-7BBA-4A04-8820-8AE4C5D6EBDB',1850000064.0,CAST('{"before":{"kind":"idea","createdAt":871692800,"id":"00000000-0000-4000-8000-000000000001","text":"升级前收下的记录","reminderState":"none","revision":1},"itemID":"00000000-0000-4000-8000-000000000001","operationID":"8334F17C-C2C1-45CF-B983-6C2D761C03B2","revision":2}' AS BLOB));
        PRAGMA user_version=1;
        """#

    static let v2 = #"""
        CREATE TABLE items (id TEXT PRIMARY KEY, created REAL NOT NULL, payload BLOB NOT NULL);
        CREATE TABLE draft (slot INTEGER PRIMARY KEY CHECK(slot=1), revision INTEGER NOT NULL, payload BLOB NOT NULL);
        CREATE TABLE capture_ids (id TEXT PRIMARY KEY);
        CREATE TABLE imports (id TEXT PRIMARY KEY);
        CREATE TABLE outbox ( sequence INTEGER PRIMARY KEY AUTOINCREMENT, operation_id TEXT UNIQUE NOT NULL, item_id TEXT NOT NULL, intent TEXT NOT NULL, payload BLOB NOT NULL, available_at REAL NOT NULL , request BLOB, issue BLOB, base_item BLOB);
        CREATE TABLE undo (id TEXT PRIMARY KEY, expires REAL NOT NULL, payload BLOB NOT NULL);
        CREATE TABLE sync_state (slot INTEGER PRIMARY KEY CHECK(slot=1), payload BLOB NOT NULL);
        CREATE TABLE sync_items (id TEXT PRIMARY KEY, payload BLOB NOT NULL, seen INTEGER NOT NULL);
        CREATE TABLE sync_reminders (id TEXT PRIMARY KEY, item_id TEXT NOT NULL, payload BLOB NOT NULL);
        CREATE TABLE sync_redirects (id TEXT PRIMARY KEY, target TEXT NOT NULL);
        CREATE INDEX outbox_item ON outbox(item_id,sequence);
        INSERT INTO items VALUES('00000000-0000-4000-8000-000000000001',1850000000.0,CAST('{"reminderState":"registered","reminderAt":946177200,"id":"00000000-0000-4000-8000-000000000001","kind":"task","revision":3,"attachments":[],"createdAt":819943200,"remoteReminderPlan":1,"text":"升级前改过的记录","reminderRevision":2}' AS BLOB));
        INSERT INTO items VALUES('00000000-0000-4000-8000-000000000002',1850000000.0,CAST('{"reminderState":"registered","reminderAt":871779200,"id":"00000000-0000-4000-8000-000000000002","kind":"task","revision":1,"attachments":[],"createdAt":871692800,"text":"升级前的待办"}' AS BLOB));
        INSERT INTO draft VALUES(1,3,CAST('{"text":"升级前没收下的草稿","attachments":[]}' AS BLOB));
        INSERT INTO capture_ids VALUES('00000000-0000-4000-8000-000000000001');
        INSERT INTO capture_ids VALUES('00000000-0000-4000-8000-000000000002');
        INSERT INTO outbox VALUES(2,'260C6BCF-A122-4DC3-8260-BC6101AC6C24','00000000-0000-4000-8000-000000000002','capture',CAST('{"explicitKind":"task","timeZone":"Asia\/Taipei","item":{"reminderState":"pending","reminderAt":871779200,"id":"00000000-0000-4000-8000-000000000002","kind":"task","revision":1,"attachments":[],"createdAt":871692800,"text":"升级前的待办"}}' AS BLOB),1850000004.0,NULL,NULL,NULL);
        INSERT INTO outbox VALUES(3,'E572A124-636B-4672-A8D2-17C05F77C100','00000000-0000-4000-8000-000000000001','edit',CAST('{"timeZone":"Asia\/Taipei","item":{"reminderState":"registered","reminderAt":946177200,"id":"00000000-0000-4000-8000-000000000001","kind":"task","revision":3,"attachments":[],"createdAt":819943200,"remoteReminderPlan":1,"text":"升级前改过的记录","reminderRevision":2}}' AS BLOB),1850000004.0,NULL,NULL,CAST('{"processingPolicy":"storage_only_v1","version":1,"capturedAt":819943200,"id":"00000000-0000-4000-8000-000000000001","bodyText":"升级前收下的记录","task":{"reminder":{"version":1,"id":"3C691832-E315-4386-98C7-16E87996EB10","deliveries":[],"status":"scheduled","itemId":"00000000-0000-4000-8000-000000000001","planVersion":1,"remindAt":946177200},"status":"open"},"type":"task"}' AS BLOB));
        INSERT INTO undo VALUES('C767F3E3-5AA9-4BDE-AB09-3B8CF77F04A3',1850000004.0,CAST('{"revision":1,"operationID":"575028C2-BBC7-454C-B691-69EF47D78978","captured":{"text":"升级前收下的记录","attachments":[],"selectedKind":"task"},"draftRevision":1,"itemID":"00000000-0000-4000-8000-000000000001"}' AS BLOB));
        INSERT INTO undo VALUES('DB5A5CA8-30EC-4749-84F6-6A64249CEC5E',1850000004.0,CAST('{"revision":1,"itemID":"00000000-0000-4000-8000-000000000002","operationID":"260C6BCF-A122-4DC3-8260-BC6101AC6C24","draftRevision":2,"captured":{"attachments":[],"reminderAt":871779200,"text":"升级前的待办","selectedKind":"task"}}' AS BLOB));
        INSERT INTO undo VALUES('686BC09D-0D4B-4D6E-A11D-6DA08A68AFAF',1850000004.0,CAST('{"revision":3,"itemID":"00000000-0000-4000-8000-000000000001","operationID":"E572A124-636B-4672-A8D2-17C05F77C100","before":{"reminderState":"registered","reminderAt":946177200,"id":"00000000-0000-4000-8000-000000000001","kind":"task","revision":2,"attachments":[],"createdAt":819943200,"remoteReminderPlan":1,"text":"升级前收下的记录","reminderRevision":2}}' AS BLOB));
        INSERT INTO sync_state VALUES(1,CAST('{"connection":{"enablesReminders":true,"address":"https:\/\/example.test","serverID":"D32DDEF2-5141-4B35-8EAB-EF93E172A14A","deviceID":"5BB8C950-ED1C-493B-A6AE-52C80C52BDCC","platform":"ios"},"paired":true,"scan":0,"rebuilding":false,"lastSyncedAt":819981885.736679,"permission":"granted","cursor":"e.2","deviceID":"5BB8C950-ED1C-493B-A6AE-52C80C52BDCC","authorization":"allowStorageOnly"}' AS BLOB));
        INSERT INTO sync_items VALUES('00000000-0000-4000-8000-000000000001',CAST('{"processingPolicy":"storage_only_v1","version":1,"capturedAt":819943200,"id":"00000000-0000-4000-8000-000000000001","bodyText":"升级前收下的记录","task":{"reminder":{"version":1,"id":"3C691832-E315-4386-98C7-16E87996EB10","deliveries":[],"status":"scheduled","itemId":"00000000-0000-4000-8000-000000000001","planVersion":1,"remindAt":946177200},"status":"open"},"type":"task"}' AS BLOB),0);
        INSERT INTO sync_reminders VALUES('3C691832-E315-4386-98C7-16E87996EB10','00000000-0000-4000-8000-000000000001',CAST('{"version":1,"id":"3C691832-E315-4386-98C7-16E87996EB10","deliveries":[],"status":"scheduled","itemId":"00000000-0000-4000-8000-000000000001","planVersion":1,"remindAt":946177200}' AS BLOB));
        PRAGMA user_version=2;
        """#

    static let v3 = #"""
        CREATE TABLE items (id TEXT PRIMARY KEY, created REAL NOT NULL, payload BLOB NOT NULL);
        CREATE TABLE draft (slot INTEGER PRIMARY KEY CHECK(slot=1), revision INTEGER NOT NULL, payload BLOB NOT NULL);
        CREATE TABLE capture_ids (id TEXT PRIMARY KEY);
        CREATE TABLE imports (id TEXT PRIMARY KEY);
        CREATE TABLE outbox ( sequence INTEGER PRIMARY KEY AUTOINCREMENT, operation_id TEXT UNIQUE NOT NULL, item_id TEXT NOT NULL, intent TEXT NOT NULL, payload BLOB NOT NULL, available_at REAL NOT NULL , request BLOB, issue BLOB, base_item BLOB);
        CREATE TABLE undo (id TEXT PRIMARY KEY, expires REAL NOT NULL, payload BLOB NOT NULL);
        CREATE TABLE sync_state (slot INTEGER PRIMARY KEY CHECK(slot=1), payload BLOB NOT NULL);
        CREATE TABLE sync_items (id TEXT PRIMARY KEY, payload BLOB NOT NULL, seen INTEGER NOT NULL);
        CREATE TABLE sync_reminders (id TEXT PRIMARY KEY, item_id TEXT NOT NULL, payload BLOB NOT NULL);
        CREATE TABLE sync_redirects (id TEXT PRIMARY KEY, target TEXT NOT NULL);
        CREATE INDEX outbox_item ON outbox(item_id,sequence);
        CREATE TABLE media_assets ( id TEXT PRIMARY KEY, payload BLOB NOT NULL, owner TEXT, discarding INTEGER NOT NULL DEFAULT 0 CHECK(discarding IN (0,1)) );
        CREATE INDEX media_owner ON media_assets(owner);
        INSERT INTO items VALUES('00000000-0000-4000-8000-000000000001',1850000000.0,CAST('{"id":"00000000-0000-4000-8000-000000000001","kind":"note","revision":3,"remote":{"proposals":[],"notDownloaded":[],"processing":"storageOnly","supplements":[],"queued":false},"reminderState":"none","reminderRevision":1,"createdAt":819943200,"text":"升级前改过的记录"}' AS BLOB));
        INSERT INTO items VALUES('00000000-0000-4000-8000-000000000004',1798250400.0,CAST('{"reminderAt":946796400,"id":"00000000-0000-4000-8000-000000000004","kind":"task","revision":1,"remoteReminderPlan":1,"remote":{"notDownloaded":[],"taskStatus":"open","supplements":[],"proposals":[],"queued":false,"processing":"allowed"},"reminderState":"pending","reminderRevision":1,"createdAt":819943200,"text":"别的设备上的待办"}' AS BLOB));
        INSERT INTO items VALUES('00000000-0000-4000-8000-000000000003',1850000010.0,CAST('{"id":"00000000-0000-4000-8000-000000000003","kind":"note","revision":1,"reminderState":"none","attachments":[{"filename":"voice.aac","byteCount":15,"mimeType":"audio\/aac","id":"6EE424D3-EA0A-4398-A420-89DDA2FCA36A","kind":"audio","durationMilliseconds":2000,"sha256":"ef746a1a59afecba50d3ce36e3506ee52784236e91034569ccb54f73fbc3c632"}],"createdAt":871692810,"text":""}' AS BLOB));
        INSERT INTO items VALUES('00000000-0000-4000-8000-000000000002',1850000010.0,CAST('{"attachments":[],"reminderAt":871779200,"kind":"task","id":"00000000-0000-4000-8000-000000000002","createdAt":871692810,"text":"升级前的待办","reminderState":"pending","revision":1}' AS BLOB));
        INSERT INTO draft VALUES(1,4,CAST('{"attachments":[{"mimeType":"audio\/aac","kind":"audio","id":"FA2D9CCC-515D-40F4-A45F-8668135A0BD0","byteCount":15,"sha256":"ef746a1a59afecba50d3ce36e3506ee52784236e91034569ccb54f73fbc3c632","filename":"voice.aac","durationMilliseconds":2000}],"text":"升级前没收下的草稿"}' AS BLOB));
        INSERT INTO capture_ids VALUES('00000000-0000-4000-8000-000000000001');
        INSERT INTO capture_ids VALUES('00000000-0000-4000-8000-000000000003');
        INSERT INTO capture_ids VALUES('00000000-0000-4000-8000-000000000002');
        INSERT INTO outbox VALUES(2,'60DD376E-7A34-4724-A74C-96EEC0D083FA','00000000-0000-4000-8000-000000000003','capture',CAST('{"timeZone":"Asia\/Taipei","item":{"id":"00000000-0000-4000-8000-000000000003","attachments":[{"byteCount":15,"id":"6EE424D3-EA0A-4398-A420-89DDA2FCA36A","durationMilliseconds":2000,"filename":"voice.aac","kind":"audio","sha256":"ef746a1a59afecba50d3ce36e3506ee52784236e91034569ccb54f73fbc3c632","mimeType":"audio\/aac"}],"kind":"note","revision":1,"text":"","createdAt":871692810,"reminderState":"none"}}' AS BLOB),1850000014.0,NULL,NULL,NULL);
        INSERT INTO outbox VALUES(3,'8EA58EC4-AF86-420E-AE18-0DD91742A316','00000000-0000-4000-8000-000000000002','capture',CAST('{"item":{"reminderAt":871779200,"id":"00000000-0000-4000-8000-000000000002","kind":"task","revision":1,"reminderState":"pending","attachments":[],"createdAt":871692810,"text":"升级前的待办"},"explicitKind":"task","timeZone":"Asia\/Taipei"}' AS BLOB),1850000014.0,NULL,NULL,NULL);
        INSERT INTO outbox VALUES(4,'D036F501-A50F-4B59-AD89-4B49B6D53318','00000000-0000-4000-8000-000000000001','edit',CAST('{"timeZone":"Asia\/Taipei","item":{"createdAt":819943200,"text":"升级前改过的记录","kind":"note","revision":3,"reminderRevision":1,"remote":{"proposals":[],"notDownloaded":[],"processing":"storageOnly","supplements":[],"queued":false},"id":"00000000-0000-4000-8000-000000000001","reminderState":"none"}}' AS BLOB),1850000014.0,NULL,NULL,CAST('{"capturedAt":819943200,"bodyText":"升级前收下的记录","version":1,"id":"00000000-0000-4000-8000-000000000001","archived":false,"type":"note","attachments":[],"processingPolicy":"storage_only_v1"}' AS BLOB));
        INSERT INTO undo VALUES('794BDB49-39B5-4E67-83C0-9D8A862E4AB7',1850000014.0,CAST('{"operationID":"60DD376E-7A34-4724-A74C-96EEC0D083FA","captured":{"attachments":[{"filename":"voice.aac","byteCount":15,"id":"6EE424D3-EA0A-4398-A420-89DDA2FCA36A","mimeType":"audio\/aac","kind":"audio","durationMilliseconds":2000,"sha256":"ef746a1a59afecba50d3ce36e3506ee52784236e91034569ccb54f73fbc3c632"}],"text":""},"itemID":"00000000-0000-4000-8000-000000000003","draftRevision":2,"window":4,"revision":1}' AS BLOB));
        INSERT INTO undo VALUES('2D83EFE8-67F0-4DED-9602-4E81DCF0B081',1850000014.0,CAST('{"operationID":"8EA58EC4-AF86-420E-AE18-0DD91742A316","window":4,"itemID":"00000000-0000-4000-8000-000000000002","revision":1,"captured":{"attachments":[],"text":"升级前的待办","selectedKind":"task","reminderAt":871779200},"draftRevision":3}' AS BLOB));
        INSERT INTO undo VALUES('6BD512F2-0F08-4727-B6F1-32279C7A2E4E',1850000014.0,CAST('{"revision":3,"operationID":"D036F501-A50F-4B59-AD89-4B49B6D53318","itemID":"00000000-0000-4000-8000-000000000001","before":{"createdAt":819943200,"text":"升级前收下的记录","kind":"note","revision":2,"reminderRevision":1,"remote":{"processing":"storageOnly","proposals":[],"queued":false,"supplements":[],"notDownloaded":[]},"id":"00000000-0000-4000-8000-000000000001","reminderState":"none"}}' AS BLOB));
        INSERT INTO sync_state VALUES(1,CAST('{"lastSyncedAt":819981929.300676,"permission":"granted","scan":0,"authorization":"allowStorageOnly","rebuilding":false,"deviceID":"24901EE4-206C-4219-9E7B-78FFE2EA2407","connection":{"deviceID":"24901EE4-206C-4219-9E7B-78FFE2EA2407","serverID":"2BE4061C-3D2D-4941-B99C-BA8538C369F9","platform":"ios","enablesReminders":true,"address":"https:\/\/isolated.invalid"},"cursor":"3E56F698-F368-4906-9884-ACEBE1E3B4DB","paired":true}' AS BLOB));
        INSERT INTO sync_items VALUES('00000000-0000-4000-8000-000000000001',CAST('{"capturedAt":819943200,"bodyText":"升级前收下的记录","version":1,"id":"00000000-0000-4000-8000-000000000001","archived":false,"type":"note","attachments":[],"processingPolicy":"storage_only_v1"}' AS BLOB),0);
        INSERT INTO sync_items VALUES('00000000-0000-4000-8000-000000000004',CAST('{"bodyText":"别的设备上的待办","task":{"status":"open","reminder":{"itemId":"00000000-0000-4000-8000-000000000004","status":"scheduled","id":"00000000-0000-4000-8000-000000000005","version":1,"remindAt":946796400,"planVersion":1}},"attachments":[],"type":"task","id":"00000000-0000-4000-8000-000000000004","capturedAt":819943200,"version":1,"archived":false}' AS BLOB),0);
        INSERT INTO sync_reminders VALUES('00000000-0000-4000-8000-000000000005','00000000-0000-4000-8000-000000000004',CAST('{"planVersion":1,"remindAt":946796400,"itemId":"00000000-0000-4000-8000-000000000004","id":"00000000-0000-4000-8000-000000000005","version":1,"status":"scheduled"}' AS BLOB));
        INSERT INTO media_assets VALUES('6EE424D3-EA0A-4398-A420-89DDA2FCA36A',CAST('{"attachment":{"mimeType":"audio\/aac","kind":"audio","id":"6EE424D3-EA0A-4398-A420-89DDA2FCA36A","byteCount":15,"sha256":"ef746a1a59afecba50d3ce36e3506ee52784236e91034569ccb54f73fbc3c632","filename":"voice.aac","durationMilliseconds":2000},"reflection":"saveOnly","needsAttention":false,"origin":"recording"}' AS BLOB),'item:00000000-0000-4000-8000-000000000003',0);
        INSERT INTO media_assets VALUES('FA2D9CCC-515D-40F4-A45F-8668135A0BD0',CAST('{"reflection":"saveOnly","needsAttention":false,"attachment":{"filename":"voice.aac","byteCount":15,"mimeType":"audio\/aac","id":"FA2D9CCC-515D-40F4-A45F-8668135A0BD0","kind":"audio","durationMilliseconds":2000,"sha256":"ef746a1a59afecba50d3ce36e3506ee52784236e91034569ccb54f73fbc3c632"},"origin":"recording"}' AS BLOB),'draft',0);
        PRAGMA user_version=3;
        """#

    /// The originals of the v3 recordings, one in a record and one still in the draft.
    static let recordings: [(String, String)] = [
        ("6EE424D3-EA0A-4398-A420-89DDA2FCA36A", #"{"reflection":"saveOnly","needsAttention":false,"attachment":{"filename":"voice.aac","byteCount":15,"mimeType":"audio\/aac","id":"6EE424D3-EA0A-4398-A420-89DDA2FCA36A","kind":"audio","durationMilliseconds":2000,"sha256":"ef746a1a59afecba50d3ce36e3506ee52784236e91034569ccb54f73fbc3c632"},"origin":"recording"}"#),
        ("FA2D9CCC-515D-40F4-A45F-8668135A0BD0", #"{"reflection":"saveOnly","origin":"recording","attachment":{"mimeType":"audio\/aac","kind":"audio","id":"FA2D9CCC-515D-40F4-A45F-8668135A0BD0","byteCount":15,"sha256":"ef746a1a59afecba50d3ce36e3506ee52784236e91034569ccb54f73fbc3c632","filename":"voice.aac","durationMilliseconds":2000},"needsAttention":false}"#)
    ]
}

private actor UpgradeReminders: ReminderCenter {
    private(set) var pending: [String: Date] = [:]
    func access(request: Bool) async throws -> ReminderAccess { .allowed }
    func inventory() -> ReminderInventory { .init(pending: Set(pending.keys), delivered: []) }
    func remove(pending old: Set<String>, delivered: Set<String>) { old.forEach { pending[$0] = nil } }
    func schedule(id: String, at date: Date) { pending[id] = date }
}

/// T14: a newer build opens the library an older one left.
final class UpgradeTests: XCTestCase {
    private var root: URL!
    private var file: URL { root.appendingPathComponent("inbox.sqlite") }
    private let clock = UploadClock()
    private let reminders = UpgradeReminders()
    private let credentials = UploadCredentials()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))! }

    private func raw(_ sql: String) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
    }

    /// Schema, rows and version as one string, read without opening the library for writing.
    private func contents() throws -> String {
        let db = try SQLite(reading: file)
        var lines = try db.rows("SELECT type,name,sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY name") {
            row in (Int32(0)..<3).map { String(cString: sqlite3_column_text(row, $0)) }
        }
        let tables = lines.filter { $0[0] == "table" }.map { $0[1] }
        lines += try db.rows("PRAGMA user_version") { [String(sqlite3_column_int($0, 0))] }
        for table in tables {
            lines += try db.rows("SELECT * FROM \(table) ORDER BY rowid") { row in
                (0..<sqlite3_column_count(row)).map { column in
                    sqlite3_column_text(row, column).map { String(cString: $0) } ?? "NULL"
                }
            }
        }
        return lines.map { $0.joined(separator: "|") }.joined(separator: "\n")
    }

    private func install(_ sql: String, recordings: Bool = false) throws {
        try raw("PRAGMA journal_mode=WAL;\n" + sql)
        guard recordings else { return }
        for (name, manifest) in OldLibrary.recordings {
            let directory = root.appendingPathComponent("CaptureMedia-v1/ready/" + name, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("synthetic-audio".utf8).write(to: directory.appendingPathComponent("original.aac"))
            try Data(manifest.utf8).write(to: directory.appendingPathComponent("manifest.json"))
        }
    }

    private func open() throws -> SQLiteInboxStore {
        let clock = clock
        let store = try SQLiteInboxStore(file: file, reminders: reminders, notificationPrefix: "isolated.", now: { clock.read() })
        addTeardownBlock { await store.close() }
        return store
    }

    /// What every version had: two records with their words, a reminder, an unsent edit and a draft.
    private func checkRecords(_ store: SQLiteInboxStore, remindAt: TimeInterval = 1_850_086_400) async throws {
        let snapshot = try await store.load()
        let edited = try XCTUnwrap(snapshot.items.first { $0.id == id(1) })
        let task = try XCTUnwrap(snapshot.items.first { $0.id == id(2) })
        XCTAssertEqual(edited.text, "升级前改过的记录")
        XCTAssertEqual(task.text, "升级前的待办")
        XCTAssertEqual(task.kind, .task)
        XCTAssertEqual(task.reminderAt, Date(timeIntervalSince1970: remindAt))
        XCTAssertEqual(snapshot.draft.text, "升级前没收下的草稿")
        _ = try await store.reconcileReminders()
        let scheduled = await reminders.pending
        XCTAssertTrue(scheduled.values.contains(task.reminderAt!), "\(scheduled)")
        let detail = try await store.detail(id(2))
        XCTAssertEqual(detail?.originalText, "升级前的待办")
        let hits = try await store.search("升级前")
        XCTAssertEqual(hits.count, snapshot.items.filter { $0.text.contains("升级前") }.count)
    }

    /// Sends what was waiting to the library the old build was paired with.
    private func send(_ store: SQLiteInboxStore, to server: UploadServer) async throws {
        try credentials.save("synthetic", server: server.id, device: UUID())
        clock.advance(120)
        let status = try await InboxSyncService(store: store, credential: credentials, transport: server).syncNow()
        XCTAssertNil(status.block)
        XCTAssertTrue(status.pending.isEmpty && status.conflicts.isEmpty, "\(status.pending) \(status.conflicts)")
    }

    private func serverID(_ store: SQLiteInboxStore) async throws -> UUID {
        let state = try await store.syncMetadata()
        XCTAssertTrue(state.paired)
        XCTAssertEqual(state.authorization, .allowStorageOnly)
        return try XCTUnwrap(state.connection?.serverID)
    }

    func testAFirstVersionLibraryKeepsItsRecordsDraftReminderAndQueue() async throws {
        try install(OldLibrary.v1)
        let store = try open()
        try await checkRecords(store, remindAt: 1_850_086_460)  // that run's clock had moved a minute on
        let queued = try await store.queuedIntents()
        XCTAssertEqual(queued.map(\.intent), ["capture", "capture", "edit"])
    }

    func testASecondVersionLibraryKeepsItsPairingAndSendsWhatWasWaiting() async throws {
        try install(OldLibrary.v2)
        let store = try open()
        try await checkRecords(store)
        let server = UploadServer(id: try await serverID(store))
        await server.seed(id(1), text: "升级前收下的记录", extra: ["type": "task", "processing_policy": "storage_only_v1",
                                                            "task": ["status": "open"]])
        try await send(store, to: server)
        let uploaded = await server.item(id(2))
        XCTAssertEqual(uploaded?["body_text"] as? String, "升级前的待办")
        let changed = await server.item(id(1))
        XCTAssertEqual(changed?["body_text"] as? String, "升级前改过的记录")
    }

    func testAThirdVersionLibraryKeepsItsRecordings() async throws {
        try install(OldLibrary.v3, recordings: true)
        let store = try open()
        try await checkRecords(store)
        let snapshot = try await store.load()
        let voice = try XCTUnwrap(snapshot.items.first { $0.id == id(3) }?.attachments.first)
        let held = try XCTUnwrap(snapshot.draft.attachments.first)
        for value in [voice, held] {
            try store.mediaFiles.validate(value)
            XCTAssertEqual(try Data(contentsOf: store.mediaFiles.original(value)), Data("synthetic-audio".utf8))
        }
        XCTAssertEqual(snapshot.items.first { $0.id == id(4) }?.text, "别的设备上的待办")
        let server = UploadServer(id: try await serverID(store))
        await server.seed(id(1), text: "升级前收下的记录", extra: ["processing_policy": "storage_only_v1"])
        try await send(store, to: server)
        let files = await server.files
        XCTAssertEqual(files[voice.id.uuidString.lowercased()], Data("synthetic-audio".utf8))
        XCTAssertNil(files[held.id.uuidString.lowercased()], "the draft was never taken in")
    }

    func testAnUpgradeThatFailsPartWayLeavesTheOldLibraryAndCanBeRetried() async throws {
        for (version, sql) in [(1, OldLibrary.v1), (2, OldLibrary.v2), (3, OldLibrary.v3)] {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
            // The last migration step cannot index this table, after every earlier step has already run.
            try install(sql + "\nCREATE TABLE cache (in_the_way TEXT);")
            let before = try contents()
            XCTAssertThrowsError(try open(), "v\(version)")
            XCTAssertEqual(try contents(), before, "v\(version)")
            try raw("DROP TABLE cache")
            let store = try open()
            let snapshot = try await store.load()
            XCTAssertTrue(snapshot.items.contains { $0.text == "升级前改过的记录" }, "v\(version)")
            let upgraded = try contents()
            XCTAssertTrue(upgraded.contains("\n4\n"), "v\(version)")
            await store.close()  // 下一轮要删这些文件
        }
    }

    func testALibraryFromANewerVersionIsNotTouched() throws {
        try install(OldLibrary.v3, recordings: true)
        // Left in the default journal mode, so that even switching modes would show.
        try raw("PRAGMA journal_mode=DELETE; PRAGMA user_version=5;")
        let before = try Data(contentsOf: file)
        XCTAssertThrowsError(try open()) { XCTAssertEqual($0.localizedDescription, StoreError.unsupportedVersion.errorDescription) }
        XCTAssertEqual(try Data(contentsOf: file), before)
    }
}
