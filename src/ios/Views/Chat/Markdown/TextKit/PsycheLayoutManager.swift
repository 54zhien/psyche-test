import CoreText
import UIKit

/// The system text renderer owns inline decoration, selection and links.
/// Only search matches and room portraits need custom drawing.
final class PsycheLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    weak var owner: UITextView?
    private var inlineWidths: [NSRange: CGFloat] = [:]

    func layoutManager(_ layoutManager: NSLayoutManager, shouldBreakLineByWordBeforeCharacterAt charIndex: Int) -> Bool {
        allowsBreak(before: charIndex)
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldBreakLineByHyphenatingBeforeCharacterAt charIndex: Int) -> Bool {
        allowsBreak(before: charIndex)
    }

    /// The leading attachment and all the text of a link share the same key,
    /// even when the font or underline changes. Rejecting a break lets TextKit
    /// try the preceding opportunity (before the icon). Never reenter layout
    /// from a typesetter callback.
    private func allowsBreak(before index: Int) -> Bool {
        guard let storage = textStorage, index > 0, index < storage.length,
              let container = textContainers.first else { return true }
        let attrs = storage.attributes(at: index, effectiveRange: nil)
        let key: NSAttributedString.Key
        if attrs[.link] != nil { key = .link }
        else if attrs[.inlineCodeText] != nil { key = .inlineCodeText }
        else if attrs[RoomMarkdownMentions.mentionKey] != nil { key = RoomMarkdownMentions.mentionKey }
        else { return true }

        var span = NSRange()
        _ = storage.attribute(key, at: index, longestEffectiveRange: &span,
                              in: NSRange(location: 0, length: storage.length))
        guard index > span.location else { return true }
        let mark = storage.attribute(.attachment, at: span.location, effectiveRange: nil) as? MessageHighlightMark
        if index == span.location + 1,
           mark != nil || storage.attribute(RoomMarkdownMentions.portraitKey, at: span.location, effectiveRange: nil) != nil {
            return false
        }

        let paragraph = attrs[.paragraphStyle] as? NSParagraphStyle
        let tail = paragraph?.tailIndent ?? 0
        let column = container.size.width - 2 * container.lineFragmentPadding
        let width = (tail > 0 ? min(column, tail) : column + tail) - (paragraph?.headIndent ?? 0)
        guard width > 0 else { return true }
        if let natural = inlineWidths[span] { return natural > width }
        let start = span.location + (mark == nil ? 0 : 1)
        let run = storage.attributedSubstring(from: NSRange(location: start, length: NSMaxRange(span) - start))
        let line = CTLineCreateWithAttributedString(run)
        let natural = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) + (mark?.bounds.width ?? 0)
        inlineWidths[span] = natural
        return natural > width
    }

    /// [T-in-chat-search] Character ranges filled with the search highlight
    /// (see SelectableMarkdownTextView+SearchHighlight). Drawing only.
    var searchHighlightRanges: [NSRange] = []
    var searchHighlightCurrent: NSRange?
    var searchHighlightDimmed = false
    var hasRoomPortraits = false
    /// [T-in-chat-search] Told after every storage edit, so highlights are
    /// found again in the new text. Nil unless a search highlight is bound.
    var onTextStorageEdited: (() -> Void)?

    override func processEditing(for textStorage: NSTextStorage, edited editMask: NSTextStorage.EditActions,
                                 range newCharRange: NSRange, changeInLength delta: Int,
                                 invalidatedRange invalidatedCharRange: NSRange) {
        inlineWidths.removeAll(keepingCapacity: true)
        super.processEditing(for: textStorage, edited: editMask, range: newCharRange,
                             changeInLength: delta, invalidatedRange: invalidatedCharRange)
        onTextStorageEdited?()
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        drawSearchHighlights(forGlyphRange: glyphsToShow, at: origin)
        guard hasRoomPortraits, let storage = textStorage else { return }
        let visible = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        storage.enumerateAttribute(RoomMarkdownMentions.portraitKey, in: visible) { value, range, _ in
            guard let image = value as? UIImage,
                  let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont else { return }
            let glyphs = self.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            let line = self.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let baseline = self.location(forGlyphAt: glyphs.location)
            let size = RoomMentionPortrait.size(image, font: font)
            image.draw(in: CGRect(x: origin.x + line.minX + baseline.x,
                                  y: origin.y + line.minY + baseline.y - (font.capHeight + size.height) / 2,
                                  width: size.width, height: size.height))
        }
    }
}
