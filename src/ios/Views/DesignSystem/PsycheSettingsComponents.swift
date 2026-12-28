import SwiftUI

/// Settings, editors and tool pages can share the same flat row treatment.
extension EnvironmentValues {
    var isPsycheSettings: Bool { psycheSettingsSectionGap != nil }
}

enum PsycheSettingsPalette {
    static let separator = PsycheSettingsHairline.dividerColor
    static let recess = Color(uiColor: PsycheUIColors.dynamic(light: 0x242424, lightAlpha: 0.055,
                                                            dark: 0xFFFFFF, darkAlpha: 0.075))
}

private struct SystemSheetCanvasKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var usesSystemSheetCanvas: Bool {
        get { self[SystemSheetCanvasKey.self] }
        set { self[SystemSheetCanvasKey.self] = newValue }
    }
}

extension View {
    /// A partial-height system sheet supplies its own floating glass. Leave its
    /// background alone so it can transition to a solid canvas at full height.
    func psychePanelPresentation(_ detents: Set<PresentationDetent> = [.medium, .large]) -> some View {
        environment(\.usesSystemSheetCanvas, true)
            .environment(\.psycheSettingsSectionGap, PsycheMetrics.Settings.sectionGap)
            .presentationDetents(detents)
            .presentationDragIndicator(.hidden)
    }

    /// Multi-section editors need space to navigate, and can expand to the
    /// whole screen for the keyboard or a long list.
    func psycheEditorPresentation() -> some View {
        psychePanelPresentation([.fraction(0.76), .large])
    }
}

struct PsycheSettingsCanvas: View {
    @Environment(\.usesSystemSheetCanvas) private var usesSystemSheetCanvas

    var body: some View {
        (usesSystemSheetCanvas ? Color.clear : PsycheColors.bgCanvas)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct PsycheSettingsHeading: ViewModifier {
    @Environment(\.isPsycheSettings) private var settings

    func body(content: Content) -> some View {
        content
            .font(PsycheTypography.titleLarge)
            .foregroundStyle(PsycheColors.textPrimary)
            .textCase(nil)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, settings ? 0 : PsycheSpacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

struct PsycheSettingsNote: ViewModifier {
    @Environment(\.isPsycheSettings) private var settings

    func body(content: Content) -> some View {
        content
            .font(PsycheTypography.bodySmall)
            .foregroundStyle(PsycheColors.textSecondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, settings ? 0 : PsycheSpacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SettingsSwitchTint: ViewModifier {
    @Environment(\.isPsycheSettings) private var settings

    func body(content: Content) -> some View {
        if settings {
            content
        } else {
            content.tint(.green)
        }
    }
}

extension View {
    func settingsSwitchTint() -> some View { modifier(SettingsSwitchTint()) }
}

struct SettingsLeadingIcon: View {
    let systemImage: String
    var tint: PsycheCategoryTint? = nil
    @Environment(\.isPsycheSettings) private var settings

    var body: some View {
        PsycheIconView(systemName: systemImage, size: settings ? 20 : PsycheIconMetrics.action)
            .foregroundStyle(settings ? PsycheColors.iconPrimary : (tint?.color ?? PsycheColors.iconPrimary))
            .frame(width: PsycheMetrics.Settings.iconSize, height: PsycheMetrics.Settings.iconSize)
            .accessibilityHidden(true)
    }
}

typealias PsycheSettingsIconBadge = SettingsLeadingIcon
