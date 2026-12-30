import DequeModule
import Foundation

// A Character can contain arbitrarily many combining scalars. Enforce a
// separate byte ceiling as well as the normal user-facing character budget.
private func shellByteSuffix(_ text: String, bytes: Int) -> String {
    let suffix = text.utf8.suffix(bytes).drop(while: { $0 & 0xC0 == 0x80 })
    return String(decoding: suffix, as: UTF8.self)
}

/// The transcript returned to the caller on timeout or abandonment. Charge
/// one separator per line, as the coordinator has always done. A single
/// oversized diagnostic survives until the next line replaces it.
struct ISHShellOutputTail {
    private struct Line {
        let text: String
        let cost: Int
    }

    private let limit: Int
    private var lines = Deque<Line>()
    private var cost = 0
    private var byteCost = 0
    private var truncated = false

    init(limit: Int) {
        self.limit = limit
    }

    mutating func append(_ text: String) {
        // Keep a single diagnostic intact for small logical budgets. Even
        // that exception has a hard ceiling for hostile/no-newline output.
        let byteLimit = max(4096, limit * 4)
        var retained = text
        if retained.utf8.count > byteLimit {
            retained = shellByteSuffix(retained, bytes: byteLimit)
            truncated = true
        }
        if retained.utf8.count > max(4096, limit), retained.count > max(4096, limit) {
            retained = String(retained.suffix(max(4096, limit)))
            truncated = true
        }
        let line = Line(text: retained, cost: retained.count + 1)
        // Release evicted Strings immediately. A prefix index into an Array
        // retained thousands of old lines, including very large JSON rows.
        while cost + line.cost > limit, let oldest = lines.popFirst() {
            drop(oldest)
        }
        while byteCost + retained.utf8.count > byteLimit, let oldest = lines.popFirst() {
            drop(oldest)
        }
        lines.append(line)
        cost += line.cost
        byteCost += retained.utf8.count
    }

    private mutating func drop(_ line: Line) {
        cost -= line.cost
        byteCost -= line.text.utf8.count
        truncated = true
    }

    func snapshot() -> (text: String, truncated: Bool) {
        (lines.lazy.map(\.text).joined(separator: "\n"), truncated)
    }
}

/// Coalesce line callbacks into snapshots of the latest display text. The
/// underlying command result and its separate model budget are untouched.
struct ISHShellOutputPreview {
    private let limit: Int
    private var text = ""
    private var hasLine = false
    private var truncated = false
    private var dirty = false
    private var nextFlush: UInt64 = 0
    private var trimAtBytes: Int
    private(set) var isFinished = false
    var hasOutput: Bool { !text.isEmpty }

    init(limit: Int = 30_000) {
        self.limit = limit
        trimAtBytes = limit * 2
    }

    mutating func append(_ line: String, now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> String? {
        guard !isFinished else { return nil }
        // Avoid copying a huge line into a second string just to discard its
        // prefix. Slice at a Character boundary, including emoji sequences.
        if line.utf8.count > limit,
           let start = line.index(line.endIndex, offsetBy: -limit, limitedBy: line.startIndex) {
            truncated = truncated || hasLine || start != line.startIndex
            text = String(line[start...])
        } else {
            if hasLine { text.append("\n") }
            text.append(line)
        }
        hasLine = true
        dirty = true
        if now >= nextFlush {
            nextFlush = now &+ 200_000_000
            return flush()
        }
        // Bound a burst between refreshes without walking the whole string
        // on every incoming line.
        if text.utf8.count > trimAtBytes { trim() }
        return nil
    }

    mutating func finish() -> String? {
        isFinished = true
        return flush()
    }

    private mutating func trim() {
        if text.utf8.count > limit,
           let start = text.index(text.endIndex, offsetBy: -limit, limitedBy: text.startIndex),
           start != text.startIndex {
            text = String(text[start...])
            truncated = true
        }
        if text.utf8.count > max(4096, limit * 8) {
            text = shellByteSuffix(text, bytes: max(4096, limit * 8))
            truncated = true
        }
        // A suffix of multibyte graphemes can still be larger than the
        // character limit in bytes. Only trim again after further growth.
        trimAtBytes = text.utf8.count + limit
    }

    private mutating func flush() -> String? {
        guard dirty else { return nil }
        dirty = false
        trim()
        return truncated ? "…[output truncated]…\n" + text : text
    }
}
