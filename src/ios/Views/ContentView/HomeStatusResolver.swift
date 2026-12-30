//  Resolves which Home status capsule (Working / Needs Reply / Idle /
//  Failed / Scheduled) each Bot and room belongs to. Keep transient tool
//  captions, iteration counts and speaker animations out of this calculation.

import Foundation

struct HomeStatusSnapshot {
    /// Room activity entries older than this are ignored so a turn that died
    /// with the app cannot pin a Bot or room to a busy state forever.
    /// Matches the activity cutoff used by the avatar activity projection.
    static let defaultActivityFreshness: TimeInterval = 180

    private let activeSessionIds: Set<String>
    private let delegatingSessionIds: Set<String>
    private let scheduledSessionIds: Set<String>
    private let failedSessionIds: Set<String>
    private let routineRoomIDs: Set<String>
    private let routineBotIDs: Set<String>
    private let userAskSessionIds: Set<String>
    private let pendingApprovalBotIds: Set<String>
    private let activeRoundRoomIds: Set<String>
    private let activeSpeakerBotIds: Set<String>
    private let activeSpeakerByRoom: [String: String]
    private let botSessionIds: [String: Set<String>]
    private let latestRoomActivityByBotId: [String: BotRoomActivityEntry]
    private let activityFreshness: TimeInterval
    private let now: TimeInterval
    let nextActivityChange: TimeInterval

    init(
        activeSessionIds: Set<String> = [],
        delegatingSessionIds: Set<String> = [],
        scheduledSessionIds: Set<String> = [],
        failedSessionIds: Set<String> = [],
        routineBotIDs: Set<String> = [],
        routineRoomIDs: Set<String> = [],
        userAskSessionIds: Set<String> = [],
        pendingApprovalBotIds: Set<String> = [],
        activeRoundRoomIds: Set<String> = [],
        activeSpeakerByRoom: [String: String] = [:],
        rooms: [BotRoom] = [],
        sessionIDsByBot: [String: Set<String>] = [:],
        bots: [BotProfile] = [],
        activityFreshness: TimeInterval = HomeStatusSnapshot.defaultActivityFreshness,
        now: Date = Date()
    ) {
        self.activeSessionIds = activeSessionIds
        self.delegatingSessionIds = delegatingSessionIds
        self.scheduledSessionIds = scheduledSessionIds
        self.userAskSessionIds = userAskSessionIds
        self.routineRoomIDs = routineRoomIDs
        self.routineBotIDs = routineBotIDs
        self.failedSessionIds = failedSessionIds
        self.pendingApprovalBotIds = pendingApprovalBotIds
        self.activeRoundRoomIds = activeRoundRoomIds
        self.activeSpeakerByRoom = activeSpeakerByRoom
        self.activeSpeakerBotIds = Set(activeSpeakerByRoom.values)
        self.activityFreshness = activityFreshness
        self.now = now.timeIntervalSince1970

        // A newly opened Bot may become active before its session is
        // persisted. Overlay those IDs without copying the common case.
        var sessionMap = sessionIDsByBot
        for bot in bots {
            if let sessionId = bot.activeSessionId, !sessionId.isEmpty,
               sessionMap[bot.id]?.contains(sessionId) != true {
                sessionMap[bot.id, default: []].insert(sessionId)
            }
        }
        self.botSessionIds = sessionMap

        // Only the latest activity for a room or bot participates in status.
        // Superseded history and idle entries need no timer wakeups.
        let instant = now.timeIntervalSince1970
        var nextChange = TimeInterval.infinity
        func consider(_ entry: BotRoomActivityEntry) {
            guard entry.at > 0, entry.activity != .idle else { return }
            let start = entry.at - 5
            let end = entry.at + activityFreshness
            if start > instant {
                nextChange = min(nextChange, start)
            } else if end >= instant {
                // The freshness window includes the exact end timestamp.
                nextChange = min(nextChange, end.nextUp)
            }
        }

        var latestByBot: [String: BotRoomActivityEntry] = [:]
        for room in rooms {
            var latest: BotRoomActivityEntry?
            for entry in room.activities {
                if entry.at > (latest?.at ?? -.infinity) { latest = entry }
                guard !entry.botId.isEmpty else { continue }
                if let existing = latestByBot[entry.botId], existing.at >= entry.at { continue }
                latestByBot[entry.botId] = entry
            }
            if let latest { consider(latest) }
        }
        for entry in latestByBot.values { consider(entry) }
        self.nextActivityChange = nextChange
        self.latestRoomActivityByBotId = latestByBot
    }

    // MARK: - Classification

    /// Precedence: needsReply → working → failed → scheduled → idle.
    /// A Bot can carry several signals at once; the highest-precedence one
    /// wins so filtering stays deterministic.
    func status(for bot: BotProfile) -> HomeFilterKind {

        let sessionIds = botSessionIds[bot.id] ?? []
        if needsReply(botId: bot.id, sessionIds: sessionIds) { return .needsReply }
        if isWorking(botId: bot.id, sessionIds: sessionIds) { return .working }
        if !sessionIds.isDisjoint(with: failedSessionIds) || isFresh(latestRoomActivityByBotId[bot.id], matching: .noSignal) { return .failed }
        if routineBotIDs.contains(bot.id) || !sessionIds.isDisjoint(with: scheduledSessionIds) { return .scheduled }
        return .idle
    }

