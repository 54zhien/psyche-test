//  ChatStore, session search: searchSessions over titles and message text,
//  and the hit-line / snippet helpers for search results.

import Foundation
import SQLite3

private let logger = AppLogger(category: "ChatStore")

// A search box entry is a list of keywords separated
// by whitespace, and a session is a result when ANY of them is found (OR): in
// its title, or in a message field the user can see. One keyword behaves
// exactly as the whole-string search did before.
// Pure (strings in, strings out) so the split, the escaping, the SQL and the
// highlight ranges are tested without the store.
// BEGIN searchKeywords
enum SearchKeywords {
    /// Keywords past this many are ignored: each one adds a LIKE per message.
    static let maxTerms = 10

    /// The keywords of `query`: split on any whitespace (runs of it, tabs,
    /// newlines, the full-width space), empties dropped, a keyword repeated
    /// in another letter case kept once. Empty for a blank query.
    static func terms(_ query: String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for piece in query.split(whereSeparator: \.isWhitespace) {
            let term = String(piece)
            guard seen.insert(term.lowercased()).inserted else { continue }
            out.append(term)
            if out.count == maxTerms { break }
        }
        return out
    }

    /// SQLite LIKE folds ASCII only. A literal substring of the encoded JSON
    /// is a cheap candidate filter, never proof of a visible match. Split at
    /// characters JSON can escape (also inside tool input) and at graphemes
    /// whose spelling can change under Unicode case folding or normalization.
    /// If any OR term has no usable fragment, keep all candidates.
    static func candidatePatterns(_ terms: [String]) -> [String] {
        var patterns: [String] = []
        for term in terms {
            let fragments = term.split { ch in
                if let ascii = ch.asciiValue {
                    return ascii < 32 || ch == "\"" || ch == "/" || ch == "\\"
                }
                return ch.unicodeScalars.count != 1 || ch.lowercased() != ch.uppercased()
            }
            // A slash still occurs in both "/" and "\/". A run like "//"
            // may have no other literal fragment to anchor the search.
            let longest = fragments.max(by: { $0.utf8.count < $1.utf8.count })
            guard let fragment = longest ?? (term.contains("/") ? "/" : nil) else { return [] }
            // An arbitrarily long pasted query must not exceed SQLite's
            // LIKE pattern limit. Swift verifies the complete term below.
            let pattern = likePattern(String(fragment.prefix(512)))
            if !patterns.contains(pattern) { patterns.append(pattern) }
        }
        return patterns
    }

    /// Literal %, _ and backslash must not become LIKE operators.
    static func likePattern(_ term: String) -> String {
        var escaped = ""
        for ch in term {
            if ch == "\\" || ch == "%" || ch == "_" { escaped.append("\\") }
            escaped.append(ch)
        }
        return "%\(escaped)%"
    }

    static func anyLike(_ column: String, termCount: Int) -> String {
        guard termCount > 0 else { return "1" }
        return "(" + (1...termCount).map { "\(column) LIKE ?\($0) ESCAPE '\\'" }.joined(separator: " OR ") + ")"
    }

    /// Short words like "type" can match the keys of nearly every message.
    /// Avoid crossing into Swift and decoding those rows. The CASE guards
    /// also isolate corrupt rows and non-object parts from the rest of a scan.
    static func visibleCandidateSQL(patternCount n: Int, includeTools: Bool) -> String {
        guard n > 0 else { return "1" }
        let toolFields = includeTools ? """
            WHEN 'toolUse' THEN json_extract(p.value, '$.value.input')
            WHEN 'toolResult' THEN json_extract(p.value, '$.value.output')
            """ : ""
        let field = """
            CASE WHEN p.type = 'object' THEN
                CASE json_extract(p.value, '$.type')
                    WHEN 'text' THEN json_extract(p.value, '$.value')
                    \(toolFields)
                END
            END
            """
        return """
            EXISTS (SELECT 1 FROM json_each(CASE WHEN json_valid(m.parts_json) THEN m.parts_json ELSE '[]' END) p
                    WHERE \(anyLike(field, termCount: n)))
            """
    }

    /// The first keyword, in the order typed, that occurs in `text`, with
    /// where it first occurs. Case-insensitive.
    static func firstHit(in text: String, terms: [String]) -> (range: Range<String.Index>, term: String)? {
        for term in terms where !term.isEmpty {
            if let range = text.range(of: term, options: .caseInsensitive) { return (range, term) }
        }
        return nil
    }

