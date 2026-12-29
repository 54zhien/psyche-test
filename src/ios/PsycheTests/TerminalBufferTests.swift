import XCTest
@testable import Psyche

final class TerminalBufferTests: XCTestCase {
    private func screen(_ lines: [String], cols: Int = 6, history: Int = 8) -> TerminalBuffer {
        let buffer = TerminalBuffer(cols: cols, rows: lines.count, maxScrollback: history)
        for (i, line) in lines.enumerated() {
            buffer.moveCursorTo(col: 0, row: i)
            for char in line { buffer.writeChar(char, style: CursorStyle(), autoWrap: true) }
        }
        buffer.moveCursorTo(col: 0, row: 0)
        return buffer
    }

    private func text(_ cells: [TerminalCell]) -> String {
        String(cells.map(\.character))
    }

    func testRegionScrollKeepsMarginsAndTheExactTailOfHistory() {
        let buffer = screen(["A", "B", "C", "D", "E"], cols: 1, history: 3)
        buffer.setScrollRegion(top: 2, bottom: 4)
        buffer.scrollUp(2)
        XCTAssertEqual(buffer.grid.map(text), ["A", "D", " ", " ", "E"])
        XCTAssertEqual(buffer.scrollback.map(text), ["B", "C"])
        buffer.scrollDown(1)
        XCTAssertEqual(buffer.grid.map(text), ["A", " ", "D", " ", "E"])
        buffer.scrollUp(4)
        XCTAssertEqual(buffer.scrollback.map(text), ["D", " ", " "])
        XCTAssertEqual(buffer.scrollbackHeadIndex, 3)
        buffer.scrollUp(65_535)
        XCTAssertEqual(buffer.scrollback.map(text), [" ", " ", " "])
        XCTAssertEqual(buffer.scrollbackHeadIndex, 65_538)
        XCTAssertEqual(buffer.grid.map(text), ["A", " ", " ", " ", "E"])
        buffer.eraseInDisplay(3)
        XCTAssertTrue(buffer.scrollback.isEmpty)
        XCTAssertEqual(buffer.scrollbackHeadIndex, 0)
    }

    func testLineEditsAndAlternateBufferNeverAddHistory() {
        let buffer = screen(["A", "B", "C", "D", "E", "F"], cols: 1)
        buffer.setScrollRegion(top: 2, bottom: 5)
        buffer.moveCursorTo(col: 0, row: 2)
        buffer.insertLines(2)
        XCTAssertEqual(buffer.grid.map(text), ["A", "B", " ", " ", "C", "F"])
        buffer.deleteLines(2)
        XCTAssertEqual(buffer.grid.map(text), ["A", "B", "C", " ", " ", "F"])
        buffer.scrollbackEnabled = false
        buffer.scrollUp(10)
        buffer.scrollDown(10)
        XCTAssertEqual(buffer.grid.map(text), ["A", " ", " ", " ", " ", "F"])
        XCTAssertTrue(buffer.scrollback.isEmpty)
        XCTAssertEqual(buffer.scrollbackHeadIndex, 0)
    }

    func testBatchedCharacterEditsKeepStylesAndDoNotMutatePreviousFrame() {
        let buffer = screen(["abcdef", "123456"])
        let style = CursorStyle(foreground: .indexed(12), attributes: [.bold])
        buffer.moveCursorTo(col: 2, row: 0)
        buffer.writeChar("Z", style: style, autoWrap: true)
        let frame = buffer.grid
        buffer.moveCursorTo(col: 1, row: 0)
        buffer.insertCharacters(2)
        XCTAssertEqual(text(buffer.grid[0]), "a  bZd")
        XCTAssertEqual(buffer.grid[0][4], style.makeCell(character: "Z"))
        buffer.deleteCharacters(3)
        XCTAssertEqual(text(buffer.grid[0]), "aZd   ")
        XCTAssertEqual(buffer.grid[0][1], style.makeCell(character: "Z"))
        buffer.insertCharacters(65_535)
        XCTAssertEqual(text(buffer.grid[0]), "a     ")
        XCTAssertEqual(text(buffer.grid[1]), "123456")
        XCTAssertEqual(frame.map(text), ["abZdef", "123456"])
    }

