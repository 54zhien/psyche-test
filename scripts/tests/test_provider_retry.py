"""Exercise the real stream-opening retry loop with offline, scripted providers."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from test_chat_review import IOS, method, src


FALLBACK = "Agent/Chat/AIChatViewModel+Fallback.swift"
LOOP = "Agent/Chat/AIChatViewModel+AgentLoop.swift"


def local_function(name):
    """Keep the loop's real state mutations, replacing only its app dependencies."""
    code = src(LOOP)
    start = code.index("func " + name + "(")
    indent = code[code.rindex("\n", 0, start) + 1:start]
    end = code.index("\n" + indent + "}", start)
    return indent + code[start:end + len(indent) + 2] + "\n"


def harness():
    source = src(FALLBACK)
    delays = next(line for line in source.splitlines() if "static let retryDelays =" in line)
    logs = source.split("// BEGIN RetryLogTypes", 1)[1].split("// END RetryLogTypes", 1)[0]
    return r'''
import Foundation

struct Logger {
    func info(_ s: String) {}
    func warning(_ s: String) {}
    func error(_ s: String) {}
}
let logger = Logger()
struct Model {
    let id = "shared-model"
    let provider: String
    var allowsChatReasoning = true
    var capabilityPromptFragment: String? { provider + "-caps" }
    var agentBehaviorPromptFragment: String? { provider + "-behavior" }
}
typealias LLMModel = Model
struct Entry { let id: String; let model: Model }
typealias ModelEntry = Entry
struct AgentMessage {}
struct AgentToolDefinition {}
struct AgentStreamEvent {}
final class ChatMessage { var error: String? }
typealias Stream = AsyncThrowingStream<AgentStreamEvent, Error>
@MainActor protocol AgentProvider {
    var model: Model { get }
    var name: String { get }
    var defaultMaxTokens: Int { get }
    func echoesReasoningContent(thinkingLevel: Int) -> Bool
    func streamAgentMessage(messages: [AgentMessage], systemPrompt: String?,
                            tools: [AgentToolDefinition], maxTokens: Int, thinkingLevel: Int) async throws -> Stream
}
@MainActor final class Script: AgentProvider {
    let model: Model
    var name: String { model.provider }
    var defaultMaxTokens: Int { name == "openai" ? 20 : 1 }
    func echoesReasoningContent(thinkingLevel: Int) -> Bool { name == "openai" }
    var calls = 0
    var prompts = [String?]()
    var limits = [Int]()
    var errors: [LLMError]
    init(_ errors: [LLMError], provider: String = "old") {
        self.errors = errors
        model = Model(provider: provider)
    }
    func streamAgentMessage(messages: [AgentMessage], systemPrompt: String?,
                            tools: [AgentToolDefinition], maxTokens: Int, thinkingLevel: Int) async throws -> Stream {
        calls += 1
        prompts.append(systemPrompt)
        limits.append(maxTokens)
        if !errors.isEmpty { throw errors.removeFirst() }
        return Stream { $0.finish() }
    }
}
enum ContextSizeMeter {
    static func estimateFixedTokens(systemPrompt: String, tools: [AgentToolDefinition]) -> Int {
        systemPrompt.utf8.count
    }
}
struct CrashReporter {
    static let shared = CrashReporter()
    func setLastAPI(provider: String, model: String) {}
}
enum ChatModelIssue: String {
    case reasoningRequired
    var message: String { rawValue }
}
func AppLocalized(_ value: String) -> String { value }
''' + source.split("// BEGIN ProviderAvailabilityRules", 1)[1].split("// END ProviderAvailabilityRules", 1)[0] + (
        logs.replace(": ObservableObject", "").replace("@Published ", "")
    ) + r'''
@MainActor final class AIChatViewModel {
    let row = ChatMessage()
    var selected = "A/shared-model"
    var adopted = [String]()
    var replacement = Script([], provider: "openai")
    let sessionSource = "chat", userAskExposed = true, isHelper = false
    let effectiveSubAgentsToolEnabled = true, effectiveBrowserToolEnabled = true, effectiveShellToolEnabled = true
    var contextEchoesReasoning = false, contextProviderMaxOutput = 0, contextFixedTokens = 0
    var servedBy: Script?
    func noteEffectiveEntry(_ id: String?) { if let id { adopted.append(id) } }
    func recordContextDispatch(history: [AgentMessage], model: Model) -> Int {
        precondition(model.provider == "openai" && contextEchoesReasoning && contextProviderMaxOutput == 20)
        return history.count
    }
    func dynamicMaxTokens(provider: any AgentProvider, model: Model, lastContextTokens: Int) -> Int {
        precondition(provider.name == model.provider)
        return provider.defaultMaxTokens - lastContextTokens
    }
    var builds = 0, autoRetryAttempt = 0, autoRetryCountdown = 0, currentThinkingLevel = 0
    var cancelWhileBuilding = false
    let retryLogKey = UUID().uuidString
    func resolveCurrentEntry() -> Entry? { Entry(id: selected, model: replacement.model) }
    func makeAgentProvider(for entry: Entry) async -> Script {
        builds += 1
        if cancelWhileBuilding { withUnsafeCurrentTask { $0?.cancel() } }
        return replacement
    }
    func providerProblem(forEntryId: String?) -> (problem: ProviderAvailabilityRules.Problem,
        identity: ProviderAvailabilityRules.Identity)? { nil }
    func retryLogModelLabel(entryId: String?) -> String { entryId ?? "" }
    static func readableErrorDescription(_ error: Error) -> String { error.localizedDescription }
    nonisolated static func retryLogReason(_ error: Error) -> String { error.localizedDescription }
''' + delays + "\n" + method("Agent/Chat/AIChatViewModel+Cancel.swift", "static func modelPromptFragments(") + (
        method("Agent/Chat/AIChatViewModel+SystemPrompt.swift", "func botGuidanceParts(")
    ) + r'''
    func run(_ initial: Script, delays: [Int], bot: Bool = false) async throws {
        var activeEntryId: String? = "A/shared-model"
        var provider: any AgentProvider = initial
        var activeModel = initial.model
        let turnCount = 0, tools = [AgentToolDefinition](), baseSystemPrompt = "Base 时间"
        var botGuidance = bot ? botGuidanceParts(for: activeModel) : nil
        var userSystemPrompt = baseSystemPrompt + Self.modelPromptFragments(activeModel)
            + (botGuidance?.map(\.text).joined() ?? "") + "\nSkills • 记忆 • MCP"
        var dispatchInputTokens = 0
        let contextHistory = [AgentMessage(), AgentMessage(), AgentMessage()]
''' + local_function("applyModelChange") + local_function("switchForRetry") + r'''
        _ = try await streamWithAutoRetry(provider: provider, messages: [], systemPrompt: userSystemPrompt, tools: tools,
            maxTokens: 1, chatMessage: row, delays: delays, entryId: activeEntryId,
            onRetrySwitch: { switchForRetry($0, $1, history: contextHistory) })
        servedBy = provider as? Script
        if adopted.count > 0 {
            precondition(activeEntryId == selected && activeModel.provider == replacement.name)
            precondition(dispatchInputTokens == 3 && contextFixedTokens == userSystemPrompt.utf8.count)
        }
    }
''' + method(FALLBACK, "func streamWithAutoRetry(") + r'''
}
@main struct CheckRetry {
    @MainActor static func main() async throws {
        var failures = [String]()
        func check(_ ok: Bool, _ detail: String) {
            if !ok { failures.append(detail) }
        }
        let busy = LLMError.transientError(message: "busy", statusCode: 503)
        let vm = AIChatViewModel(), original = Script([busy, .networkError(underlying: URLError(.timedOut))])
        try await vm.run(original, delays: [0, 0])
        check(original.calls == 3 && vm.builds == 0, "unchanged entry unnecessarily rebuilt")
        check(vm.adopted.isEmpty && Set(original.prompts).count == 1 && original.limits == [1, 1, 1],
              "unchanged retry mutated request parameters")
        check(vm.autoRetryAttempt == 0 && vm.autoRetryCountdown == 0 && vm.row.error == nil, "stale retry UI")
        let log = RetryLogStore.shared.events(for: vm.retryLogKey)
        check(log.map(\.attempt) == [1, 2] && log.allSatisfy { $0.outcome == .succeeded && $0.maxAttempts == 2 },
              "incorrect success log or budget")

        let exhausted = AIChatViewModel(), failing = Script([busy, busy, busy])
        do { try await exhausted.run(failing, delays: [0, 0]); failures.append("exhaustion returned a stream") }
        catch let e as LLMError { check(e.httpStatusCode == 503, "lost HTTP status") }
        check(failing.calls == 3 && exhausted.autoRetryAttempt == 0, "budget was not enforced")
        check(RetryLogStore.shared.events(for: exhausted.retryLogKey).map(\.outcome) == [.failed, .failed],
              "pending retries remained after exhaustion")

        let terminal = AIChatViewModel(), limited = Script([.rateLimited])
        do { try await terminal.run(limited, delays: [0, 0]); failures.append("unexpected 429 retry") }
        catch LLMError.rateLimited {}
        check(limited.calls == 1 && terminal.builds == 0, "non-retryable error was retried")

        let switched = AIChatViewModel(), old = Script([busy])
        switched.selected = "B/shared-model"
        switched.replacement.errors = [busy]
        try await switched.run(old, delays: [0, 0], bot: true)
        check(old.calls == 1 && switched.replacement.calls == 2, "same model id sent to old provider after switch")
        check(switched.adopted == ["B/shared-model"] && switched.builds == 1, "outer turn did not adopt replacement once")
        let botText = switched.botGuidanceParts(for: switched.replacement.model).map(\.text).joined()
        let expected = "Base 时间\n\nopenai-caps\n\nopenai-behavior" + botText + "\nSkills • 记忆 • MCP"
        check(switched.servedBy === switched.replacement && expected.contains("<context_gathering>"),
              "outer stream or Bot guidance still on old model")
        check(switched.replacement.prompts == [expected, expected] && switched.replacement.limits == [17, 17],
              "retry used previous prompt or output limits")
        let plain = AIChatViewModel()
        plain.selected = "B/shared-model"
        try await plain.run(Script([busy]), delays: [0])
        check(plain.replacement.prompts == ["Base 时间\n\nopenai-caps\n\nopenai-behavior\nSkills • 记忆 • MCP"],
              "ordinary chat lost instructions or gained Bot guidance")

        let cancelled = AIChatViewModel(), before = Script([])
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            try await cancelled.run(before, delays: [])
        }
        do { try await task.value; failures.append("pre-cancelled call opened a stream") }
        catch is CancellationError {}
        check(before.calls == 0, "provider contacted after cancellation")

        let late = AIChatViewModel(), first = Script([busy])
        late.selected = "B/shared-model"
        late.cancelWhileBuilding = true
        let retry = Task { @MainActor in try await late.run(first, delays: [0]) }
        do { try await retry.value; failures.append("retry sent after Stop during provider setup") }
        catch is CancellationError {}
        check(first.calls == 1 && late.replacement.calls == 0, "cancelled retry reached a provider")
        check(late.adopted.isEmpty, "cancelled turn adopted a new provider")
        check(late.autoRetryAttempt == 0 && late.row.error == nil, "cancelled retry left stale UI")
        if !failures.isEmpty { failures.forEach { print($0) }; exit(1) }
        print("Provider retry checks passed")
    }
}
'''


@unittest.skipUnless(shutil.which("swiftc"), "Swift compiler required")
class ProviderRetryTests(unittest.TestCase):
    def test_stream_opening_retry(self):
        with tempfile.TemporaryDirectory() as directory:
            swift = Path(directory) / "Retry.swift"
            swift.write_text(harness(), encoding="utf-8")
            binary = Path(directory) / "retry"
            subprocess.run(["swiftc", IOS / "Providers/LLMError.swift", IOS / "Agent/Bots/BotPromptBuilder.swift",
                            IOS / "Agent/Bots/BotPromptGuidance.swift", swift, "-o", binary],
                           check=True, timeout=100)
            result = subprocess.run([binary], capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