    /// Every occurrence of every keyword in `text`, in text order, with
    /// overlapping and touching occurrences joined ("gpt" and "gpt-5" in
    /// "GPT-5" are one range). What a row highlights.
    static func hitRanges(in text: String, terms: [String]) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        for term in terms where !term.isEmpty {
            var from = text.startIndex
            while from < text.endIndex,
                  let range = text.range(of: term, options: .caseInsensitive, range: from..<text.endIndex) {
                guard range.lowerBound < text.endIndex else { break }
                found.append(range)
                // "ana" occurs twice in "banana". The second match can
                // start before the first match ends.
                from = text.index(after: range.lowerBound)
            }
        }
        found.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        for range in found {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}
// END searchKeywords

extension ChatStore {
    /// Search sessions by keyword across title and message text content.
    /// Returns matching sessions with the line of the newest matching message
    /// that holds the keyword (if a message matched).
    struct SearchResult {
        let session: ChatSession
        /// The line of the newest matching message that
        /// holds the query, windowed around the hit (see searchHitLine), or
        /// nil when no message shows the query (title-only match, or a hit
        /// inside JSON structure the user never sees).
        let matchSnippet: String?
        /// Whether the title matched the query.
        let titleMatched: Bool
    }

    // The line of `text` holding the first
    // case-insensitive hit of a keyword, cut to at most `maxLength` characters
    // that keep the hit visible: up to `lead` characters of context before
    // it, the rest after, "…" marking every cut. nil when `text` contains
    // none of `terms`. A search result shows THIS instead of the session's
    // generic preview, so the user sees where the keyword was found.
    // With several keywords the line is the one of
    // the first keyword (in the order typed) that occurs at all; the row then
    // highlights every keyword that falls inside the window.
    // BEGIN searchHitLine
    static func searchHitLine(in text: String, terms: [String], maxLength: Int = 90, lead: Int = 18) -> String? {
        guard let found = SearchKeywords.firstHit(in: text, terms: terms) else { return nil }
        let hit = found.range
        let q = found.term
        // Probe one extra character at each edge to decide whether an
        // ellipsis is needed. A single line of tool output can be megabytes.
        let length = max(0, maxLength)
        let probe = length == Int.max ? length : length + 1
        let before = text[..<hit.lowerBound].suffix(probe)
        let after = text[hit.upperBound...].prefix(probe)
        let start = before.lastIndex(where: \.isNewline).map { text.index(after: $0) } ?? before.startIndex
        let end = after.firstIndex(where: \.isNewline) ?? after.endIndex
        var from = start
        var to = end
        if let limit = text.index(start, offsetBy: length, limitedBy: end), limit < end {
            // Don't back-fill a late hit with a whole line of leading context.
            from = text.index(hit.lowerBound, offsetBy: -min(length, max(0, lead)), limitedBy: start) ?? start
            to = max(hit.upperBound, text.index(from, offsetBy: length, limitedBy: end) ?? end)
        }
        var window = String(text[from..<to])
        // Trim the window's own edge whitespace, but never into the hit.
        let body = window.trimmingCharacters(in: .whitespaces)
        if body.range(of: q, options: .caseInsensitive) != nil { window = body }
        return (from > start ? "…" : "") + window + (to < end ? "…" : "")
    }
    // END searchHitLine

    /// The timeline treats internal callbacks, bridge rows and tool results
    /// as part of the running turn. None of them ends a peer assignment.
    private enum SearchPrompt {
        case direct, assignment, resume, hidden, toolResult
    }

