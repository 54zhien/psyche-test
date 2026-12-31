import SwiftUI

/// A single device pixel, aligned with the content column of its owner.
struct PsycheRule: View {
    var inset: CGFloat = 0
    @Environment(\.displayScale) private var scale
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        Rectangle().fill(contrast == .increased ? PsycheColors.borderHeavy : PsycheColors.settingsDivider)
            .frame(height: 1 / max(1, scale))
            .padding(.leading, inset)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct PsycheCard<Content: View>: View {
    enum Surface { case standard, inset, flat }
    var surface: Surface = .standard
    var padding = PsycheSpacing.lg
    var spacing = PsycheSpacing.md
    @ViewBuilder var content: () -> Content
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
        let flat = surface == .flat
        let fill = surface == .inset ? PsycheColors.bgRecess : PsycheColors.settingsCardFill
        VStack(alignment: .leading, spacing: spacing) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(flat ? 0 : padding)
            .background(shape.fill(flat ? Color.clear : fill))
            .overlay {
                if surface == .standard || (!flat && contrast == .increased) {
                    shape.strokeBorder(contrast == .increased ? PsycheColors.borderHeavy : PsycheColors.hairline,
                                       lineWidth: PsycheMetrics.AgentCard.borderWidth)
                        .allowsHitTesting(false)
                }
            }
    }
}
