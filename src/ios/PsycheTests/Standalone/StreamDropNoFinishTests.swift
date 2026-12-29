// Tests for [T-stream-drop-silent] — a stream that ends WITHOUT a terminal
// finish event is an interruption, not a completed turn and not "the model
// returned nothing".
//
// A silent EOF preserves a nil stop. Empty streams enter transient retry,
// while a partial response or tool preview surfaces an interruption. Thrown
// errors propagate to the caller. No path can dispatch unconfirmed calls.
// Standalone: swift StreamDropNoFinishTests.swift

import Foundation

/// The sources that used to be the single file Agent/Chat/AIChatViewModel.swift -
/// the class body plus the AIChatViewModel+<Concern>.swift files it was split
/// into (the older extension files are NOT included) - read as one text.
func chatViewModelSource() -> String {
    let chat = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Agent/Chat")
    let names = ["AIChatViewModel", "AIChatViewModel+Lifecycle", "AIChatViewModel+ContextUsage",
                 "AIChatViewModel+StreamingUI", "AIChatViewModel+Speech", "AIChatViewModel+AutoPlayAudio",
                 "AIChatViewModel+SystemPrompt", "AIChatViewModel+Send", "AIChatViewModel+Rerun",
                 "AIChatViewModel+EditMessage", "AIChatViewModel+Cancel", "AIChatViewModel+PromptQueue",
                 "AIChatViewModel+DebugDumps", "AIChatViewModel+TurnCompletion", "AIChatViewModel+AgentLoop",
                 "AIChatViewModel+ThinkingLevel"]
    return names.compactMap { try? String(contentsOf: chat.appendingPathComponent($0 + ".swift"), encoding: .utf8) }
        .joined(separator: "\n")
}

var failures = 0
func check(_ label: String, _ actual: Bool, _ expected: Bool = true) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(expected), got \(actual)"); failures += 1 }
}
func checkEq<T: Equatable>(_ label: String, _ actual: T, _ expected: T) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label)\n     expected: \(expected)\n     actual:   \(actual)"); failures += 1 }
}

// MARK: - Mirror of AgentStreamEvent / StreamResult (subset)

enum StopReason: Equatable { case endTurn, toolUse, maxTokens, refusal }
enum BlockStart { case text, toolUse(id: String, name: String) }
enum StreamEvent {
    case contentBlockStart(BlockStart)
    case textDelta(String)
    case toolCallComplete(id: String, name: String)
    case reasoningContent(String)
    case done(stopReason: StopReason)
}
struct StreamFailure: Error {}

struct StreamResult: Equatable {
    var assistantText = ""
    var toolEntries: [String] = []
    var reasoningContent: String? = nil
    var isStreamInterrupted = false
    var stopReason: StopReason? = nil
    var sawContentBlockStart = false
    var hasToolPreview = false
}

func reduceStream(_ events: [StreamEvent], throwsAfter: Int? = nil) throws -> StreamResult {
    var r = StreamResult()
    for (i, ev) in events.enumerated() {
        if throwsAfter == i { throw StreamFailure() }
        switch ev {
        case .contentBlockStart(let block):
            r.sawContentBlockStart = true
            if case .toolUse = block { r.hasToolPreview = true }
        case .textDelta(let t): r.assistantText += t
        case .toolCallComplete(_, let name): r.toolEntries.append(name)
        case .reasoningContent(let s): r.reasoningContent = (r.reasoningContent ?? "") + s
        case .done(let reason):
            if let prior = r.stopReason, prior != .endTurn, reason == .endTurn { continue }
            r.stopReason = reason
        }
    }
    if throwsAfter == events.count { throw StreamFailure() }
    return r
}

func reduce(_ events: [StreamEvent]) -> StreamResult { try! reduceStream(events) }

func confirmed(_ r: StreamResult) -> [String] {
    guard r.stopReason == .toolUse, !r.isStreamInterrupted else { return [] }
    return r.toolEntries
}

/// Verbatim port of AIChatViewModel.isEmptyResponse.
func isEmptyResponse(_ r: StreamResult) -> Bool {
    return r.assistantText.isEmpty && r.toolEntries.isEmpty
        && !r.isStreamInterrupted
        && r.stopReason != .maxTokens
        && r.stopReason != .refusal
        && !r.hasToolPreview
}

