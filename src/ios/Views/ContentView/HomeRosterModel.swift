import Combine
import SwiftUI
import UIKit

/// The cache may acquire a live motion object while a bot's status stays
/// unchanged. Rebind the local phase observation in that case as well.
struct HomeBotPresence: Equatable {
    let status: HomeFilterKind
    let work: BotWorkMotion

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.status == rhs.status && lhs.work === rhs.work
    }
}

struct HomeBotRowSnapshot: Equatable {
    let presence: HomeBotPresence
    var roomPhase: BloubActivity?
    var unread: Bool
    var message: HomeDirectMessage
}

struct HomeRoomRowSnapshot: Equatable {
    let status: HomeFilterKind
    let speakerID: String?
    var speakerPhase: BloubActivity?
    let members: [BotProfile]
    let portraits: [String: HomeBotPresence]
    let lastPreview: String?
}

/// These objects belong to the roster, keyed by ID. Publishing a row never
/// publishes the roster. Stars and regular rows share the same object.
@MainActor
final class HomeRowState<Value: Equatable>: ObservableObject {
    @Published private(set) var value: Value

    init(_ value: Value) { self.value = value }

    func update(_ next: Value) {
        if value != next { value = next }
    }
}

struct HomeRowContent<Value: Equatable, Content: View>: View {
    @ObservedObject var state: HomeRowState<Value>
    @ViewBuilder let content: (Value) -> Content

    var body: some View { content(state.value) }
}

@MainActor
final class HomeRosterModel: ObservableObject {
    @Published private(set) var roster = HomeRoster(bots: [], rooms: [], snapshot: HomeStatusSnapshot(),
                                                    filter: nil, search: nil, timestamp: { $0.updatedAt })
    @Published private(set) var ready = false
    @Published private(set) var persistenceError: String?
    @Published private(set) var query = ""
    @Published private(set) var filter: HomeFilterKind?
    private(set) var bots: [String: HomeRowState<HomeBotRowSnapshot>] = [:]
    private(set) var rooms: [String: HomeRowState<HomeRoomRowSnapshot>] = [:]

    private let controls: HomeListControls
    private var sessions: HomeSessionIndex
    private var snapshot = HomeStatusSnapshot()
    private var activityRefresh: HomeActivityRefresh?
    private var tracker = HomeTrackerSignals()
    private var asks = Set<String>()
    private var approvals = Set<String>()
    private var protectedIDs = Set<String>()
    private var routineBots = Set<String>()
    private var routineRooms = Set<String>()
    private var failures = Set<String>()
    private var rounds = Set<String>()
    private var speakers: [String: String] = [:]
    private var phases: [String: BloubActivity] = [:]
    private var profiles: [BotProfile] = []
    private var groups: [BotRoom] = []

    private enum Source: CaseIterable {
        case stores, controls, sessions, tracker, asks, approvals, orchestrator, locks, previews, badges, status
    }
    private var pending = Set<Source>()
    private var subscriptions = Set<AnyCancellable>()

    init(controls: HomeListControls, sessions: HomeSessionIndex) {
        self.controls = controls
        self.sessions = sessions
        refreshAll()
    }

    func start(sessions: HomeSessionIndex) {
        guard subscriptions.isEmpty else { return }
        self.sessions = sessions
        watch(BotStore.shared.objectWillChange, .stores)
        watch(BotRoomStore.shared.objectWillChange, .stores)
        watch(controls.objectWillChange, .controls)
        watch(SessionActivityTracker.shared.objectWillChange, .tracker)
        watch(UserAskCenter.shared.objectWillChange, .asks)
        watch(BotApprovalCenter.shared.objectWillChange, .approvals)
        watch(BotRoomOrchestrator.shared.objectWillChange, .orchestrator)
        // Includes global lock settings changed through AppStorage.
        watch(SessionLockStore.shared.objectWillChange, .locks)
        watch(BotStore.shared.homePreviews.objectWillChange, .previews)
        watch(SessionBadgeStore.shared.objectWillChange, .badges)
        activityRefresh = HomeActivityRefresh(foreground: UIApplication.willEnterForegroundNotification) { [weak self] in
            self?.schedule(.status)
        }
        refreshAll()
    }

    func stop() {
        activityRefresh = nil
        subscriptions.removeAll()
        pending.removeAll()
    }

