//  ChatStore, session reads and small updates: the metadata / message queries
//  behind the agent's sessions tools (querySessionsMeta, searchMessages,
//  loadMessagePage), counts, scheduled-fire messages, getSession, and model /
//  title / pin updates.

import Foundation
import SQLite3
import SwiftAnthropic
import UIKit
import os.log

extension ChatStore {
    // MARK: - Sessions Get Tool

    /// Lightweight session metadata for the psyche-sessions-cli offload.
    struct SessionMeta {
        let id: String
        let title: String?
        let preview: String?
        let source: String?
        let startedAt: Date
        let lastActive: Date
        let messageCount: Int
    }

    /// ID and inclusive date filters shared by the two sessions-cli
    /// searches. Named columns are supplied by the caller, never the CLI.
    private struct SearchScope {
        let ids: [String]
        let start: Date?
        let end: Date?

        func predicate(id: String, date: String) -> String {
            var parts: [String] = []
            if !ids.isEmpty {
                let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
                parts.append("\(id) IN (\(marks))")
            }
            if start != nil { parts.append("\(date) >= ?") }
            if end != nil { parts.append("\(date) <= ?") }
            return parts.isEmpty ? "1" : parts.joined(separator: " AND ")
        }

        func bind(to stmt: OpaquePointer?, startingAt first: Int32) {
            var index = first
            for id in ids {
                sqlite3_bind_text(stmt, index, id, -1, ChatStore.sqliteTransient)
                index += 1
            }
            if let start {
                sqlite3_bind_double(stmt, index, start.timeIntervalSince1970)
                index += 1
            }
            if let end { sqlite3_bind_double(stmt, index, end.timeIntervalSince1970) }
        }
    }

    /// The CLI's AND rule applies to decoded text. A match in a key,
    /// tool ID or other opaque part never counts as a keyword.
    private static func messageSearchText(
        row: OpaquePointer?, prompt: OpaquePointer?, decoder: JSONDecoder
    ) -> String? {
        guard let parts = searchableParts(row: row, prompt: prompt, decoder: decoder) else { return nil }
        let texts = parts.compactMap { part -> String? in
            guard case .text(let raw) = part else { return nil }
            return visibleSearchText(raw)
        }
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }

