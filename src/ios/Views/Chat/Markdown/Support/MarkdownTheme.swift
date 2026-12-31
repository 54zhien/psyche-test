//  Visual vocabulary of rendered markdown.
//
//  - The original inline-code string is retained for copying across soft wraps.
//    Body text and table cells use the same native underline attributes.
//  - SelectableMarkdownTheme: UIKit mirror of the `.psycheChat` MarkdownUI theme
//    (fonts, colours, spacing). Attachments keep a copy of the theme they were
//    rendered with.
//  - renderMarkdownBlocks: one-shot render for callers outside the view, e.g.
//    AIChatViewModel caching the attributed string of a finished message.

import AVFoundation
import Combine
import CoreText
import Photos
import SwiftUI
import UIKit

// MARK: - Custom Attributed String Keys

extension NSAttributedString.Key {
    static let inlineCodeText = NSAttributedString.Key("psycheInlineCodeText")
    static let blockquoteDepth = NSAttributedString.Key("psycheBlockquoteDepth")
}

// MARK: - SelectableMarkdownTheme

/// Mirrors the `.psycheChat` MarkdownUI theme using UIKit types.
struct SelectableMarkdownTheme {
    let baseFontSize: CGFloat
    let codeBlockCornerRadius = PsycheRadius.control

    init(baseFontSize: CGFloat? = nil) {
        self.baseFontSize = baseFontSize ?? 16.5
    }

    var baseFont: UIFont { .systemFont(ofSize: baseFontSize) }
    var labelColor: UIColor { PsycheUIColors.textPrimary }
    var secondaryLabelColor: UIColor { PsycheUIColors.textSecondary }
    var accentColor: UIColor { PsycheUIColors.messageHighlight }
    var linkColor: UIColor { PsycheUIColors.messageHighlight }
    var codeBlockBackground: UIColor { PsycheUIColors.bgCodeBlock }
    var codeBlockTextColor: UIColor { PsycheUIColors.syntaxDefault }
    var blockquoteBarColor: UIColor { PsycheUIColors.borderHeavy }
    var tableBorderColor: UIColor { PsycheUIColors.borderDefault }

    func headingFont(level: Int) -> UIFont {
        let size: CGFloat
        let weight: UIFont.Weight
        switch level {
        case 1: size = baseFontSize * 1.5; weight = .bold
        case 2: size = baseFontSize * 1.3; weight = .bold
        case 3: size = baseFontSize * 1.15; weight = .semibold
        case 5: size = baseFontSize * 0.875; weight = .semibold
        case 6: size = baseFontSize * 0.85; weight = .semibold
        default: size = baseFontSize; weight = .semibold // H4 and fallback
        }
        return .systemFont(ofSize: size, weight: weight)
    }

    /// Let TextKit split the decoration at each line fragment. A native
    /// underline has no side padding and cannot cover a list indent or gap.
    func inlineCodeAttributes(_ code: String, inheriting base: [NSAttributedString.Key: Any])
        -> [NSAttributedString.Key: Any] {
        var attributes = base
        let surrounding = base[.font] as? UIFont
        let font = inlineCodeFont(matching: surrounding)
        attributes[.font] = font
        if let surrounding {
            let offset = (surrounding.xHeight - font.xHeight) / 2
            if abs(offset) > 0.25 { attributes[.baselineOffset] = offset }
        }
        attributes[.inlineCodeText] = code
        // Preserve a surrounding Markdown link. Only the complete literal can be a
        // destination, so a command such as "curl https://…" stays inert.
        if attributes[.link] == nil, let destination = Self.inlineDestination(code) {
            attributes[.link] = destination
        }
        attributes[.foregroundColor] = linkColor
        attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        attributes[.underlineColor] = linkColor
        return attributes
    }

    private static func inlineDestination(_ code: String) -> URL? {
        guard !code.isEmpty, code.utf8.count <= 8192,
              !code.contains(where: { $0.isWhitespace }),
              code.contains(":") || code.prefix(4).lowercased() == "www." else { return nil }
        let value = code.prefix(4).lowercased() == "www." ? "https://" + code : code
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased() else { return nil }
        switch scheme {
        case "http", "https", "psyche": return url.host?.isEmpty == false ? url : nil
        case "mailto", "tel", "sms", "facetime", "facetime-audio": return url
        default: return nil
        }
    }

