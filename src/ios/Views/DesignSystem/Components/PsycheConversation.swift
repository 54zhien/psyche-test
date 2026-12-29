import SwiftUI

/// The store supplies one resolved state. Status and unread count are independent.
enum PsycheConversationStatus: CaseIterable {
    case idle, working, awaitingApproval, awaitingReply, scheduled, failed

    @ViewBuilder var badge: some View {
        switch self {
        case .idle: EmptyView()
        case .working: PsycheStatusBadge(title: Text("Working"), tone: .info, icon: .thinking)
        case .awaitingApproval: PsycheStatusBadge(title: Text("Awaiting approval"), tone: .warning, icon: .shieldCheck)
        case .awaitingReply: PsycheStatusBadge(title: Text("Awaiting reply"), tone: .info, icon: .chatQuestion)
        case .scheduled: PsycheStatusBadge(title: Text("Scheduled"), icon: .clock)
        case .failed: PsycheStatusBadge(title: Text("Needs attention"), tone: .error)
        }
    }
}

struct PsycheUnreadCount: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text(verbatim: count > 99 ? "99+" : String(count))
                .monospacedDigit().font(PsycheTypography.labelMedium)
                .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                .padding(.horizontal, PsycheSpacing.xsPlus)
                .frame(minWidth: PsycheSpacing.xl, minHeight: PsycheSpacing.xl)
                .background(PsycheColors.interactivePrimaryBg, in: Capsule())
                .accessibilityLabel(Text("\(count) unread"))
        }
    }
}

/// This label can be wrapped in either a NavigationLink or a Button.
struct PsycheConversationRow<Avatar: View>: View {
    let title: Text
    let summary: Text
    var date: Date? = nil
    var status: PsycheConversationStatus = .idle
    var unread: Int = 0
    @ViewBuilder var avatar: () -> Avatar
    @Environment(\.dynamicTypeSize) private var type

