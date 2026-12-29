import XCTest
@testable import Psyche

/// Exercise both search entry points against a private SQLite database.
/// Insert the persisted representation directly so corrupt and legacy rows
/// can be mixed with messages from the current encoder.
final class ChatSearchTests: XCTestCase {
    private var root: URL!
    private var store: ChatStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = ChatStore(baseURL: root)
        store.exec("""
            INSERT INTO sessions(id, title, model_id, created_at, updated_at, source, bot_id)
            VALUES ('chat', 'Roadmap', 'model', 1, 1, 'bot', 'b')
            """)
    }

    override func tearDownWithError() throws {
        store = nil
        try FileManager.default.removeItem(at: root)
    }

    private func insert(_ position: Int, _ parts: [ContentPart], role: String = "user") throws {
        let json = String(decoding: try JSONEncoder().encode(parts), as: UTF8.self)
            .replacingOccurrences(of: "'", with: "''")
        store.exec("""
            INSERT INTO messages(id, session_id, role, parts_json, created_at, sort_order)
            VALUES ('m\(position)', 'chat', '\(role)', '\(json)', \(position), \(position))
            """)
    }

    func testMoveSearchExcludesHiddenChildrenAndRoomWorkersEvenOnTitleHits() async throws {
        store.exec("""
            INSERT INTO sessions(id, title, model_id, created_at, updated_at, source, parent_session_id)
            VALUES ('child', 'Roadmap', 'm', 2, 2, 'bot', 'chat'),
                   ('worker', 'Roadmap', 'm', 3, 3, 'room', NULL),
                   ('room-legacy', 'Roadmap', 'm', 4, 4, NULL, NULL),
                   ('ordinary', 'Roadmap', 'm', 5, 5, NULL, NULL)
            """)
        let results = await store.searchSessions(query: "roadmap")
        XCTAssertEqual(results.map(\.session.id), ["ordinary", "chat"])
        XCTAssertTrue(results.allSatisfy(\.titleMatched))
    }

    func testMoveSearchKeepsSearchingAfterMalformedAndHiddenMatches() async throws {
        try insert(1, [.text("needle in the visible reply")])
        for i in 2...25 {
            try insert(i, [.text("<system-reminder>needle</system-reminder>")])
        }
        let older = await store.searchSessions(query: "needle")
        XCTAssertEqual(older.first?.matchSnippet, "needle in the visible reply")
        store.exec("""
            INSERT INTO messages(id, session_id, role, parts_json, created_at, sort_order)
            VALUES ('broken', 'chat', 'assistant', 'broken needle', 26, 26),
                   ('primitive', 'chat', 'user', '["needle"]', 27, 27)
            """)
        let afterDamage = await store.searchSessions(query: "needle")
        XCTAssertEqual(afterDamage.first?.matchSnippet, "needle in the visible reply")
    }

    func testSearchMatchesDecodedLiteralsAndKeepsWildcardsLiteral() async throws {
        try insert(1, [.text(#"See https://docs.example.org/a_b?x=100% or C:\Temp\notes and "quoted""#)])
        try insert(2, [.text("See https://docs.example.org/axb?x=1000")])
        for term in ["https://docs.example.org/a_b?x=100%", #"C:\Temp\notes"#, #""quoted""#, "a_b", "100%"] {
            let moved = await store.searchSessions(query: term)
            XCTAssertEqual(moved.map(\.session.id), ["chat"], term)
            XCTAssertTrue(moved.first?.matchSnippet?.contains(term) == true, term)
            let home = await store.homeHistory(query: term, excluding: [])
            XCTAssertEqual(home.map(\.messageId), ["m1"], term)
        }
    }

    func testPeerTurnIsHiddenThroughCallbacksAndToolResults() async throws {
        try insert(1, [.text("public needle")])
        try insert(2, [.text("<system-reminder>internal</system-reminder>"),
                       .text(BotPeerPromptKind.assignment.marker + "private needle")])
        try insert(3, [.text("private needle answer")], role: "assistant")
        try insert(4, [.text("<agent_callback>needle</agent_callback>")])
        try insert(5, [.toolResult(ToolResult(toolUseId: "t", output: "private needle tool",
                                              success: true, mediaRef: nil, snapshot: nil, pageURL: nil, status: nil))])
        try insert(6, [.text("private needle continuation")], role: "assistant")
        let home = await store.homeHistory(query: "needle", excluding: [])
        XCTAssertEqual(home.map(\.messageId), ["m1"])
        let moved = await store.searchSessions(query: "needle")
        XCTAssertEqual(moved.first?.matchSnippet, "public needle")
        try insert(7, [.text(BotPeerPromptKind.resume.marker + "internal needle")])
        try insert(8, [.text("public needle answer")], role: "assistant")
        let resumed = await store.homeHistory(query: "needle", excluding: [])
        XCTAssertEqual(resumed.map(\.messageId), ["m8", "m1"])
    }

    func testSearchUsesSameCaseMatchingAsHighlights() async throws {
        try insert(1, [.text("CAFÉ Привет")])
        for term in ["café", "привет"] {
            let sessions = await store.searchSessions(query: term)
            XCTAssertEqual(sessions.first?.matchSnippet, "CAFÉ Привет")
            let home = await store.homeHistory(query: term, excluding: [])
            XCTAssertEqual(home.map(\.messageId), ["m1"])
        }
    }

    func testMetadataOnlyMatchesAreSkippedWithoutHidingToolValues() async throws {
        let input = #"{"cmd":"open https:\/\/docs.example.org\/file"}"#
        let call = ToolUse(toolUseId: "opaque", name: "shell", input: input,
                           description: nil, thoughtSignature: "unrelated")
        try insert(1, [.toolUse(call)], role: "assistant")
        try insert(2, [.text("normal message")])
        for term in ["type", "value", "opaque", "unrelated"] {
            let result = await store.searchSessions(query: term)
            XCTAssertTrue(result.isEmpty, term)
            let home = await store.homeHistory(query: term, excluding: [])
            XCTAssertTrue(home.isEmpty, term)
        }
        let tool = await store.searchSessions(query: "https://docs.example.org/file")
        XCTAssertEqual(tool.first?.matchSnippet, "🔧 shell: open https://docs.example.org/file")
        let home = await store.homeHistory(query: "docs.example.org", excluding: [])
        XCTAssertTrue(home.isEmpty)
    }

    func testMoveSearchExcludesProtectedTitlesAndBodies() async throws {
        try insert(1, [.text("protected match")])
        for term in ["roadmap", "protected"] {
            let results = await store.searchSessions(query: term, excluding: ["chat"])
            XCTAssertTrue(results.isEmpty)
        }
        let unlocked = await store.searchSessions(query: "protected", excluding: [])
        XCTAssertEqual(unlocked.map(\.session.id), ["chat"])
    }

    func testRecentMoveTargetsApplyLimitAfterExclusionsWithoutTruncatingListCache() async {
        store.exec("""
            INSERT INTO sessions(id, title, model_id, created_at, updated_at, source, parent_session_id)
            VALUES ('child', NULL, 'm', 9, 9, 'bot', 'chat'),
                   ('worker', NULL, 'm', 8, 8, 'room', NULL),
                   ('room-legacy', NULL, 'm', 7, 7, NULL, NULL),
                   ('current', NULL, 'm', 6, 6, NULL, NULL),
                   ('protected', NULL, 'm', 5, 5, NULL, NULL),
                   ('a', NULL, 'm', 4, 4, NULL, NULL),
                   ('b', NULL, 'm', 3, 3, NULL, NULL);
            UPDATE sessions SET preview_text = '';
            """)
        for _ in 0..<2 {
            let recent = await store.recentMoveSessions(limit: 2, excluding: ["current", "protected"])
            XCTAssertEqual(recent.map(\.id), ["a", "b"])
            let limited = await store.listSessions(limit: 0)
            XCTAssertEqual(limited.map(\.id), ["child"])
            let full = await store.listSessions()
            XCTAssertEqual(full.count, 8)
            XCTAssertEqual(full.last?.id, "chat")
        }
        let deep = await store.searchSessions(query: "Roadmap")
        XCTAssertEqual(deep.map(\.session.id), ["chat"])
    }

    func testCancelledMoveSearchDoesNotAffectNextSearch() async throws {
        try insert(1, [.text("visible hit")])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await store.searchSessions(query: "visible")
        }
        let cancelled = await task.value
        XCTAssertTrue(cancelled.isEmpty)
        let fresh = await store.searchSessions(query: "visible")
        XCTAssertEqual(fresh.map(\.session.id), ["chat"])
    }

    func testSnippetWindowsKeepWholeGraphemesAndRespectLineBreaks() {
        let text = "before\r\n👩‍💻 writes notes\nend"
        XCTAssertEqual(ChatStore.searchHitLine(in: text, terms: ["writes"]), "👩‍💻 writes notes")
        XCTAssertEqual(ChatStore.searchHitLine(in: text, terms: ["notes"], maxLength: 8, lead: 2), "…s notes")
        XCTAssertEqual(ChatStore.searchHitLine(in: text, terms: ["writes"], maxLength: 5, lead: 1), "…writes…")
        let large = String(repeating: "字", count: 100_000)
        XCTAssertEqual(ChatStore.searchHitLine(in: large + "🙂target" + large,
                                               terms: ["target"], maxLength: 9, lead: 2), "…字🙂target字…")
        let word = "banana"
        let ranges = SearchKeywords.hitRanges(in: word, terms: ["ana"])
        XCTAssertEqual(ranges.map { String(word[$0]) }, ["anana"])
    }

    func testCLISearchFindsContentBeyondTheListPreviewAndIgnoresJSONKeys() async throws {
        let padding = String(repeating: "🙂文本", count: 900)
        try insert(1, [.text(padding + " rare-token"), .text("second piece")])
        try insert(2, [.text("should not match"), .text("<system-reminder>rare-token</system-reminder>")])
        try insert(3, [.text("another message")])
        let matches = await store.searchMessages(keywords: ["rare-token", "second"])
        XCTAssertEqual(matches.map(\.messageId), ["m1"])
        XCTAssertTrue(matches.first?.snippet.contains("rare-token") == true)
        XCTAssertTrue(matches.first?.snippet.contains("second piece") == true)
        XCTAssertLessThanOrEqual(matches.first?.snippet.count ?? 601, 600)
        XCTAssertEqual(matches.first?.sessionTitle, "Roadmap")
        for keywords in [["type"], ["value"], ["should", "rare-token"]] {
            let results = await store.searchMessages(keywords: keywords)
            XCTAssertTrue(results.isEmpty)
        }
    }

    func testCLISnippetKeepsAllNearbyHitsIncludingLongKeywords() async throws {
        let padding = String(repeating: "🙂", count: 750)
        let long = String(repeating: "中", count: 440)
        try insert(1, [.text(padding + "start " + long + " end" + padding)])
        let matches = await store.searchMessages(keywords: ["end", long, "start"])
        let snippet = try XCTUnwrap(matches.first?.snippet)
        XCTAssertTrue(snippet.hasPrefix("…") && snippet.hasSuffix("…"))
        XCTAssertTrue(snippet.contains("start " + long + " end"))
        XCTAssertLessThanOrEqual(snippet.count, 600)
    }

    func testCLISearchLimitsVisibleHitsAndKeepsInclusiveDatesAndLiteralTerms() async throws {
        let address = "https://docs.example.org/a_b"
        try insert(1, [.text("100% \(address)")])
        try insert(2, [.text("1000 https://docs.example.org/axb")])
        for i in 3...12 {
            try insert(i, [.text("<system-reminder>100% \(address)</system-reminder>")])
        }
        let literal = await store.searchMessages(sessionIds: ["chat"], keywords: ["100%", address], limit: 1)
        XCTAssertEqual(literal.map(\.messageId), ["m1"])
        let day = Date(timeIntervalSince1970: 1)
        let filtered = await store.searchMessages(sessionIds: ["chat"], keywords: ["100%"],
                                                  startDate: day, endDate: day)
        XCTAssertEqual(filtered.map(\.messageId), ["m1"])
        let other = await store.searchMessages(sessionIds: ["elsewhere"], keywords: ["100%"])
        XCTAssertTrue(other.isEmpty)
        let empty = await store.searchMessages(keywords: ["100"], limit: 0)
        XCTAssertTrue(empty.isEmpty)
    }

    func testCLIListCombinesTermsAcrossTitleAndDifferentVisibleMessages() async throws {
        try insert(1, [.text("First note")])
        try insert(2, [.text("See https://docs.example.org/a_b")])
        try insert(3, [.text("<system-reminder>internal</system-reminder>")])
        let matches = await store.querySessionsMeta(keywords: ["roadmap", "note", "https://docs.example.org/a_b"])
        XCTAssertEqual(matches.map(\.id), ["chat"])
        XCTAssertEqual(matches.first?.messageCount, 3)
        XCTAssertEqual(matches.first?.preview, "First note")
        for keyword in ["internal", "type", "a%b"] {
            let rejected = await store.querySessionsMeta(keywords: [keyword])
            XCTAssertTrue(rejected.isEmpty, keyword)
        }
    }

    func testCLIPagePreservesToolPayloadsAndGraphemeSafeTruncation() async throws {
        let call = ToolUse(toolUseId: "call", name: "shell", input: #"{"cmd":"echo hello"}"#,
                           description: nil, thoughtSignature: nil)
        let output = ToolResult(toolUseId: "call", output: "hello", success: true,
                                mediaRef: nil, snapshot: nil, pageURL: nil, status: nil)
        try insert(1, [.text("👩‍💻第一行"), .toolUse(call)], role: "assistant")
        try insert(2, [.toolResult(output)])
        try insert(3, [.text("exact")])
        let page = await store.loadMessagePage(sessionId: "chat", maxChars: 3, includeTools: true)
        XCTAssertEqual(page.map(\.messageId), ["m1", "m2", "m3"])
        XCTAssertEqual(page.first?.text, "👩‍💻第一")
        XCTAssertTrue(page.first?.truncated == true)
        XCTAssertEqual(page.first?.toolUses, [call])
        XCTAssertEqual(page.dropFirst().first?.toolResults, [output])
        let last = await store.loadMessagePage(sessionId: "chat", offset: 2, limit: 1, maxChars: 5)
        XCTAssertEqual(last.first?.text, "exact")
        XCTAssertFalse(last.first?.truncated ?? true)
        let noTools = await store.loadMessagePage(sessionId: "chat")
        XCTAssertTrue(noTools.allSatisfy { $0.toolUses.isEmpty && $0.toolResults.isEmpty })
    }

    func testCLIPageOmitsMultipleAttachmentEnvelopesAndKeepsMediaPlaceholders() async throws {
        let file = MediaRef(id: "i", relativePath: "file.png", mimeType: "image/png", originalFileName: "file.png")
        try insert(1, [.mediaRef(file)])
        try insert(2, [.text("before<user-attached-files>a</user-attached-files> and "
                              + "<user-attached-files>b</user-attached-files>after")])
        let page = await store.loadMessagePage(sessionId: "chat")
        XCTAssertEqual(page.map(\.text), ["[Image]", "before and after"])
        let whole = await store.searchMessages(keywords: ["after"])
        XCTAssertEqual(whole.map(\.snippet), ["before and after"])
    }

    func testToolTitleReminderIsNotSearchableButActualOutputIsPreserved() async throws {
        let result = ToolResult(toolUseId: "id", output: ToolTitleReminder.appending(to: "正常结果"),
                                success: true, mediaRef: nil, snapshot: nil, pageURL: nil, status: nil)
        try insert(1, [.toolResult(result)])
        let hidden = await store.searchSessions(query: ToolTitleReminder.marker)
        XCTAssertTrue(hidden.isEmpty)
        let shown = await store.searchSessions(query: "正常")
        XCTAssertEqual(shown.first?.matchSnippet, "🔧 正常结果")
    }
}
