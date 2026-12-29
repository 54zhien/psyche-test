// Built by bench_ish_bot.py with the shipping Swift implementations.
import Foundation

// Capture the Swift callbacks installed by PsycheFsRouter, without booting iSH.
final class ISHKernel {
    static let shared = ISHKernel()
    var forward: ((String, UInt64) -> String?)!
    var reverse: ((String) -> String?)!
    func installPathTranslateHandler(_ body: @escaping (String, UInt64) -> String?) { forward = body }
    func installPathReverseHandler(_ body: @escaping (String) -> String?) { reverse = body }
}

@main
enum ISHBotBench {
    // Warm up each case once. Compare the bytes and produce a stable output
    // fingerprint outside the timed interval so A/B runs can check equivalence.
    @discardableResult
    static func measure(_ name: String, _ size: String, _ run: () -> String) -> String {
        let warm = run()
        let start = DispatchTime.now().uptimeNanoseconds
        let result = run()
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        precondition(result.utf8.elementsEqual(warm.utf8), name)
        let signature = result.utf8.reduce(UInt64(14695981039346656037)) {
            ($0 ^ UInt64($1)) &* 1099511628211
        }
        print(name, size, String(signature, radix: 16), elapsed)
        return result
    }

    static func routing() {
        let router = PsycheFsRouter.shared
        router.installHook()
        let kernel = ISHKernel.shared
        let bot = router.context(for: "bot-session", botId: "fixture-bot", isPrivate: true)
        let legacy = router.context(for: "legacy")
        let sessions = AIChatViewModel.psychePersistentBase.path
        let bots = BotDirectoryLayout.botsRootURL.path
        let routes = [
            (bot, "workspace", "\(bots)/fixture-bot/workspace"),
            (bot, "memory", "\(bots)/fixture-bot/memory"),
            (bot, "shared", "\(bots)/fixture-bot/private_shared"),
            (bot, "attachments", "\(sessions)/bot-session/attachments"),
            (legacy, "offloads", "\(sessions)/legacy/offloads"),
            (legacy, "workspace", "\(sessions)/legacy/workspace"),
            (legacy, "browser", "\(sessions)/legacy/browser"),
            (legacy, "attachments", "\(sessions)/legacy/attachments")
        ]
        var paths: [(UInt64, String, String)] = []
        for i in 0..<1250 {
            let suffix = "/src/目录-\(i)/file-\(i).swift"
            for (context, bucket, root) in routes {
                let guest = "/var/psyche/\(bucket)" + suffix
                let host = root + suffix
                precondition(kernel.forward(guest, context) == host)
                let resolved = i.isMultiple(of: 2) ? "/private" + host : host
                precondition(kernel.reverse(resolved) == guest)
                paths.append((context, guest, resolved))
            }
        }
        precondition(kernel.forward("/var/psyche/workspace-other", bot) == nil)
        precondition(kernel.forward("/var/psyche/shared/doc", legacy) == nil)
        precondition(kernel.forward("/var/psyche/memory/doc", 0) == nil)
        precondition(kernel.reverse("\(bots)/unknown/workspace/doc") == nil)
        precondition(kernel.reverse("\(sessions)/unknown/workspace/doc") == nil)
        // Prefix collisions, APFS aliases, rebinding and Unicode path
        // components must work identically outside the timing loop.
        let unicode = "cafe\u{301}-文档"
        let context = router.context(for: unicode)
        let guest = "/var/psyche/workspace/"
        let root = "\(sessions)/\(unicode)/workspace"
        precondition(kernel.forward(guest, context) == root + "/")
        precondition(kernel.reverse(root) == "/var/psyche/workspace")
        precondition(kernel.reverse("/private" + root + "/报告/🧑🏽‍💻") == guest + "报告/🧑🏽‍💻")
        precondition(kernel.reverse("\(sessions)2/\(unicode)/workspace/doc") == nil)
        precondition(kernel.reverse(root + "-other/doc") == nil)
        precondition(kernel.reverse("\(sessions)/\(unicode)/memory") == nil)
        precondition(kernel.reverse("\(bots)/fixture-bot/attachments") == nil)
        precondition(kernel.forward("/var/psyche/shared", context) == nil)
        router.registerBotBinding(sessionId: unicode, botId: "second", isPrivate: true)
        precondition(kernel.forward("/var/psyche/shared", context) == "\(bots)/second/private_shared")
        router.registerBotBinding(sessionId: unicode, botId: "second", isPrivate: false)
        precondition(kernel.forward("/var/psyche/shared", context) == nil)
        precondition(kernel.forward(guest, context) == "\(bots)/second/workspace/")
        router.registerBotBinding(sessionId: unicode, botId: nil, isPrivate: false)
        precondition(kernel.forward(guest, context) == root + "/")
        measure("fs.forward", "\(paths.count)paths") {
            String(paths.reduce(0) { $0 + kernel.forward($1.1, $1.0)!.utf8.count })
        }
        measure("fs.reverse", "\(paths.count)paths") {
            String(paths.reduce(0) { $0 + kernel.reverse($1.2)!.utf8.count })
        }
    }

