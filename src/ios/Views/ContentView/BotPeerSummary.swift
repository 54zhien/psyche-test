import SwiftUI

/// A transcript is presented as a single, non-editable conversation between
/// the two participants, from either Bot's chat or the originating room.
struct BotPeerSummary: View {
    let exchange: BotPeerExchange
    let perspectiveBotID: String
    @ObservedObject private var bots = BotStore.shared
    @State private var showingTranscript = false
    @State private var messageMenu = MessageLinkPresenter()
    @State private var webPreview: URL?

    var body: some View {
        let peers = perspectiveBotID == exchange.requesterBotId ? exchange.recipients : [exchange.requesterBotId]
        Button { showingTranscript = true } label: {
            HStack(spacing: PsycheSpacing.xsPlus) {
                Text("\(exchange.messages.count) messages with")
                HStack(spacing: -PsycheSpacing.xsPlus) {
                    ForEach(peers.prefix(3), id: \.self) { id in
                        peerPortrait(bots.bot(id: id), size: 23, stacked: peers.count > 1)
                    }
                }
                if peers.count == 1, let peerID = peers.first {
                    Text(verbatim: bots.bot(id: peerID)?.name ?? peerID)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text("\(peers.count) bots")
                }
            }
            .font(PsycheTypography.sectionHeader)
            .foregroundStyle(PsycheColors.textSecondary)
            .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("peer.summary." + exchange.id)
        .sheet(isPresented: $showingTranscript, onDismiss: {
            messageMenu.dismiss()
            webPreview = nil
        }) {
            NavigationStack {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        let messages = exchange.messages
                        let groups = BubbleGroups(items: Array(messages.indices), time: {
                            (messages[$0].createdAt, true)
                        }) { messages[$0].senderBotId }
                        ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                            let neighbors = groups.neighbors[index] ?? BubbleNeighbors()
                            bubble(message, neighbors: neighbors)
                                .padding(.top, neighbors.topSpacing(regular: PsycheSpacing.mdPlus))
                                .modifier(ChatTimeDivider(neighbors: neighbors))
                        }
                    }
                    .padding(.horizontal, BotBubbleMetrics.rowMargin)
                    .padding(.bottom, PsycheSpacing.lg)
                }
                .modifier(PsycheOpenURLHandler())
                .environment(\.openPsycheURL, PsycheURLAction(showSnippet: {
                    messageMenu.show($0)
                }) { url in
                    // A peer transcript has no local file sandbox of its own.
                    messageMenu.show(MessageLinkTarget(url: url))
                    return .handled
                })
                .modifier(MessageLinkPreviewHost(presenter: messageMenu) { webPreview = $0 })
                .sheet(item: $webPreview) { url in
                    PsycheLinkPreviewView(url: url, browserPool: nil)
                }
                .background(PsycheSettingsCanvas())
                .psychePanelPresentation()
                .navigationTitle("Communication")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { showingTranscript = false } label: {
                            PsycheIconView(systemName: "xmark", size: PsycheIconMetrics.action)
                        }
                        .accessibilityLabel(Text("Close"))
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    HStack(spacing: PsycheSpacing.xsPlus) {
                        PsycheIconView(.lock, size: PsycheIconMetrics.badge)
                        Text("Read only").font(PsycheTypography.sectionHeader)
                    }
                    .foregroundStyle(PsycheColors.textSecondary)
                    .padding(.horizontal, PsycheSpacing.mdPlus)
                    .frame(height: PsycheControlHeight.compact)
                    .modifier(PsycheFloatingGlassSurface(shape: Capsule(), interactive: false))
                    .padding(.bottom, PsycheSpacing.sm)
                }
            }
        }
    }

    private func bubble(_ message: BotPeerMessage, neighbors: BubbleNeighbors) -> some View {
        let sender = bots.bot(id: message.senderBotId)
        return VStack(alignment: .leading, spacing: 0) {
            if neighbors.botTime != nil {
                BotMessageHeading(name: sender?.name ?? message.senderBotId, neighbors: neighbors)
            }
            RoomMarkdownView(text: message.text)
            .padding(.horizontal, BotBubbleMetrics.horizontal)
            .padding(.vertical, BotBubbleMetrics.outerVertical)
            .frame(minHeight: BotBubbleMetrics.avatarSize)
            .background(PsycheColors.bgSecondary, in: ChatBubbleShape(neighbors: neighbors))
        }
        .modifier(BotBubbleColumn(neighbors: neighbors) {
            peerPortrait(sender, size: BotBubbleMetrics.avatarSize)
        })
    }

    private func peerPortrait(_ bot: BotProfile?, size: CGFloat, stacked: Bool = false) -> some View {
        BloubAvatar(name: bot?.name ?? "", size: size, ringWidth: stacked ? 2 : 0, live: false,
                    shape: bot?.flatShape, expression: bot?.flatExpression, hex: bot?.flatColor)
    }
}
