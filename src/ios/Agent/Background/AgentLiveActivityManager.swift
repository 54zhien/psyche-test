import ActivityKit
import Foundation
import UIKit
import os.log

private let logger = AppLogger(category: "LiveActivity")

@MainActor
final class AgentLiveActivityManager {
    /// [T-bka-la-before-task] relevanceScore on every content we send. ActivityKit
    /// ranks an app's own Live Activities by it for the Dynamic Island. With the
    /// "Prefer Continued Background Processing" switch on, the system also shows
    /// the continued task's card (app icon, our title); a high score is the one
    /// lever we have for keeping THIS activity in the Island's main slot - if
    /// the system counts that card as ours. Harmless otherwise: we only ever
    /// run one activity. DEBUG override: UserDefaults bka.laRelevanceScore
    /// (debug.bka.setProfile liveActivityRelevance).
    nonisolated static let relevanceScoreKey = "bka.laRelevanceScore"
    nonisolated static var relevanceScore: Double {
        (UserDefaults.standard.object(forKey: relevanceScoreKey) as? Double) ?? 100
    }

    static let shared = AgentLiveActivityManager()
    private init() {}

    private var currentActivity: Any?
    private var startTime: Date?

    /// Read-only view of the current task's
    /// start time, so Privacy Mode notifications can report elapsed duration
    /// ("1 task completed · 2m 15s") without introducing separate time tracking.
    /// nil when no Live Activity run is in flight.
    var taskStartTime: Date? { startTime }
    private var updateCount: Int = 0
    private var lastPushedState: Any?
    private var lastPushDate: Date = .distantPast
    private var pendingState: Any?
    private var pendingPushWorkItem: DispatchWorkItem?
    private var delivery: Task<Void, Never>?

    /// [T-ios-live-activity-soft-finish] True after `finishActivity()` flips the
    /// Live Activity to its completed resting state but leaves it on screen. The
    /// next foreground return ends it (`dismissFinishedActivityOnForeground`).
    /// Cleared by start/end so a fresh task never inherits a stale "finished" flag.
    private var awaitingDismissal = false
    private var finishingID: UUID?

