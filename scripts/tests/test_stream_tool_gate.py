"""Run with python3 -B scripts/tests/test_stream_tool_gate.py on a Swift host.
Compile the real SSE consumers with synthetic transports, no account or network.
"""
from pathlib import Path
import subprocess
import tempfile
import unittest

from test_chat_review import method, src

OPENAI = "Providers/OpenAI/OpenAIAgentProvider"
GEMINI = "Providers/Gemini/GeminiProvider.swift"
LOOP = "Agent/Chat/AIChatViewModel+AgentLoop.swift"


def section(code, start, end):
    first = code.index(start)
    return code[first:code.index(end, first)]


def consumer(name):
    code = src(OPENAI + "+" + name + ".swift")
    return ("    func " + name + "(_ lineStream: AsyncThrowingStream<String, Error>) -> Events {\n"
            + section(code, "        return AsyncThrowingStream", "\n    }\n}") + "\n    }\n")


agent = src("Providers/AgentProvider.swift")
loop = src(LOOP)
sse = src("Agent/Chat/AIChatViewModel+SSEStream.swift")

code = r'''
import Foundation
extension JSONSerialization {
''' + method(OPENAI + "+Helpers.swift", "static func parseStrictJSONObject(") + r'''
}
enum LLMError: Error { case providerError(message: String), transientError(message: String) }
struct Log { func info(_ s: String) {}
    func warning(_ s: String) {}
    func error(_ s: String) {}
}
let logger = Log()
typealias Events = AsyncThrowingStream<AgentStreamEvent, Error>
''' + section(agent, "enum AgentContentPart:", "// MARK: - Protocol") + section(
    src("Providers/LLMTypes.swift"), "struct LLMUsage:", "\n// MARK:") + section(
    src(GEMINI), "enum GeminiStreamEvent {", "// MARK: - Gemini Generate") + section(
    src("Providers/OpenAI/ResponsesFunctionCallAssembler.swift"),
    "struct ResponsesFunctionCallAssembler {", "// END ResponsesFunctionCallAssembler") + r'''
struct Gemini {
''' + method(GEMINI, "static func parseUsageMetadata(") + method(
    GEMINI, "static func streamPayload(") + method(
    GEMINI, "static func parseStreamChunk(") + method(
    "Providers/Gemini/GeminiAgentProvider.swift", "static func agentStream(") + r'''
}
final class OpenAI {
    struct Model { let id = "fake"; let interleavedReasoningField: String? = nil }
    struct Thinking { let isEnabled = false }
    let model = Model(), thinkingLevel = Thinking()
    let requestedServiceTier: String? = nil, reasoningUpstreamIdentity = "local"
    static let responsesAPIProviderKind = "local"
    var provider: OpenAI { self }
    func mapError(_ error: Error) -> Error { error }
    static func diagEmptyToolArgs(rawJson: String, toolName: String, toolId: String, model: String, source: String) {}
''' + method(OPENAI + "+ThinkTags.swift", "struct ThinkPrefixStreamParser {") + method(
    OPENAI + ".swift", "static func deltaCarriesReasoning(") + "".join(
    method(OPENAI + "+Helpers.swift", "static func " + name + "(")
    for name in ("ssePayload", "parseJsonToDict", "combineResponsesAPIIds")) + consumer(
    "ChatCompletions") + consumer("ResponsesAPI") + r'''
}

typealias MarkdownContent = String
struct StreamResult {
    struct ToolInputHistory { let accumulated: String }
    struct ToolEntry {
        let id, name: String
        let args: [String: Any]
        var blockIdx = 0
        var recoveryInput: ToolInputHistory?
    }
''' + section(sse, "        private(set) var assistantText:", "        @discardableResult") + r'''
    var toolEntries: [ToolEntry] = []
    var stopReason: AgentStopReason?
    var isStreamInterrupted = false
}
final class Block {
    enum Kind { case text, tool }
    let toolUseId: String?
    var content = ""
    var kind: Kind { toolUseId == nil ? .text : .tool }
    init(_ id: String? = nil) { toolUseId = id }
    func setReplyText(_ value: String, parsed: String?) { content = value }
}
struct Message { let id = 1; var blocks: [Block] }
@MainActor enum Loop {
''' + method(LOOP, "static func confirmedToolEntries(") + r'''
    static func check(_ streamResult: StreamResult, _ blocks: [Block], _ expected: Int,
                      order: [String]? = nil) {
        let msgIdx = 0, runMsgId = 1, committedBlockCount = 1
        var messages = [Message(blocks: [Block("prior")] + blocks)]
''' + section(loop, "            @MainActor func hasToolPreview()", "            // A throwing stream") + r'''
        if hasToolPreview() { precondition(!isEmptyResponse(streamResult)) }
''' + section(loop, "            let confirmed = Self.confirmedToolEntries", "            turnUsage =") + r'''
        let assistantText = streamResult.assistantText, finalMarkdown: String? = nil
''' + section(loop, "            var assistantParts: [AgentContentPart] = []",
              "            self.prevCommittedBlockCount") + r'''
        var executions = 0
        for _ in toolEntries { executions += 1 }
        let uses = assistantParts.compactMap { part -> String? in
            if case .toolUse(let id, _, _, _) = part { return id }
            return nil
        }
        precondition(executions == expected && uses.count == expected)
        precondition(messages[0].blocks.compactMap(\.toolUseId) == ["prior"] + uses)
        if let order {
            let history = assistantParts.map { part -> String in
                if case .text(let text) = part { return text }
                return "tool"
            }
            let visible = messages[0].blocks.dropFirst().map { $0.toolUseId == nil ? $0.content : "tool" }
            precondition(history == order && visible == order)
        }
    }
}
func lines(_ json: [String]) -> AsyncThrowingStream<String, Error> {
    AsyncThrowingStream { c in
        for row in json { c.yield("data: " + row) }
        c.finish()
    }
}
@MainActor func verify(_ events: Events, _ reason: AgentStopReason?, _ count: Int = 0,
                       fails: Bool = false, order: [String]? = nil, ids: [String]? = nil,
                       paths: [String]? = nil) async {
    var result = StreamResult(), blocks: [Block] = []
    var currentTextBlockIdx: Int?
    do {
        for try await event in events {
            switch event {
            case .textDelta(let text):
                if currentTextBlockIdx == nil { currentTextBlockIdx = blocks.count; blocks.append(Block()) }
                result.appendText(text)
                blocks[currentTextBlockIdx!].content = result.assistantText
            case .contentBlockStart(.toolUse(let id, _)):
''' + section(sse, "                    currentTextBlockIdx = nil", "                    lastTextDeltaFlush =") + r'''
                blocks.append(Block(id))
            case .toolCallComplete(let id, let name, let args, _):
                precondition(args.isEmpty || args["path"] as? String == "example")
                let idx = blocks.firstIndex { $0.toolUseId == id }!
                result.toolEntries.append(.init(id: id, name: name, args: args, blockIdx: idx))
            case .done(let stop): precondition(result.stopReason == nil); result.stopReason = stop
            default: break
            }
        }
        precondition(!fails)
    } catch { precondition(fails) }
    precondition(result.stopReason == reason && result.toolEntries.count == count)
    if let ids {
        precondition(blocks.compactMap(\.toolUseId) == ids && result.toolEntries.map(\.id) == ids)
    }
    if let paths {
        precondition(result.toolEntries.map { $0.args["path"] as? String } == paths.map(Optional.some))
    }
    Loop.check(result, blocks, count, order: order)
}

let api = OpenAI()
let call = #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"write","arguments":"{\"path\":\"example\"}"}}]}}]}"#
func finish(_ reason: String) -> String { #"{"choices":[{"finish_reason":"\#(reason)"}]}"# }
for (reason, stop) in [("content_filter", AgentStopReason.refusal), ("length", .maxTokens),
                       ("stop", .endTurn), ("unknown", .endTurn), ("tool_calls", .toolUse), ("function_call", .toolUse)] {
    await verify(api.ChatCompletions(lines([call, finish(""), finish(reason), "[DONE]"])), stop, stop == .toolUse ? 1 : 0)
}
for tail in [[], ["[DONE]"]] { await verify(api.ChatCompletions(lines([call] + tail)), nil) }
await verify(api.ChatCompletions(lines([call, finish("length"), finish("tool_calls")])), .maxTokens)
await verify(api.ChatCompletions(lines([call, finish("tool_calls"), call])), nil, fails: true)

await verify(api.ChatCompletions(lines([call, "{", finish("tool_calls")])), nil, fails: true)
let text = #"{"choices":[{"delta":{"content":"before"}}]}"#
await verify(api.ChatCompletions(lines([text, "[DONE]"])), .endTurn, order: ["before"])
await verify(api.ChatCompletions(lines([text])), nil, order: ["before"])
await verify(api.ChatCompletions(lines([text, call, "[DONE]"])), nil, order: ["before"])
func encoded(_ value: Any) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]), as: UTF8.self)
}
func chatCall(_ args: Any) -> String {
    #"{"choices":[{"delta":{"tool_calls":[{"index":1,"id":"b","function":{"name":"write","arguments":\#(encoded(args))}}]}}]}"#
}
let punctuation = #"{"value":"quoted \",} and ,]","list":[1,2]}"#
precondition(OpenAI.parseJsonToDict(punctuation)?["list"] as? [Int] == [1, 2])
let badArguments: [Any] = [#"{"value":1,}"#, #"{"list":[1, ]}"#, "{", "{\"path\":", "[1]", "null", "42", " ", NSNull(), [1], 42]
for arg in badArguments {
    await verify(api.ChatCompletions(lines([call, chatCall(arg), finish("tool_calls")])), nil, fails: true)
}
for arg in ["{}", ""] {
    await verify(api.ChatCompletions(lines([chatCall(arg), finish("tool_calls")])), .toolUse, 1)
}

let item = #"{"type":"function_call","name":"write","id":"fc","call_id":"a","arguments":"{\"path\":\"example\"}"}"#
let added = #"{"type":"response.output_item.added","item":\#(item)}"#
let done = #"{"type":"response.output_item.done","item":\#(item)}"#
let success = #"{"type":"response.completed","response":{"status":"completed","output":[\#(item)]}}"#
for prefix in [[done], [added, done], [added]] {
    await verify(api.ResponsesAPI(lines(prefix)), nil)
    await verify(api.ResponsesAPI(lines(prefix + ["[DONE]"])), nil)
    await verify(api.ResponsesAPI(lines(prefix + [success])), .toolUse, 1)
}
for (reason, stop) in [("content_filter", AgentStopReason.refusal), ("max_output_tokens", .maxTokens)] {
    for event in ["response.completed", "response.incomplete"] {
        let end = #"{"type":"\#(event)","response":{"status":"incomplete","incomplete_details":{"reason":"\#(reason)"}}}"#
        await verify(api.ResponsesAPI(lines([added, done, end])), stop)
    }
}
for event in ["response.completed", "response.failed"] {
    let failure = #"{"type":"\#(event)","response":{"status":"failed"}}"#
    await verify(api.ResponsesAPI(lines([added, done, failure])), nil, fails: true)
}
await verify(api.ResponsesAPI(lines([done, #"{"type":"response.refusal.done"}"#, success])), .refusal)
await verify(api.ResponsesAPI(lines([done, #"{"type":"response.completed","response":{}}"#])), nil, fails: true)
await verify(api.ResponsesAPI(lines([#"{"type":"response.completed","response":{}}"#])), .endTurn)

let before = #"{"type":"response.output_text.delta","delta":"before"}"#
let after = #"{"type":"response.output_text.delta","delta":"after"}"#
let completed = #"{"type":"response.completed","response":{"status":"completed"}}"#
func itemEvent(_ type: String, _ args: Any) -> String {
    #"{"type":"response.output_item.\#(type)","item":{"type":"function_call","name":"write","id":"fc2","call_id":"b","arguments":\#(encoded(args))}}"#
}
let addedB = itemEvent("added", "")
await verify(api.ResponsesAPI(lines([before, "[DONE]"])), .endTurn, order: ["before"])
await verify(api.ResponsesAPI(lines([before])), nil, order: ["before"])
await verify(api.ResponsesAPI(lines(["[DONE]"])), nil)
await verify(api.ResponsesAPI(lines([before, added, done, "[DONE]"])), nil, order: ["before"])
await verify(api.ResponsesAPI(lines([before, #"{"type":"response.refusal.done"}"#, "[DONE]"])), .refusal)
let finalB = #"{"type":"response.completed","response":{"status":"completed","output":[{"type":"function_call","id":"fc2","arguments":"{\"path\":\"example\"}"}]}}"#
let emptyDoneB = itemEvent("done", "")
for initial in ["", "{}"] {
    await verify(api.ResponsesAPI(lines([itemEvent("added", initial), emptyDoneB, finalB])),
                 .toolUse, 1, paths: ["example"])
}
await verify(api.ResponsesAPI(lines([emptyDoneB, finalB])), .toolUse, 1, paths: ["example"])
await verify(api.ResponsesAPI(lines([added, addedB, itemEvent("done","{}"), done, completed])),
             .toolUse, 2, ids: ["a|fc", "b|fc2"])
await verify(api.ResponsesAPI(lines([before, added, done, after, success])), .toolUse, 1,
             order: ["before", "tool", "after"])
for arg in badArguments {
    await verify(api.ResponsesAPI(lines([added, done, addedB, itemEvent("done", arg), completed])), nil, fails: true)
}
await verify(api.ResponsesAPI(lines([added, done, "{", completed])), nil, fails: true)
let unmatched = #"{"type":"response.function_call_arguments.delta","delta":"{"}"#
await verify(api.ResponsesAPI(lines([added, addedB, unmatched, completed])), nil, fails: true)
let brokenDelta = #"{"type":"response.function_call_arguments.delta","item_id":"fc2","delta":"{"}"#
await verify(api.ResponsesAPI(lines([added, done, addedB, brokenDelta, completed])), nil, fails: true)
let initialB = itemEvent("added", #"{"path":"example"}"#)
let argsDoneB = #"{"type":"response.function_call_arguments.done","item_id":"fc2","arguments":"{}"}"#
for prefix in [[initialB], [addedB, argsDoneB]] {
    for tail in [[completed], [emptyDoneB, completed]] {
        await verify(api.ResponsesAPI(lines([added, done] + prefix + [brokenDelta] + tail)), nil, fails: true)
    }
}
let fullDelta = #"{"type":"response.function_call_arguments.delta","item_id":"fc2","delta":"{\"path\":\"example\"}"}"#
await verify(api.ResponsesAPI(lines([itemEvent("added","{}"), fullDelta, emptyDoneB, completed])),
             .toolUse, 1, paths: ["example"])
await verify(api.ResponsesAPI(lines([initialB, completed])), .toolUse, 1, paths: ["example"])
for arg in ["{}", ""] {
    await verify(api.ResponsesAPI(lines([addedB, itemEvent("done", arg), completed])), .toolUse, 1)
}

func gemini(_ reasons: [String], call: Bool = true, extra: Any? = nil, mixed: Bool = false) -> Events {
    let stream = AsyncThrowingStream<GeminiStreamEvent, Error> { c in
        func chunk(_ json: [String: Any]) { for event in Gemini.parseStreamChunk(json) { c.yield(event) } }
        if mixed { chunk(["candidates": [["content": ["parts": [["text":"before"]]]]]]) }
        if call {
            let part: [String: Any] = ["functionCall": ["name": "write", "args": ["path": "example"]]]
            chunk(["candidates": [["content": ["parts": [part]]]]])
        }
        if let extra {
            let part: [String: Any] = ["functionCall": ["name":"write", "args":extra]]
            chunk(["candidates": [["content": ["parts": [part]]]]])
        }
        if mixed { chunk(["candidates": [["content": ["parts": [["text":"after"]]]]]]) }
        for reason in reasons { chunk(["candidates": [["finishReason": reason]]]) }
        chunk(["usageMetadata": ["promptTokenCount": 5]])
        c.finish()
    }
    return Gemini.agentStream(stream) { .providerError(message: String(describing: $0)) }
}
do {
    _ = try Gemini.streamPayload("data: {")
    fatalError("malformed Gemini frame was silently skipped")
} catch {}
// Gemini and Antigravity use this same wire decoder. Exercise it before
// the permissive Foundation parser can discard a trailing comma.
func geminiWire(_ args: String) -> Events {
    let stream = AsyncThrowingStream<GeminiStreamEvent, Error> { c in
        do {
            for value in ["{}", args] {
                let frame = #"data: {"candidates":[{"content":{"parts":[{"functionCall":{"name":"write","args":\#(value)}}]}}]}"#
                for event in Gemini.parseStreamChunk(try Gemini.streamPayload(frame)!) { c.yield(event) }
            }
            c.yield(.finishReason("STOP"))
            c.finish()
        } catch { c.finish(throwing: error) }
    }
    return Gemini.agentStream(stream) { .providerError(message: String(describing: $0)) }
}
for value in [#"{"path":"bad",}"#, #"{"path":"example","nested":[0, ]}"#] {
    await verify(geminiWire(value), nil, fails: true)
}
await verify(geminiWire(#"{"path":"example","note":"quoted \",} and ,]"}"#), .toolUse, 2)
let compact = try Gemini.streamPayload(#"data:{"candidates":[{"finishReason":"STOP"}]}"#)
precondition(compact != nil)
await verify(gemini([]), nil)
await verify(gemini([], call: false), nil)
await verify(gemini(["STOP"], call: false), .endTurn)
await verify(gemini(["STOP"]), .toolUse, 1)
await verify(gemini(["SAFETY", "STOP"]), .refusal)
await verify(gemini(["RECITATION"]), .refusal)
await verify(gemini(["MAX_TOKENS"]), .maxTokens)
await verify(gemini(["OTHER"]), nil, fails: true)

await verify(gemini(["STOP"], mixed: true), .toolUse, 1, order: ["before", "tool", "after"])
await verify(gemini(["STOP"], extra: [String: Any]()), .toolUse, 2)
for arg: Any in [NSNull(), [1], "{}", 42] as [Any] {
    await verify(gemini(["STOP"], extra: arg), nil, fails: true)
}

// Providers like Anthropic can emit completed entries before the final stop.
for ids in [["a"], ["a", "b", "c"]] {
    var result = StreamResult(toolEntries: ids.map { .init(id: $0, name: "write", args: [:]) })
    for reason: AgentStopReason? in [nil, .maxTokens, .refusal, .endTurn, .toolUse] {
        result.stopReason = reason
        Loop.check(result, ids.map { Block($0) }, reason == .toolUse ? ids.count : 0)
    }
    result.toolEntries[0].recoveryInput = .init(accumulated: "{")
    Loop.check(result, ids.map { Block($0) }, 0)
    result.toolEntries[0].recoveryInput = nil
    result.isStreamInterrupted = true
    Loop.check(result, ids.map { Block($0) }, 0)
}
print("StreamToolGate PASS: provider SSE, EOF, refusal, truncation, single and batch dispatch, history and previews")
'''