    /// Most candidates have no padding. Avoid bridging a long body through
    /// Foundation once per envelope check.
    private static func trimmedSearchText(_ text: String) -> String {
        guard text.first?.isWhitespace == true || text.last?.isWhitespace == true else { return text }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isInternalSearchText(_ trimmed: String) -> Bool {
        AgentCallback.isCallbackText(trimmed) || RawMessage.internalBridgeTexts.contains(trimmed)
            || trimmed.hasPrefix(RawMessage.botHandoffAckPrefix)
            || (trimmed.hasPrefix("<") && RawMessage.isBotHandoffUserText(trimmed))
    }

    private static func searchPrompt(_ parts: [ContentPart]) -> SearchPrompt {
        var fallback = SearchPrompt.hidden
        for part in parts {
            switch part {
            case .text(let raw):
                let text = trimmedSearchText(RawMessage.stripSystemReminders(raw))
                guard !text.isEmpty else { continue }
                if isInternalSearchText(text) { return .hidden }
                switch BotHandoffLedger.peerPromptKind(text) {
                case .assignment: return .assignment
                case .resume: return .resume
                case nil: return .direct
                }
            case .mediaRef: fallback = .direct
            case .toolResult: if fallback == .hidden { fallback = .toolResult }
            case .toolUse: break
            }
        }
        return fallback
    }

    // Mirror loadMessages' ordering, including ties imported from another
    // device. This runs only for actual hits, on the session/role index.
    private static let priorPromptSQL = """
        SELECT parts_json FROM messages
        WHERE session_id = ?1 AND role = 'user'
          AND (sort_order, created_at, id) < (?2, ?3, ?4)
        ORDER BY sort_order DESC, created_at DESC, id DESC
        """

    private static func isPeerReply(_ row: OpaquePointer?, prompt: OpaquePointer?, decoder: JSONDecoder) -> Bool {
        defer { sqlite3_reset(prompt) }
        for i: Int32 in 1...4 {
            guard sqlite3_bind_value(prompt, i, sqlite3_column_value(row, i + 1)) == SQLITE_OK else { return true }
        }
        while !Task.isCancelled {
            switch sqlite3_step(prompt) {
            case SQLITE_ROW:
                guard let parts = decodeJSONColumn([ContentPart].self, from: prompt, at: 0, using: decoder) else { continue }
                switch searchPrompt(parts) {
                case .assignment: return true
                case .direct, .resume: return false
                case .hidden, .toolResult: continue
                }
            case SQLITE_DONE: return false
            default: return true
            }
        }
        return true
    }

    /// The SELECT layout is shared by Home's row lookup and the session
    /// cursor. The last four values bind directly to priorPromptSQL.
    private static let searchColumns = "m.parts_json, m.role, m.session_id, m.sort_order, m.created_at, m.id"

    private static func searchSnippet(
        row: OpaquePointer?, prompt: OpaquePointer?, decoder: JSONDecoder, terms: [String], home: Bool
    ) -> String? {
        guard let parts = decodeJSONColumn([ContentPart].self, from: row, at: 0, using: decoder) else { return nil }
        let needsPrompt: Bool
        if colText(row, 1) == "user" {
            switch searchPrompt(parts) {
            case .direct: needsPrompt = false
            case .toolResult: needsPrompt = true
            case .hidden, .assignment, .resume: return nil
            }
        } else {
            needsPrompt = true
        }
        guard let snippet = searchSnippet(parts: parts, terms: terms, home: home) else { return nil }
        if needsPrompt, isPeerReply(row, prompt: prompt, decoder: decoder) { return nil }
        return snippet
    }

    private static func searchSnippet(parts: [ContentPart], terms: [String], home: Bool) -> String? {
        for case .text(let raw) in parts {
            var text = RawMessage.stripSystemReminders(raw)
            while text.utf8.contains(UInt8(ascii: "<")), let start = text.range(of: "<user-attached-files>") {
                let end = text.range(of: "</user-attached-files>", range: start.upperBound..<text.endIndex)
                text.removeSubrange(start.lowerBound..<(end?.upperBound ?? text.endIndex))
            }
            if text.utf8.contains(UInt8(ascii: "[")) { text = RawMessage.stripAttachmentMarkers(text) }
            let clean = trimmedSearchText(text)
            guard !isInternalSearchText(clean), BotHandoffLedger.peerPromptKind(clean) == nil else { continue }
            if let line = searchHitLine(in: clean, terms: terms, maxLength: home ? 60 : 90, lead: home ? 7 : 18) {
                return readableSnippet(line, terms: terms)
            }
        }
        guard !home else { return nil }
        for case .toolUse(let tool) in parts {
            // Prefer decoded values over their JSON representation. Keep the
            // raw input as a last resort for a hit in a key or number.
            for text in toolInputStrings(tool.input) + [tool.input] {
                if let line = searchHitLine(in: text, terms: terms) { return "🔧 \(tool.name): \(line)" }
            }
        }
        for case .toolResult(let result) in parts {
            if let line = searchHitLine(in: result.output, terms: terms) { return "🔧 \(line)" }
        }
        return nil
    }

    private static func readableSnippet(_ line: String, terms: [String]) -> String {
        let plain = MarkdownStripper.plainText(line, inlinePassCap: MarkdownStripper.inlinePassCap)
            .trimmingCharacters(in: .whitespaces)
        return SearchKeywords.firstHit(in: plain, terms: terms) != nil ? plain : line
    }

    /// The string values of a tool call's JSON input,
    /// depth-first, keys in sorted order for determinism. Empty when the
    /// input is not JSON.
    // BEGIN toolInputStrings
    static func toolInputStrings(_ input: String) -> [String] {
        guard let data = input.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return [] }
        var out: [String] = []
        func walk(_ v: Any) {
            if let s = v as? String { out.append(s) }
            else if let a = v as? [Any] { a.forEach(walk) }
            else if let d = v as? [String: Any] { for k in d.keys.sorted() { if let x = d[k] { walk(x) } } }
        }
        walk(obj)
        return out
    }
    // END toolInputStrings

