import XCTest
@testable import Psyche

/// read_own_chat must keep its ranking, formatting and Bot ownership when
/// a transcript spans several database reads.
final class BotChatSearchTests: XCTestCase {
    private var root: URL!
    private var store: ChatStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = ChatStore(baseURL: root)
        store.exec("""
            INSERT INTO sessions(id, title, model_id, created_at, updated_at, source, bot_id, segment_index, is_archived_segment)
            VALUES ('old', 'Travel notes', 'm', 1, 10, 'bot', 'b', 1, 1),
                   ('new', 'Current',      'm', 2, 20, 'bot', 'b', 2, 0),
                   ('other', 'Elsewhere',  'm', 3, 30, 'bot', 'c', 1, 0),
                   ('room', 'Discussion',  'm', 4, 40, 'room','b', 3, 0)
            """)
    }

    override func tearDownWithError() throws {
        store = nil
        try FileManager.default.removeItem(at: root)
    }

    private func insert(_ id: String, _ parts: [ContentPart], in session: String = "new",
                        order: Int = 1, role: String = "user") throws {
        let encoded = try JSONEncoder().encode(parts)
        let json = String(decoding: encoded, as: UTF8.self).replacingOccurrences(of: "'", with: "''")
        store.exec("""
            INSERT INTO messages(id,session_id,role,created_at,sort_order,parts_json)
            VALUES ('\(id)','\(session)','\(role)',\(order),\(order),'\(json)')
            """)
    }

    func testRankByPhraseTokensOccurrencesAndRoleBeforeRecency() async throws {
        try insert("a", [.text("旅行 Paris 旅行 Paris")], in: "old")
        try insert("b", [.text("旅行 PARIS")])
        try insert("c", [.text("PARIS 和旅行")], order: 3, role: "assistant")
        try insert("d", [.text("旅行 Paris secret")], in: "other")
        try insert("e", [.text("旅行 Paris private")], in: "room")
        let hits = await store.searchOwnChat(botId: "b", query: "旅行 paris")
        XCTAssertEqual(hits.map(\.score), [25, 23, 10])
        XCTAssertEqual(hits.map(\.sessionId), ["old", "new", "new"])
        XCTAssertEqual(hits.map(\.isArchived), [true, false, false])
        for filter in ["old", "1", "TrAveL"] {
            let part = await store.searchOwnChat(botId: "b", query: "旅行", partFilter: filter)
            XCTAssertEqual(part.map(\.sessionId), ["old"])
        }
        let other = await store.searchOwnChat(botId: "b", query: "", partFilter: "other")
        XCTAssertTrue(other.isEmpty)
    }

    func testRecentReadsPastMalformedMessagesAndPreservesTiedRows() async throws {
        try insert("a", [.text("first")])
        try insert("b", [.text("second")])
        try insert("c", [.text("third")])
        try insert("d", [.text("fourth")], order: 2)
        try insert("e", [.text("older segment")], in: "old", order: 80)
        store.exec("""
            WITH RECURSIVE numbers(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM numbers WHERE i < 150)
            INSERT INTO messages(id,session_id,role,created_at,sort_order,parts_json)
            SELECT 'skip-'||i,'new','user',i,i+10,CASE WHEN i%2 THEN 'bad' ELSE '[]' END FROM numbers
            """)
        let recent = await store.searchOwnChat(botId: "b", query: " \n", limit: 3)
        XCTAssertEqual(recent.map(\.snippet), ["fourth", "second", "third"])
        let all = await store.searchOwnChat(botId: "b", query: "")
        XCTAssertEqual(all.map(\.snippet), ["fourth", "first", "second", "third", "older segment"])
    }

    func testOnlyOwnDirectSegmentsAreSearchableEvenForLegacyWorkerRows() async throws {
        store.exec("""
            INSERT INTO sessions(id, model_id, created_at, updated_at, source, bot_id, parent_session_id)
            VALUES ('room-legacy-b', 'm', 10, 100, 'bot', 'b', NULL),
                   ('child', 'm', 10, 100, 'bot', 'b', 'new')
            """)
        try insert("worker-row", [.text("shared marker")], in: "room-legacy-b")
        try insert("child-row", [.text("hidden marker")], in: "child")
        try insert("direct-row", [.text("own marker")], in: "old")
        for query in ["", "marker"] {
            let hits = await store.searchOwnChat(botId: "b", query: query)
            XCTAssertEqual(hits.map(\.snippet), ["own marker"])
        }
    }

    func testSingleOversizedToolRowCanBePassedWithoutLosingTheNextRow() async throws {
        let tool = ToolResult(toolUseId: "cmd", output: String(repeating: "字", count: 360_000) + " tail",
                              success: true, mediaRef: nil, snapshot: nil, pageURL: nil, status: nil)
        try insert("huge", [.toolResult(tool)])
        try insert("after", [.text("tail")], order: 2)
        let hits = await store.searchOwnChat(botId: "b", query: "tail")
        XCTAssertEqual(hits.map(\.snippet), ["tail"])
        let recent = await store.searchOwnChat(botId: "b", query: "")
        XCTAssertEqual(recent.count, 2)
        XCTAssertEqual(recent.last?.snippet.count, BotChatSearch.maxSnippetChars + 1)
    }

    func testKeysetDoesNotSkipTiesOrStopAtTheFirstFullPage() async {
        store.exec("""
            WITH RECURSIVE numbers(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM numbers WHERE i < 230)
            INSERT INTO messages(id,session_id,role,created_at,sort_order,parts_json)
            SELECT printf('m-%03d', i),'new','assistant',1,3,
                '[{"type":"text","value":"match '||i||CASE WHEN i=230 THEN ' match' ELSE '' END||'"}]'
            FROM numbers
            """)
        let hits = await store.searchOwnChat(botId: "b", query: "match", limit: 5000)
        XCTAssertEqual(hits.count, 50)
        XCTAssertEqual(hits.first?.snippet, "match 230 match")
        XCTAssertEqual(hits.last?.snippet, "match 49")
        let recent = await store.searchOwnChat(botId: "b", query: "", limit: -5)
        XCTAssertEqual(recent.map(\.snippet), ["match 230 match"])
    }

    func testSyntheticLabelsEscapedValuesAndUnicodeStillMatch() async throws {
        let image = MediaRef(id: "m", relativePath: "f", mimeType: "application/pdf", originalFileName: nil)
        let tool = ToolUse(toolUseId: "cmd", name: "shell", input: "https://example.org/a_b",
                           description: nil, thoughtSignature: nil)
        let output = ToolResult(toolUseId: "cmd", output: "failed!", success: false, mediaRef: nil,
                                snapshot: nil, pageURL: nil, status: nil)
        try insert("media", [.mediaRef(image)])
        try insert("call", [.toolUse(tool)], order: 2, role: "assistant")
        try insert("result", [.toolResult(output)], order: 3)
        try insert("text", [.text("Été 100% 👍")], order: 4)
        let queries = [
            ("[image]", "[Image]"), ("ima", "[Image]"), ("error", "[Result ERROR failed!]"),
            ("failed!]", "[Result ERROR failed!]"), ("https://example.org/a_b", "[Tool shell] https://example.org/a_b"),
            ("été", "Été 100% 👍"), ("100%", "Été 100% 👍")
        ]
        for (query, expected) in queries {
            let hits = await store.searchOwnChat(botId: "b", query: query)
            XCTAssertEqual(hits.map(\.snippet), [expected], query)
        }
    }

    func testCancelledLookupCannotReturnPartialHitsOrPoisonNextRead() async throws {
        try insert("msg", [.text("reply")])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await store.searchOwnChat(botId: "b", query: "reply")
        }
        let cancelled = await task.value
        XCTAssertTrue(cancelled.isEmpty)
        let fresh = await store.searchOwnChat(botId: "b", query: "reply")
        XCTAssertEqual(fresh.map(\.snippet), ["reply"])
    }
}
