import SwiftUI

// Psyche icon 11/05, Filter. Keep the original round caps at every display scale.
private struct HomeFilterGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (start, y): (CGFloat, CGFloat) in [(2.0, 6.37), (5.58, 12), (8.9, 17.63)] {
            let dx = rect.width * start / 24
            let row = rect.minY + rect.height * y / 24
            path.move(to: CGPoint(x: rect.minX + dx, y: row))
            path.addLine(to: CGPoint(x: rect.maxX - dx, y: row))
        }
        return path
    }
}

struct HomeFilterButton: View {
    @ObservedObject var controls: HomeListControls
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Menu {
            ForEach(HomeFilterKind.allCases) { kind in
                Toggle(kind.title, isOn: Binding(
                    get: { controls.filter == kind },
                    set: { enabled in
                        let next = enabled ? kind : nil
                        guard controls.filter != next else { return }
                        controls.filter = next
                        PsycheHaptics.play(.selection)
                    }
                ))
                .accessibilityIdentifier("home.filter." + kind.rawValue)
            }
        } label: {
            HomeFilterGlyph()
                .stroke(style: StrokeStyle(lineWidth: PsycheIconMetrics.action * 2.04 / 24, lineCap: .round))
                .frame(width: PsycheIconMetrics.action, height: PsycheIconMetrics.action)
                .foregroundStyle(controls.filter == nil ? HomeGold.onGlass : HomeGold.accent)
                .frame(width: HomeDockMetrics.pillHeight, height: HomeDockMetrics.pillHeight)
                .overlay(alignment: .topTrailing) {
                    if controls.filter != nil {
                        Circle()
                            .fill(HomeGold.accent)
                            .frame(width: PsycheSpacing.xsPlus, height: PsycheSpacing.xsPlus)
                            .padding(PsycheSpacing.md)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Circle())
                .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: controls.filter != nil)
        }
        .buttonStyle(.plain)
        // Searching spans every status, just as it did before the menu moved.
        .disabled(!controls.query.isEmpty)
        .accessibilityLabel(Text("Filter"))
        .accessibilityValue(controls.filter.map { Text($0.title) } ?? Text(verbatim: ""))
        .accessibilityIdentifier("home.filter")
    }
}

struct HomeRowSeparator: View {
    var body: some View {
        PsycheRule(inset: HomeDockMetrics.rowAvatarSize + HomeDockMetrics.rowGap)
            .padding(.horizontal, HomeDockMetrics.rowInset)
    }
}

// MARK: - Flat Row Shell

private struct HomeFlatRow<Avatar: View, MenuContent: View>: View {
    let title: String
    let subtitle: String
    let timestamp: Date
    let highlightQuery: String?
    @ViewBuilder let avatar: () -> Avatar
    @ViewBuilder let menu: () -> MenuContent
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: HomeDockMetrics.rowGap) {
                avatar()

                VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: PsycheSpacing.sm) {
                        HomeHighlightedText(
                            text: title,
                            query: highlightQuery,
                            font: PsycheTypography.titleMedium,
                            baseColor: HomeGold.ink
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                        Spacer(minLength: 0)

                        ConversationTimestamp(date: timestamp)
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(HomeGold.timestamp)
                            .lineLimit(1)
                            .fixedSize()
                    }

                    HomeHighlightedText(
                        text: subtitle,
                        query: highlightQuery,
                        font: PsycheTypography.bodyMedium,
                        baseColor: HomeGold.secondary
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, HomeDockMetrics.rowInset)
            .padding(.vertical, PsycheSpacing.smPlus)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .contextMenu { menu() }
    }
}

struct HomeHighlightedText: View {
    let text: String
    let query: String?
    let font: Font
    let baseColor: Color

    var body: some View {
        if let query, !query.isEmpty,
           SearchKeywords.firstHit(in: text, terms: SearchKeywords.terms(query)) != nil {
            Text(HomeMessageFormatting.highlightedAttributedString(text: text, query: query, baseColor: baseColor))
                .font(font)
        } else {
            Text(verbatim: text)
                .font(font)
                .foregroundStyle(baseColor)
        }
    }
}

