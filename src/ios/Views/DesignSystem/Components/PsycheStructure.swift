import SwiftUI

/// A single device pixel, aligned with the content column of its owner.
struct PsycheRule: View {
    var inset: CGFloat = 0
    @Environment(\.displayScale) private var scale
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        Rectangle().fill(contrast == .increased ? PsycheColors.borderHeavy : PsycheColors.separator)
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
        let fill = surface == .inset ? PsycheSettingsPalette.recess : PsycheColors.bgElevatedPrimary
        VStack(alignment: .leading, spacing: spacing) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(flat ? 0 : padding)
            .background(shape.fill(flat ? Color.clear : fill))
            .overlay {
                if surface == .standard || (!flat && contrast == .increased) {
                    shape.strokeBorder(contrast == .increased ? PsycheColors.borderHeavy : PsycheColors.borderDefault,
                                       lineWidth: PsycheMetrics.AgentCard.borderWidth)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// A section supplies headings and rhythm, not another decorative container.
struct PsycheSection<Content: View>: View {
    let title: Text
    var note: Text? = nil
    var spacing = PsycheSpacing.md
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            title.font(PsycheTypography.titleLarge)
                .foregroundStyle(PsycheColors.textPrimary).accessibilityAddTraits(.isHeader)
            content()
            if let note {
                note.font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A row label, never a nested Button. Wrap with Button, Menu or NavigationLink.
struct PsycheListRow: View {
    let title: Text
    var detail: Text? = nil
    var icon: PsycheIcon? = nil
    var value: Text? = nil
    var disclosure = false
    var destructive = false
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        HStack(spacing: PsycheSpacing.md) {
            if let icon {
                PsycheIconView(icon, size: PsycheIconMetrics.action)
                    .frame(width: PsycheComponentMetrics.iconColumn)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                title.font(PsycheTypography.bodyLarge)
                if let detail { detail.foregroundStyle(PsycheColors.textSecondary).font(PsycheTypography.bodyMedium) }
                if type.isAccessibilitySize, let value { value.foregroundStyle(PsycheColors.textSecondary) }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !type.isAccessibilitySize, let value {
                value.font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if disclosure {
                PsycheIconView(.chevronRight, size: PsycheIconMetrics.compact)
                    .foregroundStyle(PsycheColors.iconDisclosure)
                    .flipsForRightToLeftLayoutDirection(true)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(destructive ? PsycheColors.destructiveLabel : PsycheColors.textPrimary)
        .padding(.vertical, PsycheSpacing.smPlus)
        .frame(maxWidth: .infinity, minHeight: detail == nil ? PsycheControlHeight.settingsRow : PsycheControlHeight.settingsNavMultiLine)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// For compact custom surfaces that do not already have system navigation.
struct PsycheBar<Leading: View, Trailing: View>: View {
    let title: Text
    var subtitle: Text? = nil
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.dynamicTypeSize) private var type

    private var heading: some View {
        VStack(spacing: PsycheSpacing.xxs) {
            title.font(PsycheTypography.titleMedium)
            if let subtitle {
                subtitle.font(PsycheTypography.bodySmall).foregroundStyle(PsycheColors.textSecondary)
            }
        }.multilineTextAlignment(.center)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity)
    }

    var body: some View {
        VStack(spacing: PsycheSpacing.xs) {
            HStack(spacing: PsycheSpacing.sm) {
                leading()
                if type.isAccessibilitySize { Spacer() }
                else { heading }
                trailing()
            }
            if type.isAccessibilitySize { heading }
        }
        .frame(minHeight: HomeDockMetrics.topBarInsetHeight)
        .padding(.horizontal, HomeDockMetrics.toolbarInset)
    }
}

struct PsycheFileRow: View {
    let name: String
    var detail: Text? = nil
    var directory = false
    var progress: Double? = nil
    var open: (() -> Void)? = nil
    var remove: (() -> Void)? = nil

    private var label: some View {
        HStack(spacing: PsycheSpacing.md) {
            PsycheFileTypeIconView(fileName: name, isDirectory: directory, size: PsycheIconMetrics.emptyState)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                Text(verbatim: name).font(PsycheTypography.titleSmall)
                    .lineLimit(2).truncationMode(.middle)
                if let detail { detail.font(PsycheTypography.bodySmall).foregroundStyle(PsycheColors.textSecondary) }
                if let progress { PsycheProgressBar(progress: progress) }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(PsycheColors.textPrimary)
        .frame(minHeight: PsycheControlHeight.settingsRow)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        HStack(spacing: PsycheSpacing.sm) {
            if let open {
                Button(action: open) { label }.buttonStyle(PsychePressableButtonStyle())
            } else { label }
            if let remove {
                PsycheIconButton(icon: .close, label: Text("Remove") + Text(verbatim: " " + name),
                                 emphasis: .plain, iconSize: PsycheIconMetrics.inline, action: remove)
            }
        }
    }
}