    static func shell() {
        // Like ShellTimeoutPartialTailTests, include a late error after a noisy build.
        let error = "error: linker command failed — undefined symbol _foo"
        let lines = (0..<6000).map { "compiling unit \($0) ........................................" }
        let short = lines.prefix(32).joined(separator: "\n")
        let unchanged = measure("shell.short", "\(short.utf8.count)B") {
            AIChatViewModel.finish(.init(output: short, exitCode: 0)).output
        }
        precondition(unchanged == short)
        var previous: String?
        for progress in [false, true] {
            let raw = lines.map { line in
                progress ? "starting\r\u{1b}[1;32m\(line)\u{1b}[0m" : line
            }.joined(separator: "\n") + "\n" + error
            let result = measure(progress ? "shell.progress" : "shell.plain", "\(raw.utf8.count)B") {
                AIChatViewModel.finish(.init(output: raw, exitCode: 1)).output
            }
            precondition(result.hasPrefix("compiling unit 0 ") && result.contains(error))
            precondition(result.contains("(6001 lines total)") && !result.contains("\u{1b}"))
            if let previous { precondition(result.utf8.elementsEqual(previous.utf8)) }
            previous = result
        }
    }

    static func terminal() {
        for payload in ["Compiling source files 042", "正在编译源文件 042✅"] {
            let row = "\u{1b}[1;32m" + payload + "\u{1b}[0m\r\n"
            let data = Data(String(repeating: row, count: 10_000).utf8)
            let chunks = stride(from: 0, to: data.count, by: 4096).map {
                data[$0..<min($0 + 4096, data.count)]
            }
            let name = payload.first == "C" ? "tty.ascii" : "tty.utf8"
            let counts = measure(name, "\(data.count)B") {
                let parser = ANSIParser()
                var printed = 0, controls = 0, csi = 0
                for chunk in chunks {
                    parser.feed(chunk) { action in
                        switch action {
                        case .printable: printed += 1
                        case .controlChar: controls += 1
                        case .csiDispatch: csi += 1
                        default: preconditionFailure("Unexpected terminal action")
                        }
                    }
                }
                return "\(printed) \(controls) \(csi)"
            }
            precondition(counts == "\(payload.count * 10_000) 20000 20000")
        }
    }

