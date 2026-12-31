import SwiftUI

/// The icon and title carry the meaning even when color is unavailable.
enum PsycheTone {
    case neutral, info, success, warning, error

    fileprivate var icon: PsycheIcon {
        switch self {
        case .neutral: return .circle
        case .info: return .info
        case .success: return .checkCircle
        case .warning: return .warning
        case .error: return .warningCircle
        }
    }

    fileprivate var ink: Color {
        switch self {
        case .neutral: return PsycheColors.iconSecondary
        case .info: return PsycheColors.iconPrimary
        case .success: return PsycheColors.statusSuccessText
        case .warning: return PsycheColors.statusWarningText
        case .error: return PsycheColors.statusErrorText
        }
    }

    fileprivate var fill: Color {
        switch self {
        case .neutral, .info: return PsycheColors.bgRecess
        case .success: return PsycheColors.statusSuccessBg
        case .warning: return PsycheColors.statusWarningBg
        case .error: return PsycheColors.statusErrorBg
        }
    }
}

struct PsycheStatusBadge: View {
    let title: Text
    var tone: PsycheTone = .neutral
    var icon: PsycheIcon? = nil
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        HStack(spacing: PsycheSpacing.xs) {
            PsycheIconView(icon ?? tone.icon, size: PsycheIconMetrics.inline)
                .foregroundStyle(tone.ink).accessibilityHidden(true)
            title.font(PsycheTypography.captionBold)
                .foregroundStyle(PsycheColors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, PsycheSpacing.xs)
        .padding(.horizontal, PsycheSpacing.smPlus)
        .background(tone.fill, in: RoundedRectangle(cornerRadius: type.isAccessibilitySize ? PsycheRadius.control : PsycheRadius.surface, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// An action is always paired with a name. A retry stays available until
/// the host changes state. It must never disappear with a transient toast.
struct PsycheNotice: View {
    let title: Text
    var message: Text? = nil
    var tone: PsycheTone = .info
    var actionTitle: Text? = nil
    var action: (() -> Void)? = nil
    var dismiss: (() -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var type

    private var symbol: some View {
        PsycheIconView(tone.icon, size: PsycheIconMetrics.action)
            .foregroundStyle(tone.ink).accessibilityHidden(true)
            .frame(minHeight: PsycheControlHeight.standard)
    }

    @ViewBuilder private var close: some View {
        if let dismiss {
            PsycheIconButton(icon: .close, label: Text("Close"), emphasis: .plain,
                             iconSize: PsycheIconMetrics.inline, action: dismiss)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if type.isAccessibilitySize { HStack { symbol; Spacer(); close } }
            HStack(alignment: .top, spacing: PsycheSpacing.smPlus) {
                if !type.isAccessibilitySize { symbol }
                VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                    title.font(PsycheTypography.titleSmall)
                    if let message { message.font(PsycheTypography.bodyMedium) }
                    if let actionTitle, let action {
                        Button(action: action) {
                            actionTitle.font(PsycheTypography.labelLarge).underline()
                                .frame(minHeight: PsycheControlHeight.standard)
                                .contentShape(Rectangle())
                        }.buttonStyle(PsychePressableButtonStyle())
                    }
                }
                .foregroundStyle(PsycheColors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard, alignment: .leading)
                if !type.isAccessibilitySize { close }
            }
        }
        .padding(.leading, PsycheSpacing.md)
        .padding(.trailing, dismiss == nil ? PsycheSpacing.md : PsycheSpacing.xs)
        .padding(.vertical, message == nil ? PsycheSpacing.xs : PsycheSpacing.md)
        .modifier(PsycheFloatingGlassSurface(
            shape: RoundedRectangle(
                cornerRadius: PsycheRadius.concentric(inner: PsycheRadius.control, padding: PsycheSpacing.xs),
                style: .continuous
            ),
            interactive: false,
            tint: tone == .error ? PsycheColors.glassErrorTint : tone.fill.opacity(0.45),
            opaqueFallback: tone == .neutral || tone == .info ? PsycheColors.bgElevatedPrimary : tone.fill
        ))
        .accessibilityElement(children: .contain)
    }
}

struct PsycheEmptyState: View {
    let icon: PsycheIcon
    let title: Text
    var message: Text? = nil
    var actionTitle: Text? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: PsycheSpacing.md) {
            PsycheIconView(icon, size: PsycheIconMetrics.emptyState)
                .foregroundStyle(PsycheColors.iconSecondary)
                .padding(PsycheSpacing.lg)
                .background(PsycheColors.bgRecess, in: Circle())
                .accessibilityHidden(true)
            title.font(PsycheTypography.titleLarge)
                .foregroundStyle(PsycheColors.textPrimary).accessibilityAddTraits(.isHeader)
            if let message {
                message.font(PsycheTypography.bodyMedium).foregroundStyle(PsycheColors.textSecondary)
            }
            if let actionTitle, let action {
                PsycheActionButton(actionTitle, emphasis: .secondary, fillsWidth: false, action: action)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, PsycheSpacing.xxl)
        .frame(maxWidth: .infinity)
    }
}