/// The loop's verdict on a finished stream, in shipping order.
enum Verdict: Equatable {
    case transientRetry                    // isEmptyResponse → transientError → auto-retry / fallback
    case interruptedResume(partial: Bool)  // nil stopReason surfaced with Resume (partial = text arrived)
    case resumePath                        // explicitly interrupted result
    case completed                         // concrete stopReason, normal handling
}
func verdict(_ r: StreamResult) -> Verdict {
    if isEmptyResponse(r) { return .transientRetry }
    if r.isStreamInterrupted { return .resumePath }
    if r.stopReason == nil { return .interruptedResume(partial: !r.assistantText.isEmpty) }
    return .completed
}

// MARK: - [1] content arrived, no message_stop

print("\n[1] content_block_start (+text) but no message_stop → interrupted, resumable")
do {
    let r = reduce([.contentBlockStart(.text), .textDelta("partial reply "), .textDelta("that got cut")])
    check("content arrived", r.assistantText == "partial reply that got cut")
    checkEq("stopReason stays nil (only .done sets it)", r.stopReason, nil)
    check("silent EOF leaves the explicit interruption flag unset", r.isStreamInterrupted, false)
    check("not classified as an empty response (text is present)", isEmptyResponse(r), false)
    checkEq("verdict: surfaced as a dropped connection with Resume, partial text kept",
            verdict(r), .interruptedResume(partial: true))
    check("never treated as a completed turn", verdict(r) != .completed)

    // A block started but no text ever arrived: nothing to keep, so the
    // empty classifier takes it first and it goes through transient retry
    // rather than being persisted as an empty completed turn.
    let r2 = reduce([.contentBlockStart(.text)])
    check("block start only: sawContentBlockStart", r2.sawContentBlockStart)
    checkEq("block start only: stopReason nil", r2.stopReason, nil)
    checkEq("block start only → transient retry (not success)", verdict(r2), .transientRetry)

    // Tool block started, never completed, no stop: nothing usable.
    let r3 = reduce([.contentBlockStart(.toolUse(id: "t1", name: "shell_execute"))])
    checkEq("unfinished tool preview surfaces an interruption", verdict(r3), .interruptedResume(partial: false))
    check("…no tool entry was materialised", r3.toolEntries.isEmpty)
}

// MARK: - [2] zero events then EOF

print("\n[2] 0 events then EOF")
do {
    let r = reduce([])
    checkEq("result is the zero value", r, StreamResult())
    check("isStreamInterrupted=false (no throw)", r.isStreamInterrupted, false)
    // iOS routes this through the transient path, which is what a dropped
    // connection with nothing received should do: retry the same model, then
    // fall back. It is NOT success and it is NOT the interrupted/Resume path.
    check("isEmptyResponse=true", isEmptyResponse(r))
    checkEq("verdict: transient retry", verdict(r), .transientRetry)
    check("never completed", verdict(r) != .completed)
}

// MARK: - [3] normal message_stop

print("\n[3] normal message_stop → completed")
do {
    let r = reduce([.contentBlockStart(.text), .textDelta("done."), .done(stopReason: .endTurn)])
    checkEq("stopReason endTurn", r.stopReason, .endTurn)
    check("isStreamInterrupted=false", r.isStreamInterrupted, false)
    check("not empty", isEmptyResponse(r), false)
    checkEq("verdict: completed", verdict(r), .completed)

    let tool = reduce([.contentBlockStart(.toolUse(id: "t1", name: "shell_execute")),
                       .toolCallComplete(id: "t1", name: "shell_execute"), .done(stopReason: .toolUse)])
    checkEq("tool turn with stop → completed", verdict(tool), .completed)

    // An empty body WITH a concrete endTurn is still empty (the gpt-5.5 shape),
    // and takes the transient path — that classification is unchanged.
    let emptyStop = reduce([.done(stopReason: .endTurn)])
    checkEq("endTurn with no content → transient retry", verdict(emptyStop), .transientRetry)
}

// MARK: - [4] errors propagate and unconfirmed entries stay out of dispatch