// MARK: - Bot Row

private extension HomeFilterKind {
    func restingSubtitle(_ preview: String?) -> String {
        if let preview, !preview.isEmpty { return preview }
        switch self {
        case .failed: return BloubActivity.alert.replyStatus
        case .scheduled: return BloubActivity.sleep.replyStatus
        default: return AppLocalized("No messages yet")
        }
    }
}

struct HomeBotListRow: View {
    let bot: BotProfile
    let motion: Namespace.ID
    let row: HomeBotRowSnapshot
    @ObservedObject var work: BotWorkMotion
    var highlightQuery: String? = nil
    let onOpen: () -> Void
    let onEdit: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    private var subtitleText: String {
        let status = row.presence.status
        if status == .needsReply { return BloubActivity.notify.replyStatus }
        // The cached chat can publish a phase before the global active set
        // changes (e.g. compaction). Ignore portrait-only completion poses.
        let phase = row.roomPhase ?? work.phase
        switch phase {
        case .thinking, .wide, .notify, .hexagon, .play, .orbit, .comet, .swirl:
            return phase.replyStatus
        default:
            let preview = row.message.hidden ? AppLocalized("Locked") : row.message.text
            return status == .working ? AppLocalized("Working…") : status.restingSubtitle(preview)
        }
    }

    private var canDelete: Bool {
        !bot.isMain && bot.id != BotProfile.defaultMainId
    }

    var body: some View {
        HomeFlatRow(
            title: bot.name,
            subtitle: subtitleText,
            timestamp: row.message.timestamp,
            highlightQuery: highlightQuery,
            avatar: { avatar },
            menu: {
                HomeBotContextMenu(
                    bot: bot,
                    onEdit: onEdit,
                    onTogglePin: canDelete ? onTogglePin : nil,
                    onDelete: canDelete ? onDelete : nil
                )
            },
            action: onOpen
        )
        .accessibilityIdentifier("home.bot." + bot.id)
    }

    private var avatar: some View {
        HomeBotPortrait(bot: bot, row: row, size: HomeDockMetrics.rowAvatarSize)
            .frame(width: HomeDockMetrics.rowAvatarSize, height: HomeDockMetrics.rowAvatarSize)
            .matchedGeometryEffect(id: HomeChatItem.bot(bot).id, in: motion)
    }
}

// MARK: - Room Row

struct HomeRoomListRow: View {
    let room: BotRoom
    let motion: Namespace.ID
    let row: HomeRoomRowSnapshot
    var highlightQuery: String? = nil
    let onOpen: () -> Void
    let onTogglePin: () -> Void
    let onSettings: () -> Void
    let onDelete: () -> Void

    private var subtitleText: String {
        if row.status == .needsReply { return BloubActivity.notify.replyStatus }
        if let speakerID = row.speakerID, let speaker = row.members.first(where: { $0.id == speakerID }) {
            return "\(speaker.name) · \((row.speakerPhase ?? .thinking).replyStatus)"
        }
        return row.status == .working ? AppLocalized("Working…") : row.status.restingSubtitle(row.lastPreview)
    }

    var body: some View {
        HomeFlatRow(
            title: room.name,
            subtitle: subtitleText,
            timestamp: room.updatedAt,
            highlightQuery: highlightQuery,
            avatar: {
                HomeRoomAvatarView(
                    room: room,
                    row: row,
                    size: HomeDockMetrics.rowAvatarSize
                )
                .matchedGeometryEffect(id: HomeChatItem.room(room).id, in: motion)
            },
            menu: {
                HomeRoomContextMenu(
                    room: room,
                    onTogglePin: onTogglePin,
                    onSettings: onSettings,
                    onDelete: onDelete
                )
            },
            action: onOpen
        )
    }
}

// MARK: - Context Menus

