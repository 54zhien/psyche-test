"""Exercise the iOS Bot recovery and Stop paths with an in-memory transcript."""
from pathlib import Path
import platform
import re
import subprocess
import tempfile
import unittest

if __package__:
    from .test_chat_review import HELPERS, IOS, SEND, STORE, method, src
else:
    from test_chat_review import HELPERS, IOS, SEND, STORE, method, src


BOT = "Agent/Bots/BotAPITriggerDispatcher.swift"
ROUTER = "Agent/Bots/BotWebhookTrigger.swift"
MODELS = "Agent/Chat/ChatStoreModels.swift"
VM = "Agent/Chat/AIChatViewModel.swift"
LOOP = "Agent/Chat/AIChatViewModel+AgentLoop.swift"
STOP = "Agent/Chat/AIChatViewModel+TurnCompletion.swift"
QUEUE = "Agent/Chat/AIChatViewModel+PromptQueue.swift"
PROGRAM = "Agent/Chat/AIChatViewModel+ProgrammaticPrompt.swift"
ENCODING = "Agent/Chat/AIChatViewModel+Persistence+MessageEncoding.swift"


def section(file, start, end):
    code = src(file)
    first = code.index(start)
    return code[first:code.index(end, first)]


def fixture():
    # Leave the HTTP transport, notifications and app singletons out. Drive
    # warm-up explicitly, with the real file-backed thread store in a temp dir.
    dispatcher = (section(BOT, "final class BotAPITriggerDispatcher", "        installSessionObservers()")
                  + "    }\n"
                  + method(BOT, "func threadStatus(")
                  + section(BOT, "    @MainActor\n    private func warmSessionCache", "    @MainActor\n    private func isSessionRunning")
                  + "    func isSessionRunningOnMain(botId: String, threadId: String) -> Bool { false }\n"
                  + section(BOT, "    // MARK: - Thread records", "// MARK: - TurnWaiter"))
    dispatcher = re.sub(r"\bChatStore[.]shared\b", "database", dispatcher)
    dispatcher = dispatcher.replace("database.latestBotReply(", "database.snapshot(")
    slots = section("Agent/Chat/ChatLifecycleSupport.swift", "// BEGIN SessionSlots", "// END SessionSlots")
    slots = slots.replace("@Published ", "").replace(": ObservableObject", "")
    return (r'''
import Foundation
import SQLite3
struct AppLogger {
    let category: String
    func error(_ message: String) {}
    func verbose(_ message: String) {}
    func warning(_ message: String) {}
    func info(_ message: String) {}
}
let logger = AppLogger(category: "test")
enum SessionActivityTracker { static func isActiveThreadSafe(_ id: String) -> Bool { false } }
enum ConcurrencyLimits { static let sessionSlots = 1 }
enum BotWaitScheduler { static func isoString(_ date: Date) -> String { "now" } }
struct ChatSession {
    let botId: String? = "bot", id = "thread", source = "bot"
    let isArchivedBotSegment = false, updatedAt = Date()
}
''' + slots + dispatcher + section(ROUTER, "enum BotAPIPrompt", "// MARK: - Trigger dispatch")
            + section(ROUTER, "enum BotTriggerOutcome:", "typealias BotTriggerDispatcher")
            + section(MODELS, "enum MessageRole:", "/// A compact boundary")
            + section("Agent/Bots/BotRuntime.swift", "enum BotRuntimeEvent:", "/// Execution seam")
            + section(ENCODING, "enum AssistantCommitContext", "extension AIChatViewModel")
            + section(MODELS, "struct StoredTokenUsage:", "    /// [T-bridge-echo-drop]") + r'''
}
extension Notification.Name { static let sessionDidUpdate = Notification.Name("fixture") }
let database = Transcript()
final class Transcript {
    var db: OpaquePointer?
    var peerPreviewSessions = Set<String>(), pendingSyncSessionIds = Set<String>()
    static func partFlags(for parts: [ContentPart]) -> Int { 1 }
    func removeVerifiedTail(sessionId: String, ids: [String]) -> Bool { fatalError("unexpected rerun") }
    func invalidateSessionListCache(sessionId: String) {}
    func markDirty(recordType: String, recordId: String) {}
    func updateStoredPreview(sessionId: String, parts: [ContentPart], flags: Int, role: MessageRole, sortOrder: Int) -> Bool { true }
    static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    func listSessions() async -> [ChatSession] { [ChatSession()] }
    func getSession(_ id: String) async -> ChatSession? { ChatSession() }
    var afterRead: (@MainActor () -> Void)?
    @MainActor func snapshot(sessionId: String, deliveryId: String? = nil, after: Date? = nil) async -> String? {
        let answer = latestBotReply(sessionId: sessionId, deliveryId: deliveryId, after: after)
        afterRead?()
        return answer
    }
    init() {
        precondition(sqlite3_open(":memory:", &db) == SQLITE_OK)
        sql("""
            CREATE TABLE sessions (id TEXT PRIMARY KEY, updated_at REAL);
            INSERT INTO sessions VALUES ('thread', 0);
            CREATE TABLE messages(id PRIMARY KEY, session_id, role, parts_json, created_at,
                token_usage, sort_order INTEGER, reasoning_content, stream_interrupt_count, updated_at,
                error_info, part_flags, model_id, model_display_name, provider_type, provider_instance_id, reasoning_echo);
            """)
    }
    func sql(_ s: String) { precondition(sqlite3_exec(db, s, nil, nil, nil) == SQLITE_OK, s) }
    func append(_ role: MessageRole, _ parts: [ContentPart]) {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "INSERT INTO messages(session_id,role,parts_json,sort_order,error_info,created_at,id) SELECT 'thread',?,?,COUNT(*)+1,NULL,0,COUNT(*) FROM messages"
        precondition(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
        bindText(stmt, index: 1, value: role.rawValue)
        bindText(stmt, index: 2, value: String(decoding: try! JSONEncoder().encode(parts), as: UTF8.self))
        precondition(sqlite3_step(stmt) == SQLITE_DONE)
    }
    func answers() -> [String] {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "SELECT parts_json FROM messages WHERE role='assistant' ORDER BY sort_order"
        precondition(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
        var values: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let row = Self.decodeJSONColumn([ContentPart].self, from: stmt, at: 0, using: JSONDecoder())!
            if case .text(let text) = row.first { values.append(text) }
        }
        return values
    }
''' + "".join(method(HELPERS, "func " + name + "(") for name in (
                "bindText", "bindOptionalText", "touchSession", "nextSortOrder"))
            + "".join(method(STORE, name) for name in (
                "private static func bindJSON(", "func appendMessages("))
            + method("Agent/Chat/ChatStore+SessionList.swift", "static func colText(")
            + method(STORE, "static func decodeJSONColumn<")
            + method(STORE, "func latestBotReply(") + r'''
}
func prompt(_ id: String) -> ContentPart {
    .text(BotAPIPrompt.prompt(message: "identical question", deliveryId: id, receivedAt: Date()))
}
final class EventSink {
    var outcome: BotTriggerOutcome?
    func resolveDone(_ result: BotTriggerOutcome) { outcome = result }
}
extension BotAPITriggerDispatcher {
    @MainActor private func checkStream(_ stream: AsyncStream<BotRuntimeEvent>, _ key: ThreadKey,
                                        _ dispatch: (deliveryId: String, thread: String), _ waiter: EventSink) async {
''' + section(BOT, "        var finalText: String?", "    @MainActor\n    private func resolveBot").replace(
                "        approvalMonitor.cancel()", "") + r'''
    @MainActor static func checkRecovery(_ scenario: String) async {
        let file = URL(fileURLWithPath: "threads.json")
        let key = ThreadKey(botId: "bot", threadId: "thread")
        let store = BotAPIThreadStore(fileURL: file)
        let old = BotAPITriggerDispatcher(store: store)
        database.append(.user, [prompt("A")])
        database.append(.assistant, [.text("answer A")])
        if scenario == "legacy" {
            store.setState(botId: "bot", threadId: "thread", state: .working)
        } else {
            precondition(old.reserveTurn(key: key, deliveryId: "B") == nil)
            old.markNeedsApproval(key: key, deliveryId: "B")
            if scenario != "approval" { old.resumeWorking(key: key, deliveryId: "B") }
        }
        if scenario == "stream-cancel" || scenario == "stream-fail" {
            let dispatch = (deliveryId: "B", thread: "thread")
            let stream = AsyncStream<BotRuntimeEvent> { events in
                events.yield(.completed(finalText: "partial B"))
                events.yield(scenario == "stream-cancel" ? .cancelled : .failed("truncated"))
                events.finish()
            }
            let waiter = EventSink()
            await old.checkStream(stream, key, dispatch, waiter)
            guard case .failed = waiter.outcome else { fatalError("failure was masked by partial text") }
            precondition(old.threadStatus(botId: "bot", threadId: "thread") == nil)
            return
        }
        if scenario == "eviction" {
            store.remove(botId: "bot", threadId: "thread")
            precondition(old.reserveTurn(key: key, deliveryId: "C") == .working(threadId: "thread"))
            precondition(old.threadStatus(botId: "bot", threadId: "thread") == .working)
            precondition(old.completeTurn(key: key, deliveryId: "B", reply: "B") == .completed(reply: "B", threadId: "thread"))
            precondition(old.reserveTurn(key: key, deliveryId: "C") == nil)
            guard case .failed = old.completeTurn(key: key, deliveryId: "B", reply: "stale") else { fatalError() }
            old.markNeedsApproval(key: key, deliveryId: "B")
            old.interruptTurnLocked(key: key, deliveryId: "B", reason: "stale failure")
            precondition(old.inFlight[key] == "C" && store.state(botId: "bot", threadId: "thread") == .working)
            return
        }
        if scenario == "followup" {
            old.interruptTurnLocked(key: key, deliveryId: "B", reason: "cancelled")
            let next = BotAPITriggerDispatcher(store: BotAPIThreadStore(fileURL: file))
            await next.warmSessionCache()
            precondition(next.threadStatus(botId: "bot", threadId: "thread") == nil)
            database.append(.user, [.text("question C")])
            database.append(.assistant, [.text("answer C")])
            database.sql("UPDATE messages SET created_at=9999999999 WHERE id>=2")
            await next.applySessionSnapshot(ChatSession())
            precondition(next.threadStatus(botId: "bot", threadId: "thread") == .completed(reply: "answer C"))
            return
        }
        if scenario == "batch" { database.append(.user, [prompt("B"), prompt("C")]) }
        else if scenario != "before-save" { database.append(.user, [prompt("B")]) }
        switch scenario {
        case "success", "legacy", "approval", "error", "tie", "race", "batch":
            database.append(.assistant, [.text("answer B")])
            if scenario == "error" { database.sql("UPDATE messages SET error_info='failed' WHERE id=3") }
            if scenario == "tie" { database.sql("UPDATE messages SET sort_order=3 WHERE id=3") }
        case "blank": database.append(.assistant, [.text(" \n")])
        case "bridge": database.append(.assistant, [.text(RawMessage.internalBridgeText)])
        case "later":
            database.append(.user, [prompt("C")])
            database.append(.assistant, [.text("answer C")])
        case "tool", "intermediate":
            let use = ToolUse(toolUseId: "t", name: "tool", input: "{}", description: nil, thoughtSignature: nil)
            database.append(.assistant, [.text("working"), .toolUse(use)])
            if scenario == "tool" {
                database.append(.user, [.toolResult(ToolResult(toolUseId: "t", output: "", success: true,
                    mediaRef: nil, snapshot: nil, pageURL: nil, status: "success"))])
                database.append(.assistant, [.text("answer B")])
            }
        default: break
        }

        let reloaded = BotAPIThreadStore(fileURL: file)
        let fresh = BotAPITriggerDispatcher(store: reloaded)
        if scenario == "race" {
            database.afterRead = {
                database.afterRead = nil
                precondition(fresh.reserveTurn(key: key, deliveryId: "C") == nil)
                database.append(.user, [prompt("C")])
                database.append(.assistant, [.text("answer C")])
                _ = fresh.completeTurn(key: key, deliveryId: "C", reply: "answer C")
            }
        }
        // A poll during validation must not fall through to even a warm A cache.
        fresh.sessionCache[key] = SessionCacheEntry(botId: "bot", threadId: "thread", reply: "answer A",
                                                     updatedAt: Date(), isRunning: false, fetchedAt: Date())
        precondition(fresh.threadStatus(botId: "bot", threadId: "thread") == nil)
        await fresh.warmSessionCache()
        while !fresh.validatingKeys.isEmpty { await Task.yield() }
        if scenario == "race" {
            precondition(database.afterRead == nil)
            precondition(fresh.threadStatus(botId: "bot", threadId: "thread") == .completed(reply: "answer C"))
            return
        }
        let success = ["success", "tool", "approval"].contains(scenario)
        let expected: BotThreadState? = success ? .completed(reply: "answer B") : nil
        precondition(fresh.threadStatus(botId: "bot", threadId: "thread") == expected)
        precondition(reloaded.state(botId: "bot", threadId: "thread") == (success ? .completed(reply: "answer B") : nil))
        let again = BotAPITriggerDispatcher(store: BotAPIThreadStore(fileURL: file))
        await again.warmSessionCache()
        precondition(again.threadStatus(botId: "bot", threadId: "thread") == expected)
    }
}

typealias AgentContentPart = ContentPart
struct AgentMessage {
    let role: MessageRole, parts: [ContentPart]
    var dbMessageId: String?, reasoningContent: String?
    var anchorId = UUID(), isInterrupted = false
}
struct TokenUsage {
    var inputTokens = 0, outputTokens = 0, cacheCreationTokens = 0, cacheReadTokens = 0
    var latestContextTokens = 0, estimatedRequestTokens = 0, estimatedFixedTokens = 0, estimatorVersion = 0
    var calibrationModelId: String?
}
struct QueuedPrompt { let id: UUID }
final class Block {
    enum Status { case streaming, running, cancelled }
    enum Kind { case text }
    var toolStatus: Status?
    let kind = Kind.text, content: String
    init(_ text: String) { content = text }
}
final class ChatMessage {
    let id = UUID(), role: MessageRole, content: String
    var blocks: [Block], isAwaitingModelResponse = false
    let historySourceIds = Set<String>(), usage: Int? = nil
    var isInternalBridge = false, error: String?, queuedPromptId: UUID?, historyAnchorId: UUID?
    init(role: MessageRole, content: String = "", blocks: [Block] = []) {
        self.role = role; self.content = content; self.blocks = blocks
    }
}
''' + section(PROGRAM, "@MainActor\nfinal class BotPromptWaiter", "extension AIChatViewModel {") + r'''
@MainActor final class VM {
    let sessionId: String? = "thread", vmInstanceId = "test"
    var promptQueue = [QueuedPrompt](), errorMessage: String?
    var turnWasStopped: Bool { userDidCancel || Task.isCancelled }
    var botPromptWaiters: [UUID: BotPromptWaiter] = [:]
    var activeTurnGeneration: UInt64 = 0
    func awaitProgrammaticTurn(queuedPromptId: UUID?) async -> Bool {
        while isProcessing || promptQueue.contains(where: { $0.id == queuedPromptId }) { await Task.yield() }
        return !Task.isCancelled
    }
''' + method(VM, "func ownsTurn(")
            + method(PROGRAM, "func awaitBotPrompt(")
            + method(PROGRAM, "func recordBotReply(")
            + method(PROGRAM, "func settleBotPromptWaiters()") + r'''
    var messages = [ChatMessage](), agentHistory = [AgentMessage]()
    var activeTurnAssistantMessageId: UUID?, helperConfig: Int?
    var prevCommittedBlockCount = 0, committedBlockCount = 0
    var userDidCancel = false, canResume = false, isSuspended = false, isTruncatingForRetry = false
    func dumpCandidateState(_ tag: String) {}
    func endBackgroundProcessing() {}
    func persistAgentMessage(_ row: AgentMessage) async -> String? {
        database.append(row.role, row.parts)
        return "saved"
    }
    var isProcessing = false {
        didSet {
''' + section(VM, "            if isProcessing && !oldValue {", "                botHandoffTurnId =")
            + section(VM, "            } else if !isProcessing && oldValue {", "                // Stop or early return") + r'''
            }
        }
    }
    func bindAssistant(_ existingMsgIdx: Int? = nil, committedBlocks: Int? = nil) throws {
        let generation = activeTurnGeneration
''' + section(LOOP, "        // When resuming after error", "        // [T-fold-at-request-end]") + r'''
    }
''' + method(SEND, "func acquireSessionSlot(")
            + method(STOP, "private var activeTurnAssistantIndex:")
            + method(STOP, "func handleUserCancelledCleanup()") + r'''
    func stop() {
        userDidCancel = true
        isProcessing = false
        handleUserCancelledCleanup()
        precondition(!userDidCancel && activeTurnAssistantMessageId == nil)
    }
    func checkBotPrompt(_ scenario: String) async throws {
        isProcessing = true
        agentHistory = [AgentMessage(role: .user, parts: [prompt("A")])]
        let id = UUID(), question = ChatMessage(role: .user)
        question.queuedPromptId = id
        messages = [ChatMessage(role: .user), question]
        promptQueue = [QueuedPrompt(id: id)]
        let result = Task { await self.awaitBotPrompt(question) }
        while botPromptWaiters.isEmpty { await Task.yield() }

        // A's first assistant appears AFTER B was queued. It is past the old baseline.
        try bindAssistant()
        recordBotReply(messages.last!, finalMessage: AgentMessage(role: .assistant, parts: [.text("A")]), errorInfo: nil)
        precondition(botPromptWaiters[question.id]?.outcome == nil)
        if scenario == "stop-A" {
            stop()
            precondition(botPromptWaiters[question.id]?.outcome == nil)
            isProcessing = true
        }
        promptQueue.removeAll()
        activeTurnAssistantMessageId = nil
        let user = AgentMessage(role: .user, parts: [prompt("B")])
        question.historyAnchorId = user.anchorId
        agentHistory.append(user)
        if scenario == "before" {
            stop()
        } else {
            try bindAssistant()
            let assistant = messages.last!
            if scenario == "partial" || scenario == "no-token" {
                if scenario == "partial" { assistant.blocks = [Block("partial B")] }
                stop()
            } else {
                let msg = AgentMessage(role: .assistant, parts: [.text(scenario == "empty" ? "  " : "B")])
                recordBotReply(assistant, finalMessage: msg, errorInfo: scenario == "failed" ? "truncated" : nil)
                isProcessing = false
            }
        }
        switch (scenario, await result.value) {
        case ("before", .cancelled), ("partial", .cancelled), ("no-token", .cancelled),
             ("failed", .failed), ("empty", .failed), ("stop-A", .completed(finalText: "B")),
             ("valid", .completed(finalText: "B")): break
        default: fatalError("Incorrect Bot event for " + scenario)
        }
        precondition(botPromptWaiters.isEmpty)
    }

    var pauseAt = ""
    var paused: CheckedContinuation<Void, Never>?
    func playCompletionHaptic() {}
    func drainQueuedPrompts() async {
        if pauseAt == "drain" { await withCheckedContinuation { paused = $0 } }
    }
    func refreshDbBaselineFromStore() async {
        if pauseAt == "refresh" { await withCheckedContinuation { paused = $0 } }
    }
    func runEpilogue(_ generation: UInt64) async {
''' + section(SEND, "            await self.drainQueuedPrompts()", "            self.endBackgroundProcessing()") + r'''
    }
    func checkEpilogue(_ scenario: String) async throws {
        isProcessing = true
        pauseAt = scenario.hasPrefix("drain") ? "drain" : "refresh"
        let oldGeneration = activeTurnGeneration
        let old = Task { await self.runEpilogue(oldGeneration) }
        while paused == nil { await Task.yield() }
        if scenario.hasSuffix("-cancel") { old.cancel() }
        if scenario != "same-cancel" {
            stop()
            isProcessing = true
        }
        try bindAssistant()
        let current = messages.last!.id
        paused!.resume()
        await old.value
        precondition(isProcessing && activeTurnAssistantMessageId == current)
    }

    func ensureSession() async {}
    static func storedParts(for msg: AgentMessage, sessionId: String,
                            snapshots: [String: (toolName: String, snapshot: ToolSnapshot)],
                            thoughtSignatures: [String: String], toolStatuses: [String: String],
                            pastedParts: [String: [ContentPart]]) async -> [ContentPart] { msg.parts }
''' + section(ENCODING, "    func buildRawMessage(", "        // [T-responses-echo-persist]") + r'''
        return raw
    }
    func checkFirstInsert(_ error: String) async {
        database.append(.user, [prompt("B")])
        database.sql("""
            CREATE TRIGGER require_error BEFORE INSERT ON messages
            WHEN NEW.role='assistant' AND NEW.error_info IS NULL
            BEGIN SELECT RAISE(ABORT, 'missing inline error'); END;
            """)
        let msg = AgentMessage(role: .assistant, parts: [.text("partial B")])
        let raw = await AssistantCommitContext.$snapshot.withValue((msg.anchorId, error)) {
            let other = await buildRawMessage(AgentMessage(role: .assistant, parts: [.text("other")]))
            precondition(other?.errorInfo == nil)
            return await buildRawMessage(msg)
        }
        precondition(raw?.errorInfo == error && database.appendMessages([raw!]))
        precondition(database.answers() == ["partial B"])
        precondition(database.latestBotReply(sessionId: "thread", deliveryId: "B") == nil)
    }
    func checkSlotHandoff() async throws {
        let slots = SessionConcurrencyManager.shared
        let holder = try await slots.acquire(sessionId: "holder", exempt: false)
        let first = Task { try? await slots.acquire(sessionId: "first", exempt: false) }
        while !slots.isSuspended("first") { await Task.yield() }
        let second = Task { try await slots.acquire(sessionId: "second", exempt: false) }
        while !slots.isSuspended("second") { await Task.yield() }
        slots.release(holder)
        first.cancel()  // No actor hop between granting the slot and cancellation.
        let skipped = await first.value
        let lease = try await second.value
        precondition(skipped == nil && slots.runningSessions == ["second"])
        slots.release(lease)
    }
    func checkStop(_ scenario: String) async throws {
        messages = [ChatMessage(role: .user), ChatMessage(role: .assistant, blocks: [Block("answer A")]),
                    ChatMessage(role: .user)]
        agentHistory = [AgentMessage(role: .user, parts: [prompt("A")]),
                        AgentMessage(role: .assistant, parts: [.text("answer A")]),
                        AgentMessage(role: .user, parts: [prompt("B")])]
        for row in agentHistory { database.append(row.role, row.parts) }
        activeTurnAssistantMessageId = messages[1].id
        if scenario == "rerun" {
            let placeholder = ChatMessage(role: .assistant)
            placeholder.isAwaitingModelResponse = true
            messages.append(placeholder)
            isTruncatingForRetry = true
            isProcessing = true
            precondition(activeTurnAssistantMessageId == placeholder.id)
            stop()
            precondition(messages.count == 3 && agentHistory.count == 3)
            precondition(database.answers() == ["answer A"])
            return
        }
        isProcessing = true
        precondition(activeTurnAssistantMessageId == nil)
        if scenario == "waiting" {
            let slots = SessionConcurrencyManager.shared
            let other = try await slots.acquire(sessionId: "other", exempt: false)
            let task = Task { await self.acquireSessionSlot("thread") }
            while !slots.isSuspended("thread") { await Task.yield() }
            slots.cancelWait(sessionId: "thread")
            task.cancel()
            isSuspended = false
            stop()
            isProcessing = true
            let lease = await task.value
            precondition(lease == nil && isProcessing)
            slots.release(other)
        } else {
            if scenario == "resume" {
                messages.append(ChatMessage(role: .assistant, blocks: [Block("committed")]))
                try bindAssistant(3, committedBlocks: 1)
                committedBlockCount = 1
            } else {
                try bindAssistant()
            }
            let candidate = messages[3]
            precondition(activeTurnAssistantMessageId == candidate.id)
            candidate.blocks.append(Block("partial B"))
            messages.append(ChatMessage(role: .user))
            if scenario == "missing" { messages.remove(at: 3) }
            stop()
            stop()
        }
        let kept = scenario == "partial" || scenario == "resume"
        precondition(agentHistory.count == (kept ? 4 : 3) && canResume == kept)
        if kept {
            precondition(agentHistory.last?.parts.first == .text("partial B"))
            while agentHistory.last?.dbMessageId == nil { await Task.yield() }
        }
        await Task.yield()
        precondition(database.answers() == (kept ? ["answer A", "partial B"] : ["answer A"]))
        precondition(database.latestBotReply(sessionId: "thread", deliveryId: "B") == nil)
    }
}
@main struct Check {
    @MainActor static func main() async throws {
        let scenario = CommandLine.arguments[2]
        switch CommandLine.arguments[1] {
        case "bot": await BotAPITriggerDispatcher.checkRecovery(scenario)
        case "runtime": try await VM().checkBotPrompt(scenario)
        case "epilogue": try await VM().checkEpilogue(scenario)
        case "insert": await VM().checkFirstInsert(scenario)
        case "slot": try await VM().checkSlotHandoff()
        default: try await VM().checkStop(scenario)
        }
    }
}
''')


class BotRecoveryAndCancelTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        out = Path(temp.name)
        main = out / "Regression.swift"
        main.write_text(fixture(), encoding="utf-8")
        cls.binary = out / "check"
        flags = []
        if platform.system() == "Linux":
            header = Path("/usr/include/sqlite3.h")
            if not header.exists():
                sdk = Path.home() / ".config/xtool/components/xcode/Xcode.app/Contents/Developer/Platforms"
                header = sdk / "iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/usr/include/sqlite3.h"
            (out / "module.modulemap").write_text(f'module SQLite3 {{ header "{header}" export * }}\n')
            flags = ["-I", str(out), "-Xlinker", "-l:libsqlite3.so.0"]
        result = subprocess.run(["swiftc", *flags, str(main), str(IOS / "Agent/Bots/BotAPIThreadStore.swift"),
                                 "-o", str(cls.binary)], capture_output=True, text=True, timeout=100)
        if result.returncode:
            raise AssertionError(result.stderr)

    def check_scenarios(self, kind, scenarios):
        for name in scenarios:
            with self.subTest(name=name), tempfile.TemporaryDirectory() as tmp:
                subprocess.run([str(self.binary), kind, name], cwd=tmp, check=True, timeout=10)

    def test_recovery_requires_this_delivery_and_a_final_answer(self):
        self.check_scenarios("bot", ["before-save", "missing", "success", "approval", "legacy", "later",
                                     "blank", "bridge", "intermediate", "tool", "error", "tie", "race", "batch"])

    def test_delivery_ownership_and_ui_after_interruption(self):
        self.check_scenarios("bot", ["eviction", "followup"])

    def test_queued_bot_only_completes_with_its_own_final_reply(self):
        runtime = src("Agent/Bots/LocalSwiftBotRuntime.swift")
        self.assertNotIn("dropFirst(baselineCount)", runtime)
        self.assertIn("await vm.awaitBotPrompt(prompt)", runtime)
        self.assertIn("recordBotReply(assistant, finalMessage: assistantMessage", src(LOOP))
        self.check_scenarios("runtime", ["before", "no-token", "partial", "failed", "empty", "valid", "stop-A"])
        self.check_scenarios("bot", ["stream-cancel", "stream-fail"])

    def test_superseded_epilogue_cannot_clear_next_turn(self):
        self.check_scenarios("epilogue", ["drain", "refresh", "drain-cancel", "refresh-cancel", "same-cancel"])
        for file in (SEND, QUEUE, "Agent/Chat/AIChatViewModel+Rerun.swift"):
            code = re.sub(r"//.*", "", src(file))
            calls = list(re.finditer(r"await self\.(?:drainQueuedPrompts|refreshDbBaselineFromStore)\(\)", code))
            self.assertTrue(calls, file)
            for match in calls:
                self.assertRegex(code[match.end():match.end() + 100], r"^\s*guard self\.ownsTurn\(generation\)")

    def test_error_is_in_the_first_assistant_insert(self):
        self.assertIn("AssistantCommitContext.$snapshot.withValue((assistantMessage.anchorId, errorInfo))", src(LOOP))
        self.check_scenarios("insert", ["disconnected", "max_tokens"])

    def test_cancelled_slot_grant_wakes_next_waiter(self):
        self.check_scenarios("slot", ["cancel-after-wake"])

    def test_stop_does_not_copy_a_previous_answer(self):
        self.check_scenarios("stop", ["waiting", "missing", "rerun"])

    def test_stop_preserves_only_current_partial_output(self):
        self.check_scenarios("stop", ["partial", "resume"])


if __name__ == "__main__":
    unittest.main()
