import Foundation

/// Lightweight record of a tool call attached to an assistant message.
/// Mirrors the fields OpenBot's recall tool reads from its conversation messages.
struct BotRecallToolCall: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let arguments: String

    init(id: String, name: String, arguments: String = "") {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

/// One conversation message as far as recall is concerned. A tool result is a
/// message with `role == "tool"`, a `toolCallId`, and optionally a `toolName`.
struct BotRecallMessage: Codable, Equatable, Sendable {
    let role: String
    let content: String
    let toolCalls: [BotRecallToolCall]
    let toolCallId: String?
    let toolName: String?

    init(
        role: String,
        content: String = "",
        toolCalls: [BotRecallToolCall] = [],
        toolCallId: String? = nil,
        toolName: String? = nil
    ) {
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolCallId = toolCallId
        self.toolName = toolName
    }

    static func user(_ content: String) -> BotRecallMessage {
        BotRecallMessage(role: "user", content: content)
    }

    static func assistant(content: String = "", toolCalls: [BotRecallToolCall] = []) -> BotRecallMessage {
        BotRecallMessage(role: "assistant", content: content, toolCalls: toolCalls)
    }

    static func tool(callId: String, name: String? = nil, content: String) -> BotRecallMessage {
        BotRecallMessage(role: "tool", content: content, toolCallId: callId, toolName: name)
    }
}

/// Flattened earlier tool result harvested from a conversation.
struct BotRecallRecord: Equatable, Sendable {
    let callId: String
    let toolName: String
    let arguments: String
    let text: String
    let messageIndex: Int
}

/// A ranked search hit over earlier tool results.
struct BotRecallMatch: Equatable, Sendable {
    let callId: String
    let toolName: String
    let score: Int
    let snippet: String
    let text: String
    let messageIndex: Int
}

struct BotRecallParameterDefinition: Codable, Equatable, Sendable {
    let name: String
    let type: String
    let description: String
    let required: Bool

    init(name: String, type: String = "string", description: String, required: Bool = false) {
        self.name = name
        self.type = type
        self.description = description
        self.required = required
    }
}

/// Tool metadata for coordinator registration alongside the other bot tools.
struct BotRecallToolDefinition: Codable, Equatable, Sendable {
    let name: String
    let description: String
    let parameters: [BotRecallParameterDefinition]

    var requiredParameterNames: [String] {
        parameters.filter(\.required).map(\.name)
    }

    /// JSON Schema object (`{"type":"object","properties":...}`) for adapters
    /// that register tools with a schema dictionary instead of typed metadata.
    var parameterSchema: [String: Any] {
        var properties: [String: Any] = [:]
        for parameter in parameters {
            properties[parameter.name] = [
                "type": parameter.type,
                "description": parameter.description
            ]
        }
        return [
            "type": "object",
            "properties": properties,
            "additionalProperties": false
        ]
    }
}

/// Pure recall implementation matching OpenBot's `recall_earlier_results`
/// contract: lookup by `call_id` returns the whole earlier result (cut at
/// 20,000 characters); lookup by `words` requires every token to appear in
/// the tool name, arguments or result text, newest first, at most three hits.
enum BotRecallTool {
    static let name = "recall_earlier_results"
    static let maxCharacters = 20_000
    static let maxMatches = 3
    static let cutSuffix = "\n\n[Cut here: what was recalled ran past 20,000 characters.]"
    static let emptyQueryMessage = "Give the call_id a cleared result names, or a few words to look for."

    static let description =
        "Look up an earlier tool result from this conversation by its call_id, or search earlier tool results for a few words. Only the detail you ask for comes back, not the whole result. Read-only and needs no approval."

    static let definition = BotRecallToolDefinition(
        name: name,
        description: description,
        parameters: [
            BotRecallParameterDefinition(
                name: "call_id",
                description: "The call_id printed beside a tool call in this conversation. Use when you know which tool result you need."
            ),
            BotRecallParameterDefinition(
                name: "words",
                description: "A few words to look for in earlier tool results. All of them must appear. Use when you don't know the call_id."
            )
        ]
    )

    // MARK: - Tokenizing

    static func tokens(in query: String) -> [String] {
        query
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
    }

    // MARK: - Records

    /// Earlier tool results, excluding recall's own results so the tool never
    /// feeds itself back to the model.
    static func records(from messages: [BotRecallMessage]) -> [BotRecallRecord] {
        var callsById: [String: BotRecallToolCall] = [:]
        for message in messages {
            for call in message.toolCalls {
                callsById[call.id] = call
            }
        }

        var records: [BotRecallRecord] = []
        for (index, message) in messages.enumerated() {
            guard message.role == "tool",
                  let callId = message.toolCallId,
                  !callId.isEmpty else {
                continue
            }
            let call = callsById[callId]
            let name = call?.name ?? message.toolName ?? ""
            if name == self.name || message.toolName == self.name {
                continue
            }
            records.append(
                BotRecallRecord(
                    callId: callId,
                    toolName: name,
                    arguments: call?.arguments ?? "",
                    text: message.content,
                    messageIndex: index
                )
            )
        }
        return records
    }

    // MARK: - Search

    static func matches(records: [BotRecallRecord], words query: String, limit: Int = maxMatches) -> [BotRecallMatch] {
        let terms = tokens(in: query)
        return ranked(records, terms: terms, limit: limit).map { hit in
            let record = hit.record
            let source = record.text.isEmpty ? record.arguments : record.text
            return BotRecallMatch(callId: record.callId, toolName: record.toolName, score: hit.score,
                                  snippet: makeSnippet(in: source, tokens: terms), text: record.text,
                                  messageIndex: record.messageIndex)
        }
    }

    private struct Hit {
        let record: BotRecallRecord
        let score: Int
    }

    /// Search only until the newest eligible results fill the window. Ranking
    /// reorders that window, never pulls an older result ahead of a newer one.
    private static func ranked(_ records: [BotRecallRecord], terms: [String], limit: Int) -> [Hit] {
        guard !terms.isEmpty, limit > 0 else { return [] }
        // A token cannot span the newline between fields. File names, paths
        // and diagnostics often have an ASCII separator or digit absent from
        // the entire log. These bytes are invariant under Unicode lowercasing.
        let probe = terms.lazy.compactMap { term -> (String, UInt8)? in
            guard let byte = term.utf8.first(where: { byte in
                switch byte {
                case 45...58, 64, 95: return true // - . / 0...9 : @ _
                default: return false
                }
            }) else { return nil }
            return (term, byte)
        }.first
        var results: [Hit] = []
        for record in records.reversed() {
            let displayName = displayName(for: record.toolName)
            if let (term, byte) = probe, record.text.utf8.count > 1024,
               !record.text.utf8.contains(byte),
               !displayName.lowercased().contains(term),
               !record.arguments.lowercased().contains(term) {
                continue
            }
            let haystack = "\(displayName)\n\(record.arguments)\n\(record.text)".lowercased()
            guard terms.allSatisfy({ haystack.contains($0) }) else { continue }

            // Swift String ranges count non-overlapping graphemes, as the
            // original split did, without building all the intervening strings.
            let score = terms.reduce(0) { $0 + haystack.ranges(of: $1).count }
            results.append(Hit(record: record, score: score))
            if results.count >= limit { break }
        }
        // Swift's stable sort keeps the newest-first order for ties.
        return results.sorted { $0.score > $1.score }
    }

    private static func makeSnippet(in text: String, tokens: [String], radius: Int = 120) -> String {
        guard !text.isEmpty else { return "" }
        var firstHit: Range<String.Index>?
        for token in tokens {
            guard let range = text.range(of: token, options: [.caseInsensitive]) else { continue }
            if let current = firstHit {
                if range.lowerBound < current.lowerBound { firstHit = range }
            } else {
                firstHit = range
            }
        }
        guard let hit = firstHit else {
            let collapsed = collapsedWhitespace(text)
            if collapsed.count <= radius * 2 { return collapsed }
            return String(collapsed.prefix(radius * 2)) + "..."
        }

        let start = text.index(hit.lowerBound, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(hit.upperBound, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
        var snippet = collapsedWhitespace(String(text[start..<end]))
        if start > text.startIndex { snippet = "..." + snippet }
        if end < text.endIndex { snippet += "..." }
        return snippet
    }

    private static func collapsedWhitespace(_ value: String) -> String {
        value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    // MARK: - Lookup

    static func displayName(for toolName: String) -> String {
        toolName.isEmpty ? "a tool" : toolName
    }

    static func format(callId: String, toolName: String, text: String) -> String {
        "Result of \(displayName(for: toolName)) (call_id \"\(callId)\"):\n\(text)"
    }

    static func format(_ record: BotRecallRecord) -> String {
        format(callId: record.callId, toolName: record.toolName, text: record.text)
    }

    static func cut(_ text: String) -> String {
        guard text.utf16.count > maxCharacters else { return text }
        let prefix = String(decoding: text.utf16.prefix(maxCharacters), as: UTF16.self)
        return prefix + cutSuffix
    }

    /// Share the UTF-16 budget across headers, separators and results. Never
    /// join multi-megabyte strings just to cut off everything past the limit.
    private static func render(_ records: [BotRecallRecord]) -> String {
        var units: [UInt16] = []
        for (index, record) in records.enumerated() {
            let fields = [index == 0 ? "Result of " : "\n\nResult of ",
                          displayName(for: record.toolName), " (call_id \"", record.callId, "\"):\n",
                          record.text]
            for field in fields {
                units.append(contentsOf: field.utf16.prefix(maxCharacters + 1 - units.count))
                if units.count > maxCharacters {
                    return String(decoding: units.prefix(maxCharacters), as: UTF16.self) + cutSuffix
                }
            }
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// Already paired tool results from the live conversation skip the
    /// intermediate message stream and never need a second call-id lookup.
    static func recall(records: [BotRecallRecord], callId: String?, words: String?) -> String {
        if let id = callId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            guard let record = records.first(where: { $0.callId == id }) else {
                return "No earlier result in this conversation has call_id \"\(id)\"."
            }
            return render([record])
        }
        let terms = tokens(in: words ?? "")
        guard !terms.isEmpty else { return emptyQueryMessage }
        let hits = ranked(records, terms: terms, limit: maxMatches)
        guard !hits.isEmpty else {
            return "No earlier result in this conversation contains all of: \(terms.joined(separator: " "))."
        }
        return render(hits.map(\.record))
    }

    static func recall(messages: [BotRecallMessage], callId: String) -> String {
        recall(records: records(from: messages), callId: callId, words: nil)
    }

    static func recall(messages: [BotRecallMessage], words: String) -> String {
        recall(records: records(from: messages), callId: nil, words: words)
    }

    static func recall(messages: [BotRecallMessage], arguments: [String: Any]) -> String {
        recall(records: records(from: messages), callId: arguments["call_id"] as? String,
               words: arguments["words"] as? String)
    }

    static func recall(messages: [BotRecallMessage], argumentsJSON: String) -> String {
        guard let data = argumentsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let arguments = object as? [String: Any] else {
            return emptyQueryMessage
        }
        return recall(messages: messages, arguments: arguments)
    }
}

/// Coordinator-facing handler. The provider closure lets the caller hand over
/// the live conversation whenever the model invokes the tool.
struct BotRecallToolHandler: Sendable {
    typealias MessagesProvider = @Sendable () -> [BotRecallMessage]

    private let provider: MessagesProvider

    init(messages: [BotRecallMessage]) {
        self.provider = { messages }
    }

    init(provider: @escaping MessagesProvider) {
        self.provider = provider
    }

    func handle(callId: String? = nil, words: String? = nil) -> String {
        let messages = provider()
        if let callId, !callId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return BotRecallTool.recall(messages: messages, callId: callId)
        }
        if let words, !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return BotRecallTool.recall(messages: messages, words: words)
        }
        return BotRecallTool.emptyQueryMessage
    }

    func handle(arguments: [String: Any]) -> String {
        BotRecallTool.recall(messages: provider(), arguments: arguments)
    }

    func handle(argumentsJSON: String) -> String {
        BotRecallTool.recall(messages: provider(), argumentsJSON: argumentsJSON)
    }
}
