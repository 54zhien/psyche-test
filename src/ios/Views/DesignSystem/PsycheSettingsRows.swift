import SwiftUI

/// Navigation hubs opt into icons. Controls below them default to text-first rows.
private struct PsycheSettingsShowsLeadingIconsKey: EnvironmentKey {
    static let defaultValue = false
}

/// Hosts may override the vertical gap without changing row appearance.
private struct PsycheSettingsSectionGapKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var psycheSettingsSectionGap: CGFloat? {
        get { self[PsycheSettingsSectionGapKey.self] }
        set { self[PsycheSettingsSectionGapKey.self] = newValue }
    }

    var psycheSettingsShowsLeadingIcons: Bool {
        get { self[PsycheSettingsShowsLeadingIconsKey.self] }
        set { self[PsycheSettingsShowsLeadingIconsKey.self] = newValue }
    }
}

extension View {
    /// Keep the Settings treatment across navigation and sheet boundaries.
    func psycheSettingsScope() -> some View {
        environment(\.psycheSettingsSectionGap, PsycheMetrics.Settings.sectionGap)
    }
}

struct PsycheSettingsScrollPage<Content: View>: View {
    var bottomInset: CGFloat = PsycheSpacing.xxxl
    @ViewBuilder let content: () -> Content
    @Environment(\.psycheSettingsSectionGap) private var sectionGap

    var body: some View {
        let scroll = ScrollView {
            LazyVStack(alignment: .leading, spacing: sectionGap ?? PsycheMetrics.Settings.sectionGap) {
                content()
            }
            .padding(.horizontal, PsycheMetrics.Settings.pageInset)
            .padding(.top, PsycheSpacing.md)
            .padding(.bottom, bottomInset)
        }
        .background(PsycheSettingsCanvas())
        .scrollContentBackground(.hidden)
        .modifier(SettingsNavBarChromeModifier())

        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
            scroll
                .modifier(PsycheTopScrollEdgeHostModifier(extraHeight: PsycheMetrics.Conversation.topFadeExtraHeight))
        } else {
            scroll
        }
    }
}

/// Some tools also open from the terminal, outside the Settings stack.
struct PsycheSettingsCardGroup<Content: View>: View {
    let title: Text
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            title.settingsHeading()
                .padding(.bottom, PsycheSpacing.sm)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PsycheSettingsControlRow: ViewModifier {
    let minHeight: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(.vertical, PsycheSpacing.sm)
            .font(PsycheTypography.bodyLarge)
            .frame(maxWidth: .infinity, minHeight: minHeight,
                   alignment: .leading)
            .contentShape(Rectangle())
    }
}

struct PsycheSettingsSection<Content: View>: View {
    let title: LocalizedStringKey?
    let footer: LocalizedStringKey?
    @ViewBuilder let content: () -> Content

    init(
        _ title: LocalizedStringKey? = nil,
        footer: LocalizedStringKey? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.footer = footer
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title)
                    .settingsHeading()
                    .padding(.bottom, PsycheSpacing.sm)
            }

            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let footer {
                Text(footer)
                    .settingsFooter()
                    .padding(.top, PsycheSpacing.xxs)
            }
        }
    }
}

/// The separator begins under the title, leaving the icon column clear.
struct PsycheSettingsDivider: View {
    var leadingInset: CGFloat? = nil
    @Environment(\.psycheSettingsShowsLeadingIcons) private var showsLeadingIcons

    var body: some View {
        PsycheRule(inset: leadingInset ?? (showsLeadingIcons ? PsycheMetrics.Settings.lineInset : 0))
    }
}

struct PsycheSettingsNavRow<Destination: View, Trailing: View>: View {
    @Environment(\.psycheSettingsSectionGap) private var sectionGap
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey?
    let systemImage: String?
    let icon: PsycheIcon?
    let tint: PsycheCategoryTint?
    let showsDisclosure: Bool
    @ViewBuilder let destination: () -> Destination
    @ViewBuilder let trailing: () -> Trailing

    init(
        _ title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        systemImage: String? = nil,
        icon: PsycheIcon? = nil,
        tint: PsycheCategoryTint? = nil,
        showsDisclosure: Bool = true,
        @ViewBuilder trailing: @escaping () -> Trailing,
        @ViewBuilder destination: @escaping () -> Destination
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.icon = icon
        self.tint = tint
        self.showsDisclosure = showsDisclosure
        self.trailing = trailing
        self.destination = destination
    }

    var body: some View {
        NavigationLink(destination: destination()
            .environment(\.psycheSettingsShowsLeadingIcons, false)
            .environment(\.psycheSettingsSectionGap, sectionGap)) {
            PsycheSettingsRowContent(
                title: title,
                subtitle: subtitle,
                systemImage: systemImage,
                tint: tint,
                icon: icon,
                showsDisclosure: showsDisclosure,
                trailing: trailing
            )
        }
        .buttonStyle(PsycheNavigationButtonStyle())
    }
}

extension PsycheSettingsNavRow where Trailing == EmptyView {
    init(
        _ title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        systemImage: String? = nil,
        icon: PsycheIcon? = nil,
        tint: PsycheCategoryTint? = nil,
        showsDisclosure: Bool = true,
        @ViewBuilder destination: @escaping () -> Destination
    ) {
        self.init(
            title,
            subtitle: subtitle,
            systemImage: systemImage,
            icon: icon,
            tint: tint,
            showsDisclosure: showsDisclosure,
            trailing: { EmptyView() },
            destination: destination
        )
    }
}