    private func bindSearchPatterns(_ patterns: [String], to stmt: OpaquePointer?) {
        for (i, pattern) in patterns.enumerated() {
            bindText(stmt, index: Int32(i + 1), value: pattern)
        }
    }

    struct HomeHit: Identifiable, Sendable {
        enum Destination: Sendable {
            case bot(id: String, session: String)
            case room(id: String)
        }
        let id: String
        let messageId: String
        let destination: Destination
        let date: Date
        let snippet: String
    }

    /// The home screen displays user and assistant text only. Room transcripts
    /// have a separate owner and must not be duplicated via their worker sessions.
    private static func homeHistorySQL(patternCount n: Int) -> String {
        // Sort compact row references. Keep one read snapshot across the
        // lookups and apply the cap only after checking visible text.
        """
        SELECT m.id, s.bot_id, m.session_id, m.created_at, m.rowid
          FROM sessions s JOIN messages m ON m.session_id = s.id
         WHERE s.source = 'bot' AND s.bot_id IS NOT NULL AND s.parent_session_id IS NULL
           AND m.role IN ('user', 'assistant')
           AND \(SearchKeywords.anyLike("m.parts_json", termCount: n))
        UNION ALL
        SELECT id, room_id, NULL, created_at, rowid
          FROM bot_room_messages
         WHERE sender_kind IN ('person', 'bot')
           AND \(SearchKeywords.anyLike("text", termCount: n))
        ORDER BY 4 DESC, 1 DESC
        """
    }

