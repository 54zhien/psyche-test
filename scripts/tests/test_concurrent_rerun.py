"""Run with python3 -B scripts/tests/test_concurrent_rerun.py.
Exercise the real retry entry point, store transaction and orphan scan in memory.
"""
from pathlib import Path
import platform
import subprocess
import tempfile
import unittest

from test_chat_review import ENTITY, HELPERS, STORE, method, src

LOAD = "Agent/Chat/AIChatViewModel+Persistence+LoadSession.swift"
RERUN = "Agent/Chat/AIChatViewModel+Rerun.swift"
LOOP = "Agent/Chat/AIChatViewModel+AgentLoop.swift"
MODELS = "Agent/Chat/ChatStoreModels.swift"


def section(file, start, end):
    code = src(file)
    first = code.index(start)
    return code[first:code.index(end, first)]


code = r'''
import Foundation
import SQLite3
''' + section(MODELS, "enum MessageRole:", "/// A compact boundary") + section(
    "Providers/AgentProvider.swift", "enum AgentContentPart:", "// MARK: - Stream Events") + section(
    RERUN, "struct ToolRerunCut:", "extension AIChatViewModel") + r'''
struct Row {
    let id, sessionId: String
    let role: MessageRole
    let parts: [ContentPart]
    var isToolResultOnly: Bool { true }
    var sortOrder: Int { 80 }
}
typealias RawMessage = Row
typealias ChatMessage = Bubble
actor ChatStore {
    static let shared = ChatStore()
    var db: OpaquePointer?
    var pendingSyncSessionIds = Set<String>()
    static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    static func colText(_ s: OpaquePointer?, _ i: Int32) -> String { String(cString: sqlite3_column_text(s, i)) }
    func invalidateSessionListCache(sessionId: String) {}
    func recomputeStoredPreview(sessionId: String) {}
    func markDirty(recordType: String, recordId: String, operation: String = "upsert") {
        sql("INSERT INTO dirty VALUES ('\(recordId)', '\(operation)')")
    }
    func sql(_ query: String) { precondition(sqlite3_exec(db, query, nil, nil, nil) == SQLITE_OK, query) }
    func loadSingleMessage(id: String) -> Row? {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let query = "SELECT session_id, role, parts_json FROM messages WHERE id = ?"
        precondition(sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK)
        bindText(stmt, index: 1, value: id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Row(id: id, sessionId: Self.colText(stmt, 0), role: MessageRole(rawValue: Self.colText(stmt, 1))!,
                   parts: Self.decodeJSONColumn([ContentPart].self, from: stmt, at: 2, using: JSONDecoder())!)
    }
    func seed(_ calls: [ContentPart], _ results: [ContentPart], _ fault: String) {
        precondition(sqlite3_open(":memory:", &db) == SQLITE_OK)
        sql("""
          CREATE TABLE messages(id TEXT PRIMARY KEY, session_id, role, parts_json, created_at,
              sort_order INTEGER, updated_at, part_flags, error_info);
          CREATE TABLE dirty(id,operation);
          CREATE TABLE sessions(id PRIMARY KEY,updated_at);
          INSERT INTO sessions VALUES ('s',0);
          INSERT INTO messages VALUES ('outside','other','user','[]',0,100,0,0,NULL);
          """)
        func insert(_ id: String, _ role: String, _ parts: [ContentPart], _ order: Int) {
            let json = String(decoding: try! JSONEncoder().encode(parts), as: UTF8.self)
            sql("INSERT INTO messages VALUES('\(id)','s','\(role)','\(json)',0,\(order),0,0,NULL)")
        }
        insert("asst","assistant",calls,40)
        insert("result","user",results,80)
        insert("tail","assistant",[.text("drop")],80)
        if fault == "stale" { insert("new","user",[.text("new")],90) }
        if fault == "update" {
            sql("CREATE TRIGGER fail BEFORE UPDATE ON messages WHEN old.id='result' BEGIN SELECT RAISE(ABORT,'update'); END")
        }
        if fault == "delete" {
            sql("CREATE TRIGGER fail BEFORE DELETE ON messages BEGIN SELECT RAISE(ABORT,'delete'); END")
        }
        if fault == "commit" {
            // A deferred foreign key fails at COMMIT, after both rewrites and DELETE.
            sql("""
                PRAGMA foreign_keys = ON;
                CREATE TABLE retained(id REFERENCES messages(id) DEFERRABLE INITIALLY DEFERRED);
                INSERT INTO retained VALUES('tail');
                """)
        }
    }
    func prepend(_ rows: [Row]) {
        for (i, row) in rows.enumerated() {
            let json = String(decoding: try! JSONEncoder().encode(row.parts), as: UTF8.self)
            sql("INSERT INTO messages VALUES('\(row.id)','s','\(row.role.rawValue)','\(json)',0,\(i),0,0,NULL)")
        }
    }
    func check(_ calls: [ContentPart], _ results: [ContentPart], _ failed: Bool) {
        precondition(sqlite3_get_autocommit(db) != 0 && loadSingleMessage(id:"outside") != nil)
        precondition((loadSingleMessage(id:"tail") != nil) == failed)
        precondition(loadSingleMessage(id:"asst")?.parts == (calls.isEmpty ? nil : calls))
        precondition(loadSingleMessage(id:"result")?.parts == (results.isEmpty ? nil : results))
        if failed {
            var stmt: OpaquePointer?
            precondition(sqlite3_prepare_v2(db, "SELECT 1 FROM dirty", -1, &stmt, nil) == SQLITE_OK)
            precondition(sqlite3_step(stmt) == SQLITE_DONE)
            sqlite3_finalize(stmt)
        }
        precondition(sqlite3_close(db) == SQLITE_OK)
        db = nil
    }
''' + "".join(method(STORE, name) for name in (
    "enum StoredToolPart:", "private static func bindJSON(", "static func decodeJSONColumn<",
    "func truncateForToolRetry(", "private func removeVerifiedTail(", "func sessionWriteStats(")
) + method(HELPERS, "func bindText(") + method(HELPERS, "func touchSession(") + section(
    "Agent/Chat/ChatStore+SessionCRUD.swift", "    static let partFlagHasText:", "    /// Compute part_flags from") + r'''
}

struct Block {
    enum Kind { case tool, text }
    let id = UUID(), content = "prior"
    var kind = Kind.tool
    var toolUseId: String?
}
final class Bubble {
    let id = UUID()
    let role = MessageRole.assistant
    var historySourceIds: Set<String> = ["asst", "tail"]
    var lastSourceSortOrder: Int?, error: String?
    var blocks: [Block] = []
    var toolRowVersions: [String: [ContentPart]] = [:]
    var toolRows: Bubble { self }
    var parts: [String: [ContentPart]] {
        get { toolRowVersions }
        set { toolRowVersions = newValue }
    }
''' + method(RERUN, "@MainActor func recordToolRow(") + r'''
}
struct ToolSnapshotItem { let id: String }
enum ReplyTimeline { static func isPeerAssignment(_ bubbles: ArraySlice<Bubble>) -> Bool { false } }
func AppLocalized(_ message: String) -> String { message }
struct Signal { func send() {}; func warning(_ s: String) {} }
let logger = Signal()
@MainActor final class VM {
    var sessionId: String? = "s", errorMessage: String?
    var isProcessing = false, isTruncatingForRetry = false, transitionSuspended = false
    var canResume = false, userDidCancel = false, delegationResultsMuted = false
    var lastKnownDbCount = 0, lastKnownDbSortOrder = 0, launches = 0
    var toolSnapshots: [ToolSnapshotItem] = [], agentHistory: [AgentMessage] = [], messages: [Bubble] = []
    let objectWillChange = Signal(), retrySnapshotReloadSignal = Signal()
    static func applyToolResults(from: Row, to: Bubble, mediaResolver: Int, startingAt: Int) -> Int {
        precondition(to.historySourceIds.contains(from.id))
        return 1
    }
    func reloadResult(_ raw: Row, onto currentAssistant: Bubble?) {
        let resolver = 0
        var nextToolBlock = 0
        for raw in [raw] {
''' + section(LOAD, '            if raw.role == .user && raw.isToolResultOnly {',
              '            if raw.role == .assistant {') + r'''
        }
        precondition(nextToolBlock == 1 && currentAssistant?.lastSourceSortOrder == raw.sortOrder)
    }
    func settlePendingStop(before: String) {}
    func retryFromMessage(_ id: UUID) async { fatalError("unexpected whole-turn retry") }
    func launchRerunAgentLoop(label: String, resumeAt: Int?, resumeBlocks: Int?) {
        launches += 1
        let before = agentHistory.count
''' + section(LOOP, "        var allToolUseIds = Set<String>()", "        let orphanScanMs =") + r'''
        precondition(before == agentHistory.count && insertions.isEmpty && removedOrphanedResults == 0)
    }
''' + method("Agent/Chat/AIChatViewModel+Persistence+EffectiveHistory.swift", "static func pairingKey(") + "".join(
    method(RERUN, name) for name in ("static func toolRerunCut(", "func retryFromToolBlock(",
                                     "func rebuildToolSnapshotsFromMessages(")) + r'''
}
@MainActor func run(_ size: Int, target: Int, text: Bool = false, fault: String = "") async {
    let vm = VM(), bubble = Bubble(), store = ChatStore.shared
    let ids = Array(["A","B","C","D"].prefix(size))
    let useIDs = ids.map { $0 + "|fc_" + $0 }
    let ref = MediaRef(id: "image", relativePath: "x", mimeType: "image/png", originalFileName: nil)
    let snap = ToolSnapshot(type: .image, text: nil, mediaRef: ref, duration: 2.5)
    let calls: [ContentPart] = (text ? [.text("prior")] : []) + useIDs.map {
        .toolUse(ToolUse(toolUseId: $0, name: "write", input: "{}", description: nil, thoughtSignature: "sig-\($0)"))
    }
    let results: [ContentPart] = ids.map {
        .toolResult(ToolResult(toolUseId: $0, output: "真实结果-\($0)", success: true, mediaRef: ref,
            snapshot: snap, pageURL: "https://example.org", status: "success"))
    } + [.text("hidden reminder")]
    bubble.recordToolRow(Row(id: "asst", sessionId: "s", role: .assistant, parts: calls))
    vm.reloadResult(Row(id: "result", sessionId: "s", role: .user, parts: results), onto: bubble)
    var storedResults = results
    if fault == "content" || fault == "snapshot" {
        storedResults[0] = .toolResult(ToolResult(toolUseId: "A",
            output: fault == "content" ? "synced result" : "真实结果-A", success: true, mediaRef: ref,
            snapshot: fault == "snapshot" ? nil : snap, pageURL: "https://example.org", status: "success"))
    }
    await store.seed(calls, storedResults, fault)
    let toolBlocks = useIDs.map { Block(toolUseId: $0) }
    bubble.blocks = (text ? [Block(kind: .text)] : []) + toolBlocks
    vm.messages = [bubble, Bubble()]
    vm.toolSnapshots = useIDs.map { ToolSnapshotItem(id: $0) }
    let uses: [AgentContentPart] = useIDs.map { .toolUse(id: $0, name: "write", input: [:]) }
    let outputs: [AgentContentPart] = ids.map {
        .toolResult(id: $0, name: "write", content: "真实结果-\($0)", isError: false, imageData: Data([42]))
    }
    vm.agentHistory = [
        AgentMessage(role: .assistant, parts: (text ? [.text("prior")] : []) + uses, dbMessageId: "asst"),
        AgentMessage(role: .user, parts: outputs + [.text("hidden reminder")], dbMessageId: "result"),
        AgentMessage(role: .assistant, parts: [.text("drop")], dbMessageId: "tail")
    ]
    if fault == "reversed" { vm.agentHistory[0].parts.reverse() }
    if fault == "missing" { vm.agentHistory[1].parts.removeFirst() }
    vm.retryFromToolBlock(blockId: toolBlocks[target].id)
    precondition(vm.launches == 0 && vm.agentHistory.count == 3 && vm.messages.count == 2)
    while vm.isTruncatingForRetry { await Task.yield() }
    if !fault.isEmpty {
        precondition(vm.launches == 0 && vm.errorMessage != nil && vm.agentHistory.count == 3)
        precondition(vm.messages.count == 2 && bubble.blocks.count == size && vm.toolSnapshots.count == size)
        precondition(bubble.historySourceIds == ["asst", "result", "tail"])
        precondition(bubble.toolRowVersions["result"] == results)
        await store.check(calls, storedResults, true)
        return
    }
    let keptCount = target + (text ? 1 : 0)
    await store.check(Array(calls.prefix(keptCount)), Array(results.prefix(target)), false)
    precondition(vm.launches == 1 && vm.lastKnownDbCount == vm.agentHistory.count)
    precondition(vm.toolSnapshots.map(\.id) == Array(useIDs.prefix(target)))
    if keptCount == 0 { precondition(vm.messages.isEmpty && vm.agentHistory.isEmpty); return }
    let keptIDs = target == 0 ? ["asst"] : ["asst", "result"]
    precondition(vm.messages.count == 1 && bubble.blocks.count == keptCount && bubble.historySourceIds == Set(keptIDs))
    precondition(vm.agentHistory.compactMap(\.dbMessageId) == keptIDs)
    precondition(vm.agentHistory[0].parts.count == keptCount)
    precondition(bubble.toolRowVersions["asst"] == Array(calls.prefix(keptCount)))
    precondition(bubble.blocks.compactMap(\.toolUseId) == Array(useIDs.prefix(target)))
    guard target > 0 else { precondition(bubble.toolRowVersions["result"] == nil); return }
    precondition(bubble.toolRowVersions["result"] == Array(results.prefix(target)))
    precondition(vm.agentHistory[1].parts.count == target)
    for i in 0..<target {
        guard case .toolResult(let id, _, let output, false, let image, _, _, _, _) = vm.agentHistory[1].parts[i]
        else { fatalError("lost real result") }
        precondition(id == ids[i] && output == "真实结果-\(id)" && image == Data([42]))
    }
}
// Two tool rounds share one assistant bubble. A sync edit can keep the
// same row ID, tool ID and sort order while changing its payload.
@MainActor func runMerged(target: Int, changed: String?) async {
    let vm = VM(), bubble = Bubble(), store = ChatStore.shared
    func call(_ id: String, input: String = "{}") -> ContentPart {
        .toolUse(ToolUse(toolUseId: id, name: "write", input: input, description: nil, thoughtSignature: nil))
    }
    func output(_ id: String, value: String = "original") -> ContentPart {
        .toolResult(ToolResult(toolUseId: id, output: value, success: true, mediaRef: nil,
                               snapshot: nil, pageURL: nil, status: "success"))
    }
    func prior(_ changed: String?) -> [Row] {
        [Row(id: "first", sessionId: "s", role: .assistant,
             parts: [call("A", input: changed == "first" ? #"{"new":true}"# : "{}")]),
         Row(id: "answer", sessionId: "s", role: .user,
             parts: [output("A", value: changed == "answer" ? "synced" : "original")])]
    }
    let calls = [call("B"), call("C")], results = [output("B"), output("C")]
    let original = prior(nil), stored = prior(changed)
    bubble.recordToolRow(original[0])
    vm.reloadResult(original[1], onto: bubble)
    bubble.recordToolRow(Row(id: "asst", sessionId: "s", role: .assistant, parts: calls))
    vm.reloadResult(Row(id: "result", sessionId: "s", role: .user, parts: results), onto: bubble)
    bubble.blocks = ["A","B","C"].map { Block(toolUseId: $0) }
    vm.messages = [bubble, Bubble()]
    vm.toolSnapshots = ["A","B","C"].map { ToolSnapshotItem(id: $0) }
    func use(_ id: String) -> AgentContentPart { .toolUse(id: id, name: "write", input: [:]) }
    func result(_ id: String) -> AgentContentPart {
        .toolResult(id: id, name: "write", content: "original", isError: false)
    }
    vm.agentHistory = [
        AgentMessage(role: .assistant, parts: [use("A")], dbMessageId: "first"),
        AgentMessage(role: .user, parts: [result("A")], dbMessageId: "answer"),
        AgentMessage(role: .assistant, parts: [use("B"),use("C")], dbMessageId: "asst"),
        AgentMessage(role: .user, parts: [result("B"),result("C")], dbMessageId: "result"),
        AgentMessage(role: .assistant, parts: [.text("drop")], dbMessageId: "tail")
    ]
    await store.seed(calls, results, "")
    await store.prepend(stored)
    let versions = bubble.toolRowVersions, sources = bubble.historySourceIds
    vm.retryFromToolBlock(blockId: bubble.blocks[target].id)
    while vm.isTruncatingForRetry { await Task.yield() }
    for row in stored {
        let saved = await store.loadSingleMessage(id: row.id)
        precondition(saved?.parts == row.parts)
    }
    if changed != nil {
        precondition(vm.errorMessage != nil && vm.launches == 0)
        precondition(vm.agentHistory.count == 5 && vm.messages.count == 2)
        precondition(bubble.toolRowVersions == versions && bubble.historySourceIds == sources)
        precondition(bubble.blocks.compactMap(\.toolUseId) == ["A","B","C"] && vm.toolSnapshots.count == 3)
        await store.check(calls, results, true)
    } else {
        precondition(vm.launches == 1 && vm.agentHistory.count == 2 * target && vm.messages.count == 1)
        precondition(bubble.historySourceIds == Set(vm.agentHistory.compactMap(\.dbMessageId)))
        precondition(bubble.blocks.compactMap(\.toolUseId) == Array(["A","B"].prefix(target)))
        await store.check(Array(calls.prefix(target-1)), Array(results.prefix(target-1)), false)
    }
}
for target in [1, 2] {
    for changed: String? in [nil, "answer", "first"] { await runMerged(target: target, changed: changed) }
}
await run(2, target: 1)
await run(3, target: 1)
await run(4, target: 2, text: true)
await run(1, target: 0)
await run(3, target: 0, text: true)
await run(2, target: 1, fault: "reversed")
await run(2, target: 0, fault: "reversed")
for fault in ["content", "snapshot", "missing", "stale", "update", "delete", "commit"] { await run(3, target: 1, fault: fault) }
print("ConcurrentRerun PASS: SQLite, real results, snapshots, merged sources, orphan scan, stale tail and rollback")
'''