    func testOverwriteAndEraseRepairBothHalvesOfWideCharacters() {
        let buffer = screen(["中日ab", "汉字cd", "中日ef", "🙂🙂gh"])
        buffer.moveCursorTo(col: 0, row: 0)
        buffer.writeChar("x", style: CursorStyle(), autoWrap: true)
        XCTAssertEqual(buffer.grid[0][1], .blank)
        buffer.moveCursorTo(col: 1, row: 1)
        buffer.writeChar("y", style: CursorStyle(), autoWrap: true)
        XCTAssertEqual(buffer.grid[1][0], .blank)
        buffer.moveCursorTo(col: 1, row: 2)
        buffer.eraseCharacters(2)
        XCTAssertEqual(text(buffer.grid[2]), "    ef")
        XCTAssertEqual(Array(buffer.grid[2].prefix(4)), Array(repeating: .blank, count: 4))
        buffer.moveCursorTo(col: 1, row: 3)
        buffer.writeChar("好", style: CursorStyle(), autoWrap: true)
        XCTAssertEqual(buffer.grid[3][0], .blank)
        XCTAssertEqual(buffer.grid[3][1].width, 2)
        XCTAssertTrue(buffer.grid[3][2].isWideTrailer)
        XCTAssertEqual(buffer.grid[3][3], .blank)
    }

    func testShiftsAndResizeCannotLeaveDanglingWideCells() {
        let buffer = screen(["ab中日", "中日ab", "x中yab", "abc中d"])
        buffer.moveCursorTo(col: 1, row: 0)
        buffer.insertCharacters(1)
        XCTAssertEqual(text(buffer.grid[0]), "a b中  ")
        XCTAssertTrue(buffer.grid[0][4].isWideTrailer)
        XCTAssertEqual(buffer.grid[0][5], .blank)
        buffer.moveCursorTo(col: 1, row: 1)
        buffer.deleteCharacters(2)
        XCTAssertEqual(Array(buffer.grid[1].prefix(2)), [.blank, .blank])
        XCTAssertEqual(text(buffer.grid[1]), "  ab  ")
        buffer.moveCursorTo(col: 2, row: 2)
        buffer.insertCharacters(2)
        XCTAssertEqual(text(buffer.grid[2]), "x    y")
        XCTAssertEqual(buffer.grid[2][4], .blank)
        buffer.resize(newCols: 4, newRows: 5)
        XCTAssertEqual(buffer.grid[3][3], .blank)
        buffer.resize(newCols: 9, newRows: 6)
        XCTAssertEqual(text(buffer.grid[3]), "abc      ")
        XCTAssertEqual(buffer.grid.map(\.count), Array(repeating: 9, count: 6))
    }

    func testOneColumnBufferDoesNotWrapTwiceOrLeaveHalfAGlyph() {
        let buffer = screen(["", ""], cols: 1)
        buffer.writeChar("中", style: CursorStyle(), autoWrap: true)
        XCTAssertEqual(buffer.cursorRow, 0)
        XCTAssertEqual(buffer.grid[0][0].width, 1)
        XCTAssertEqual(text(buffer.grid[0]), "中")
        buffer.writeChar("🙂", style: CursorStyle(), autoWrap: true)
        XCTAssertTrue(buffer.scrollback.isEmpty)
        XCTAssertEqual(text(buffer.grid[1]), "🙂")
        buffer.writeChar("好", style: CursorStyle(), autoWrap: false)
        XCTAssertEqual(text(buffer.grid[1]), "好")
        XCTAssertEqual(buffer.cursorCol, 0)
    }

    func testWritePreservesScalarsAndUsesDisplayWidth() {
        let buffer = screen([""])
        let samples: [(Character, UInt8)] = [
            ("a", 1), ("\r\n", 1), ("é", 1), ("e\u{301}", 1), ("A\u{FE0F}", 2),
            ("中", 2), ("🇯🇵", 2), ("👩‍💻", 2), ("👍🏽", 2), ("2️⃣", 2),
        ]
        for (character, width) in samples {
            buffer.moveCursorTo(col: 0, row: 0)
            buffer.writeChar(character, style: CursorStyle(), autoWrap: true)
            let cell = buffer.grid[0][0]
            XCTAssertEqual([cell.glyph.first] + cell.glyph.rest, character.unicodeScalars.map(\.value))
            XCTAssertEqual(cell.width, width)
            XCTAssertEqual(buffer.grid[0][1].isWideTrailer, width == 2)
            XCTAssertEqual(buffer.cursorCol, Int(width))
        }
    }
}