    func homeHistory(query: String, excluding locked: Set<String>) -> [HomeHit] {
        let terms = SearchKeywords.terms(query)
        guard !terms.isEmpty, !Task.isCancelled else { return [] }
        let patterns = SearchKeywords.candidatePatterns(terms)
        var stmt: OpaquePointer?
        var botText: OpaquePointer?
        var roomText: OpaquePointer?
        var prompt: OpaquePointer?
        defer {
            sqlite3_finalize(prompt)
            sqlite3_finalize(roomText)
            sqlite3_finalize(botText)
            sqlite3_finalize(stmt)
        }
        let sql = Self.homeHistorySQL(patternCount: patterns.count)
        let botSQL = """
            SELECT \(Self.searchColumns) FROM messages m
            WHERE m.rowid = ?\(patterns.count + 1)
              AND \(SearchKeywords.visibleCandidateSQL(patternCount: patterns.count, includeTools: false))
            """
        let roomSQL = "SELECT text FROM bot_room_messages WHERE rowid = ?1"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, botSQL, -1, &botText, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, roomSQL, -1, &roomText, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, Self.priorPromptSQL, -1, &prompt, nil) == SQLITE_OK else {
            logger.warning("[Search] Home history query failed: \(String(cString: sqlite3_errmsg(db)))")
            return []
        }
        bindSearchPatterns(patterns, to: stmt)
        bindSearchPatterns(patterns, to: botText)
        sqlite3_progress_handler(db, 4_096, { _ in Task.isCancelled ? 1 : 0 }, nil)
        defer { sqlite3_progress_handler(db, 0, nil, nil) }
        let decoder = JSONDecoder()
        var hits: [HomeHit] = []
        while hits.count < 80, !Task.isCancelled, sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = Self.colTextOpt(stmt, 0), !id.isEmpty,
                  let owner = Self.colTextOpt(stmt, 1), !owner.isEmpty else { continue }
            let session = Self.colTextOpt(stmt, 2)
            let destination: HomeHit.Destination
            let key: String
            let snippet: String
            let row = sqlite3_column_int64(stmt, 4)
            if let session {
                guard !locked.contains(session), !session.hasPrefix(BotRoom.workerPrefix) else { continue }
                defer { sqlite3_reset(botText) }
                guard sqlite3_bind_int64(botText, Int32(patterns.count + 1), row) == SQLITE_OK,
                      sqlite3_step(botText) == SQLITE_ROW,
                      let line = Self.searchSnippet(row: botText, prompt: prompt, decoder: decoder,
                                                   terms: terms, home: true) else { continue }
                destination = .bot(id: owner, session: session)
                key = "bot:" + id
                snippet = line
            } else {
                defer { sqlite3_reset(roomText) }
                guard sqlite3_bind_int64(roomText, 1, row) == SQLITE_OK, sqlite3_step(roomText) == SQLITE_ROW,
                      let text = Self.colTextOpt(roomText, 0),
                      let line = Self.searchHitLine(in: text, terms: terms, maxLength: 60, lead: 7) else { continue }
                destination = .room(id: owner)
                key = "room:" + id
                snippet = Self.readableSnippet(line, terms: terms)
            }
            hits.append(HomeHit(id: key, messageId: id, destination: destination,
                                date: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3)), snippet: snippet))
        }
        return Task.isCancelled ? [] : hits
    }

    /// The move picker searches the full history, including sessions older
    /// than its Recent list. Walk the session/order index backwards and stop
    /// each cursor at the first *visible* match. This avoids grouping every
    /// message blob, and no fixed retry budget can hide an older hit.
    func searchSessions(query: String, excluding locked: Set<String> = []) -> [SearchResult] {
        let terms = SearchKeywords.terms(query)
        guard !terms.isEmpty, !Task.isCancelled else { return [] }
        let patterns = SearchKeywords.candidatePatterns(terms)
        let sessionSQL = """
            SELECT id, title, model_id, created_at, updated_at, category, source, bot_id
            FROM sessions s
            WHERE \(Self.moveTargetPredicate)
            ORDER BY updated_at DESC
            """
        let messageSQL = """
            SELECT \(Self.searchColumns) FROM messages m
            WHERE m.session_id = ?\(patterns.count + 1)
              AND \(SearchKeywords.anyLike("m.parts_json", termCount: patterns.count))
              AND \(SearchKeywords.visibleCandidateSQL(patternCount: patterns.count, includeTools: true))
            ORDER BY m.sort_order DESC, m.created_at DESC, m.id DESC
            """
        var sessions: OpaquePointer?
        var messages: OpaquePointer?
        var prompt: OpaquePointer?
        defer {
            sqlite3_finalize(prompt)
            sqlite3_finalize(messages)
            sqlite3_finalize(sessions)
        }
        guard sqlite3_prepare_v2(db, sessionSQL, -1, &sessions, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, messageSQL, -1, &messages, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, Self.priorPromptSQL, -1, &prompt, nil) == SQLITE_OK else {
            logger.warning("[Search] Session search unavailable: \(String(cString: sqlite3_errmsg(db)))")
            return []
        }
        bindSearchPatterns(patterns, to: messages)
        sqlite3_progress_handler(db, 4_096, { _ in Task.isCancelled ? 1 : 0 }, nil)
        defer { sqlite3_progress_handler(db, 0, nil, nil) }
        let decoder = JSONDecoder()
        var results: [SearchResult] = []
        while !Task.isCancelled, sqlite3_step(sessions) == SQLITE_ROW {
            let id = Self.colText(sessions, 0)
            guard !id.isEmpty, !locked.contains(id) else { continue }
            let title = Self.colTextOpt(sessions, 1)
            let titleMatched = title.map { SearchKeywords.firstHit(in: $0, terms: terms) != nil } ?? false
            defer { sqlite3_reset(messages) }
            bindText(messages, index: Int32(patterns.count + 1), value: id)
            var snippet: String?
            while !Task.isCancelled, sqlite3_step(messages) == SQLITE_ROW {
                snippet = Self.searchSnippet(row: messages, prompt: prompt, decoder: decoder, terms: terms, home: false)
                if snippet != nil { break }
            }
            guard titleMatched || snippet != nil else { continue }
            let session = ChatSession(
                id: id, title: title, category: Self.colTextOpt(sessions, 5), modelId: Self.colText(sessions, 2),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(sessions, 3)),
                updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(sessions, 4)),
                lastMessage: snippet, source: Self.colTextOpt(sessions, 6), botId: Self.colTextOpt(sessions, 7)
            )
            results.append(SearchResult(session: session, matchSnippet: snippet, titleMatched: titleMatched))
        }
        return Task.isCancelled ? [] : results
    }
}
