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

// MARK: - Continued processing (iOS 26+) [T-bka-continued-processing]

/// iOS 26's BGContinuedProcessingTask as the FALLBACK keep-alive.
///
/// [T-bka-continued-preferred-switch] Opt-in: the settings switch "Prefer
/// Continued Background Processing (iOS 26+)" (continuedProcessingPreferred)
/// is OFF by default.
///   - Off: the usual scheme - silent audio keeps the app alive, the standing
///     location session keeps the Live Activity rendering (see
///     LocationLAMode; without it the Lock Screen freezes ~30s after
///     backgrounding, iOS 26 and 27 alike). No continued task.
///   - On: every run started in the foreground gets a continued task, and
///     while it runs the location keep-alive stands down - the task keeps the
///     Live Activity refreshing instead, with no location indicator. Silent
///     audio is untouched (it keeps full background CPU, which the task alone
///     does not get - about a fifth in the device bench). If the task cannot
///     be submitted (a run started in the background) or ends early (system
///     expiry, Stop on its card), location comes back for the rest of the run.
///   The task shows the system's own task card with a Stop button, hence
///   opt-in.
///
/// Modes under the switch (UserDefaults bka.continuedProcessingMode, DEBUG RPC
/// debug.bka.setContinuedMode):
///   - preferred (default): as above;
///   - fallback: only for runs without the silent-audio keep-alive, and
///     location is not suppressed (the T-bka-continued-fallback scheme);
///   - off: never.
///
/// Requests must be submitted while the app is in the foreground. Progress
/// represents completed busy sessions and is updated when their state changes.
extension BackgroundKeepAliveManager {
    enum ContinuedMode: String { case off, preferred, fallback }

    static let continuedModeKey = "bka.continuedProcessingMode"
    static let continuedIdPrefix = "com.imzhien.psyche.continued."

    /// The settings switch wins: off (the default) means never. When it is on,
    /// a DEBUG override (bka.continuedProcessingMode) may pick another mode;
    /// otherwise preferred. An unknown stored value (an older build's
    /// replaceLocation / always / alongside) reads as preferred.
    static var continuedMode: ContinuedMode {
        let d = UserDefaults.standard
        guard (d.object(forKey: continuedPreferredKey) as? Bool) ?? false else { return .off }
        return ContinuedMode(rawValue: d.string(forKey: continuedModeKey) ?? "") ?? .preferred
    }

    /// [T-bka-loc-pulse] How location keeps the Live Activity refreshing in
    /// the background:
    ///   - continuous (default, every iOS version): one session for the
    ///     whole background period;
    ///   - off (experiment only): none.
    /// A "pulse" mode (a session every 15s, closed at its first fix) was
    /// tried and removed: see the results below.
    ///
    /// Device results, iPhone 17 Pro,
    /// iOS 27.0.1, 2026-10-02/03, app alive in the background on silent
    /// audio and pushing every 5s (each update() returned, activityState
    /// active):
    ///   - no location: the Lock Screen stops changing ~30s after backgrounding;
    ///   - pulse: every pulse was answered from a fresh system fix in ~20ms
    ///     (11-14m accuracy despite asking for 3 km), so each session lived
    ///     ~20ms - the Lock Screen still froze;
    ///   - a brief continued-processing task at willResignActive
    ///     (T-bka-continued-kick): froze at ~10s;
    ///   - continuous: kept updating.
    /// So only a standing location session keeps the Live Activity rendering.
    /// Override: UserDefaults bka.locationLAMode / DEBUG RPC
    /// debug.bka.setLocationMode.
    enum LocationLAMode: String { case continuous, off }
    nonisolated static let locationLAModeKey = "bka.locationLAMode"

    nonisolated static var locationLAMode: LocationLAMode {
        if let raw = UserDefaults.standard.string(forKey: locationLAModeKey),
           let mode = LocationLAMode(rawValue: raw) { return mode }
        return .continuous
    }

    nonisolated static var locationKeepAliveUsed: Bool { locationLAMode != .off }

    /// Experiment, DEBUG-switchable (setProfile
    /// laRestartAfterTask): re-create the Live Activity after the continued
    /// task is up, so it is the newest system activity. off (default) /
    /// taskStart (when the task starts, ~60ms after submit) / resignActive
    /// (as the app leaves the foreground, if the task runs).
    nonisolated static let laRestartAfterTaskKey = "bka.laRestartAfterTask"
    nonisolated static var laRestartAfterTask: String {
        UserDefaults.standard.string(forKey: laRestartAfterTaskKey) ?? "off"
    }