print("\n[4] stream errors and unfinished batches")
let toolEvents: [StreamEvent] = [
    .contentBlockStart(.toolUse(id: "t1", name: "write")),
    .toolCallComplete(id: "t1", name: "write"),
    .contentBlockStart(.toolUse(id: "t2", name: "write")),
    .toolCallComplete(id: "t2", name: "write")
]
for stop: StopReason? in [nil, .refusal, .maxTokens, .endTurn, .toolUse] {
    var result = reduce(toolEvents + (stop.map { [.done(stopReason: $0)] } ?? []))
    checkEq("dispatch count for \(String(describing: stop))", confirmed(result).count, stop == .toolUse ? 2 : 0)
    result.isStreamInterrupted = true
    check("interrupted batch discarded", confirmed(result).isEmpty)
}
for count in [0, 2, 4] {
    do {
        _ = try reduceStream(toolEvents + [.done(stopReason: .toolUse)], throwsAfter: count)
        check("throw must not return a dispatchable result", false)
    } catch {
        check("throw after \(count) events reaches caller", error is StreamFailure)
    }
}

// MARK: - [5] shipping source cross-check

print("\n[5] shipping source cross-check")
func sourceOf(_ rel: String) -> String {
    let here = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOf: here.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}
let sse = sourceOf("Agent/Chat/AIChatViewModel+SSEStream.swift")
let vm = chatViewModelSource()
check("SSEStream source read", !sse.isEmpty)
check("view model source read", !vm.isEmpty)
check("cancellation and stalls propagate to the caller",
      sse.contains("} catch is CancellationError {") && sse.contains("throw CancellationError()")
        && sse.contains("if let interruption = stallWatchdog.interruption { throw interruption }"))
check("throwing streams clean up provisional tools",
      vm.contains("if !consumedStream && !Task.isCancelled { discardToolPreviews() }"))
check("stopReason is assigned from the done event only",
      sse.contains("result.stopReason = reason"))
checkEq("…exactly one assignment site", sse.components(separatedBy: "result.stopReason = ").count - 1, 1)
check("isEmptyResponse treats nil stop + no content as empty (transient path)",
      vm.contains("return r.assistantText.isEmpty && r.toolEntries.isEmpty")
        && vm.contains("return r.assistantText.isEmpty && r.toolEntries.isEmpty\n                    && !r.isStreamInterrupted"))
check("empty → transientError (auto-retry / fallback), not success",
      vm.contains("throw LLMError.transientError(message: \"Server returned an empty response (overloaded or upstream error)\")"))
check("no-tool exit surfaces a nil stopReason (T-stream-drop-silent)",
      vm.contains("if stopReason == nil {\n                    logger.warning(\"Agent loop ended with nil stopReason (stream closed unexpectedly)\")"))
check("…partial reply is worded as a dropped connection, not as empty",
      vm.contains("The connection dropped — this reply may be incomplete. Tap Resume to continue."))
check("…and the no-content variant is distinct",
      vm.contains("Response ended unexpectedly (no content received)"))
check("nil stop arms Resume before dispatch", {
    guard let start = vm.range(of: "if stopReason == nil {"),
          let end = vm.range(of: "} else if stopReason == .maxTokens {", range: start.upperBound..<vm.endIndex)
    else { return false }
    return vm[start.upperBound..<end.lowerBound].contains("canResume = true")
}())
check("preview-only EOF is not a transient empty stream", vm.contains("&& !hasToolPreview()"))
check("authorization precedes history and tool dispatch", {
    guard vm.contains("guard result.stopReason == .toolUse, !result.isStreamInterrupted else { return [] }"),
          let gate = vm.range(of: "let confirmed = Self.confirmedToolEntries(streamResult)"),
          let history = vm.range(of: "assistantParts.append(.toolUse"),
          let nonempty = vm.range(of: "guard !toolEntries.isEmpty else {"),
          let dispatch = vm.range(of: "await self.executeSingleToolUse(")
    else { return false }
    return gate.lowerBound < history.lowerBound && history.lowerBound < nonempty.lowerBound
        && nonempty.lowerBound < dispatch.lowerBound
}())
check("the old text-only guard is gone (partial reply no longer persisted as complete)",
      vm.contains("if stopReason == nil && assistantText.isEmpty {"), false)

print("\n\(failures == 0 ? "✅ ALL PASSED" : "❌ \(failures) FAILURE(S)")")
exit(failures == 0 ? 0 : 1)