    var inlineCodeFont: UIFont { inlineCodeFont(matching: nil) }

    // Use the enclosing body/heading size, with system fallback for scripts
    // that JetBrains Mono does not cover. The descriptor is shared by tables,
    // fenced code and TextKit's final link pass.
    private static let monoDescriptor = UIFont(name: "JetBrainsMono-Medium", size: 16)?
        .fontDescriptor.addingAttributes([
            .cascadeList: [UIFontDescriptor(fontAttributes: [.name: "PingFang SC"])]
        ])

    private static func mono(size: CGFloat) -> UIFont {
        guard let monoDescriptor else { return .monospacedSystemFont(ofSize: size, weight: .medium) }
        return UIFont(descriptor: monoDescriptor, size: size)
    }

    func inlineCodeFont(matching contextFont: UIFont?) -> UIFont {
        Self.mono(size: (contextFont?.pointSize ?? baseFontSize) * 0.92)
    }

    var codeBlockFont: UIFont {
        Self.mono(size: baseFontSize * 0.85)
    }
}

/// Presentation-only prefixes never enter the Markdown, URL or code payload.
/// Reusing immutable attachments keeps attributed prefixes equal during streaming.
final class MessageHighlightMark: NSTextAttachment {
    private var darkImage: UIImage?

    override func image(forBounds imageBounds: CGRect, textContainer: NSTextContainer?,
                        characterIndex charIndex: Int) -> UIImage? {
        let traits = (textContainer?.layoutManager as? PsycheLayoutManager)?.owner?.traitCollection ?? UITraitCollection.current
        return traits.userInterfaceStyle == .dark ? darkImage : image
    }

    private static let marks: NSCache<NSString, MessageHighlightMark> = {
        let cache = NSCache<NSString, MessageHighlightMark>()
        cache.countLimit = 96
        return cache
    }()

    private static func symbol(for url: URL?, code: String?) -> String? {
        if let url {
            switch url.scheme?.lowercased() {
            case "http", "https": return "globe"
            case "mailto": return "envelope"
            case "tel", "facetime", "facetime-audio": return "phone"
            case "sms": return "bubble.left"
            case "file": return url.hasDirectoryPath ? "folder" : "doc.text"
            case "psyche":
                switch url.host {
                case "room-mention": return nil // already carries the member portrait
                case "settings": return "gearshape"
                case "open_terminal": return "terminal"
                case "views": return "square.grid.2x2"
                default: return url.hasDirectoryPath ? "folder" : "doc.text"
                }
            default: return "link"
            }
        }
        guard let code, !code.isEmpty else { return nil }
        if code.hasPrefix("/") || code.hasPrefix("~/") || code.hasPrefix("./") {
            return code.hasSuffix("/") ? "folder" : "doc.text"
        }
        if code.utf8.count < 80 {
            let address = code.split(separator: "/", maxSplits: 1).first ?? ""
            let host = address.split(separator: ":", maxSplits: 1).first ?? ""
            let bytes = host.split(separator: ".", omittingEmptySubsequences: false)
            if bytes.count == 4, bytes.allSatisfy({ UInt8($0) != nil }) { return "network" }
            var v6 = in6_addr()
            if inet_pton(AF_INET6, String(address), &v6) == 1 { return "network" }
        }
        return "chevron.left.forwardslash.chevron.right"
    }

