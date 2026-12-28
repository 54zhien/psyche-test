import ActivityKit
import AVFoundation
import BackgroundTasks
import Combine
import CoreLocation
import Foundation
import SwiftUI
import UserNotifications
import os.log

private let logger = AppLogger(category: "BackgroundKeepAlive")

@MainActor
extension BackgroundKeepAliveManager {
    // MARK: - Live Activity Updates

    /// Pending and rejected requests have no system UI. Only an accepted,
    /// running task takes over the Island and Lock Screen from the Bot.
    var presentsBotActivity: Bool { liveActivityEnabled && !continuedTaskRunning }

    // The enhanced switch owns execution time (location/audio), not the
    // user's Lock Screen card. Reconcile synchronously on first dispatch:
    // Activity.request cannot create a standard activity after suspension.
    func reconcileLiveActivity(source: String, cancelled: Bool = false) {
        guard AgentLiveActivityManager.isLiveActivitySupported else { return }
        guard presentsBotActivity, AgentLiveActivityManager.systemActivitiesEnabled else {
            trackingLiveSessions = false
            stopUpdateTimer()
            AgentLiveActivityManager.shared.endActivity()
            return
        }
        guard !SessionActivityTracker.shared.liveActivitySessions.isEmpty else {
            let wasTracking = trackingLiveSessions
            trackingLiveSessions = false
            stopUpdateTimer()
            guard wasTracking else {
                if AgentLiveActivityManager.isAudioActive() {
                    audioPlaybackStateChanged(source: source)
                }
                return
            }
            // Give the owning VM its completion summary first. A new turn or
            // the next room speaker may have arrived before this runs.
            Task { @MainActor in
                await Task.yield()
                guard self.presentsBotActivity, !self.trackingLiveSessions,
                      SessionActivityTracker.shared.liveActivitySessions.isEmpty else { return }
                if cancelled {
                    AgentLiveActivityManager.shared.endActivity()
                } else {
                    await AgentLiveActivityManager.shared.finishActivity()
                }
            }
            return
        }
        trackingLiveSessions = true
        updateLiveActivityIfNeeded(source: source)
        if updateTimer == nil && audioUpdateTimer == nil { startUpdateTimer() }
    }

    /// Audio-only sessions still have their own start and end events.
    func audioPlaybackStateChanged(source: String) {
        let v = VoiceOutputState.shared
        logger.info("[LiveActivity][audio] BKA forward src=\(source) reading=\(v.isReadingAloud) paused=\(v.speechPaused) isActive=\(self.isActive)")
        AgentLiveActivityManager.shared.audioStateChanged(source: source)
    }

    func updateLiveActivityIfNeeded(source: String = "?") {
        guard presentsBotActivity, trackingLiveSessions else { return }
        let sessions = SessionActivityTracker.shared.liveActivitySessions
        guard !sessions.isEmpty else { return }
        let count = sessions.count
        let idList = sessions.map { $0.prefix(8) }.joined(separator: ",")
        let appState: String = {
            switch UIApplication.shared.applicationState {
            case .active: return "fg"
            case .inactive: return "inactive"
            case .background: return "bg"
            @unknown default: return "?"
            }
        }()
        let silentAudio = silentAudioIsPlaying
        let bgRemaining = UIApplication.shared.backgroundTimeRemaining
        let remainStr = bgRemaining > 99999 ? "unlimited" : String(format: "%.0fs", bgRemaining)
        logger.info("[LiveActivity][update] src=\(source) sessions=\(count) ids=[\(idList)] appState=\(appState) silentAudio=\(silentAudio) bgRemaining=\(remainStr)")
        AgentLiveActivityManager.shared.updateActivity(sessions: buildSessionSnapshots())
    }

    /// [T-ios-live-activity-audio-toggle] Public accessor so the Live Activity
    /// manager's audio-only start/update path can rebuild the current session
    /// snapshots (empty when only audio is active).
    func buildLiveSessionSnapshots() -> [LiveSessionSnapshot] {
        buildSessionSnapshots()
    }

