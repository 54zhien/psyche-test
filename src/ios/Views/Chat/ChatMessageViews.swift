import SwiftUI

// MARK: - Context-menu preview

struct MessageContextMenuPreview: View {
    // Bound typesetting before the first layout pass. Long replies previously
    // stalled CoreText long enough to trigger the watchdog (#284).
    private static let maxPreviewChars = 2000
    private var maxCardHeight: CGFloat { UIScreen.main.bounds.height * 0.55 }
    private let text: String
    private let isUserMessage: Bool

    init(text: String, isUserMessage: Bool = false) {
        self.text = String(text.prefix(Self.maxPreviewChars))
        self.isUserMessage = isUserMessage
    }

    init(assistantBlocks: [AssistantBlock]) {
        // Stop reading text blocks as soon as the preview is full. Copy actions
        // still use the complete reply.
        let characters = assistantBlocks.lazy
            .filter { $0.kind == .text }
            .map(\.content)
            .joined(separator: [Character]("\n\n"))
        text = String(characters.prefix(Self.maxPreviewChars))
        isUserMessage = false
    }

    var body: some View {
        let label = Text(verbatim: text.isEmpty ? " " : text)
            .font(.system(size: FontSettings.shared.scaledMessage(16.5)))
            .foregroundStyle(isUserMessage ? Color.white : PsycheColors.textPrimary)
            .lineLimit(nil)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, PsycheSpacing.lg)
            .padding(.vertical, 11)
            .frame(minWidth: PsycheSpacing.s64)

        PreviewBounds(maxCardHeight: maxCardHeight) {
            ViewThatFits(in: .vertical) {
                label
                ScrollView(.vertical) {
                    label.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        // The system owns the only corner mask on the lifted preview.
        .background(isUserMessage ? PsycheColors.bgUserBubble : PsycheColors.bgSecondary)
    }

    /// UIKit can ask for an unconstrained ideal size. Give ViewThatFits a
    /// finite proposal even then, but return the short label's actual width.
    private struct PreviewBounds: Layout {
        let maxCardHeight: CGFloat

        private func bounded(_ proposal: ProposedViewSize) -> ProposedViewSize {
            let maxWidth: CGFloat = 340
            let width = min(max(proposal.width ?? maxWidth, PsycheSpacing.s64), maxWidth)
            return ProposedViewSize(width: width, height: maxCardHeight)
        }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            subviews[0].sizeThatFits(bounded(proposal))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            // Reuse the wrap width so rounding cannot switch candidates mid-lift.
            subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: bounded(proposal))
        }
    }
}

/// Used by the offscreen export renderer to give translucent fills a canvas.
private struct ChatSnapshotRenderingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var chatSnapshotRendering: Bool {
        get { self[ChatSnapshotRenderingKey.self] }
        set { self[ChatSnapshotRenderingKey.self] = newValue }
    }
}

// MARK: - Chat Message Row

struct ChatMessageRow: View {
    @ObservedObject var message: ChatMessage
    var onRetry: (() -> Void)?
    var onEdit: (() -> Void)?
    /// [T-ios-delete-from-message] Delete this user message and everything
    /// after it. Only set for non-queued user bubbles when idle.
    var onDeleteFrom: (() -> Void)?
    var onWithdraw: (() -> Void)?
    var onCompact: (() -> Void)?
    var onShareMessages: (() -> Void)?
    /// When set, presents the compact summary sheet outside the cell tree (V3).
    /// Falls back to a local .sheet when nil (non-V3 / standalone usage).
    var onShowCompactSummary: ((String) -> Void)?
    /// Triggers AIChatViewModel.revertCompact(). Wired from AIChatView so the
    /// row + sheet stay free of view-model imports.
    var onRevertCompact: (() -> Void)?
    var bubbleNeighbors = BubbleNeighbors()
    @State private var showCompactSummary = false
    /// [T-ios-delete-from-message] Confirmation gate for the suffix delete.
    @State private var showDeleteFromConfirm = false
    /// [T-in-chat-search] Highlights and the "Search in Chat" opener; nil
    /// outside the message list.
    @Environment(\.chatSearchHighlights) private var searchHighlights

