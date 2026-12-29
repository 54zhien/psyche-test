// Native toolbar above a scrolling roster and a keyboard-pinned search dock.

import Combine
import SwiftUI
import UIKit

enum HomeDockMetrics {
    static let pillHeight: CGFloat = 56
    static let topBarControlSize: CGFloat = 44
    static let topBarInsetHeight: CGFloat = 56
    static let toolbarInset: CGFloat = 16
    static let rowInset: CGFloat = 20
    static let rowAvatarSize: CGFloat = 46
    static let rowGap: CGFloat = 12
    static let starAvatarSize: CGFloat = 64
    static let starTileWidth: CGFloat = 78
    static let starTileSpacing: CGFloat = 12

    static func avatarRingWidth(for size: CGFloat) -> CGFloat {
        max(2, min(4, size * 0.09))
    }
}

// Menus bridge the label to a UIKit image, dropping the tint on nested
// resizable templates. Resolve just these two custom marks for this menu.
private struct HomeCreationMenuLabel: View {
    let title: LocalizedStringKey
    let icon: PsycheIcon
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Label {
            Text(title)
        } icon: {
            if let mark = icon.uiImage() {
                Image(uiImage: mark.withTintColor(colorScheme == .dark ? .white : .black,
                                                  renderingMode: .alwaysOriginal))
                    .renderingMode(.original)
            } else {
                Image(systemName: icon == .bot ? "person.badge.plus" : "person.2")
            }
        }
    }
}

extension ContentView {
    @MainActor
    private var concentricEdgeInset: CGFloat {
        PsycheDisplayGeometry.concentricEdgeInset(forCapsuleHeight: HomeDockMetrics.pillHeight)
    }

