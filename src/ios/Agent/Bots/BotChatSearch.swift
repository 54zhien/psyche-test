//  Foundation-only on purpose: must compile standalone via
//  `xcrun swiftc src/ios/Agent/Bots/BotChatSearch.swift ...` without UIKit,
//  SwiftUI, SQLite3, or LLMTypes.
//
//  DS-Bot parity: a Bot can search its own earlier parts and
//  condensed messages through `read_own_chat`.

import Foundation

struct BotChatSearchMessage: Equatable, Sendable {
    let id: String
    let role: String
    let text: String
    let sortOrder: Int

    init(id: String, role: String, text: String, sortOrder: Int) {
        self.id = id
        self.role = role
        self.text = text
        self.sortOrder = sortOrder
    }
}

struct BotChatSearchPart: Equatable, Sendable {
    let sessionId: String
    let partIndex: Int
    let title: String
    let isArchived: Bool
    let updatedAt: TimeInterval
    let messages: [BotChatSearchMessage]

    init(
        sessionId: String,
        partIndex: Int,
        title: String,
        isArchived: Bool,
        updatedAt: TimeInterval,
        messages: [BotChatSearchMessage]
    ) {
        self.sessionId = sessionId
        self.partIndex = partIndex
        self.title = title
        self.isArchived = isArchived
        self.updatedAt = updatedAt
        self.messages = messages
    }
}

struct BotChatSearchHit: Equatable, Sendable {
    let sessionId: String
    let partIndex: Int
    let title: String
    let isArchived: Bool
    let role: String
    let snippet: String
    let score: Int
    let sortOrder: Int
    let updatedAt: TimeInterval
}

enum BotChatSearch {
    static let maxSnippetChars = 640

