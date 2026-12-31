import SwiftUI
import UIKit

enum PsycheTypography {
    // MARK: - Display and headings

    static let display: Font = .largeTitle.weight(.bold)
    static let headlineSmall: Font = .title2.weight(.bold)
    static let titleLarge: Font = .title3.weight(.semibold)
    static let titleMedium: Font = .body.weight(.semibold)
    static let titleSmall: Font = .callout.weight(.medium)
    static let sectionHeader: Font = .footnote

    // MARK: - Labels and body

    static let micro: Font = .caption2
    static let captionBold: Font = .caption.weight(.bold)
    static let labelSmall = micro
    static let labelMedium: Font = .caption.weight(.semibold)
    static let labelLarge: Font = .subheadline.weight(.semibold)
    static let bodySmall: Font = .caption
    static let bodyMedium: Font = .subheadline
    static let bodyLarge: Font = .body

    // MARK: - Code and metadata

    static let monoCode = Font.system(.footnote, design: .monospaced)
    static let monoMeta = Font.system(.caption, design: .monospaced)
    static let code = monoCode

    /// Custom base sizes still follow the view's Dynamic Type environment.
    static func scaledMono(_ size: CGFloat) -> Font {
        .custom("Menlo", size: size, relativeTo: .footnote)
    }
}

enum PsycheProseMetrics {
    static let baseBodySize: CGFloat = 17
    static let bodyLineHeight: CGFloat = 26
    static let quoteLineHeight: CGFloat = 25.65
    static let h3LineHeight: CGFloat = 21

    static func bodyLineSpacing(for font: UIFont) -> CGFloat {
        let scaledHeight = bodyLineHeight * (font.pointSize / baseBodySize)
        return max(0, scaledHeight - font.lineHeight)
    }

    static func monospacedFont(ofSize size: CGFloat) -> UIFont {
        guard let menlo = UIFont(name: "Menlo", size: size) else {
            return .monospacedSystemFont(ofSize: size, weight: .regular)
        }
        let cjk = UIFontDescriptor(fontAttributes: [.name: "PingFang SC"])
        let descriptor = menlo.fontDescriptor.addingAttributes([.cascadeList: [cjk]])
        return UIFont(descriptor: descriptor, size: size)
    }
}
