"""Run the iOS persistence and scheduled rerun paths against in-memory SQLite."""
from pathlib import Path
import platform
import subprocess
import tempfile
import unittest

if __package__:
    from .test_chat_review import HELPERS, STORE, method, src
else:
    from test_chat_review import HELPERS, STORE, method, src


CHAT = "Agent/Chat/"
LOOP = CHAT + "AIChatViewModel+AgentLoop.swift"
SEND = CHAT + "AIChatViewModel+Send.swift"
RERUN = CHAT + "AIChatViewModel+Rerun.swift"
HISTORY = CHAT + "AIChatViewModel+Persistence+EffectiveHistory.swift"
LOAD = CHAT + "AIChatViewModel+Persistence+LoadSession.swift"
ENCODING = CHAT + "AIChatViewModel+Persistence+MessageEncoding.swift"
CONVERSION = CHAT + "RawMessage+Conversion.swift"
MODELS = CHAT + "ChatStoreModels.swift"
BANNERS = "Views/Chat/AIChatView/AIChatView+Banners.swift"
RUNNER = "Agent/Jobs/ScheduledJobRunner.swift"
REGISTRY = "Agent/Jobs/AgentJobRegistry.swift"
BRIDGE = "NativeOffloads/ScheduledOffloadBridge.swift"
TEMPLATE = "PsycheTests/Standalone/ChatTransactionFixture.swift.in"


def section(file, start, end):
    code = src(file)
    first = code.index(start)
    return code[first:code.index(end, first)]


def transcript():
    # Reuse the standalone SQLite fixture's collaborators, with the real
    # message types, insert, read, Bot recovery, and verified tail transaction.
    return (r'''
import Foundation
import CoreFoundation
import SQLite3
typealias Role = MessageRole
typealias Part = ContentPart
typealias AppLogger = Logger
typealias ChatStore = Store
struct ChatSession {}
enum BotWaitScheduler { static func isoString(_ d: Date) -> String { "now" } }
''' + section(MODELS, "enum MessageRole:", "/// A compact boundary")
            + src(MODELS)[src(MODELS).index("struct StoredTokenUsage:"):]
            + section("Providers/AgentProvider.swift", "enum AgentContentPart:", "// MARK: - Stream Events")
            + section("Agent/Bots/BotWebhookTrigger.swift", "enum BotAPIPrompt", "// MARK: - Trigger dispatch")
            + section(TEMPLATE, "struct Logger", "    // STORE_METHODS")
            + "".join(method(HELPERS, "func " + name + "(") for name in (
                "bindText", "bindOptionalText", "touchSession", "nextSortOrder"))
            + "".join(method(STORE, name) for name in (
                "func appendMessage(", "func appendMessages(", "func loadMessages(", "func sessionWriteStats(",
                "func latestBotReply(", "func truncateForRetry(", "private func removeVerifiedTail("))
            + method(CHAT + "ChatStore+CompactMarkers.swift", "func updateMessageErrorInfo(") + r'''
    static let shared = Store()
    func getSession(_ sid: String) -> ChatSession? { sid == "a" ? ChatSession() : nil }
    func loadSingleMessage(id: String) -> RawMessage? {
        loadMessages(sessionId: "a").first { $0.id == id }
    }
    // Re-open a snapshot on a separate connection. No disk file or app data.
    func reopen() {
        let old = db
        precondition(sqlite3_open(":memory:", &db) == SQLITE_OK)
        let copy = sqlite3_backup_init(db, "main", old, "main")!
        precondition(sqlite3_backup_step(copy, -1) == SQLITE_DONE)
        precondition(sqlite3_backup_finish(copy) == SQLITE_OK)
        precondition(sqlite3_close(old) == SQLITE_OK)
    }
}
extension Logger { func warning(_ s: String) {} }
let store = Store.shared
''' + section(SEND, "private extension ChatStore {", "extension AIChatViewModel {")
            + section(TEMPLATE, 'precondition(sqlite3_open(":memory:"', 'func msg(_ id:') + r'''
func row(_ id: String, _ role: Role, _ text: String) -> RawMessage {
    RawMessage(id: id, sessionId: "a", role: role, parts: [.text(text)], createdAt: Date())
}
''')


