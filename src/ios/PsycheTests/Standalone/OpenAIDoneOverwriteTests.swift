// Tests for [T-openai-done-overwrite] — GH#263: a truncated or content-filtered
// OpenAI-compatible reply was reported as "Model returned an empty response".
//
// Root cause, two halves:
//   * Provider (OpenAIAgentProvider.streamChatCompletions): the finish_reason
//     chunk yields `.done(.maxTokens)` for "length" / `.done(.refusal)` for
//     "content_filter", and the `data: [DONE]` line that ALWAYS follows yielded
//     a second `.done(hasToolCalls ? .toolUse : .endTurn)`.
//   * Consumer (AIChatViewModel+SSEStream.swift processStreamEvents): every
//     `.done` did `result.stopReason = reason`, so the last one won.
// Together: `.maxTokens` → `.endTurn`, empty text → the empty-response branch.
// The provider now emits a single terminal event. A transport trailer may
// close a text-only reply, but only an explicit tool finish authorizes calls.
// The consumer also protects specific reasons from generic trailers.
//
// This ports both halves, runs the wire sequences through old and new code,
// and greps the sources for the wiring.
// Standalone: `swift OpenAIDoneOverwriteTests.swift`.

import Foundation

var failures = 0
func check(_ label: String, _ actual: Bool, _ expected: Bool = true) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(expected), got \(actual)"); failures += 1 }
}

enum StopReason: Equatable { case endTurn, toolUse, maxTokens, refusal }

/// Wire lines after `data:` — either a finish_reason value or "[DONE]".
enum Wire { case finish(String), doneLine }

/// Compare the legacy trailer with the provider's single terminal emission.
func providerDones(_ wire: [Wire], hasToolCalls: Bool, guarded: Bool) -> [StopReason] {
    var out: [StopReason] = []
    var terminal: StopReason?
    read: for w in wire {
        switch w {
        case .finish(let fr):
            guard !fr.isEmpty else { continue }
            let reason: StopReason
            switch fr {
            case "tool_calls", "function_call": reason = .toolUse
            case "length": reason = .maxTokens
            case "content_filter", "refusal": reason = .refusal
            default: reason = .endTurn
            }
            if terminal == nil || terminal == .toolUse { terminal = reason }
            if !guarded { out.append(reason) }
        case .doneLine:
            if terminal == nil && !hasToolCalls { terminal = .endTurn }
            if !guarded { out.append(hasToolCalls ? .toolUse : .endTurn) }
            break read
        }
    }
    if guarded, let terminal { out.append(terminal) }
    return out
}

/// Port of the consumer's `.done` reduction. `guarded` = first terminal wins.
func consume(_ dones: [StopReason], guarded: Bool) -> StopReason? {
    var stop: StopReason? = nil
    for reason in dones {
        if guarded, let prior = stop, prior != .endTurn, reason == .endTurn { continue }
        stop = reason
    }
    return stop
}

func final(_ wire: [Wire], tools: Bool = false, fixed: Bool) -> StopReason? {
    consume(providerDones(wire, hasToolCalls: tools, guarded: fixed), guarded: fixed)
}

print("▶️  1. the reported shape: finish_reason then [DONE]")
check("OLD: length + [DONE] collapsed to .endTurn (the bug)",
      final([.finish("length"), .doneLine], fixed: false) == .endTurn)
check("NEW: length + [DONE] → .maxTokens",
      final([.finish("length"), .doneLine], fixed: true) == .maxTokens)
check("OLD: content_filter + [DONE] collapsed to .endTurn",
      final([.finish("content_filter"), .doneLine], fixed: false) == .endTurn)
check("NEW: content_filter + [DONE] → .refusal",
      final([.finish("content_filter"), .doneLine], fixed: true) == .refusal)

print("\n▶️  2. text compatibility and tool authorization")
check("stop + [DONE] → .endTurn", final([.finish("stop"), .doneLine], fixed: true) == .endTurn)
check("tool_calls + [DONE] → .toolUse",
      final([.finish("tool_calls"), .doneLine], tools: true, fixed: true) == .toolUse)
