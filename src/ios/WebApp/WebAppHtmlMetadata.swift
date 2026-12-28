import Foundation

enum WebAppHtmlMetadata {
    /// A bounded read avoids loading a large single-file app for its title.
    static func title(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 64 * 1024),
              let head = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
              let start = head.range(of: #"<title(?:\s[^>]*)?>"#, options: [.regularExpression, .caseInsensitive]),
              let end = head.range(of: "</title>", options: .caseInsensitive, range: start.upperBound..<head.endIndex)
        else { return nil }

        var value = String(head[start.upperBound..<end.lowerBound])
        for (entity, character) in [
            ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"),
            ("&apos;", "'"), ("&nbsp;", " "), ("&amp;", "&")
        ] {
            value = value.replacingOccurrences(of: entity, with: character)
        }
        let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }
}
