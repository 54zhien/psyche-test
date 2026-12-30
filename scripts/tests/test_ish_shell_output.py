"""Exercise the iSH terminal queue and the post-exit Swift output path."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from bench_ish_bot import adapters
from test_chat_review import ROOT, src


class ShellOutputTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("clang") or shutil.which("cc"), "C compiler required")
    def test_terminal_output_handoff(self):
        with tempfile.TemporaryDirectory() as directory:
            binary = Path(directory) / "terminal"
            subprocess.run([shutil.which("clang") or "cc", "-std=c11", "-O2", "-pthread", "-Wall", "-Werror",
                            "-I", ROOT / "src/ios/iSH", ROOT / "scripts/ios-unit-tests/ISHTerminalOutputTests.c",
                            "-o", binary], check=True, timeout=60)
            subprocess.run([binary], check=True, timeout=45)

    def test_shell_snapshots_resolve_the_calling_workspace(self):
        router = src("Agent/ISH/PsycheFsRouter.swift")
        fixture = src("Agent/Chat/PsycheURLScope.swift") + adapters()
        fixture += """
enum ISHKernel {
    static let shared = ISHKernelProxy()
    struct ISHKernelProxy {
        func installPathTranslateHandler(_ handler: @escaping (String, UInt64) -> String?) {}
        func installPathReverseHandler(_ handler: @escaping (String) -> String?) {}
    }
}
""" + router + """
let router = PsycheFsRouter.shared
let session = router.snapshotRoots(for: "chatA")
precondition(session.count == 4)
precondition(session["/var/psyche/workspace"]!.path.hasSuffix("/chatA/workspace"))
router.registerBotBinding(sessionId: "chatA", botId: "private1", isPrivate: true)
let roots = router.snapshotRoots(for: "chatA")
precondition(roots.count == 6)
for (guest, host) in roots {
    precondition(router.hostURL(forGuest: guest, sid: "chatA")?.path == host.path)
}
precondition(roots["/var/psyche/shared"]!.path.hasSuffix("/private1/private_shared"))
precondition(roots["/var/psyche/attachments"]!.path.hasSuffix("/chatA/attachments"))
precondition(router.snapshotRoots(for: "chatB")["/var/psyche/workspace"]!.path.hasSuffix("/chatB/workspace"))
router.registerBotBinding(sessionId: "chatA", botId: "public1", isPrivate: false)
precondition(router.snapshotRoots(for: "chatA")["/var/psyche/shared"] == nil)
precondition(roots["/var/psyche/workspace"]!.path.hasSuffix("/private1/workspace"))
"""
        subprocess.run(["swift", "-"], input=fixture, text=True, check=True, timeout=60)

    def test_prelaunch_registry_and_late_pid(self):
        subprocess.run(["swift", ROOT / "src/ios/PsycheTests/Standalone/ShellStopOwnerTests.swift"],
                       check=True, timeout=60)

    def test_folding_and_truncation(self):
        checks = r'''
func check(_ raw: String, _ expected: String, exitCode: Int = 0, line: Int = #line) {
    let result = AIChatViewModel.finish(.init(output: raw, exitCode: exitCode))
    precondition(result.exitCode == exitCode, "exit code at line \(line)")
    precondition(result.output.utf8.elementsEqual(expected.utf8), "output at line \(line)")
}

check("", "")
check("a\n\n\nb", "a\n\n\nb")
check("\r\r", "")
check("\n\nold\r编译\r\r", "\n编译")
check("wait\r编译\npart\r完成\n", "编译\n完成\n", exitCode: 119)
check("old\rnew\r\r", "new")
check("old\r \r", " ")
check("a\rb\n\n\nc\n\n", "b\n\nc\n")
check("\n\r", "")
check("x\r\u{1B}[31m\u{1B}[0m\n\nend", "\n\nend")
check("x\r\u{1B}]title\u{07}ok\u{1B}", "ok\u{1B}")
check("ok\u{1B}\u{1B}!", "ok!")

// Foundation's contains and components can disagree on CRLF and combining marks.
func folded(_ raw: String) -> String {
    guard raw.contains("\r") else { return raw }
    var lines: [String] = []
    for chunk in raw.components(separatedBy: "\n") {
        let last = chunk.contains("\r")
            ? chunk.components(separatedBy: "\r").last { !$0.isEmpty } ?? "" : chunk
        if !last.isEmpty || lines.last != "" { lines.append(last) }
    }
    return lines.joined(separator: "\n")
}
for raw in ["A\r\nB", "a\r\n\n\nb\rc", "\n\r\n\r\n", "old\rnew\r\nend",
            "\r\r\n\n\r", "\n\nold\r编译\r\r\n", "a\r\u{301}b", "a\rb\nc\r\u{301}d"] {
    check(raw, folded(raw))
}

let head = String(repeating: "e\u{301}", count: 7500)
let tail = String(repeating: "👨‍👩‍👦", count: 7499) + "错"
check(head + tail.dropLast(), head + tail.dropLast())
check(head + tail, head + tail)
check("old\r" + head + "\u{1B}[0m" + tail, head + tail)
let mixed = head + "\r\n\n\nx\r\n" + tail
for (raw, clean) in [(head + "x" + tail, head + "x" + tail),
                     (head + "\n\u{1B}]hidden\nline\u{07}" + tail, head + "\n" + tail),
                     (mixed, folded(mixed))] {
    let lines = clean.components(separatedBy: "\n").count
    check(raw, head + "\n\n...\n\n" + tail
          + "\n\n[OUTPUT TRUNCATED] Showing first & last 7500 of \(clean.count) chars (\(lines) lines total)."
          + "\nUse file_read tool to read specific sections.", exitCode: -1)
}
'''
        fixture = src("Agent/Chat/PsycheURLScope.swift") + adapters()
        subprocess.run(["swift", "-"], input=fixture + checks, text=True, check=True, timeout=60)


if __name__ == "__main__":
    unittest.main()