def view_model():
    # Only text rows participate. Keep the real UI merge, source ids, banner
    # predicate and request filter. Stand in for UIKit, media and the model.
    return (section(ENCODING, "enum AssistantCommitContext", "extension AIChatViewModel")
            + section(CHAT + "ChatModels.swift", "enum KernelStatus:", "/// A tool snapshot item") + r'''
typealias InputAttachment = Int
func AppLocalized(_ s: String) -> String { s }
struct SessionLockStore {
    static let shared = Self()
    func permitsShortcut(_ sid: String) -> Bool { true }
}
enum BotHandoffLedger { static func peerPromptKind(_ text: String) -> String? { nil } }
struct TokenUsage {
    var inputTokens = 0, outputTokens = 0, cacheReadTokens = 0, cacheCreationTokens = 0
    var latestContextTokens = 0, estimatedRequestTokens = 0, estimatorVersion = 0
    var estimatedFixedTokens = 0, calibrationModelId: String?
}
struct Block { enum Kind { case text }; let kind: Kind, content: String }
final class ChatMessage {
    let id = UUID()
    let role: Role, content: String
    var error: String?, usage: TokenUsage?, completedAt: Date?
    var sourceSortOrder: Int?, lastSourceSortOrder: Int?, historyAnchorId: UUID?
    var blocks = [Block](), attachments = [String](), historySourceIds = Set<String>()
    var isQueued = false, awaitingHistoryEntry = false
    init(role: Role, content: String, blocks: [Block], timestamp: Date) {
        self.role = role; self.content = content; self.blocks = blocks
    }
    func recordToolRow(_ row: RawMessage) { fatalError() }
}
extension RawMessage {
    func toChatMessage(mediaResolver: Int, restored: AgentMessage, pasteSizes: Int) -> ChatMessage {
        let uiRole = role, blocks = [Block]()
        let textContent = parts.compactMap { if case .text(let s) = $0 { return s }; return nil }.joined()
''' + section(CONVERSION, "        let msg = ChatMessage(role:", "        // Deduplicate attachments")
            + section(CONVERSION, "        // [T-error-persist-ios]", "    /// Strip model-facing") + r'''
}
@MainActor struct Notice {
    let vm: AIChatViewModel
    let retrying = false, modelNotice = false, dismissed: UUID? = nil
    struct Tracker { func isActive(_ sid: String) -> Bool { false } }
    let tracker = Tracker()
''' + section(BANNERS, "    private var failure: String?", "    private var issue:") + r'''
    var banner: String? { visible ? failure : nil }
}
@propertyWrapper struct PublishedValue<Value> {
    var wrappedValue: Value
    let stream = AsyncStream<Value>.makeStream()
    var projectedValue: Self { self }
    var values: AsyncStream<Value> { stream.stream }
}
@MainActor final class AIChatViewModel {
    var sessionId: String? = "a", activeTurnGeneration: UInt64 = 1
    var messages = [ChatMessage](), agentHistory = [AgentMessage]()
    var lastKnownDbSortOrder = 0, lastKnownDbCount = 0
    var isProcessing = false, isTruncatingForRetry = false, canResume = false, currentTurnIsPeerAssignment = false
    @PublishedValue var isLoadingSession = false
    @PublishedValue var kernelStatus = KernelStatus.booted
    var modelRetryMessageID: UUID?, errorMessage: String?, activeTurnAssistantMessageId: UUID?
    var retried: UUID?, tracked: Int?
    func ensureSession() async {}
    func ensureKernelBooted() {
        guard kernelStatus == .notBooted else { return }
        kernelStatus = .booting
        Task { @MainActor in
            kernelStatus = .failed("boot failed")
            $kernelStatus.stream.continuation.yield(kernelStatus)
        }
    }
    static func applyToolResults(from: RawMessage, to: ChatMessage, mediaResolver: Int, startingAt: Int) -> Int { 0 }
    func loadSession() async {
        let sessionId = self.sessionId!
        let rawMessages = store.loadMessages(sessionId: sessionId)
        let loadedHistory = rawMessages.map { raw -> AgentMessage in
            let parts: [AgentContentPart] = raw.parts.map {
                guard case .text(let s) = $0 else { fatalError() }
                return .text(s)
            }
            var entry = AgentMessage(role: raw.role == .user ? .user : .assistant, parts: parts)
            entry.dbMessageId = raw.id
            return entry
        }
        struct Restored { let pasteSizes = 0 }
        let restored = Restored(), resolver = 0
''' + section(LOAD, "        var loadedUIMessages:", "        // [T-user-ask-notsent-merge]") + r'''
        messages = loadedUIMessages
        agentHistory = loadedHistory
        isLoadingSession = false
        $isLoadingSession.stream.continuation.yield(false)
    }
''' + section(ENCODING, "    func buildRawMessage(", "        // [T-responses-echo-persist]") + r'''
        return raw
    }
''' + section(ENCODING, "    static func storedParts(", "            case .toolUse(") + r'''
            default: fatalError()
            }
        }
        return parts
    }
''' + method(CHAT + "AIChatViewModel+BackgroundTask.swift", "static func currentTurnStartIndex(")
            + method(HISTORY, "func persistAgentMessage(") + method(HISTORY, "func persistErrorInfo(")
            + section(HISTORY, "    static func effectiveHistoryFilters(", "    /// [T-ctx-trim-ladder]")
            + method(CHAT + "AIChatViewModel+EditMessage.swift", "func editTail(") + r'''
    var request: [AgentMessage] {
        Self.effectiveHistoryFilters(agentHistory, agentHistoryCount: agentHistory.count, markerId: nil)
    }
''' + retry_paths() + r'''
    func trackScheduledSubmission(jobId: String, index: Int, sessionId: String) { tracked = index }
}
''')


