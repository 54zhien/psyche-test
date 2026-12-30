"""Run the production Markdown helpers with Swift Foundation, without UIKit."""
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

CHAT = Path(__file__).resolve().parents[2] / "src/ios/Views/Chat"
MD = CHAT / "Markdown"


def section(source, start, end):
    begin = source.index(start)
    return source[begin:source.index(end, begin)]


def regression_fixture(code):
    """Exercise the actual retry, replay and cache decisions with small UIKit stand-ins."""
    coordinator = (MD / "Bridge/SelectableMarkdownView+Coordinator.swift").read_text(encoding="utf-8")
    view = (MD / "TextKit/SelectableMarkdownTextView.swift").read_text(encoding="utf-8")
    overlays = (MD / "TextKit/SelectableMarkdownTextView+AttachmentViews.swift").read_text(encoding="utf-8")
    renderer = (MD / "Rendering/MarkdownNSRenderer.swift").read_text(encoding="utf-8")
    reuse = section(code, "    func updateExistingView(", "private final class CodeBlockSurface")
    return r"""
final class UIApplication {
    enum State { case inactive, active }
    static let shared = UIApplication()
    var applicationState = State.inactive
}
final class Coordinator {
""" + section(coordinator, "        private var replayDeferredRender", "        private var foregroundObserver") + \
        section(coordinator, "        private func applyDeferredRenderIfNeeded()", "        deinit {") + r"""
    func activate() { applyDeferredRenderIfNeeded() }
}

typealias NSTextAttachment = Int
final class NSLayoutManager {
    var rect = CGRect(x: 0, y: 0, width: 0, height: 22)
    var retries: [NSRange] = []
    func glyphRange(forCharacterRange range: NSRange, actualCharacterRange: Int?) -> NSRange { range }
    func boundingRect(forGlyphRange range: NSRange, in container: CGRect) -> CGRect { rect }
    func invalidateGlyphs(forCharacterRange range: NSRange, changeInLength: Int, actualCharacterRange: Int?) {
        retries.append(range)
    }
    func ensureLayout(forCharacterRange range: NSRange) { precondition(retries.last == range) }
}
final class TestQueue {
    static let main = TestQueue()
    var jobs: [() -> Void] = []
    func async(_ work: @escaping () -> Void) { jobs.append(work) }
    func runOne() { precondition(jobs.count == 1); jobs.removeFirst()() }
}
final class OverlayProbe {
    var lastUAVStorageLen = 0, lastSizedStorageLen = 0
    var window: Int? = 1
    let bounds = CGRect(x: 0, y: 0, width: 370, height: 120)
    var textContainer: CGRect { bounds }
    let manager = NSLayoutManager()
    func invalidateIntrinsicContentSize() {}
    func invalidateCellSizeIfNeeded() {}
    func setNeedsLayout() {}
    func inlineAttachmentOrigin(for: Int, characterRange: NSRange, glyphRange: NSRange,
                                layoutManager: NSLayoutManager) -> CGPoint? { nil }
""" + section(view, "    enum AttachmentRecovery", "    /// Invoked when") + \
        section(overlays, "    func scheduleAttachmentRecovery()", "    func updateAttachmentViews()").replace(
            "DispatchQueue.main.async", "TestQueue.main.async") + r"""
    var installed = false
    func updateAttachmentViews() {
        let range = NSRange(location: 0, length: 1)
        installed = attachmentRect(for: 1, range: range, layoutManager: manager) != nil
        let needsRecovery = !installed
""" + section(overlays, "        if needsRecovery {", "        lastUAVWidth = self.textContainer") + r"""
    }
}

enum CodeBlockAttachment {
""" + section(code, "    static func fingerprint(", "    /// Left inset") + \
        section(code, "    static func shouldFollowStream(", "    /// Update the code text") + r"""
}
struct ScrollProbe {
    let contentSize = CGSize(width: 700, height: 1800)
    let bounds = CGRect(x: 0, y: 0, width: 320, height: 364)
    var contentOffset = CGPoint(x: 45, y: 270)
}
func offsetAfterUpdate(_ followStream: Bool) -> CGPoint {
    var scrollView = ScrollProbe()
""" + section(reuse, "        let bottomY =", "\n    }") + r"""
    return scrollView.contentOffset
}
struct Theme { let baseFontSize = 14 }
struct CachedBlock {
    let code: String
    let contentFingerprint: Int
    let language: String? = "swift"
    let theme = Theme()
    let isStreaming = false
    let quoteDepth = 0
}
func canReuse(_ cachedBlock: CachedBlock, code trimmed: String, isStreaming: Bool) -> Bool {
    let idx = 0, quoteDepth = 0, language = "swift", theme = Theme()
    let codeBlockAttachmentCache = [idx: cachedBlock]
    let contentHash = CodeBlockAttachment.fingerprint(trimmed, language: language)
""" + section(renderer, "        if let cached = codeBlockAttachmentCache[idx]", "            // Exact same content") + r"""
        return true
    }
    return false
}
"""


