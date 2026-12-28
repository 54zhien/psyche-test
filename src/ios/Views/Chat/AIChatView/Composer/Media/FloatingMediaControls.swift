// Buttons and tags use the shared system glass surface.

import SwiftUI

/// Visual treatment for controls floating over the media sheets.
enum FloatingGlassControlStyle: Equatable {
    /// Glass control resting on the photo-library sheet surface.
    case standard
    /// White-glyph control floating over the live camera preview.
    case onMedia
    /// Confirming a selection or showing its order in the photo grid.
    case selected

    var foregroundColor: Color {
        switch self {
        case .standard: return PsycheColors.textPrimary
        case .onMedia: return .white
        case .selected: return PsycheColors.glassButtonLabel
        }
    }
}

struct FloatingGlassControlModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    var style: FloatingGlassControlStyle = .standard
    var interactive: Bool = true
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if style == .selected {
            let label = content.foregroundStyle(style.foregroundColor).contentShape(shape)
            if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
                let gold = Glass.regular.tint(PsycheColors.glassButtonGold)
                label.glassEffect(interactive ? gold.interactive() : gold, in: shape)
            } else {
                label.background(PsycheColors.glassButtonGold, in: shape)
            }
        } else {
            content
                .modifier(PsycheFloatingGlassSurface(shape: shape, interactive: interactive))
                // Camera controls keep white glyphs even over a bright live preview.
                .environment(\.colorScheme, style == .onMedia ? .dark : colorScheme)
        }
    }
}

extension View {
    /// Applies the shared floating Liquid Glass button/capsule/tag surface in `shape`.
    func floatingGlassControl<S: InsettableShape>(
        in shape: S,
        style: FloatingGlassControlStyle = .standard,
        interactive: Bool = true
    ) -> some View {
        modifier(FloatingGlassControlModifier(shape: shape, style: style, interactive: interactive))
    }
}

/// Small horizontal grabber centered on the top edge of a bottom-attached sheet.
struct FloatingSheetGrabber: View {
    enum Style: Equatable {
        case surface
        case onMedia
    }

    var style: Style = .surface

    var body: some View {
        Capsule()
            .fill(style == .onMedia ? Color.white.opacity(0.85) : Color.secondary.opacity(0.55))
            .frame(width: 38, height: 5)
            .accessibilityHidden(true)
    }
}
