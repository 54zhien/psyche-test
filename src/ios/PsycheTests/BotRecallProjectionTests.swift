import XCTest
@testable import Psyche

final class BotRecallProjectionTests: XCTestCase {
    @MainActor
    func testRecallUsesActualToolIdentityAndOnlyFinishedResults() {
        func block(_ id: String, _ name: String, status: ToolBlockStatus = .success) -> AssistantBlock {
            let block = AssistantBlock(kind: .shellTool(command: name), content: "result \(id)",
                                       toolStatus: status, toolUseId: id)
            block.originalToolName = name
            block.toolInputArgs = "arguments \(id)"
            return block
        }
        let messages = [
            ChatMessage(role: .user, content: "ignored"),
            ChatMessage(role: .assistant, content: "", blocks: [
                block("a", "custom_tool"), block("b", BotRecallTool.name),
                block("c", "shell_execute", status: .running),
                block("d", "shell_execute", status: .streaming(bytes: 10)),
                block("e", "file_read", status: .failed(message: "failed")),
                block("", "missing_id"),
            ]),
        ]
        let records = AIChatViewModel.recallRecords(from: messages)
        XCTAssertEqual(records.map(\.callId), ["a", "e"])
        XCTAssertEqual(records.map(\.toolName), ["custom_tool", "file_read"])
        XCTAssertEqual(records.map(\.arguments), ["arguments a", "arguments e"])
        XCTAssertEqual(records.map(\.text), ["result a", "result e"])
        XCTAssertFalse(BotRecallTool.recall(records: records, callId: nil, words: "result").contains("result b"))
    }

    @MainActor
    func testDuplicateIdsKeepTheirOwnArgumentsAndLegacyCardsStillWork() {
        let first = AssistantBlock(kind: .shellTool(command: "ls"), content: "first",
                                   toolStatus: .success, toolUseId: "same")
        first.toolInputArgs = "alpha"
        let second = AssistantBlock(kind: .fileWriteTool(path: "a"), content: "second",
                                    toolStatus: .success, toolUseId: "same")
        second.toolInputArgs = "beta"
        let messages = [ChatMessage(role: .assistant, content: "", blocks: [first, second])]
        let records = AIChatViewModel.recallRecords(from: messages)
        XCTAssertEqual(records.map(\.toolName), ["shell_execute", "file_write"])
        XCTAssertEqual(BotRecallTool.recall(records: records, callId: nil, words: "alpha"),
                       "Result of shell_execute (call_id \"same\"):\nfirst")
    }
}