def fixture():
    code = (MD / "Attachments/CodeBlockAttachment.swift").read_text(encoding="utf-8")
    bridge = (MD / "Bridge/SelectableMarkdownView.swift").read_text(encoding="utf-8")
    table = (MD / "Attachments/Table/TableAttachment.swift").read_text(encoding="utf-8")
    highlighter = code[code.index("private enum PsycheSyntaxHighlighter"):]
    colors = sorted(set(re.findall(r"PsycheSyntaxColors\.(\w+)", highlighter)))
    height = code[code.index("    static func visibleHeight"):code.index("    private lazy var scrollHeight")]
    prefix = bridge[bridge.index("    private static let nsOriginalFontKey"):bridge.index("    /// Recursively collect")]
    start = table.index("    static func cellCharCounts")
    counts = table[start:table.index("\n    }", start) + 6]
    # Substitute UIKit attribute values, keeping Foundation's actual
    # NSAttributedString, NSCache and regular expressions.
    return """
import Foundation
typealias UIColor = String
typealias UIFont = NSNumber
typealias NSParagraphStyle = NSString
extension UIFont { var pointSize: CGFloat { CGFloat(doubleValue) } }
extension NSAttributedString.Key {
    static let font = Self("NSFont")
    static let foregroundColor = Self("NSColor")
    static let paragraphStyle = Self("NSParagraphStyle")
    static let attachment = Self("NSAttachment")
}
enum PsycheSyntaxColors {
""" + "\n".join(f'    static let {c} = "{c}"' for c in colors) + """
}
struct RawTableRow { let cells: [Cell] }
struct Cell {
    let value: String
    var content: Cell { self }
    var plainText: String { reads += 1; return value }
}
var reads = 0
enum Markdown {
""" + height + prefix + counts + "\n}\n" + regression_fixture(code) + highlighter + TESTS