    func buildSessionSnapshots() -> [LiveSessionSnapshot] {
        guard #available(iOS 16.2, *) else { return [] }
        let tracker = SessionActivityTracker.shared
        // Keep the most recently working Bot at the front. A newly started
        // turn has no tool events yet and still takes precedence immediately.
        func owner(_ sid: String) -> String? {
            tracker.liveBotID(sid) ?? BotStore.shared.bots.first { $0.activeSessionId == sid }?.id
        }
        let runningIDs = tracker.liveRunningSessions
        let running = runningIDs.sorted { lhs, rhs in
            let left = max(tracker.liveTaskStart(lhs) ?? .distantPast,
                           tracker.sessionToolInfo[lhs]?.lastActivity ?? .distantPast)
            let right = max(tracker.liveTaskStart(rhs) ?? .distantPast,
                            tracker.sessionToolInfo[rhs]?.lastActivity ?? .distantPast)
            return left == right ? lhs < rhs : left > right
        }.map { sid in
            let info = tracker.sessionToolInfo[sid]
            let title = info?.title ?? tracker.knownTitles[sid] ?? ""
            let identity = ChatNoticeIdentity(sessionID: sid, botID: owner(sid), fallback: title)
            let vm = ViewModelCache.shared.get(for: sid)
            let hidden = identity.isPrivate || vm?.currentTurnIsPeerAssignment == true
            let start = tracker.liveTaskStart(sid)
            let current = (info?.lastActivity ?? .distantPast) >= (start ?? .distantPast)
            let toolName = current ? (info?.toolName ?? "") : ""
            let toolStatus = current ? (info?.toolStatus ?? "") : ""
            let icon = AgentLiveActivityManager.sfSymbol(forTool: toolName)
            let displayName = AgentLiveActivityManager.displayName(forTool: toolName)
            let statusText: String
            if toolName == "text" && (toolStatus == "streaming" || toolStatus.isEmpty) {
                statusText = AppLocalized("Responding")
            } else if toolName.isEmpty {
                statusText = AppLocalized("Working...")
            } else if toolStatus.isEmpty || RawMessage.isInternalBridgeText(toolStatus) {
                statusText = displayName
            } else {
                statusText = "\(displayName) · \(toolStatus)"
            }
            // For groups show the public question while the Bot drafts privately.
            // For direct chats take only a visible assistant text block, never tool
            // arguments or the model's private reasoning.
            var detail = ""
            if !hidden, !liveActivityPrivacyMode {
                if let topic = tracker.liveRoomSubject(sid), !topic.isEmpty {
                    detail = "「\(topic)」"
                } else if identity.room == nil, current, toolName == "text",
                          let answer = vm?.currentTurnAssistantMessage(), !answer.isInternalBridge,
                          let block = answer.blocks.last(where: { $0.kind == .text && !$0.content.isEmpty }),
                          !RawMessage.isInternalBridgeText(block.content) {
                    detail = MarkdownStripper.plainText(String(block.content.prefix(384)))
                }
            }
            return LiveSessionSnapshot(
                sessionId: sid,
                title: identity.title,
                toolIcon: icon,
                toolStatus: statusText,
                loopIteration: current ? (info?.loopIteration ?? 0) : 0,
                lastMessage: detail,
                startedAt: start,
                botID: identity.bot?.id ?? owner(sid),
                isRedacted: hidden ? true : nil
            )
        }
        // [T-live-activity-scheduled] Plus a card per conversation waiting for
        // its next scheduled run, built from the chat pill's own data.
        let waiting = ScheduledBannerModel.liveActivityWaitCards(
            for: tracker.scheduledSessions.subtracting(runningIDs).sorted(),
            titles: tracker.knownTitles
        ).map { snapshot in
            var waiting = snapshot
            let identity = ChatNoticeIdentity(sessionID: snapshot.sessionId, botID: owner(snapshot.sessionId),
                                              fallback: snapshot.title)
            waiting.title = identity.title
            waiting.botID = identity.bot?.id ?? owner(snapshot.sessionId)
            if identity.isPrivate { waiting.isRedacted = true }
            return waiting
        }
        return running + waiting
    }

    /// How often the Live Activity is refreshed by the
    /// foreground / background-audio timers (and, when a continued-processing
    /// task holds the app, in the background too). 5s, down from 10s: it
    /// matches the location tick and AgentLiveActivityManager's background
    /// rate limit (5s), so the card's status keeps up with tool changes.
    var updateInterval: TimeInterval {
        return 5.0
    }

    /// Foreground RunLoop timer — works while app is active.
    func startUpdateTimer() {
        stopUpdateTimer()
        let interval = updateInterval
        logger.info("[BackgroundKeepAlive] Starting update timer (interval=\(interval)s)")
        updateTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateLiveActivityIfNeeded(source: "fgTimer")
            }
        }
        RunLoop.current.add(updateTimer!, forMode: .common)
    }

    func stopUpdateTimer() {
        updateTimer?.invalidate()
        updateTimer = nil
    }

    // MARK: - Background Audio Update Timer

    func startAudioUpdateTimer() {
        stopAudioUpdateTimer()
        stopUpdateTimer()
        let interval = updateInterval
        logger.info("[BackgroundKeepAlive] Starting audio update timer (interval=\(interval)s) — fgTimer suspended")
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                // [T-bka-audio-dead-watchdog] First: is the audio that keeps
                // this timer (and the process) alive still playing?
                self?.reviveSilentAudioIfDead(source: "watchdog")
                self?.updateLiveActivityIfNeeded(source: "bgAudioTimer")
            }
        }
        timer.resume()
        audioUpdateTimer = timer
    }

    func stopAudioUpdateTimer() {
        guard audioUpdateTimer != nil else { return }
        audioUpdateTimer?.cancel()
        audioUpdateTimer = nil
        if presentsBotActivity, trackingLiveSessions {
            startUpdateTimer()
            logger.info("[BackgroundKeepAlive] audioUpdateTimer stopped — fgTimer resumed")
        }
    }
}