check("[DONE] alone (proxy sends no finish_reason) still ends the turn",
      final([.doneLine], fixed: true) == .endTurn)
check("[DONE] alone cannot authorize a tool", final([.doneLine], tools: true, fixed: true) == nil)
check("bare EOF stays interrupted", final([], fixed: true) == nil)
check("tool + stop closes without authorization", final([.finish("stop")], tools: true, fixed: true) == .endTurn)
check("tool + length stays truncated",
      final([.finish("length"), .doneLine], tools: true, fixed: true) == .maxTokens)
check("refusal cannot become a tool finish",
      final([.finish("content_filter"), .finish("tool_calls")], tools: true, fixed: true) == .refusal)
check("explicit legacy function finish is allowed", final([.finish("function_call")], tools: true, fixed: true) == .toolUse)
check("empty-string finish_reason chunks are ignored",
      final([.finish(""), .finish(""), .finish("length"), .doneLine], fixed: true) == .maxTokens)
check("provider now yields exactly one .done for finish + [DONE]",
      providerDones([.finish("length"), .doneLine], hasToolCalls: false, guarded: true) == [.maxTokens])

print("\n▶️  3. consumer guard against duplicate trailers")
check("OLD: [.maxTokens, .endTurn] → .endTurn", consume([.maxTokens, .endTurn], guarded: false) == .endTurn)
check("NEW: [.maxTokens, .endTurn] → .maxTokens", consume([.maxTokens, .endTurn], guarded: true) == .maxTokens)
check("NEW: [.refusal, .endTurn] → .refusal", consume([.refusal, .endTurn], guarded: true) == .refusal)
check("NEW: [.toolUse, .endTurn] → .toolUse", consume([.toolUse, .endTurn], guarded: true) == .toolUse)
check("a later SPECIFIC reason still replaces .endTurn",
      consume([.endTurn, .maxTokens], guarded: true) == .maxTokens)
check("no .done at all stays nil (interrupted stream, [T-stream-drop-silent])",
      consume([], guarded: true) == nil)

// MARK: - Sources

let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
func source(_ rel: String) -> String {
    (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}
/// The body of streamChatCompletions only — the Responses branch below has
/// its own `[DONE]` handling and must not satisfy these checks.
let provider = source("Providers/OpenAI/OpenAIAgentProvider+ChatCompletions.swift")
let chatBody: String = {
    guard let a = provider.range(of: "func streamChatCompletions("),
          let b = provider.range(of: "continuation.onTermination", range: a.upperBound..<provider.endIndex)
    else { return "" }
    return String(provider[a.lowerBound..<b.lowerBound])
}()
let sse = source("Agent/Chat/AIChatViewModel+SSEStream.swift")

print("\n▶️  4. sources")
check("streamChatCompletions located", !chatBody.isEmpty)
check("[DONE] fallback applies only to text without a terminal",
      chatBody.contains("if terminal == nil && !hasToolCalls { terminal = .endTurn }"))
check("tool authorization requires an explicit tool finish",
      chatBody.contains(#"case "tool_calls", "function_call": terminal = .toolUse"#)
        && !chatBody.contains("hasToolCalls ? .toolUse : .endTurn"))
check("batch validation precedes tool publication", {
    guard let gate = chatBody.range(of: "if terminal == .toolUse {", options: .backwards),
          let validation = chatBody.range(of: "let calls = try startOrder.map"),
          let publish = chatBody.range(of: "for call in calls { continuation.yield(call) }") else { return false }
    return gate.lowerBound < validation.lowerBound && validation.lowerBound < publish.lowerBound
}())
check("single conditional terminal emission",
      chatBody.components(separatedBy: "continuation.yield(.done(").count - 1 == 1
        && chatBody.contains("if let terminal { continuation.yield(.done(stopReason: terminal)) }"))
check("consumer keeps a specific reason over a later .endTurn",
      sse.contains("if let prior = result.stopReason, prior != .endTurn, reason == .endTurn {"))
check("…and otherwise assigns as before", sse.contains("} else {\n                    result.stopReason = reason\n                }"))

print("")
if failures == 0 { print("✅ ALL PASSED") } else { print("❌ \(failures) FAILURE(S)"); exit(1) }