TESTS = r'''
extension PsycheSyntaxHighlighter {
    static var budget: Int { cache.totalCostLimit }
}
precondition(PsycheSyntaxHighlighter.budget == 256 * 1024)
func height(_ text: String) -> CGFloat {
    Markdown.visibleHeight(for: text, lineHeight: 16.7, spacing: 4, verticalInset: 0, maximum: 356)
}
precondition(height("") == 17 && height(String(repeating: "文", count: 10000)) == 17)
precondition(height("\r\n") == 38 && height("\n\n") == 59)
precondition(height("a\rb\nc\u{2028}d\u{2029}e") == 101)
precondition(height(String(repeating: "a\n", count: 16)) == 353)
precondition(height(String(repeating: "a\n", count: 17)) == 356)

func highlighted(_ code: String, _ streaming: Bool) -> NSAttributedString {
    PsycheSyntaxHighlighter.highlight(code: code, language: "swift", font: 14,
                                     paragraphStyle: "clip", isStreaming: streaming)
}
let sample = "let text = \"中文🙂\""
let live = highlighted(sample, true)
let done = highlighted(sample, false)
func color(_ s: NSAttributedString) -> String { s.attribute(.foregroundColor, at: 0, effectiveRange: nil) as! String }
precondition(color(live) == "defaultText" && color(done) == "keyword")
precondition(color(highlighted(sample, true)) == "defaultText")
precondition(highlighted(sample, false) === done)
precondition(color(highlighted(String(repeating: "let 🙂 ", count: 6000), false)) == "defaultText")

// Foreground updates can beat didBecomeActive. Cancel stale work even
// when the source itself did not change, but replay new pending work once.
let coordinator = Coordinator()
var displayed = live
coordinator.deferRender { displayed = live }
coordinator.cancelDeferredRender()
displayed = done
UIApplication.shared.applicationState = .active
coordinator.activate()
precondition(displayed === done)
var replays = 0
coordinator.deferRender { replays += 1 }
UIApplication.shared.applicationState = .inactive
coordinator.activate()
precondition(replays == 0)
UIApplication.shared.applicationState = .active
coordinator.activate()
coordinator.activate()
precondition(replays == 1)

// A zero-width first glyph remains invalid even after range-local retry.
// Consecutive failures get one queued job, then only passive layout probes.
let overlay = OverlayProbe()
overlay.updateAttachmentViews()
precondition(!overlay.installed && overlay.lastUAVStorageLen == -1)
TestQueue.main.runOne()
precondition(!overlay.installed && overlay.attachmentRecovery == .waitingForLayout)
for _ in 0..<4 { precondition(overlay.retryAttachmentLayoutIfNeeded() && !overlay.installed) }
precondition(TestQueue.main.jobs.isEmpty)
precondition(overlay.manager.retries == Array(repeating: NSRange(location: 0, length: 1), count: 2))
overlay.manager.rect = overlay.bounds
precondition(overlay.retryAttachmentLayoutIfNeeded() && overlay.installed)
precondition(overlay.attachmentRecovery == .idle && !overlay.retryAttachmentLayoutIfNeeded())
precondition(overlay.manager.retries.count == 2)
let detached = OverlayProbe()
detached.updateAttachmentViews()
detached.window = nil
TestQueue.main.runOne()
precondition(!detached.retryAttachmentLayoutIfNeeded())
detached.window = 1
detached.manager.rect = detached.bounds
precondition(detached.retryAttachmentLayoutIfNeeded() && detached.installed)

// Same Swift String, same UTF-16 count, different bytes. Exercise both
// ordinary cache hits and an intentionally colliding entry in each cache.
let kelvin = "let \u{212A} = 1", ascii = "let K = 1"
precondition(kelvin == ascii && !kelvin.utf8.elementsEqual(ascii.utf8))
let kelvinBlock = highlighted(kelvin, false)
precondition(highlighted(ascii, false).string.utf8.elementsEqual(ascii.utf8))
precondition(highlighted(kelvin, false).string.utf8.elementsEqual(kelvin.utf8))
let asciiHash = CodeBlockAttachment.fingerprint(ascii, language: "swift")
extension PsycheSyntaxHighlighter {
    static func forceCollision(_ cached: NSAttributedString, hash: Int) {
        cache.setObject(cached, forKey: "\(hash):\(cached.length):swift:140" as NSString)
    }
}
PsycheSyntaxHighlighter.forceCollision(kelvinBlock, hash: asciiHash)
precondition(highlighted(ascii, false).string.utf8.elementsEqual(ascii.utf8))
let collision = CachedBlock(code: kelvin, contentFingerprint: asciiHash)
let exact = CachedBlock(code: ascii, contentFingerprint: asciiHash)
precondition(!canReuse(collision, code: ascii, isStreaming: false))
precondition(canReuse(exact, code: ascii, isStreaming: false))
precondition(!canReuse(exact, code: ascii, isStreaming: true))

let longCode = String(repeating: "let value = 42\n", count: 100)
let previous = highlighted(longCode, true)
func follows(_ streaming: Bool, _ code: String) -> Bool {
    CodeBlockAttachment.shouldFollowStream(isStreaming: streaming, previous: previous, code: code)
}
precondition(!follows(false, longCode) && !follows(true, longCode))
precondition(!follows(false, longCode + "x") && follows(true, longCode + "x"))
precondition(follows(true, String(longCode.dropLast()) + "x"))
precondition(offsetAfterUpdate(follows(false, longCode)) == CGPoint(x: 45, y: 270))
precondition(offsetAfterUpdate(follows(true, longCode)) == CGPoint(x: 45, y: 270))
precondition(offsetAfterUpdate(follows(true, longCode + "x")) == CGPoint(x: 45, y: 1436))

let old = NSMutableAttributedString(string: "甲🙂乙", attributes: [.font: 14])
let new = NSMutableAttributedString(string: "甲🙂乙尾", attributes: [.font: 14])
precondition(Markdown.appendedRange(in: new, after: old) == NSRange(location: 4, length: 1))
precondition(Markdown.appendedRange(in: old, after: old) == nil)
precondition(Markdown.appendedRange(in: NSAttributedString(string: "\u{212B}x"),
                                    after: NSAttributedString(string: "\u{00C5}")) == nil)
let middle = NSRange(location: 1, length: 2)
func equal() -> Bool { Markdown.prefixAttributesMatch(new, storage: old) }
precondition(equal())
for key in [NSAttributedString.Key.foregroundColor, .paragraphStyle, .attachment] {
    old.addAttribute(key, value: "changed", range: middle)
    precondition(!equal())
    old.removeAttribute(key, range: middle)
    new.addAttribute(key, value: "changed", range: middle)
    precondition(!equal())
    new.removeAttribute(key, range: middle)
}
old.addAttribute(.font, value: 15, range: middle)
precondition(!equal())
old.addAttribute(NSAttributedString.Key("NSOriginalFont"), value: 14, range: middle)
precondition(equal())
let sharedAttachment = NSObject()
old.addAttribute(.attachment, value: sharedAttachment, range: middle)
new.addAttribute(.attachment, value: sharedAttachment, range: middle)
precondition(equal())
new.addAttribute(.attachment, value: NSObject(), range: middle)
precondition(!equal())

let rows = [["中", "👩🏽‍💻", "ignored"], ["abc"], [], ["", "e\u{301}"]].map {
    RawTableRow(cells: $0.map(Cell.init))
}
let snapshot = Markdown.cellCharCounts(rows, colCount: 2)
precondition(reads == 5 && snapshot.maxima == [3, 1] && snapshot.cells == [[1,1], [3], [], [0,1]])
precondition(Markdown.cellCharCounts(rows, colCount: 0).cells == [[], [], [], []] && reads == 5)

let cjk = "文**「字」**尾"
precondition(fixEmphasisPairsForCJK("a**“x** b*「y」*c") == "a**\u{200B}“x** b*\u{200B}「y」\u{200B}*c")
precondition(fixEmphasisPairsForCJK(cjk) == "文**\u{200B}「字」\u{200B}**尾")
let protected = "``a`\(cjk)`` [link](a(\(cjk))) \\*「字」\\*\n\t~~~lang\n\(cjk)\n~~~~ \n"
precondition(fixEmphasisPairsForCJK(protected) == protected)
precondition(strictifyStrikethrough("a~~b `c~~d` ~~好~~。") == "a\\~\\~b `c~~d` ~~好~~。")
precondition(strictifyStrikethrough("```\nx~~y\n```\n\nz~~w\n") == "```\nx~~y\n```\n\nz\\~\\~w\n")
'''