def retry_paths():
    # Execute the actual stop-reason branches, model failure cleanup and
    # second Retry guard. No network, tools, media or model are needed.
    return (method(CHAT + "AIChatViewModel.swift", "func ownsTurn(") + r'''
    enum Stop { case refusal, maxTokens, normal }
    func finishEmpty(_ stopReason: Stop?) async throws {
        let assistantText = "", discardedTools = false, assistantParts = [AgentContentPart]()
        let msgIdx = messages.count - 1, generation = activeTurnGeneration
        let runMsgId = messages[msgIdx].id
        isProcessing = true
        activeTurnAssistantMessageId = runMsgId
        defer { isProcessing = false }
''' + section(LOOP, "                if stopReason == nil {", "                } else if stopReason == .endTurn && assistantText")
            + "                }\n"
            + section(LOOP, "                let assistant = messages[msgIdx]\n                let errorInfo", "                let interruptCount")
            + section(LOOP, "                if !assistantParts.isEmpty {\n                    let savedId", "                    let savedId")
            + "                    fatalError()\n"
            + section(LOOP, "                } else if let errorInfo {\n                    await persistErrorInfo", "                hitTurnLimit = false") + r'''
    }
    func retryWithBadConfig() async {
        let lastMsg = messages.last!, existingMsgIdx: Int? = messages.indices.last
        let generation = activeTurnGeneration
        isProcessing = true
        defer { isProcessing = false }
        lastMsg.error = nil
        await persistErrorInfo(nil)
''' + section(SEND, "        if let last = agentHistory.last, last.role == .assistant, !last.parts.isEmpty", "        // Clean orphaned")
            + section(LOOP, "            // Rerunning a user turn can reserve", "            errorMessage = issue.message") + r'''
        modelRetryMessageID = messages.last?.id
''' + section(SEND, "                if self.ownsTurn(generation), self.modelRetryMessageID", "            } catch is CancellationError")
            + "    }\n"
            + method(SEND, "private func retireEmptyRetryCarrier(") + r'''
    func resumeUnansweredUserTurn() { retried = messages.last!.id }
    func retryAfterRepair() {
''' + section(SEND, "        if let target = modelRetryMessageID {", "        guard let lastMsg = messages.last, lastMsg.role == .assistant") + r'''
        fatalError("did not reuse unanswered user")
    }
    func settlePendingStop(before: String) {}
    static func cleanupAttachmentFiles(_ files: [InputAttachment]) {}
''' + section(RERUN, "    func retryFromMessage(", "        var prepared:") + r'''
        var committed = false
''' + section(RERUN, "        if case .failed = kernelStatus", "        turnStartedByRetry = true") + r'''
        if scenario == "afterCommit" { AgentJobRegistry.shared.remove(jobId: "job") }
''' + section(RERUN, "        guard beforeLaunch?()", "        launchRerunAgentLoop(") + r'''
        precondition(beforeLaunch == nil || tracked == 1)
        retried = messageId
        return true
    }
''')