    func updateSessions(_ index: HomeSessionIndex) {
        guard sessions !== index else { return }
        if sessions.sessionIDsByBot != index.sessionIDsByBot { schedule(.status) }
        sessions = index
        schedule(.sessions)
    }

    func updateRoutines(bots: Set<String>, rooms: Set<String>) {
        guard bots != routineBots || rooms != routineRooms else { return }
        routineBots = bots
        routineRooms = rooms
        schedule(.status)
    }

    func updateFailures(_ ids: Set<String>) {
        guard failures != ids else { return }
        failures = ids
        schedule(.status)
    }

    private func watch(_ publisher: ObservableObjectPublisher, _ source: Source) {
        publisher.sink { [weak self] in self?.schedule(source) }.store(in: &subscriptions)
    }

    // objectWillChange precedes the write. Read once after the synchronous
    // batch, including the tracker's live owner and the room store's previews.
    private func schedule(_ source: Source) {
        guard !subscriptions.isEmpty else { return }
        let scheduled = !pending.isEmpty
        pending.insert(source)
        guard !scheduled else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.pending.isEmpty else { return }
            let sources = self.pending
            self.pending.removeAll()
            self.refresh(sources)
        }
    }

    private func refreshAll() {
        refresh(Set(Source.allCases))
    }

    private func refresh(_ sources: Set<Source>) {
        let store = BotStore.shared
        let roomStore = BotRoomStore.shared
        let orchestrator = BotRoomOrchestrator.shared
        var rebuild = false
        var statusChanged = sources.contains(.status) || Date().timeIntervalSince1970 >= snapshot.nextActivityChange
        var updateBots = sources.contains(.previews) || sources.contains(.badges) || sources.contains(.sessions)

        if sources.contains(.controls), query != controls.query || filter != controls.filter {
            query = controls.query
            filter = controls.filter
            rebuild = true
        }
        if sources.contains(.stores) {
            let bootstrapped = store.hasBootstrapped && roomStore.hasBootstrapped
            if ready != bootstrapped { ready = bootstrapped }
            if persistenceError != store.lastPersistenceError { persistenceError = store.lastPersistenceError }
        }
        if sources.contains(.stores), profiles != store.bots || groups != roomStore.rooms {
            profiles = store.bots
            groups = roomStore.rooms
            let botIDs = Set(profiles.map(\.id))
            let roomIDs = Set(groups.map(\.id))
            bots = bots.filter { botIDs.contains($0.key) }
            rooms = rooms.filter { roomIDs.contains($0.key) }
            rebuild = true
            statusChanged = true
        }
        if sources.contains(.tracker) {
            let activity = SessionActivityTracker.shared
            let current = HomeTrackerSignals.capture(
                active: activity.activeSessions, delegating: activity.delegatingSessions,
                scheduled: activity.scheduledSessions, failed: activity.failedSessions,
                owner: activity.liveBotID, toolName: { activity.sessionToolInfo[$0]?.toolName }
            )
            if tracker != current {
                tracker = current
                statusChanged = true
            }
        }
        if sources.contains(.asks) {
            let current = Set(UserAskCenter.shared.asks.values.compactMap { $0.state == .pending ? $0.sessionId : nil })
            if current != asks {
                asks = current
                statusChanged = true
            }
        }
        if sources.contains(.approvals) {
            let current = Set(BotApprovalCenter.shared.pending.map(\.botId).filter { !$0.isEmpty })
            if current != approvals {
                approvals = current
                statusChanged = true
            }
        }
        if sources.contains(.orchestrator) {
            if rounds != orchestrator.activeRoundRoomIds || speakers != orchestrator.activeSpeakerByRoom {
                rounds = orchestrator.activeRoundRoomIds
                speakers = orchestrator.activeSpeakerByRoom
                statusChanged = true
            }
            if phases != orchestrator.speakerPhaseByRoom {
                if !statusChanged { updateSpeakerPhases(orchestrator) }
                phases = orchestrator.speakerPhaseByRoom
            }
        }
        if sources.contains(.locks), protectedIDs != SessionLockStore.shared.protectedSessionIds {
            protectedIDs = SessionLockStore.shared.protectedSessionIds
            updateBots = true
        }

        if statusChanged {
            snapshot = tracker.snapshot(bots: profiles, rooms: groups, sessionIDsByBot: sessions.sessionIDsByBot,
                                        routineBotIDs: routineBots, routineRoomIDs: routineRooms,
                                        persistedFailures: failures, pendingAsks: asks, pendingApprovals: approvals,
                                        activeRounds: rounds, speakers: speakers)
            activityRefresh?.schedule(at: snapshot.nextActivityChange)
        }

        let searching = !query.isEmpty
        if statusChanged || updateBots {
            let changes = updateBotRows(statusChanged: statusChanged, badgesChanged: sources.contains(.badges))
            rebuild = rebuild || changes.membership
            if !rebuild, changes.timestamps {
                rebuild = !roster.isOrdered(searching: searching, timestamp: timestamp)
            }
        }
        if statusChanged || sources.contains(.stores) {
            let membershipChanged = updateRoomRows()
            rebuild = rebuild || membershipChanged
        }

        if rebuild {
            let next = HomeRoster(bots: profiles, rooms: groups, snapshot: snapshot, filter: filter,
                                  search: searching ? query : nil, timestamp: timestamp)
            if next != roster { roster = next }
        }
    }

    // A projection exists for every profile before the roster is sorted.
    private func timestamp(_ bot: BotProfile) -> Date {
        bots[bot.id]?.value.message.timestamp ?? bot.updatedAt
    }

    private func updateBotRows(statusChanged: Bool, badgesChanged: Bool) -> (membership: Bool, timestamps: Bool) {
        let previews = BotStore.shared.homePreviews.entries
        var membership = false
        var timestamps = false
        for bot in profiles {
            let activeDate = bot.activeSessionId.flatMap { sessions.byID[$0]?.updatedAt }
            let message = HomeDirectMessage(bot: bot, activeDate: activeDate, preview: previews[bot.id],
                                            protected: protectedIDs)
            let row = bots[bot.id]
            let old = row?.value
            func unread() -> Bool {
                bot.activeSessionId.map { SessionBadgeStore.shared.hasUnread(for: $0) } ?? false
            }
            if let old, old.message.timestamp != message.timestamp { timestamps = true }
            if !statusChanged, let row, var next = old {
                next.message = message
                if badgesChanged { next.unread = unread() }
                row.update(next)
                continue
            }
            let presence = HomeBotPresence(status: snapshot.status(for: bot), work: BotWorkMotion.home(for: bot))
            let next = HomeBotRowSnapshot(
                presence: presence,
                roomPhase: BotRoomOrchestrator.shared.portraitMotion(botID: bot.id, roomID: nil),
                unread: unread(), message: message
            )
            if let row, let old {
                if HomeRoster.membershipChanged(from: old.presence.status, to: presence.status, filter: filter,
                                                searching: !query.isEmpty, starred: HomeRoster.isStarred(bot)) {
                    membership = true
                }
                row.update(next)
            } else {
                bots[bot.id] = HomeRowState(next)
            }
        }
        return (membership, timestamps)
    }

    private func updateRoomRows() -> Bool {
        var membership = false
        for room in groups {
            let members = room.memberBotIds.compactMap { BotStore.shared.bot(id: $0) }
            var portraits: [String: HomeBotPresence] = [:]
            for member in members.prefix(3) { portraits[member.id] = bots[member.id]?.value.presence }
            let next = HomeRoomRowSnapshot(status: snapshot.status(for: room), speakerID: speakers[room.id],
                                           speakerPhase: phases[room.id], members: members, portraits: portraits,
                                           lastPreview: BotRoomStore.shared.lastMessagePreviews[room.id])
            if let row = rooms[room.id] {
                if HomeRoster.membershipChanged(from: row.value.status, to: next.status, filter: filter,
                                                searching: !query.isEmpty, starred: room.isPinned) {
                    membership = true
                }
                row.update(next)
            } else {
                rooms[room.id] = HomeRowState(next)
            }
        }
        return membership
    }

    // A streaming speaker can emit the same phase for every text delta.
    // A real phase change only affects this room and its speaker's direct row.
    private func updateSpeakerPhases(_ orchestrator: BotRoomOrchestrator) {
        for (roomID, botID) in speakers where phases[roomID] != orchestrator.speakerPhaseByRoom[roomID] {
            if let row = rooms[roomID] {
                var next = row.value
                next.speakerPhase = orchestrator.speakerPhaseByRoom[roomID]
                row.update(next)
            }
            if let row = bots[botID] {
                var next = row.value
                next.roomPhase = orchestrator.portraitMotion(botID: botID, roomID: nil)
                row.update(next)
            }
        }
    }
}
