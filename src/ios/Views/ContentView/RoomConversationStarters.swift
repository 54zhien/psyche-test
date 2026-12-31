import SwiftUI

/// The same three starting points work with long names, large text and a
/// single member. Each action prepares the composer and leaves sending to it.
struct RoomConversationStarters: View {
    let members: [BotProfile]
    let ask: (BotProfile?) -> Void
    let introduce: () -> Void

    var body: some View {
        PsycheCard(padding: 0, spacing: 0) {
            Button { ask(nil) } label: {
                row("Ask everyone", icon: "person.2", accessory: "arrow.up.right")
            }
            .accessibilityIdentifier("room.start.everyone")
            if members.count == 1, let bot = members.first {
                PsycheRule(inset: PsycheSpacing.lg + PsycheIconMetrics.prominent + PsycheSpacing.md)
                Button { ask(bot) } label: {
                    row("Ask @\(bot.name)", icon: "at", accessory: "arrow.up.right")
                }
                .accessibilityIdentifier("room.start.member")
            } else if members.count > 1 {
                PsycheRule(inset: PsycheSpacing.lg + PsycheIconMetrics.prominent + PsycheSpacing.md)
                Menu {
                    ForEach(members) { bot in
                        Button { ask(bot) } label: { Text(verbatim: bot.name) }
                    }
                } label: {
                    row("Choose a Bot to ask", icon: "at", accessory: "chevron.down")
                }
                .accessibilityIdentifier("room.start.member")
            }
            PsycheRule(inset: PsycheSpacing.lg + PsycheIconMetrics.prominent + PsycheSpacing.md)
            Button(action: introduce) {
                row("Introduce yourselves", icon: "bubble.left.and.bubble.right", accessory: "arrow.up.right")
            }
            .accessibilityIdentifier("room.start.introduction")
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 350)
    }

    private func row(_ title: LocalizedStringKey, icon: String, accessory: String) -> some View {
        HStack(spacing: PsycheSpacing.md) {
            PsycheIconView(systemName: icon, size: PsycheIconMetrics.menu)
                .foregroundStyle(PsycheColors.roomAccent)
                .frame(width: PsycheIconMetrics.prominent)
                .accessibilityHidden(true)
            Text(title)
                .font(PsycheTypography.bodyMedium)
                .foregroundStyle(PsycheColors.textPrimary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: PsycheSpacing.xxs)
            PsycheIconView(systemName: accessory, size: PsycheIconMetrics.badge)
                .foregroundStyle(PsycheColors.iconTertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, PsycheSpacing.lg)
        .padding(.vertical, PsycheSpacing.smPlus)
        .frame(minHeight: PsycheControlHeight.settingsRow)
        .contentShape(Rectangle())
    }
}

extension RoomMentionDraft {
    mutating func appendRoomIntroduction(_ prompt: String) {
        if !text.hasSuffix(prompt) {
            if content.length > 0 { text += "\n" }
            text += prompt
        }
        selection = NSRange(location: content.length, length: 0)
    }
}