def scheduler():
    # Run the actual Codable target, create-time normalization, claim, rerun
    # branch and counters. Omit unrelated targets, notifications and timers.
    return (section("Agent/Backup/BackupDestinations.swift", "final class CancellationFlag:", "/// The mounted folders")
            + section(REGISTRY, "enum AgentJobOrigin:", "enum SubAgentActivity:")
            + section(REGISTRY, "enum AgentJobState:", "@MainActor\nfinal class AgentJobRegistry") + r'''
enum JobInsuranceNotification { static func cancel(jobId: String) {} }
struct HelperModelIdentity {}
struct ScheduledPresetToolCall {}
struct ThinkingLevel {}
@MainActor final class ViewModelCache {
    static let shared = ViewModelCache()
    var vm: AIChatViewModel?
    func get(for id: String) -> AIChatViewModel? { vm }
    func getOrCreate(for id: String) -> (AIChatViewModel, Bool) {
        let fresh = vm == nil
        if fresh { vm = AIChatViewModel() }
        return (vm!, fresh)
    }
}
struct ScheduledJobPersistence {
    static let shared = Self()
    @discardableResult func saveNow() -> Bool { true }
}
@MainActor final class AgentJobRegistry {
    static let shared = AgentJobRegistry(), stuckAfter: TimeInterval = 60
    var jobs = [String: AgentJob]()
    func jobsDidChange() {}
    func job(id: String) -> AgentJob? { jobs[id] }
    func setEnabled(jobId: String, enabled: Bool) { fatalError() }
''' + method(REGISTRY, "func remove(jobId:") + method(REGISTRY, "func queueScheduledFire(") + r'''
}
@MainActor enum ScheduledJobRunner {
    static func matchesBoundBot(_ job: AgentJob, session: ChatSession) -> Bool { true }
    static func claimFire(_ job: AgentJob) -> Bool {
        if job.fireInFlight { return false }
        job.fireInFlight = true
        return true
    }
    static func create(_ target: AgentJobTarget) async -> AgentJobTarget? {
        func error(_ message: String) -> AgentJobTarget? { nil }
''' + section(BRIDGE, "            var target = target", "            if case .followUp(") + r'''
        return target
    }
''' + section(RUNNER, "    static func persistedRerunMessageId(", "    // MARK: - Fire")
            + section(RUNNER, "    private static func fire(_ job:", "        var prompt = job.prompt") + r'''
        switch job.target {
''' + section(RUNNER, "        case .rerun(let sid, let messageId):", "        case .childOfCurrent(") + r'''
        default: fatalError()
        }
    }
    static func run(_ target: AgentJobTarget, accepted: Bool) async {
        let job = AgentJob(id: "job", label: nil, title: "test", origin: .cli,
                           trigger: .loop(interval: 60, count: 2), target: target, prompt: nil, then: .none)
        AgentJobRegistry.shared.jobs[job.id] = job
        if scenario == "removed" { AgentJobRegistry.shared.remove(jobId: job.id) }
        let result = await fire(job)
        precondition(job.rerunCancellation == nil)
        precondition(result == (accepted ? "a" : nil))
        precondition(job.remaining == (accepted ? 1 : 2) && job.firedCount == (accepted ? 1 : 0))
        precondition(job.fireLog.count == job.firedCount && !job.fireInFlight && job.dispatchStartedAt == nil)
        if accepted {
            let vm = ViewModelCache.shared.vm!
            precondition(vm.retried == vm.messages[2].id && vm.tracked == 1)
            precondition(job.target == .rerun(sessionId: "a", messageId: "user-B"))
            precondition(store.loadMessages(sessionId: "a").map(\.id) == ["user-A", "reply-A", "user-B"])
        }
    }
}
''')