    static func recall() {
        var messages: [BotRecallMessage] = []
        for i in 0..<96 {
            let id = "call_\(i)"
            let call = BotRecallToolCall(id: id, name: "shell_execute", arguments: #"{"command":"build"}"#)
            messages.append(.assistant(toolCalls: [call]))
            let log = String(repeating: "Unit \(i) compiled successfully. 编译完成，继续下一项。\n", count: 70)
            messages.append(.tool(callId: id, name: call.name, content: log))
        }
        messages.append(.tool(callId: "self", name: BotRecallTool.name, content: "unit missing_symbol"))
        let size = messages.reduce(0) { $0 + $1.content.utf8.count }
        for hit in [true, false] {
            let query = hit ? "UNIT 编译完成" : "unit missing_symbol"
            let result = measure(hit ? "recall.hit" : "recall.miss", "\(size)B") {
                BotRecallTool.recall(messages: messages, arguments: ["words": query])
            }
            if hit {
                precondition(result.hasPrefix("Result of shell_execute (call_id \"call_95\")"))
                precondition(result.contains("\"call_93\"") && !result.contains("\"call_92\""))
            } else {
                precondition(result == "No earlier result in this conversation contains all of: unit missing_symbol.")
            }
        }
        for (name, query) in [("recall.plainMiss", "missingterm"), ("recall.cjkMiss", "缺失的依赖")] {
            let result = measure(name, "\(size)B") {
                BotRecallTool.recall(messages: messages, arguments: ["words": query])
            }
            precondition(result == "No earlier result in this conversation contains all of: \(query).")
        }
        let long = String(repeating: "Unit compiled. 编译成功✅\n", count: 100_000)
        let saved: [BotRecallMessage] = [.tool(callId: "long", name: "shell_execute", content: long)]
        let lookup = measure("recall.byId", "\(long.utf8.count)B") {
            BotRecallTool.recall(messages: saved, callId: "long")
        }
        precondition(lookup.hasSuffix(BotRecallTool.cutSuffix))
        precondition(lookup.utf16.count == BotRecallTool.maxCharacters + BotRecallTool.cutSuffix.utf16.count)
    }

    static func room() {
        // Same-length names are common in numbered teams. A miss or a hit
        // late in the roster should not fold the same prefix for every Bot.
        let team = (0..<64).map { BotRosterMember(id: String($0), name: String(format: "Worker %02d", $0)) }
        let order = (0..<80).map { 63 - $0 % team.count }
        let tags = order.map { "@\(team[$0].name)" }.joined(separator: " ")
        let targets = measure("room.mentions", "\(team.count)members-\(order.count)tags") {
            BotMentionBoundary.matches(in: tags, members: team)
                .flatMap(\.members).map(\.id).joined(separator: ",")
        }
        precondition(targets == order.map(String.init).joined(separator: ","))

        let members = ["Ada", "Quill", "Reviewer", "Lin"].map { BotRosterMember(id: $0, name: $0) }
        // The same request, with and without a pasted build log. No direct
        // mention or broadcast, so the previous addressee should answer alone.
        let previous = [BotRoomHistoryEntry(isUser: true, isText: true, text: "@Quill 检查构建。")]
        let request = "能帮我分析一下构建日志吗？"
        let log = (0..<160).map { "Source/File\($0).swift:42: warning: unused variable in build target" }
        for text in [request, request + "\n" + log.joined(separator: "\n")] {
            let result = measure(text == request ? "room.short" : "room.log", "\(text.utf8.count)B") {
                BotRoomEngine.selectResponders(messageText: text, members: members, heldIds: [],
                                               defaultResponder: .auto(fallbackBotId: nil), history: previous)
                    .map(\.id).joined(separator: ",")
            }
            precondition(result == "Quill")
        }
        let history = (0..<40).map { i in
            let name = i.isMultiple(of: 5) ? "User" : members[i % members.count].name
            let body = String(repeating: "Build \(i) passed. 已检查变更，下一步复核日志。\n", count: 24)
            return BotRoomTranscriptMessage(senderId: name, senderName: name, isBot: name != "User",
                                            text: body + "[From @Example]", timestamp: Double(i))
        }
        let trigger = BotRoomTranscriptMessage(senderId: "user", senderName: "User", isBot: false,
                                               text: "@Ada 汇总结果。", timestamp: 41)
        let size = history.reduce(0) { $0 + $1.text.utf8.count }
        let result = measure("room.prompt", "\(size)B") {
            BotRoomEngine.formatRoomTurnPrompt(roomName: "Build", roomTopic: "Review",
                                               selfBot: members[0], members: members, outsidePeers: [],
                                               recentMessages: history, triggeringMessage: trigger)
        }
        precondition(result.contains("(From @Example]") && !result.contains("[From @Example]"))
        precondition(result.contains(trigger.text) && result.contains("Build 39 passed."))
    }

    static func main() {
        routing()
        shell()
        terminal()
        recall()
        room()
    }
}
