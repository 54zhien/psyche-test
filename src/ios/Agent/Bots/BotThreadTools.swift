import Foundation

@MainActor
extension AIChatViewModel {
    nonisolated static let readOwnChatToolName = "read_own_chat"

    static var botThreadToolDefinitions: [AgentToolDefinition] {
        [
            AgentToolDefinition(
                name: readOwnChatToolName,
                description: "Search this Bot's own earlier parts and condensed messages. Use when the person refers to details from an earlier conversation part that are no longer in your current context.",
                parameters: [
                    "query": AgentToolParam(
                        type: .string,
                        description: "Text to search for in this Bot's own chat history. Leave empty to return the most recent messages."
                    ),
                    "part": AgentToolParam(
                        type: .string,
                        description: "Optional filter: a part index (e.g. \"2\"), a session id, or a title substring. Omit to search all parts."
                    ),
                    "limit": AgentToolParam(
                        type: .integer,
                        description: "Maximum number of matches to return (default: 20)."
                    ),
                ],
                required: [],
                propertyOrdering: ["query", "part", "limit"]
            ),
        ]
    }

    func executeReadOwnChat(args: [String: Any]) async -> (output: String, success: Bool) {
        guard let botId = activeBotId else {
            return (Self.botJSONString(["ok": false, "error": "read_own_chat is only available in a Bot conversation."]), false)
        }

        let query = (args["query"] as? String) ?? ""
        let limit: Int = {
            if let value = args["limit"] as? Int { return value }
            if let value = args["limit"] as? Double, value.isFinite {
                return Int(min(max(value, 1), 50))
            }
            if let value = args["limit"] as? String, let parsed = Int(value) { return parsed }
            return 20
        }()

        let partFilter: String? = {
            if let value = args["part"] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            if let value = args["part"] as? Int { return String(value) }
            if let value = args["part"] as? Double {
                return Int(exactly: value).map(String.init) ?? String(value)
            }
            if let value = args["part"] as? NSNumber { return value.stringValue }
            return nil
        }()

        let hits = await ChatStore.shared.searchOwnChat(
            botId: botId, query: query, partFilter: partFilter, limit: limit
        )
        guard !Task.isCancelled else {
            return (Self.botJSONString(["ok": false, "error": "Chat search cancelled."]), false)
        }
        let matches: [[String: Any]] = hits.map { hit in
            [
                "part": hit.partIndex,
                "session_id": hit.sessionId,
                "title": hit.title,
                "archived": hit.isArchived,
                "role": hit.role,
                "text": hit.snippet,
                "score": hit.score,
            ]
        }

        return (
            Self.botJSONString([
                "ok": true,
                "query": query,
                "count": matches.count,
                "matches": matches,
                "note": "Search covers all parts of this Bot, including archived parts. Call again with part: N to read more from one part.",
            ]),
            true
        )
    }
}
