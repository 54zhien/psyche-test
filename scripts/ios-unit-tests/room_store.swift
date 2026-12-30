// Standalone harness for the production SQLite room extensions. The fixture
// supplies only unrelated app boundaries (sessions, logging and Bot profiles).
import Foundation
import SQLite3

func AppLocalized(_ value: String) -> String { value }

struct AppLogger {
    let category: String
    func error(_ text: String) { print(text) }
}

struct ChatSession {
    let id: String
    var title: String?
    var category: String?
    var modelId: String
    var createdAt: Date
    var updatedAt: Date
    var source: String?
    var botId: String?
    var segmentIndex: Int?
    var isArchivedSegment: Bool?
}

final class ChatStore {
    var db: OpaquePointer?
    init(schema: String) {
        precondition(sqlite3_open(":memory:", &db) == SQLITE_OK)
        exec(schema)
        exec("INSERT INTO bots(id,name,tool_policy_json,created_at,updated_at) VALUES('a','Peer','{}',0,0),('b','Peer','{}',0,0)")
    }
    deinit { sqlite3_close(db) }
    func exec(_ sql: String) {
        precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, String(cString: sqlite3_errmsg(db)))
    }
    static func colText(_ s: OpaquePointer?, _ index: Int32) -> String { colTextOpt(s, index) ?? "" }
    static func colTextOpt(_ s: OpaquePointer?, _ index: Int32) -> String? {
        sqlite3_column_text(s, index).map { String(cString: $0) }
    }
    func bindText(_ s: OpaquePointer?, index: Int32, value: String) {
        _ = value.withCString { sqlite3_bind_text(s, index, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
    }
    func bindOptionalText(_ s: OpaquePointer?, index: Int32, value: String?) {
        if let value { bindText(s, index: index, value: value) } else { sqlite3_bind_null(s, index) }
    }
    func getBot(_ id: String) -> BotProfile? {
        ["a","b"].contains(id) ? BotProfile(id: id, name: "Peer") : nil
    }
    func upsertBot(_ profile: BotProfile) -> Bool { fatalError("Unexpected member insertion") }
    func allSessionIds() -> [String] { [] }
    func getSession(_ id: String) -> ChatSession? { nil }
    func deleteSession(_ id: String) { fatalError("unexpected session") }
    func invalidateSessionListCache() {}
}

@main
enum RoomStoreChecks {
    static func rosterChecks(_ schema: String) throws {
        let store = ChatStore(schema: schema)
        let room = BotRoom(name: "Roster", memberBotIds: ["b", "a"])
        precondition(store.upsertRoom(room))

        // Interrupt just the member cursor after its first result. Later
        // statements (in particular the message query) must still succeed.
        func interrupted(_ read: () throws -> Void) throws {
            var fired = false
            try withUnsafeMutablePointer(to: &fired) { flag in
                precondition(sqlite3_trace_v2(store.db, UInt32(SQLITE_TRACE_ROW), { _, context, raw, _ in
                    let stmt = OpaquePointer(raw)
                    if let sql = sqlite3_sql(stmt), String(cString: sql).contains("FROM bot_room_members") {
                        sqlite3_progress_handler(sqlite3_db_handle(stmt), 1, { context in
                            let flag = context!.assumingMemoryBound(to: Bool.self)
                            if flag.pointee { return 0 }
                            flag.pointee = true
                            return 1
                        }, context)
                    }
                    return 0
                }, flag) == SQLITE_OK)
                defer {
                    sqlite3_progress_handler(store.db, 0, nil, nil)
                    sqlite3_trace_v2(store.db, 0, nil, nil)
                    precondition(flag.pointee, "member query was not interrupted")
                }
                try read()
            }
        }
        try interrupted { precondition(store.roomArchive(roomId: room.id) == nil, "partial backup roster") }
        try interrupted {
            do { _ = try store.checkedRoomArchive(roomId: room.id); fatalError("partial archive roster") }
            catch RoomSyncDocument.Conflict.invalidMember {}
        }
        try interrupted {
            do { _ = try store.roomDocument(room.id); fatalError("partial cloud roster") }
            catch RoomSyncDocument.Conflict.invalidMember {}
        }
        try interrupted { precondition(store.listRooms().first?.memberBotIds == room.memberBotIds) }
        try interrupted { precondition(!store.restoreRoom(room, messages: [], createOnly: true)) }
        let snapshot = try store.roomDocument(room.id)
        precondition(snapshot?.room.memberBotIds == room.memberBotIds)
        let absent = try store.roomDocument("missing")
        precondition(absent == nil)
        // Removing the last Bot leaves a real, empty roster. A completed
        // read is distinct from an interrupted query even in that case.
        let empty = BotRoom(name: "Former member", memberBotIds: ["a"])
        precondition(store.upsertRoom(empty))
        store.removeBotFromAllRooms("a")
        let archived = try store.checkedRoomArchive(roomId: empty.id)
        precondition(archived?.room.memberBotIds == [])
        do { _ = try store.roomDocument(empty.id); fatalError("empty cloud roster") }
        catch RoomSyncDocument.Conflict.invalidMember {}
        precondition(sqlite3_set_authorizer(store.db, { _, action, table, _, _, _ in
            if action == SQLITE_READ, let table, String(cString: table) == "bot_room_members" { return SQLITE_DENY }
            return SQLITE_OK
        }, nil) == SQLITE_OK)
        defer { sqlite3_set_authorizer(store.db, nil, nil) }
        do { _ = try store.roomDocument(room.id); fatalError("unreadable roster") }
        catch RoomSyncDocument.Conflict.invalidMember {}
        print("Room roster interruption, recovery and prepare failure passed.")
    }

    static func historyChecks(_ schema: String) throws {
        let store = ChatStore(schema: schema)
        let room = BotRoom(name: "Archive", memberBotIds: ["a"])
        let latest = Date(timeIntervalSince1970: room.updatedAt.timeIntervalSince1970.rounded() + 120)
        let lines = (0..<80).map { i in
            BotRoomMessage(id: "t\(i)", roomId: room.id, senderKind: .person,
                           senderId: "user", senderName: "User", text: "消息 \(i)",
                           mentionedBotIds: i == 0 ? ["a"] : [],
                           createdAt: i == 0 ? latest : room.createdAt)
        }
        // Count statement compilation, independently of machine speed.
        var insertPrepares = 0
        withUnsafeMutablePointer(to: &insertPrepares) { pointer in
            precondition(sqlite3_set_authorizer(store.db, { context, action, table, _, _, _ in
                if action == SQLITE_INSERT, let table, String(cString: table) == "bot_room_messages" {
                    context!.assumingMemoryBound(to: Int.self).pointee += 1
                }
                return SQLITE_OK
            }, pointer) == SQLITE_OK)
            defer { sqlite3_set_authorizer(store.db, nil, nil) }
            precondition(store.restoreRoom(room, messages: lines))
        }
        precondition(insertPrepares == 1, "bulk restore compiled \(insertPrepares) inserts")
        precondition(store.getRoom(room.id)?.updatedAt == latest)
        precondition(store.listRoomMessages(roomId: room.id, limit: 2).map(\.id) == ["t79", "t0"])
        precondition(store.listRoomMessages(roomId: room.id, limit: 0).first?.mentionedBotIds == ["a"])
        precondition(store.roomHistoryPage(roomId: room.id, before: "t79", limit: 2)?.map(\.id) == ["t77", "t78"])
        precondition(store.roomHistoryPage(roomId: room.id, after: "t78", limit: 2)?.map(\.id) == ["t79", "t0"])
        let revision = store.roomSyncRevision(room.id)
        precondition(store.restoreRoom(room, messages: lines))
        precondition(store.roomSyncRevision(room.id) == revision)
        let extra = BotRoomMessage(id: "extra", roomId: room.id, senderKind: .person,
                                   senderId: "user", senderName: "User", text: "new")
        let conflict = BotRoomMessage(id: lines[1].id, roomId: room.id, senderKind: .person,
                                      senderId: "user", senderName: "User", text: "changed")
        precondition(!store.restoreRoom(room, messages: [extra, conflict]))
        precondition(store.roomTrigger(roomId: room.id, messageId: extra.id) == nil)
        precondition(store.roomSyncRevision(room.id) == revision)
        store.exec("CREATE TEMP TRIGGER fail_stamp BEFORE UPDATE OF updated_at ON bot_rooms BEGIN SELECT RAISE(ABORT,'timestamp'); END")
        precondition(!store.restoreRoom(room, messages: [extra]))
        precondition(store.roomSyncRevision(room.id) == revision)
        store.exec("DROP TRIGGER fail_stamp")

        // Malformed attachment metadata must not be backed up as a valid
        // empty attachment list. The local conversation can still be read.
        store.exec("UPDATE bot_room_messages SET attachments_json = '{' WHERE id = 't0'")
        precondition(store.listRoomMessages(roomId: room.id, limit: 1).last?.text == lines[0].text)
        precondition(store.roomArchive(roomId: room.id) == nil)
        precondition(!store.restoreRoom(room, messages: lines))
        store.exec("UPDATE bot_room_messages SET attachments_json = '[]' WHERE id = 't0'")

        // The legacy column may be migrated inside a rolled-back transaction.
        // A subsequent read must retry the migration on this connection.
        store.exec("ALTER TABLE bot_room_messages RENAME COLUMN attachments_json TO legacy_attachments")
        store.exec("SAVEPOINT upgrade")
        precondition(store.roomTrigger(roomId: room.id, messageId: "t0")?.attachments.isEmpty == true)
        store.exec("ROLLBACK TO upgrade; RELEASE upgrade")
        precondition(store.roomHistoryPage(roomId: room.id, containing: "t79", limit: 2)?.count == 2)

        // Interrupt after the cursor produced its first row. A prefix of the
        // archive must be discarded just like a failed statement preparation.
        precondition(sqlite3_trace_v2(store.db, UInt32(SQLITE_TRACE_ROW), { _, _, raw, _ in
            let stmt = OpaquePointer(raw)
            if let sql = sqlite3_sql(stmt), String(cString: sql).contains("FROM bot_room_messages") {
                sqlite3_progress_handler(sqlite3_db_handle(stmt), 1, { _ in 1 }, nil)
            }
            return 0
        }, nil) == SQLITE_OK)
        precondition(store.roomArchive(roomId: room.id) == nil)
        sqlite3_progress_handler(store.db, 0, nil, nil)
        sqlite3_trace_v2(store.db, 0, nil, nil)
        precondition(store.roomArchive(roomId: room.id)?.messages.count == lines.count)

        // An unreadable transcript must never produce an empty cloud snapshot.
        precondition(sqlite3_set_authorizer(store.db, { _, action, table, _, _, _ in
            if action == SQLITE_READ, let table, String(cString: table) == "bot_room_messages" { return SQLITE_DENY }
            return SQLITE_OK
        }, nil) == SQLITE_OK)
        defer { sqlite3_set_authorizer(store.db, nil, nil) }
        precondition(store.roomArchive(roomId: room.id) == nil)
        do { _ = try store.roomDocument(room.id); fatalError("unexpected empty cloud transcript") }
        catch RoomSyncDocument.Conflict.inconsistentHistory {}
        print("Room batch writes, equal timestamps, rollback and read failures passed.")
    }

    #if ROOM_IMPORT_TESTS
    static func roomImportChecks(_ root: URL) async throws {
        let store = ChatStore.shared
        let dir = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let damaged = BotRoom(id: "r1", name: "Damaged", memberBotIds: ["a"])
        let intact = BotRoom(id: "r2", name: "Intact", memberBotIds: ["b"])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        func row<T: Codable>(_ type: String, _ value: T) throws -> Data {
            var data = try encoder.encode(BackupRecordEnvelope(t: type, d: value))
            data.append(0x0A)
            return data
        }
        func message(_ room: BotRoom, _ id: String) throws -> Data {
            try row("RoomMessageV1", BotRoomMessage(id: id, roomId: room.id, senderKind: .person,
                senderId: "user", senderName: "User", text: "Test \(id)"))
        }
        let rooms = try row("RoomV1", damaged) + row("RoomV1", intact)
        try rooms.write(to: dir.appendingPathComponent("rooms.jsonl"))
        let history = dir.appendingPathComponent("room_messages.jsonl")
        let shard = dir.appendingPathComponent("room_messages-0002.jsonl")
        let first = try message(damaged, "m1") + message(intact, "m2")
        let last = try message(damaged, "m3")
        try first.write(to: history)
        try (last + Data("{".utf8)).write(to: shard)  // Truncated final row, unknown room.
        let importer = BackupImporter()
        let unknown = try await importer.importRooms(root: root, fileIndex: [])
        precondition(unknown.created.isEmpty && unknown.unreadable == 1 && unknown.skipped >= 2)
        precondition(unknown.historyFailure?.contains("room_messages.jsonl") == true)
        precondition(store.listRooms().isEmpty, "a bad shard created incomplete rooms")

        try last.write(to: shard)
        let bad = Data(#"{"d":{"roomId":"r1","id":"bad"}}"#.utf8)  // Only the owner is readable.
        try (first + bad + Data([0x0A])).write(to: history)
        let scoped = try await importer.importRooms(root: root, fileIndex: [])
        precondition(scoped.created == [intact.id] && scoped.unreadable == 1 && scoped.skipped >= 1)
        precondition(scoped.historyFailure?.contains("room_messages.jsonl") == true)
        precondition(store.getRoom(damaged.id) == nil && store.roomSyncRevision(damaged.id) == 0)
        precondition(store.listRoomMessages(roomId: intact.id).map(\.id) == ["m2"])

        try (first + message(damaged, "")).write(to: history)
        let invalid = try await importer.importRooms(root: root, fileIndex: [])
        precondition(invalid.created.isEmpty && invalid.unreadable == 1 && store.getRoom(damaged.id) == nil)
        // A staged file can also be truncated between records, without a decode error.
        do {
            _ = try store.restoreRoom(damaged, historyFile: shard, expectedMessages: 2)
            fatalError("truncated staged history")
        } catch BackupImporter.ImportError.unreadablePackage {}
        precondition(store.getRoom(damaged.id) == nil && store.roomTrigger(roomId: damaged.id, messageId: "m3") == nil)

        try first.write(to: history)
        let retry = try await importer.importRooms(root: root, fileIndex: [])
        precondition(retry.created == [damaged.id] && retry.imported == 3 && retry.unreadable == 0)
        precondition(retry.historyFailure == nil)
        precondition(store.listRoomMessages(roomId: damaged.id).map(\.id) == ["m1", "m3"])
        precondition(store.listRoomMessages(roomId: intact.id).map(\.id) == ["m2"])
        print("Damaged room history, isolation and clean retry passed.")
    }
    #endif

    static func main() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        #if canImport(CryptoKit)
        let original = Data(#"{"providers":[{"apiKey":"demo-key"}],"envVars":[{"value":"demo-token"}]}"#.utf8)
        let kdf = BackupCrypto.currentKDF(salt: BackupCrypto.makeSalt())
        let keys = try BackupCrypto.deriveKeys(passphrase: "fixture", kdf: kdf)
        let encrypted = try BackupCrypto.encryptData(original, key: keys.secretsKey, path: "secrets.json.enc")
        precondition(encrypted.range(of: Data("demo-key".utf8)) == nil)
        let member = temp.appendingPathComponent("secrets.json.enc")
        let restoredSecrets = temp.appendingPathComponent("secrets.json")
        try encrypted.write(to: member)
        try BackupCrypto.decryptFile(at: member, to: restoredSecrets, key: keys.secretsKey, path: "secrets.json.enc")
        let readBack = try Data(contentsOf: restoredSecrets)
        precondition(readBack == original)
        #endif
        let scope = BackupCredentialScope(categories: [.environmentVariables], includeCredentials: true)
        precondition(scope.environment && !scope.mcp && !scope.providers)
        precondition(BackupCredentialScope.requiresPassphrase(categories: [.providers], includeCredentials: true))
        precondition(!BackupCredentialScope.requiresPassphrase(categories: Set(BackupCategory.backupable), includeCredentials: false))
        let scrubbed = try BackupCredentialScope.redactedMCP(["mcpServers": ["demo": [
            "url": "secret-endpoint", "env": ["TOKEN": "secret-token"], "headers": ["X-Key": "secret-key"],
            "args": ["secret-argument"], "futureTransportField": "secret", "enabled": true
        ]]])
        let data = try BackupCredentialScope.canonicalJSON(scrubbed)
        precondition(String(decoding: data, as: UTF8.self) == #"{"mcpServers":{"demo":{"enabled":false}}}"#)
        var file = BotRoomAttachment(kind: .file, fileName: "doc", mimeType: "text/plain", relativePath: "r/a.txt", fileSize: 1)
        precondition(BackupRoomArchive.attachmentPath(roomId: "r", attachment: file) == "rooms/r/a.txt")
        for path in ["r/../f", "other/a", "/etc", "r/.", "r/a\\b"] {
            file.relativePath = path
            precondition(BackupRoomArchive.attachmentPath(roomId: "r", attachment: file) == nil)
        }
        print("Backup credential scope, redaction and room paths passed.")
        let schema = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        try rosterChecks(schema)
        try historyChecks(schema)
        #if ROOM_IMPORT_TESTS
        try await roomImportChecks(temp)
        #endif
        let store = ChatStore(schema: schema)
        let room = BotRoom(name: "Research", memberBotIds: ["b", "a"])
        precondition(store.upsertRoom(room))
        let m = BotRoomMessage(roomId: room.id, senderKind: .person, senderId: "user", senderName: "U", text: "Compare")
        store.exec("CREATE TEMP TRIGGER reject BEFORE INSERT ON bot_room_deliveries BEGIN SELECT RAISE(ABORT, 'test'); END")
        precondition(!store.commitRoomPost(m, in: room, targets: ["a","b"]))
        precondition(store.listRoomMessages(roomId: room.id).isEmpty)
        store.exec("DROP TRIGGER reject")
        precondition(store.commitRoomPost(m, in: room, targets: ["a","b"]))
        precondition(!store.appendRoomMessage(m))
        precondition(store.claimRoomDelivery(messageId: m.id, botId: "a"))
        store.recoverRoomDeliveries()
        let pending = store.roomDeliveries()
        precondition(pending.first { $0.botId == "b" }?.state == .unstarted)
        let interrupted = pending.first { $0.botId == "a" }!
        precondition(interrupted.state == .interrupted)
        precondition(store.retryRoomDelivery(interrupted)?.id == m.id)
        precondition(store.retryRoomDelivery(interrupted) == nil)
        store.finishRoomDelivery(messageId: m.id, botId: "a", failure: "timeout")
        precondition(store.getRoom(room.id)?.deliveries.contains { $0.state == .failed } == true)
        var changed = room
        changed.memberBotIds = ["a"]
        precondition(store.upsertRoom(changed))
        precondition(!store.updateLiveRoom(room))
        precondition(!store.canRunRoomTurn(roomId: room.id, botId: "b"))
        precondition(!store.appendRoomMessage(BotRoomMessage(roomId: room.id, senderKind: .bot, senderId: "b", senderName: "Peer", text: "late")))
        precondition(store.roomDeliveries().count == 1)
        for index in 1...200 {
            let line = BotRoomMessage(roomId: room.id, senderKind: .person, senderId: "user",
                senderName: "U", text: "\(index)", createdAt: m.createdAt)
            precondition(store.appendRoomMessage(line))
        }
        precondition(store.listRoomMessages(roomId: room.id, limit: 200).first?.text == "1")
        precondition(store.roomHistoryPage(roomId: room.id, containing: m.id)?.first?.id == m.id)
        let archive = store.roomArchive(roomId: room.id)!
        let restored = ChatStore(schema: schema)
        precondition(restored.restoreRoom(archive.room, messages: archive.messages))
        precondition(restored.restoreRoom(archive.room, messages: archive.messages))
        precondition(restored.listRoomMessages(roomId: room.id, limit: 500).count == 201)
        precondition(restored.roomDeliveries().isEmpty)
        store.exec("CREATE TEMP TRIGGER keep BEFORE DELETE ON bot_rooms BEGIN SELECT RAISE(ABORT,'test'); END")
        precondition(!store.deleteRoom(room.id))
        precondition(store.listRoomMessages(roomId: room.id, limit: 500).count == 201)
        store.exec("DROP TRIGGER keep")
        precondition(store.deleteRoom(room.id))
        precondition(!store.upsertRoom(room))
        precondition(!store.appendRoomMessage(m))
        precondition(store.roomDeliveries().isEmpty)
        let a = BotProfile(id: "a", name: "Peer", approvalMode: .full)
        let b = BotProfile(id: "b", name: "Peer", approvalMode: .full)
        let first = RoomSyncDocument(room: room, profiles: [a,b], messages: [m], editedAt: 1)
        precondition(first.members.map(\.id) == ["b", "a"])
        let later = BotRoomMessage(roomId: room.id, senderKind: .person, senderId: "user", senderName: "U", text: "New")
        let second = RoomSyncDocument(room: changed, profiles: [a], messages: [later], editedAt: 2)
        let combined = try first.merged(with: second)
        precondition(combined.room.memberBotIds == ["a"])
        precondition(combined.messages.map(\.id) == [m.id, later.id])
        precondition(combined.members.first?.profile.approvalMode == .ask)
        let peer = ChatStore(schema: schema)
        try peer.receiveRoomDocument(combined, replacing: nil)
        let snapshot = try peer.roomDocument(room.id)!
        precondition(snapshot.messages.count == 2 && snapshot.room.memberBotIds == ["a"])
        let revision = peer.roomSyncRevision(room.id)
        precondition(revision > 0)
        precondition(peer.roomCloudCheckpoint(room.id, account: "account-a") == nil)
        peer.markRoomSynced(room.id, account: "account-a", version: "v1", revision: revision, filePolicy: "files-on")
        let checkpointA = peer.roomCloudCheckpoint(room.id, account: "account-a")!
        precondition(checkpointA.version == "v1" && checkpointA.revision == revision)
        precondition(checkpointA.filePolicy == "files-on" && checkpointA.verifiedAt > 0)
        precondition(peer.roomCloudCheckpoint(room.id, account: "account-b") == nil)
        peer.markRoomSynced(room.id, account: "account-b", version: "v2", revision: revision, filePolicy: "files-off")
        let checkpointB = peer.roomCloudCheckpoint(room.id, account: "account-b")!
        precondition(checkpointB.version == "v2" && checkpointB.revision == revision && checkpointB.filePolicy == "files-off")
        precondition(peer.roomCloudCheckpoint(room.id, account: "account-a")?.version == "v1")
        let offline = BotRoomMessage(roomId: room.id, senderKind: .person, senderId: "user", senderName: "U", text: "Offline")
        precondition(peer.appendRoomMessage(offline))
        precondition(peer.roomSyncRevision(room.id) > revision)
        precondition(peer.roomCloudCheckpoint(room.id, account: "account-a")?.revision == revision)
        precondition(peer.roomCloudCheckpoint(room.id, account: "account-b")?.revision == revision)
        do { try peer.applyCloudDeletion(room.id, expected: snapshot); fatalError("stale deletion") }
        catch RoomSyncDocument.Conflict.changedLocally {}
        do { try peer.receiveRoomDocument(combined, replacing: snapshot); fatalError("stale merge") }
        catch RoomSyncDocument.Conflict.changedLocally {}
        precondition(peer.getRoom(room.id) != nil)
        precondition(peer.roomBackupInventory()?.rooms == 1)
        file.relativePath = room.id + "/test.txt"
        precondition(peer.appendRoomMessage(BotRoomMessage(roomId: room.id, senderKind: .person,
            senderId: "user", senderName: "U", text: "", attachments: [file])))
        precondition(peer.roomBackupInventory()?.attachments == 1)
        let again = try combined.merged(with: first)
        precondition(again == combined)
        let duplicate = BotRoomMessage(id: m.id, roomId: room.id, senderKind: .person,
            senderId: "user", senderName: "U", text: "different")
        let conflicting = RoomSyncDocument(room: room, profiles: [a,b], messages: [duplicate], editedAt: 1)
        do { _ = try combined.merged(with: conflicting); fatalError("conflicting IDs must fail closed") }
        catch RoomSyncDocument.Conflict.inconsistentHistory {}
        print("Room SQLite, delivery recovery, search pagination and restore checks passed.")
    }
}