    /// All keywords must match the title or a visible message in the
    /// session. Different words may occur in different messages.
    func querySessionsMeta(sessionIds: [String]? = nil, keywords: [String]? = nil, limit: Int = 100, startDate: Date? = nil, endDate: Date? = nil) -> [SessionMeta] {
        guard limit > 0, !Task.isCancelled else { return [] }
        let terms = (keywords ?? []).filter { !$0.isEmpty }
        let scope = SearchScope(ids: sessionIds ?? [], start: startDate, end: endDate)
        let sql = """
            SELECT s.id, s.title, s.source, s.created_at, s.updated_at
            FROM sessions s WHERE \(scope.predicate(id: "s.id", date: "s.updated_at"))
            ORDER BY s.updated_at DESC
            """
        let detailSQL = """
            SELECT (SELECT parts_json FROM messages WHERE session_id = ?1 AND role = 'user'
                    ORDER BY sort_order, created_at, id LIMIT 1),
                   (SELECT COUNT(*) FROM messages WHERE session_id = ?1)
            """
        var sessions: OpaquePointer?
        var messages: OpaquePointer?
        var prompt: OpaquePointer?
        var detail: OpaquePointer?
        defer {
            sqlite3_finalize(sessions)
            sqlite3_finalize(messages)
            sqlite3_finalize(prompt)
            sqlite3_finalize(detail)
        }
        guard sqlite3_prepare_v2(db, sql, -1, &sessions, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, detailSQL, -1, &detail, nil) == SQLITE_OK else { return [] }
        scope.bind(to: sessions, startingAt: 1)
        // A large AND query still checks every term, without generating an
        // unbounded OR expression for the optional candidate prefilter.
        let patterns = terms.count <= SearchKeywords.maxTerms ? SearchKeywords.candidatePatterns(terms) : []
        if !terms.isEmpty {
            let messagesSQL = """
                SELECT \(Self.searchColumns) FROM messages m
                WHERE m.session_id = ?\(patterns.count + 1)
                  AND \(SearchKeywords.anyLike("m.parts_json", termCount: patterns.count))
                  AND \(SearchKeywords.visibleCandidateSQL(patternCount: patterns.count, includeTools: false))
                """
            guard sqlite3_prepare_v2(db, messagesSQL, -1, &messages, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, Self.priorPromptSQL, -1, &prompt, nil) == SQLITE_OK else { return [] }
            bindSearchPatterns(patterns, to: messages)
        }

        sqlite3_progress_handler(db, 4_096, { _ in Task.isCancelled ? 1 : 0 }, nil)
        defer { sqlite3_progress_handler(db, 0, nil, nil) }
        let decoder = JSONDecoder()
        var results: [SessionMeta] = []
        while results.count < limit, !Task.isCancelled, sqlite3_step(sessions) == SQLITE_ROW {
            let id = Self.colText(sessions, 0)
            guard !id.isEmpty else { continue }
            let title = Self.colTextOpt(sessions, 1)
            var missing = terms.filter { title?.range(of: $0, options: .caseInsensitive) == nil }
            if !missing.isEmpty {
                defer { sqlite3_reset(messages) }
                bindText(messages, index: Int32(patterns.count + 1), value: id)
                while !missing.isEmpty, !Task.isCancelled, sqlite3_step(messages) == SQLITE_ROW {
                    guard let text = Self.messageSearchText(row: messages, prompt: prompt, decoder: decoder) else { continue }
                    missing.removeAll { text.range(of: $0, options: .caseInsensitive) != nil }
                }
                guard missing.isEmpty else { continue }
            }

            // Only read the first prompt and count messages for returned rows.
            defer { sqlite3_reset(detail) }
            bindText(detail, index: 1, value: id)
            guard sqlite3_step(detail) == SQLITE_ROW else { continue }
            let first = Self.decodeJSONColumn([ContentPart].self, from: detail, at: 0, using: decoder)
            let preview = first.flatMap { previewText(from: $0) }.map { String($0.prefix(60)) }
            results.append(SessionMeta(
                id: id, title: title, preview: preview, source: Self.colTextOpt(sessions, 2),
                startedAt: Date(timeIntervalSince1970: sqlite3_column_double(sessions, 3)),
                lastActive: Date(timeIntervalSince1970: sqlite3_column_double(sessions, 4)),
                messageCount: Int(sqlite3_column_int64(detail, 1))
            ))
        }
        return Task.isCancelled ? [] : results
    }