    /// Lowercased query tokens. Whitespace and common Chinese/English punctuation split tokens.
    static func tokenize(_ query: String) -> [String] {
        let separators = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: ",，、;；|/\\"))
        return query
            .lowercased()
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Keep only the best rows. A part delivered by the database has no
    /// messages attached, so a winner never retains a page of unrelated text.
    struct Ranking {
        private struct Candidate {
            let part: BotChatSearchPart
            let message: BotChatSearchMessage
            let score: Int

            func precedes(_ other: Self) -> Bool {
                if score != other.score { return score > other.score }
                if part.updatedAt != other.part.updatedAt { return part.updatedAt > other.part.updatedAt }
                if part.partIndex != other.part.partIndex { return part.partIndex > other.part.partIndex }
                return message.sortOrder > other.message.sortOrder
            }
        }

        let limit: Int
        let phrase: String
        let tokens: [String]
        private let lowerPhrase: String
        private let needsLowercase: Bool
        private var best: [Candidate] = []
        var recent: Bool { phrase.isEmpty }
        var isFull: Bool { best.count == limit }

        init(query: String, limit: Int) {
            self.limit = max(1, min(limit, 50))
            phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
            tokens = tokenize(phrase)
            lowerPhrase = phrase.lowercased()
            needsLowercase = lowerPhrase != phrase.uppercased()
            best.reserveCapacity(self.limit)
        }

        /// When reading recent messages only, an older segment cannot
        /// outrank the last accepted row. Equal segment keys still compete.
        func canStop(before part: BotChatSearchPart) -> Bool {
            guard recent, isFull, let last = best.last?.part else { return false }
            return part.updatedAt < last.updatedAt ||
                (part.updatedAt == last.updatedAt && part.partIndex < last.partIndex)
        }

        mutating func consider(_ message: BotChatSearchMessage, in part: BotChatSearchPart) {
            let score: Int
            if recent {
                score = 0
            } else {
                guard !message.text.isEmpty else { return }
                let text = needsLowercase ? message.text.lowercased() : message.text
                var tokenMatches = 0
                var occurrences = 0
                for token in tokens {
                    // Past 20 only the presence of each remaining token
                    // matters. A repeated query token still contributes.
                    let count = countOccurrences(of: token, in: text, limit: max(1, 20 - occurrences))
                    if count > 0 {
                        tokenMatches += 1
                        occurrences += count
                    }
                }
                let phraseMatch = tokens.count == 1 && tokens[0] == lowerPhrase
                    ? tokenMatches != 0 : text.contains(lowerPhrase)
                guard phraseMatch || tokenMatches > 0 else { return }
                score = (phraseMatch ? 12 : 0) + tokenMatches * 4 + min(occurrences, 20)
                    + (message.role == "user" ? 1 : 0)
            }

            let candidate = Candidate(part: part, message: message, score: score)
            if isFull, let last = best.last, !candidate.precedes(last) { return }
            // Insert after ties, just like the stable sort on the full list.
            var low = 0
            var high = best.count
            while low < high {
                let mid = (low + high) / 2
                if candidate.precedes(best[mid]) { high = mid } else { low = mid + 1 }
            }
            if isFull { best.removeLast() }
            best.insert(candidate, at: low)
        }

        func results() -> [BotChatSearchHit] {
            best.map { item in
                let text = item.message.text
                let excerpt = recent ? bounded(text, limit: maxSnippetChars)
                    : snippet(from: text, matching: phrase, tokens: tokens)
                return BotChatSearchHit(
                    sessionId: item.part.sessionId, partIndex: item.part.partIndex,
                    title: item.part.title, isArchived: item.part.isArchived,
                    role: item.message.role, snippet: excerpt, score: item.score,
                    sortOrder: item.message.sortOrder, updatedAt: item.part.updatedAt
                )
            }
        }
    }

    static func search(parts: [BotChatSearchPart], query: String, limit: Int = 20) -> [BotChatSearchHit] {
        var ranking = Ranking(query: query, limit: limit)
        for part in parts {
            if ranking.recent {
                for message in part.messages.sorted(by: { $0.sortOrder < $1.sortOrder }).suffix(ranking.limit) {
                    ranking.consider(message, in: part)
                }
            } else {
                for message in part.messages { ranking.consider(message, in: part) }
            }
        }
        return ranking.results()
    }

    private static func countOccurrences(of needle: String, in haystack: String, limit: Int) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var searchRange = haystack.startIndex..<haystack.endIndex
        while let found = haystack.range(of: needle, options: [], range: searchRange) {
            count += 1
            if count >= limit { break }
            if found.upperBound == searchRange.upperBound { break }
            searchRange = found.upperBound..<haystack.endIndex
        }
        return count
    }

    private static func bounded(_ text: String, limit: Int) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let end = clean.index(clean.startIndex, offsetBy: limit, limitedBy: clean.endIndex),
              end < clean.endIndex else { return clean }
        return String(clean[..<end]) + "…"
    }

    private static func snippet(from text: String, matching phrase: String, tokens: [String]) -> String {
        let clean = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let cut = clean.index(clean.startIndex, offsetBy: maxSnippetChars, limitedBy: clean.endIndex),
              cut < clean.endIndex else { return clean }

        let needles = [phrase] + tokens
        var matchRange: Range<String.Index>?
        for needle in needles where !needle.isEmpty {
            if let found = clean.range(of: needle, options: [.caseInsensitive]) {
                matchRange = found
                break
            }
        }
        guard let found = matchRange else {
            return bounded(clean, limit: maxSnippetChars)
        }

        let start = clean.index(found.lowerBound, offsetBy: -220, limitedBy: clean.startIndex) ?? clean.startIndex
        let end = clean.index(found.upperBound, offsetBy: 360, limitedBy: clean.endIndex) ?? clean.endIndex
        var result = String(clean[start..<end])
        if start > clean.startIndex { result = "…" + result }
        if end < clean.endIndex { result += "…" }
        return bounded(result, limit: maxSnippetChars + 40)
    }
}
