import SwiftUI

/// This is selectable text. Pass a redacted representation before display.
/// The optional copy button is a shortcut, never an access-control boundary.
struct PsycheCodeBlock: View {
    let text: String
    var language: String? = nil
    var copy: (() -> Void)? = nil
    var wraps = false

    private var source: some View {
        Text(verbatim: text)
            .font(PsycheTypography.code)
            .foregroundStyle(PsycheColors.textPrimary)
            .fixedSize(horizontal: !wraps, vertical: true)
            .textSelection(.enabled)
            .multilineTextAlignment(.leading)
            .environment(\.layoutDirection, .leftToRight)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            if language != nil || copy != nil {
                HStack {
                    if let language {
                        Text(verbatim: language).font(PsycheTypography.labelMedium)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    Spacer()
                    if let copy {
                        PsycheIconButton(icon: .copy, label: Text("Copy"), emphasis: .plain,
                                         iconSize: PsycheIconMetrics.menu, action: copy)
                    }
                }
            }
            if wraps { source }
            else { ScrollView(.horizontal) { source }.psychePanelScrollBehavior() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PsycheSpacing.md)
        .padding(.top, copy == nil ? PsycheSpacing.md : 0)
        .padding(.bottom, PsycheSpacing.md)
        .background(PsycheColors.bgCodeBlock,
                    in: RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous))
    }
}

struct PsycheToolCard<Content: View>: View {
    let title: Text
    let summary: Text
    @Binding var expanded: Bool
    var icon: PsycheIcon = .navTools
    var tone: PsycheTone = .neutral
    var progress: Double? = nil
    @ViewBuilder var content: () -> Content
    @Environment(\.psycheReduceMotion) private var reduceMotion

    var body: some View {
        PsycheCard(spacing: PsycheSpacing.sm) {
            Button {
                withAnimation(PsycheMotion.resolved(PsycheMotion.layout, reduceMotion: reduceMotion)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: PsycheSpacing.md) {
                    PsycheIconView(icon, size: PsycheIconMetrics.action)
                        .foregroundStyle(tone.ink).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                        title.font(PsycheTypography.titleMedium).foregroundStyle(PsycheColors.textPrimary)
                        summary.font(PsycheTypography.bodyMedium).foregroundStyle(PsycheColors.textSecondary)
                    }
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    PsycheIconView(.chevronDown, size: PsycheIconMetrics.compact)
                        .foregroundStyle(PsycheColors.iconSecondary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: PsycheControlHeight.standard)
                .contentShape(Rectangle())
            }
            .buttonStyle(PsychePressableButtonStyle())
            .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
            if let progress { PsycheProgressBar(progress: progress) }
            if expanded {
                PsycheRule()
                content()
            }
        }
    }
}

/// Only a user decision. A host must report execution in a separate tool result.
enum PsycheApprovalAction { case allowOnce, deny }

enum PsycheApprovalState: CaseIterable {
    case pending, resolving, approved, denied, expired, cancelled

    var title: Text {
        switch self {
        case .pending: return Text("Awaiting approval")
        case .resolving: return Text("Sending decision…")
        case .approved: return Text("Allowed once")
        case .denied: return Text("Request denied")
        case .expired: return Text("Request expired")
        case .cancelled: return Text("Request cancelled")
        }
    }

    var tone: PsycheTone {
        switch self {
        case .pending: return .warning
        case .resolving: return .info
        case .approved: return .success
        case .denied, .expired, .cancelled: return .neutral
        }
    }

    var icon: PsycheIcon {
        switch self {
        case .pending: return .shieldCheck
        case .resolving: return .sync
        case .approved: return .checkCircle
        case .denied: return .nosign
        case .expired: return .clock
        case .cancelled: return .closeCircle
        }
    }
}

/// The host supplies already displayable text, never command history, tokens,
/// or a model object. Opening, collapsing or closing the card does not resolve it.
struct PsycheApprovalCard<ID: Hashable, Detail: View>: View {
    let requestID: ID
    let title: Text
    let summary: Text
    let state: PsycheApprovalState
    var flat = false
    let decide: (ID, PsycheApprovalAction) -> Void
    @ViewBuilder var detail: () -> Detail

    var body: some View {
        PsycheCard(surface: flat ? .flat : .standard) {
            PsycheStatusBadge(title: state.title, tone: state.tone, icon: state.icon)
            title.font(PsycheTypography.titleLarge)
                .foregroundStyle(PsycheColors.textPrimary).accessibilityAddTraits(.isHeader)
            summary.font(PsycheTypography.bodyMedium)
                .foregroundStyle(PsycheColors.textSecondary).fixedSize(horizontal: false, vertical: true)
            detail()
            switch state {
            case .pending:
                Text("Allow once applies only to this request.")
                    .font(PsycheTypography.bodySmall).foregroundStyle(PsycheColors.textSecondary)
                PsycheActionPair {
                    PsycheActionButton("Deny", emphasis: .secondary) { decide(requestID, .deny) }
                } trailing: {
                    PsycheActionButton("Allow once", emphasis: .accent) { decide(requestID, .allowOnce) }
                }
            case .resolving:
                ProgressView().frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard)
                    .accessibilityLabel(state.title)
            case .approved:
                Text("Permission granted. Check the tool result for completion.")
                    .font(PsycheTypography.bodySmall).foregroundStyle(PsycheColors.textSecondary)
            case .denied, .expired, .cancelled:
                Text("This request can no longer be approved.")
                    .font(PsycheTypography.bodySmall).foregroundStyle(PsycheColors.textSecondary)
            }
        }
        .id(requestID)
    }
}