    private static func mark(named name: String, font: UIFont) -> MessageHighlightMark? {
        let side = max(13, (font.pointSize * 1.09).rounded())
        let offset = (font.capHeight - side) * 0.5
        let key = "\(name)-\(side)-\(offset)" as NSString
        if let cached = marks.object(forKey: key) { return cached }
        let source: UIImage?
        if name == "envelope" || name == "phone" {
            source = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: side))
        } else {
            source = PsycheIcon.uiImage(for: name, pointSize: side) ?? UIImage(systemName: name)
        }
        guard let source else { return nil }
        let size = CGSize(width: side + 3, height: side)
        let mark = MessageHighlightMark()
        let renderer = UIGraphicsImageRenderer(size: size)
        let scale = side / max(1, max(source.size.width, source.size.height))
        let w = source.size.width * scale, h = source.size.height * scale
        let rect = CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h)
        func symbolImage(_ style: UIUserInterfaceStyle) -> UIImage {
            let color = PsycheUIColors.messageHighlight.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
            return renderer.image { _ in
                source.withTintColor(color, renderingMode: .alwaysOriginal).draw(in: rect)
            }
        }
        mark.image = symbolImage(.light)
        mark.darkImage = symbolImage(.dark)
        mark.bounds = CGRect(origin: CGPoint(x: 0, y: offset), size: size)
        marks.setObject(mark, forKey: key)
        return mark
    }

    static func decorated(_ original: NSAttributedString) -> NSAttributedString {
        let full = NSRange(location: 0, length: original.length)
        guard full.length > 0 else { return original }
        var inserts: [(Int, NSAttributedString)] = []
        var formatted: NSMutableAttributedString?
        func insert(in run: NSRange, url: URL?, code: String?) {
            let index = run.location
            guard let name = symbol(for: url, code: code),
                  original.attribute(.attachment, at: index, effectiveRange: nil) == nil,
                  let surrounding = original.attribute(.font, at: index, effectiveRange: nil) as? UIFont else { return }
            var font = surrounding
            // Inline code is sized when parsed. Links (including table and
            // detected links) only have their final ranges at this point.
            if url != nil {
                original.enumerateAttributes(in: run) { attrs, span, _ in
                    guard attrs[.attachment] == nil, attrs[.inlineCodeText] == nil,
                          let base = attrs[.font] as? UIFont else { return }
                    let mono = SelectableMarkdownTheme().inlineCodeFont(matching: base)
                    if formatted == nil { formatted = NSMutableAttributedString(attributedString: original) }
                    formatted?.addAttributes([.font: mono, .baselineOffset: (base.xHeight - mono.xHeight) / 2],
                                             range: span)
                    if span.location == index { font = mono }
                }
            }
            guard let mark = mark(named: name, font: font) else { return }
            var attributes: [NSAttributedString.Key: Any] = [.attachment: mark, .font: font]
            attributes[.paragraphStyle] = original.attribute(.paragraphStyle, at: index, effectiveRange: nil)
            attributes[.baselineOffset] = (formatted ?? original).attribute(.baselineOffset, at: index, effectiveRange: nil)
            attributes[.link] = url
            attributes[.inlineCodeText] = code
            inserts.append((index, NSAttributedString(string: "\u{FFFC}", attributes: attributes)))
        }
        // Enumerate full link ranges first so nested bold/code in a link
        // doesn't split it into a row of identical icons.
        original.enumerateAttribute(.link, in: full) { value, run, _ in
            guard let url = value as? URL else { return }
            insert(in: run, url: url, code: nil)
        }
        original.enumerateAttribute(.inlineCodeText, in: full) { value, run, _ in
            guard let code = value as? String,
                  original.attribute(.link, at: run.location, effectiveRange: nil) == nil else { return }
            insert(in: run, url: nil, code: code)
        }
        guard !inserts.isEmpty else { return formatted ?? original }
        let result = formatted ?? NSMutableAttributedString(attributedString: original)
        result.beginEditing()
        for (index, mark) in inserts.sorted(by: { $0.0 > $1.0 }) { result.insert(mark, at: index) }
        result.endEditing()
        return result
    }

    @available(iOS 17.0, *)
    @MainActor
    static func link(for item: UITextItem, in view: UITextView) -> URL? {
        switch item.content {
        case .link(let url): return url
        case .textAttachment(let mark) where mark is MessageHighlightMark:
            let start = item.range.location
            guard start < view.textStorage.length else { return nil }
            return view.textStorage.attribute(.link, at: start, effectiveRange: nil) as? URL
        default: return nil
        }
    }
}

/// Renders markdown blocks into an NSAttributedString using a fresh MarkdownNSRenderer.
/// Intended for one-shot rendering of completed messages (e.g. caching in AIChatViewModel).
@MainActor
func renderMarkdownBlocks(_ blocks: [BlockNode]) -> NSAttributedString {
    let renderer = MarkdownNSRenderer(baseFontSize: FontSettings.shared.scaledMessage(16.5))
    return renderer.render(blocks: blocks)
}