/// Long-press menu for a Bot. Marker rows are informational (disabled) so
/// Chief / Private / Pinned status stays available without
/// adding visual chrome to the flat row.
struct HomeBotContextMenu: View {
    @ObservedObject private var locks = SessionLockStore.shared
    let bot: BotProfile
    var onEdit: (() -> Void)? = nil
    var onTogglePin: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil

    private var hasMarkers: Bool {
        bot.isMain || bot.isPrivate || bot.isPinned
    }

    var body: some View {
        if bot.isMain {
            infoItem("Chief", icon: .starFilled)
        }
        if bot.isPrivate {
            infoItem("Private", icon: .lockFilled)
        }
        if bot.isPinned {
            infoItem("Pinned", icon: .starFilled)
        }

        if hasMarkers {
            Divider()
        }

        if locks.globalEnabled, let sid = bot.activeSessionId, !sid.isEmpty {
            Button {
                Task { await locks.toggleProtection(sid) }
            } label: {
                PsycheLabel(locks.isLocked(sid) ? AppLocalized("Remove session lock") : AppLocalized("Lock this session"),
                            systemName: locks.isLocked(sid) ? "lock.open" : "lock")
            }
        }
        if let onEdit {
            Button(action: onEdit) {
                PsycheLabel("Edit Bot", icon: .pencil)
            }
        }
        if let onTogglePin {
            Button(action: onTogglePin) {
                PsycheLabel(
                    LocalizedStringKey(bot.isPinned ? "Unstar Bot" : "Star Bot"),
                    icon: bot.isPinned ? .starFilled : .star
                )
            }
        }
        if let onDelete {
            Divider()
            Button(role: .destructive, action: onDelete) {
                PsycheLabel("Delete Bot", icon: .trash)
            }
        }
    }

    private func infoItem(_ title: LocalizedStringKey, icon: PsycheIcon) -> some View {
        Button(action: {}) {
            PsycheLabel(title, icon: icon)
        }
        .disabled(true)
    }
}

/// Long-press menu for a group room, including the star toggle shown in the
/// top star area.
struct HomeRoomContextMenu: View {
    let room: BotRoom
    let onTogglePin: () -> Void
    let onSettings: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Button(action: onTogglePin) {
            PsycheLabel(
                LocalizedStringKey(room.isPinned ? "Unstar Group Chat" : "Star Group Chat"),
                icon: room.isPinned ? .starFilled : .star
            )
        }
        Button(action: onSettings) {
            PsycheLabel("Room Settings", icon: .pencil)
        }
        Divider()
        Button(role: .destructive, action: onDelete) {
            PsycheLabel("Delete Room", icon: .trash)
        }
    }
}

struct HomeFirstBotGuide: View {
    let ready: Bool
    let create: () -> Void
    @ObservedObject private var providers = ProviderConfigStore.shared

