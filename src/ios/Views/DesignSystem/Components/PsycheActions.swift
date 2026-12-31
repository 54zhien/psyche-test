import SwiftUI

/// Selection and destructive intent are separate from general prominence.
/// The material stays clear. Gold is only an inset, opaque foreground plane.
enum PsycheActionEmphasis {
    case plain, secondary, primary, destructive, glass, accent

    fileprivate var foreground: Color {
        switch self {
        case .primary: return PsycheColors.interactivePrimaryLabel
        case .accent: return PsycheColors.glassButtonLabel
        case .destructive: return PsycheColors.destructiveLabel
        default: return PsycheColors.textPrimary
        }
    }

    fileprivate var role: ButtonRole? { self == .destructive ? .destructive : nil }
}

struct PsycheActionSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let emphasis: PsycheActionEmphasis

    @ViewBuilder func body(content: Content) -> some View {
        let label = content.foregroundStyle(emphasis.foreground).contentShape(shape)
        switch emphasis {
        case .glass:
            label.modifier(PsycheFloatingGlassSurface(shape: shape))
        case .accent:
            label
                .background(shape.inset(by: PsycheSpacing.glassRim).fill(PsycheColors.glassButtonGold))
                .modifier(PsycheFloatingGlassSurface(shape: shape))
        case .primary:
            label.background(shape.fill(PsycheColors.interactivePrimaryBg))
        case .secondary:
            label.background(shape.fill(PsycheColors.interactiveSecondaryBg))
        case .destructive:
            label.background(shape.fill(PsycheColors.statusErrorBg))
        case .plain:
            label
        }
    }
}

struct PsycheActionButton: View {
    let title: Text
    var icon: PsycheIcon?
    var emphasis: PsycheActionEmphasis
    var fillsWidth: Bool
    var busy: Bool
    var feedback: PsycheHaptics.Cue?
    let action: () -> Void

    init(_ title: Text, icon: PsycheIcon? = nil, emphasis: PsycheActionEmphasis = .primary,
         fillsWidth: Bool = true, busy: Bool = false, feedback: PsycheHaptics.Cue? = nil,
         action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.emphasis = emphasis
        self.fillsWidth = fillsWidth
        self.busy = busy
        self.feedback = feedback
        self.action = action
    }

    init(_ title: LocalizedStringKey, icon: PsycheIcon? = nil, emphasis: PsycheActionEmphasis = .primary,
         fillsWidth: Bool = true, busy: Bool = false, feedback: PsycheHaptics.Cue? = nil,
         action: @escaping () -> Void) {
        self.init(Text(title), icon: icon, emphasis: emphasis, fillsWidth: fillsWidth,
                  busy: busy, feedback: feedback, action: action)
    }

    var body: some View {
        Button(role: emphasis.role) {
            guard !busy else { return }
            if let feedback { PsycheHaptics.play(feedback) }
            action()
        } label: {
            HStack(spacing: PsycheSpacing.sm) {
                if busy {
                    ProgressView().tint(emphasis.foreground).accessibilityHidden(true)
                } else if let icon {
                    PsycheIconView(icon, size: PsycheIconMetrics.inline).accessibilityHidden(true)
                }
                title.font(PsycheTypography.titleMedium).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, PsycheSpacing.lg)
            .padding(.vertical, PsycheSpacing.smPlus)
            .frame(minWidth: PsycheControlHeight.standard, maxWidth: fillsWidth ? .infinity : nil,
                   minHeight: PsycheControlHeight.standard)
            .modifier(PsycheActionSurface(shape: Capsule(), emphasis: emphasis))
        }
        .buttonStyle(PsychePressableButtonStyle())
        .disabled(busy)
        .accessibilityLabel(title)
        .accessibilityValue(busy ? Text("In progress") : Text(verbatim: ""))
    }
}

/// Icon and hit target have independent dimensions, including the 32 pt composer glyph well.
struct PsycheIconButton: View {
    let icon: PsycheIcon
    let label: Text
    var emphasis: PsycheActionEmphasis = .glass
    var side = PsycheControlHeight.standard
    var iconSize = PsycheIconMetrics.action
    var selected = false
    var feedback: PsycheHaptics.Cue? = nil
    let action: () -> Void

    var body: some View {
        Button(role: emphasis.role) {
            if let feedback { PsycheHaptics.play(feedback) }
            action()
        } label: {
            PsycheIconView(icon, size: iconSize)
                .frame(width: side, height: side)
                .modifier(PsycheActionSurface(shape: Circle(), emphasis: emphasis))
                .frame(minWidth: PsycheControlHeight.standard, minHeight: PsycheControlHeight.standard)
                .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
