//  Cell content for the assistant footer row: typing indicator,
//  historical error, and its long-press menu.
//  Its height shape is tracked by +BridgeUpdates / +FooterHeight. Hosted by
//  AssistantFooterCellV3.

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

extension ChatMessage {
    /// After partial text the bubble already owns the portrait. A later
    /// hidden tool or thinking round needs only its caption. Skip empty text
    /// placeholders so they don't toggle the caption between streamed blocks.
    var hasWorkAfterReply: Bool {
        guard role == .assistant, error == nil,
              let tail = blocks.last(where: { $0.kind != .text || $0.isReplyContent }),
              !tail.isReplyContent else { return false }
        return blocks.last(where: \.isReplyContent)?.kind == .text
    }
}

/// Footer for an active reply or a historical error.
struct BridgedAssistantFooterV3: View {
    @ObservedObject var message: ChatMessage
    @ObservedObject var bridge: CellStateBridgeV2
    var maxWidth: CGFloat
    var botID: String?
    let work: BotWorkMotion
    /// [T-in-chat-search] Highlights for the error line; "Search in Chat".
    @Environment(\.chatSearchHighlights) private var searchHighlights

    /// Single source of truth on `ChatMessage`
    /// — see `shouldShowTypingIndicator` for the per-round semantics.
    private var showsTypingIndicator: Bool {
        bridge.isActiveMessage && message.shouldShowTypingIndicator(replyOnly: bridge.replyOnly)
    }

    private var showsWorkCaption: Bool {
        bridge.isActiveMessage && bridge.replyOnly && message.hasWorkAfterReply
    }

    /// True when any of the footer's conditional sections will actually
    /// render. When false the footer should collapse to zero height so it
    /// doesn't insert a phantom 4pt gap between the last assistant block
    /// and the next user message.
    private var hasFooterContent: Bool {
        let showTyping = showsTypingIndicator
        return showTyping || showsWorkCaption || (message.error != nil && !bridge.recoveryInComposer)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            // Typing indicator — "request out, nothing back yet", evaluated per
            // ROUND. See `ChatMessage.shouldShowTypingIndicator`.
            if showsTypingIndicator || showsWorkCaption {
                TypingIndicator(botID: botID, work: work, showsAvatar: showsTypingIndicator)
            }

            if let error = message.error, !bridge.recoveryInComposer {
                SearchHighlightText(error, key: ChatSearchUnitKey(messageId: message.id, blockId: nil, field: .footerError))
                    .font(.footnote)
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .textSelection(.enabled)
                if bridge.peerControlsOnly {
                    Text("Ask the requesting Bot to try again.").font(.footnote)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(maxWidth: maxWidth > 0 ? maxWidth : nil, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, hasFooterContent ? PsycheMetrics.Conversation.rowPaddingH : 0)
        .padding(.vertical, hasFooterContent ? PsycheSpacing.xxs : 0)
        .environment(\.chatSearchDimmed, message.isCompactedHistory)
        .opacity(message.isCompactedHistory ? 0.5 : 1.0)
        .accessibilityIdentifier("assistantFooter")
        // Keep the menu off the self-sizing path.
        .overlay {
            if !bridge.peerControlsOnly {
                Color.clear.frame(width: 0, height: 0)
                    .contextMenu {
                        Button(action: copyReply) {
                            PsycheLabel(AppLocalized("Copy All"), icon: .copy)
                        }
                        Button(action: copyReply) {
                            PsycheLabel(AppLocalized("Copy as Markdown"), icon: .quote)
                        }
                        if let onReadAloud = bridge.onReadAloud {
                            Button {
                                onReadAloud()
                            } label: {
                                PsycheLabel(AppLocalized("Read from Start"), icon: .playCircle)
                            }
                            // Greyed out while streaming so it can't clash with the
                            // live streaming TTS of the same reply.
                            .disabled(bridge.isStreaming)
                        }
                        if let onShareMessages = bridge.onShareMessages {
                            Button {
                                onShareMessages()
                            } label: {
                                PsycheLabel(AppLocalized("Share Chat…"), icon: .share)
                            }
                        }
                        // [T-in-chat-search]
                        if let open = searchHighlights?.openSearch {
                            Button {
                                open(nil)
                            } label: {
                                PsycheLabel(AppLocalized("Search in Chat"), icon: .search)
                            }
                        }
                        if let onForceSync = bridge.onForceSync {
                            Divider()
                            Button {
                                onForceSync()
                            } label: {
                                PsycheLabel(AppLocalized("Force Sync"), icon: .cloudSync)
                            }
                        }
                        if let onCompact = bridge.onCompact {
                            Divider()
                            Button(role: .destructive) {
                                onCompact()
                            } label: {
                                PsycheLabel(AppLocalized("Compact Above"), icon: .collapse)
                            }
                        }
                    } preview: {
                        // Opaque preview
                        // for the footer's zero-size Color.clear contextMenu overlay.
                        MessageContextMenuPreview(text: message.blocks
                            .filter { if case .text = $0.kind { return true }; return false }
                            .map(\.content).joined(separator: "\n\n"))
                    }
            }
        }
    }

    private func copyReply() {
        UIPasteboard.general.string = message.blocks
            .filter { if case .text = $0.kind { return true }; return false }
            .map(\.content).joined(separator: "\n\n")
        PsycheHaptics.play(.tap)
    }
}
