import SwiftUI
import UIKit

enum PsycheTypography {
    static let labelSmall: Font = .caption2
    static let labelMedium: Font = .caption.weight(.semibold)
    static let labelLarge: Font = .subheadline.weight(.semibold)
    static let bodySmall: Font = .caption
    static let bodyMedium: Font = .subheadline
    static let bodyLarge: Font = .body
    static let titleSmall: Font = .callout.weight(.medium)
    static let titleMedium: Font = .body.weight(.semibold)
    static let titleLarge: Font = .title3.weight(.semibold)
    static let headlineSmall: Font = .title2.weight(.bold)
    static let sectionHeader: Font = .footnote
    static let code = Font.system(.footnote, design: .monospaced)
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