class StreamingMarkdownTests(unittest.TestCase):
    def test_recovery_and_update_order(self):
        bridge = (MD / "Bridge/SelectableMarkdownView.swift").read_text(encoding="utf-8")
        layout = (MD / "TextKit/SelectableMarkdownTextView+Layout.swift").read_text(encoding="utf-8")
        code = (MD / "Attachments/CodeBlockAttachment.swift").read_text(encoding="utf-8")
        update = bridge[bridge.index("    func updateUIView("):]
        self.assertLess(update.index("cancelDeferredRender()"), update.index("guard !sameMarkdown"))
        self.assertIn("markdown.utf8.elementsEqual(context.coordinator.lastMarkdown.utf8)", update)
        self.assertIn("if sameMarkdown, contentHash ==", update)
        self.assertLess(layout.index("if retryAttachmentLayoutIfNeeded()"),
                        layout.index("guard !attachmentViews.isEmpty"))
        reuse = section(code, "    func updateExistingView(", "private final class CodeBlockSurface")
        self.assertLess(reuse.index("let followStream = Self.shouldFollowStream"),
                        reuse.index("configureCode(codeTextView)"))
        self.assertIn("if followStream && bottomY > 0", reuse)

    def test_foundation_helpers(self):
        with tempfile.TemporaryDirectory() as tmp:
            main = Path(tmp) / "main.swift"
            main.write_text(fixture(), encoding="utf-8")
            binary = Path(tmp) / "run"
            subprocess.run(["swiftc", main, CHAT / "MarkdownPrepRegex.swift", "-o", binary],
                           check=True, timeout=90)
            subprocess.run([binary], check=True, timeout=30)


if __name__ == "__main__":
    unittest.main()
