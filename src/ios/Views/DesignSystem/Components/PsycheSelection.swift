import SwiftUI

/// Stable IDs are part of the caller's model. The label may change with the locale.
struct PsycheOption<ID: Hashable>: Identifiable {
    let id: ID
    let title: Text
    var detail: Text? = nil
    var icon: PsycheIcon? = nil
    var enabled = true
}

struct PsycheChoiceRow: View {
    let title: Text
    var detail: Text? = nil
    var icon: PsycheIcon? = nil
    let selected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(spacing: PsycheSpacing.md) {
                if let icon {
                    PsycheIconView(icon, size: PsycheIconMetrics.action)
                        .frame(width: PsycheComponentMetrics.iconColumn).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                    title.font(selected ? PsycheTypography.titleMedium : PsycheTypography.bodyLarge)
                    if let detail {
                        detail.font(PsycheTypography.bodyMedium).foregroundStyle(PsycheColors.textSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                PsycheIconView(.check, size: PsycheIconMetrics.menu)
                    .opacity(selected ? 1 : 0).accessibilityHidden(true)
            }
            .foregroundStyle(PsycheColors.textPrimary)
            .padding(.vertical, PsycheSpacing.smPlus)
            .frame(minHeight: PsycheControlHeight.settingsRow)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct PsycheChoiceList<ID: Hashable>: View {
    let options: [PsycheOption<ID>]
    @Binding var selection: ID
    var onSelect: ((ID) -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            ForEach(options) { option in
                if option.id != options.first?.id { PsycheRule() }
                PsycheChoiceRow(title: option.title, detail: option.detail, icon: option.icon,
                                selected: selection == option.id) {
                    if selection != option.id {
                        selection = option.id
                        PsycheHaptics.play(.selection)
                    }
                    onSelect?(option.id)
                }
                .disabled(!option.enabled)
            }
        }
    }
}

struct PsycheFilterChip: View {
    let title: Text
    var count: Int? = nil
    var selected = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: PsycheSpacing.xsPlus) {
                if selected {
                    PsycheIconView(.check, size: PsycheIconMetrics.badge).accessibilityHidden(true)
                }
                title
                if let count { Text(count, format: .number).monospacedDigit() }
            }
            .font(PsycheTypography.labelLarge)
            .padding(.horizontal, PsycheSpacing.md)
            .padding(.vertical, PsycheSpacing.xsPlus)
            .frame(minHeight: PsycheControlHeight.compact)
            .modifier(PsycheActionSurface(shape: Capsule(), emphasis: selected ? .primary : .secondary))
            .frame(minWidth: PsycheComponentMetrics.hit, minHeight: PsycheComponentMetrics.hit)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct PsycheChoiceMenu<ID: Hashable>: View {
    let label: Text
    let options: [PsycheOption<ID>]
    @Binding var selection: ID

    var body: some View {
        Menu {
            Picker(selection: $selection) {
                ForEach(options) { option in
                    option.title.tag(option.id).disabled(!option.enabled)
                }
            } label: { label }
        } label: {
            HStack(spacing: PsycheSpacing.sm) {
                (options.first { $0.id == selection }?.title ?? label)
                    .font(PsycheTypography.titleSmall).lineLimit(2)
                PsycheIconView(.chevronUpDown, size: PsycheIconMetrics.compact)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, PsycheSpacing.md)
            .padding(.vertical, PsycheSpacing.sm)
            .frame(minHeight: PsycheComponentMetrics.hit)
            .modifier(PsycheActionSurface(shape: Capsule(), emphasis: .secondary))
        }
        .disabled(!options.contains(where: \.enabled))
        .accessibilityLabel(label)
        .accessibilityValue(options.first { $0.id == selection }?.title ?? Text(verbatim: ""))
    }
}

/// For short, mutually exclusive labels. The fallback is a single accessible
/// menu, so an increase in text size never turns the choices into ellipses.
struct PsycheSegments<ID: Hashable>: View {
    let label: Text
    let options: [PsycheOption<ID>]
    @Binding var selection: ID
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.psycheReduceMotion) private var reduceMotion

    var body: some View {
        if type.isAccessibilitySize || options.count > 4 {
            menu
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PsycheSpacing.xxs) {
                    ForEach(options) { option in
                        let selected = selection == option.id
                        Button {
                            guard selection != option.id else { return }
                            selection = option.id
                            PsycheHaptics.play(.selection)
                        } label: {
                            option.title.font(PsycheTypography.labelLarge)
                                .fixedSize(horizontal: true, vertical: true)
                                .padding(.horizontal, PsycheSpacing.md)
                                .frame(minWidth: PsycheComponentMetrics.hit, minHeight: PsycheControlHeight.compact)
                                .background(Capsule().fill(selected ? PsycheColors.bgElevatedPrimary : Color.clear))
                                .frame(minHeight: PsycheComponentMetrics.hit)
                                .contentShape(Rectangle())
                        }
                        .foregroundStyle(selected ? PsycheColors.textPrimary : PsycheColors.textSecondary)
                        .buttonStyle(PsychePressableButtonStyle())
                        .disabled(!option.enabled)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, PsycheSpacing.xs)
                .background(Capsule().fill(PsycheSettingsPalette.recess))
                .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: selection)
                menu
            }
        }
    }

    private var menu: some View {
        PsycheChoiceMenu(label: label, options: options, selection: $selection)
    }
}

/// The composer owns the stone, particle stream, detents, gestures and feedback.
/// Here its Back action returns to a compact summary of the same selection.
/// A model's boolean enable/disable capability is separate from its effort tiers.
struct PsycheEffortPicker: View {
    let levels: [ThinkingLevel]
    @Binding var selection: ThinkingLevel?
    @Environment(\.colorScheme) private var scheme
    @State private var expanded = true

    @ViewBuilder var body: some View {
        let stops = levels.filter(\.isEnabled)
        if stops.count > 1 {
            if expanded {
                BotThinkingControl(levels: stops, selection: $selection, returnToEditor: { expanded = false })
                    .id(stops)
                    .task(id: scheme) { @MainActor in
                        ThinkingGoldStream.prepareArtwork()
                        let index = selection.flatMap { stops.firstIndex(of: $0) } ?? 0
                        let rank = CGFloat(index) / CGFloat(stops.count - 1)
                        ThinkingGoldStone.prepareArtwork(rank: rank, dark: scheme == .dark)
                    }
            } else {
                Button { expanded = true } label: {
                    HStack(spacing: PsycheSpacing.sm) {
                        PsycheIconView(.thinking, size: PsycheIconMetrics.action)
                        Text("Thinking Level").font(PsycheTypography.titleMedium)
                        Spacer(minLength: PsycheSpacing.sm)
                        Text(verbatim: selectedTitle(in: stops))
                            .font(PsycheTypography.bodyMedium).foregroundStyle(PsycheColors.textSecondary)
                        PsycheIconView(systemName: "chevron.right", size: PsycheIconMetrics.compact)
                    }
                    .frame(minHeight: PsycheComponentMetrics.hit)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PsychePressableButtonStyle())
                .foregroundStyle(PsycheColors.textPrimary)
            }
        }
    }

    private func selectedTitle(in stops: [ThinkingLevel]) -> String {
        guard let selection, stops.contains(selection) else { return AppLocalized("Default") }
        return selection.displayName
    }
}
