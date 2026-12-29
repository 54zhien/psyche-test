import Foundation
import SQLite3

extension ChatStore {
    /// The model needs text from its own segments, including tool summaries
    /// and archived turns. Do not hydrate the UI's RawMessage history or run
    /// ranking on the main actor. Release the store between bounded reads.
    nonisolated func searchOwnChat(
        botId: String, query: String, partFilter: String? = nil, limit: Int = 20
    ) async -> [BotChatSearchHit] {
        guard !botId.isEmpty, !Task.isCancelled else { return [] }
        let filter = partFilter?.lowercased()
        let index = partFilter.flatMap(Int.init)
        let threads = await listBotSegments(botId: botId).filter { thread in
            guard thread.source == "bot", !thread.isRoomWorker else { return false }
            guard let filter else { return true }
            return thread.id == partFilter || thread.effectiveSegmentIndex == index ||
                thread.title?.lowercased().contains(filter) == true
        }.sorted {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.effectiveSegmentIndex > $1.effectiveSegmentIndex
        }

        var ranking = BotChatSearch.Ranking(query: query, limit: limit)
        let patterns = Self.ownChatPatterns(ranking)
        let decoder = JSONDecoder()
        for thread in threads {
            guard !Task.isCancelled else { return [] }
            let part = BotChatSearchPart(
                sessionId: thread.id, partIndex: thread.effectiveSegmentIndex, title: thread.title ?? "",
                isArchived: thread.isArchivedBotSegment, updatedAt: thread.updatedAt.timeIntervalSince1970,
                messages: []
            )
            if ranking.canStop(before: part) { break }
            var cursor: OwnChatCursor?
            var recent: [BotChatSearchMessage] = []
            repeat {
                let page = await ownChatPage(botId: botId, sessionId: thread.id, after: cursor,
                                             patterns: patterns, recent: ranking.recent, limit: ranking.limit)
                guard !Task.isCancelled, let page else { return [] }
                for row in page.rows {
                    guard !Task.isCancelled else { return [] }
                    guard let parts = try? decoder.decode([ContentPart].self, from: row.json),
                          let text = Self.ownChatText(parts) else { continue }
                    let message = BotChatSearchMessage(id: row.cursor.id, role: row.role, text: text,
                                                       sortOrder: row.cursor.order)
                    if ranking.recent {
                        recent.append(message)
                        if recent.count == ranking.limit { break }
                    } else {
                        ranking.consider(message, in: part)
                    }
                }
                cursor = page.next
            } while cursor != nil && recent.count < ranking.limit
            // The old sort was stable: pick the newest N, then retain
            // creation/ID order inside each identical sort_order group.
            for message in recent.reversed() { ranking.consider(message, in: part) }
        }
        return Task.isCancelled ? [] : ranking.results()
    }

    /// Every token is an alternative. A token can also match punctuation
    /// or a generated label absent from the stored JSON. In that case fall
    /// back to ranking all rows, with the same bounded memory use.
    private static func ownChatPatterns(_ ranking: BotChatSearch.Ranking) -> [String] {
        let tokens = ranking.tokens
        guard !tokens.isEmpty, tokens.count <= SearchKeywords.maxTerms else { return [] }
        for token in tokens {
            if token.contains("[") || token.contains("]") ||
               "image tool result error".contains(token) { return [] }
        }
        return SearchKeywords.candidatePatterns(tokens)
    }

    private static func ownChatText(_ parts: [ContentPart]) -> String? {
        var text = ""
        for part in parts {
            if !text.isEmpty { text += "\n" }
            switch part {
            case .text(let value): text += value
            case .mediaRef: text += "[Image]"
            case .toolUse(let tool): text += "[Tool \(tool.name)] \(tool.input.prefix(400))"
            case .toolResult(let result):
                text += "[Result\(result.success ? "" : " ERROR") \(result.output.prefix(1200))]"
            }
        }
        if text.first?.isWhitespace == true || text.last?.isWhitespace == true {
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text.isEmpty ? nil : text
    }

    private struct OwnChatCursor: Sendable {
        let order: Int
        let date: Double
        let id: String
    }

    private struct OwnChatPage: Sendable {
        var rows: [(cursor: OwnChatCursor, role: String, json: Data)] = []
        var next: OwnChatCursor?
    }

    /// Keyset paging follows loadMessages' tie-breakers. Do not carry a
    /// statement across an await. Re-check ownership on every read in case
    /// a Bot was removed or its session reassigned between pages.
    private func ownChatPage(
        botId: String, sessionId: String, after cursor: OwnChatCursor?,
        patterns: [String], recent: Bool, limit: Int
    ) -> OwnChatPage? {
        guard !Task.isCancelled else { return nil }
        let direction = recent ? "DESC" : "ASC"
        let seek = cursor == nil ? "" :
            "AND (m.sort_order, m.created_at, m.id) \(recent ? "<" : ">") (?, ?, ?)"
        let candidate = patterns.isEmpty ? "" :
            "AND (\(SearchKeywords.anyLike("m.parts_json", termCount: patterns.count)) OR instr(m.parts_json, '\\u'))"
        let size = recent ? max(16, limit) : 96
        let sql = """
            SELECT m.id, m.sort_order, m.created_at, m.role, m.parts_json
            FROM messages m
            WHERE m.session_id = ?\(patterns.count + 1) AND m.id IS NOT NULL
              AND EXISTS (SELECT 1 FROM sessions WHERE id = ?\(patterns.count + 1)
                          AND source = 'bot' AND parent_session_id IS NULL AND bot_id = ?\(patterns.count + 2))
              \(candidate)
              \(seek)
            ORDER BY m.sort_order \(direction), m.created_at \(direction), m.id \(direction)
            LIMIT \(size)
            """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        bindSearchPatterns(patterns, to: stmt)
        let start = Int32(patterns.count + 1)
        bindText(stmt, index: start, value: sessionId)
        bindText(stmt, index: start + 1, value: botId)
        if let cursor {
            sqlite3_bind_int64(stmt, start + 2, Int64(cursor.order))
            sqlite3_bind_double(stmt, start + 3, cursor.date)
            bindText(stmt, index: start + 4, value: cursor.id)
        }
        sqlite3_progress_handler(db, 4_096, { _ in Task.isCancelled ? 1 : 0 }, nil)
        defer { sqlite3_progress_handler(db, 0, nil, nil) }
        var page = OwnChatPage()
        var bytes = 0
        for offset in 1...size {
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return page
            case SQLITE_ROW: break
            default: return nil
            }
            let key = OwnChatCursor(order: Int(sqlite3_column_int64(stmt, 1)),
                                    date: sqlite3_column_double(stmt, 2), id: Self.colText(stmt, 0))
            let role = Self.colText(stmt, 3)
            if MessageRole(rawValue: role) != nil, let raw = sqlite3_column_text(stmt, 4) {
                let count = Int(sqlite3_column_bytes(stmt, 4))
                page.rows.append((key, role, Data(bytes: raw, count: count)))
                bytes += count
            }
            // Always allow a single large row to make forward progress.
            if offset == size || bytes >= 1_048_576 {
                page.next = key
                break
            }
        }
        return page
    }
}
