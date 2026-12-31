import Foundation

enum PsycheSpacing {
    static let px: CGFloat = 1
    static let xxs: CGFloat = 2
    static let glassRim: CGFloat = 3
    static let xs: CGFloat = 4
    static let xsPlus: CGFloat = 6
    static let sm: CGFloat = 8
    static let smPlus: CGFloat = 10
    static let md: CGFloat = 12
    static let mdPlus: CGFloat = 14
    static let lg: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 24
    static let xxxl: CGFloat = 32
    static let s36: CGFloat = 36
    static let s48: CGFloat = 48
    static let s56: CGFloat = 56
    static let s64: CGFloat = 64
}

enum PsycheRadius {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 6
    static let md: CGFloat = 8
    static let control: CGFloat = 12
    static let surface: CGFloat = 16
    static let card: CGFloat = 24
    static let pill: CGFloat = 999

    static func concentric(inner: CGFloat, padding: CGFloat) -> CGFloat {
        inner + padding
    }
}

enum PsycheControlHeight {
    static let sm: CGFloat = 32
    static let compact: CGFloat = 36
    static let standard: CGFloat = 44
    static let floatingSearch: CGFloat = 56
    static let settingsRow: CGFloat = 56
    static let settingsToggle: CGFloat = 63
    static let settingsNavMultiLine: CGFloat = 72
}

enum PsycheMetrics {
    enum Conversation {
        static let rowPaddingH = PsycheSpacing.lg
        static let codeHeaderMinHeight = PsycheControlHeight.compact
        static let paragraphSpacing = PsycheSpacing.xxl
        static let listItemSpacing = PsycheSpacing.xxs
        static let compactGroupSpacing = PsycheSpacing.xxl
        /// Generous extra top host height so Apple's native iOS 26 `.soft` top scroll-edge
        /// effect extends smoothly underneath navigation bar controls on every scrollable screen.
        static let topFadeExtraHeight: CGFloat = 120
    }

    enum Composer {
        static let paddingH = PsycheSpacing.lg
        static let paddingV = PsycheSpacing.smPlus
        static let buttonVisualSize = PsycheSpacing.xxxl
        static let buttonHitSize = PsycheControlHeight.standard
        static let buttonSpacing = PsycheSpacing.sm
        static let outerMarginH = PsycheSpacing.lg
        /// The keyboard has a straight top edge. Reclaim the screen-corner
        /// allowance when the conversation or home dock lifts above it.
        static let raisedMarginH = PsycheSpacing.sm
        static let outerMarginBottom = PsycheSpacing.sm
    }

    enum AgentCard {
        static let padding = PsycheSpacing.lg
        static let borderWidth: CGFloat = 0.5
        static let progressHeight = PsycheSpacing.sm
        static let progressRadius = PsycheRadius.xs
    }

    enum Settings {
        static let sectionGap: CGFloat = 28
        static let pageInset: CGFloat = 22
        static let iconSize: CGFloat = 26
        static let iconSpacing: CGFloat = 14
        static let lineInset = iconSize + iconSpacing
        static let rowMinHeight = PsycheControlHeight.settingsRow
        static let rowPaddingH = PsycheSpacing.lg
        static let navRowMinHeight = PsycheControlHeight.settingsNavMultiLine
        static let disclosureSize: CGFloat = 12
    }
}