struct PsycheSettingsActionRow<Trailing: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey?
    let systemImage: String?
    let icon: PsycheIcon?
    let tint: PsycheCategoryTint?
    let isDestructive: Bool
    let showsDisclosure: Bool
    let action: () -> Void
    @ViewBuilder let trailing: () -> Trailing

    init(
        _ title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        systemImage: String? = nil,
        icon: PsycheIcon? = nil,
        tint: PsycheCategoryTint? = nil,
        isDestructive: Bool = false,
        showsDisclosure: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.icon = icon
        self.tint = tint
        self.isDestructive = isDestructive
        self.showsDisclosure = showsDisclosure
        self.action = action
        self.trailing = trailing
    }

    var body: some View {
        Button {
            PsycheHaptics.play(showsDisclosure ? .navigate : .tap)
            action()
        } label: {
            PsycheSettingsRowContent(
                title: title,
                subtitle: subtitle,
                systemImage: systemImage,
                tint: isDestructive ? .red : tint,
                icon: icon,
                titleColor: isDestructive ? PsycheColors.statusErrorText : PsycheColors.textPrimary,
                showsDisclosure: showsDisclosure,
                trailing: trailing
            )
        }
        .buttonStyle(PsychePressableButtonStyle())
    }
}

extension PsycheSettingsActionRow where Trailing == EmptyView {
    init(
        _ title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        systemImage: String? = nil,
        icon: PsycheIcon? = nil,
        tint: PsycheCategoryTint? = nil,
        isDestructive: Bool = false,
        showsDisclosure: Bool = false,
        action: @escaping () -> Void
    ) {
        self.init(
            title,
            subtitle: subtitle,
            systemImage: systemImage,
            icon: icon,
            tint: tint,
            isDestructive: isDestructive,
            showsDisclosure: showsDisclosure,
            action: action,
            trailing: { EmptyView() }
        )
    }
}

struct PsycheSettingsToggleRow: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey?
    let systemImage: String?
    let tint: PsycheCategoryTint?
    @Binding var isOn: Bool

    init(
        _ title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        systemImage: String? = nil,
        tint: PsycheCategoryTint? = nil,
        isOn: Binding<Bool>
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.tint = tint
        self._isOn = isOn
    }

    @Environment(\.psycheSettingsShowsLeadingIcons) private var showsLeadingIcons

    var body: some View {
        HStack(spacing: PsycheMetrics.Settings.iconSpacing) {
            if showsLeadingIcons, let systemImage {
                SettingsLeadingIcon(systemImage: systemImage, tint: tint)
            }
            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(title)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            }
            Spacer(minLength: PsycheSpacing.sm)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .settingsSwitchTint()
        }
        .padding(.vertical, PsycheSpacing.md)
        .frame(
            maxWidth: .infinity,
            minHeight: subtitle == nil ? PsycheControlHeight.settingsToggle : PsycheControlHeight.settingsNavMultiLine,
            alignment: .leading
        )
        .contentShape(Rectangle())
    }
}

struct PsycheSettingsRowContent<Trailing: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey?
    let systemImage: String?
    let tint: PsycheCategoryTint?
    var icon: PsycheIcon?
    var titleColor: Color
    var showsDisclosure: Bool
    @ViewBuilder let trailing: () -> Trailing

    @Environment(\.psycheSettingsShowsLeadingIcons) private var showsLeadingIcons

    init(
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        systemImage: String? = nil,
        tint: PsycheCategoryTint? = nil,
        icon: PsycheIcon? = nil,
        titleColor: Color = PsycheColors.textPrimary,
        showsDisclosure: Bool = true,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.tint = tint
        self.icon = icon
        self.titleColor = titleColor
        self.showsDisclosure = showsDisclosure
        self.trailing = trailing
    }

    private var leadingIcon: PsycheIconView? {
        let size = PsycheIconMetrics.menu
        if let icon { return PsycheIconView(icon, size: size) }
        return systemImage.map { PsycheIconView(systemName: $0, size: size) }
    }

    var body: some View {
        let destructive = titleColor == PsycheColors.statusErrorText
        HStack(spacing: PsycheMetrics.Settings.iconSpacing) {
            if showsLeadingIcons, let leadingIcon {
                leadingIcon
                    .foregroundStyle(destructive ? PsycheColors.statusErrorText : (tint?.color ?? PsycheColors.iconPrimary))
                    .frame(width: PsycheMetrics.Settings.iconSize, height: PsycheMetrics.Settings.iconSize)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(titleColor)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let subtitle {
                    Text(subtitle)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: PsycheSpacing.sm)
            trailing()
            if showsDisclosure {
                PsycheIconView(.chevronRight, size: PsycheIconMetrics.compact)
                    .foregroundStyle(PsycheColors.iconDisclosure.opacity(0.75))
                    .flipsForRightToLeftLayoutDirection(true)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, subtitle == nil ? PsycheSpacing.lg : PsycheSpacing.mdPlus)
        .frame(
            maxWidth: .infinity,
            minHeight: subtitle == nil ? PsycheControlHeight.settingsRow : PsycheControlHeight.settingsNavMultiLine,
            alignment: .leading
        )
        .contentShape(Rectangle())
    }
}
