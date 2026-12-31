import SwiftUI

struct BotApprovalBannerHost: View {
    let sessionIds: [String]
    let maximumWidth: CGFloat?
    let sideInset: CGFloat

    @ObservedObject private var center = BotApprovalCenter.shared
    @ObservedObject private var botStore = BotStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let requests = center.presentedApprovals(inSessions: sessionIds)
        Group {
            if let request = requests.first {
                BotApprovalCardView(
                    request: request,
                    bot: botStore.bot(id: request.botId),
                    remaining: requests.count - 1,
                    onAllow: { center.approve(id: request.id) },
                    onDeny: { center.deny(id: request.id) }
                )
                .id(request.id)
                .composerDockWidth(maximumWidth, inset: sideInset)
                .padding(.vertical, PsycheSpacing.sm)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.96, anchor: .bottom).combined(with: .opacity))
            }
        }
        .animation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion), value: requests.first?.id)
    }
}

struct BotApprovalCardView: View {
    let request: BotApprovalRequest
    let bot: BotProfile?
    let remaining: Int
    let onAllow: () -> Void
    let onDeny: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    private var botDisplayName: String {
        let live = bot?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return live.isEmpty ? request.botName : live
    }

    private var arguments: String {
        let text = (request.commandPreview ?? request.argumentSummary)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if request.toolName == "shell_execute", text.hasPrefix("command: ") {
            return String(text.dropFirst("command: ".count))
        }
        return text
    }

    var body: some View {
        VStack(spacing: PsycheSpacing.md) {
            ViewThatFits(in: .vertical) {
                details.fixedSize(horizontal: false, vertical: true)
                ScrollView { details }
                    .psychePanelScrollBehavior()
            }
            .frame(maxHeight: 216)
            actions.layoutPriority(1)
        }
        .padding(PsycheSpacing.md)
        .frame(maxWidth: .infinity)
        .psycheFloatingGlassSheet(cornerRadius: PsycheControlHeight.standard / 2 + PsycheSpacing.md)
        .accessibilityElement(children: .contain)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.md) {
            HStack(spacing: PsycheSpacing.smPlus) {
                BloubAvatar(name: botDisplayName, size: 34, botID: bot?.id, activity: .alert)
                VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                    Text(verbatim: botDisplayName)
                        .font(PsycheTypography.titleMedium)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .lineLimit(1)
                    Text("Permission needed")
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
                Spacer(minLength: 0)
                if remaining > 0 {
                    Text(verbatim: "+\(remaining)")
                        .font(PsycheTypography.bodySmall.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(PsycheColors.bgRecess, in: Capsule())
                        .accessibilityLabel(Text("More pending approvals"))
                        .accessibilityValue(Text(verbatim: "\(remaining)"))
                }
            }
            .padding(.horizontal, PsycheSpacing.xsPlus)
            .padding(.top, PsycheSpacing.xs)

            VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                HStack(spacing: PsycheSpacing.xsPlus) {
                    PsycheIconView(request.toolName == "shell_execute" ? .terminal : .command, size: 16)
                        .accessibilityHidden(true)
                    Text(verbatim: request.toolName)
                        .font(PsycheTypography.monoCode.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(PsycheColors.textSecondary)
                let text = arguments
                if !text.isEmpty {
                    Text(verbatim: text)
                        .font(PsycheTypography.monoCode)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .padding(PsycheSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PsycheColors.bgRecess, in: RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous))
        }
    }

    private var actions: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: PsycheSpacing.sm)) : AnyLayout(HStackLayout(spacing: PsycheSpacing.smPlus))
        return layout {
            Button(role: .cancel) {
                onDeny()
                PsycheHaptics.play(.tap)
            } label: {
                Text("Deny")
                    .font(PsycheTypography.titleMedium)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard)
                    .floatingGlassControl(in: Capsule())
            }
            .accessibilityLabel(Text("Deny tool call"))
            .accessibilityHint(Text("Refuses this tool call and tells the Bot it was denied."))

            Button {
                onAllow()
                PsycheHaptics.play(.snap)
            } label: {
                Text("Allow once")
                    .font(PsycheTypography.titleMedium)
                    .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard)
                    .floatingGlassControl(in: Capsule(), style: .selected)
            }
            .accessibilityLabel(Text("Allow tool call once"))
            .accessibilityHint(Text("Runs this tool call once. It does not change always-allow settings."))
        }
        .buttonStyle(.plain)
    }
}