    var homeBotListRoot: some View {
        let topSafeArea = PsycheDisplayGeometry.topSafeAreaInset
        let restingInset = concentricEdgeInset
        let topHeight = topSafeArea + HomeDockMetrics.topBarInsetHeight

        return HomeBotListScrollBody(
            controls: homeControls,
            homeSessions: homeSessions,
            topInset: topHeight,
            bottomInset: 34,
            onOpenBot: { bot in
                PsycheHaptics.play(.navigate)
                openBot(bot)
            },
            onEditBot: { bot in
                PsycheHaptics.play(.panel)
                editingBot = bot
            },
            onNewBot: { initiallyPrivate in
                PsycheHaptics.play(.navigate)
                presentNewBot(initiallyPrivate: initiallyPrivate)
            },
            onTogglePin: { bot in
                Task { @MainActor in
                    await botStore.togglePin(botId: bot.id)
                    if let current = botStore.bot(id: bot.id), current.isPinned != bot.isPinned {
                        PsycheHaptics.play(.snap)
                    }
                }
            },
            onDeleteBot: { deletingBot = $0 },
            onOpenRoom: { id in
                PsycheHaptics.play(.navigate)
                openRoom(id)
            },
            onToggleRoomPin: { room in
                Task { @MainActor in
                    await botRoomStore.togglePin(roomId: room.id)
                    if let current = botRoomStore.room(id: room.id), current.isPinned != room.isPinned {
                        PsycheHaptics.play(.snap)
                    }
                }
            },
            onDeleteRoom: { deletingRoom = $0 },
            onRoomSettings: { room in
                PsycheHaptics.play(.panel)
                searchFocused = false
                dismissHomeKeyboard()
                roomSettingsRoom = room
            },
            onOpenSession: { id in
                PsycheHaptics.play(.navigate)
                switchToSession(id, animated: true)
            },
            onOpenHistory: { hit in
                PsycheHaptics.play(.navigate)
                searchFocused = false
                switch hit.destination {
                case .bot(_, let session):
                    openHistorySession(session, message: hit.messageId)
                case .room(let id):
                    navigationPath.append(HomeNavRoute.historyRoom(room: id, message: hit.messageId))
                }
            }
        )
        .overlay(alignment: .top) {
            HomeTopFade(height: topHeight)
        }
        // The field and the scroll view share the navigation stack's keyboard
        // safe area. SwiftUI reserves the live dock height for the scroll view,
        // including during interactive dismissal and keyboard switches.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HomeBottomSearchDock(
                concentricEdgeInset: restingInset,
                controls: homeControls,
                externalFocused: $searchFocused,
                onOpenInbox: { openInbox() },
                onDismissSearch: { dismissSearch() }
            )
            .background { ConversationBottomFade() }
        }
        .background {
            Color(uiColor: HomeGold.canvasUI)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .top) {
            HStack(spacing: 10) {
                homeProfileButton
                Spacer()
                homeNewBotButton
            }
            .padding(.horizontal, HomeDockMetrics.toolbarInset)
            .frame(height: HomeDockMetrics.topBarInsetHeight)
            .padding(.top, topSafeArea)
        }
        .overlay(alignment: .top) {
            // Chat destinations own their own measured notice. Hosting here
            // keeps this fallback on the home page even during interactive pops.
            if navigationPath.isEmpty {
                BackgroundInterruptionBanner()
                    .frame(maxWidth: 540)
                    .padding(.horizontal, HomeDockMetrics.toolbarInset)
                    .padding(.top, topHeight + PsycheSpacing.xs)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .toolbar(.hidden, for: .navigationBar)
        .onReceive(SessionActivityTracker.shared.$activeSessions.removeDuplicates().dropFirst()) { _ in
            // Pick up the persisted reply as soon as a background turn ends.
            // Reuse the same coalescer as message writes and navigation.
            if navigationPath.isEmpty { refreshSessionList() }
        }
        .alert("Delete Room?", isPresented: Binding(
            get: { deletingRoom != nil }, set: { if !$0 { deletingRoom = nil } }
        ), presenting: deletingRoom) { room in
            Button("Delete", role: .destructive) {
                Task {
                    if await botRoomStore.deleteRoom(id: room.id) {
                        PsycheHaptics.play(.snap)
                    } else {
                        PsycheHaptics.play(.error)
                        PsycheToast.show(AppLocalized("Couldn't delete the room."), duration: 2.4,
                                         systemImage: "exclamationmark.triangle.fill")
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { room in
            Text("This permanently deletes \"\(room.name)\" and its room messages.")
        }
    }

    // MARK: - Top Bar

    private var homeProfileButton: some View {
        Button {
            PsycheHaptics.play(.navigate)
            presentSettings()
        } label: {
            PsycheIconView(systemName: "gearshape", size: PsycheIconMetrics.action)
                .foregroundStyle(HomeGold.onGlass)
                .frame(width: HomeDockMetrics.topBarControlSize, height: HomeDockMetrics.topBarControlSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
        .accessibilityIdentifier("home.settings")
        .accessibilityLabel(Text("Settings"))
    }

    private var homeNewBotButton: some View {
        Menu {
            Button {
                PsycheHaptics.play(.navigate)
                presentNewBot()
            } label: {
                HomeCreationMenuLabel(title: "New Bot", icon: .bot)
            }
            Button {
                PsycheHaptics.play(.navigate)
                presentNewRoom()
            } label: {
                HomeCreationMenuLabel(title: "New Group Chat", icon: .groupChat)
            }
        } label: {
            PsycheIconView(systemName: "plus", size: PsycheIconMetrics.action)
                .foregroundStyle(HomeGold.onGlass)
                .frame(width: HomeDockMetrics.topBarControlSize, height: HomeDockMetrics.topBarControlSize)
                .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
        }
        .buttonStyle(.plain)
        .frame(width: HomeDockMetrics.topBarControlSize, height: HomeDockMetrics.topBarControlSize)
        .accessibilityIdentifier("home.create")
        .accessibilityLabel(Text("Create"))
    }

    private func presentNewBot(initiallyPrivate: Bool = false) {
        searchFocused = false
        dismissHomeKeyboard()
        navigationPath.append(HomeNavRoute.newBot(initiallyPrivate: initiallyPrivate))
    }

    private func presentNewRoom() {
        searchFocused = false
        dismissHomeKeyboard()
        homeControls.searchText = ""
        navigationPath.append(HomeNavRoute.newRoom)
    }

    func openInbox() {
        searchFocused = false
        showHomeInbox = true
    }

    @ViewBuilder
    var additionalSettingsRows: some View {
        if #available(iOS 17.0, *), SyncV2Bootstrap.isEnabled {
            PsycheSettingsDivider()
            PsycheSettingsActionRow("Sync Status", icon: .cloudSync, showsDisclosure: true) {
                activeToolSheet = .syncMigrationDetail
            }
        }
        #if DEBUG
        PsycheSettingsDivider()
        PsycheSettingsActionRow("Keep Screen Awake", icon: keepScreenAwake ? .checkCircleFilled : .sun) {
            toggleDebugScreenAwake()
        }
        #endif
    }

    func presentSettings() {
        searchFocused = false
        dismissHomeKeyboard()
        activeToolSheet = nil
        navigationPath = NavigationPath([HomeNavRoute.settings])
    }

    #if DEBUG
    func toggleDebugScreenAwake() {
        keepScreenAwake.toggle()
        IdleTimerLease.set(.debugMenu, held: keepScreenAwake, reason: "debug menu")
    }
    #endif

    // MARK: - Bot Roster Helpers

    /// Open the Bot's current segment, creating Part 1 on first tap.
    func openBot(_ bot: BotProfile) {
        Task { @MainActor in
            guard let session = await botStore.openOrCreateActiveSession(for: bot.id) else { return }
            refreshSessionList()
            switchToSession(session.id, animated: true)
        }
    }
}

// MARK: - ScrollView Body

private struct HomeBotListScrollBody: View {
    @ObservedObject private var botStore = BotStore.shared
    @ObservedObject private var botRoomStore = BotRoomStore.shared
    @ObservedObject private var activityTracker = SessionActivityTracker.shared
    @ObservedObject private var asks = UserAskCenter.shared
    @ObservedObject private var approvalCenter = BotApprovalCenter.shared
    @ObservedObject private var roomOrchestrator = BotRoomOrchestrator.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ObservedObject var controls: HomeListControls
    let homeSessions: HomeSessionIndex
    let topInset: CGFloat
    let bottomInset: CGFloat

    let onOpenBot: (BotProfile) -> Void
    let onEditBot: (BotProfile) -> Void
    let onNewBot: (Bool) -> Void
    let onTogglePin: (BotProfile) -> Void
    let onDeleteBot: (BotProfile) -> Void
    let onOpenRoom: (String) -> Void
    let onToggleRoomPin: (BotRoom) -> Void
    let onDeleteRoom: (BotRoom) -> Void
    let onRoomSettings: (BotRoom) -> Void
    let onOpenSession: (String) -> Void
    var onOpenHistory: (ChatStore.HomeHit) -> Void = { _ in }

    @Namespace private var avatarMotion
    @ObservedObject private var locks = SessionLockStore.shared
    @State private var routineRevision = 0
    @State private var routineBotIDs = Set<String>()
    @State private var routineRoomIDs = Set<String>()
    @State private var persistedFailures = Set<String>()

    @ObservedObject private var directPreviews = BotStore.shared.homePreviews

    private var statusSnapshot: HomeStatusSnapshot {
        HomeStatusSnapshot.live(
            bots: botStore.bots,
            sessionIndex: homeSessions,
            rooms: botRoomStore.rooms,
            tracker: activityTracker,
            approvals: approvalCenter,
            orchestrator: roomOrchestrator,
            routineBotIDs: routineBotIDs,
            routineRoomIDs: routineRoomIDs,
            failedSessionIDs: persistedFailures,
            pendingAsks: Set(asks.asks.values.filter { $0.state == .pending }.map(\.sessionId))
        )
    }

    var body: some View {
        GeometryReader { viewport in
            roster(emptyHeight: max(0, viewport.size.height - viewport.safeAreaInsets.bottom - topInset - bottomInset))
        }
    }

    private func roster(emptyHeight: CGFloat) -> some View {
        let searchQuery = controls.query
        let isSearching = !searchQuery.isEmpty
        let activeHomeFilter = controls.filter
        let snapshot = statusSnapshot
        let previews = directPreviews.entries
        let result = HomeRoster(
            bots: botStore.bots, rooms: botRoomStore.rooms,
            snapshot: snapshot, filter: activeHomeFilter,
            search: isSearching ? searchQuery : nil,
            timestamp: { botTimestamp($0, preview: previews[$0.id]) }
        )
        // Keep UIScrollView (and the keyboard it interacts with) mounted
        // across the first character. Replacing the scroll view here
        // resigns the dock's first responder in the middle of input.
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let persistenceError = botStore.lastPersistenceError {
                        persistenceWarningBanner(persistenceError)
                            .zIndex(2)
                    }
                    if !isSearching && result.isEmpty && activeHomeFilter == nil {
                        if botStore.lastPersistenceError == nil {
                            HomeFirstBotGuide(ready: botStore.hasBootstrapped && botRoomStore.hasBootstrapped) {
                                onNewBot(false)
                            }
                            .frame(maxWidth: .infinity, minHeight: emptyHeight)
                        }
                    } else {
                        if !result.stars.isEmpty {
                            HomeStarStrip(
                                items: result.stars,
                                motion: avatarMotion,
                                memberBots: memberBots,
                                statusForBot: { snapshot.status(for: $0) },
                                onOpenBot: onOpenBot, onEditBot: onEditBot,
                                onToggleBotPin: onTogglePin, onDeleteBot: onDeleteBot,
                                onOpenRoom: onOpenRoom, onRoomSettings: onRoomSettings,
                                onDeleteRoom: onDeleteRoom, onToggleRoomPin: onToggleRoomPin
                            )
                            .anchorPreference(key: HomeTempleStarBounds.self, value: .bounds) { $0 }
                            .padding(.bottom, result.rows.isEmpty ? 0 : 8)
                            .zIndex(1)
                        }
                        ForEach(result.rows) { item in
                            Group {
                                switch item {
                                case .bot(let bot):
                                    botRow(bot, preview: previews[bot.id], status: snapshot.status(for: bot),
                                           highlightQuery: isSearching ? searchQuery : nil)
                                case .room(let room):
                                    roomRow(room, snapshot: snapshot, highlightQuery: isSearching ? searchQuery : nil)
                                }
                            }
                            .overlay(alignment: .bottom) {
                                if item.id != result.rows.last?.id {
                                    HomeRowSeparator()
                                }
                            }
                        }
                    }
                    if isSearching {
                        HomeHistoryResults(query: searchQuery, hasNameMatches: !result.rows.isEmpty,
                                           onOpenHit: onOpenHistory)
                    }
                }
                .padding(.top, topInset)
                .padding(.bottom, bottomInset)
                .id("home.roster.start")
                // Store writes complete asynchronously. Animate the observed change,
                // keeping streaming previews and status changes out of this transaction.
                .animation(PsycheMotion.resolved(.spring(response: 0.36, dampingFraction: 0.86),
                                                 reduceMotion: reduceMotion), value: result.stars.map(\.id))
            }
            .scrollContentBackground(.hidden)
            .modifier(ConversationScrollEdges())
            .scrollDismissesKeyboard(isSearching ? .never : .interactively)
            .onChange(of: searchQuery) { _ in
                reader.scrollTo("home.roster.start", anchor: .top)
            }
            .onChange(of: activeHomeFilter) { _ in
                reader.scrollTo("home.roster.start", anchor: .top)
            }
        }
        .modifier(HomeTempleScene(visible: !isSearching && !result.stars.isEmpty, topInset: topInset))
        .overlayPreferenceValue(HomeTempleStarBounds.self) { strip in
            if result.rows.isEmpty, activeHomeFilter != nil, !isSearching {
                GeometryReader { proxy in
                    let top = max(topInset, strip.map { proxy[$0].maxY } ?? 0)
                    let bottom = proxy.size.height - proxy.safeAreaInsets.bottom
                    if bottom > top {
                        Text("Nothing here yet")
                            .foregroundStyle(PsycheColors.textSecondary)
                            .position(x: proxy.size.width / 2, y: (top + bottom) / 2)
                            .accessibilityIdentifier("home.filter.empty")
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .botRoutinesDidChange).receive(on: RunLoop.main)) { _ in
            routineRevision &+= 1
        }
        .task(id: routineRevision) {
            let routines = await BotAppServices.shared.routineEngine.listRoutines()
            guard !Task.isCancelled else { return }
            let enabled = routines.filter { $0.enabled && $0.pause == nil }
            routineBotIDs = Set(enabled.map(\.botId))
            routineRoomIDs = Set(enabled.compactMap(\.target.roomId) + enabled.compactMap(\.deliverToRoomId))
        }
        .onReceive(NotificationCenter.default.publisher(for: .sessionDidUpdate)
            .throttle(for: .milliseconds(350), scheduler: RunLoop.main, latest: true)) { _ in
                directPreviews.refresh()
            }
        .task(id: ObjectIdentifier(homeSessions)) {
            directPreviews.refresh()
        }
        .task(id: homeSessions.newestUpdate) {
            let failures = await ChatStore.shared.loadLatestSessionErrors()
            guard !Task.isCancelled else { return }
            persistedFailures = Set(failures.map(\.sessionId))
        }
    }

    // MARK: - Rows

    private func botTimestamp(_ bot: BotProfile, preview: HomeSessionIndex.DirectPreview?) -> Date {
        preview?.updatedAt
            ?? bot.activeSessionId.flatMap { homeSessions.byID[$0]?.updatedAt }
            ?? bot.updatedAt
    }

    private func botRow(_ bot: BotProfile, preview: HomeSessionIndex.DirectPreview?,
                        status: HomeFilterKind, highlightQuery: String?) -> some View {
        let locked = locks.protectedSessionIds
        let hidden = bot.activeSessionId.map(locked.contains) == true
            || preview.map { locked.contains($0.sessionID) } == true
        return HomeBotListRow(
            bot: bot, motion: avatarMotion,
            status: status,
            work: BotWorkMotion.home(for: bot),
            roomPhase: roomOrchestrator.portraitMotion(botID: bot.id, roomID: nil),
            previewText: hidden ? AppLocalized("Locked") : preview?.text,
            timestamp: botTimestamp(bot, preview: preview),
            highlightQuery: highlightQuery,
            onOpen: { onOpenBot(bot) },
            onEdit: { onEditBot(bot) },
            onTogglePin: { onTogglePin(bot) },
            onDelete: { onDeleteBot(bot) }
        )
    }

    private func roomRow(_ room: BotRoom, snapshot: HomeStatusSnapshot, highlightQuery: String?) -> some View {
        HomeRoomListRow(
            room: room, motion: avatarMotion,
            status: snapshot.status(for: room),
            speakerID: roomOrchestrator.activeSpeakerByRoom[room.id],
            speakerPhase: roomOrchestrator.speakerPhaseByRoom[room.id],
            memberBots: memberBots(for: room),
            statusForBot: { snapshot.status(for: $0) },
            lastPreview: botRoomStore.lastMessagePreviews[room.id],
            highlightQuery: highlightQuery,
            onOpen: { onOpenRoom(room.id) },
            onTogglePin: { onToggleRoomPin(room) },
            onSettings: { onRoomSettings(room) },
            onDelete: { onDeleteRoom(room) }
        )
    }

    private func memberBots(for room: BotRoom) -> [BotProfile] {
        room.memberBotIds.compactMap { botStore.bot(id: $0) }
    }

    // MARK: - Persistence Banner

    private func persistenceWarningBanner(_ message: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: PsycheRadius.card, style: .continuous)
        return HStack(spacing: PsycheSpacing.sm) {
            PsycheIconView(systemName: "exclamationmark.triangle.fill", size: PsycheIconMetrics.compact)
                .foregroundStyle(PsycheColors.statusWarningText)
                .accessibilityHidden(true)

            Text(verbatim: message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(PsycheColors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button("Retry") {
                Task { @MainActor in
                    await botStore.reload()
                    await botStore.rebootstrapIfEmpty()
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(PsycheColors.textAccent)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(PsycheColors.textAccent.opacity(0.12)))
            .buttonStyle(.plain)

            Button {
                botStore.clearPersistenceError()
            } label: {
                PsycheIconView(systemName: "xmark", size: PsycheIconMetrics.badge)
                    .foregroundStyle(PsycheColors.textTertiary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Dismiss"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(shape.fill(PsycheSettingsHairline.cardFill))
        .overlay {
            shape.strokeBorder(PsycheColors.statusWarningText.opacity(0.35), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, PsycheSpacing.mdPlus)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }
}

// MARK: - Concentric Bottom Search Dock

private struct HomeBottomSearchDock: View {
    enum Layout {
        static let gap: CGFloat = 10
    }

    let concentricEdgeInset: CGFloat
    @ObservedObject var controls: HomeListControls
    @Binding var externalFocused: Bool
    @FocusState private var fieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let onOpenInbox: () -> Void
    let onDismissSearch: () -> Void

    private var isSearchExpanded: Bool {
        fieldFocused || !controls.searchText.isEmpty
    }

    var body: some View {
        let side = isSearchExpanded ? PsycheMetrics.Composer.raisedMarginH : concentricEdgeInset
        // The system already positions this inset above the keyboard. Focus
        // only changes the small gap between the glass and that edge.
        let gap = fieldFocused
            ? PsycheComposerGeometry.raisedBottomSpacing
            : concentricEdgeInset - PsycheDisplayGeometry.bottomSafeAreaInset
        HStack(spacing: 0) {
            HomeFilterButton(controls: controls)
                .fixedSize()
                .opacity(isSearchExpanded ? 0 : 1)
                .frame(width: isSearchExpanded ? 0 : Layout.gap + HomeDockMetrics.pillHeight, alignment: .leading)
                .allowsHitTesting(!isSearchExpanded)
                .accessibilityHidden(isSearchExpanded)
            searchCapsule
                .frame(maxWidth: .infinity)
            inboxButton
                .fixedSize()
                .opacity(isSearchExpanded ? 0 : 1)
                .frame(width: isSearchExpanded ? 0 : Layout.gap + HomeDockMetrics.pillHeight, alignment: .trailing)
                .allowsHitTesting(!isSearchExpanded)
                .accessibilityHidden(isSearchExpanded)
        }
        .frame(height: HomeDockMetrics.pillHeight)
        .padding(.horizontal, side)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: isSearchExpanded)
        .padding(.bottom, gap)
        .animation(reduceMotion ? nil : PsycheComposerGeometry.expansion, value: gap)
        .onDisappear {
            fieldFocused = false
            externalFocused = false
        }
        .onChange(of: fieldFocused) { focused in
            externalFocused = focused
        }
        .onChange(of: externalFocused) { focused in
            if fieldFocused != focused { fieldFocused = focused }
        }
    }

    private var inboxButton: some View {
        Button {
            PsycheHaptics.play(.navigate)
            onOpenInbox()
        } label: {
            PsycheIconView(systemName: "tray", size: PsycheIconMetrics.action)
                .foregroundStyle(HomeGold.onGlass)
                .frame(width: HomeDockMetrics.pillHeight, height: HomeDockMetrics.pillHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(PsycheFloatingGlassSurface(shape: Circle()))
        .accessibilityLabel(Text("Inbox"))
        .accessibilityIdentifier("home.inbox")
    }

    private var searchCapsule: some View {
        HStack(spacing: PsycheSpacing.sm) {
            PsycheIconView(.search, size: PsycheIconMetrics.action)
                .foregroundStyle(HomeGold.onGlass)
                .accessibilityHidden(true)
                .onTapGesture {
                    fieldFocused = true
                }

            TextField(AppLocalized("Search"), text: $controls.searchText)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(HomeGold.ink)
                .tint(HomeGold.onGlass)
                .focused($fieldFocused)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("home.search")
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit { fieldFocused = false }

            if isSearchExpanded {
                Button(action: clearSearch) {
                    PsycheIconView(.close, size: PsycheIconMetrics.action)
                        .foregroundStyle(HomeGold.onGlass)
                        .frame(width: HomeDockMetrics.pillHeight, height: HomeDockMetrics.pillHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear search"))
                .accessibilityIdentifier("home.clear")
                .transition(.opacity)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, isSearchExpanded ? 2 : 14)
        .frame(maxWidth: .infinity)
        .frame(height: HomeDockMetrics.pillHeight)
        .modifier(PsycheFloatingGlassSurface(shape: Capsule(), interactive: true))
    }

    private func clearSearch() {
        PsycheHaptics.play(.tap)
        onDismissSearch()
        fieldFocused = false
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil, from: nil, for: nil
        )
    }
}