    var body: some View {
        VStack(spacing: PsycheSpacing.xl) {
            HStack(spacing: PsycheSpacing.xsPlus) {
                BloubAvatar(name: "Iris", size: 42, live: false, shape: .iris, expression: .happy)
                    .rotationEffect(.degrees(-12))
                    .offset(y: 10)
                BloubAvatar(name: "Psyche", size: 72, shape: .psyche, expression: .curious)
                BloubAvatar(name: "Zeus", size: 42, live: false, shape: .zeus, expression: .attentive)
                    .rotationEffect(.degrees(12))
                    .offset(y: 8)
            }
            .accessibilityHidden(true)

            if ready {
                VStack(spacing: PsycheSpacing.sm) {
                    Text("Create your first Bot")
                        .font(PsycheTypography.headlineSmall)
                        .foregroundStyle(HomeGold.ink)
                        .accessibilityAddTraits(.isHeader)
                    Group {
                        if providers.instances.isEmpty {
                            Text("Name your Bot, then sign in to a model provider or enter an API key.")
                        } else {
                            Text("Give your Bot a name and choose a model to start chatting.")
                        }
                    }
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(HomeGold.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Button(action: create) {
                    PsycheLabel("Create a Bot", icon: .plus, iconSize: PsycheIconMetrics.inline)
                        .font(PsycheTypography.titleMedium)
                        .padding(.horizontal, PsycheSpacing.xxl)
                        .padding(.vertical, PsycheSpacing.md)
                        .frame(minHeight: PsycheControlHeight.standard)
                        .floatingGlassControl(in: Capsule(), style: .selected)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.createFirstBot")
            } else {
                ProgressView("Loading…")
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(HomeGold.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 320)
        .padding(PsycheSpacing.xxl)
    }
}

/// Scope asynchronous results to their query and lock state. Neither stale
/// hits nor previously unlocked snippets may flash when switching contexts.
private struct HistoryQuery: Hashable {
    let text: String
    let excluded: Set<String>
}

struct HomeHistoryResults: View {
    let query: String
    let hasNameMatches: Bool
    let onOpenHit: (ChatStore.HomeHit) -> Void
    @ObservedObject private var locks = SessionLockStore.shared
    @ObservedObject private var bots = BotStore.shared
    @ObservedObject private var rooms = BotRoomStore.shared
    @State private var completed: HistoryQuery?
    @State private var hits: [ChatStore.HomeHit] = []

    var body: some View {
        let key = HistoryQuery(text: query, excluded: locks.protectedSessionIds)
        let shown = completed == key ? hits.filter { title(for: $0) != nil } : []
        VStack(alignment: .leading, spacing: 0) {
            if !shown.isEmpty {
                Text("Chat history")
                    .font(PsycheTypography.labelLarge)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .padding(.horizontal, HomeDockMetrics.rowInset)
                    .padding(.vertical, PsycheSpacing.md)
                    .accessibilityAddTraits(.isHeader)
                LazyVStack(spacing: 0) {
                    ForEach(shown) { hit in
                        historyRow(hit)
                    }
                }
            } else if !hasNameMatches, completed == key {
                Text("No matches")
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, PsycheSpacing.xxxl)
                    .accessibilityIdentifier("home.search.empty")
            } else if completed != key {
                // Keep a real row mounted in the lazy stack while the history
                // request runs, even when no bot name matches.
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.settingsRow)
            }
        }
        .task(id: key) {
            do { try await Task.sleep(nanoseconds: 160_000_000) } catch { return }
            let matches = await ChatStore.shared.homeHistory(query: key.text, excluding: key.excluded)
            guard !Task.isCancelled else { return }
            hits = matches
            completed = key
        }
    }

    private func title(for hit: ChatStore.HomeHit) -> String? {
        switch hit.destination {
        case .bot(let id, _): bots.bot(id: id)?.name
        case .room(let id): rooms.room(id: id)?.name
        }
    }

    private func historyRow(_ hit: ChatStore.HomeHit) -> some View {
        Button {
            onOpenHit(hit)
        } label: {
            HStack(spacing: PsycheSpacing.md) {
                PsycheIconView(systemName: "bubble.left", size: PsycheIconMetrics.action)
                    .frame(width: HomeDockMetrics.rowAvatarSize, height: HomeDockMetrics.rowAvatarSize)
                VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                    HStack(spacing: PsycheSpacing.sm) {
                        Text(verbatim: title(for: hit) ?? "").font(PsycheTypography.bodyLarge.weight(.medium)).lineLimit(1)
                        Spacer()
                        ConversationTimestamp(date: hit.date)
                            .font(PsycheTypography.bodySmall).foregroundStyle(PsycheColors.textTertiary)
                    }
                    HomeHighlightedText(text: hit.snippet, query: query, font: PsycheTypography.bodyMedium,
                                        baseColor: PsycheColors.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(.horizontal, HomeDockMetrics.rowInset)
            .padding(.vertical, PsycheSpacing.smPlus)
            .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityIdentifier("home.history." + hit.id)
    }
}
