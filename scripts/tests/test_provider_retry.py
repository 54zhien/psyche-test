"""Exercise the real stream-opening retry loop with offline, scripted providers."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from test_chat_review import IOS, method, src


FALLBACK = "Agent/Chat/AIChatViewModel+Fallback.swift"


def harness():
    source = src(FALLBACK)
    delays = next(line for line in source.splitlines() if "static let retryDelays =" in line)
    logs = source.split("// BEGIN RetryLogTypes", 1)[1].split("// END RetryLogTypes", 1)[0]
    return r'''
import Foundation

struct Logger {
    func info(_ s: String) {}
    func error(_ s: String) {}
}
let logger = Logger()
struct Model { let id: String; var allowsChatReasoning = true }
struct Entry { let id: String; let model: Model }
struct AgentMessage {}
struct AgentToolDefinition {}
struct AgentStreamEvent {}
final class ChatMessage { var error: String? }
typealias Stream = AsyncThrowingStream<AgentStreamEvent, Error>
@MainActor protocol AgentProvider {
    var model: Model { get }
    func streamAgentMessage(messages: [AgentMessage], systemPrompt: String?,
                            tools: [AgentToolDefinition], maxTokens: Int, thinkingLevel: Int) async throws -> Stream
}
@MainActor final class Script: AgentProvider {
    let model = Model(id: "shared-model")
    var calls = 0
    var errors: [LLMError]
    init(_ errors: [LLMError]) { self.errors = errors }
    func streamAgentMessage(messages: [AgentMessage], systemPrompt: String?,
                            tools: [AgentToolDefinition], maxTokens: Int, thinkingLevel: Int) async throws -> Stream {
        calls += 1
        if !errors.isEmpty { throw errors.removeFirst() }
        return Stream { $0.finish() }
    }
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
    var replacement = Script([])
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
''' + delays + r'''
    func run(_ initial: Script, delays: [Int]) async throws {
        _ = try await streamWithAutoRetry(provider: initial, messages: [], systemPrompt: nil, tools: [],
            maxTokens: 1, chatMessage: row, delays: delays, entryId: "A/shared-model")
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
        try await switched.run(old, delays: [0])
        check(old.calls == 1 && switched.replacement.calls == 1, "same model id sent to old provider after switch")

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
            subprocess.run(["swiftc", IOS / "Providers/LLMError.swift", swift, "-o", binary],
                           check=True, timeout=100)
            result = subprocess.run([binary], capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