    @ViewBuilder private var time: some View {
        if let date {
            ConversationTimestamp(date: date)
                .font(PsycheTypography.bodySmall).foregroundStyle(PsycheColors.textSecondary)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: HomeDockMetrics.rowGap) {
            avatar()
                .frame(width: HomeDockMetrics.rowAvatarSize, height: HomeDockMetrics.rowAvatarSize)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                HStack(alignment: .firstTextBaseline, spacing: PsycheSpacing.sm) {
                    title.font(PsycheTypography.titleMedium).lineLimit(type.isAccessibilitySize ? nil : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !type.isAccessibilitySize { time.layoutPriority(1) }
                }
                HStack(alignment: .top, spacing: PsycheSpacing.sm) {
                    summary.font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .lineLimit(type.isAccessibilitySize ? nil : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !type.isAccessibilitySize { PsycheUnreadCount(count: unread).layoutPriority(1) }
                }
                if type.isAccessibilitySize { HStack { time; Spacer(); PsycheUnreadCount(count: unread) } }
                if status != .idle { status.badge.padding(.top, PsycheSpacing.xxs) }
            }
        }
        .multilineTextAlignment(.leading)
        .foregroundStyle(PsycheColors.textPrimary)
        .padding(.vertical, PsycheSpacing.md)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct PsychePinnedConversation<Avatar: View>: View {
    let name: Text
    var unread: Int = 0
    @ViewBuilder var avatar: () -> Avatar
    @ScaledMetric(relativeTo: .caption) private var width = HomeDockMetrics.starTileWidth
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(spacing: PsycheSpacing.sm) {
            avatar().frame(width: HomeDockMetrics.starAvatarSize, height: HomeDockMetrics.starAvatarSize)
                .accessibilityHidden(true)
                .overlay(alignment: .topTrailing) { PsycheUnreadCount(count: unread) }
            name.font(PsycheTypography.bodySmall).lineLimit(type.isAccessibilitySize ? 2 : 1)
                .foregroundStyle(PsycheColors.textPrimary)
        }
        .frame(width: max(width, HomeDockMetrics.starTileWidth))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Layout only. Ownership of grouping, message IDs, text selection, attachments
/// and delivery is kept by the transcript. Pass EmptyView for an outgoing avatar.
struct PsycheMessageBubble<Avatar: View>: View {
    let side: BubbleSide
    let message: Text
    var sender: String? = nil
    var neighbors = BubbleNeighbors()
    @ViewBuilder var avatar: () -> Avatar
    @Environment(\.dynamicTypeSize) private var type

    private var text: some View {
        BubbleTextLayout {
            message.font(PsycheTypography.bodyLarge)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.horizontal, BotBubbleMetrics.horizontal)
        .padding(.vertical, BotBubbleMetrics.vertical)
    }

    @ViewBuilder private var bubble: some View {
        switch side {
        case .incoming:
            VStack(alignment: .leading, spacing: 0) {
                if let sender, !neighbors.above {
                    if type.isAccessibilitySize {
                        Text(verbatim: sender).font(PsycheTypography.labelLarge)
                            .padding(.leading, BotBubbleMetrics.horizontal).padding(.bottom, PsycheSpacing.xs)
                    } else {
                        BotMessageHeading(name: sender, neighbors: neighbors)
                    }
                }
                text.foregroundStyle(PsycheColors.textPrimary)
                    .background(PsycheColors.bgSecondary, in: ChatBubbleShape(side: .incoming, neighbors: neighbors))
            }
            .modifier(BotBubbleColumn(neighbors: neighbors) { avatar().accessibilityHidden(true) })
        case .outgoing:
            text.foregroundStyle(.white)
                .modifier(UserBubbleSurface(neighbors: neighbors))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, UserMessageBubbleMetrics.leading)
        }
    }

    var body: some View {
        bubble
            .modifier(ChatTimeDivider(neighbors: neighbors))
            .padding(.top, neighbors.topSpacing(regular: PsycheSpacing.md))
            .accessibilityElement(children: .contain)
    }
}

/// A compact, store-independent composer using the app's five-slot layout.
/// The host acknowledges sends, owns the draft and decides when to clear it.
struct PsycheComposer: View {
    @Binding var draft: String
    var prompt = Text("Message")
    var hasAttachment = false
    var add: (() -> Void)? = nil
    var stop: (() -> Void)? = nil
    var send: () -> Void
    @Environment(\.dynamicTypeSize) private var type

    private var canSubmit: Bool {
        stop != nil || hasAttachment || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var expanded: Bool { type.isAccessibilitySize || draft.contains("\n") }
    private var vacant: some View { Color.clear.frame(width: 0, height: 0).accessibilityHidden(true) }

    var body: some View {
        ComposerInputRowLayout(showsSend: true, expanded: expanded) {
            Group {
                if let add {
                    PsycheIconButton(icon: .plus, label: Text("Add attachment"), emphasis: .plain,
                                     side: PsycheComposerGeometry.sendSize.height, action: add)
                } else { vacant }
            }
            TextField("", text: $draft, prompt: prompt, axis: .vertical)
                .lineLimit(1...5).textFieldStyle(.plain)
                .font(PsycheTypography.bodyLarge).foregroundStyle(PsycheColors.textPrimary)
                .tint(PsycheColors.messageHighlight)
                .padding(.leading, add == nil && !expanded ? PsycheSpacing.md : 0)
                .accessibilityLabel(prompt)
            vacant
            vacant
            Button {
                if let stop { stop() }
                else if canSubmit { send() }
            } label: {
                PsycheIconView(stop == nil ? .composerSend : .stop, size: PsycheIconMetrics.action)
                    .frame(width: PsycheComposerGeometry.sendSize.width, height: PsycheComposerGeometry.sendSize.height)
                    .modifier(PsycheActionSurface(shape: Capsule(), emphasis: canSubmit ? .accent : .secondary))
                    .contentShape(ComposerControlHitShape())
            }
            .buttonStyle(PsychePressableButtonStyle())
            .disabled(!canSubmit)
            .accessibilityLabel(stop == nil ? Text("Send") : Text("Stop"))
        }
        .modifier(ComposerSurface(expanded: expanded))
    }
}