    private static let isActivityKitAvailable: Bool = {
        #if targetEnvironment(macCatalyst)
        return false
        #else
        if ProcessInfo.processInfo.isiOSAppOnMac {
            return false
        }
        guard #available(iOS 16.2, *) else { return false }
        // ActivityKit is WEAK-linked
        // (LC_LOAD_WEAK_DYLIB) and Live Activities came to iPad only with
        // iPadOS 17. `#available(iOS 16.2, *)` passes on iPadOS 16.2, so gated
        // code ran there and the first ActivityKit call / generic-metadata
        // instantiation dereferenced a NULL weak symbol: 1.9 crashed calling
        // a null function pointer (pc=0 via Combine), 1.10 crashed in
        // swift_getTypeByMangledName resolving Activity<AgentActivityAttributes>
        // from _endActivity (user report: iPad8,11 @ iPadOS 16.2, 100% on send).
        //
        // [T-ipad16-liveactivity-restore-crash GH#82] The dlopen probe alone
        // did NOT stop the crash on that iPad (builds 51→54, identical
        // swift_getTypeByMangledName stack, now firing from the foreground
        // session-restore task → cleanupStaleActivities): a framework binary
        // can be present in the dyld shared cache — dlopen returns a handle —
        // on a system where the Activity machinery itself is absent/broken.
        // Two additional gates:
        //  1. iPad requires iPadOS 17+ (Apple's actual Live Activity support
        //     matrix; the feature never worked on iPad 16.x anyway).
        //  2. The ActivityKit.Activity class descriptor symbol must actually
        //     resolve — if it doesn't, instantiating
        //     Activity<AgentActivityAttributes> metadata is what crashes.
        if UIDevice.current.userInterfaceIdiom == .pad {
            guard #available(iOS 17.0, *) else {
                logger.info("[LiveActivity][probe] unavailable: iPad on iPadOS 16.x")
                return false
            }
        }
        guard let handle = dlopen("/System/Library/Frameworks/ActivityKit.framework/ActivityKit", RTLD_LAZY) else {
            logger.info("[LiveActivity][probe] unavailable: dlopen failed")
            return false
        }
        guard dlsym(handle, "$s11ActivityKit0A0CMn") != nil else {
            logger.info("[LiveActivity][probe] unavailable: Activity descriptor symbol missing")
            return false
        }
        return true
        #endif
    }()

    /// Shared "can this device show Live Activities at all" check — the same
    /// hardened runtime probe the manager gates every ActivityKit call on
    /// (macCatalyst/iOS-on-Mac excluded, iPad requires iPadOS 17+, framework
    /// binary loadable AND Activity descriptor symbol present). UI that offers
    /// Live Activity preferences should hide behind this so users can't toggle
    /// a switch that does nothing on their device. [T-ipad16-liveactivity-restore-crash]
    static var isLiveActivitySupported: Bool { isActivityKitAvailable }

    static var systemActivitiesEnabled: Bool {
        guard isActivityKitAvailable, #available(iOS 16.2, *) else { return false }
        return ActivityAuthorizationInfo().areActivitiesEnabled
    }

    static let widgetInstalled: Bool = {
        guard let plugins = Bundle.main.builtInPlugInsURL else { return false }
        let widget = plugins.appendingPathComponent("AgentWidgetExtension.appex", isDirectory: true)
        return FileManager.default.fileExists(atPath: widget.appendingPathComponent("Info.plist").path)
    }()

    func cleanupStaleActivities(source: String = "?") {
        guard Self.isActivityKitAvailable else {
            logger.info("[LiveActivity][cleanup src=\(source)] skipped: ActivityKit unavailable")
            return
        }
        if #available(iOS 16.2, *) {
            _cleanupStaleActivities(source: source)
        }
    }

    /// Audio events, completion callbacks and foreground recovery can all
    /// request an activity independently. They must use the same owner.
    private static var canPresent: Bool {
        BackgroundKeepAliveManager.shared.presentsBotActivity
    }

    func updateActivity(sessions: [LiveSessionSnapshot]) {
        guard Self.isActivityKitAvailable, Self.canPresent else { return }
        if #available(iOS 16.2, *) {
            _updateActivity(sessions: sessions)
        }
    }

    /// Hide currently visible details immediately, including a finished card
    /// that will no longer receive periodic refreshes.
    func privacySettingChanged() {
        guard Self.isActivityKitAvailable, Self.canPresent else { return }
        if #available(iOS 16.2, *),
           let activity = currentActivity as? Activity<AgentActivityAttributes>,
           let state = (pendingState ?? lastPushedState) as? AgentActivityAttributes.ContentState {
            pendingPushWorkItem?.cancel()
            pendingPushWorkItem = nil
            pendingState = nil
            if BackgroundKeepAliveManager.shared.liveActivityPrivacyMode || state.allCompleted {
                pushState(state, activity: activity)
            } else {
                _updateActivity(sessions: BackgroundKeepAliveManager.shared.buildLiveSessionSnapshots(),
                                bypassRateLimit: true)
            }
        }
    }

    func endActivity() {
        guard Self.isActivityKitAvailable, currentActivity != nil else { return }
        if #available(iOS 16.2, *) {
            _endActivity()
        }
    }

    /// Mark a single session as
    /// completed while other sessions are still running. Updates the Live
    /// Activity in place — the completed session shows a checkmark + last
    /// message, while remaining sessions continue refreshing normally.
    func markSessionCompleted(sessionId: String, lastMessage: String) {
        guard Self.isActivityKitAvailable, Self.canPresent else { return }
        if #available(iOS 16.2, *) {
            _markSessionCompleted(sessionId: sessionId, lastMessage: lastMessage)
        }
    }

    /// [T-ios-live-activity-soft-finish] Soft-finish: when the last task ends,
    /// DON'T tear the Live Activity down. Flip it to a "completed" resting state
    /// (checkmark + each session's last message, carousel frozen) and leave it on
    /// the Lock Screen / Dynamic Island. It's dismissed later — when the user taps
    /// it and Psyche comes to the foreground (see `dismissFinishedActivityOnForeground`).
    /// Falls back to a hard end if there's no prior running snapshot to complete.
    func finishActivity(lastMessages: [String: String] = [:]) async {
        guard Self.isActivityKitAvailable else { return }
        // Disabled → no soft-finish card; fall through to a hard end so any
        // activity left over from before the switch was flipped is removed.
        guard Self.canPresent else {
            if #available(iOS 16.2, *) { _endActivity() }
            return
        }
        if #available(iOS 16.2, *) {
            await _finishActivity(lastMessages: lastMessages)
        }
    }

    /// Called when a session is deleted.
    /// Removes the session from the Live Activity so the Dynamic Island / Lock
    /// Screen never keeps showing content from a deleted conversation: if other
    /// sessions are still represented the activity updates in place without the
    /// deleted one; otherwise it ends immediately (dismissalPolicy .immediate).
    func handleSessionDeleted(_ sessionId: String) {
        guard Self.isActivityKitAvailable else { return }
        if #available(iOS 16.2, *) {
            _handleSessionDeleted(sessionId)
        }
    }

    /// Called on foreground return. If a soft-finished ("completed") activity is
    /// lingering, end it now that the user is back in the app.
    func dismissFinishedActivityOnForeground() {
        guard Self.isActivityKitAvailable else { return }
        if #available(iOS 16.2, *) {
            let completedState = (lastPushedState as? AgentActivityAttributes.ContentState)?.allCompleted == true
            guard awaitingDismissal || completedState else { return }
            if !SessionActivityTracker.shared.liveActivitySessions.isEmpty {
                // Reuse the current activity when a turn started during the foreground transition.
                BackgroundKeepAliveManager.shared.reconcileLiveActivity(source: "foregroundResume")
                return
            }
            logger.info("[LiveActivity][finish] foreground return — dismissing completed activity (awaitingDismissal=\(awaitingDismissal) completedState=\(completedState))")
            _endActivity()
        }
    }

    // MARK: - Audio state (T-ios-live-activity-audio-toggle)

    /// Current audio state read from the app's global player. Nil-safe snapshot so
    /// every ContentState we build can carry the audio fields, and so start /
    /// keep-alive / cleanup decisions can treat "audio loaded" as a reason to keep
    /// the Live Activity alive even with zero Agent sessions.
    struct AudioState {
        var isPlaying: Bool
        var isLoaded: Bool
        var title: String
    }

    static func currentAudioState() -> AudioState {
        // [T-ios-live-activity-audio-toggle] Data source is the read-aloud (TTS)
        // engine, NOT the chat audio-attachment player. `VoiceOutputState.shared`
        // mirrors both TTS engines (System AVSpeechSynthesizer + cloud
        // VoiceOutputPlayer): isReadingAloud == a reply is being read (loaded /
        // capsule visible), speechPaused == currently paused. GlobalAudioPlayer's
        // isPlaying/isLoaded never change during read-aloud, which is why the
        // toggle previously never appeared (root-cause fix for b0f3f884).
        let v = VoiceOutputState.shared
        return AudioState(isPlaying: !v.speechPaused, isLoaded: v.isReadingAloud, title: "")
    }

    /// True when a reply is being read aloud (playing or paused) — the condition,
    /// alongside active sessions, that should keep a Live Activity on screen.
    static func isAudioActive() -> Bool {
        VoiceOutputState.shared.isReadingAloud
    }

    /// [T-ios-live-activity-audio-toggle] Drive a Live Activity update purely from
    /// an audio-state change. Starts an audio-only activity if none exists (and
    /// there are no Agent sessions), or updates the existing one in place so the
    /// play/pause icon flips promptly. Ends the activity if audio just went away
    /// and no Agent sessions remain.
    /// [T-live-activity-audio-toggle-latency] The `source` that marks a push as
    /// user-initiated (a tap on the Live Activity's audio button) and therefore
    /// exempt from the push throttle. Kept as one shared constant so the producer
    /// (VoiceOutputState.handleLiveActivityToggle) and this consumer cannot drift
    /// apart into a silently-ineffective bypass. Every OTHER source — notably the
    /// TTS engine's own `voiceOut(...)` state changes — stays throttled.
    static let userAudioToggleSource = "liveActivityToggle"

    func audioStateChanged(source: String) {
        guard Self.isActivityKitAvailable, Self.canPresent else { return }
        if #available(iOS 16.2, *) {
            _audioStateChanged(source: source)
        }
    }

    @available(iOS 16.2, *)
    private func _audioStateChanged(source: String) {
        // Only the user's own tap skips the throttle; engine-driven audio state
        // changes keep the original damping.
        let bypassRateLimit = (source == Self.userAudioToggleSource)
        let audio = Self.currentAudioState()
        let sessions = SessionActivityTracker.shared.liveActivitySessions
        logger.info("[LiveActivity][audio] src=\(source) isPlaying=\(audio.isPlaying) isLoaded=\(audio.isLoaded) sessions=\(sessions.count) hasActivity=\(self.currentActivity != nil)")

        // Narration can outlive the last task. Preserve its completion
        // time, checklist and portrait as the audio controls change.
        if awaitingDismissal, sessions.isEmpty,
           let activity = currentActivity as? Activity<AgentActivityAttributes>,
           let previous = lastPushedState as? AgentActivityAttributes.ContentState,
           previous.allCompleted {
            let next = withAudioState(previous)
            if previous != next { pushState(next, activity: activity) }
            return
        }

        // Audio gone AND no sessions → let the standard end path run (unless a
        // soft-finished/awaiting-dismissal activity is deliberately lingering).
        if !audio.isLoaded && sessions.isEmpty {
            if currentActivity != nil && !awaitingDismissal {
                logger.info("[LiveActivity][audio] audio stopped + no sessions — ending activity")
                _endActivity()
            }
            return
        }

        // Audio present (or sessions present). If nothing is on screen yet, start
        // an activity; otherwise update the existing one in place. This is the
        // audio-only start path that the session-count guards would otherwise block.
        if currentActivity == nil {
            _startActivity(sessions: BackgroundKeepAliveManager.shared.buildLiveSessionSnapshots())
        } else {
            // [T-live-activity-audio-toggle-latency] This is the audio path — it
            // is reached by the user tapping pause/resume on the Live Activity
            // (AudioTogglePlaybackIntent → Darwin notification →
            // VoiceOutputState.handleLiveActivityToggle → BackgroundKeepAliveManager
            // .audioPlaybackStateChanged → here). Bypass the push throttle so the
            // speaker glyph flips immediately instead of lagging up to 5s.
            _updateActivity(
                sessions: BackgroundKeepAliveManager.shared.buildLiveSessionSnapshots(),
                bypassRateLimit: bypassRateLimit
            )
        }
    }

    static func currentSoulName() -> String {
        let name = SoulStore.cachedMetadata.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Psyche" : name
    }

    /// SF Symbol for the most-recently-invoked tool across all active sessions,
    /// for the Dynamic Island minimal icon's "latest tool" frame. Empty when no
    /// active session has a tool yet.
    static func latestToolIcon() -> String {
        guard let toolName = SessionActivityTracker.shared.latestToolName() else { return "" }
        return sfSymbol(forTool: toolName)
    }

    // MARK: - Tool icon mapping

    static func sfSymbol(forTool toolName: String) -> String {
        switch toolName {
        case "browser", "browser_use":          return "globe"
        case "shell", "shell_execute":          return "terminal"
        case "file_read":                       return "doc.text"
        case "file_write":                      return "doc.text.fill"
        case "file_edit":                       return "pencil.line"
        case "read_image":                      return "photo"
        case "memory":                          return "brain.head.profile"
        case "text":                            return "bubble.left"
        case "thinking":                        return "lightbulb.max"
        case "code_interpret":                  return "chevron.left.forwardslash.chevron.right"
        default:                                return "ellipsis.circle"
        }
    }

    static func displayName(forTool toolName: String) -> String {
        switch toolName {
        case "browser", "browser_use":          return AppLocalized("Browser")
        case "shell", "shell_execute":          return AppLocalized("Shell")
        case "file_read":                       return AppLocalized("Read File")
        case "file_write":                      return AppLocalized("Write File")
        case "file_edit":                       return AppLocalized("Edit File")
        case "read_image":                      return AppLocalized("Read Image")
        case "memory":                          return AppLocalized("Memory")
        case "text":                            return AppLocalized("Responding")
        case "thinking":                        return AppLocalized("Thinking")
        case "code_interpret":                  return AppLocalized("Code")
        default:                                return AppLocalized("Working…")
        }
    }

    // MARK: - @available implementations

    @available(iOS 16.2, *)
    private func _cleanupStaleActivities(source: String = "?") {
        let enabled = ActivityAuthorizationInfo().areActivitiesEnabled
        let currentId = (currentActivity as? Activity<AgentActivityAttributes>)?.id ?? "nil"
        let stale = Activity<AgentActivityAttributes>.activities
        let staleIds = stale.map { $0.id }.joined(separator: ",")
        logger.info("[LiveActivity][cleanup src=\(source)] enabled=\(enabled) currentActivity.id=\(currentId) systemActivities.count=\(stale.count) systemIds=[\(staleIds)]")

        // Reuse an owned card on foreground return. Ending it before the next
        // request creates a gap if the phone is locked again during the await.
        if currentActivity != nil { return }
        guard !stale.isEmpty else {
            logger.info("[LiveActivity][cleanup src=\(source)] nothing to clean: systemActivities is empty")
            return
        }
        logger.info("[LiveActivity][cleanup src=\(source)] ending \(stale.count) stale activity(ies) from previous session")
        let finalState = AgentActivityAttributes.ContentState(
            activeSessionCount: 0,
            sessions: [],
            carouselIndex: 0,
            soulName: ""
        )
        let finalContent = ActivityContent(state: finalState, staleDate: nil, relevanceScore: Self.relevanceScore)
        for activity in stale {
            let id = activity.id
            Task {
                await activity.end(finalContent, dismissalPolicy: .immediate)
                await MainActor.run {
                    logger.info("[LiveActivity][cleanup src=\(source)] ended stale id=\(id)")
                }
            }
        }
    }

    @available(iOS 16.2, *)
    private func _startActivity(sessions: [LiveSessionSnapshot]) {
        guard Self.canPresent, UIApplication.shared.applicationState != .background,
              !sessions.isEmpty || Self.isAudioActive() else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            logger.info("[LiveActivity][start] skipped: Activities not enabled in Settings")
            return
        }
        // A fresh task supersedes any lingering completed activity.
        if awaitingDismissal { completedSessionSnapshots.removeAll() }
        awaitingDismissal = false
        finishingID = nil

        let currentId = (currentActivity as? Activity<AgentActivityAttributes>)?.id ?? "nil"
        let stale = Activity<AgentActivityAttributes>.activities
        let staleIds = stale.map { $0.id }.joined(separator: ",")
        logger.info("[LiveActivity][start] pre: currentActivity.id=\(currentId) systemActivities.count=\(stale.count) systemIds=[\(staleIds)] sessions=\(sessions.count)")

        if !stale.isEmpty {
            logger.info("[LiveActivity][start] cleaning up \(stale.count) stale activity(ies) before start: [\(staleIds)]")
            let finalState = AgentActivityAttributes.ContentState(
                activeSessionCount: 0,
                sessions: [],
                carouselIndex: 0,
                soulName: ""
            )
            let finalContent = ActivityContent(state: finalState, staleDate: nil, relevanceScore: Self.relevanceScore)
            for old in stale {
                let id = old.id
                Task {
                    await old.end(finalContent, dismissalPolicy: .immediate)
                    await MainActor.run {
                        logger.info("[LiveActivity][start] cleanup ended id=\(id)")
                    }
                }
            }
        }

        lastPushedState = nil
        lastPushDate = .distantPast
        pendingPushWorkItem?.cancel()
        pendingPushWorkItem = nil
        pendingState = nil
        let now = Date()

        // Only trust sessions the tracker still
        // considers active — the caller's `sessions` list can lag when tasks
        // finished between snapshot and start. Completed carryover snapshots
        // stay for their UI card but must NOT be counted as running.
        let merged = currentChecklist(sessions)
        let liveCount = merged.reduce(0) { $0 + ($1.isCompleted ? 0 : 1) }
        // [T-ios-live-activity-audio-toggle] Stamp audio fields on the initial
        // state so an activity started purely by audio (or with audio alongside a
        // task) renders the play/pause control from the very first frame.
        let state = withAudioState(AgentActivityAttributes.ContentState(
            activeSessionCount: liveCount,
            sessions: merged,
            carouselIndex: 0,
            soulName: Self.currentSoulName(),
            latestToolIcon: Self.latestToolIcon(),
            minimalShowsTool: false
        ))
        let attributes = AgentActivityAttributes(startDate: now)
        let content = widgetContent(for: state)

        do {
            let activity = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            currentActivity = activity
            startTime = now
            // Record so the first _updateActivity dedup compares correctly and a
            // later audio-only end has a snapshot to reason about.
            lastPushedState = state
            lastPushDate = now
            logger.info("[LiveActivity][start] Started activity id=\(activity.id) sessions=\(sessions.count) audioLoaded=\(state.isAudioLoaded)")
        } catch {
            logger.error("[LiveActivity][start] Failed to start: \(error.localizedDescription)")
        }
    }

    /// Per-session completed state,
    /// keyed by session ID. Survives across updates so that a session marked
    /// completed stays rendered as completed even as other sessions continue
    /// to trigger updates.
    private var completedSessionSnapshots: [String: LiveSessionSnapshot] = [:]

    /// The last active-session observer and the completion task can run in
    /// either order. Pin the answer to this turn before either can dismiss it.
    func captureReply(sessionID: String, text: String) {
        guard #available(iOS 16.2, *), currentActivity != nil, !text.isEmpty,
              !deletedSessionIds.contains(sessionID) else { return }
        let latest = (pendingState as? AgentActivityAttributes.ContentState)
            ?? (lastPushedState as? AgentActivityAttributes.ContentState)
        guard var row = latest?.sessions.first(where: { $0.sessionId == sessionID }),
              row.isRedacted != true, !row.isScheduledWait else { return }
        row.isCompleted = true
        row.endedAt = Date()
        row.lastMessage = Self.collapseLastMessage(text)
        completedSessionSnapshots[sessionID] = row
        if awaitingDismissal, let activity = currentActivity as? Activity<AgentActivityAttributes>,
           var state = lastPushedState as? AgentActivityAttributes.ContentState, state.allCompleted,
           let i = state.sessions.firstIndex(where: { $0.sessionId == sessionID }),
           state.sessions[i].lastMessage != row.lastMessage {
            state.sessions[i].lastMessage = row.lastMessage
            pushState(state, activity: activity)
        }
    }

    /// A new run in the same conversation supersedes its previous checkmark.
    /// Only the current batch's completions are retained for the Lock Screen.
    private func currentChecklist(_ sessions: [LiveSessionSnapshot]) -> [LiveSessionSnapshot] {
        let liveIDs = SessionActivityTracker.shared.liveActivitySessions
        let current = sessions.filter { liveIDs.contains($0.sessionId) && !deletedSessionIds.contains($0.sessionId) }
        let rows = current.map { row -> LiveSessionSnapshot in
            guard let done = completedSessionSnapshots[row.sessionId] else { return row }
            if row.isScheduledWait || (row.startedAt ?? .distantPast) > (done.endedAt ?? .distantFuture) {
                completedSessionSnapshots.removeValue(forKey: row.sessionId)
                return row
            }
            return done
        }
        let activeRooms = rows.compactMap { BotRoomStore.shared.room(forWorker: $0.sessionId) }
        let previous = recentCompletions(excluding: Set(rows.map(\.sessionId))).filter { done in
            !activeRooms.contains { $0.ownsWorker(done.sessionId) }
        }
        return rows + previous
    }

    private func recentCompletions(excluding ids: Set<String>) -> [LiveSessionSnapshot] {
        completedSessionSnapshots.values
            .filter { !ids.contains($0.sessionId) && !deletedSessionIds.contains($0.sessionId) }
            .sorted { ($0.endedAt ?? .distantPast) > ($1.endedAt ?? .distantPast) }
    }

    /// Session IDs the user has deleted.
    /// A deleted streaming session's teardown (VM cancel → endBackgroundProcessing)
    /// races with the delete cleanup and can call markSessionCompleted /
    /// finishActivity for the just-deleted session — this set makes those late
    /// calls no-ops so deleted content never reappears in the Live Activity.
    /// IDs are UUIDs, so the set stays tiny across an app run.
    private var deletedSessionIds: Set<String> = []

    @available(iOS 16.2, *)
    private func _handleSessionDeleted(_ sessionId: String) {
        deletedSessionIds.insert(sessionId)
        completedSessionSnapshots.removeValue(forKey: sessionId)

        let system = Activity<AgentActivityAttributes>.activities
        guard currentActivity != nil || !system.isEmpty else {
            logger.info("[LiveActivity][sessionDeleted] sid=\(sessionId.prefix(8)) — no activity on screen, nothing to clean")
            return
        }

        // What the activity would still represent after removing this session:
        // still-running tracker sessions plus whatever the last pushed state
        // shows (covers the soft-finished "completed" resting state, whose
        // sessions only live in lastPushedState).
        let shown = (lastPushedState as? AgentActivityAttributes.ContentState)?.sessions ?? []
        let remainingShown = shown.filter { $0.sessionId != sessionId }
        let remainingActive = SessionActivityTracker.shared.liveActivitySessions.subtracting([sessionId])

        if !remainingActive.isEmpty {
            // Other sessions still running — the normal update path rebuilds
            // snapshots from the tracker (which no longer contains the deleted
            // id) and dedups if the pushed state wouldn't change. Also covers
            // a just-started activity whose initial content isn't recorded in
            // lastPushedState yet.
            logger.info("[LiveActivity][sessionDeleted] sid=\(sessionId.prefix(8)) — \(remainingActive.count) session(s) still active, updating in place")
            BackgroundKeepAliveManager.shared.updateLiveActivityIfNeeded(source: "sessionDeleted")
            return
        }

        if remainingShown.isEmpty && completedSessionSnapshots.isEmpty {
            logger.info("[LiveActivity][sessionDeleted] sid=\(sessionId.prefix(8)) — no sessions remain, ending activity immediately")
            _endActivity()
            return
        }

        guard shown.count != remainingShown.count else {
            // Deleted session isn't displayed; other sessions' activity stays as-is.
            logger.info("[LiveActivity][sessionDeleted] sid=\(sessionId.prefix(8)) — not displayed in activity, no-op")
            return
        }

        // Soft-finished activity showing only completed sessions — push the
        // filtered state directly so the deleted one disappears while the rest
        // keep lingering until foreground dismissal.
        guard let activity = currentActivity as? Activity<AgentActivityAttributes>,
              let prev = lastPushedState as? AgentActivityAttributes.ContentState else { return }
        logger.info("[LiveActivity][sessionDeleted] sid=\(sessionId.prefix(8)) — trimming soft-finished activity to \(remainingShown.count) session(s)")
        var state = AgentActivityAttributes.ContentState(
            activeSessionCount: remainingShown.filter { !$0.isCompleted }.count,
            sessions: remainingShown,
            carouselIndex: 0,
            soulName: prev.soulName,
            latestToolIcon: prev.latestToolIcon,
            minimalShowsTool: false,
            allCompleted: prev.allCompleted
        )
        state.finishedAt = prev.finishedAt
        pushState(state, activity: activity)
    }

    @available(iOS 16.2, *)
    private func _markSessionCompleted(sessionId: String, lastMessage: String) {
        guard currentActivity != nil, !deletedSessionIds.contains(sessionId) else {
            logger.info("[LiveActivity][markCompleted] sid=\(sessionId.prefix(8)) — session was deleted, skipping")
            return
        }
        let prev = (pendingState as? AgentActivityAttributes.ContentState)?.sessions.first { $0.sessionId == sessionId }
            ?? (lastPushedState as? AgentActivityAttributes.ContentState)?.sessions.first { $0.sessionId == sessionId }
        let identity = ChatNoticeIdentity(sessionID: sessionId, botID: prev?.botID, fallback: prev?.title ?? "")
        var snap = prev ?? LiveSessionSnapshot(
            sessionId: sessionId, title: identity.title,
            toolIcon: "checkmark.circle.fill", toolStatus: "", loopIteration: 0,
            botID: identity.bot?.id, isRedacted: identity.isPrivate ? true : nil
        )
        if let room = identity.room {
            snap.title = identity.title
            snap.botID = identity.bot?.id
            // A room changes speakers while its public conversation stays one task.
            completedSessionSnapshots = completedSessionSnapshots.filter { !room.ownsWorker($0.key) }
        }
        snap.isCompleted = true
        snap.endedAt = Date()
        snap.scheduledWaiting = nil
        snap.nextRunAt = nil
        snap.runCounter = nil
        snap.toolIcon = "checkmark.circle.fill"
        snap.toolStatus = AppLocalized("Completed")
        snap.lastMessage = snap.isRedacted == true ? "" : Self.collapseLastMessage(lastMessage)
        completedSessionSnapshots[sessionId] = snap
        // Keep the recent checklist until this batch finishes, with bounded memory.
        for old in recentCompletions(excluding: []).dropFirst(5) {
            completedSessionSnapshots.removeValue(forKey: old.sessionId)
        }
        logger.info("[LiveActivity][markCompleted] sid=\(sessionId.prefix(8)) — other sessions still active, updating in-place")
        BackgroundKeepAliveManager.shared.updateLiveActivityIfNeeded(source: "sessionCompleted")
    }

    @available(iOS 16.2, *)
    /// - Parameter bypassRateLimit: skip the 3s/5s push throttle. Pass true ONLY
    ///   for discrete user-initiated events (the Live Activity audio toggle) that
    ///   demand immediate visual feedback. Agent-driven refreshes must leave this
    ///   false so the throttle keeps damping their high-frequency churn.
    ///   [T-live-activity-audio-toggle-latency]
    private func _updateActivity(sessions: [LiveSessionSnapshot], bypassRateLimit: Bool = false) {
        // [T-ios-live-activity-audio-toggle] Audio-only case: with no activity on
        // screen, restart if EITHER there are sessions OR audio is active (loaded).
        // The old guard was `!sessions.isEmpty` only, which blocked a pure-audio
        // Live Activity from ever (re)starting.
        if let owned = currentActivity as? Activity<AgentActivityAttributes> {
            if owned.activityState == .ended {
                currentActivity = nil
            } else if owned.activityState == .dismissed {
                // Respect an explicit dismissal for this run.
                guard awaitingDismissal else { return }
                currentActivity = nil
            }
        }
        if currentActivity == nil, !sessions.isEmpty || Self.isAudioActive() {
            logger.info("[LiveActivity][update] currentActivity is nil but sessions=\(sessions.count) audioActive=\(Self.isAudioActive()) — restarting")
            _startActivity(sessions: sessions)
            return
        }
        guard let activity = currentActivity as? Activity<AgentActivityAttributes> else {
            let systemCount = Activity<AgentActivityAttributes>.activities.count
            logger.info("[LiveActivity][update] skipped: currentActivity is nil but systemActivities.count=\(systemCount)")
            return
        }

        // Trust the tracker for who's actually
        // running right now. The caller's `sessions` list is assembled upstream
        // and can carry entries whose tasks finished before this update landed;
        // if we forward them verbatim the Dynamic Island keeps showing a stale
        // running count (repro: 8 shown while only 2 isRunning).
        let resuming = awaitingDismissal && !sessions.isEmpty
        if resuming {
            finishingID = nil
            awaitingDismissal = false
            completedSessionSnapshots.removeAll()
        }
        let mergedSessions = currentChecklist(sessions)
        let liveCount = mergedSessions.reduce(0) { $0 + ($1.isCompleted ? 0 : 1) }

        // [T-ios-live-activity-audio-toggle] Stamp audio fields NOW so the dedup
        // comparison below sees them — otherwise a pure audio play/pause change
        // (identical sessions) would be treated as "unchanged" and skipped, and
        // the LA icon would never flip. `pushState` stamps again harmlessly
        // (idempotent — same values).
        let state = withAudioState(AgentActivityAttributes.ContentState(
            activeSessionCount: liveCount,
            sessions: mergedSessions,
            carouselIndex: 0,
            soulName: Self.currentSoulName(),
            latestToolIcon: Self.latestToolIcon(),
            minimalShowsTool: false
        ))

        if let prev = lastPushedState as? AgentActivityAttributes.ContentState, prev == state {
            // A newer change can undo a pending change before its throttle
            // expires. Do not later publish an obsolete Bot or task count.
            pendingPushWorkItem?.cancel()
            pendingPushWorkItem = nil
            pendingState = nil
            logger.info("[LiveActivity][update] #\(self.updateCount) DEDUP-SKIP (state unchanged)")
            return
        }

        // [T-live-activity-audio-toggle-latency] A push triggered by the user
        // TAPPING the audio button skips the throttle: the whole point of the
        // control is immediate feedback, and waiting out the interval left the
        // speaker glyph showing the wrong state for up to 5s in the background.
        // This is safe to exempt because it is a discrete, user-initiated event
        // (one tap = one push), not the high-frequency Agent tool-status churn
        // the throttle exists to damp — those callers still pass false and are
        // unaffected. The DEDUP-SKIP above still runs first, so an unchanged
        // state never reaches activity.update() even on this path.
        let isBackground = UIApplication.shared.applicationState != .active
        let minInterval: TimeInterval = isBackground ? 5.0 : 3.0
        let elapsed = Date().timeIntervalSince(lastPushDate)

        let previous = lastPushedState as? AgentActivityAttributes.ContentState
        let speakerChanged = previous?.sessions.first?.sessionId != sessions.first?.sessionId
        if elapsed < minInterval, !bypassRateLimit, !resuming, !speakerChanged {
            pendingState = state
            if pendingPushWorkItem == nil {
                let delay = minInterval - elapsed
                logger.info("[LiveActivity][update] #\(self.updateCount) RATE-LIMIT defer \(String(format: "%.1f", delay))s (bg=\(isBackground))")
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.pendingPushWorkItem = nil
                    guard let pending = self.pendingState as? AgentActivityAttributes.ContentState else { return }
                    self.pendingState = nil
                    self.pushState(pending, activity: activity)
                }
                pendingPushWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
            return
        }

        if bypassRateLimit, elapsed < minInterval {
            logger.info("[LiveActivity][update] #\(self.updateCount) RATE-LIMIT BYPASS (user audio toggle, elapsed=\(String(format: "%.1f", elapsed))s < \(String(format: "%.1f", minInterval))s)")
        }
        // Cancelling any queued work item + clearing pendingState here is what
        // keeps the bypass from double-pushing: a deferred push that was already
        // scheduled would otherwise fire moments after this one and flip the
        // glyph twice. pushState() refreshes lastPushDate, so the throttle window
        // restarts from this push for every subsequent (non-bypass) caller.
        pendingPushWorkItem?.cancel()
        pendingPushWorkItem = nil
        pendingState = nil
        pushState(state, activity: activity)
    }

    /// [T-ios-live-activity-audio-toggle] Overlay the current audio state onto a
    /// ContentState right before it's pushed/requested, so every live/running
    /// state (start, update, renew, delete-trim) carries fresh audio fields
    /// without editing each construction site. The end/cleanup "empty" states
    /// intentionally do NOT go through this (they represent teardown).
    @available(iOS 16.2, *)
    private func withAudioState(_ state: AgentActivityAttributes.ContentState) -> AgentActivityAttributes.ContentState {
        let audio = Self.currentAudioState()
        var s = state
        s.isAudioPlaying = audio.isPlaying
        s.isAudioLoaded = audio.isLoaded
        s.audioTitle = audio.title
        s.sessions = s.sessions.filter { !$0.isCompleted } + s.sessions.filter { $0.isCompleted }
        return withPrivacyRedaction(s)
    }

    // Keep the activity's full list in the app. Only send the rows that can
    // actually fit in the widget, together with a single transparent portrait.
    private let portraits: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 32
        return cache
    }()

    func notificationPortrait(of bot: BotProfile) -> Data? {
        portrait(of: bot, side: 112, notice: (radius: 54.5, maxWidth: 109))
    }

    /// Keep the room arrangement, reserving clearance from the outer circle
    /// and between the two adjacent portraits in a three-member row.
    func roomPortrait(members: [BotProfile]) -> Data? {
        guard !members.isEmpty else { return nil }
        if members.count == 1 { return notificationPortrait(of: members[0]) }
        let count = members.count
        let side: CGFloat = count == 2 ? 66 : 54
        let d: CGFloat = count == 2 ? 17.5 : 20.5
        let radius = min(side / 2 - 1, 55 - hypot(d, d))
        let maxWidth: CGFloat = count == 2 ? 53 : 2 * d - 0.5
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 112, height: 112), format: format)
        return renderer.pngData { _ in
            for (index, member) in members.prefix(3).enumerated() {
                guard let data = portrait(of: member, side: Int(side), notice: (radius, maxWidth)),
                      let image = UIImage(data: data) else { continue }
                let dx: CGFloat = count == 3 && index == 2 ? 0 : (index.isMultiple(of: 2) ? -d : d)
                let dy: CGFloat = index == 0 || (count > 2 && index == 1) ? -d : d
                image.draw(in: CGRect(x: 56 + dx - side / 2, y: 56 + dy - side / 2, width: side, height: side))
            }
            if count > 3 {
                let text = "+\(count - 3)" as NSString
                let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 22, weight: .bold),
                    .foregroundColor: UIColor.white, .strokeColor: UIColor.black.withAlphaComponent(0.42),
                    .strokeWidth: -3]
                let size = text.size(withAttributes: attributes)
                text.draw(at: CGPoint(x: 56 + d - size.width / 2, y: 56 + d - size.height / 2),
                          withAttributes: attributes)
            }
        }
    }

    private func portrait(of bot: BotProfile, side: Int,
                          notice: (radius: CGFloat, maxWidth: CGFloat)? = nil) -> Data? {
        let shape = bot.flatShape.olympusShape ?? bot.flatShape
        let hex = bot.flatColor ?? shape.avatarHex
        let crop = notice.map { "\($0.radius)/\($0.maxWidth)" } ?? "activity"
        let key = "\(shape.rawValue)/\(bot.flatExpression.rawValue)/\(hex)/\(side)/\(crop)" as NSString
        if let data = portraits.object(forKey: key) { return data as Data }
        let style = BloubStyle(
            shape: shape, expression: bot.flatExpression,
            ink: BloubStyle.color(hex), paper: BloubStyle.paper(for: hex, dark: true, shape: shape),
            size: CGFloat(side), scale: 1, border: .clear, width: 0,
            lightParticles: BloubStyle.isBlack(hex),
            contrastEdge: BloubStyle.needsContrastEdge(hex, dark: true)
        )
        // The same vector pose as the chat header, without waiting behind
        // scrolling portraits on BloubEngine's serial animation queue.
        guard let motion = OlympusMotion(style, .idle) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        // Only ActivityKit shares its image budget with the task description.
        format.scale = notice == nil ? 1 : 2
        format.opaque = false
        format.preferredRange = .standard
        let size = CGSize(width: style.size, height: style.size)
        let data = UIGraphicsImageRenderer(size: size, format: format).pngData { renderer in
            if let notice {
                motion.drawNotification(in: renderer.cgContext, radius: notice.radius, maxWidth: notice.maxWidth)
            } else {
                motion.draw(in: renderer.cgContext, elapsed: nil)
            }
        }
        portraits.setObject(data as NSData, forKey: key)
        return data
    }

    /// ActivityKit limits the combined attributes and state to 4 KB. Budget
    /// the encoded bytes (including base64), leaving room for the start date.
    /// A self-signed widget need not share an App Group to render the Bot.
    @available(iOS 16.2, *)
    private func widgetContent(for source: AgentActivityAttributes.ContentState) -> ActivityContent<AgentActivityAttributes.ContentState> {
        var state = withPrivacyRedaction(source)
        let encoder = JSONEncoder()
        func fits() -> Bool {
            guard let data = try? encoder.encode(state) else { return false }
            return data.count <= 3680
        }
        func line(_ text: String, limit: Int) -> String {
            let prefix = String(text.prefix(limit)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            var result = prefix[...]
            while result.utf8.count > 240 { result = result.dropLast() }
            return String(result)
        }

        state.totalSessionCount = state.sessions.count
        state.soulName = line(state.soulName, limit: 28)
        state.audioTitle = line(state.audioTitle, limit: 48)
        let lead = state.sessions.first
        state.sessions = state.sessions.prefix(5).map { raw in
            var row = raw
            row.botID = nil
            row.title = line(row.title, limit: 52)
            row.toolStatus = line(row.toolStatus, limit: 64)
            row.lastMessage = line(row.lastMessage, limit: 120)
            return row
        }
        if let lead, !state.privacyMode, lead.isRedacted != true,
           let id = lead.botID, let bot = BotStore.shared.bot(id: id), !bot.isPrivate {
            state.botName = line(bot.name, limit: 26)
            // Prefer a sharp image. Smaller encodings leave more room for
            // long titles in multilingual, simultaneous tasks.
            for pixels in [48, 36, 26, 20] {
                guard let png = portrait(of: bot, side: pixels) else { continue }
                state.botAvatarPNG = png
                if fits() { break }
            }
        }
        if !fits() {
            for index in state.sessions.indices {
                state.sessions[index].title = line(state.sessions[index].title, limit: 24)
                state.sessions[index].toolStatus = line(state.sessions[index].toolStatus, limit: 28)
                state.sessions[index].lastMessage = line(state.sessions[index].lastMessage, limit: 28)
            }
        }
        while !fits(), state.sessions.count > 1 { state.sessions.removeLast() }
        if !fits() { state.botAvatarPNG = nil }
        return ActivityContent(state: state, staleDate: nil, relevanceScore: Self.relevanceScore)
    }

    @available(iOS 16.2, *)
    private func withPrivacyRedaction(_ state: AgentActivityAttributes.ContentState) -> AgentActivityAttributes.ContentState {
        var s = state
        let hideAll = state.privacyMode || BackgroundKeepAliveManager.shared.liveActivityPrivacyMode
        let locks = SessionLockStore.shared.protectedSessionIds
        s.privacyMode = hideAll
        s.botName = nil
        s.botAvatarPNG = nil
        s.sessions = s.sessions.map { snap in
            let bot = snap.botID.flatMap { BotStore.shared.bot(id: $0) }
            // A referenced profile may still be loading, or may have been deleted.
            // Never assume it was public just because lookup returned nil.
            let hideBot = snap.botID != nil && bot?.isPrivate != false
            guard hideAll || snap.isRedacted == true || locks.contains(snap.sessionId) || hideBot else { return snap }
            var redacted = snap
            redacted.isRedacted = true
            redacted.botID = nil
            redacted.runCounter = nil
            redacted.scheduledWaiting = nil
            redacted.nextRunAt = nil
            redacted.startedAt = nil
            redacted.endedAt = nil
            redacted.loopIteration = 0
            redacted.title = Self.privacyTaskTitle
            redacted.toolStatus = snap.isCompleted ? "" : Self.privacyWorkingStatus
            redacted.toolIcon = snap.isCompleted ? "checkmark.circle.fill" : Self.privacyNeutralIcon
            redacted.lastMessage = snap.isCompleted ? Self.privacyCompletedStatus : ""
            return redacted
        }
        if hideAll || s.sessions.first?.isRedacted == true {
            s.soulName = "Psyche"
        }
        if hideAll || s.sessions.contains(where: { $0.isRedacted == true }) {
            // Audio can belong to any task, including one below the fold.
            s.audioTitle = ""
            s.latestToolIcon = s.allCompleted ? "checkmark.circle.fill" : Self.privacyNeutralIcon
            s.minimalShowsTool = false
        }
        return s
    }

    /// Neutral placeholders used by Privacy Mode. Localized so the redacted
    /// strings still match the user's language.
    private static var privacyTaskTitle: String { AppLocalized("Agent Task") }
    private static var privacyWorkingStatus: String { AppLocalized("Working…") }
    private static var privacyCompletedStatus: String { AppLocalized("Completed") }
    private static let privacyNeutralIcon = "circle.dashed"

    @available(iOS 16.2, *)
    @discardableResult
    private func pushState(_ rawState: AgentActivityAttributes.ContentState, activity: Activity<AgentActivityAttributes>) -> Task<Void, Never> {
        let state = withAudioState(rawState)
        lastPushedState = state
        lastPushDate = Date()
        updateCount += 1
        let count = updateCount
        // [T-bka-loc-pulse] Location / lifecycle state with every push, to line
        // up a push with whether the Lock Screen actually changed.
        logger.info("[LiveActivity][push] #\(count) active=\(state.activeSessionCount) sessions=\(state.sessions.count) \(BackgroundKeepAliveManager.shared.liveActivityPushDiag)")
        // Never let an older progress update overtake a privacy change or
        // the final checklist. Coalesce any states still waiting to be sent.
        let previous = delivery
        let next = Task { @MainActor in
            await previous?.value
            guard self.updateCount == count,
                  (self.currentActivity as? Activity<AgentActivityAttributes>)?.id == activity.id else { return }
            var display = state
            // Preserve the user's disclosure choice across speaker/status refreshes.
            if !state.privacyMode, state.sessions.first?.isRedacted != true,
               activity.content.state.sessions.first?.sessionId == state.sessions.first?.sessionId {
                display.replyExpanded = activity.content.state.replyExpanded
            }
            let content = self.widgetContent(for: display)
            let t0 = Date()
            await activity.update(content)
            logger.info("[LiveActivity][push] #\(count) activity.update() returned in \(Int(Date().timeIntervalSince(t0) * 1000))ms activityState=\(String(describing: activity.activityState))")
        }
        delivery = next
        return next
    }

    /// Re-create the Live Activity so it is the NEWEST
    /// system activity - testing whether the Dynamic Island's main slot goes
    /// to whichever started last. With the continued-processing task on, its
    /// card took that slot even when our activity was requested first: the
    /// task only STARTS (and shows its card) ~60ms after it is submitted, so
    /// it was the newer one either way.
    ///
    /// Keep the existing card until a replacement has actually been accepted.
    func restartForIslandPriority(reason: String) {
        guard Self.isActivityKitAvailable, Self.canPresent, !awaitingDismissal,
              #available(iOS 16.2, *) else { return }
        restartForIslandPriorityImpl(reason: reason)
    }

    @available(iOS 16.2, *)
    private func restartForIslandPriorityImpl(reason: String) {
        let appState = UIApplication.shared.applicationState
        guard appState != .background else {
            logger.info("[LiveActivity][islandRestart] skip (\(reason)) - app in background")
            return
        }
        guard let old = currentActivity as? Activity<AgentActivityAttributes>,
              old.activityState == .active || old.activityState == .stale,
              let state = (pendingState ?? lastPushedState) as? AgentActivityAttributes.ContentState else {
            logger.info("[LiveActivity][islandRestart] skip (\(reason)) - no activity / state yet")
            return
        }
        let content = widgetContent(for: state)
        do {
            let fresh = try Activity.request(
                attributes: AgentActivityAttributes(startDate: startTime ?? Date()),
                content: content,
                pushType: nil
            )
            currentActivity = fresh
            pendingPushWorkItem?.cancel()
            pendingPushWorkItem = nil
            pendingState = nil
            lastPushedState = state
            lastPushDate = Date()
            updateCount += 1
            logger.info("[LiveActivity][islandRestart] (\(reason)) new id=\(fresh.id) appState=\(appState.rawValue) - ending old id=\(old.id)")
            Task {
                await old.end(content, dismissalPolicy: .immediate)
                logger.info("[LiveActivity][islandRestart] old id=\(old.id) ended")
            }
        } catch {
            logger.error("[LiveActivity][islandRestart] (\(reason)) request failed, keeping the old one: \(error.localizedDescription)")
        }
    }

    @available(iOS 16.2, *)
    private func _finishActivity(lastMessages provided: [String: String] = [:]) async {
        guard finishingID == nil, !awaitingDismissal, currentActivity != nil,
              SessionActivityTracker.shared.liveActivitySessions.isEmpty else { return }
        let token = UUID()
        finishingID = token
        defer { if finishingID == token { finishingID = nil } }

        guard let activity = currentActivity as? Activity<AgentActivityAttributes> else {
            logger.info("[LiveActivity][finish] no current activity — falling back to end")
            _endActivity()
            return
        }
        let queued = pendingState as? AgentActivityAttributes.ContentState
        let previous = lastPushedState as? AgentActivityAttributes.ContentState
        guard let running = [queued, previous].compactMap({ $0 }).first(where: { state in
            state.sessions.contains { !$0.isCompleted }
        }) ?? queued ?? previous, !running.sessions.isEmpty else {
            logger.info("[LiveActivity][finish] no running snapshot — ending instead")
            _endActivity()
            return
        }

        pendingPushWorkItem?.cancel()
        pendingPushWorkItem = nil
        pendingState = nil

        // Never soft-finish into a state
        // that displays a deleted session. If every session was deleted, hard-end.
        var runningSessions = running.sessions
            .filter { !deletedSessionIds.contains($0.sessionId) }
            .map { completedSessionSnapshots[$0.sessionId] ?? $0 }
        for completed in recentCompletions(excluding: Set(runningSessions.map(\.sessionId))) {
            if let room = BotRoomStore.shared.room(forWorker: completed.sessionId),
               let index = runningSessions.firstIndex(where: { room.ownsWorker($0.sessionId) }) {
                // A later member may have passed; show the last published answer.
                if !runningSessions[index].isCompleted { runningSessions[index] = completed }
            } else {
                runningSessions.append(completed)
            }
        }
        guard !runningSessions.isEmpty else {
            logger.info("[LiveActivity][finish] all sessions deleted — ending instead of soft-finish")
            _endActivity()
            return
        }
        awaitingDismissal = true

        let soul = Self.currentSoulName()
        let finishedAt = Date()
        var resolvedMessages: [String: String] = [:]
        for s in runningSessions {
            let raw: String
            if s.isRedacted == true {
                raw = ""
            } else if s.isCompleted, !s.lastMessage.isEmpty {
                raw = s.lastMessage
            } else if let msg = provided[s.sessionId], !msg.isEmpty {
                raw = msg
            } else {
                // Never substitute a generic session preview (it may be the
                // question, a tool result, or an internal room instruction).
                raw = ""
            }
            resolvedMessages[s.sessionId] = Self.collapseLastMessage(raw)
        }
        let completedSessions = runningSessions.filter { !deletedSessionIds.contains($0.sessionId) }.map { s -> LiveSessionSnapshot in
            var c = s
            c.isCompleted = true
            c.endedAt = c.endedAt ?? finishedAt
            c.toolStatus = AppLocalized("Completed")
            // [T-live-activity-scheduled] A waiting card that ends up in the
            // finished state stops counting down.
            c.scheduledWaiting = nil
            c.nextRunAt = nil
            c.runCounter = nil
            c.lastMessage = resolvedMessages[s.sessionId] ?? ""
            return c
        }
        // [T-ios-live-activity-audio-toggle] Keep the audio control alive into the
        // completed resting state — the TTS narration of the just-finished reply
        // is often still playing, and the user should be able to pause it from the
        // lingering Live Activity.
        var finishedRaw = AgentActivityAttributes.ContentState(
            activeSessionCount: 0,
            sessions: completedSessions,
            carouselIndex: 0,
            soulName: soul,
            latestToolIcon: "checkmark.circle.fill",
            minimalShowsTool: false,
            allCompleted: true
        )
        // Stamp the finish moment so the
        // widget can show the static total run time in the resting state.
        finishedRaw.finishedAt = finishedAt
        let finished = withAudioState(finishedRaw)
        guard self.finishingID == token, self.awaitingDismissal, !completedSessions.isEmpty,
              SessionActivityTracker.shared.liveActivitySessions.isEmpty,
              (self.currentActivity as? Activity<AgentActivityAttributes>)?.id == activity.id else {
            logger.info("[LiveActivity][finish] dropped completed push — activity already dismissed")
            return
        }
        await pushState(finished, activity: activity).value
        logger.info("[LiveActivity][finish] activity id=\(activity.id) flipped to completed (\(completedSessions.count) session(s)) — awaiting foreground dismissal")
    }

    /// Collapse a stored last-message body to a single trimmed line, capped.
    private static func collapseLastMessage(_ raw: String) -> String {
        // Never expose agent control messages on the Lock Screen.
        if RawMessage.isInternalBridgeText(raw) {
            return AppLocalized("Task interrupted by a new message")
        }
        let collapsed = raw
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(collapsed.prefix(120))
    }

    @available(iOS 16.2, *)
    private func _endActivity() {
        awaitingDismissal = false
        finishingID = nil
        lastPushedState = nil
        pendingPushWorkItem?.cancel()
        pendingPushWorkItem = nil
        pendingState = nil
        completedSessionSnapshots = [:]
        let currentId = (currentActivity as? Activity<AgentActivityAttributes>)?.id ?? "nil"
        let finalState = AgentActivityAttributes.ContentState(
            activeSessionCount: 0,
            sessions: [],
            carouselIndex: 0,
            soulName: ""
        )
        let content = ActivityContent(state: finalState, staleDate: nil, relevanceScore: Self.relevanceScore)

        let all = Activity<AgentActivityAttributes>.activities
        let allIds = all.map { $0.id }.joined(separator: ",")
        logger.info("[LiveActivity][end] currentActivity.id=\(currentId) systemActivities.count=\(all.count) systemIds=[\(allIds)]")
        for activity in all {
            let id = activity.id
            Task {
                await activity.end(content, dismissalPolicy: .immediate)
                await MainActor.run {
                    logger.info("[LiveActivity][end] ended id=\(id)")
                }
            }
        }

        if let current = currentActivity as? Activity<AgentActivityAttributes>,
           !all.contains(where: { $0.id == current.id }) {
            let id = current.id
            logger.warning("[LiveActivity][end] currentActivity id=\(id) missing from systemActivities — ending directly")
            Task {
                await current.end(content, dismissalPolicy: .immediate)
                await MainActor.run {
                    logger.info("[LiveActivity][end] orphan currentActivity ended id=\(id)")
                }
            }
        }

        currentActivity = nil
        startTime = nil
    }
}