    /// [T-in-chat-search] Key of this message's text for the search.
    private func searchKey(_ field: ChatSearchField = .body) -> ChatSearchUnitKey {
        ChatSearchUnitKey(messageId: message.id, blockId: nil, field: field)
    }

    var body: some View {
        switch message.role {
        case .user:
            if let callback = message.agentCallback {
                AgentCallbackCellView(callback: callback, sessionId: nil)
                    .environment(\.chatSearchMessageId, message.id)
                    .opacity(message.isCompactedHistory ? 0.5 : 1.0)
            } else {
                userRow
                    .opacity(message.isCompactedHistory ? 0.5 : 1.0)
            }
        case .assistant:
            // Replies are rendered block by block in the list and export.
            EmptyView()
        case .compactDivider:
            compactDividerRow
        case .systemInfo:
            systemDividerRow(icon: message.isCompactLoading ? nil : (message.systemIcon ?? "info.circle"),
                             loading: message.isCompactLoading, compact: false)
        }
    }

    // MARK: Compact Divider Row

    private var compactDividerRow: some View {
        HStack(spacing: 10) {
            VStack { Divider() }
            HStack(spacing: 5) {
                if message.isCompactLoading {
                    ProgressView()
                        .scaleEffect(0.6)
                        .frame(width: 12, height: 12)
                } else {
                    PsycheIconView(.collapse, size: 10)
                }
                SearchHighlightText(message.content, key: searchKey())
                    .font(PsycheTypography.bodySmall.weight(.medium))
                if !message.isCompactLoading && message.compactSummary != nil {
                    Button {
                        let summary = message.compactSummary ?? ""
                        if let onShowCompactSummary {
                            onShowCompactSummary(summary)
                        } else {
                            showCompactSummary = true
                        }
                    } label: {
                        PsycheIconView(systemName: "info.circle", size: PsycheIconMetrics.badge)
                    }
                    .buttonStyle(.plain)
                }
            }
            .foregroundStyle(PsycheColors.textSecondary)
            .lineLimit(1)
            .fixedSize()
            VStack { Divider() }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .sheet(isPresented: $showCompactSummary) {
            CompactSummarySheet(summary: message.compactSummary ?? "", onRevert: onRevertCompact)
        }
    }

    // MARK: System Divider Row

    /// Shared divider-style row for system info messages.
    private func systemDividerRow(icon: String?, loading: Bool, compact: Bool) -> some View {
        HStack(spacing: 10) {
            VStack { Divider() }
            HStack(spacing: 5) {
                if loading {
                    ProgressView()
                        .scaleEffect(0.6)
                        .frame(width: 12, height: 12)
                } else if let icon {
                    PsycheIconView(systemName: icon, size: 10)
                }
                SearchHighlightText(message.content, key: searchKey())
                    .font(PsycheTypography.bodySmall.weight(.medium))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(PsycheColors.textSecondary)
            // No .lineLimit(1).fixedSize() here:
            // fixedSize forced the text to its full ideal width, so a long
            // systemInfo line (e.g. pre-v3 "Downloaded … to /var/psyche/… —
            // psyche://…" rows persisted in history) overflowed BOTH screen
            // edges from this centered row. layoutPriority keeps the flexible
            // dividers from squeezing the text; past the available width the
            // text wraps (UIKit breaks unspaced tokens like paths/URLs
            // mid-word) instead of clipping.
            .layoutPriority(1)
            VStack { Divider() }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, compact ? 16 : 6)
    }

    // MARK: User Row

    /// User message text without the `<user-attached-files>` metadata and
    /// without any `<system-reminder>` note meant for the model (e.g. the
    /// answer to a deferred user_ask) - [T-user-bubble-reminder-strip].
    private var userDisplayText: String {
        // [T-in-chat-search] The search reads the bubble through this same
        // function (ChatSearchDisplayText.userBubble).
        SystemReminderStripper.userBubbleText(message.content)
    }

    private var userRow: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !message.attachments.isEmpty {
                UserAttachmentList(attachments: message.attachments, searchMessageId: message.id)
            } else if !message.inputAttachments.isEmpty {
                QueuedAttachmentPreview(attachments: message.inputAttachments, messageID: message.id)
            }

            let text = userDisplayText
            if !text.isEmpty {
                HStack(spacing: UserMessageBubbleMetrics.withdrawSpacing) {
                    // A queued message keeps the same right edge as sent messages.
                    if message.isQueued, let onWithdraw {
                        Button(action: onWithdraw) {
                            PsycheIconView(.closeCircleFilled, size: UserMessageBubbleMetrics.withdrawSize)
                                .foregroundStyle(PsycheColors.statusErrorText)
                        }
                        .accessibilityLabel(Text("Remove queued message"))
                    }
                    BubbleTextLayout {
                        if PsycheTextBudget.needsReader(text) {
                            PsycheLongMessage(text: text, outgoing: true).foregroundStyle(.white)
                        } else {
                            SearchHighlightText(text, key: searchKey())
                                .font(.system(size: FontSettings.shared.scaledMessage(16.5)))
                                .foregroundStyle(.white)
                        }
                    }
                    .padding(.horizontal, UserMessageBubbleMetrics.horizontalPadding)
                    .padding(.vertical, UserMessageBubbleMetrics.verticalPadding)
                    .outgoingSendBubble(message.id.uuidString, neighbors: bubbleNeighbors)
                }
            }
        }
        .modifier(PsycheOpenURLHandler())
        .contentShape(Rectangle())
        // Give the source lift continuous corners independent of grouped rows.
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: PsycheRadius.card, style: .continuous))
        .contextMenu {
            Button {
                UIPasteboard.general.string = message.content
                PsycheHaptics.play(.tap)
            } label: {
                PsycheLabel("Copy", icon: .copy)
            }
            if let onEdit {
                Button {
                    PsycheHaptics.play(.tap)
                    onEdit()
                } label: {
                    PsycheLabel("Edit", icon: .pencilLine)
                }
            }
            if let onRetry {
                Button {
                    PsycheHaptics.play(.tap)
                    onRetry()
                } label: {
                    PsycheLabel("Retry", icon: .restore)
                }
            }
            // [T-multi-select-share] Copy / Edit / Retry, a divider, then Share
            // Chat… on its own; the destructive items stay last.
            if let onShareMessages {
                Divider()
                Button {
                    onShareMessages()
                } label: {
                    PsycheLabel(AppLocalized("Share Chat…"), icon: .share)
                }
            }
            // [T-in-chat-search]
            if let open = searchHighlights?.openSearch {
                if onShareMessages == nil { Divider() }
                Button {
                    open(nil)
                } label: {
                    PsycheLabel(AppLocalized("Search in Chat"), icon: .search)
                }
            }
            if onDeleteFrom != nil || onCompact != nil {
                Divider()
            }
            if onDeleteFrom != nil {
                Button(role: .destructive) {
                    showDeleteFromConfirm = true
                } label: {
                    PsycheLabel("Delete From Here", icon: .trash)
                }
            }
            if let onCompact {
                Button(role: .destructive) {
                    onCompact()
                } label: {
                    PsycheLabel("Compact Above", icon: .collapse)
                }
            }
        } preview: {
            MessageContextMenuPreview(text: userDisplayText, isUserMessage: true)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, UserMessageBubbleMetrics.leading)
        .padding(.horizontal, BotBubbleMetrics.rowMargin)
        // [T-ios-delete-from-message] Suffix deletion is irreversible and takes
        // the following replies with it, so it gets an explicit confirmation
        // rather than firing straight off the menu.
        .alert(AppLocalized("Delete Message?"), isPresented: $showDeleteFromConfirm) {
            Button(AppLocalized("Cancel"), role: .cancel) {}
            Button(AppLocalized("Delete"), role: .destructive) {
                onDeleteFrom?()
            }
        } message: {
            Text("This message and all messages after it will be deleted. This cannot be undone.")
        }
    }

}