    /// Search messages across sessions, returning up to `limit` matching messages with keyword-context snippets (max 600 chars each).
    func searchMessages(sessionIds: [String]? = nil, keywords: [String], limit: Int = 50, startDate: Date? = nil, endDate: Date? = nil) -> [(sessionId: String, sessionTitle: String?, messageId: String, role: String, createdAt: Date, snippet: String)] {
        let terms = keywords.filter { !$0.isEmpty }
        guard limit > 0, !terms.isEmpty, !Task.isCancelled else { return [] }
        let scope = SearchScope(ids: sessionIds ?? [], start: startDate, end: endDate)
        // Any subset of the AND terms can narrow the scan. All of them are
        // checked against decoded text before accepting a hit.
        let patterns = SearchKeywords.candidatePatterns(Array(terms.prefix(SearchKeywords.maxTerms)))
        let rawMatches = patterns.indices.map { "m.parts_json LIKE ?\($0 + 1) ESCAPE '\\'" }
        let predicates = rawMatches + [scope.predicate(id: "m.session_id", date: "m.created_at")]
        // Don't send entire transcripts and tool outputs into SQLite's
        // sorter. Keep this read cursor open while loading matching rows.
        let sql = """
            SELECT m.rowid FROM messages m
            WHERE \(predicates.joined(separator: " AND "))
            ORDER BY m.created_at DESC, m.id DESC
            """
        let bodySQL = """
            SELECT \(Self.searchColumns), s.title
            FROM messages m LEFT JOIN sessions s ON s.id = m.session_id
            WHERE m.rowid = ?\(patterns.count + 1)
              AND \(SearchKeywords.visibleCandidateSQL(patternCount: patterns.count, includeTools: false))
            """
        var rows: OpaquePointer?
        var body: OpaquePointer?
        var prompt: OpaquePointer?
        defer {
            sqlite3_finalize(rows)
            sqlite3_finalize(body)
            sqlite3_finalize(prompt)
        }
        guard sqlite3_prepare_v2(db, sql, -1, &rows, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, bodySQL, -1, &body, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, Self.priorPromptSQL, -1, &prompt, nil) == SQLITE_OK else { return [] }
        bindSearchPatterns(patterns, to: rows)
        bindSearchPatterns(patterns, to: body)
        let next = Int32(patterns.count + 1)
        scope.bind(to: rows, startingAt: next)
        sqlite3_progress_handler(db, 4_096, { _ in Task.isCancelled ? 1 : 0 }, nil)
        defer { sqlite3_progress_handler(db, 0, nil, nil) }
        let decoder = JSONDecoder()
        var results: [(sessionId: String, sessionTitle: String?, messageId: String, role: String, createdAt: Date, snippet: String)] = []
        while results.count < limit, !Task.isCancelled, sqlite3_step(rows) == SQLITE_ROW {
            defer { sqlite3_reset(body) }
            guard sqlite3_bind_int64(body, next, sqlite3_column_int64(rows, 0)) == SQLITE_OK,
                  sqlite3_step(body) == SQLITE_ROW,
                  let id = Self.colTextOpt(body, 5), !id.isEmpty,
                  let text = Self.messageSearchText(row: body, prompt: prompt, decoder: decoder),
                  let snippet = Self.keywordSnippet(from: text, keywords: terms) else { continue }
            let title = Self.colTextOpt(body, 6)
            results.append((Self.colText(body, 2), title?.isEmpty == true ? nil : title, id, Self.colText(body, 1),
                            Date(timeIntervalSince1970: sqlite3_column_double(body, 4)), snippet))
        }
        return Task.isCancelled ? [] : results
    }

