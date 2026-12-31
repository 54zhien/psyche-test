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

// MARK: - Background Keep Alive Manager

@MainActor
final class BackgroundKeepAliveManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = BackgroundKeepAliveManager()

    /// True when there are active sessions and enhanced background is enabled.
    /// Used by `waitIfBackgroundSuspended()` to skip suspension.
    @Published var isActive = false

    /// Background-survival capability shown in
    /// Settings → Background → Status. Independent of whether a task is
    /// running right now — it answers "if the app backgrounds at this moment,
    /// how long can it keep working": every iOS app gets only the standard
    /// ~30s grace window unless one of the long-lived legs is enabled.
    enum BackgroundSurvivalTier: Equatable {
        /// Only the standard iOS background grace window (~30 seconds).
        case short
        /// The flags identify the location and audio capabilities. Both are
        /// false when only a running continued task holds the app.
        case extended(location: Bool, audio: Bool)
    }

    var hasLocationPermission: Bool {
        locationAuthStatus == .authorizedAlways || locationAuthStatus == .authorizedWhenInUse
    }

    /// Shared by the status row, the legacy timer and the iOS 17 session.
    var locationKeepAliveEnabled: Bool {
        enhancedBackgroundEnabled && locationTrackingEnabled && hasLocationPermission
            && Self.locationKeepAliveUsed && !continuedReplacesLocation
    }

    var survivalTier: BackgroundSurvivalTier {
        let locationLeg = locationKeepAliveEnabled && (!appIsInBackground || locationUpdating || liveUpdatesTask != nil)
        let audioLeg = enhancedBackgroundEffective && (!appIsInBackground || silentAudioIsPlaying)
        // Submission can be denied. Only count a continued task after delivery.
        guard locationLeg || audioLeg || continuedTaskRunning else { return .short }
        return .extended(location: locationLeg, audio: audioLeg)
    }

    private static func enabledByDefault(_ key: String) -> Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
    }

    // The configuration audit writes and reverts one preference at a time.
    // Only the Settings switch and banner opt back into speech.
    private var writingEnhancedFromConfig = false

    func setEnhancedBackgroundFromConfig(_ enabled: Bool) {
        writingEnhancedFromConfig = true
        defer { writingEnhancedFromConfig = false }
        enhancedBackgroundEnabled = enabled
    }

    @Published var enhancedBackgroundEnabled = BackgroundKeepAliveManager.enabledByDefault("enhancedBackgroundExecution") {
        didSet {
            UserDefaults.standard.set(enhancedBackgroundEnabled, forKey: "enhancedBackgroundExecution")
            if !enhancedBackgroundEnabled { stopSilentAudio(reason: "enhancedDisabled") }
            if !writingEnhancedFromConfig && !oldValue && enhancedBackgroundEnabled && !backgroundSpeakEnabled {
                backgroundSpeakEnabled = true
            }
        }
    }

    @Published var locationTrackingEnabled: Bool = UserDefaults.standard.bool(forKey: "locationTrackingEnabled") {
        didSet { UserDefaults.standard.set(locationTrackingEnabled, forKey: "locationTrackingEnabled") }
    }

    /// User switch for the agent-progress Live
    /// Activity (Lock Screen / Dynamic Island). Defaults to ON — the key is
    /// absent until the user first flips it, so read via object(forKey:).
    /// AgentLiveActivityManager gates its start/update entry points on this;
    /// flipping OFF also tears down any currently-displayed activity so the
    /// Lock Screen doesn't keep a stale card.
    @Published var liveActivityEnabled: Bool = (UserDefaults.standard.object(forKey: "liveActivityEnabled") as? Bool) ?? true {
        didSet {
            guard liveActivityEnabled != oldValue else { return }
            UserDefaults.standard.set(liveActivityEnabled, forKey: "liveActivityEnabled")
            reconcileLiveActivity(source: "liveActivityToggle")
        }
    }

    @Published var backgroundSpeakEnabled = BackgroundKeepAliveManager.enabledByDefault("backgroundSpeakEnabled") {
        didSet {
            UserDefaults.standard.set(backgroundSpeakEnabled, forKey: "backgroundSpeakEnabled")
            // Turning audio on mid-run ends the continued-task fallback; off starts it.
            evaluateContinuedProcessing(caller: "backgroundSpeakToggle")
        }
    }

    /// Configuration gate for silent audio. Runtime health is checked separately
    /// so a transient interruption never opts the user into a system task card.
    var enhancedBackgroundEffective: Bool {
        enhancedBackgroundEnabled && backgroundSpeakEnabled
    }

    /// When enabled, posts local notifications when agent tasks start and complete.
    @Published var backgroundNotificationsEnabled: Bool = {
        // Default to true if key hasn't been set
        UserDefaults.standard.object(forKey: "backgroundNotificationsEnabled") == nil
            ? true
            : UserDefaults.standard.bool(forKey: "backgroundNotificationsEnabled")
    }() {
        didSet { UserDefaults.standard.set(backgroundNotificationsEnabled, forKey: "backgroundNotificationsEnabled") }
    }

    /// When enabled, the Live Activity, the
    /// Dynamic Island and background task notifications stop surfacing session
    /// content — no session title, tool status/icon or reply summary. They
    /// degrade to a neutral progress report: completed/total task count plus the
    /// elapsed timer.
    ///
    /// Deliberately NOT related to the pre-existing `envvars.privacyMode`
    /// (ConfigRegistry / EnvVarPrivacyStore), which masks environment-variable
    /// values in the config UI — different concept, hence the distinct
    /// `liveActivityPrivacyMode` key to avoid conflation.
    ///
    /// Defaults to OFF so existing installs keep their current behavior.
    @Published var liveActivityPrivacyMode: Bool =
        UserDefaults.standard.bool(forKey: "liveActivityPrivacyMode") {
        didSet {
            UserDefaults.standard.set(liveActivityPrivacyMode, forKey: "liveActivityPrivacyMode")
            if oldValue != liveActivityPrivacyMode {
                if #available(iOS 26.0, *) { refreshContinuedCard() }
                AgentLiveActivityManager.shared.privacySettingChanged()
            }
        }
    }

    /// By default only runs without configured audio request a continued task.
    /// When preferred, a running task replaces location and leaves audio alone.
    static let continuedPreferredKey = "continuedProcessingPreferred"
    @Published var continuedProcessingPreferred: Bool =
        (UserDefaults.standard.object(forKey: BackgroundKeepAliveManager.continuedPreferredKey) as? Bool) ?? false {
        didSet {
            UserDefaults.standard.set(continuedProcessingPreferred, forKey: Self.continuedPreferredKey)
            logger.info("[BKA][Continued] setting preferred=\(continuedProcessingPreferred)")
            evaluateContinuedProcessing(caller: "settingToggle")
            evaluateLocationUpdates()
            evaluateBackgroundActivitySession()
        }
    }

    // MARK: - Speech Settings

    /// Speech rate (0.0–1.0). Default is AVSpeechUtteranceDefaultSpeechRate (0.5).
    @Published var speechRate: Float = UserDefaults.standard.object(forKey: "speechRate") as? Float ?? AVSpeechUtteranceDefaultSpeechRate {
        didSet { UserDefaults.standard.set(speechRate, forKey: "speechRate") }
    }

    /// Pitch multiplier (0.5–2.0). Default is 1.0.
    @Published var speechPitch: Float = UserDefaults.standard.object(forKey: "speechPitch") as? Float ?? 1.0 {
        didSet { UserDefaults.standard.set(speechPitch, forKey: "speechPitch") }
    }

    /// Volume (0.0–1.0). Default is 1.0. [T-readaloud-volume] The read-aloud
    /// volume (`ReadAloudVolume`, same key); kept in step with the read-aloud
    /// capsule's slider (`VoiceOutputState.readAloudVolume`).
    @Published var speechVolume: Float = ReadAloudVolume.read(UserDefaults.standard) {
        didSet {
            ReadAloudVolume.write(speechVolume, to: UserDefaults.standard)
            let live = VoiceOutputState.shared
            if live.readAloudVolume != speechVolume { live.readAloudVolume = speechVolume }
        }
    }

    /// Voice identifier for Chinese TTS. nil = system default.
    @Published var speechVoiceZh: String = UserDefaults.standard.string(forKey: "speechVoiceZh") ?? "" {
        didSet { UserDefaults.standard.set(speechVoiceZh, forKey: "speechVoiceZh") }
    }

    /// Voice identifier for English TTS. nil = system default.
    @Published var speechVoiceEn: String = UserDefaults.standard.string(forKey: "speechVoiceEn") ?? "" {
        didSet { UserDefaults.standard.set(speechVoiceEn, forKey: "speechVoiceEn") }
    }

    /// Reset all speech settings to defaults.
    func resetSpeechSettings() {
        speechRate = AVSpeechUtteranceDefaultSpeechRate
        speechPitch = 1.0
        speechVolume = 1.0
        speechVoiceZh = ""
        speechVoiceEn = ""
    }

    /// Build a voice for the given language, respecting user's voice selection.
    func voiceForLanguage(_ lang: String) -> AVSpeechSynthesisVoice? {
        let identifier = lang.hasPrefix("zh") ? speechVoiceZh : speechVoiceEn
        if !identifier.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: identifier) {
            return voice
        }
        return AVSpeechSynthesisVoice(language: lang)
    }

    @Published var locationAuthStatus: CLAuthorizationStatus = .notDetermined

    /// Timer for periodic Live Activity updates.
    var trackingLiveSessions = false
    var updateTimer: Timer?
    /// GCD timer for background audio updates.
    var audioUpdateTimer: DispatchSourceTimer?
    /// Mac only: whether Psyche is frontmost (see `observeMacFrontmost`).
    var macAppIsFrontmost = true
    var cancellables = Set<AnyCancellable>()
    /// `lazy`, not a stored `let`:
    /// allocating a CLLocationManager opens a connection to locationd, so a
    /// plain stored property would drag that IPC into this singleton's `init()`
    /// — i.e. into whatever thread first touches `.shared`. Created on first
    /// real use (from `configureLocationManager()` onward), never at init.
    lazy var locationManager = CLLocationManager()
    @Published var locationUpdating = false
    var locationTimer: Timer?
    /// A grant may span a foreground visit. Its next expiry starts a fresh
    /// streak even if the app has already moved back to the background.
    private(set) var foregroundGeneration = 0
    @Published var appIsInBackground = false {
        didSet {
            if oldValue && !appIsInBackground { foregroundGeneration &+= 1 }
        }
    }

    // MARK: - Continued processing (iOS 26+) [T-bka-continued-processing]
    /// The running BGContinuedProcessingTask (iOS 26+), as Any so the stored
    /// property needs no availability.
    @Published var continuedTask: Any?
    /// Identifier of a submitted request whose task has not started yet.
    var continuedPendingId: String?
    var continuedActiveId: String?
    var continuedTrackedSessions: Set<String> = []
    /// Set when this run's continued task could not be submitted or expired:
    /// no second request is made for the rest of the run. Reset per run.
    var continuedUnavailableThisRun = false
    /// [T-bka-continued-retry-foreground] The request was skipped only because
    /// the app was not in the foreground (the system refuses it there). Unlike
    /// `continuedUnavailableThisRun` this is not a failure: ask again the next
    /// time the app becomes active while the run is still going.
    var continuedAwaitingForeground = false
    /// Whether any session is busy - a "run" for the continued task, which
    /// (unlike isActive) does not depend on Enhanced Background being on.
    var continuedBusy = false
    /// Last observed background time while the continued task was active.
    var continuedLastBackgroundTick: Date?

    // MARK: - CLBackgroundActivitySession (iOS 17+)
    var bgActivitySession: Any?
    @Published var liveUpdatesTask: Task<Void, Never>?
    var lastLocationLAUpdate: Date = .distantPast

    /// When the app last entered the background (diagnostics only).
    var backgroundEnteredAt: Date?
    static let locationLAMinInterval: TimeInterval = 5.0

    /// Gate for background location keep-alive.
    /// Location updates + the CLBackgroundActivitySession only start once this
    /// is true, which happens `backgroundLocationArmDelay` seconds AFTER the app
    /// enters the background — so a brief background blip (or normal foreground
    /// use) never spins up location at all. Reset to false on foreground return.
    var backgroundLocationArmed = false
    var backgroundLocationArmTimer: Timer?
    /// How long to wait after backgrounding before arming location keep-alive.
    static let backgroundLocationArmDelay: TimeInterval = 15.0

    /// [T-ios-scenephase-active-sigkill] True between a `willEnterForeground`
    /// notification and its deferred (yielded) handler running. Replaces the
    /// `applicationState != .background` guard, which was unreliable because
    /// `.inactive` is ambiguous — it can mean "entering foreground" OR "entering
    /// background". A synchronous `didEnterBackground` clears this flag, so a
    /// rapid bg→fg→bg blip cancels the in-flight foreground work cleanly. Also
    /// gates `reevaluate`'s @Published writes off the transition tick.
    var pendingForegroundTransition = false

    // MARK: - Silent Audio Keep-Alive
    var audioEngine: AVAudioEngine?
    var silentPlayerNode: AVAudioPlayerNode?
    @Published var silentAudioActive = false

    /// Pending debounced stop of silent audio. When
    /// the app receives a transient `foreground` signal (e.g. a call ending →
    /// Psyche briefly foregrounds → immediately backgrounds again), stopping the
    /// keep-alive audio synchronously releases the audio session right before
    /// we go back to background, and iOS then kills the process. While sessions
    /// are active we instead DELAY the stop; if a `background` signal arrives
    /// within the window we cancel it and keep the audio running. nil when no
    /// stop is pending.
    var pendingSilentAudioStop: DispatchWorkItem?
    /// Debounce window for a foreground-triggered stop while sessions are active.
    static let silentAudioStopDebounce: TimeInterval = 1.5

    /// A stopped or superseded activation must not touch the next intent.
    var silentAudioActivation: (generation: UUID, task: Task<Void, Never>)?

    /// One bounded burst per start. After the burst only the watchdog
    /// and system recovery notifications may prompt a fresh attempt.
    var pendingAudioActivationRetry: DispatchWorkItem?
    var silentAudioActivationRetries = 0
    static let maxActivationRetries = 3
    static let activationRetryDelay: TimeInterval = 0.5

    /// Wall-clock when the current debounced stop was scheduled, for logging the
    /// remaining window. nil when no stop is pending.
    var pendingStopScheduledAt: Date?

    /// [T-ios-bg-idle-grace] One-shot timer holding keep-alive briefly after the
    /// last session ends. Non-nil ONLY while that window is open. A
    /// `DispatchSourceTimer` (not `Timer`) so it still fires with the run loop
    /// suspended in the background, and deliberately non-repeating so a missed
    /// cleanup can fire at most once. See `beginIdleGraceIfNeeded` for the full
    /// list of paths that clear it.
    var idleGraceTimer: DispatchSourceTimer?
    /// When the current idle grace was armed, for log/diagnostic elapsed times.
    var idleGraceStartedAt: Date?
    /// How long keep-alive survives after going idle. Distinct from — and much
    /// longer than — `silentAudioStopDebounce` (1.5s), which covers a transient
    /// foreground blip while sessions are STILL active. The two never overlap.
    static let idleGracePeriod: TimeInterval = 60.0

    // MARK: - [BKA] Diagnostic snapshot state (read by CrashReporter)

    /// Last `[BKA][...]` action recorded, e.g. "Stop(reason=foreground,debounce=pending)".
    var lastBKAEvent: String?
    var lastBKAEventAt: Date?
    /// Last lifecycle transition, e.g. "Background" / "Foreground".
    var lastLifecycle: String?
    var lastLifecycleAt: Date?
    /// Audio-interruption state: "none" / "began" / "ended", with timestamp.
    var lastAudioInterruption: String = "none"
    var lastAudioInterruptionAt: Date?

    /// True if the keep-alive engine is genuinely running right now.
    var silentAudioIsPlaying: Bool {
        audioEngine?.isRunning == true && silentPlayerNode?.isPlaying == true
    }
    /// True if the shared audio session currently holds an active route.
    var audioSessionIsActive: Bool { silentAudioActive }
    /// True if a debounced stop is queued.
    var stopDebouncePending: Bool { pendingSilentAudioStop != nil }

    /// Record the most recent BKA action for the crash snapshot + log it.
    func recordBKAEvent(_ event: String) {
        lastBKAEvent = event
        lastBKAEventAt = Date()
    }

    /// Human-readable debounce-timer state for the lifecycle snapshot line.
    func debounceTimerDescription() -> String {
        guard pendingSilentAudioStop != nil else { return "nil" }
        guard let scheduledAt = pendingStopScheduledAt else { return "pending" }
        let left = Self.silentAudioStopDebounce - Date().timeIntervalSince(scheduledAt)
        return left > 0 ? "pending(\(String(format: "%.1f", left))s left)" : "pending(firing)"
    }

    /// One structured snapshot line covering every signal that decides whether
    /// the process survives in the background. Emitted on every lifecycle change.
    /// [BKA][Lifecycle]
    func logLifecycleSnapshot(_ transition: String) {
        lastLifecycle = transition
        lastLifecycleAt = Date()
        let sessions = SessionActivityTracker.shared.busySessions.count
        let shellRunning = ShellCommandRingBuffer.hasRunningCommand
        let bgTask = isActive
        let remaining = UIApplication.shared.backgroundTimeRemaining
        let remainingStr = remaining > 99999 ? "unlimited" : String(format: "%.0fs", remaining)
        logger.info("[BKA][Lifecycle] → \(transition) | isActive=\(self.isActive) bg=\(self.appIsInBackground) sessions=\(sessions) shellRunning=\(shellRunning) bgTask=\(bgTask) bgTaskRemaining=\(remainingStr) silentAudioPlaying=\(self.silentAudioIsPlaying) suspendCount=\(self.silentAudioSuspendCount) bgSpeak=\(self.backgroundSpeakEnabled) stopDebounceTimer=\(self.debounceTimerDescription())")
    }

    /// When > 0, silent audio is suspended so media playback gets full volume.
    /// Multiple callers can nest suspend/resume via this counter. Readable
    /// from outside for diagnostic logging at suspend/resume call sites.
    var silentAudioSuspendCount = 0

    /// Temporarily suspend silent audio for media playback (full volume).
    /// Each call must be balanced by a matching `resumeSilentAudioForMedia()`.
    func suspendSilentAudioForMedia(caller: String = #function) {
        let before = silentAudioSuspendCount
        silentAudioSuspendCount += 1
        logger.info("[BackgroundKeepAlive] suspendSilentAudioForMedia: count \(before) → \(self.silentAudioSuspendCount) caller=\(caller)")
        if silentAudioSuspendCount == 1 {
            stopSilentAudio()
        }
    }

    /// Resume silent audio after media playback ends. Only restarts if all
    /// suspenders have called resume and keep-alive conditions are still met.
    func resumeSilentAudioForMedia(caller: String = #function) {
        let before = silentAudioSuspendCount
        silentAudioSuspendCount = max(0, silentAudioSuspendCount - 1)
        logger.info("[BackgroundKeepAlive] resumeSilentAudioForMedia: count \(before) → \(self.silentAudioSuspendCount) caller=\(caller)")
        if silentAudioSuspendCount == 0 {
            evaluateSilentAudio(caller: "resumeMedia")
        }
    }

    // `init()` deliberately does NO
    // CoreLocation work. Every CLLocationManager touch — the allocation itself
    // and `authorizationStatus` — is a synchronous XPC round-trip to locationd.
    // This is a `static let` singleton, so its init runs inside a dispatch_once
    // on whichever thread first reads `.shared`; that turned out to be the main
    // thread during SwiftUI's scene-create body evaluation, where a slow
    // locationd blocks the watchdog's 10s budget. See `configureLocationManager()`.
    private override init() {
        super.init()
    }

    var didSetup = false

    /// Wire up the CLLocationManager. Split out of `init()` so no CoreLocation
    /// IPC can ever run as a side effect of merely touching `.shared`; callers
    /// reach this only from `setup()`, which runs after the scene exists.
    func configureLocationManager() {
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        locationManager.pausesLocationUpdatesAutomatically = false
        locationAuthStatus = locationManager.authorizationStatus
    }

    /// Read the current authorization status on demand, for UI that displays it
    /// without having necessarily gone through `setup()` first. Safe to call
    /// from a settings screen (the user is deep in the app by then, nowhere near
    /// the scene-create watchdog window) but NEVER from a view-body/init path
    /// that can run during launch — this performs synchronous locationd IPC.
    func refreshLocationAuthStatus() {
        locationAuthStatus = locationManager.authorizationStatus
    }
}
