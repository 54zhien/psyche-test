import SwiftUI
import UIKit

/// Keep only parsed, immutable Markdown for this conversation. Rendering
/// (including mentions, font metrics and attachment views) stays per cell.
final class RoomMarkdownCache {
    private final class Entry {
        let value: MarkdownContent
        init(_ value: MarkdownContent) { self.value = value }
    }

    private let entries: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 80
        cache.totalCostLimit = 1024 * 1024 // Source UTF-8 bytes
        return cache
    }()

    func content(for text: String) -> MarkdownContent {
        let key = text as NSString
        if let hit = entries.object(forKey: key) { return hit.value }
        let value = MarkdownContent(prepareMarkdownForRender(text))
        entries.setObject(Entry(value), forKey: key, cost: text.utf8.count)
        return value
    }
}

/// Reuse the full chat renderer, including selection, tables, math and media.
struct RoomMarkdownView: View {
    let text: String
    var members: [RoomMention] = []
    var mentionedIDs: [String] = []
    var portraits: [String: UIImage] = [:]
    var cache: RoomMarkdownCache?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let hasTags = text.contains("@") || text.contains("＠")
        SelectableMarkdownView(markdown: text, fitBubbleWidth: true, roomMentions: RoomMarkdownMentions(
            members: hasTags ? members : [], ids: mentionedIDs,
            portraits: hasTags ? portraits : [:], dark: scheme == .dark
        ), cachedContent: cache?.content(for: text))
    }
}

struct RoomMarkdownMentions: Equatable {
    let members: [RoomMention]
    let ids: [String]
    let portraits: [String: UIImage]
    let dark: Bool

    static let portraitKey = NSAttributedString.Key("PsycheRoomMentionPortrait")
    static let mentionKey = NSAttributedString.Key("PsycheRoomMentionID")

    /// Apply tags to rendered prose, leaving source ranges for links and code
    /// alone. Keep the actual @ character for selection, copy and VoiceOver.
    func decorate(_ body: NSAttributedString) -> NSAttributedString {
        guard !members.isEmpty else { return body }
        let roster = members.filter { ids.isEmpty || ids.contains($0.id) }
        let text = body.string
        let hits = BotMentionBoundary.matches(in: text, members: roster.map(\.rosterMember))
        guard !hits.isEmpty else { return body }
        let result = NSMutableAttributedString(attributedString: body)
        var remaining = ids
        for hit in hits {
            let range = NSRange(hit.range, in: text)
            guard range.length > 1, let id = remaining.first(where: { id in hit.members.contains { $0.id == id } })
                    ?? hit.members.first?.id,
                  let member = roster.first(where: { $0.id == id }) else { continue }
            let attributes = body.attributes(at: range.location, effectiveRange: nil)
            let font = attributes[.font] as? UIFont ?? UIFont.preferredFont(forTextStyle: .body)
            guard attributes[.link] == nil, attributes[.attachment] == nil,
                  !font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) else { continue }
            remaining.removeAll { $0 == id }
            result.addAttribute(Self.mentionKey, value: member.id, range: range)
            result.addAttribute(.foregroundColor, value: member.ink(onDark: dark), range: range)
            let bold = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitBold))
            let tagFont = bold.map { UIFont(descriptor: $0, size: font.pointSize) } ?? font
            result.addAttribute(.font, value: tagFont, range: range)
            if let image = portraits[id] {
                let at = NSRange(location: range.location, length: 1)
                let mark = (text as NSString).substring(with: at) as NSString
                let advance = mark.size(withAttributes: [.font: tagFont]).width
                let width = RoomMentionPortrait.size(image, font: tagFont).width
                result.addAttributes([Self.portraitKey: image, .foregroundColor: UIColor.clear,
                                      .kern: width - advance], range: at)
            }
        }
        return result
    }
}
