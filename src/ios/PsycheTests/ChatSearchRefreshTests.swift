import Combine
import XCTest
@testable import Psyche

final class ChatSearchRefreshTests: XCTestCase {
    @MainActor
    func testSameLengthReplyReplacesCachedMarkdown() throws {
        let block = AssistantBlock(kind: .text, content: "**甲甲**")
        let messages = [ChatMessage(role: .assistant, content: "", blocks: [block])]
        let before = ChatSearchUnitBuilder.contentSignature(messages: messages)
        let first = try XCTUnwrap(ChatSearchUnitBuilder.resolve(
            ChatSearchUnitBuilder.snapshot(messages: messages), cache: [:], isCancelled: { false }))
        XCTAssertEqual(first.units.map(\.text), ["甲甲"])

        block.setReplyText("**乙乙**", parsed: nil)
        XCTAssertNotEqual(before, ChatSearchUnitBuilder.contentSignature(messages: messages))
        let second = try XCTUnwrap(ChatSearchUnitBuilder.resolve(
            ChatSearchUnitBuilder.snapshot(messages: messages), cache: first.cache, isCancelled: { false }))
        XCTAssertEqual(second.units.map(\.text), ["乙乙"])
        XCTAssertEqual(first.units.map(\.text), ["甲甲"], "an in-flight snapshot stays immutable")
        XCTAssertTrue(ChatSearchEngine.search(units: second.units, query: "甲")?.matches.isEmpty == true)
        XCTAssertEqual(ChatSearchEngine.search(units: second.units, query: "乙")?.matches.count, 2)
        let empty = try XCTUnwrap(ChatSearchUnitBuilder.resolve([], cache: second.cache, isCancelled: { false }))
        XCTAssertTrue(empty.cache.isEmpty)
    }

    @MainActor
    func testRefreshTracksVisibleReplacementsAndIgnoresHiddenText() {
        let message = ChatMessage(role: .user, content: "ABC")
        message.attachments = [AttachmentMeta(path: "/tmp/logo.txt", size: 12, modified: Date())]
        let hidden = AssistantBlock(kind: .thinking, content: "private")
        let reply = ChatMessage(role: .assistant, content: "", blocks: [hidden])
        reply.error = "timeout A"
        let messages = [message, reply]
        func signature() -> Int { ChatSearchUnitBuilder.contentSignature(messages: messages) }
        let before = signature()
        hidden.content += " more"
        XCTAssertEqual(before, signature())
        message.content = "XYZ"
        let replaced = signature()
        XCTAssertNotEqual(before, replaced)
        reply.error = "timeout B"
        let errorChanged = signature()
        XCTAssertNotEqual(replaced, errorChanged)
        message.attachments[0].displayName = "memo.txt"
        XCTAssertNotEqual(errorChanged, signature())
    }

    @MainActor
    func testStreamRefreshKeepsSelectionAndClosesWithoutLatePublication() async throws {
        let vm = AIChatViewModel()
        let block = AssistantBlock(kind: .text, content: "甲甲")
        vm.messages = [ChatMessage(role: .assistant, content: "", blocks: [block])]
        let search = vm.chatSearch
        var navigations = 0
        search.onNavigate = { _ in navigations += 1 }
        let first = expectation(description: "initial query")
        let changed = expectation(description: "streamed edit")
        let observation = search.$matchCount.removeDuplicates().sink { count in
            if count == 2 { first.fulfill() }
            if count == 1 { changed.fulfill() }
        }
        defer { observation.cancel(); search.deactivate() }
        search.activate(prefill: "甲")
        await fulfillment(of: [first], timeout: 5)
        XCTAssertEqual(search.currentIndex, 1)
        block.setReplyText("甲乙", parsed: nil)
        vm.objectWillChange.send()
        await fulfillment(of: [changed], timeout: 5)
        XCTAssertEqual(search.currentIndex, 0)
        XCTAssertEqual(navigations, 1, "streamed edits do not scroll the conversation")
        search.query = "乙"
        search.deactivate()
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertFalse(search.isActive)
        XCTAssertFalse(search.isSearching)
        XCTAssertEqual(search.matchCount, 0)
        XCTAssertEqual(navigations, 1)
    }
}
