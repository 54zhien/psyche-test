import XCTest
@testable import Psyche

final class ISHShellOutputTests: XCTestCase {
    func testURLMarkersPreserveSurroundingTextAndIgnoreOrdinarySGR() {
        let plain = "log [OK] PsycheOpenURL=plain \u{1B}[32mgreen\u{1B}[0m"
        XCTAssertEqual(PsycheURLMarker.extract(from: plain).cleaned, plain)
        let marker = "\u{1B}]1337;PsycheOpenURL="
        let text = "中" + marker + "https://example.test/a\u{07}👍🏽"
            + marker + "https://example.test/b\u{1B}\\末"
        let result = PsycheURLMarker.extract(from: text)
        XCTAssertEqual(result.cleaned, "中👍🏽末")
        XCTAssertEqual(result.urls, ["https://example.test/a", "https://example.test/b"])
        XCTAssertTrue(PsycheURLMarker.extract(from: marker + "no terminator").urls.isEmpty)
    }

    func testTimeoutRetainsNewestCompleteLinesWithCharacterBudget() {
        var tail = ISHShellOutputTail(limit: 8)
        for line in ["ab", "", "中🙂", ""] { tail.append(line) }
        XCTAssertEqual(tail.snapshot().text, "ab\n\n中🙂\n")
        XCTAssertFalse(tail.snapshot().truncated)
        tail.append("e\u{301}")
        XCTAssertEqual(tail.snapshot().text, "\n中🙂\n\ne\u{301}")
        XCTAssertTrue(tail.snapshot().truncated)
        // One very long diagnostic is more useful than an empty transcript.
        tail.append("line longer than the budget")
        XCTAssertEqual(tail.snapshot().text, "line longer than the budget")
        tail.append("fatal")
        XCTAssertEqual(tail.snapshot().text, "fatal")
        XCTAssertTrue(tail.snapshot().truncated)
    }

    func testTimeoutMatchesAWindowOfWholeLinesOverManyEvictions() {
        let lines = ["", "abc", "中", "ab\r", "👩‍💻", "e\u{301}", "⚠️ 20%", String(repeating: "m", count: 70)]
        for limit in [1, 7, 53, 300] {
            var tail = ISHShellOutputTail(limit: limit)
            var reference: [String] = []
            var truncated = false
            for i in 0..<1_000 {
                let line = lines[(i * 17 + i / 11) % lines.count]
                reference.append(line)
                while reference.count > 1 && reference.reduce(0, { $0 + $1.count + 1 }) > limit {
                    reference.removeFirst()
                    truncated = true
                }
                tail.append(line)
                let snapshot = tail.snapshot()
                XCTAssertEqual(snapshot.text, reference.joined(separator: "\n"))
                XCTAssertEqual(snapshot.truncated, truncated)
            }
        }
    }

    func testTimeoutAndPreviewBoundSingleHugeLinesAndCombiningRuns() {
        var tail = ISHShellOutputTail(limit: 256_000)
        tail.append(String(repeating: "x", count: 1_000_000) + "fatal")
        XCTAssertEqual(tail.snapshot().text.count, 256_000)
        XCTAssertTrue(tail.snapshot().text.hasSuffix("fatal") && tail.snapshot().truncated)
        let huge = "e" + String(repeating: "\u{301}", count: 600_000) + "end"
        tail.append(huge)
        XCTAssertLessThanOrEqual(tail.snapshot().text.utf8.count, 1_024_000)
        var preview = ISHShellOutputPreview()
        let visible = preview.append(huge, now: 0)!
        XCTAssertTrue(visible.hasSuffix("end") && visible.hasPrefix("…[output truncated]…"))
        XCTAssertLessThan(visible.utf8.count, 241_000)
    }

    func testPreviewFlushesFirstLineThenLatestBatchExactlyOnce() {
        var preview = ISHShellOutputPreview(limit: 30_000)
        XCTAssertEqual(preview.append("first", now: 0), "first")
        XCTAssertNil(preview.append("", now: 1))
        XCTAssertNil(preview.append("second", now: 199_999_999))
        XCTAssertEqual(preview.append("third", now: 200_000_000), "first\n\nsecond\nthird")
        XCTAssertNil(preview.append("end", now: 200_000_001))
        XCTAssertEqual(preview.finish(), "first\n\nsecond\nthird\nend")
        XCTAssertTrue(preview.isFinished)
        XCTAssertNil(preview.finish())
        XCTAssertNil(preview.append("late", now: 400_000_000))
    }

    func testPreviewKeepsExactGraphemeSuffixAndSingleTruncationNotice() {
        var preview = ISHShellOutputPreview(limit: 8)
        let prefix = "…[output truncated]…\n"
        let line = String(repeating: "👩‍💻", count: 3) + "café"
        XCTAssertEqual(preview.append(line, now: 0), line)
        let long = String(repeating: "abc👌🏽", count: 100)
        XCTAssertNil(preview.append(long, now: 1))
        XCTAssertEqual(preview.append("中", now: 200_000_000), prefix + String((long + "\n中").suffix(8)))
        for i in 0..<1_000 { XCTAssertNil(preview.append(String(i), now: 200_000_001)) }
        XCTAssertEqual(preview.finish(), prefix + "\n998\n999")
    }

    func testPreviewPreservesEmptyLinesAndLiteralExecutingSuffix() {
        var preview = ISHShellOutputPreview(limit: 32)
        XCTAssertEqual(preview.append("", now: 0), "")
        XCTAssertFalse(preview.hasOutput)
        XCTAssertEqual(preview.append("Executing...", now: 200_000_000), "\nExecuting...")
        XCTAssertTrue(preview.hasOutput)
        XCTAssertNil(preview.append("done", now: 200_000_001))
        XCTAssertEqual(preview.finish(), "\nExecuting...\ndone")
        var silent = ISHShellOutputPreview(limit: 32)
        XCTAssertNil(silent.finish())
        XCTAssertTrue(silent.isFinished)
    }
}
