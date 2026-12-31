//  Cell content for one assistant block (text / thinking / tool / info), wraps
//  AssistantBlockView, and owns the block's long-press menu (Copy All, Copy as
//  Markdown, Read from Start, Share, Force Sync, the thinking auto-expand
//  toggle, Compact Above). Hosted by AssistantBlockCellV3.

import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

/// Single block within an assistant turn — text, tool capsule, or info.
/// V3: No GeometryReader — UIKit self-sizing is the sole height source.
struct BridgedAssistantBlockV3: View {
    @ObservedObject var block: AssistantBlock
    @ObservedObject var message: ChatMessage
    @ObservedObject var bridge: CellStateBridgeV2
    var maxWidth: CGFloat
    var neighbors: BubbleNeighbors
    var botName: String
    var botID: String?
    let work: BotWorkMotion
    let playback: ReplyPlayback
    var onOpenSoulSettings: (() -> Void)?
    /// [T-in-chat-search] The "Search in Chat" opener (nil: no search bar).
    @Environment(\.chatSearchHighlights) private var searchHighlights

    private var blockAccessibilityId: String {
        switch block.kind {
        case .text: return "assistantTextBlock"
        case .thinking: return "assistantThinkingBlock"
        case .shellTool: return "assistantShellBlock"
        case .fileReadTool: return "assistantFileReadBlock"
        case .fileWriteTool: return "assistantFileWriteBlock"
        case .fileEditTool: return "assistantFileEditBlock"
        case .browserTool: return "assistantBrowserBlock"
        case .readImageTool: return "assistantReadImageBlock"
        case .memoryTool: return "assistantMemoryBlock"
        case .delegateTool: return "assistantDelegateBlock"
        case .userAskTool: return "assistantUserAskBlock"
        case .info: return "assistantInfoBlock"
        }
    }

    private var showsBubble: Bool { block.kind == .text && !block.content.isEmpty }

    private var blockContent: some View {
        AssistantBlockView(
            block: block,
            message: message,
            isActiveMessage: bridge.isActiveMessage,
            commandStartTime: bridge.isActiveMessage ? bridge.commandStartTime : nil,
            onStop: bridge.isActiveMessage ? bridge.onStop : nil,
            onShareMessages: { bridge.onShareMessages?() },
            // [T-selection-menu-psyche-tts] Selection-menu TTS: whole-reply
            // replay is suppressed while this reply is still streaming (same
            // rule as the overlay context menu); Read Selection stays available.
            onReadAloud: bridge.isStreaming ? nil : bridge.onReadAloud,
            onSpeakText: bridge.onSpeakText,
            browserPool: bridge.browserPool,
            toolSnapshots: bridge.toolSnapshots,
            highlightedBlockId: .constant(nil),
            detailBlock: $bridge.detailBlock
        )
    }

    private var textBubble: some View {
        blockContent
            .padding(.horizontal, BotBubbleMetrics.horizontal)
            .padding(.vertical, BotBubbleMetrics.outerVertical - 2)
            .frame(minHeight: BotBubbleMetrics.avatarSize)
            .background(PsycheColors.bgSecondary, in: ChatBubbleShape(neighbors: neighbors))
    }

    @ViewBuilder
    private var row: some View {
        if showsBubble {
            VStack(alignment: .leading, spacing: 0) {
                if neighbors.botTime != nil {
                    BotMessageHeading(name: botName, neighbors: neighbors)
                }
                textBubble
            }
            .modifier(BotBubbleColumn(neighbors: neighbors) {
                BridgedAssistantAvatarV3(
                    name: botName, botID: botID,
                    work: bridge.isActiveMessage ? work : .resting,
                    messageID: message.id, playback: playback, isActive: bridge.isActiveMessage,
                    onOpenSoulSettings: onOpenSoulSettings
                )
            })
            .padding(.horizontal, BotBubbleMetrics.rowMargin)
            .frame(maxWidth: maxWidth > 0 ? maxWidth : .infinity, alignment: .leading)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .contain)
        } else if block.kind == .userAskTool {
            blockContent
                .frame(maxWidth: min(maxWidth > 0 ? maxWidth : 500, 500))
                .frame(maxWidth: .infinity)
                .padding(.horizontal, PsycheMetrics.Settings.pageInset)
        } else {
            blockContent
                .frame(maxWidth: maxWidth > 0 ? maxWidth : nil, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, PsycheMetrics.Conversation.rowPaddingH)
        }
    }

    var body: some View {
        row
        // [T-in-chat-search] The tool capsule / cards key their highlights by
        // this message; compacted rows use stronger highlight colours.
        .environment(\.chatSearchMessageId, message.id)
        .environment(\.chatSearchDimmed, message.isCompactedHistory)
        .opacity(message.isCompactedHistory ? 0.5 : 1.0)
        .accessibilityAddTraits(bridge.isStreaming ? .updatesFrequently : [])
        .accessibilityIdentifier(blockAccessibilityId)
        // Context menu on zero-size overlay so it doesn't inflate self-sizing
        // (same pattern as BridgedAssistantFooterV3).
        .overlay {
            if !bridge.peerControlsOnly {
                Color.clear.frame(width: 0, height: 0)
                    .contextMenu {
                        Button {
                            let text = message.blocks
                                .filter { if case .text = $0.kind { return true }; return false }
                                .map(\.content).joined(separator: "\n\n")
                            UIPasteboard.general.string = text
                            PsycheHaptics.play(.tap)
                        } label: {
                            PsycheLabel(AppLocalized("Copy All"), icon: .copy)
                        }
                        Button {
                            let text = message.blocks
                                .filter { if case .text = $0.kind { return true }; return false }
                                .map(\.content).joined(separator: "\n\n")
                            UIPasteboard.general.string = text
                            PsycheHaptics.play(.tap)
                        } label: {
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
                        // This .contextMenu
                        // is on a zero-size Color.clear overlay (kept zero-size to
                        // avoid inflating self-sizing), so without an explicit preview
                        // SwiftUI snapshots that transparent overlay → see-through
                        // preview. Supply an opaque card of the message text.
                        MessageContextMenuPreview(text: message.blocks
                            .filter { if case .text = $0.kind { return true }; return false }
                            .map(\.content).joined(separator: "\n\n"), neighbors: neighbors)
                    }
            }
        }
    }
}
