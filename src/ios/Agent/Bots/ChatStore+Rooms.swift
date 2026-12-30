//  SQLite CRUD & queries for `bot_rooms`, `bot_room_members`, and
//  `bot_room_messages` (extension on `ChatStore` living inside the
//  synchronized `Agent/Bots/` group).

import Foundation
import SQLite3
import os.log

private let logger = AppLogger(category: "ChatStore")

extension ChatStore {
    private static let roomSelectColumns = """
        id, name, topic, icon, default_responder_json, turns_per_member,
        holds_json, post_budget_json, pinned_at, created_at, updated_at,
        room_settings_json
        """

    static let roomMessageSelectColumns = """
        id, room_id, sender_kind, sender_id, sender_name, text,
        mentioned_bot_ids_json, pass_index, created_at, attachments_json
        """

    // SQLite already caches this metadata on each connection. Avoid preparing
    // a PRAGMA and walking every column on every lookup. A rolled-back ALTER
    // or a replaced database will be checked against the actual schema.
    private func ensureRoomColumn(table: String, column: String, declaration: String) {
        guard let db, sqlite3_table_column_metadata(db, "main", table, column, nil, nil, nil, nil, nil) != SQLITE_OK else { return }
        let sql = "ALTER TABLE \(table) ADD COLUMN \(column) \(declaration)"
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            logger.error("[Rooms] \(column) migration failed: \(String(cString: sqlite3_errmsg(db)))")
        }
    }

    private func ensureRoomSettingsColumn() {
        ensureRoomColumn(table: "bot_rooms", column: "room_settings_json", declaration: "TEXT")
    }

    func ensureRoomMessageAttachmentsColumn() {
        ensureRoomColumn(table: "bot_room_messages", column: "attachments_json",
                         declaration: "TEXT NOT NULL DEFAULT '[]'")
    }

    // MARK: - Room Reads

    func listRooms() -> [BotRoom] {
        ensureRoomSettingsColumn()
        let sql = """
            SELECT \(Self.roomSelectColumns)
            FROM bot_rooms
            ORDER BY (pinned_at IS NOT NULL) DESC, pinned_at DESC, updated_at DESC
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let err = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            logger.error("[Rooms] listRooms prepare failed: \(err)")
            sqlite3_finalize(stmt)
            return []
        }

        var rawRooms: [BotRoom] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let room = decodeRoomRow(stmt, memberBotIds: []) {
                rawRooms.append(room)
            }
        }
        sqlite3_finalize(stmt)

        guard !rawRooms.isEmpty else { return [] }
        guard let membersByRoom = allRoomMembersByRoomId() else {
            // Retry interrupted bulk reads individually. Keep the room IDs
            // visible so the exporter still performs its checked read.
            return rawRooms.map { getRoom($0.id) ?? $0 }
        }
        let work = Dictionary(grouping: roomDeliveries(), by: \.roomId)
        return rawRooms.map { room in
            var hydrated = room
            hydrated.deliveries = work[room.id] ?? []
            hydrated.memberBotIds = membersByRoom[room.id] ?? []
            return hydrated
        }
    }

    func getRoom(_ id: String) -> BotRoom? {
        guard var room = try? checkedRoomWithMembers(id) else { return nil }
        room.deliveries = roomDeliveries(roomId: id)
        return room
    }

    /// Only a successful lookup with no matching row means the room is absent.
    func checkedRoomWithMembers(_ id: String) throws -> BotRoom? {
        ensureRoomSettingsColumn()
        let sql = """
            SELECT \(Self.roomSelectColumns)
            FROM bot_rooms
            WHERE id = ?
            """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard let db, sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw RoomSyncDocument.Conflict.inconsistentHistory
        }
        bindText(stmt, index: 1, value: id)
        let step = sqlite3_step(stmt)
        if step == SQLITE_DONE { return nil }
        guard step == SQLITE_ROW, var room = decodeRoomRow(stmt, memberBotIds: []),
              sqlite3_step(stmt) == SQLITE_DONE else {
            throw RoomSyncDocument.Conflict.inconsistentHistory
        }
        room.memberBotIds = try listRoomMemberIds(roomId: room.id)
        return room
    }

    // MARK: - Room Writes

    /// The room and its complete roster are one write. Recheck membership
    /// inside the transaction because a Bot can become private or disappear
    /// while a picker or a background turn still holds its previous profile.
    @discardableResult
    func upsertRoom(_ room: BotRoom) -> Bool {
        guard let db, !room.memberBotIds.isEmpty,
              let defaultResponderJSON = Self.encodeRoomJSON(room.defaultResponder),
              let holdsJSON = Self.encodeRoomJSON(room.holds),
              let postBudgetJSON = Self.encodeRoomJSON(room.postBudget),
              let settingsJSON = Self.encodeRoomJSON(BotRoomSettingsPayload(room: room)) else { return false }
        ensureRoomSettingsColumn()
        let sanitizedTurns = BotRoomEngine.sanitizedTurnsPerMember(room.turnsPerMember)

        guard sqlite3_exec(db, "SAVEPOINT upsert_bot_room", nil, nil, nil) == SQLITE_OK else {
            logger.error("[Rooms] Could not start room write: \(String(cString: sqlite3_errmsg(db)))")
            return false
        }
        var stmt: OpaquePointer?
        var delete: OpaquePointer?
        var member: OpaquePointer?
        var committed = false
        var memberUnavailable = false
        defer {
            // Finalization can clear SQLite's diagnostic for the failed step.
            let error = committed ? nil : String(cString: sqlite3_errmsg(db))
            sqlite3_finalize(member)
            sqlite3_finalize(delete)
            sqlite3_finalize(stmt)
            if let error {
                sqlite3_exec(db, "ROLLBACK TO upsert_bot_room", nil, nil, nil)
                sqlite3_exec(db, "RELEASE upsert_bot_room", nil, nil, nil)
                let reason = memberUnavailable ? "member is missing or private" : error
                logger.error("[Rooms] Could not save room or roster \(room.id): \(reason)")
            }
        }

        let upsertSQL = """
            INSERT INTO bot_rooms (
                \(Self.roomSelectColumns)
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                topic = excluded.topic,
                icon = excluded.icon,
                default_responder_json = excluded.default_responder_json,
                turns_per_member = excluded.turns_per_member,
                holds_json = excluded.holds_json,
                post_budget_json = excluded.post_budget_json,
                pinned_at = excluded.pinned_at,
                updated_at = excluded.updated_at,
                room_settings_json = excluded.room_settings_json
            """

        guard sqlite3_prepare_v2(db, upsertSQL, -1, &stmt, nil) == SQLITE_OK else { return false }
        bindText(stmt, index: 1, value: room.id)
        bindText(stmt, index: 2, value: room.name)
        bindText(stmt, index: 3, value: room.topic)
        bindText(stmt, index: 4, value: room.icon)
        bindText(stmt, index: 5, value: defaultResponderJSON)
        sqlite3_bind_int(stmt, 6, Int32(sanitizedTurns))
        bindText(stmt, index: 7, value: holdsJSON)
        bindText(stmt, index: 8, value: postBudgetJSON)
        bindOptionalRoomDouble(stmt, index: 9, value: room.pinnedAt?.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 10, room.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 11, room.updatedAt.timeIntervalSince1970)
        bindText(stmt, index: 12, value: settingsJSON)
        guard sqlite3_step(stmt) == SQLITE_DONE, sqlite3_changes(db) == 1 else { return false }

        let clearSQL = "DELETE FROM bot_room_members WHERE room_id = ?"
        guard sqlite3_prepare_v2(db, clearSQL, -1, &delete, nil) == SQLITE_OK else { return false }
        bindText(delete, index: 1, value: room.id)
        guard sqlite3_step(delete) == SQLITE_DONE else { return false }

        let insertMemberSQL = """
            INSERT INTO bot_room_members (room_id, bot_id, sort_order, joined_at)
            SELECT ?1, id, ?3, ?4 FROM bots WHERE id = ?2 AND is_private = 0
            """
        guard sqlite3_prepare_v2(db, insertMemberSQL, -1, &member, nil) == SQLITE_OK else { return false }
        bindText(member, index: 1, value: room.id)
        sqlite3_bind_double(member, 4, room.updatedAt.timeIntervalSince1970)
        for (index, botId) in room.memberBotIds.enumerated() {
            bindText(member, index: 2, value: botId)
            sqlite3_bind_int64(member, 3, Int64(index))
            guard sqlite3_step(member) == SQLITE_DONE else { return false }
            guard sqlite3_changes(db) == 1 else {
                memberUnavailable = true
                return false
            }
            guard sqlite3_reset(member) == SQLITE_OK else { return false }
        }
        guard roomWrite("""
            DELETE FROM bot_room_deliveries WHERE room_id = ?1 AND bot_id NOT IN
                (SELECT bot_id FROM bot_room_members WHERE room_id = ?1)
            """, [room.id]) else { return false }
        committed = sqlite3_exec(db, "RELEASE upsert_bot_room", nil, nil, nil) == SQLITE_OK
        return committed
    }

    @discardableResult
    func deleteRoom(_ id: String) -> Bool {
        guard getRoom(id) != nil else { return false }
        let workers = allSessionIds().filter { sid in
            guard sid.hasPrefix("room-\(id)-"), let session = getSession(sid),
                  session.source == "room", let bot = session.botId else { return false }
            return BotRoom.roomId(sessionId: sid, botId: bot) == id
        }
        guard roomTransaction({
            roomWrite("DELETE FROM bot_room_messages WHERE room_id = ?", [id])
                && roomWrite("DELETE FROM bot_room_members WHERE room_id = ?", [id])
                && roomWrite("DELETE FROM bot_rooms WHERE id = ?", [id], changed: true)
        }) else { return false }
        // File cleanup is irreversible. Only run the session deletion funnel after commit.
        for sid in workers where !sid.contains("/") && !sid.contains("\\") {
            deleteSession(sid)
        }
        BotRoomAttachmentStorage.removeRoomDirectory(forRoomId: id)
        return true
    }

    /// Evicts `botId` from every room's member roster, holds, and default
    /// responder pointer (called when a Bot is deleted or marked Private).
    func removeBotFromAllRooms(_ botId: String) {
        exec("SAVEPOINT remove_bot_from_rooms")

        var affectedRoomIds: [String] = []
        var qStmt: OpaquePointer?
        if sqlite3_prepare_v2(
            db,
            "SELECT room_id FROM bot_room_members WHERE bot_id = ?",
            -1, &qStmt, nil
        ) == SQLITE_OK {
            bindText(qStmt, index: 1, value: botId)
            while sqlite3_step(qStmt) == SQLITE_ROW {
                let rid = Self.colText(qStmt, 0)
                if !rid.isEmpty { affectedRoomIds.append(rid) }
            }
        }
        sqlite3_finalize(qStmt)

        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(
            db,
            "DELETE FROM bot_room_members WHERE bot_id = ?",
            -1, &delStmt, nil
        ) == SQLITE_OK {
            bindText(delStmt, index: 1, value: botId)
            sqlite3_step(delStmt)
        }
        sqlite3_finalize(delStmt)

        for roomId in affectedRoomIds {
            stampRoomEdit(roomId)
            guard var room = getRoom(roomId) else { continue }
            var changed = false
            if room.holds.removeValue(forKey: botId) != nil {
                changed = true
            }
            switch room.defaultResponder {
            case .member(let id) where id == botId,
                 .auto(let id?) where id == botId:
                room.defaultResponder = .auto(fallbackBotId: nil)
                changed = true
            default:
                break
            }
            if room.steerAddressee == botId {
                room.steerAddressee = nil
                changed = true
            }
            if room.turnLevel != nil || room.turnBudget != nil {
                room.turnLevel = nil
                room.turnBudget = nil
                changed = true
            }
            if room.threadClosedByBotId == botId {
                room.threadClosedByBotId = nil
                room.threadClosedByName = nil
                changed = true
            }
            if var pointed = room.pointed, pointed.blocks.removeValue(forKey: botId) != nil {
                room.pointed = pointed.isEmpty ? nil : pointed
                changed = true
            }
            if changed {
                room.updatedAt = Date()
                let defaultResponderJSON = Self.encodeRoomJSON(room.defaultResponder) ?? "{\"auto\":{}}"
                let holdsJSON = Self.encodeRoomJSON(room.holds) ?? "{}"
                let settingsJSON = Self.encodeRoomJSON(BotRoomSettingsPayload(room: room)) ?? "{}"
                var uStmt: OpaquePointer?
                if sqlite3_prepare_v2(
                    db,
                    "UPDATE bot_rooms SET default_responder_json = ?, holds_json = ?, room_settings_json = ?, updated_at = ? WHERE id = ?",
                    -1, &uStmt, nil
                ) == SQLITE_OK {
                    bindText(uStmt, index: 1, value: defaultResponderJSON)
                    bindText(uStmt, index: 2, value: holdsJSON)
                    bindText(uStmt, index: 3, value: settingsJSON)
                    sqlite3_bind_double(uStmt, 4, room.updatedAt.timeIntervalSince1970)
                    bindText(uStmt, index: 5, value: room.id)
                    sqlite3_step(uStmt)
                }
                sqlite3_finalize(uStmt)
            }
        }

        _ = roomWrite("DELETE FROM bot_room_deliveries WHERE bot_id = ?", [botId])
        exec("RELEASE remove_bot_from_rooms")
    }

    // MARK: - Room Messages

    @discardableResult
    func appendRoomMessage(_ message: BotRoomMessage, pending: [String] = [],
                           allowMainPost: Bool = false) -> Bool {
        guard !Task.isCancelled, let room = getRoom(message.roomId) else { return false }
        if message.senderKind == .bot {
            guard let bot = getBot(message.senderId), !bot.isPrivate,
                  room.memberBotIds.contains(bot.id) || (allowMainPost && bot.isMain) else { return false }
        }
        let targets = Set(pending)
        guard targets.isSubset(of: room.memberBotIds) else { return false }
        return roomTransaction {
            guard insertRoomHistory(message) else { return false }
            for botId in targets {
                guard let bot = getBot(botId), !bot.isPrivate, room.holds[botId] == nil,
                      roomWrite("""
                        INSERT INTO bot_room_deliveries (message_id,bot_id,room_id,state,created_at)
                        VALUES (?,?,?,'queued',?)
                        """, [message.id, botId, room.id, String(message.createdAt.timeIntervalSince1970)])
                else { return false }
            }
            return true
        }
    }

    /// Counts references without loading message text or opening attachment files.
    func roomBackupInventory() -> (rooms: Int, attachments: Int)? {
        ensureRoomMessageAttachmentsColumn()
        let sql = """
            SELECT (SELECT count(*) FROM bot_rooms),
                   coalesce(sum(json_array_length(m.attachments_json)), 0)
            FROM bot_room_messages m JOIN bot_rooms r ON r.id = m.room_id
            WHERE m.attachments_json != '[]'
            """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return (Int(sqlite3_column_int64(stmt, 0)), Int(sqlite3_column_int64(stmt, 1)))
    }

    private static let roomTriggerSQL = """
        SELECT \(roomMessageSelectColumns) FROM bot_room_messages WHERE room_id = ? AND id = ?
        """

    private func insertRoomHistory(_ message: BotRoomMessage) -> Bool {
        var iterator = CollectionOfOne(message).makeIterator()
        return insertRoomHistory(roomId: message.roomId) { iterator.next() }
    }

    /// The caller owns the room savepoint. A restore can stream arbitrarily
    /// many records through one insert and one identity lookup. Only update
    /// the room timestamp once, using the newest *inserted* record.
    func insertRoomHistory(roomId: String, verifyExisting: Bool = false,
                           next: () throws -> BotRoomMessage?) rethrows -> Bool {
        guard var message = try next() else { return true }
        ensureRoomMessageAttachmentsColumn()
        let insertSQL = """
            INSERT INTO bot_room_messages (
                \(Self.roomMessageSelectColumns)
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """
        var stmt: OpaquePointer?
        var lookup: OpaquePointer?
        defer {
            sqlite3_finalize(lookup)
            sqlite3_finalize(stmt)
        }
        guard sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil) == SQLITE_OK else { return false }
        bindText(stmt, index: 2, value: roomId)
        if verifyExisting {
            guard sqlite3_prepare_v2(db, Self.roomTriggerSQL, -1, &lookup, nil) == SQLITE_OK else { return false }
            bindText(lookup, index: 1, value: roomId)
        }
        var newest: Double?
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        func insert(_ line: BotRoomMessage) -> Bool {
            guard line.roomId == roomId, !line.id.isEmpty, !Task.isCancelled else { return false }
            if let lookup {
                guard sqlite3_reset(lookup) == SQLITE_OK else { return false }
                bindText(lookup, index: 2, value: line.id)
                switch sqlite3_step(lookup) {
                case SQLITE_ROW:
                    guard let old = decodeRoomMessageRow(lookup, decoder: decoder) else { return false }
                    return old.senderKind == line.senderKind && old.senderId == line.senderId
                        && old.text == line.text && old.attachments == line.attachments
                case SQLITE_DONE: break
                default: return false
                }
            }
            guard sqlite3_reset(stmt) == SQLITE_OK,
                  let mentioned = Self.encodeRoomArray(line.mentionedBotIds, encoder: encoder),
                  let attachments = Self.encodeRoomArray(line.attachments, encoder: encoder) else { return false }
            let ts = line.createdAt.timeIntervalSince1970
            bindText(stmt, index: 1, value: line.id)
            bindText(stmt, index: 3, value: line.senderKind.rawValue)
            bindText(stmt, index: 4, value: line.senderId)
            bindText(stmt, index: 5, value: line.senderName)
            bindText(stmt, index: 6, value: line.text)
            bindText(stmt, index: 7, value: mentioned)
            sqlite3_bind_int64(stmt, 8, Int64(line.passIndex))
            sqlite3_bind_double(stmt, 9, ts)
            bindText(stmt, index: 10, value: attachments)
            guard sqlite3_step(stmt) == SQLITE_DONE else { return false }
            newest = max(newest ?? ts, ts)
            return true
        }
        while true {
            guard insert(message) else { return false }
            guard let following = try next() else { break }
            message = following
        }
        guard let newest else { return true }
        return roomWrite("UPDATE bot_rooms SET updated_at = MAX(updated_at, CAST(? AS REAL)) WHERE id = ?",
                         [String(newest), roomId], changed: true)
    }

    private static func encodeRoomArray<T: Encodable>(_ values: [T], encoder: JSONEncoder) -> String? {
        if values.isEmpty { return "[]" }
        guard let data = try? encoder.encode(values) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    func roomTrigger(roomId: String, messageId: String) -> BotRoomMessage? {
        ensureRoomMessageAttachmentsColumn()
        let sql = Self.roomTriggerSQL
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        bindText(stmt, index: 1, value: roomId)
        bindText(stmt, index: 2, value: messageId)
        return sqlite3_step(stmt) == SQLITE_ROW ? decodeRoomMessageRow(stmt) : nil
    }

    /// Read the roster and its subtitles on the same ChatStore turn. The
    /// transcript, rather than a member's private execution session, owns
    /// the message that should be visible on Home.
    func roomRoster() -> (rooms: [BotRoom], previews: [String: String]?) {
        let rooms = listRooms()
        return (rooms, rooms.isEmpty ? [:] : latestRoomPreviews())
    }

    private func latestRoomPreviews() -> [String: String]? {
        ensureRoomMessageAttachmentsColumn()
        let sql = """
            SELECT r.id, m.sender_name, substr(ltrim(m.text, char(9,10,13,32)), 1, 512),
                   m.attachments_json, m.sender_kind
            FROM bot_rooms AS r
            JOIN bot_room_messages AS m ON m.rowid = (
                SELECT msg.rowid FROM bot_room_messages AS msg
                WHERE msg.room_id = r.id AND msg.sender_kind IN ('person', 'bot')
                  AND (trim(msg.text, char(9,10,13,32)) <> '' OR msg.attachments_json NOT IN ('', '[]'))
                ORDER BY msg.created_at DESC, msg.rowid DESC LIMIT 1
            )
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            logger.error("[Rooms] Cannot prepare roster previews: \(String(cString: sqlite3_errmsg(db)))")
            return nil
        }
        var result: [String: String] = [:]
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            defer { step = sqlite3_step(statement) }
            let text = Self.colText(statement, 2).trimmingCharacters(in: .whitespacesAndNewlines)
            let preview: String
            if !text.isEmpty {
                preview = String(text.prefix(256)).components(separatedBy: .newlines)
                    .filter { !$0.isEmpty }.joined(separator: " ")
            } else {
                let attachments = Self.decodeRoomJSON([BotRoomAttachment].self, from: Self.colText(statement, 3))
                guard let first = attachments?.first else { continue }
                switch first.kind {
                case .image: preview = "[\(AppLocalized("Image"))]"
                case .video: preview = "[\(AppLocalized("Video"))]"
                case .file: preview = "[\(AppLocalized("File"))] \(first.fileName)"
                }
            }
            let name = Self.colText(statement, 1)
            let sender = name == "User" && Self.colText(statement, 4) == "person" ? AppLocalized("You") : name
            result[Self.colText(statement, 0)] = sender.isEmpty ? preview : "\(sender): \(preview)"
        }
        guard step == SQLITE_DONE else {
            logger.error("[Rooms] Incomplete roster preview read (SQLite \(step))")
            return nil
        }
        return result
    }

    /// Return the latest page in display order. Scan the existing time index
    /// backwards and reverse the decoded items in place, so SQLite never has
    /// to build a second sort table with copies of every message body.
    func listRoomMessages(roomId: String, limit: Int = 100) -> [BotRoomMessage] {
        readRoomMessages(roomId: roomId, limit: limit) ?? []
    }

    /// An archive needs every row in insertion order for equal timestamps.
    /// An incomplete read is distinct from a room with no messages.
    func readRoomMessages(roomId: String, limit: Int? = nil) -> [BotRoomMessage]? {
        ensureRoomMessageAttachmentsColumn()
        let order = limit == nil ? "created_at, rowid" : "created_at DESC, rowid DESC LIMIT ?"
        let sql = """
            SELECT \(Self.roomMessageSelectColumns)
            FROM bot_room_messages WHERE room_id = ?
            ORDER BY \(order)
            """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        bindText(stmt, index: 1, value: roomId)
        if let limit { sqlite3_bind_int(stmt, 2, Int32(clamping: max(1, limit))) }
        return readRoomRows(stmt, newestFirst: limit != nil, archive: limit == nil)
    }

    func readRoomRows(_ stmt: OpaquePointer?, newestFirst: Bool, archive: Bool = false) -> [BotRoomMessage]? {
        let decoder = JSONDecoder()
        var messages: [BotRoomMessage] = []
        while !Task.isCancelled {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                if let message = decodeRoomMessageRow(stmt, decoder: decoder, requireComplete: archive) {
                    messages.append(message)
                } else if archive {
                    return nil
                }
            case SQLITE_DONE:
                if newestFirst { messages.reverse() }
                return messages
            default: return nil
            }
        }
        return nil
    }

    func lastHumanMessageTimestamp(roomId: String) -> TimeInterval? {
        let sql = """
            SELECT created_at
            FROM bot_room_messages
            WHERE room_id = ? AND sender_kind = 'person'
            ORDER BY created_at DESC, rowid DESC
            LIMIT 1
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            sqlite3_finalize(stmt)
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: roomId)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              sqlite3_column_type(stmt, 0) != SQLITE_NULL else {
            return nil
        }
        return sqlite3_column_double(stmt, 0)
    }

    // MARK: - Room Execution Session

    /// Ensures a dedicated per-(room, bot) execution session (`source = "room"`)
    /// so each Bot keeps its own continuous context inside `roomId` without
    /// colliding with other room members or overwriting its Main thread.
    @discardableResult
    func ensureBotRoomSession(
        botId: String,
        roomId: String,
        roomName: String,
        modelId: String
    ) -> ChatSession {
        let sessionId = BotRoom.sessionId(roomId: roomId, botId: botId)
        if let existing = getSession(sessionId) {
            return existing
        }

        invalidateSessionListCache()
        let now = Date()
        let title = roomName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Room"
            : "Room: \(roomName)"
        var session = ChatSession(
            id: sessionId,
            title: title,
            category: nil,
            modelId: modelId,
            createdAt: now,
            updatedAt: now,
            source: "room"
        )
        session.botId = botId
        session.segmentIndex = 1
        session.isArchivedSegment = false

        let globalMemoryEnabled = (UserDefaults.standard.object(forKey: "memory.global.enabled") as? Bool) ?? true
        let sql = """
            INSERT OR IGNORE INTO sessions (
                id, title, model_id, created_at, updated_at, source,
                memory_enabled, parent_session_id, parent_tool_use_id,
                bot_id, segment_index, is_archived_segment
            ) VALUES (?, ?, ?, ?, ?, ?, ?, NULL, NULL, ?, 1, 0)
            """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: session.id)
            bindOptionalText(stmt, index: 2, value: session.title)
            bindText(stmt, index: 3, value: session.modelId)
            sqlite3_bind_double(stmt, 4, now.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 5, now.timeIntervalSince1970)
            bindOptionalText(stmt, index: 6, value: "room")
            sqlite3_bind_int(stmt, 7, globalMemoryEnabled ? 1 : 0)
            bindText(stmt, index: 8, value: botId)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
        return getSession(sessionId) ?? session
    }

    // MARK: - Private Helpers

    private func allRoomMembersByRoomId() -> [String: [String]]? {
        let sql = "SELECT room_id, bot_id FROM bot_room_members ORDER BY sort_order ASC, joined_at ASC"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        var map: [String: [String]] = [:]
        var step = sqlite3_step(stmt)
        while step == SQLITE_ROW {
            let roomId = Self.colText(stmt, 0)
            let botId = Self.colText(stmt, 1)
            guard !roomId.isEmpty, !botId.isEmpty else { return nil }
            map[roomId, default: []].append(botId)
            step = sqlite3_step(stmt)
        }
        return step == SQLITE_DONE ? map : nil
    }

    private func listRoomMemberIds(roomId: String) throws -> [String] {
        let sql = "SELECT bot_id FROM bot_room_members WHERE room_id = ? ORDER BY sort_order ASC, joined_at ASC"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw RoomSyncDocument.Conflict.invalidMember
        }
        bindText(stmt, index: 1, value: roomId)
        var ids: [String] = []
        var step = sqlite3_step(stmt)
        while step == SQLITE_ROW {
            let id = Self.colText(stmt, 0)
            guard !id.isEmpty else { throw RoomSyncDocument.Conflict.invalidMember }
            ids.append(id)
            step = sqlite3_step(stmt)
        }
        guard step == SQLITE_DONE else { throw RoomSyncDocument.Conflict.invalidMember }
        return ids
    }

    private func decodeRoomRow(_ stmt: OpaquePointer?, memberBotIds: [String]) -> BotRoom? {
        guard let stmt else { return nil }
        let id = Self.colText(stmt, 0)
        guard !id.isEmpty else { return nil }

        let defaultResponder = Self.decodeRoomJSON(
            BotRoomDefaultResponder.self,
            from: Self.colText(stmt, 4)
        ) ?? .auto(fallbackBotId: nil)
        let turnsPerMember = BotRoomEngine.sanitizedTurnsPerMember(Int(sqlite3_column_int64(stmt, 5)))
        let holds = Self.decodeRoomJSON(
            [String: BotRoomHold].self,
            from: Self.colText(stmt, 6)
        ) ?? [:]
        let postBudget = Self.decodeRoomJSON(
            BotRoomPostBudget.self,
            from: Self.colText(stmt, 7)
        ) ?? .empty
        let pinnedAt: Date? = sqlite3_column_type(stmt, 8) != SQLITE_NULL
            ? Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8))
            : nil
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9))
        let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 10))

        var room = BotRoom(
            id: id,
            name: Self.colText(stmt, 1),
            topic: Self.colText(stmt, 2),
            icon: Self.colText(stmt, 3),
            memberBotIds: memberBotIds,
            defaultResponder: defaultResponder,
            turnsPerMember: turnsPerMember,
            holds: holds,
            postBudget: postBudget,
            pinnedAt: pinnedAt,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
        let settingsJSON = Self.colText(stmt, 11)
        if !settingsJSON.isEmpty,
           let payload = Self.decodeRoomJSON(BotRoomSettingsPayload.self, from: settingsJSON) {
            payload.applying(to: &room)
        }
        return room
    }

    private func decodeRoomMessageRow(_ stmt: OpaquePointer?, decoder: JSONDecoder = JSONDecoder(),
                                      requireComplete: Bool = true) -> BotRoomMessage? {
        guard let stmt else { return nil }
        let id = Self.colText(stmt, 0)
        guard !id.isEmpty else { return nil }
        let senderKind = BotRoomMessageSenderKind(rawValue: Self.colText(stmt, 2)) ?? .system
        // Most lines have neither mentions nor attachments. Skip both String
        // conversion and JSON decoding for the exact empty-array encoding.
        func array<T: Decodable>(_ column: Int32) -> [T]? {
            guard let bytes = sqlite3_column_text(stmt, column) else { return nil }
            let count = Int(sqlite3_column_bytes(stmt, column))
            if count == 2, bytes[0] == UInt8(ascii: "["), bytes[1] == UInt8(ascii: "]") { return [] }
            return try? decoder.decode([T].self, from: Data(bytes: bytes, count: count))
        }
        let mentionedBotIds: [String]? = array(6)
        let attachments: [BotRoomAttachment]? = array(9)
        // The UI can still display the text of a damaged record. A backup,
        // sync or replay cannot treat missing metadata as an empty list.
        if requireComplete && (mentionedBotIds == nil || attachments == nil) { return nil }

        return BotRoomMessage(
            id: id,
            roomId: Self.colText(stmt, 1),
            senderKind: senderKind,
            senderId: Self.colText(stmt, 3),
            senderName: Self.colText(stmt, 4),
            text: Self.colText(stmt, 5),
            mentionedBotIds: mentionedBotIds ?? [],
            passIndex: Int(sqlite3_column_int64(stmt, 7)),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8)),
            attachments: attachments ?? []
        )
    }

    private func bindOptionalRoomDouble(_ stmt: OpaquePointer?, index: Int32, value: TimeInterval?) {
        if let value {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private static func decodeRoomJSON<T: Decodable>(_ type: T.Type, from json: String) -> T? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func encodeRoomJSON<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