CASES = r'''
let scenario = CommandLine.arguments[1]
let error = "HTTP 401: Invalid API key"
let question = BotAPIPrompt.prompt(message: "same text", deliveryId: "A", receivedAt: Date())
precondition(store.appendMessages([row("user-A", .user, question), row("reply-A", .assistant, "success")]))
precondition(store.latestBotReply(sessionId: "a", deliveryId: "A") == "success")
precondition(store.appendMessage(row("user-B", .user, question)))
let cache = ViewModelCache.shared
cache.vm = AIChatViewModel()
await cache.vm!.loadSession()
let oldUUID = cache.vm!.messages[2].id

if scenario == "error" {
    for info in [nil, "", "  \n"] as [String?] {
        let blank = RawMessage(id: "empty", sessionId: "a", role: .assistant, parts: [],
                               createdAt: Date(), errorInfo: info)
        precondition(!store.appendMessage(blank))
    }
    store.sql("""
        CREATE TRIGGER require_error BEFORE INSERT ON messages WHEN NEW.role='assistant'
            AND (NEW.error_info IS NOT 'HTTP 401: Invalid API key' OR NEW.parts_json != '[]')
            BEGIN SELECT RAISE(ABORT, 'not an atomic carrier'); END;
        CREATE TABLE updates(id);
        CREATE TRIGGER audit AFTER UPDATE OF error_info ON messages
            BEGIN INSERT INTO updates VALUES(NEW.id); END;
        """)
    await cache.vm!.persistErrorInfo(error)
    precondition(store.value("SELECT COUNT(*) FROM updates") == 0)
    precondition(cache.vm!.request.count == 3)
    cache.vm = nil
    store.reopen()
    let vm = AIChatViewModel()
    await vm.loadSession()
    precondition(vm.messages.count == 4 && vm.messages[1].error == nil)
    precondition(vm.messages.last!.content.isEmpty && Notice(vm: vm).banner == error)
    precondition(vm.request.compactMap(\.dbMessageId) == ["user-A", "reply-A", "user-B"])
    precondition(vm.request.allSatisfy { !$0.parts.isEmpty })
    precondition(store.latestBotReply(sessionId: "a") == nil)
    precondition(store.latestBotReply(sessionId: "a", deliveryId: "A") == nil)
    precondition(vm.editTail(for: 2)?.count == 2)
    await vm.persistErrorInfo(nil)
    await vm.loadSession()
    precondition(vm.messages.count == 3 && Notice(vm: vm).banner == nil && vm.request.count == 3)
    let accepted = await vm.retryFromMessage(vm.messages[2].id)
    precondition(accepted)
} else if ["refusal", "maxTokens", "interrupted", "silent"].contains(scenario) {
    let vm = cache.vm!
    vm.messages.append(ChatMessage(role: .assistant, content: "", blocks: [], timestamp: Date()))
    let stop: AIChatViewModel.Stop? = switch scenario {
    case "refusal": .refusal
    case "maxTokens": .maxTokens
    case "silent": .normal
    default: nil
    }
    try await vm.finishEmpty(stop)
    let banner = vm.messages.last!.error
    precondition((banner == nil) == (scenario == "silent"))
    store.reopen()
    let restored = AIChatViewModel()
    await restored.loadSession()
    precondition(restored.messages.count == (banner == nil ? 3 : 4))
    precondition(Notice(vm: restored).banner == banner && restored.messages[1].error == nil)
    precondition(restored.request.compactMap(\.dbMessageId) == ["user-A", "reply-A", "user-B"])
    precondition(store.latestBotReply(sessionId: "a") == nil)
} else if ["config", "configUsage", "configConcurrent", "configFilled"].contains(scenario) {
    let vm = cache.vm!
    await vm.persistErrorInfo(error)
    await vm.loadSession()
    let user = vm.messages[2]
    if scenario == "configUsage" {
        vm.messages.last!.usage = TokenUsage()
        vm.messages.last!.historySourceIds.removeAll() // Live failure, before reload.
    }
    if scenario == "configConcurrent" { precondition(store.appendMessage(row("new", .user, "new prompt"))) }
    if scenario == "configFilled" {
        store.sql("UPDATE messages SET parts_json = (SELECT parts_json FROM messages WHERE id='reply-A') WHERE parts_json='[]'")
    }
    await vm.retryWithBadConfig()
    precondition(vm.messages.last === user && vm.modelRetryMessageID == user.id)
    precondition(vm.agentHistory.last?.role == .user && vm.agentHistory.last?.anchorId == user.historyAnchorId)
    precondition(vm.agentHistory.compactMap(\.dbMessageId) == ["user-A", "reply-A", "user-B"])
    if scenario == "configConcurrent" {
        precondition(store.loadMessages(sessionId: "a").last?.id == "new")
    } else if scenario == "configFilled" {
        let reply = store.loadMessages(sessionId: "a").last!
        precondition(reply.role == .assistant && reply.parts == [.text("success")])
    } else {
        vm.retryAfterRepair()
        precondition(vm.retried == user.id)
        precondition(store.loadMessages(sessionId: "a").map(\.id) == vm.editTail(for: 0))
    }
} else {
    let legacy = AgentJobTarget.rerun(sessionId: "a", messageId: oldUUID.uuidString)
    let stable = AgentJobTarget.rerun(sessionId: "a", messageId: "user-B")
    let created = await ScheduledJobRunner.create(legacy)
    precondition(created == stable)
    let data = try JSONEncoder().encode(created!)
    let target = try JSONDecoder().decode(AgentJobTarget.self, from: data)
    let old = try JSONDecoder().decode(AgentJobTarget.self, from: JSONEncoder().encode(legacy))
    precondition(store.appendMessage(row("reply-B", .assistant, "later")))
    await cache.vm!.loadSession()
    let liveID = cache.vm!.messages[2].id
    switch scenario {
    case "restart", "empty", "loading":
        cache.vm = nil
        store.reopen()
        let cold = await ScheduledJobRunner.create(stable)
        precondition(cold == stable)
        if scenario != "restart" { cache.vm = AIChatViewModel() }
        if scenario == "loading" {
            cache.vm!.isLoadingSession = true
            Task { @MainActor in await cache.vm!.loadSession() }
        }
        await ScheduledJobRunner.run(target, accepted: true)
        precondition(cache.vm!.retried != oldUUID && cache.vm!.retried != liveID)
    case "legacy":
        let current = AgentJobTarget.rerun(sessionId: "a", messageId: liveID.uuidString)
        let archive = try JSONEncoder().encode(current)
        await ScheduledJobRunner.run(try JSONDecoder().decode(AgentJobTarget.self, from: archive), accepted: true)
    case "missing":
        for bad in [old, .rerun(sessionId: "a", messageId: "reply-A"),
                    .rerun(sessionId: "b", messageId: "user-B")] {
            let invalid = await ScheduledJobRunner.create(bad)
            precondition(invalid == nil)
            await ScheduledJobRunner.run(bad, accepted: false)
        }
        cache.vm!.messages[0].historySourceIds.insert("user-B")
        await ScheduledJobRunner.run(target, accepted: false)
        precondition(cache.vm!.retried == nil && cache.vm!.tracked == nil)
    case "stale":
        precondition(store.appendMessage(row("new", .user, "concurrent edit")))
        await ScheduledJobRunner.run(target, accepted: false)
        precondition(cache.vm!.retried == nil && cache.vm!.tracked == nil)
        precondition(store.loadMessages(sessionId: "a").last?.id == "new")
    case "failed", "bootFailure":
        let vm = cache.vm!
        vm.kernelStatus = scenario == "failed" ? .failed("already failed") : .notBooted
        await ScheduledJobRunner.run(target, accepted: false)
        guard case .failed = vm.kernelStatus else { fatalError("did not wait for kernel") }
        let accepted = await vm.retryFromMessage(liveID)
        precondition(!accepted && vm.retried == nil && vm.tracked == nil)
        precondition(store.loadMessages(sessionId: "a").last?.id == "reply-B")
    case "removed", "duringDelete", "afterCommit":
        let dirtyBefore = store.value("SELECT COUNT(*) FROM dirty")
        if scenario == "duringDelete" {
            // Remove the job after SQLite applied DELETE, before COMMIT.
            sqlite3_update_hook(store.db, { _, operation, _, table, _ in
                if operation == SQLITE_DELETE, String(cString: table!) == "messages" {
                    MainActor.assumeIsolated { AgentJobRegistry.shared.remove(jobId: "job") }
                }
            }, nil)
        }
        await ScheduledJobRunner.run(target, accepted: false)
        precondition(AgentJobRegistry.shared.job(id: "job") == nil)
        precondition(cache.vm!.retried == nil && cache.vm!.tracked == nil && cache.vm!.errorMessage == nil)
        if scenario != "afterCommit" {
            precondition(store.loadMessages(sessionId: "a").last?.id == "reply-B")
            precondition(store.value("SELECT COUNT(*) FROM dirty") == dirtyBefore)
        }
    default: fatalError()
    }
}
'''


class ErrorPersistenceAndScheduledRerunTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        out = Path(temp.name)
        main = out / "main.swift"
        main.write_text(transcript() + view_model() + scheduler() + CASES, encoding="utf-8")
        cls.binary = out / "regression"
        flags = []
        if platform.system() == "Linux":
            header = Path("/usr/include/sqlite3.h")
            if not header.exists():
                sdk = Path.home() / ".config/xtool/components/xcode/Xcode.app/Contents/Developer/Platforms"
                header = sdk / "iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/usr/include/sqlite3.h"
            (out / "module.modulemap").write_text(f'module SQLite3 {{ header "{header}" export * }}\n')
            flags = ["-I", str(out), "-Xlinker", "-l:libsqlite3.so.0"]
        result = subprocess.run(["swiftc", *flags, str(main), "-o", str(cls.binary)],
                                capture_output=True, text=True, timeout=100)
        if result.returncode:
            raise AssertionError(result.stderr)

    def check_case(self, scenario):
        subprocess.run([str(self.binary), scenario], cwd=self.binary.parent, check=True, timeout=15)

    def test_atomic_error_survives_reload_but_is_not_a_reply(self):
        self.check_case("error")

    def test_nonthrowing_empty_stop_persists_only_actual_errors(self):
        for scenario in ("refusal", "maxTokens", "interrupted", "silent"):
            with self.subTest(scenario=scenario):
                self.check_case(scenario)

    def test_model_repair_retries_original_user_and_preserves_newer_rows(self):
        for scenario in ("config", "configUsage", "configConcurrent", "configFilled"):
            with self.subTest(scenario=scenario):
                self.check_case(scenario)

    def test_failed_kernel_cannot_truncate_or_consume_a_fire(self):
        for scenario in ("failed", "bootFailure"):
            with self.subTest(scenario=scenario):
                self.check_case(scenario)

    def test_removed_job_cannot_commit_pending_cut_or_launch_orphan(self):
        for scenario in ("removed", "duringDelete", "afterCommit"):
            with self.subTest(scenario=scenario):
                self.check_case(scenario)

    def test_stable_rerun_after_restart_and_during_load(self):
        for scenario in ("restart", "empty", "loading"):
            with self.subTest(scenario=scenario):
                self.check_case(scenario)

    def test_live_legacy_uuid_is_upgraded(self):
        self.check_case("legacy")

    def test_unavailable_or_ambiguous_target_does_not_count(self):
        self.check_case("missing")

    def test_refused_tail_transaction_does_not_count(self):
        self.check_case("stale")


if __name__ == "__main__":
    unittest.main()
