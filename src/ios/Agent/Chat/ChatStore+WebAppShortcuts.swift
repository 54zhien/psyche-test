import Foundation
import SQLite3

extension ChatStore {
    func webAppShortcut(id: String) -> WebAppShortcut? {
        webAppShortcuts(id: id).first
    }

    func webAppShortcuts(id: String? = nil) -> [WebAppShortcut] {
        let sql = """
            SELECT id, html_path, path_scope, scope_context, title,
                   icon_ref, icon_cache_path, created_at, source_session_id
              FROM webapp_shortcuts
            """ + (id == nil ? " ORDER BY created_at DESC" : " WHERE id = ?")
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        if let id { bindText(stmt, index: 1, value: id) }
        var result = [WebAppShortcut]()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let row = decodeWebAppShortcutRow(stmt) { result.append(row) }
        }
        return result
    }

    /// Keep the same ID when a page is saved again so pinned shortcuts keep working.
    func saveWebAppShortcut(_ page: WebAppShortcut) -> String? {
        let sql = """
            INSERT OR REPLACE INTO webapp_shortcuts
                (id, html_path, path_scope, scope_context, title,
                 icon_ref, icon_cache_path, created_at, source_session_id)
            VALUES (
                COALESCE((SELECT id FROM webapp_shortcuts
                           WHERE html_path = ?2 AND path_scope = ?3
                             AND scope_context IS ?4 AND source_session_id IS ?9
                           ORDER BY created_at DESC LIMIT 1), ?1),
                ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9
            )
            RETURNING id
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        bindText(stmt, index: 1, value: page.id)
        bindText(stmt, index: 2, value: page.htmlPath)
        bindText(stmt, index: 3, value: page.pathScope.rawValue)
        bindOptionalText(stmt, index: 4, value: page.scopeContext)
        bindText(stmt, index: 5, value: page.title)
        bindText(stmt, index: 6, value: page.iconRef.encoded)
        bindOptionalText(stmt, index: 7, value: page.iconCachePath)
        sqlite3_bind_double(stmt, 8, page.createdAt.timeIntervalSince1970)
        bindOptionalText(stmt, index: 9, value: page.sourceSessionId)
        guard sqlite3_step(stmt) == SQLITE_ROW, let value = sqlite3_column_text(stmt, 0) else { return nil }
        let id = String(cString: value)
        return sqlite3_step(stmt) == SQLITE_DONE ? id : nil
    }

    private func decodeWebAppShortcutRow(_ stmt: OpaquePointer?) -> WebAppShortcut? {
        func text(_ index: Int32) -> String? {
            sqlite3_column_text(stmt, index).map { String(cString: $0) }
        }
        guard let id = text(0), let path = text(1), let rawScope = text(2),
              let scope = WebAppPathScope(rawValue: rawScope),
              let title = text(4), let icon = text(5) else { return nil }
        return WebAppShortcut(
            id: id, htmlPath: path, pathScope: scope, scopeContext: text(3),
            title: title, iconRef: WebAppIconRef(encoded: icon), iconCachePath: text(6),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7)),
            sourceSessionId: text(8)
        )
    }
}