def sqlite_flags(out):
    if platform.system() != "Linux":
        return [], []
    # Minimal WSL installations may have the runtime and xtool SDK only.
    header = Path("/usr/include/sqlite3.h")
    if not header.exists():
        sdk = Path.home() / ".config/xtool/components/xcode/Xcode.app/Contents/Developer/Platforms"
        header = sdk / "iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/usr/include/sqlite3.h"
    (out / "module.modulemap").write_text(f'module SQLite3 {{ header "{header}" export * }}\n')
    return ["-I", str(out)], ["-Xlinker", "-l:libsqlite3.so.0"]


def transaction_fixture():
    # Keep the same production members as the macOS test_chat_review fixture.
    template = src("PsycheTests/Standalone/ChatTransactionFixture.swift.in")
    methods = "".join(method(STORE, name) for name in (
        "func appendMessage(", "func appendMessages(", "func truncateForRetry(",
        "private func removeVerifiedTail("))
    methods += "".join(method(HELPERS, "func " + name + "(") for name in (
        "nextSortOrder", "touchSession", "bindText", "bindOptionalText"))
    identity = method(ENTITY, "static func identifier(") + method(ENTITY, "static func decode(")
    return template.replace("// STORE_METHODS", methods).replace("// ENTITY_METHODS", identity)


class ConcurrentRerunTests(unittest.TestCase):
    def test_chat_transaction_fixture(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp)
            imports, linker = sqlite_flags(out)
            main = out / "main.swift"
            main.write_text(transaction_fixture(), encoding="utf-8")
            subprocess.run(["swiftc", "-typecheck", *imports, str(main)], check=True, timeout=100)
            # macOS already runs it via xcrun in test_chat_review.
            if platform.system() == "Linux":
                subprocess.run(["swiftc", *imports, *linker, str(main), "-o", str(out / "check")],
                               check=True, timeout=100)
                subprocess.run([str(out / "check")], check=True, timeout=30)

    def test_atomic_retry_keeps_matching_results_and_refuses_stale_rows(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp)
            imports, linker = sqlite_flags(out)
            main = out / "main.swift"
            main.write_text(code, encoding="utf-8")
            subprocess.run(["swiftc", *imports, *linker, str(main), "-o", str(out / "check")], check=True, timeout=100)
            subprocess.run([str(out / "check")], check=True, timeout=30)


if __name__ == "__main__":
    unittest.main()
