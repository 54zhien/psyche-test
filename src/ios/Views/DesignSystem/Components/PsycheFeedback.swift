import SwiftUI
import UIKit

/// The icon and title carry the meaning even when color is unavailable.
enum PsycheTone: CaseIterable {
    case neutral, info, success, warning, error

    var icon: PsycheIcon {
        switch self {
        case .neutral: return .circle
        case .info: return .info
        case .success: return .checkCircle
        case .warning: return .warning
        case .error: return .warningCircle
        }
    }

    var ink: Color {
        switch self {
        case .neutral: return PsycheColors.iconSecondary
        case .info: return PsycheColors.iconPrimary
        case .success: return PsycheColors.statusSuccessText
        case .warning: return PsycheColors.statusWarningText
        case .error: return PsycheColors.statusErrorText
        }
    }

    var fill: Color {
        switch self {
        case .neutral, .info: return PsycheSettingsPalette.recess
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
            title.font(PsycheTypography.labelMedium)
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
        .background(tone.fill, in: RoundedRectangle(cornerRadius: PsycheComponentMetrics.noticeRadius, style: .continuous))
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
                .foregroundStyle(PsycheColors.iconSecondary).accessibilityHidden(true)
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

enum PsycheLoadPhase {
    case loading
    case empty
    case failure(Text)
    case ready
}

/// For initial loading. Refresh an existing list in place to preserve context.
struct PsycheLoadable<Content: View>: View {
    let phase: PsycheLoadPhase
    let empty: PsycheEmptyState
    var retry: (() -> Void)? = nil
    @ViewBuilder var content: () -> Content

    @ViewBuilder var body: some View {
        switch phase {
        case .loading:
            VStack(spacing: PsycheSpacing.lg) {
                ForEach(0..<3, id: \.self) { _ in
                    HStack(spacing: PsycheSpacing.md) {
                        PsycheSkeletonView(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard,
                                           cornerRadius: PsycheControlHeight.standard / 2)
                        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                            PsycheSkeletonView()
                            PsycheSkeletonView(height: PsycheSpacing.md).padding(.trailing, PsycheSpacing.xxxl)
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore).accessibilityLabel(Text("Loading"))
        case .empty:
            empty
        case .failure(let reason):
            PsycheNotice(title: Text("Couldn’t load content"), message: reason,
                         tone: .error, actionTitle: Text("Retry"), action: retry)
        case .ready:
            content()
        }
    }
}

struct PsycheTransientNotice: Identifiable {
    let id = UUID()
    let message: String
    let tone: PsycheTone

    init(_ title: String.LocalizationValue, tone: PsycheTone = .success) {
        self.init(message: AppLocalized(title), tone: tone)
    }

    init(message: String, tone: PsycheTone = .success) {
        self.message = message
        self.tone = tone
    }
}

private struct PsycheTransientNoticeHost: ViewModifier {
    @Binding var notice: PsycheTransientNotice?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.psycheReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if let current = notice {
                PsycheNotice(title: Text(verbatim: current.message), tone: current.tone, dismiss: { notice = nil })
                    .frame(maxWidth: PsycheComponentMetrics.pageWidth)
                    .padding(.horizontal, PsycheSpacing.lg).padding(.vertical, PsycheSpacing.sm)
                    .task(id: current.id) {
                        if voiceOver {
                            UIAccessibility.post(notification: .announcement, argument: current.message)
                        }
                        // A replacement gets its own full duration.
                        do { try await Task.sleep(nanoseconds: voiceOver ? 7_000_000_000 : 2_800_000_000) }
                        catch { return }
                        guard notice?.id == current.id else { return }
                        withAnimation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)) {
                            notice = nil
                        }
                    }
            }
        }
    }
}

extension View {
    func psycheTransientNotice(_ notice: Binding<PsycheTransientNotice?>) -> some View {
        modifier(PsycheTransientNoticeHost(notice: notice))
    }
}