class StreamToolGateTests(unittest.TestCase):
    def test_only_confirmed_entries_reach_history_and_dispatch(self):
        self.assertLess(loop.index("let confirmed = Self.confirmedToolEntries"),
                        loop.index("assistantParts.append(.toolUse"))
        self.assertLess(loop.index("assistantParts.append(.toolUse"),
                        loop.index("guard !toolEntries.isEmpty else {"))
        self.assertLess(loop.index("guard !toolEntries.isEmpty else {"),
                        loop.index("await self.executeSingleToolUse("))
        self.assertIn("for (idx, tu) in toolEntries.enumerated()", loop)
        self.assertNotIn("continuation.yield(.done)", src(GEMINI))
        self.assertIn("GeminiProvider.streamPayload(line)", src("Providers/Antigravity/AntigravityProvider.swift"))
        self.assertIn("GeminiAgentProvider.agentStream(", src("Providers/Antigravity/AntigravityAgentProvider.swift"))
        self.assertIn("result.resetText()", section(sse, "case .toolUse(let rawTuId,", "// Step 2: Append"))
        self.assertNotIn("result.resetText()", section(sse, "case .toolCallComplete(let rawId,", "case .thinkingDelta:"))

    def test_provider_streams_history_and_execution_gate(self):
        with tempfile.TemporaryDirectory() as tmp:
            main = Path(tmp) / "main.swift"
            main.write_text(code, encoding="utf-8")
            subprocess.run(["swift", str(main)], check=True, timeout=100)


if __name__ == "__main__":
    unittest.main()