    /// Keep indices on the original string. Lowercasing can change its
    /// grapheme or byte count, making indices from a folded copy invalid.
    private static func keywordSnippet(from text: String, keywords: [String]) -> String? {
        var first = text.endIndex..<text.endIndex
        var last = text.startIndex
        for term in keywords {
            guard let range = text.range(of: term, options: .caseInsensitive) else { return nil }
            if range.lowerBound < first.lowerBound ||
               (range.lowerBound == first.lowerBound && range.upperBound > first.upperBound) {
                first = range
            }
            last = max(last, range.upperBound)
        }
        let limit = 600
        guard let edge = text.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex),
              edge < text.endIndex else { return text }
        // Spread the context around all nearby hits. If they are too far
        // apart, anchor on the first one. Never count the whole transcript.
        let capacity = limit - 2  // leave room for both ellipses
        let farthest = text.index(first.lowerBound, offsetBy: capacity, limitedBy: text.endIndex) ?? text.endIndex
        let focusEnd = last <= farthest ? last : min(first.upperBound, farthest)
        let lead = (capacity - text.distance(from: first.lowerBound, to: focusEnd)) / 2
        let start = text.index(first.lowerBound, offsetBy: -lead, limitedBy: text.startIndex) ?? text.startIndex
        let prefix = start == text.startIndex ? "" : "…"
        let budget = limit - prefix.count
        guard let end = text.index(start, offsetBy: budget, limitedBy: text.endIndex),
              end < text.endIndex else { return prefix + text[start...] }
        return prefix + text[start..<text.index(before: end)] + "…"
    }

    /// Load a page of messages for a session, ordered by sort_order ASC.
    /// `maxChars` caps each message's text length; if truncated, `truncated`
    /// is true so callers can append a sentinel like "…[truncated]".
    /// [T-sessions-cli-messages-date-filter] (GH#200) `startDate`/`endDate` are
    /// an inclusive `created_at` range, mirroring `searchMessages` above (which
    /// already supported it — only this messages path did not, so the CLI's
    /// documented `--start/--end` silently returned the whole session).
    /// Both default to nil, so every existing caller keeps its behavior.
    ///
    /// `includeTools` also decodes each message's
    /// tool_use / tool_result parts UNSUMMARIZED into `toolUses` /
    /// `toolResults`. `text` is unchanged either way (it still carries the
    /// one-line tool summary for tool-only messages), so existing callers see
    /// exactly the same fields; the arrays are empty when the flag is off.
    func loadMessagePage(sessionId: String, offset: Int = 0, limit: Int = 20, maxChars: Int = 1000,
                         startDate: Date? = nil, endDate: Date? = nil,
                         includeTools: Bool = false) -> [(messageId: String, role: String, createdAt: Date, text: String, truncated: Bool, toolUses: [ToolUse], toolResults: [ToolResult])] {
        // Date predicates are appended BEFORE the LIMIT/OFFSET binds, so the
        // bind indices shift — hence the running `bindIndex` instead of the
        // previous hardcoded 1/2/3.
        var conditions = ["session_id = ?"]
        var doubleBindings: [(Int32, Double)] = []
        var bindIndex: Int32 = 2
        if let startDate {
            conditions.append("created_at >= ?")
            doubleBindings.append((bindIndex, startDate.timeIntervalSince1970))
            bindIndex += 1
        }
        if let endDate {
            conditions.append("created_at <= ?")
            doubleBindings.append((bindIndex, endDate.timeIntervalSince1970))
            bindIndex += 1
        }
        let sql = """
            SELECT id, role, created_at, parts_json
            FROM messages WHERE \(conditions.joined(separator: " AND "))
            ORDER BY sort_order ASC, created_at ASC, id ASC
            LIMIT ? OFFSET ?
        """
        var stmt: OpaquePointer?
        var results: [(messageId: String, role: String, createdAt: Date, text: String, truncated: Bool, toolUses: [ToolUse], toolResults: [ToolResult])] = []

        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: sessionId)
            for (idx, value) in doubleBindings {
                sqlite3_bind_double(stmt, idx, value)
            }
            sqlite3_bind_int64(stmt, bindIndex, Int64(max(0, limit)))
            sqlite3_bind_int64(stmt, bindIndex + 1, Int64(max(0, offset)))

            let decoder = JSONDecoder()
            while !Task.isCancelled, sqlite3_step(stmt) == SQLITE_ROW {
                // Decode the SQLite bytes once, even when the caller also
                // needs the original input/output payloads for --tools.
                guard let messageId = Self.colTextOpt(stmt, 0), !messageId.isEmpty,
                      let parts = Self.decodeJSONColumn([ContentPart].self, from: stmt, at: 3, using: decoder),
                      let fullText = fullMessageText(from: parts), !fullText.isEmpty else { continue }
                let role = Self.colText(stmt, 1)
                let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
                let (text, truncated) = Self.cappedMessageText(fullText, maxChars: maxChars)
                var toolUses: [ToolUse] = []
                var toolResults: [ToolResult] = []
                if includeTools {
                    for part in parts {
                        switch part {
                        case .toolUse(let tu): toolUses.append(tu)
                        case .toolResult(let tr): toolResults.append(tr)
                        default: continue
                        }
                    }
                }

                results.append((messageId: messageId, role: role, createdAt: createdAt, text: text, truncated: truncated,
                                toolUses: toolUses, toolResults: toolResults))
            }
        }
        sqlite3_finalize(stmt)
        return results
    }

    /// A large tool result only needs one walk through the requested
    /// prefix. Counting the entire string would scan the discarded suffix.
    static func cappedMessageText(_ text: String, maxChars: Int) -> (text: String, truncated: Bool) {
        guard let cut = text.index(text.startIndex, offsetBy: max(0, maxChars), limitedBy: text.endIndex),
              cut < text.endIndex else { return (text, false) }
        return (String(text[..<cut]), true)
    }

    /// Get total message count for a session.
    ///
    /// [T-sessions-cli-messages-date-filter] (GH#200) Takes the same optional
    /// range as `loadMessagePage` so a filtered query reports the count WITHIN
    /// the range. Without this the CLI would page against a `total` describing
    /// the whole session — the caller would think there were more pages of
    /// in-range messages than exist. Both default to nil (unfiltered).
    func messageCount(sessionId: String, startDate: Date? = nil, endDate: Date? = nil,
                      role: MessageRole? = nil) -> Int {
        var conditions = ["session_id = ?"]
        var doubleBindings: [(Int32, Double)] = []
        var bindIndex: Int32 = 2
        if let startDate {
            conditions.append("created_at >= ?")
            doubleBindings.append((bindIndex, startDate.timeIntervalSince1970))
            bindIndex += 1
        }
        if let endDate {
            conditions.append("created_at <= ?")
            doubleBindings.append((bindIndex, endDate.timeIntervalSince1970))
            bindIndex += 1
        }
        if role != nil { conditions.append("role = ?") }
        let sql = "SELECT COUNT(*) FROM messages WHERE \(conditions.joined(separator: " AND "))"
        var stmt: OpaquePointer?
        var count = 0
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, index: 1, value: sessionId)
            for (idx, value) in doubleBindings {
                sqlite3_bind_double(stmt, idx, value)
            }
            if let role { bindText(stmt, index: bindIndex, value: role.rawValue) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                count = Int(sqlite3_column_int(stmt, 0))
            }
        }
        sqlite3_finalize(stmt)
        return count
    }

    /// [T-scheduled-task-detail] Every persisted fire of a scheduled job, in
    /// any session: the user rows whose text is that job's
    /// `<agent_callback kind="scheduled" … job="<jobId>" …>` envelope.
    /// Covers follow-up fires (the same chat) and new-session fires (one
    /// session per fire). Rerun fires write no envelope and are not found here.
    /// The LIKE pre-filter is on the job's UUID; each hit is then parsed and
    /// kept only if its envelope really names this job. Newest first.
    func scheduledFireMessages(jobId: String, limit: Int = 500)
        -> [(sessionId: String, messageId: String, createdAt: Date, text: String)] {
        guard !jobId.isEmpty else { return [] }
        let sql = """
            SELECT session_id, id, created_at, parts_json FROM messages
            WHERE role = 'user' AND parts_json LIKE ? AND parts_json LIKE ?
            ORDER BY created_at DESC LIMIT ?
            """
        var stmt: OpaquePointer?
        var out: [(sessionId: String, messageId: String, createdAt: Date, text: String)] = []
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            sqlite3_finalize(stmt)
            return []
        }
        // SQLITE_TRANSIENT: SQLite copies the pattern, so the temporary
        // NSString backing it may go away before the statement steps.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, "%\(AgentCallback.tag)%", -1, transient)
        sqlite3_bind_text(stmt, 2, "%\(jobId)%", -1, transient)
        sqlite3_bind_int(stmt, 3, Int32(limit))
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let sid = sqlite3_column_text(stmt, 0).map({ String(cString: $0) }),
                  let mid = sqlite3_column_text(stmt, 1).map({ String(cString: $0) }),
                  let json = sqlite3_column_text(stmt, 3).map({ String(cString: $0) }),
                  let data = json.data(using: .utf8),
                  let parts = try? JSONDecoder().decode([ContentPart].self, from: data) else { continue }
            let text = parts.compactMap { part -> String? in
                if case .text(let t) = part { return t }
                return nil
            }.joined(separator: "\n")
            guard let cb = AgentCallback.parse(text), cb.kind == .scheduled, cb.jobId == jobId else { continue }
            let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
            out.append((sid, mid, createdAt, text))
        }
        sqlite3_finalize(stmt)
        return out
    }

    func getSession(_ id: String) -> ChatSession? {
        // WP-1: bot_id / segment_index / is_archived_segment are appended at
        // indices 11..13 so every existing index above stays put.
        let sql = "SELECT id, title, model_id, created_at, updated_at, category, source, pinned_at, folder_id, parent_session_id, parent_tool_use_id, bot_id, segment_index, is_archived_segment FROM sessions WHERE id = ?"
        var stmt: OpaquePointer?
        var session: ChatSession?

        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)
            if sqlite3_step(stmt) == SQLITE_ROW {
                let title = sqlite3_column_text(stmt, 1).map { String(cString: $0) }
                let modelId = String(cString: sqlite3_column_text(stmt, 2))
                let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
                let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
                let category = sqlite3_column_text(stmt, 5).map { String(cString: $0) }
                let source = sqlite3_column_text(stmt, 6).map { String(cString: $0) }
                let pinnedAt: Date? = sqlite3_column_type(stmt, 7) != SQLITE_NULL
                    ? Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7)) : nil
                let folderId = sqlite3_column_text(stmt, 8).map { String(cString: $0) }
                let parentSessionId = sqlite3_column_text(stmt, 9).map { String(cString: $0) }
                let parentToolUseId = sqlite3_column_text(stmt, 10).map { String(cString: $0) }
                // Safe readers for the nullable bot_id TEXT column — never a
                // bare `String(cString:)` on a pointer SQLite may return NULL.
                let botId = Self.colTextOpt(stmt, 11)
                let segmentIndex: Int? = (botId != nil && sqlite3_column_type(stmt, 12) != SQLITE_NULL)
                    ? Int(sqlite3_column_int64(stmt, 12)) : nil
                let isArchivedSegment: Bool? = (botId != nil && sqlite3_column_type(stmt, 13) != SQLITE_NULL)
                    ? (sqlite3_column_int(stmt, 13) != 0) : nil

                session = ChatSession(
                    id: id, title: title, category: category, modelId: modelId,
                    createdAt: createdAt, updatedAt: updatedAt, source: source,
                    pinnedAt: pinnedAt, folderId: folderId
                )
                session?.parentSessionId = parentSessionId
                session?.parentToolUseId = parentToolUseId
                session?.botId = botId
                session?.segmentIndex = segmentIndex
                session?.isArchivedSegment = isArchivedSegment
            }
        }
        sqlite3_finalize(stmt)

        return session
    }

    func updateSessionModelId(_ id: String, modelId: String) {
        // PER-SESSION: changes one row's displayed model. Row set and order
        // (updated_at) are untouched.
        invalidateSessionListCache(sessionId: id)
        let sql = "UPDATE sessions SET model_id = ? WHERE id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (modelId as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 2, (id as NSString).utf8String, -1, nil)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    func updateSessionTitle(_ id: String, title: String, category: String? = nil) {
        // PER-SESSION: title/category are this row's own fields. It also bumps
        // updated_at, which reorders — the incremental patch re-sorts, so that
        // is expressible without a full rebuild.
        invalidateSessionListCache(sessionId: id)
        let sql = "UPDATE sessions SET title = ?, category = COALESCE(?, category), updated_at = ? WHERE id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (title as NSString).utf8String, -1, nil)
            bindOptionalText(stmt, index: 2, value: category)
            sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970)
            sqlite3_bind_text(stmt, 4, (id as NSString).utf8String, -1, nil)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
        markDirty(recordType: "Session", recordId: id)
        NotificationCenter.default.post(name: .sessionDidUpdate, object: id)
    }

    /// Toggle pin state for a session. Returns the new pinned state.
    @discardableResult
    func toggleSessionPin(_ id: String) -> Bool {
        // FULL: pinning changes the sidebar's ordering rules, not just a field.
        invalidateSessionListCache()
        // Check current pin state
        var isPinned = false
        let checkSql = "SELECT pinned_at FROM sessions WHERE id = ?"
        var checkStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, checkSql, -1, &checkStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(checkStmt, 1, (id as NSString).utf8String, -1, nil)
            if sqlite3_step(checkStmt) == SQLITE_ROW {
                isPinned = sqlite3_column_type(checkStmt, 0) != SQLITE_NULL
            }
        }
        sqlite3_finalize(checkStmt)

        let newPinned = !isPinned
        let sql = "UPDATE sessions SET pinned_at = ? WHERE id = ?"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            if newPinned {
                sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 1)
            }
            sqlite3_bind_text(stmt, 2, (id as NSString).utf8String, -1, nil)
            sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
        markDirty(recordType: "Session", recordId: id)
        return newPinned
    }
}
