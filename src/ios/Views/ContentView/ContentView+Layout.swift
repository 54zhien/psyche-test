import SwiftUI

enum HomeNavRoute: Hashable {
    case room(String)
    case roomWorker(String)
    case historyRoom(room: String, message: String)
    case newBot(initiallyPrivate: Bool)
    case newRoom
    case settings
}

struct HistorySessionTarget: Equatable {
    let session: String
    let message: String
}

enum HomeFilterKind: String, CaseIterable, Identifiable {
    case needsReply
    case working
    case failed
    case scheduled
    case idle

    var id: String { rawValue }

    var portraitActivity: BloubActivity {
        switch self {
        case .working: .thinking
        case .needsReply: .notify
        case .failed: .alert
        case .scheduled: .sleep
        case .idle: .idle
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .working: "In progress"
        case .needsReply: "Needs your reply"
        case .idle: "Idle"
        case .failed: "Needs attention"
        case .scheduled: "Scheduled tasks"
        }
    }
}

private let shareLog = AppLogger(category: "Share")
private let draftLog = AppLogger(category: "DraftSession")

extension ContentView {
    // Apply app font scaling inside the unified NavigationStack hosting boundary.
    var homeNavigationLayout: some View {
        NavigationStack(path: $navigationPath) {
            homeListHost
                .onChange(of: navigationPath.count) { _ in
                    if !navigationPath.isEmpty { showHomeInbox = false }
                }
                .navigationDestination(for: String.self) { id in
                    // Also cover a restored path or a raw NavigationLink from older builds.
                    if let worker = roomWorkerID(for: id) {
                        roomWorkerDestination(worker)
                    } else {
                        pushedSessionChat(id)
                            .id(id)
                    }
                }
                .navigationDestination(for: HomeNavRoute.self) { route in
                    homeNavDestination(route)
                }
                .navigationDestination(for: SettingsDeepLinkTarget.self) { target in
                    settingsPage(target)
                }
        }
        .sheet(isPresented: $showHomeInbox, onDismiss: navigateFromInbox) {
            HomeInboxPresentation(sessionIndex: homeSessions) { target in
                pendingInboxTarget = target
                showHomeInbox = false
            }
            .appFontScale()
        }
        .appFontScale()
        .overlay {
            PsycheLaunchHandoff(isHome: navigationPath.isEmpty)
        }
    }

    private func navigateFromInbox() {
        guard let target = pendingInboxTarget else { return }
        pendingInboxTarget = nil
        guard navigationPath.isEmpty else { return }
        switch target {
        case .bot(let id):
            if let bot = botStore.bot(id: id) { openBot(bot) }
        case .room(let id):
            openRoom(id)
        case .session(let id):
            switchToSession(id, animated: true)
        }
    }

    private func pushedSessionChat(_ id: String) -> some View {
        sessionChat(id)
            .id(historySessionTarget?.session == id ? id + ":" + (historySessionTarget?.message ?? "") : id)
            .environment(\.newChatAction, { startNewChat() })
            .onAppear {
                chatAppeared(id, isPushed: true)
                shareLog.info("🔄SESSION stackNav APPEAR id=\(id)")
                HangDetector.mark("chat appear")
            }
            .onDisappear {
                shareLog.info("🔄SESSION stackNav DISAPPEAR id=\(id)")
                HangDetector.mark("chat disappear")
            }
    }

    private func settingsPage(_ target: SettingsDeepLinkTarget) -> some View {
        SettingsSheet(
            showTerminal: $showTerminal, browserPool: browserPool,
            navPath: $navigationPath, destination: target
        ) {
            additionalSettingsRows
        }
    }

    @ViewBuilder
    private func homeNavDestination(_ route: HomeNavRoute) -> some View {
        switch route {
        case .settings:
            settingsPage(.home)
        case .newBot(let initiallyPrivate):
            BotEditorPage(existingBot: nil, initialIsPrivate: initiallyPrivate)
                .psycheSettingsScope()
                .toolbar(.visible, for: .navigationBar)
        case .newRoom:
            RoomMemberPicker { room in
                navigationPath = NavigationPath([HomeNavRoute.room(room.id)])
            }
        case .room(let roomId):
            BotRoomChatView(roomId: roomId)
        case .roomWorker(let sessionID):
            roomWorkerDestination(sessionID)
        case .historyRoom(let room, let message):
            BotRoomChatView(roomId: room, historyMessageId: message)
                .id(room + ":" + message)
        }
    }

    @ViewBuilder
    private func roomWorkerDestination(_ sessionID: String) -> some View {
        // A cold notification can precede the room roster. Never mount a
        // direct-chat view, even for one frame while the roster is loading.
        if let room = botRoomStore.room(forWorker: sessionID) {
            BotRoomChatView(roomId: room.id)
                .onAppear { SessionBadgeStore.shared.remove(.unread, for: sessionID) }
        } else if botRoomStore.hasBootstrapped {
            Text("Group room was not found.")
                .foregroundStyle(.secondary)
                .toolbar(.visible, for: .navigationBar)
        } else {
            ProgressView().task { await botRoomStore.bootstrapIfNeeded() }
        }
    }

    @ViewBuilder
    private func sessionChat(_ id: String) -> some View {
        if let remote = Self.remoteSessionRoute(id) {
            AIChatView(sessionId: remote.sessionId, remoteDeviceId: remote.deviceId)
        } else {
            // The host's .id remains the draft route after persistence, so
            // the existing StateObject stays mounted. Pass the real ID so a
            // later appearance can recover the same VM from the cache.
            AIChatView(sessionId: persistedSessionId(for: id),
                       draftId: Self.isNewSessionId(id) ? id : nil,
                       historyMessageId: historySessionTarget?.session == id ? historySessionTarget?.message : nil)
        }
    }
}
