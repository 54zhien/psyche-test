// Run with swift MoveToSessionPerfTests.swift. Exercise the real picker
// state and first-frame seed without linking SwiftUI or iSH. The SQLite
// queries and the limited/full cache interaction run in ChatSearchTests.
import Foundation

let ios = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
func section(_ path: String, from: String, until: String) throws -> String {
    let source = try String(contentsOf: ios.appendingPathComponent(path), encoding: .utf8)
    guard let first = source.range(of: from),
          let last = source.range(of: until, range: first.upperBound..<source.endIndex) else {
        fatalError("Missing \(from) in \(path)")
    }
    return String(source[first.lowerBound..<last.lowerBound])
}

let harness = try #"""
import Foundation
enum BotRoom {
    \#(section("Agent/Bots/BotRoomModels.swift", from: "static let workerPrefix =", until: "\n"))
}
\#(section("Agent/Chat/ChatStoreModels.swift", from: "struct ChatSession:", until: "/// A user-created folder"))
enum ViewModelCache {
    \#(section("Agent/Chat/ChatLifecycleSupport.swift", from: "private(set) static var recentSessionsSeed:",
               until: "/// Drop a staged transfer"))
}
\#(section("Views/Chat/AIChatView/Sheets/MoveToSessionSheet.swift", from: "struct MoveSessionQuery:",
           until: "struct MoveToSessionSheet:"))

func session(_ id: String, parent: String? = nil, source: String? = nil) -> ChatSession {
    ChatSession(id: id, modelId: "test", createdAt: Date(), updatedAt: Date(), source: source,
                parentSessionId: parent)
}

let hidden = [session("child", parent: "parent"), session("worker", source: "room"), session("room-legacy")]
let rows = (0..<200).map { session("s\($0)") }
ViewModelCache.noteSessionsLoaded(hidden + rows)
let seed = ViewModelCache.recentSessionsSeed
precondition(seed.map(\.id) == rows.prefix(50).map(\.id))
ViewModelCache.noteSessionsLoaded([])
ViewModelCache.noteSessionsLoaded(hidden)
precondition(ViewModelCache.recentSessionsSeed == seed)

let recent = MoveSessionQuery(text: " \n\t", current: "s0", protected: ["s2"])
let initial = recent.rows(recent: hidden + seed, results: nil)
precondition(initial?.map(\.id) == (["s1"] + (3..<50).map { "s\($0)" }))
let search = MoveSessionQuery(text: " keyword ", current: "s0", protected: ["s2"])
precondition(search.text == "keyword")
precondition(search.rows(recent: seed, results: nil) == nil)
let deep = rows[120]
let results = (query: search, sessions: hidden + [rows[0], rows[2], deep])
precondition(search.rows(recent: seed, results: results)?.map(\.id) == ["s120"])
let edited = MoveSessionQuery(text: "another", current: "s0", protected: ["s2"])
let locked = MoveSessionQuery(text: "keyword", current: "s0", protected: ["s2", "s120"])
precondition(edited.rows(recent: seed, results: results) == nil)
precondition(locked.rows(recent: seed, results: results) == nil)
precondition(locked.rows(recent: seed, results: (locked, [deep]))?.isEmpty == true)
precondition(recent.rows(recent: seed, results: results) == initial)
print("Move picker seed, exclusions, deep matches, edits and lock changes passed.")
"""#

let file = FileManager.default.temporaryDirectory.appendingPathComponent("move-picker-\(UUID().uuidString).swift")
try harness.write(to: file, atomically: true, encoding: .utf8)
defer { try? FileManager.default.removeItem(at: file) }
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
process.arguments = ["swift", file.path]
try process.run()
process.waitUntilExit()
if process.terminationStatus != 0 { exit(process.terminationStatus) }
