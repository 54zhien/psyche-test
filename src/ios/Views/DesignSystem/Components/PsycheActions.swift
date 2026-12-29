import SwiftUI

/// Selection and destructive intent are separate from general prominence.
/// The material stays clear. Gold is only an inset, opaque foreground plane.
enum PsycheActionEmphasis {
    case plain, secondary, primary, destructive, glass, accent

    var foreground: Color {
        switch self {
        case .primary: return PsycheColors.interactivePrimaryLabel
        case .accent: return PsycheColors.glassButtonLabel
        case .destructive: return PsycheColors.destructiveLabel
        default: return PsycheColors.textPrimary
        }
    }

    var role: ButtonRole? { self == .destructive ? .destructive : nil }
}

enum PsycheComponentMetrics {
    static let clearRim: CGFloat = 3
    static let hit = PsycheControlHeight.standard
    static let fieldHeight: CGFloat = 50
    static let pageWidth: CGFloat = 680
    static let iconColumn = PsycheIconMetrics.listIconColumn
    static let noticeRadius = PsycheRadius.surface
    static let panelRadius = PsycheRadius.card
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
                .background(shape.inset(by: PsycheComponentMetrics.clearRim).fill(PsycheColors.glassButtonGold))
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
            .frame(minWidth: PsycheComponentMetrics.hit, maxWidth: fillsWidth ? .infinity : nil,
                   minHeight: PsycheComponentMetrics.hit)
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
    var side = PsycheComponentMetrics.hit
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
                .frame(minWidth: PsycheComponentMetrics.hit, minHeight: PsycheComponentMetrics.hit)
                .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Both labels must fit in full on one line. Intrinsic measurements ignore
/// the buttons' expand-to-fill behavior and preserve order when stacked.
struct PsycheActionPair<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        if type.isAccessibilitySize {
            VStack(spacing: PsycheSpacing.sm) { leading(); trailing() }
        } else {
            PsychePairedLayout { leading(); trailing() }
        }
    }
}

private struct PsychePairedLayout: Layout {
    private let gap = PsycheSpacing.sm

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth(subviews)
        let stack = width < idealWidth(subviews)
        let cell = ProposedViewSize(width: stack ? width : max(0, (width - gap) / 2), height: nil)
        let heights = subviews.map { $0.sizeThatFits(cell).height }
        return CGSize(width: width, height: stack ? heights.reduce(0, +) + gap : heights.max() ?? 0)
    }

    private func idealWidth(_ subviews: Subviews) -> CGFloat {
        2 * (subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0) + gap
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let stacked = bounds.width < idealWidth(subviews)
        let width = stacked ? bounds.width : max(0, (bounds.width - gap) / 2)
        let cell = ProposedViewSize(width: width, height: nil)
        var point = bounds.origin
        for item in subviews {
            item.place(at: point, anchor: .topLeading, proposal: cell)
            if stacked { point.y += item.sizeThatFits(cell).height + gap }
            else { point.x += width + gap }
        }
    }
}

struct PsycheToolMenu<Items: View>: View {
    let label: Text
    var icon: PsycheIcon = .ellipsis
    var emphasis: PsycheActionEmphasis = .glass
    @ViewBuilder var items: () -> Items

    var body: some View {
        Menu {
            items()
        } label: {
            PsycheIconView(icon, size: PsycheIconMetrics.action)
                .frame(width: PsycheComponentMetrics.hit, height: PsycheComponentMetrics.hit)
                .modifier(PsycheActionSurface(shape: Circle(), emphasis: emphasis))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
