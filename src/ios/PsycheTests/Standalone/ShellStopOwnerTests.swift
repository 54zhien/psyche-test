#!/usr/bin/env swift
// [T-shell-stop-owner] Stopping one agent must kill only the shell commands it
// issued. Parent and sub agents share a workspace key (`fsSessionId`), and the
// stop swept every pid under that key. Field-reproduced on iPhone 11
// (2026-09-26): stopping sub agent B1 signalled 2 pids — B1's and sibling B2's
// `sleep 90` (exit 15 after 19.7 s); B2 then reported "done" on a task it
// never finished, and the parent relayed it as completed.
//
// Run: swift ShellStopOwnerTests.swift
import Foundation

var failures = 0
func check(_ label: String, _ cond: Bool) {
    print(cond ? "  ✅ \(label)" : "  ❌ \(label) — expected true, got false")
    if !cond { failures += 1 }
}
func source(_ rel: String) -> String {
    let here = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOf: here.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}

let coord = source("Agent/ISH/ISHExecutionCoordinator.swift")
let lifecycle = source("Agent/ISH/ISHShellLifecycle.swift")
let cmd = source("Agent/Chat/AIChatViewModel+ISHCommand.swift")
let bg = source("Agent/Chat/AIChatViewModel+BackgroundTask.swift")

func runOwnerChecks() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let test = lifecycle + #"""


    let registry = ISHShellRegistry()
    let early = registry.reserve(sessionId: "P", ownerId: "C")
    precondition(registry.hasRunning(sessionId: "P", ownerId: "C"))
    registry.targets(sessionId: "P", ownerId: "C").forEach { $0.stop() }
    precondition(!early.arm(timeout: 90, abandon: { precondition(early.claim(cancelled: true)) }) {})
    precondition(early.publish(pid: 51) == .cancelled)
    let pending = registry.command(sessionId: "P", ownerId: "C")
    precondition(pending.arm(timeout: 90, abandon: { precondition(pending.claim(cancelled: true)) }) {})
    registry.targets(sessionId: "P", ownerId: "C").forEach { $0.stop() }
    precondition(pending.publish(pid: 52) == .cancelled && !pending.claim())
    let timed = registry.command(sessionId: "P", ownerId: "C")
    let done = DispatchSemaphore(value: 0)
    timed.arm(timeout: 0.01, abandon: { fatalError() }) {
        precondition(timed.claim(cancelled: true))
        done.signal()
    }
    precondition(done.wait(timeout: .now() + 3) == .success)
    precondition(timed.publish(pid: 53) == .cancelled)
    let late = registry.command(sessionId: "P", ownerId: "C")
    var signals = 0
    late.arm(timeout: 90, abandon: { fatalError() }, stop: { signals += 1 }) {}
    let captured = registry.targets(sessionId: "P", ownerId: "C")
    precondition(late.publish(pid: 54) == .running)
    captured.forEach { $0.stop() }
    precondition(signals == 1 && late.claim())
    captured.forEach { $0.stop() }
    precondition(signals == 1)
    let instant = registry.command(sessionId: "P", ownerId: "C")
    instant.arm(timeout: 90, abandon: { fatalError() }) {}
    precondition(instant.claim() && instant.publish(pid: 55) == .finished)
    let owners: [(String, String?, Int32)] = [
        ("P", "P", 40), ("P", "B1", 49), ("P", "B2", 52), ("P", nil, 60), ("Q", nil, 70)
    ]
    let commands = owners.map { key, owner, pid in
        let command = registry.command(sessionId: key, ownerId: owner)
        precondition(command.arm(pid: pid, timeout: 60, abandon: {}) { fatalError("unexpected timeout") })
        return command
    }
    func targets(_ owner: String?) -> [Int32] {
        registry.targets(sessionId: "P", ownerId: owner).map(\.pid).sorted()
    }
    precondition(targets(nil) == [40, 49, 52, 60])
    precondition(targets("B1") == [49])
    precondition(targets("B2") == [52])
    precondition(targets("P") == [40, 60])
    precondition(!targets("P").contains(70))
    precondition(commands[1].claim())
    precondition(targets("B1").isEmpty)
    precondition(targets("B2") == [52])
    commands.forEach { _ = $0.claim() }
    precondition(registry.targets(sessionId: nil, ownerId: nil).isEmpty)
    """#
    let url = dir.appendingPathComponent("main.swift")
    try test.write(to: url, atomically: true, encoding: .utf8)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["swift", url.path]
    try process.run()
    process.waitUntilExit()
    check("production registry isolates parent, sibling, MCP and other workspace commands",
          process.terminationStatus == 0)
}
try runOwnerChecks()

check("the coordinator registers and stops with the same owner filter",
      coord.contains("Self.commands.command(sessionId: sessionId, ownerId: ownerId)")
      && coord.contains("let pending = commands.targets(sessionId: sessionId, ownerId: ownerId)")
      && coord.contains("signal(pending)"))
check("shell_execute files commands under the shared workspace but owned by this session",
      cmd.contains("ownerId: sessionId,"))
check("the user Stop passes its own session as owner",
      bg.contains("ISHExecutionCoordinator.stopAllNonisolated(sessionId: sid, ownerId: sessionId)"))

print(failures == 0 ? "\n✅ ALL PASSED" : "\n❌ \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