    /// Whether this run should have a continued task: always in preferred
    /// mode, only without the silent-audio keep-alive in fallback mode.
    var continuedWanted: Bool {
        switch Self.continuedMode {
        case .off: return false
        case .preferred: return true
        case .fallback: return !enhancedBackgroundEffective
        }
    }

    /// While the task runs in preferred mode, it - not location - keeps the
    /// Live Activity refreshing, so both location legs stand down.
    var continuedReplacesLocation: Bool {
        continuedTask != nil && Self.continuedMode == .preferred
    }

    /// What the system's task card shows.
    /// [T-bka-continued-card-status] Title stays fixed; the subtitle now says
    /// what the most recently active session is doing, like the Live Activity:
    /// "Thinking deeply…", "Replying…", or the tool and its title ("Shell ·
    /// Build the project"), prefixed with the session count when more than one
    /// runs. Task Status Privacy keeps the old content-free text (session count
    /// and "please don't stop"), as it redacts the Live Activity. Refreshed with
    /// when session state changes, so it follows the run.
    private func continuedCardText() -> (title: String, subtitle: String) {
        let tracker = SessionActivityTracker.shared
        let n = max(1, tracker.busySessions.count)
        let title = AppLocalized("Psyche is Processing…")
        if liveActivityPrivacyMode {
            // Kept short: the card truncates long subtitles (seen on device).
            let subtitle = n == 1
                ? AppLocalized("1 session running, please don't stop")
                : String(format: AppLocalized("%lld sessions running, please don't stop"), n)
            return (title, subtitle)
        }
        let latest = tracker.sessionToolInfo
            .filter { tracker.activeSessions.contains($0.key) }
            .max { $0.value.lastActivity < $1.value.lastActivity }?.value
        let status = ContinuedCardStatus.text(toolName: latest?.toolName ?? "",
                                              toolStatus: latest?.toolStatus ?? "",
                                              localize: { AppLocalized(String.LocalizationValue($0)) })
        return (title, ContinuedCardStatus.subtitle(status: status, sessionCount: n, localize: { AppLocalized(String.LocalizationValue($0)) }))
    }

    var continuedTaskRunning: Bool { continuedTask != nil }

    /// [T-crash-keepalive-heartbeat] What is holding the app in the background
    /// right now, for the crash heartbeat: with it, a kill after the keep-alive
    /// audio was lost is classified as that instead of "cause undetermined".
    var keepAliveHeartbeat: [String: Any] {
        let remaining = UIApplication.shared.backgroundTimeRemaining
        var d: [String: Any] = [
            "configured": enhancedBackgroundEffective,
            "audioPlaying": silentAudioIsPlaying,
            "continued": continuedTaskRunning,
            // -1 = unlimited (foreground, or a background mode is holding the app)
            "bgRemaining": remaining > 99_999 ? -1 : Int(remaining),
        ]
        if let at = lastAudioInterruptionAt {
            d["audioInterruption"] = lastAudioInterruption
            d["audioInterruptionAgoS"] = Int(Date().timeIntervalSince(at))
        }
        return d
    }

    func evaluateContinuedProcessing(caller: String) {
        guard #available(iOS 26.0, *) else { return }
        // An iPad app on a Mac is never suspended in the background.
        if ProcessInfo.processInfo.isiOSAppOnMac || ProcessInfo.processInfo.isMacCatalystApp { return }
        let mode = Self.continuedMode
        guard continuedBusy, continuedWanted else {
            finishContinuedTask(success: true, reason: "\(caller) mode=\(mode.rawValue) busy=\(continuedBusy) wanted=\(continuedWanted)")
            return
        }
        guard continuedTask == nil, continuedPendingId == nil, !continuedUnavailableThisRun else { return }
        guard UIApplication.shared.applicationState == .active else {
            // [T-bka-continued-retry-foreground] Not `continuedUnavailableThisRun`:
            // that gave up for the whole run, so a run that (re)started in the
            // background never got a task even after the user opened the app
            // (2026-10-09: none from 17:23 to the kill at 18:01, across three
            // foreground visits).
            if !continuedAwaitingForeground {
                logger.info("[BKA][Continued] not submitted (caller=\(caller)) - app not in the foreground; will ask again when it is")
            }
            continuedAwaitingForeground = true
            return
        }
        continuedAwaitingForeground = false
        submitContinuedTask(caller: caller)
    }

