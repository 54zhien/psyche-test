import SwiftUI

struct PsycheFilterChip: View {
    let title: Text
    var count: Int? = nil
    var selected = false
    var grouped = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: PsycheSpacing.xsPlus) {
                if selected && !grouped {
                    PsycheIconView(.check, size: PsycheIconMetrics.badge).accessibilityHidden(true)
                }
                title
                if let count { Text(count, format: .number).monospacedDigit() }
            }
            .font(PsycheTypography.labelLarge)
            .padding(.horizontal, PsycheSpacing.md)
            .padding(.vertical, PsycheSpacing.xsPlus)
            .frame(minHeight: PsycheControlHeight.compact)
            .modifier(PsycheActionSurface(shape: Capsule(), emphasis: selected ? .primary : (grouped ? .plain : .secondary)))
            .frame(minWidth: PsycheControlHeight.standard, minHeight: PsycheControlHeight.standard)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// For short, mutually exclusive labels. The fallback is a single accessible
/// menu, so an increase in text size never turns the choices into ellipses.
struct PsycheSegments<ID: Hashable>: View {
    let label: Text
    let options: [ID]
    var isEnabled: (ID) -> Bool = { _ in true }
    @Binding var selection: ID
    let title: (ID) -> Text
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.psycheReduceMotion) private var reduceMotion

    var body: some View {
        if type.isAccessibilitySize || options.count > 4 {
            menu
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PsycheSpacing.xxs) {
                    ForEach(options, id: \.self) { option in
                        PsycheFilterChip(title: title(option), selected: selection == option, grouped: true) {
                            guard selection != option else { return }
                            selection = option
                            PsycheHaptics.play(.selection)
                        }
                        .fixedSize(horizontal: true, vertical: true)
                        .disabled(!isEnabled(option))
                    }
                }
                .padding(.horizontal, PsycheSpacing.xs)
                .background(Capsule().fill(PsycheColors.bgRecess))
                .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: selection)
                menu
            }
        }
    }

    private var menu: some View {
        Menu {
            Picker(selection: $selection) {
                ForEach(options, id: \.self) { option in
                    title(option).tag(option).disabled(!isEnabled(option))
                }
            } label: { label }
        } label: {
            HStack(spacing: PsycheSpacing.sm) {
                (options.contains(selection) ? title(selection) : label)
                    .font(PsycheTypography.titleSmall).lineLimit(2)
                PsycheIconView(.chevronUpDown, size: PsycheIconMetrics.compact)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, PsycheSpacing.md)
            .padding(.vertical, PsycheSpacing.sm)
            .frame(minHeight: PsycheControlHeight.standard)
            .modifier(PsycheActionSurface(shape: Capsule(), emphasis: .secondary))
        }
        .disabled(!options.contains(where: isEnabled))
        .accessibilityLabel(label)
        .accessibilityValue(options.contains(selection) ? title(selection) : Text(verbatim: ""))
    }
}
