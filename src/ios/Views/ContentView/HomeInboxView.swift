//  Presented by the Home navigation stack. Reads live stores directly and refreshes
//  persisted turn errors from ChatStore while visible.

import SwiftUI

struct HomeInboxPresentation: View {
    let sessionIndex: HomeSessionIndex
    let onOpen: (HomeInboxTarget) -> Void

    var body: some View {
        PsycheFittedSheet(title: "Inbox", spacing: 0) {
            HomeInboxView(sessionIndex: sessionIndex, onOpen: onOpen)
        }
        .accessibilityIdentifier("home.inbox.sheet")
    }
}

struct HomeInboxView: View {
    let sessionIndex: HomeSessionIndex
    let onOpen: (HomeInboxTarget) -> Void

    @ObservedObject private var botStore = BotStore.shared
    @ObservedObject private var botRoomStore = BotRoomStore.shared
    @ObservedObject private var approvalCenter = BotApprovalCenter.shared
    @ObservedObject private var userAskCenter = UserAskCenter.shared
    @State private var persistedErrors: [PersistedSessionError] = []

    private var items: [HomeInboxItem] {
        HomeInboxResolver.items(
            bots: botStore.bots,
            sessionIndex: sessionIndex,
            rooms: botRoomStore.rooms,
            pendingApprovals: approvalCenter.pending,
            pendingAsks: Array(userAskCenter.asks.values),
            persistedErrors: persistedErrors
        )
    }

    private var errorRefreshKey: String {
        let newest = sessionIndex.newestUpdate?.timeIntervalSince1970 ?? 0
        return "\(sessionIndex.sessions.count)|\(newest)"
    }

    var body: some View {
        let allItems = items
        VStack(alignment: .leading, spacing: PsycheSpacing.smPlus) {
            if allItems.isEmpty {
                emptyState
            } else {
                ForEach(HomeInboxItemKind.allCases) { kind in
                    let section = allItems.filter { $0.kind == kind }
                    if !section.isEmpty {
                        sectionHeader(kind)
                        ForEach(section) { item in
                            inboxRow(item)
                            if item.id != section.last?.id {
                                PsycheRule(inset: Self.textInset)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: errorRefreshKey) {
            await refreshPersistedErrors()
        }
    }

    @MainActor
    private func refreshPersistedErrors() async {
        let loaded = await ChatStore.shared.loadLatestSessionErrors()
        guard !Task.isCancelled else { return }
        persistedErrors = loaded
    }

    // MARK: - Sections

    private static let textInset = PsycheControlHeight.compact + PsycheSpacing.md

    private var emptyState: some View {
        PsycheEmptyState(
            icon: .checkCircle,
            title: Text("You're All Caught Up"),
            message: Text("Bots that need a reply, approval, or hit an error will show up here.")
        )
    }

    private func sectionHeader(_ kind: HomeInboxItemKind) -> some View {
        HStack(spacing: PsycheSpacing.xsPlus) {
            PsycheIconView(systemName: kind.iconName, size: PsycheIconMetrics.badge)
                .foregroundStyle(kind.tint)
                .accessibilityHidden(true)
            Text(kind.sectionTitle)
                .font(PsycheTypography.labelLarge)
                .foregroundStyle(PsycheColors.textSecondary)
        }
        .padding(.top, PsycheSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Rows

    private func inboxRow(_ item: HomeInboxItem) -> some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.smPlus) {
            Button {
                open(item)
            } label: {
                HStack(alignment: .top, spacing: PsycheSpacing.md) {
                    PsycheIconView(systemName: item.kind.iconName, size: PsycheIconMetrics.action)
                        .foregroundStyle(item.kind.tint)
                        .frame(width: PsycheControlHeight.compact, height: PsycheControlHeight.compact)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                        HStack(alignment: .firstTextBaseline, spacing: PsycheSpacing.sm) {
                            Text(verbatim: item.title)
                                .font(PsycheTypography.titleMedium)
                                .foregroundStyle(PsycheColors.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if let timestamp = item.timestamp {
                                Text(timestamp, style: .relative)
                                    .font(PsycheTypography.labelSmall)
                                    .foregroundStyle(PsycheColors.textTertiary)
                                    .lineLimit(1)
                            }
                        }
                        if let code = item.codeDetail, !code.isEmpty {
                            Text(verbatim: code)
                                .font(PsycheTypography.monoCode)
                                .foregroundStyle(PsycheColors.textSecondary)
                                .lineLimit(3)
                                .truncationMode(.middle)
                                .multilineTextAlignment(.leading)
                        }
                        if !item.detail.isEmpty {
                            Text(verbatim: item.detail)
                                .font(PsycheTypography.bodySmall)
                                .foregroundStyle(PsycheColors.textSecondary)
                                .lineLimit(4)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    PsycheIconView(.chevronRight)
                        .foregroundStyle(PsycheColors.textTertiary)
                        .padding(.top, PsycheSpacing.xs)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: PsycheControlHeight.standard)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Opens the Bot or group chat"))

            if let approvalId = item.approvalId {
                approvalButtons(approvalId: approvalId)
            }
        }
        .padding(.vertical, PsycheSpacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func approvalButtons(approvalId: String) -> some View {
        HStack(spacing: PsycheSpacing.smPlus) {
            PsycheActionButton("Deny", emphasis: .destructive, fillsWidth: false, feedback: .tap) {
                approvalCenter.deny(id: approvalId)
            }
            PsycheActionButton("Allow", emphasis: .accent, fillsWidth: false, feedback: .snap) {
                approvalCenter.approve(id: approvalId)
            }
        }
        .padding(.leading, Self.textInset)
    }

    // MARK: - Navigation

    private func open(_ item: HomeInboxItem) {
        if let id = item.questionID, let ask = userAskCenter.asks[id], ask.state == .pending {
            let roomID: String?
            if case .room(let room) = item.target { roomID = room } else { roomID = nil }
            PsycheQuestionFocus.shared.open(ask, roomID: roomID)
        }
        switch item.target {
        case .bot(let id), .room(let id), .session(let id):
            guard !id.isEmpty else { return }
            onOpen(item.target)
            PsycheHaptics.play(.navigate)
        }
    }
}

private extension HomeInboxItemKind {
    var sectionTitle: LocalizedStringKey {
        switch self {
        case .approval: return "Needs Permission"
        case .needsReply: return "Needs Reply"
        case .error: return "Errors"
        }
    }

    var iconName: String {
        switch self {
        case .approval: return "hand.raised.fill"
        case .needsReply: return "questionmark.bubble.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .approval: return PsycheColors.statusWarningText
        case .needsReply: return PsycheColors.textAccent
        case .error: return PsycheColors.statusErrorText
        }
    }
}
