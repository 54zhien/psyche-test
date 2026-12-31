import SwiftUI

extension RoomDelivery {
    var explanation: String {
        switch state {
        case .interrupted: return AppLocalized("Interrupted. Check what was completed before retrying.")
        case .unstarted: return AppLocalized("This message was saved but hasn't been processed.")
        case .failed: return note.isEmpty ? AppLocalized("I couldn't answer this message. Please try again.") : note
        case .queued: return AppLocalized("Queued for the next turn")
        case .running: return AppLocalized("In progress")
        }
    }
}

/// The same rows drive this banner, the room filter and the inbox. Running
/// turns already have the live speaker control.
struct RoomDeliveryBanner: View {
    let room: BotRoom
    let isRoundActive: Bool
    @State private var selected: RoomDelivery?
    @State private var original = ""
    @State private var hidden = Set<RoomDelivery.ID>()
    // The embedded banner owns the settings sheet. Keep it mounted when
    // opening Settings clears showBanner while a delivery still needs review.
    @State private var combinedID: RoomDelivery.ID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var bots = BotStore.shared
    @ObservedObject private var interruption = BackgroundInterruptionTracker.shared

    var body: some View {
        notices.onChange(of: room.deliveries) { deliveries in
            // A retry keeps its delivery ID. Let a new failure show again.
            let recoverable = Set(deliveries.filter(\.needsAttention).map(\.id))
            hidden.formIntersection(recoverable)
            if let combinedID, !recoverable.contains(combinedID) { self.combinedID = nil }
        }
    }

    @ViewBuilder
    private var notices: some View {
        // Storage orders deliveries oldest first. A previous failure must
        // not mask the outcome of the message the user just sent.
        let pending = room.deliveries.reversed().filter { $0.needsAttention && !hidden.contains($0.id) }
        if let first = pending.first {
            Group {
                if pending.count == 1 && !interruption.showBanner && combinedID != first.id {
                    PsycheNotice(
                        title: Text(verbatim: bots.bot(id: first.botId)?.name ?? AppLocalized("Bot")),
                        message: Text(verbatim: first.explanation),
                        tone: .error,
                        actionTitle: Text("Review"),
                        action: { review(first) },
                        dismiss: { hide(first) }
                    )
                    .lineLimit(2)
                } else {
                    combinedNotice(first, pending: pending)
                        .onAppear { combinedID = first.id }
                }
            }
            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("room.delivery")
            .alert("Review room task", isPresented: Binding(
                get: { selected != nil }, set: { if !$0 { selected = nil } }
            ), presenting: selected) { item in
                Button(item.state == .unstarted ? AppLocalized("Continue") : AppLocalized("Retry")) {
                    Task { await BotRoomOrchestrator.shared.retry(item) }
                }
                Button("Dismiss", role: .destructive) {
                    Task {
                        await ChatStore.shared.dismissRoomDelivery(item)
                        await BotRoomStore.shared.reload()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text(verbatim: [original, item.explanation,
                    AppLocalized("Check previous actions before continuing. Retrying can repeat them.")]
                    .filter { !$0.isEmpty }.joined(separator: "\n\n"))
            }
        } else {
            BackgroundInterruptionBanner()
            if !isRoundActive, room.deliveries.contains(where: { $0.state == .queued }) {
                PsycheStatusBadge(title: Text("Queued for the next turn"), icon: .clock)
            }
        }
    }

    // Keep the review menu and the background actions on one glass surface.
    private func combinedNotice(_ first: RoomDelivery, pending: [RoomDelivery]) -> some View {
        HStack(spacing: PsycheSpacing.sm) {
            PsycheIconView(.warning, size: PsycheIconMetrics.menu)
                .foregroundStyle(PsycheColors.statusErrorText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(verbatim: bots.bot(id: first.botId)?.name ?? AppLocalized("Bot"))
                    .font(PsycheTypography.sectionHeader.weight(.semibold))
                    .lineLimit(1)
                Text(verbatim: first.explanation).font(PsycheTypography.sectionHeader).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if pending.count > 1 {
                Menu {
                    ForEach(pending) { item in
                        Button { review(item) } label: {
                            Text(verbatim: (bots.bot(id: item.botId)?.name ?? AppLocalized("Bot")) + " · " +
                                item.createdAt.formatted(date: .abbreviated, time: .standard))
                        }
                    }
                } label: {
                    Text("Review (\(pending.count))")
                        .frame(minWidth: PsycheControlHeight.standard, minHeight: PsycheControlHeight.standard)
                        .contentShape(Rectangle())
                }
            } else {
                Button { review(first) } label: {
                    Text("Review")
                        .frame(minWidth: PsycheControlHeight.standard, minHeight: PsycheControlHeight.standard)
                        .contentShape(Rectangle())
                }
            }
            PsycheIconButton(icon: .close, label: Text("Close"), emphasis: .plain,
                             iconSize: PsycheIconMetrics.menu) {
                hide(first)
            }
            .accessibilityIdentifier("room.delivery.close")
        }
        .font(PsycheTypography.sectionHeader.weight(.semibold))
        .foregroundStyle(PsycheColors.textPrimary)
        .buttonStyle(.plain)
        .padding(.vertical, PsycheSpacing.xs)
        .padding(.leading, PsycheSpacing.lg)
        .padding(.trailing, PsycheSpacing.xs)
        .modifier(ConversationNoticeGlass(tint: PsycheColors.glassErrorTint, opaqueFallback: PsycheColors.statusErrorBg))
    }

    // Only the explicit Dismiss action in Review discards a recoverable task.
    private func hide(_ item: RoomDelivery) {
        withAnimation(PsycheMotion.resolved(PsycheMotion.quick, reduceMotion: reduceMotion)) {
            _ = hidden.insert(item.id)
            interruption.dismiss()
        }
    }

    private func review(_ item: RoomDelivery) {
        Task {
            let message = await ChatStore.shared.roomTrigger(roomId: item.roomId, messageId: item.messageId)
            original = String((message?.text ?? "").prefix(240))
            selected = item
        }
    }
}