    @available(iOS 26.0, *)
    func submitContinuedTask(caller: String) {
        // A fresh identifier per request: registering one identifier twice
        // kills the app (BGTaskScheduler).
        let id = Self.continuedIdPrefix + UUID().uuidString.prefix(8)
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { [weak self] task in
            guard let task = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
            // Logged here, on the handler's own thread: a hop to the main actor
            // first would lose the line if the process is suspended right after.
            task.expirationHandler = {
                NSLog("[BackgroundKeepAlive] [WARN] [BKA][Continued] expirationHandler fired id=%@", id)
                Task { @MainActor [weak self] in self?.continuedTaskExpired(id: id) }
            }
            // Retain the task on the main actor until completion. Blocking
            // the scheduler queue here can also block expiration callbacks.
            Task { @MainActor [weak self] in
                guard let self else { task.setTaskCompleted(success: false); return }
                self.continuedTaskStarted(task, id: id)
            }
        }
        guard registered else {
            logger.warning("[BKA][Continued] register FAILED id=\(id) - is \(Self.continuedIdPrefix)* in BGTaskSchedulerPermittedIdentifiers?")
            continuedUnavailableThisRun = true
            return
        }
        let card = continuedCardText()
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: card.title, subtitle: card.subtitle)
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            continuedPendingId = id
            logger.info("[BKA][Continued] submitted id=\(id) caller=\(caller) mode=\(Self.continuedMode.rawValue)")
        } catch {
            let ns = error as NSError
            logger.warning("[BKA][Continued] submit FAILED id=\(id): \(ns.domain) \(ns.code) \(ns.localizedDescription) - legacy keep-alive covers this run")
            continuedUnavailableThisRun = true
        }
    }

    @available(iOS 26.0, *)
    func continuedTaskStarted(_ task: BGContinuedProcessingTask, id: String) {
        guard continuedPendingId == id, continuedBusy, continuedWanted else {
            if continuedPendingId == id { continuedPendingId = nil }
            logger.info("[BKA][Continued] task \(id) started after its run ended - completing at once")
            task.setTaskCompleted(success: false)
            return
        }
        continuedPendingId = nil
        continuedTask = task
        continuedActiveId = id
        continuedTrackedSessions = []
        updateContinuedProgress(sessions: SessionActivityTracker.shared.busySessions)
        if UIApplication.shared.applicationState != .active {
            continuedLastBackgroundTick = Date()
            BackgroundInterruptionTracker.shared.recordContinuedFallback()
        }
        logger.info("[BKA][Continued] task STARTED id=\(id) appState=\(UIApplication.shared.applicationState.rawValue)")
        reconcileLiveActivity(source: "continuedStarted")
        // Preferred mode: location stands down while the task runs.
        evaluateLocationUpdates()
        evaluateBackgroundActivitySession()
    }

    @available(iOS 26.0, *)
    func updateContinuedProgress(sessions: Set<String>) {
        guard let task = continuedTask as? BGContinuedProcessingTask else { return }
        continuedTrackedSessions.formUnion(sessions)
        task.progress.totalUnitCount = Int64(max(1, continuedTrackedSessions.count))
        task.progress.completedUnitCount = Int64(continuedTrackedSessions.subtracting(sessions).count)
        refreshContinuedCard()
    }

    @available(iOS 26.0, *)
    func refreshContinuedCard() {
        guard let task = continuedTask as? BGContinuedProcessingTask else { return }
        let card = continuedCardText()
        task.updateTitle(card.title, subtitle: card.subtitle)
    }

    func continuedTaskExpired(id: String) {
        // Expiry and Stop on the system card share this callback. An older
        // task must never stop a newer run or complete its task.
        guard continuedActiveId == id || continuedPendingId == id else { return }
        logger.warning("[BKA][Continued] task expired or stopped id=\(id)")
        let sessions = SessionActivityTracker.shared.activeSessions
        continuedUnavailableThisRun = true
        finishContinuedTask(success: false, reason: "expired")
        for sid in sessions {
            guard let vm = ViewModelCache.shared.get(for: sid), vm.sessionId == sid else { continue }
            vm.stopForBackgroundExpiration()
        }
        // An unrelated room speaker or narration can outlive the cancelled run.
        reconcileLiveActivity(source: "continuedExpired", cancelled: true)
    }

    func finishContinuedTask(success: Bool, reason: String) {
        continuedPendingId = nil
        continuedActiveId = nil
        continuedTrackedSessions = []
        guard #available(iOS 26.0, *), let task = continuedTask as? BGContinuedProcessingTask else { return }
        continuedTask = nil
        task.expirationHandler = nil
        if success && !continuedBusy { task.progress.completedUnitCount = task.progress.totalUnitCount }
        task.setTaskCompleted(success: success)
        logger.info("[BKA][Continued] task COMPLETED success=\(success) reason=\(reason) busy=\(continuedBusy)")
        // Location takes over again if the run goes on (no-op once it ended).
        evaluateLocationUpdates()
        evaluateBackgroundActivitySession()
        if success { reconcileLiveActivity(source: "continuedFinished") }
    }
}
