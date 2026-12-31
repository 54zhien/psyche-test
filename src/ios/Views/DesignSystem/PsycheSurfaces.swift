import SwiftUI

struct PsycheSurfaceModifier: ViewModifier {
    var radius: CGFloat = PsycheRadius.surface

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(PsycheColors.bgElevatedPrimary))
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
    }
}

struct PsychePressableButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.psycheReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(PsychePressFeedback(
                isPressed: configuration.isPressed,
                isEnabled: isEnabled,
                reduceMotion: reduceMotion
            ))
    }
}

struct PsycheSecondaryActionStyle: ButtonStyle {
    var destructive = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.psycheReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(destructive ? PsycheColors.statusErrorText : PsycheColors.textPrimary)
            .padding(.horizontal, PsycheSpacing.md)
            .padding(.vertical, PsycheSpacing.sm)
            .background(destructive ? PsycheColors.statusErrorBg : PsycheColors.interactiveSecondaryBg, in: Capsule())
            .contentShape(Capsule())
            .modifier(PsychePressFeedback(
                isPressed: configuration.isPressed,
                isEnabled: isEnabled,
                reduceMotion: reduceMotion
            ))
    }
}

/// Keep the normal button's press tracking, cancellation and accessibility.
/// A navigation link only gets feedback when SwiftUI activates it.
struct PsycheNavigationButtonStyle: PrimitiveButtonStyle {
    var plain = false

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        let button = Button(role: configuration.role) {
            PsycheHaptics.play(.navigate)
            configuration.trigger()
        } label: {
            configuration.label
        }
        if plain {
            button.buttonStyle(.plain)
        } else {
            button.buttonStyle(PsychePressableButtonStyle())
        }
    }
}

struct PsychePrimaryCapsuleButtonStyle: PrimitiveButtonStyle {
    var feedback: PsycheHaptics.Cue = .tap

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: PsycheRadius.pill, style: .continuous)
        return Button(role: configuration.role) {
            PsycheHaptics.play(feedback)
            configuration.trigger()
        } label: {
            configuration.label
                .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                .padding(.horizontal, PsycheSpacing.lg)
                .padding(.vertical, PsycheSpacing.smPlus)
                .frame(minWidth: PsycheControlHeight.standard, minHeight: PsycheControlHeight.standard)
                .background(shape.fill(PsycheColors.interactivePrimaryBg))
                .clipShape(shape)
                .contentShape(shape)
        }
        .buttonStyle(PsychePressableButtonStyle())
    }
}

private struct PsychePressFeedback: ViewModifier {
    let isPressed: Bool
    let isEnabled: Bool
    let reduceMotion: Bool

    private var opacity: Double {
        guard isEnabled else { return PsycheMotion.disabledOpacity }
        return isPressed ? PsycheMotion.pressedOpacity : 1
    }

    func body(content: Content) -> some View {
        content
            .scaleEffect(isEnabled && isPressed && !reduceMotion ? PsycheMotion.pressedScale : 1)
            .opacity(opacity)
            .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: isPressed)
    }
}

struct PsycheListIconBadge: View {
    let systemImage: String
    var tint: PsycheCategoryTint? = nil

    var body: some View {
        SettingsLeadingIcon(systemImage: systemImage, tint: tint)
            .accessibilityHidden(true)
    }
}

struct PsycheProgressBar: View {
    let progress: Double
    @Environment(\.psycheReduceMotion) private var reduceMotion
    @Environment(\.psycheReduceTransparency) private var reduceTransparency

    init(progress: Double) {
        self.progress = progress
    }

    private var fraction: Double { progress.isNaN ? 0 : min(max(progress, 0), 1) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PsycheMetrics.AgentCard.progressRadius, style: .continuous)
        GeometryReader { geometry in
            let fillWidth = fraction > 0
                ? max(PsycheMetrics.AgentCard.progressHeight, geometry.size.width * CGFloat(fraction))
                : 0
            shape.fill(PsycheColors.interactiveProgressFill)
                .frame(width: min(fillWidth, geometry.size.width), alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(PsycheMotion.resolved(PsycheMotion.layout, reduceMotion: reduceMotion), value: fraction)
        }
        .frame(height: PsycheMetrics.AgentCard.progressHeight)
        .background(shape.fill(PsycheColors.bgProgressTrack))
        .background {
            if reduceTransparency {
                shape.fill(PsycheColors.bgPrimary)
            }
        }
        .clipShape(shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Progress"))
        .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
    }
}

/// Groups sibling `.glassEffect` surfaces inside Apple's `GlassEffectContainer`
/// so neighboring glass bulbs coalesce dynamically when dragged within `spacing`
/// while remaining cleanly separated at larger resting distances.
struct PsycheLiquidGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content
    @Environment(\.psycheReduceTransparency) private var reduceTransparency

    var body: some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

/// The system owns the material and edges. Actions and selection states
/// belong to the content so they never tint the glass itself, except when
/// a semantic status surface (such as an error banner) explicitly passes `tint`.
struct PsycheFloatingGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var interactive: Bool = true
    var tint: Color? = nil
    var opaqueFallback: Color? = nil

    @Environment(\.psycheReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive, !reduceTransparency {
            content
                .glassEffect(resolvedGlass, in: shape)
                .contentShape(shape)
        } else if reduceTransparency || MacOS27GlassWorkaround.isActive {
            content
                .background(opaqueFallback ?? PsycheColors.bgElevatedPrimary, in: shape)
                .contentShape(shape)
        } else {
            content
                .background {
                    shape.fill(.regularMaterial)
                        .overlay {
                            if let tint {
                                shape.fill(tint)
                            }
                        }
                }
                .contentShape(shape)
        }
    }

    @available(iOS 26.0, *)
    private var resolvedGlass: Glass {
        let base: Glass = tint.map { Glass.regular.tint($0) } ?? .regular
        return interactive ? base.interactive() : base
    }
}