    /// Active rounds/speakers win; otherwise the room's latest fresh activity
    /// decides. An enabled routine is the fallback when no one is speaking.
    func status(for room: BotRoom) -> HomeFilterKind {
        if !userAskSessionIds.isEmpty, room.memberBotIds.contains(where: {
            userAskSessionIds.contains(BotRoom.sessionId(roomId: room.id, botId: $0))
        }) {
            return .needsReply
        }
        if activeRoundRoomIds.contains(room.id) || activeSpeakerByRoom[room.id] != nil {
            return .working
        }
        if !activeSessionIds.isEmpty, room.memberBotIds.contains(where: {
            activeSessionIds.contains(BotRoom.sessionId(roomId: room.id, botId: $0))
        }) {
            return .working
        }
        if room.deliveries.contains(where: \.needsAttention) { return .failed }
        let resting: HomeFilterKind = routineRoomIDs.contains(room.id) ? .scheduled : .idle
        guard let latest = room.activities.max(by: { $0.at < $1.at }), isFresh(latest) else {
            return resting
        }
        switch latest.activity {
        case .working: return .working
        case .waitingOnYou: return .needsReply
        case .noSignal: return .failed
        case .idle: return resting
        }
    }

    func matches(bot: BotProfile, filter: HomeFilterKind?) -> Bool {
        guard let filter else { return true }
        return status(for: bot) == filter
    }

    func matches(room: BotRoom, filter: HomeFilterKind?) -> Bool {
        guard let filter else { return true }
        return status(for: room) == filter
    }

    // MARK: - Signals

    private func needsReply(botId: String, sessionIds: Set<String>) -> Bool {
        pendingApprovalBotIds.contains(botId)
            || !sessionIds.isDisjoint(with: userAskSessionIds)
            || isFresh(latestRoomActivityByBotId[botId], matching: .waitingOnYou)
    }

    private func isWorking(botId: String, sessionIds: Set<String>) -> Bool {
        if !sessionIds.isDisjoint(with: activeSessionIds) { return true }
        if !sessionIds.isDisjoint(with: delegatingSessionIds) { return true }
        if activeSpeakerBotIds.contains(botId) { return true }
        return isFresh(latestRoomActivityByBotId[botId], matching: .working)
    }

    private func isFresh(_ entry: BotRoomActivityEntry?, matching activity: BotRoomActivity) -> Bool {
        guard let entry, entry.activity == activity else { return false }
        return isFresh(entry)
    }

    private func isFresh(_ entry: BotRoomActivityEntry) -> Bool {
        // Entries persisted without a usable timestamp (decoded as 0) are stale.
        guard entry.at > 0 else { return false }
        let age = now - entry.at
        return age >= -5 && age <= activityFreshness
    }
}

/// The tracker also publishes progress text and loop counters. Only a change
/// to these signals can affect a status or the active filter.
struct HomeTrackerSignals: Equatable {
    var active: Set<String> = []
    var delegating: Set<String> = []
    var scheduled: Set<String> = []
    var failed: Set<String> = []
    var liveBots: [String: String] = [:]
    var asking: Set<String> = []

    static func capture(active: Set<String>, delegating: Set<String>, scheduled: Set<String>, failed: Set<String>,
                        owner: (String) -> String?, toolName: (String) -> String?) -> Self {
        var signals = Self(active: active, delegating: delegating, scheduled: scheduled, failed: failed)
        for id in active {
            if let botID = owner(id), !botID.isEmpty { signals.liveBots[id] = botID }
            if let name = toolName(id), isAskTool(name) { signals.asking.insert(id) }
        }
        return signals
    }

    private static func isAskTool(_ raw: String) -> Bool {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (normalized.split(separator: "__").last.map(String.init) ?? normalized) == "user_ask"
    }

    func snapshot(bots: [BotProfile], rooms: [BotRoom], sessionIDsByBot: [String: Set<String>],
                  routineBotIDs: Set<String>, routineRoomIDs: Set<String>, persistedFailures: Set<String>,
                  pendingAsks: Set<String>, pendingApprovals: Set<String>, activeRounds: Set<String>,
                  speakers: [String: String], now: Date = Date()) -> HomeStatusSnapshot {
        // A live turn may precede its first saved message or point at a new segment.
        var sessions = sessionIDsByBot
        for (sessionID, botID) in liveBots where sessions[botID]?.contains(sessionID) != true {
            sessions[botID, default: []].insert(sessionID)
        }
        return HomeStatusSnapshot(
            activeSessionIds: active, delegatingSessionIds: delegating, scheduledSessionIds: scheduled,
            failedSessionIds: failed.union(persistedFailures),
            routineBotIDs: routineBotIDs, routineRoomIDs: routineRoomIDs,
            userAskSessionIds: asking.union(pendingAsks), pendingApprovalBotIds: pendingApprovals,
            activeRoundRoomIds: activeRounds, activeSpeakerByRoom: speakers, rooms: rooms,
            sessionIDsByBot: sessions, bots: bots, now: now
        )
    }
}

/// Owned only while Home is visible. The app can suspend with a pending
/// deadline, so foregrounding also requests a fresh wall-clock snapshot.
@MainActor
final class HomeActivityRefresh {
    private var expiration: Task<Void, Never>?
    private var observer: NSObjectProtocol?
    private let refresh: () -> Void

    init(foreground: Notification.Name, refresh: @escaping () -> Void) {
        self.refresh = refresh
        observer = NotificationCenter.default.addObserver(forName: foreground, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    func schedule(at deadline: TimeInterval) {
        expiration?.cancel()
        expiration = nil
        guard deadline.isFinite else { return }
        expiration = Task { [weak self] in
            let delay = max(0, deadline - Date().timeIntervalSince1970)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    deinit {
        expiration?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}
