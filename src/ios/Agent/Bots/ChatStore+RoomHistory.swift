import Foundation
import SQLite3

extension ChatStore {
    /// A cursor uses the same timestamp and insertion order as the room's
    /// latest-page query. Missing cursors return nil, including deleted hits.
    func roomHistoryPage(roomId: String, containing id: String, limit: Int = 200) -> [BotRoomMessage]? {
        roomHistoryPage(roomId: roomId, cursor: id, direction: .including, limit: limit)
    }

    func roomHistoryPage(roomId: String, before id: String, limit: Int = 200) -> [BotRoomMessage]? {
        roomHistoryPage(roomId: roomId, cursor: id, direction: .before, limit: limit)
    }

    func roomHistoryPage(roomId: String, after id: String, limit: Int = 200) -> [BotRoomMessage]? {
        roomHistoryPage(roomId: roomId, cursor: id, direction: .after, limit: limit)
    }

    private enum RoomHistoryDirection { case including, before, after }

    private func roomHistoryPage(roomId: String, cursor: String, direction: RoomHistoryDirection,
                                 limit: Int) -> [BotRoomMessage]? {
        ensureRoomMessageAttachmentsColumn()
        var cursorStmt: OpaquePointer?
        defer { sqlite3_finalize(cursorStmt) }
        guard sqlite3_prepare_v2(db, "SELECT created_at, rowid FROM bot_room_messages WHERE room_id = ? AND id = ?", -1, &cursorStmt, nil) == SQLITE_OK else { return nil }
        bindText(cursorStmt, index: 1, value: roomId)
        bindText(cursorStmt, index: 2, value: cursor)
        guard sqlite3_step(cursorStmt) == SQLITE_ROW else { return nil }
        let date = sqlite3_column_double(cursorStmt, 0)
        let rowID = sqlite3_column_int64(cursorStmt, 1)
        let comparison: String
        switch direction {
        case .including: comparison = ">="
        case .before: comparison = "<"
        case .after: comparison = ">"
        }
        let order = direction == .before ? "DESC" : "ASC"
        let sql = """
            SELECT \(Self.roomMessageSelectColumns)
            FROM bot_room_messages
            WHERE room_id = ? AND (created_at, rowid) \(comparison) (?, ?)
            ORDER BY created_at \(order), rowid \(order) LIMIT ?
            """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        bindText(stmt, index: 1, value: roomId)
        sqlite3_bind_double(stmt, 2, date)
        sqlite3_bind_int64(stmt, 3, rowID)
        sqlite3_bind_int(stmt, 4, Int32(max(1, min(limit, 10_000))))
        return readRoomRows(stmt, newestFirst: direction == .before)
    }
}
