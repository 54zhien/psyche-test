import SwiftUI
import UIKit
import AVFoundation
import Speech

// MARK: - VoiceInputViewModel
//
// Shared VAD + ASR state machine. Drives the inline voice input
// (InlineVoiceInputView); resolves the ASR provider via VoiceProviderResolver.

/// [T-voice-input-failure-feedback] (#144/#134/#142) Why a voice utterance
/// produced no text.
///
/// Every case here used to be an early `return` with at most a `VoiceLog` line:
/// the spinner stopped, the transcript did not change, and the user could not
/// tell "I spoke too briefly" from "the ASR server 401'd" from "the text was
/// dropped because I was editing". Naming the failures is what makes those
/// distinguishable in the composer and the diagnostic log.
///
/// Modelled on Android's `RecognitionError`
/// (SystemSpeechRecognitionEngine.kt:345-382), which already had this
/// distinction — notably a real `NO_MATCH` state, which iOS lacked.
enum VoiceInputFailure: Equatable {
    /// Capture stopped with less than `minSegmentSeconds` of audio.
    case tooShort(seconds: Double)
    /// Audio was sent and the request SUCCEEDED, but the transcript was empty.
    /// The single most confusing failure: nothing errored, nothing appeared.
    case noSpeechRecognized
    /// Recognition result arrived while the user was hand-editing the
    /// transcript, so appending would have clobbered their edit.
    case droppedWhileEditing
    /// Microphone permission denied.
    case micPermissionDenied
    /// Mic is granted but Speech recognition is not — on-device ASR cannot run.
    /// Previously indistinguishable from a generic transcribe error.
    case speechPermissionDenied
    /// No usable ASR provider could be constructed (missing API key / bad
    /// config). Previously surfaced as a bogus *network* error.
    case noUsableProvider
    /// The provider chain ran and every candidate threw.
    case transcribeFailed(String)
    /// Starting the audio engine failed.
    case startFailed(String)

    /// Short localized copy for the input bar.
    var message: String {
        switch self {
        case .tooShort:
            return AppLocalized("Too short — hold on and speak a little longer",
                          comment: "Voice input: recording below the minimum length, discarded")
        case .noSpeechRecognized:
            return AppLocalized("No speech recognized — please try again",
                          comment: "Voice input: ASR succeeded but returned an empty transcript")
        case .droppedWhileEditing:
            return AppLocalized("Speech ignored while editing — finish editing first",
                          comment: "Voice input: result discarded because the user was editing the transcript")
        case .micPermissionDenied:
            return AppLocalized("Microphone access denied — enable it in Settings",
                          comment: "Voice input: microphone permission denied")
        case .speechPermissionDenied:
            return AppLocalized("Speech recognition access denied — enable it in Settings",
                          comment: "Voice input: Speech recognition permission denied")
        case .noUsableProvider:
            return AppLocalized("No usable speech-to-text model — check the voice settings",
                          comment: "Voice input: no ASR provider could be built (missing key/config)")
        case .transcribeFailed(let detail):
            return detail
        case .startFailed(let detail):
            return detail
        }
    }

    /// Symbol for the inline status.
    var systemImage: String {
        switch self {
        case .noSpeechRecognized, .tooShort: return "waveform.slash"
        case .micPermissionDenied, .speechPermissionDenied: return "mic.slash.fill"
        case .droppedWhileEditing: return "pencil.slash"
        default: return "exclamationmark.triangle.fill"
        }
    }

    /// Stable tag for log grepping — the field diagnosis handle for #134/#142.
    var logTag: String {
        switch self {
        case .tooShort: return "tooShort"
        case .noSpeechRecognized: return "noSpeechRecognized"
        case .droppedWhileEditing: return "droppedWhileEditing"
        case .micPermissionDenied: return "micPermissionDenied"
        case .speechPermissionDenied: return "speechPermissionDenied"
        case .noUsableProvider: return "noUsableProvider"
        case .transcribeFailed: return "transcribeFailed"
        case .startFailed: return "startFailed"
        }
    }
}

/// Missing configuration should be reported separately from a network error.
struct NoUsableASRProviderError: LocalizedError {
    var errorDescription: String? { VoiceInputFailure.noUsableProvider.message }
}

@MainActor
final class VoiceWaveformState: ObservableObject {
    @Published private(set) var levels: [Float] = Array(repeating: 0.1, count: 20)

    func update(_ levels: [Float]) {
        guard self.levels != levels else { return }
        self.levels = levels
    }
}

@MainActor
final class VoiceInputViewModel: ObservableObject {

    enum State: Equatable {
        case waiting     // panel shown, awaiting speech
        case recording   // VAD detected speech
        case processing  // audio sent, awaiting ASR
        case result      // recognition complete
    }

    @Published var state: State = .waiting {
        didSet {
            if inlineActive {
                // A silence boundary queues transcription immediately after
                // it changes state. Inspect the settled queue on the next turn.
                if state != .recording {
                    DispatchQueue.main.async { [weak self] in self?.finishInlineIfIdle() }
                }
                return
            }
            if state != .recording {
                cancelTipCycle()
            }
            if (state == .waiting && !transcript.isEmpty) || state == .result {
                beginResultTipCycle()
            }
        }
    }
    @Published var transcript: String = ""
    /// Kept outside this view model's publisher so audio-level samples redraw
    /// only the waveform, not the entire voice panel and its transcript/editor.
    let waveformState = VoiceWaveformState()
    @Published var rippleScale: [CGFloat] = [1.0, 1.0, 1.0]
    /// Inline mode: user double-tapped the transcript to correct it by keyboard.
    /// While editing, VAD is paused so new speech doesn't clobber manual edits.
    @Published var isEditingTranscript = false

    /// [voice-correction §5] Transcript as it was when the user entered edit mode. The diff
    /// against the post-edit text is the correction signal.
    /// Promoted from DEBUG-only: persistence
    /// is opt-in via VoiceCorrectionCollectionConsent (write-layer gate).
    private var editSnapshot: String = ""
    /// True when microphone permission was denied — surfaced so the UI can
    /// prompt the user to enable it in Settings instead of silently doing nothing.
    @Published var permissionDenied = false
    /// Non-nil when starting the mic engine failed (e.g. AVAudioSession / VAD
    /// init error) — surfaced so a silent failure isn't a dead, mute button.
    @Published var startError: String?
    /// Last recognition error, also used by the expanded panel status.
    @Published var transcribeError: String?

    /// [T-voice-asr-failure-retry-prompt] One utterance whose transcription
    /// failed (error or timeout). Its audio is KEPT until the user decides:
    /// dropping it silently meant re-dictating what might have been a minute of
    /// speech.
    struct FailedUtterance: Identifiable, Equatable {
        let id = UUID()
        let audio: Data
        let seconds: Double
        let reason: String
    }
    /// Failed utterances awaiting a Retry / Discard decision, oldest first.
    private var failedUtterances: [FailedUtterance] = [] {
        didSet { retryPrompt = failedUtterances.first }
    }
    /// Oldest recording with inline retry and discard actions.
    @Published private(set) var retryPrompt: FailedUtterance?

    /// Recognition feedback lives in the composer. A failed clip keeps its
    /// own retry controls until the user resolves it or sends the draft.
    struct Notice: Identifiable {
        let id = UUID()
        let message: String
        let symbol: String
    }

    @Published private(set) var notice: Notice?
    var hasFeedback: Bool { retryPrompt != nil || notice != nil }

    func dismissNotice(id: UUID) {
        if notice?.id == id { notice = nil }
    }

    func report(_ failure: VoiceInputFailure, silent: Bool = false) {
        VoiceLog.log("[voice-failure] \(failure.logTag): \(failure.message)")
        notice = silent ? nil : Notice(message: failure.message, symbol: failure.systemImage)
    }

    /// Total recording session cap (5 minutes). When continuous recording
    /// (from first mic start) exceeds this, force a full auto-stop.
    private static let maxTotalRecordingSeconds: TimeInterval = 300
    private var totalRecordingTimer: Timer?
    /// Preferred recognition language code (e.g. "zh", "en"). Defaults to the
    /// last language the user picked (persisted), falling back to the system's
    /// first preferred language. Persisted on change so a later cold start
    /// reuses the user's choice instead of reverting to the system order — the
    /// device's preferred order can put Cantonese (zh-HK) first and garble
    /// Mandarin, so we honour the explicit pick.
    @Published var language: String = VoiceLanguages.lastUsed {
        didSet {
            guard language != oldValue else { return }
            VoiceLanguages.lastUsed = language
            prepareRecognition()
        }
    }
    /// Recording-label phase: on recording start we first show "Tap to pause"
    /// (so the pause affordance is obvious), then after a short delay switch to
    /// the steady "Listening…" label and keep it there. False = "Tap to pause".
    @Published var recordingTipIndex: Int = 0
    @Published var resultTipIndex: Int = 0
    private var tipCycleTimer: Timer?
    /// Monotonic token so a stale 3s delay can't flip the label after the user
    /// stopped and restarted recording in the meantime.
    private var listeningLabelToken = 0
    /// Bumped after a send (clearAndRearm) so the inline view can collapse from
    /// expand → compact mode once the recognized text has been dispatched.
    @Published var collapseAfterSendToken = 0

    private let logger = AppLogger(category: "VoicePanel")
    private let vad = VoiceActivityDetector()
    private var inputProvider: (any VoiceInputCapable)?
    private var selectedInputEntry: ModelEntry?

    // MARK: [T-voice-asr-stall-skip] Stalled-attempt skip

    /// How long one ASR attempt may run without a result before the panel
    /// offers to use system recognition. Long utterances legitimately
    /// take a few seconds; past this a user is better served by moving on than
    /// by waiting on a connection or server that may never answer.
    ///
    /// 5 s (was 10 s at first ship): the button is only an OFFER. An attempt
    /// the user does not skip keeps running and lands normally, so showing it
    /// early costs nothing, while a 10 s wait before any way out felt too long.
    static let asrStallThreshold: TimeInterval = 5

    /// Shows a manual switch to system recognition for stalled cloud requests.
    @Published private(set) var isASRStalled = false


    private lazy var asrAttempts: SkippableASRAttempts = {
        let attempts = SkippableASRAttempts(stallThreshold: Self.asrStallThreshold)
        attempts.onStallChange = { [weak self] stalled in self?.isASRStalled = stalled }
        attempts.log = { VoiceLog.log($0) }
        return attempts
    }()

    /// Auto-stop the mic after this many seconds with no detected speech, so a
    /// forgotten-open mic doesn't record (and drain battery) indefinitely.
    private static let idleTimeout: TimeInterval = 30
    /// Auto-stop the mic this long after the app is backgrounded.
    private static let backgroundTimeout: TimeInterval = 15
    private var idleTimer: Timer?
    private var backgroundTimer: Timer?
    private var didObserveLifecycle = false

    /// Inline mode: append each VAD segment to the running transcript instead of
    /// replacing, and notify the host so the input box can mirror the text.
    var accumulate = false
    var onTranscript: ((String) -> Void)?

    init() {
        vad.delegate = self
        observeLifecycle()
    }

    deinit {
        idleTimer?.invalidate()
        backgroundTimer?.invalidate()
        finishPollTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Idle / background auto-stop

    private func observeLifecycle() {
        guard !didObserveLifecycle else { return }
        didObserveLifecycle = true
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(appDidEnterBackground),
                       name: UIApplication.didEnterBackgroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(appWillEnterForeground),
                       name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    /// (Re)start the no-speech idle timer. Called when capture starts and reset
    /// every time speech is detected, so the 30s only elapses during silence.
    private func resetIdleTimer() {
        idleTimer?.invalidate()
        guard vad.isRunning else { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: Self.idleTimeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.vad.isRunning else { return }
                if self.vad.isSpeaking {
                    VoiceLog.log("idle timer fired but speech is active (t=\(String(format: "%.1f", self.vad.runningDuration))s) — rescheduling")
                    self.resetIdleTimer()
                    return
                }
                VoiceLog.log("idle \(Int(Self.idleTimeout))s with no speech — auto-stopping mic")
                self.stopListening()
            }
        }
    }

    private func cancelIdleTimer() {
        idleTimer?.invalidate(); idleTimer = nil
    }

    @objc private func appDidEnterBackground() {
        guard vad.isRunning else { return }
        backgroundTimer?.invalidate()
        backgroundTimer = Timer.scheduledTimer(withTimeInterval: Self.backgroundTimeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.vad.isRunning else { return }
                VoiceLog.log("backgrounded \(Int(Self.backgroundTimeout))s — auto-stopping mic")
                self.stopListening()
            }
        }
    }

    @objc private func appWillEnterForeground() {
        backgroundTimer?.invalidate(); backgroundTimer = nil
        // [T-voice-interrupt-cannot-restart] Returning from a call is the moment
        // to notice that capture died while we were away. iOS does not deliver
        // `AVAudioSession.interruptionNotification .ended` to a suspended app,
        // and the 15s background auto-stop timer above does not fire while
        // suspended either — so a FaceTime call answered mid-dictation could
        // leave the panel showing "Listening" over a dead engine, with no event
        // that would ever correct it. Reconcile against what the engine is
        // really doing.
        guard vad.isRunning, !vad.isCapturing else { return }
        VoiceLog.log("foreground: capture died while backgrounded (interrupted) — resetting to idle")
        stopListening()
        startError = AppLocalized("Recording was interrupted — tap the mic to resume",
                                  comment: "Voice capture interrupted")
    }

    // MARK: - Control

    /// Re-resolve the ASR provider (e.g. after the user switches engine).
    func refreshInputProvider() {
        selectedInputEntry = VoiceProviderResolver.resolvedInputEntry()
        inputProvider = selectedInputEntry.flatMap { VoiceProviderResolver.inputProvider(for: $0) }
            ?? VoiceProviderFactory.builtinInput(for: VoiceProviderResolver.inputEntryId)
        // Settings may have changed while this chat's view model stayed alive.
        let saved = VoiceLanguages.lastUsed
        if saved != language { language = saved } else { prepareRecognition() }
    }

    /// Called when the inline voice view appears. We do NOT auto-start the mic:
    /// the panel shows "Tap to speak" and the user taps the mic to begin (so the
    /// tap is meaningful and any permission prompt fires on an explicit action).
    /// Here we only resolve the ASR provider and pre-check permission state.
    func prepare() {
        refreshInputProvider()
        permissionDenied = (VoiceActivityDetector.microphonePermission == .denied)
        state = .waiting
    }

    private func prepareRecognition() {
        if inputProvider is TinyASRVoiceProvider {
            TinyASRModelManager.shared.triggerFirstUseDownloadIfNeeded(forLanguage: language)
        }
        prewarmIfSystem()
    }

    private func prewarmIfSystem() {
        if willUseSystemASR { SystemVoiceProvider.shared.prewarm(language: language) }
    }

    private var willUseSystemASR: Bool {
        if inputProvider is TinyASRVoiceProvider {
            return TinyASRModelManager.shared.assets(forLanguage: language) == nil
        }
        return inputProvider == nil || inputProvider is SystemVoiceProvider
    }

    func stopListening() {
        vad.stop()
        state = .waiting
        listeningLabelToken &+= 1
        cancelTipCycle()
        recordingTipIndex = 0
        cancelIdleTimer()
        backgroundTimer?.invalidate(); backgroundTimer = nil
        // Capture stopped — reply TTS may resume.
        VoiceModePreference.shared.isCapturing = false
    }

    // A conversation never swaps its text view for a second editor. Keep
    // dictation local to this draft and merge each result into its latest text.
    @Published private(set) var inlineActive = false
    @Published private(set) var inlineEditorRevealed = false
    private(set) var inlineHasResult = false
    private var inlineDraft: Binding<String>?
    private var inlineStart: Task<Void, Never>?
    private var drainingCapture = false
    private var inlineRevision = 0
    private var ignoresLateInlineAudio = false

    var inlineListening: Bool { inlineActive && state == .recording }

    func toggleInline(draft: Binding<String>) {
        if inlineActive {
            if inlineListening, vad.isCapturing, !isFinishingForSend {
                pauseCapture()
            } else {
                // Starting, draining, recognizing and waiting to send are all
                // cancellable, even between the last segment and the ASR task.
                leaveInline()
            }
            return
        }
        guard !vad.isRunning, !isTranscribing else { return }

        inlineRevision &+= 1
        let revision = inlineRevision
        ignoresLateInlineAudio = false
        inlineDraft = draft
        inlineHasResult = false
        inlineEditorRevealed = false
        accumulate = true
        setTranscript(draft.wrappedValue)
        notice = nil
        startError = nil
        transcribeError = nil
        permissionDenied = false
        inlineActive = true
        refreshInputProvider()
        waveformState.update(Array(repeating: 0.04, count: 20))
        inlineStart = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer {
                if self.inlineRevision == revision {
                    self.inlineStart = nil
                    self.finishInlineIfIdle()
                }
            }
            let mic = VoiceActivityDetector.microphonePermission
            let allowed = mic == .undetermined
                ? await VoiceActivityDetector.requestMicrophonePermission() : mic == .granted
            guard !Task.isCancelled, self.inlineRevision == revision else { return }
            guard allowed else {
                self.permissionDenied = true
                self.report(.micPermissionDenied)
                return
            }
            if self.willUseSystemASR {
                let ok = await SystemVoiceProvider.ensureSpeechAuthorization()
                guard !Task.isCancelled, self.inlineRevision == revision else { return }
                guard ok || !self.willUseSystemASR else { self.report(.speechPermissionDenied); return }
                self.prewarmIfSystem()
            }
            guard !Task.isCancelled, self.inlineRevision == revision else { return }
            self.startVAD()
        }
    }

    // Editing from the still-focused keyboard must never replace the draft
    // with a stale copy or submit it under a pending voice-send request.
    func inlineTextChanged(_ text: String) {
        if !inlineActive, inlineHasResult, text != transcript {
            inlineHasResult = false
            transcript = ""
        }
        guard inlineActive, text != transcript else { return }
        setTranscript(text)
        inlineEditorRevealed = true
        if inlineStart != nil { leaveInline() }
        else if vad.isCapturing { pauseCapture() }
    }

    private func finishInlineIfIdle() {
        // An unsuccessful clip can be retried independently of the live editor.
        guard inlineActive, inlineStart == nil, !vad.isRunning, !drainingCapture,
              !isFinishingForSend, !hasUntranscribedAudio else { return }
        ignoresLateInlineAudio = true
        speechAwaitingSegment = false
        inlineDraft = nil
        inlineActive = false
        cancelIdleTimer()
        cancelTipCycle()
        cancelTotalRecordingTimer()
    }

    func leaveInline() {
        notice = nil
        guard inlineActive || retryPrompt != nil else { return }
        ignoresLateInlineAudio = true
        inlineRevision &+= 1
        inlineStart?.cancel()
        inlineStart = nil
        inlineDraft = nil
        drainingCapture = false
        cancelPendingForceFlush()
        pendingSegments.removeAll(keepingCapacity: true)
        failedUtterances.removeAll()
        cancelTranscription()
        speechAwaitingSegment = false
        stopListening()
        inlineActive = false
        cancelTotalRecordingTimer()
    }


    /// Mic button: start listening on the first tap (requesting permission if
    /// needed), then toggle pause/resume. The VAD is otherwise always on
    /// (continuous dictation) — segments transcribe as silence is detected while
    /// capture keeps running, so we never stop it just to transcribe.
    func handleMainButtonTap() {
        // [T-voice-send-lock] The mic again while a send waits for recognition:
        // the user is not done after all. Take the send back; they send when
        // they are.
        abandonFinishForSend(.recordingRestarted)
        VoiceLog.log("[VoiceInputDebug] handleMainButtonTap called, state=\(state), vad.isRunning=\(vad.isRunning), isSpeaking=\(vad.isSpeaking), runningDuration=\(String(format: "%.1f", vad.runningDuration))s, ttsPlaying=\(VoiceOutputPlayer.shared.isPlaying), micPerm=\(VoiceActivityDetector.microphonePermission)")
        // [T-voice-interrupt-cannot-restart] `isCapturing`, not `isRunning`: an
        // interruption that never delivered its `.ended` (answering a FaceTime
        // call backgrounds us, and iOS does not post `.ended` to a suspended
        // app) leaves `isRunning == true` with the engine dead. Branching on the
        // raw flag sent this tap down the PAUSE path — flushing and "stopping" a
        // capture that was already gone — so the button did nothing visible and
        // the user had to tap twice to get the mic back.
        if vad.isCapturing {
            pauseCapture()
            return
        }
        refreshInputProvider()
        let mic = VoiceActivityDetector.microphonePermission
        VoiceLog.log("mic permission: \(mic), speech permission: \(SystemVoiceProvider.speechAuthStatus)")
        switch mic {
        case .granted:
            // System (offline) ASR also needs Speech permission — request it
            // (no-op once granted) before starting capture.
            Task {
                guard await self.ensureSpeechAuthReportingDenial() else { return }
                self.prewarmIfSystem()
                self.startVAD()
            }
        case .undetermined:
            Task { await requestPermissionAndStart() }
        case .denied:
            permissionDenied = true
            report(.micPermissionDenied)
        }
    }

    /// Pause capture, handing everything captured so far to recognition.
    ///
    /// `rawFallback: false` for the send path: there the VAD has detected
    /// speech (that is why we are waiting), so `vad.flush()` already delivers
    /// it, and the raw-buffer fallback would only re-send it or send silence.
    private func pauseCapture(rawFallback: Bool = true) {
        // VAD delivers a manual flush asynchronously. Keep the send barrier
        // armed until its segment has actually reached the transcription queue.
        if inlineActive { drainingCapture = true }
        let revision = inlineRevision
        let wasSpeaking = vad.isSpeaking
        let duration = vad.runningDuration
        // Pausing: flush any in-progress speech to recognition first (so the
        // audio captured up to the pause isn't lost). vad.flush delivers its
        // segment asynchronously onto the main queue, so flush the merged
        // pending buffer on the next tick — after that segment has landed.
        vad.flush()
        // FALLBACK: If VAD never detected speech but mic ran >1s, use raw audio
        if rawFallback && !wasSpeaking && duration > 1.0 {
            VoiceLog.log("VAD fallback: isSpeaking was false but mic ran \(String(format: "%.1f", duration))s — flushing raw buffer")
            vad.flushRawFallback()
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.inlineRevision == revision else { return }
            self.flushPendingSegments()
            self.drainingCapture = false
            self.finishInlineIfIdle()
        }
        vad.stop()
        state = .waiting
        listeningLabelToken &+= 1
        cancelTipCycle()
        recordingTipIndex = 0
        VoiceModePreference.shared.isCapturing = false
        cancelTotalRecordingTimer()
    }

    // MARK: - Finish before send [T-voice-send-waits-for-asr]

    /// True while a send is waiting for capture to stop and ASR to finish.
    /// The composer shows its send button as busy and ignores taps for exactly
    /// as long as this is true. [T-voice-send-lock]
    @Published private(set) var isFinishingForSend = false
    /// [T-voice-send-lock] The one pending wait, by attempt number. Everything
    /// that can end it - the poll, the safety net, a cancel, an edit, a new
    /// recording, leaving voice mode - goes through `concludeFinishForSend`
    /// with its attempt, so the wait ends once and a late callback of an
    /// earlier attempt does nothing.
    private var sendGate = VoiceSendGate()
    private var finishCompletion: (@MainActor (Bool) -> Void)?
    private var finishPollTimer: Timer?

    /// Anything captured that has not become transcript text yet: the mic is
    /// still capturing, audio is held below the segment threshold, or a
    /// transcription is in flight.
    var hasUntranscribedAudio: Bool {
        drainingCapture || (vad.isCapturing && speechAwaitingSegment)
            || !pendingSegments.isEmpty || pendingTranscriptions > 0
    }

    /// Speech was detected and has not been handed over as a segment yet.
    /// `state == .recording` cannot answer this: it is set the moment the mic
    /// starts. Without it, an open-but-silent mic made every typed send wait
    /// for a transcription of silence.
    private var speechAwaitingSegment = false

    /// Longest a send waits for recognition before giving up. Beyond it the
    /// send is abandoned (not sent half-done); the result still lands in the
    /// transcript when it arrives.
    static let finishForSendTimeout: TimeInterval = 60

    /// [T-voice-send-waits-for-asr] Called when the user taps Send while voice
    /// input still owes text. Stops the mic, pushes EVERY captured sample to
    /// recognition — including audio below the segment minimum — and calls
    /// `completion(true)` once all transcriptions have landed in `transcript`.
    ///
    /// `completion(false)` means "don't send": a transcription failed while
    /// waiting (the retry prompt is up, and sending now would drop that
    /// speech), the wait timed out, or the user did something that takes the
    /// send back (see `abandonFinishForSend`). A second call while one is
    /// pending is ignored, so repeated taps cannot send twice.
    ///
    /// [T-voice-send-lock] `completion` is called exactly once per accepted
    /// call, and `isFinishingForSend` is true from this call until then.
    ///
    /// Before this, Send while recording invalidated the in-flight
    /// transcription and dropped the pending audio (clearAndRearm), so the
    /// last sentence spoken before the tap never made it into the message.
    func finishCaptureForSend(completion: @escaping @MainActor (Bool) -> Void) {
        guard !sendGate.isWaiting else {
            VoiceLog.log("[voice-send] finish already pending — ignoring repeated send")
            return
        }
        guard hasUntranscribedAudio else { completion(true); return }
        guard let attempt = sendGate.begin() else { return }
        isFinishingForSend = true
        finishCompletion = completion
        let failuresBefore = failedUtterances.count
        let started = Date()
        VoiceLog.log("[voice-send] #\(attempt) send while capturing=\(vad.isCapturing) pendingSegments=\(pendingSegments.count) inFlight=\(pendingTranscriptions) — finishing first")
        if vad.isCapturing {
            pauseCapture(rawFallback: false)
        } else {
            flushPendingSegments()
        }
        // Poll rather than observe: the flushed VAD segment is delivered
        // asynchronously, so "nothing pending" is only trustworthy after it has
        // landed (see VoiceSendGate.verdict). Common run loop modes: a finger
        // on the conversation must not hold the send back.
        var idleTicks = 0
        finishPollTimer?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self, self.sendGate.isCurrent(attempt) else { timer.invalidate(); return }
                if !self.pendingSegments.isEmpty && !self.vad.isCapturing {
                    // A late segment below the threshold: push it now.
                    self.flushPendingSegments()
                }
                let verdict = VoiceSendGate.verdict(
                    queuedSegments: self.pendingSegments.count,
                    inFlight: self.pendingTranscriptions,
                    failedSinceStart: self.failedUtterances.count > failuresBefore,
                    elapsed: Date().timeIntervalSince(started),
                    timeout: Self.finishForSendTimeout,
                    idleTicks: &idleTicks)
                if case .end(let end) = verdict {
                    self.concludeFinishForSend(attempt: attempt, end)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        finishPollTimer = timer
        // Safety net, independent of the poll: whatever happens to the timer,
        // this attempt cannot hold the send button past the time limit. If the
        // attempt has ended by then, `concludeFinishForSend` ignores it.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.finishForSendTimeout + 2) { [weak self] in
            self?.concludeFinishForSend(attempt: attempt, .timedOut)
        }
    }

    /// [T-voice-send-lock] The only place a pending wait ends. Releases the
    /// send button and reports the outcome - once: a stale attempt (already
    /// ended, or replaced) is ignored, so it can neither send nor lock again.
    private func concludeFinishForSend(attempt: Int, _ end: VoiceSendGate.End) {
        guard sendGate.conclude(attempt) else { return }
        finishPollTimer?.invalidate()
        finishPollTimer = nil
        isFinishingForSend = false
        let completion = finishCompletion
        finishCompletion = nil
        VoiceLog.log("[voice-send] #\(attempt) ended: \(end.rawValue)\(end == .send ? " — sending" : " — not sent, send button released")")
        if end == .timedOut {
            notice = Notice(message: AppLocalized("Still transcribing. Tap Send again when the text appears."),
                            symbol: "hourglass")
        }
        completion?(end == .send)
        finishInlineIfIdle()
    }

    /// [T-voice-send-lock] Take a pending send back and release the send
    /// button: the user cancelled the transcription, changed the text, started
    /// recording again, or left voice mode or the chat. Recognition that is
    /// still running keeps running and its text still lands in the transcript;
    /// it is just no longer sent on its own. No-op when nothing is pending.
    func abandonFinishForSend(_ end: VoiceSendGate.End) {
        guard let attempt = sendGate.pending else { return }
        concludeFinishForSend(attempt: attempt, end)
    }

    /// Stop capture and return the panel to idle.
    ///
    /// `clearTranscript: false` is used when
    /// switching voice → keyboard: the composer's inputText mirrors the
    /// transcript live, so clearing the transcript here would wipe the
    /// just-dictated text out of the input box before the panel unmounts.
    /// Leaving it lets the text carry over; the next voice-mode entry re-seeds
    /// the transcript from inputText anyway (InlineVoiceInputView.onAppear).
    func reset(clearTranscript: Bool = true) {
        // [T-voice-send-lock] Leaving voice mode with a send still waiting for
        // recognition: the text now belongs to the keyboard composer and the
        // user sends it from there.
        abandonFinishForSend(.voiceDismissed)
        cancelTranscription()
        speechAwaitingSegment = false
        notice = nil
        failedUtterances.removeAll()
        vad.stop()
        if clearTranscript { transcript = "" }
        // [T-voice-panel-gap-after-edit] Leaving voice mode (mic/"T" toggle) while
        // the transcript editor was open used to leave this flag TRUE, so the next
        // entry into voice mode came back straight into edit mode with a stale
        // keyboard. The panel's isEditingTranscript observer also turns this into
        // the authoritative "release the keyboard" signal, so clearing it here is
        // what un-strands the phantom keyboard inset on that path.
        // [T-voice-bg-fg-gap] Site-tagged: the observer log alone can't tell
        // WHICH path flipped the flag (the 12:12:41/43 flap in the device log
        // was unattributable). Every assignment now names its site.
        if isEditingTranscript { VoiceLog.log("[voice-edit-site] reset(clearTranscript:\(clearTranscript)) true→false") }
        isEditingTranscript = false
        state = .waiting
        cancelIdleTimer()
        cancelTotalRecordingTimer()
        backgroundTimer?.invalidate(); backgroundTimer = nil
        // Capture stopped — reply TTS may resume.
        VoiceModePreference.shared.isCapturing = false
    }

    // MARK: - Private

    private func startVAD() {
        // Mutually exclusive with TTS playback: stop any reply being read aloud so
        // it doesn't echo into the mic / fight the audio session, and mark capture
        // active so further reply TTS is suppressed until we stop.
        // [VoiceInputDebug] Record whether TTS was actually speaking when the mic
        // was tapped — that is the case where the session has to switch
        // .playback → .record, which is what used to lose the first tap.
        let ttsWasPlaying = VoiceOutputPlayer.shared.isPlaying
        VoiceLog.log("[VoiceInputDebug] startVAD enter ttsPlaying=\(ttsWasPlaying) vad.isRunning=\(vad.isRunning)")
        VoiceOutputPlayer.shared.stopAll()
        VoiceLog.log("[VoiceInputDebug] TTS stopAll() returned (synchronous); session release is async")
        VoiceModePreference.shared.isCapturing = true
        do {
            // System ASR (SFSpeechRecognizer) limits each recognition request
            // to ~60s — flush at 59s (safety margin) so each chunk stays within
            // Apple's limit, but keep the mic running for the next chunk.
            // Cloud providers handle long audio natively — no per-segment cap;
            // audio accumulates until 5s silence or the 5-minute total cap.
            // Keep segments playable by Speech even if local inference fails.
            let isSystemASR = inputProvider is SystemVoiceProvider || inputProvider is TinyASRVoiceProvider
            vad.maxSegmentSeconds = isSystemASR ? 59 : Self.maxTotalRecordingSeconds
            try vad.start()
            state = .recording
            startError = nil
            transcribeError = nil
            notice = nil
            if !inlineActive {
                beginRecordingLabelCycle()
                startRippleAnimation()
            }
            resetIdleTimer()
            startTotalRecordingTimer()
            VoiceLog.log("[VoiceInputDebug] startVAD OK — state=.recording")
        } catch {
            VoiceModePreference.shared.isCapturing = false
            logger.error("Failed to start VAD: \(error.localizedDescription)")
            // [VoiceInputDebug] This is the branch that produced the reported
            // "first tap only stopped the speech" symptom: TTS was stopped above,
            // then vad.start() threw, so no recording began and the panel fell
            // back to .waiting with no visible error state change.
            VoiceLog.log("[VoiceInputDebug] startVAD FAILED — recording NOT started, ttsWasPlaying=\(ttsWasPlaying), error=\(error.localizedDescription)")
            startError = error.localizedDescription
            state = .waiting
            // The compact composer also needs to show a failed start.
            report(.startFailed(error.localizedDescription))
        }
    }

    private func requestPermissionAndStart() async {
        let granted = await VoiceActivityDetector.requestMicrophonePermission()
        VoiceLog.log("mic permission request result: granted=\(granted)")
        guard granted else {
            permissionDenied = true
            report(.micPermissionDenied)
            return
        }
        guard await ensureSpeechAuthReportingDenial() else { return }
        prewarmIfSystem()
        startVAD()
    }

    /// [T-voice-input-failure-feedback] (#144) Request Speech authorization and
    /// SAY SO when it is refused.
    ///
    /// The result of `ensureSpeechAuthorization()` used to be discarded at both
    /// call sites. With the mic granted but Speech denied, capture started
    /// normally and only the on-device recognizer failed — every utterance
    /// surfaced the generic `unsupported("Speech recognition permission not
    /// granted")` string, never an actionable "grant Speech permission".
    ///
    /// Only reported when the system ASR is actually the one that would run;
    /// with a remote (Whisper-style) provider configured, Speech permission is
    /// irrelevant and warning about it would be noise.
    private func ensureSpeechAuthReportingDenial() async -> Bool {
        guard willUseSystemASR else { return true }
        let ok = await SystemVoiceProvider.ensureSpeechAuthorization()
        if !ok && willUseSystemASR {
            report(.speechPermissionDenied)
            return false
        }
        return true
    }

    private func beginRecordingLabelCycle() {
        recordingTipIndex = 0
        listeningLabelToken &+= 1
        let token = listeningLabelToken
        tipCycleTimer?.invalidate()
        tipCycleTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in
            guard let self, self.listeningLabelToken == token, self.state == .recording else {
                self?.tipCycleTimer?.invalidate()
                return
            }
            withAnimation(.easeInOut(duration: 0.25)) {
                self.recordingTipIndex += 1
            }
        }
    }

    func beginResultTipCycle() {
        resultTipIndex = 0
        tipCycleTimer?.invalidate()
        tipCycleTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in
            guard let self, self.state == .result || (!self.transcript.isEmpty && self.state == .waiting) else {
                self?.tipCycleTimer?.invalidate()
                return
            }
            withAnimation(.easeInOut(duration: 0.25)) {
                self.resultTipIndex += 1
            }
        }
    }

    private func cancelTipCycle() {
        tipCycleTimer?.invalidate()
        tipCycleTimer = nil
    }

    private func startRippleAnimation() {
        for i in 0..<3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.3) { [weak self] in
                withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) {
                    self?.rippleScale[i] = 1.4
                }
            }
        }
    }

    /// Every task removes only its own entry, including on provider cancellation.
    /// A late completion from an earlier recording cannot finish the next one.
    @Published private var pendingTranscriptionTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingTranscriptions: Int { pendingTranscriptionTasks.count }
    var isTranscribing: Bool { !pendingTranscriptionTasks.isEmpty }

    /// Minimum ACCUMULATED speech before a (2.5s-silence-closed) segment is sent
    /// to recognition. When a silence gap closes a segment: if the accumulated
    /// audio is ≥2s we transcribe; otherwise we hold it and wait for the next
    /// silence gap to merge more — unless the hold reaches the force-flush window.
    private static let minSegmentSeconds: Double = 2.0
    /// If pending (sub-5s) audio is held this long with no new speech, force it
    /// through recognition anyway (ignoring the 5s minimum) so it isn't stuck.
    private static let pendingForceFlushSeconds: TimeInterval = 5.0
    /// Sub-threshold (very short) WAV segments held to merge with the next.
    private var pendingSegments: [Data] = []
    /// Fires `pendingForceFlushSeconds` after the last held segment to force it.
    private var pendingFlushTimer: Timer?
    /// Bumped on send/clear; in-flight transcriptions tagged with an older value
    /// discard their result so they can't repopulate the emptied composer.
    private var transcriptOrder = VoiceTranscriptOrder()
    private var transcriptGeneration = 0 {
        didSet { transcriptOrder = VoiceTranscriptOrder() }
    }

    #if DEBUG
    /// VAD context for the debug voice-input capture (`debug.voiceInputs`),
    /// stashed at each merge site because `pendingSegments` is cleared before
    /// `transcribeAudio` runs. [T-debug-voice-input-capture]
    private var lastMergeSegmentCount = 0
    private var lastMergeEndReason: String?
    #endif

    /// A VAD segment arrived (5 s silence closed it). Auto-stop: flush all
    /// pending audio to recognition and return to waiting, equivalent to a
    /// manual tap-to-stop. Only fires the full stop if accumulated speech
    /// meets the minimum-length gate; otherwise the short audio is discarded
    /// and the panel simply returns to idle.
    private func handleSegment(_ audioData: Data, reason: SegmentEndReason) {
        // A length cut keeps the VAD speaking. There is no second start
        // callback to arm the send barrier for the following audio.
        speechAwaitingSegment = reason == .maxLengthReached
        guard !audioData.isEmpty else { return }
        if isEditingTranscript { return }

        pendingSegments.append(audioData)
        let totalSeconds = pendingSegments.reduce(0.0) { $0 + Self.wavDurationSeconds($1) }
        VoiceLog.log("segment received reason=\(reason); pending speech=\(String(format: "%.1f", totalSeconds))s (need \(Int(Self.minSegmentSeconds))s)")

        cancelPendingForceFlush()

        switch reason {
        case .silenceDetected:
            vad.stop()
            state = .waiting
            listeningLabelToken &+= 1
            cancelTipCycle()
        recordingTipIndex = 0
            VoiceModePreference.shared.isCapturing = false
            cancelTotalRecordingTimer()

            guard totalSeconds >= Self.minSegmentSeconds else {
                VoiceLog.log("silence auto-stop: below min threshold, discarding \(String(format: "%.1f", totalSeconds))s")
                pendingSegments.removeAll(keepingCapacity: true)
                // [T-voice-input-failure-feedback] (#134) Speaking under
                // minSegmentSeconds then falling silent used to discard the
                // audio with no UI change at all — the single likeliest cause of
                // "I tapped the mic, said something, and got nothing".
                // Only speak up if the user actually produced some audio;
                // a bare mic-open/mic-close with ~zero capture is not a failure.
                if totalSeconds > 0.3 { report(.tooShort(seconds: totalSeconds)) }
                return
            }
            #if DEBUG
            noteMergeContext(count: pendingSegments.count, reason: reason)
            #endif
            let merged = Self.mergeWavSegments(pendingSegments)
            pendingSegments.removeAll(keepingCapacity: true)
            transcribeMerged(merged)

        case .maxLengthReached:
            #if DEBUG
            noteMergeContext(count: pendingSegments.count, reason: reason)
            #endif
            let merged = Self.mergeWavSegments(pendingSegments)
            pendingSegments.removeAll(keepingCapacity: true)
            transcribeMerged(merged)

        case .manualFlush:
            guard totalSeconds >= Self.minSegmentSeconds else {
                schedulePendingForceFlush()
                return
            }
            #if DEBUG
            noteMergeContext(count: pendingSegments.count, reason: reason)
            #endif
            let merged = Self.mergeWavSegments(pendingSegments)
            pendingSegments.removeAll(keepingCapacity: true)
            transcribeMerged(merged)
        }
    }

    #if DEBUG
    /// Stash the VAD merge context for the debug capture, read back inside
    /// `transcribeAudio`. DEBUG-only — the whole voice-input capture feature is
    /// compiled out of Release. [T-debug-voice-input-capture]
    private func noteMergeContext(count: Int, reason: SegmentEndReason?) {
        lastMergeSegmentCount = count
        lastMergeEndReason = reason.map { "\($0)" }
    }
    #endif

    // MARK: - Total Recording Cap

    private func startTotalRecordingTimer() {
        totalRecordingTimer?.invalidate()
        totalRecordingTimer = Timer.scheduledTimer(withTimeInterval: Self.maxTotalRecordingSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.vad.isRunning else { return }
                VoiceLog.log("total recording cap (\(Int(Self.maxTotalRecordingSeconds))s) reached — full auto-stop")
                self.vad.flush()
                DispatchQueue.main.async { [weak self] in self?.flushPendingSegments() }
                self.vad.stop()
                self.state = .waiting
                self.listeningLabelToken &+= 1
                self.cancelTipCycle()
                self.recordingTipIndex = 0
                VoiceModePreference.shared.isCapturing = false
                self.totalRecordingTimer = nil
            }
        }
    }

    private func cancelTotalRecordingTimer() {
        totalRecordingTimer?.invalidate()
        totalRecordingTimer = nil
    }

    // MARK: - Network Error Retry

    private static func isTransientNetworkError(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return false }
        switch nsError.code {
        case NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet,
             NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
             NSURLErrorDNSLookupFailed:
            return true
        default:
            return false
        }
    }

    /// Retry precisely the clip shown, even if another action has changed the queue.
    func retryFailedUtterance(id: UUID, draft: Binding<String>?) {
        guard let first = failedUtterances.first, first.id == id else { return }
        // transcribeAudio drops audio while the transcript editor is open;
        // keep the utterance queued instead of losing it on a retry tap.
        guard !isEditingTranscript else {
            report(.droppedWhileEditing)
            return
        }
        failedUtterances.removeFirst()
        notice = nil
        if let draft, !inlineActive {
            inlineDraft = draft
            setTranscript(draft.wrappedValue)
            inlineEditorRevealed = false
            inlineActive = true
        }
        transcribeError = nil
        VoiceLog.log("[voice-failure] retry requested (\(String(format: "%.1f", first.seconds))s)")
        transcribeAudio(first.audio)
    }

    func discardFailedUtterance(id: UUID) {
        guard let first = failedUtterances.first, first.id == id else { return }
        failedUtterances.removeFirst()
        if failedUtterances.isEmpty { transcribeError = nil }
        finishInlineIfIdle()
        VoiceLog.log("[voice-failure] discarded by user (\(String(format: "%.1f", first.seconds))s)")
    }

    private func schedulePendingForceFlush() {
        cancelPendingForceFlush()
        pendingFlushTimer = Timer.scheduledTimer(withTimeInterval: Self.pendingForceFlushSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.pendingSegments.isEmpty else { return }
                VoiceLog.log("pending held \(Int(Self.pendingForceFlushSeconds))s with no new speech — force-flushing")
                self.flushPendingSegments()
            }
        }
    }

    private func cancelPendingForceFlush() {
        pendingFlushTimer?.invalidate()
        pendingFlushTimer = nil
    }

    /// Flush whatever sub-threshold audio is pending NOW (e.g. on pause / send),
    /// regardless of the 5 s minimum, so trailing speech isn't lost.
    private func flushPendingSegments() {
        VoiceLog.log("flushPendingSegments: \(pendingSegments.count) pending, total bytes=\(pendingSegments.reduce(0) { $0 + $1.count })")
        cancelPendingForceFlush()
        guard !pendingSegments.isEmpty else { return }
        #if DEBUG
        noteMergeContext(count: pendingSegments.count, reason: nil)
        #endif
        let merged = Self.mergeWavSegments(pendingSegments)
        pendingSegments.removeAll(keepingCapacity: true)
        transcribeMerged(merged)
    }

    /// [T-voice-input-failure-feedback] (#144) Send a merged utterance, or say
    /// so when the merge produced nothing.
    ///
    /// `mergeWavSegments` returns nil when every segment is header-only (≤44
    /// bytes). All four call sites used to be a bare `if let merged { … }` with
    /// no `else`, so that outcome discarded the utterance in total silence.
    private func transcribeMerged(_ merged: Data?) {
        guard let merged else {
            abandonFinishForSend(.transcriptionFailed)
            report(.noSpeechRecognized)
            finishInlineIfIdle()
            return
        }
        transcribeAudio(merged)
    }

    /// Transcribe ONE (possibly merged) utterance. The VAD engine keeps running
    /// the whole time, so while this is transcribed the next utterance is still
    /// captured. Commit only the contiguous prefix in capture order.
    private func transcribeAudio(_ audioData: Data) {
        guard !audioData.isEmpty else { return }
        // While the user hand-edits the transcript, drop new speech so it can't
        // overwrite their corrections.
        if isEditingTranscript { return }

        // Do NOT change `state` here. Transcription runs in the background while
        // the mic keeps capturing, so the button's visual must keep following the
        // CAPTURE state (waveform while recording), not the recognition state.
        // Only an explicit pause (user taps the mic) changes the visual.
        let feedTs = ProcessInfo.processInfo.systemUptime
        let feedDur = VoiceInputViewModel.wavDurationSeconds(audioData)
        VoiceLog.log(String(format: "feed inference | ts=%.3f dur=%.3fs bytes=%d", feedTs, feedDur, audioData.count))
        // Pass the resolved entry's model id EXPLICITLY: without it the
        // multipart body fell back to defaultVoiceInputModel() ("whisper-1"),
        // so the model the user picked never reached the request — an
        // OpenAI-compatible ASR server (Speaches etc.) then resolved the
        // "whisper-1" alias to a model it may not have installed → 404.
        // System ASR: translate the selected Online/Offline model into the
        // on-device flag (nil = auto → provider prefers on-device when supported).
        // Ignored by cloud ASR providers.
        let onDevice: Bool?
        switch VoiceProviderResolver.resolvedSystemInputMode() {
        case .offline: onDevice = true
        case .online:  onDevice = false
        case .auto:    onDevice = nil
        }

        #if DEBUG
        // [T-debug-voice-input-capture] Snapshot the EXACT payload audio about to
        // be sent to the ASR model — the final request.audioData, not a VAD
        // intermediate. Bounded ring (≤5), in-memory only, read via
        // debug.voiceInputs. One lock-guarded append; does not touch the realtime
        // capture/transcription path.
        VoiceInputCapture.shared.record(
            audioData: audioData,
            model: selectedInputEntry?.model.id,
            language: language,
            onDeviceRecognition: onDevice,
            vadSegmentCount: lastMergeSegmentCount,
            vadEndReason: lastMergeEndReason,
            vadRunningDuration: vad.runningDuration
        )
        #endif

        let generation = transcriptGeneration
        let sequence = transcriptOrder.reserve()
        let entry = selectedInputEntry
        let tinyASR = inputProvider as? TinyASRVoiceProvider
        let requestLanguage = language
        let requestID = UUID()
        pendingTranscriptionTasks[requestID] = Task { [weak self] in
            guard let self else { return }
            var accepted: String?
            defer {
                // Failure, cancellation and empty results must also close their
                // slot, otherwise a later success would wait forever.
                if generation == self.transcriptGeneration,
                   let ready = self.transcriptOrder.finish(sequence, text: accepted) {
                    self.appendTranscript(ready)
                }
                if self.pendingTranscriptionTasks.removeValue(forKey: requestID) != nil {
                    self.finishInlineIfIdle()
                }
            }
            let text: String
            do {
                try Task.checkCancellation()
                text = try await self.transcribe(audioData: audioData, entry: entry,
                                                 language: requestLanguage, onDevice: onDevice, tinyASR: tinyASR)
                guard !Task.isCancelled, generation == self.transcriptGeneration else { return }
                VoiceLog.log("transcript: \"\(text)\"")
                self.transcribeError = nil
            } catch {
                guard !Task.isCancelled, generation == self.transcriptGeneration else { return }
                self.abandonFinishForSend(.transcriptionFailed)
                if error is CancellationError { return }
                VoiceLog.log("ERROR transcription failed: \(error.localizedDescription)")
                self.logger.error("Transcription failed: \(error.localizedDescription)")
                self.transcribeError = error.localizedDescription
                let failure: VoiceInputFailure = error is NoUsableASRProviderError
                    ? .noUsableProvider
                    : .transcribeFailed(error.localizedDescription)
                // The retry row owns the failed recording. Avoid a second notice.
                self.report(failure, silent: true)
                self.failedUtterances.append(FailedUtterance(
                    audio: audioData, seconds: feedDur, reason: error.localizedDescription))
                return
            }
            if self.isEditingTranscript {
                self.report(.droppedWhileEditing)
            } else if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.abandonFinishForSend(.transcriptionFailed)
                self.report(.noSpeechRecognized)
            } else {
                accepted = text
            }
        }
    }

    private func appendTranscript(_ text: String) {
        guard !isEditingTranscript else { return }
        let base = inlineDraft?.wrappedValue ?? transcript
        // A keystroke can arrive before SwiftUI delivers onChange.
        if base != transcript { inlineTextChanged(base) }
        if inlineActive { inlineHasResult = true }
        transcript = base.isEmpty ? text : base + " " + text
        inlineDraft?.wrappedValue = transcript
        VoiceLog.log("UI update: text=\"\(transcript)\"")
        onTranscript?(transcript)
    }

    /// A failed request stays on the selected model. Only a manual skip
    /// switches this recording to system recognition.
    private func transcribe(audioData: Data, entry: ModelEntry?, language: String,
                            onDevice: Bool?, tinyASR: TinyASRVoiceProvider?) async throws -> String {
        if let entry {
            guard let provider = VoiceProviderResolver.inputProvider(for: entry) else {
                throw NoUsableASRProviderError()
            }
            let request = VoiceInputRequest(audioData: audioData, model: entry.model.id,
                                            language: language, resolvedModel: entry.model,
                                            onDeviceRecognition: onDevice)
            do {
                return try await asrAttempts.run(label: entry.model.displayName,
                                                 nextEntryId: VoiceProviderResolver.systemEntryId,
                                                 canSkip: true) {
                    try await provider.transcribe(request).text
                }
            } catch is SkippableASRAttempts.Skipped {
                try Task.checkCancellation()
            }
        }
        let request = VoiceInputRequest(audioData: audioData, model: nil, language: language,
                                        resolvedModel: nil, onDeviceRecognition: onDevice)
        if let tinyASR { return try await tinyASR.transcribe(request).text }
        // A manually skipped cloud request may be the first use of Apple Speech.
        guard await SystemVoiceProvider.ensureSpeechAuthorization() else {
            throw VoiceProviderError.unsupported("Speech recognition permission not granted")
        }
        try Task.checkCancellation()
        return try await SystemVoiceProvider.shared.transcribe(request).text
    }

    func skipStalledTranscription() {
        guard !asrAttempts.skipStalled().isEmpty else { return }
        selectedInputEntry = nil
        inputProvider = SystemVoiceProvider.shared
        let nextName = AppLocalized("System speech recognition",
                                    comment: "Built-in speech recognition after a manual skip")
        VoiceLog.log("ASR stall: skip → next segments start on \(nextName)")
        notice = Notice(message: AppLocalized("Retrying with \(nextName)",
                                             comment: "Voice ASR: the next model after skipping a stalled model"),
                        symbol: "forward.end.fill")
    }

    func cancelTranscription() {
        // [T-voice-send-lock] Cancelling the transcription a send is waiting
        // for cancels that send too. Before, the wait saw "nothing in flight"
        // and sent whatever text was already there.
        abandonFinishForSend(.cancelled)
        for task in pendingTranscriptionTasks.values { task.cancel() }
        pendingTranscriptionTasks.removeAll()
        transcriptGeneration &+= 1
        VoiceLog.log("transcription cancelled by user tap")
    }

    /// After a send: clear the accumulated transcript and STOP capturing. The
    /// user stays in voice mode (the inline panel remains), but the mic is no
    /// longer listening — they tap the mic again to dictate the next message.
    func clearAndRearm() {
        // [T-voice-send-lock] Normally the wait has just ended (this runs after
        // the send). If something clears the panel while one is pending, the
        // send it was waiting to make no longer has its text.
        notice = nil
        if inlineActive || retryPrompt != nil {
            leaveInline()
            transcript = ""
            return
        }
        abandonFinishForSend(.cancelled)
        // Invalidate any in-flight transcription so a late result can't refill the
        // field after the send (residual-text bug).
        transcriptGeneration &+= 1
        transcript = ""
        if isEditingTranscript { VoiceLog.log("[voice-edit-site] clearAndRearm(send) true→false") }
        isEditingTranscript = false
        // The message was sent — drop any sub-threshold audio still pending so it
        // doesn't transcribe into the next (now-empty) composition.
        cancelPendingForceFlush()
        pendingSegments.removeAll(keepingCapacity: true)
        // Stop the mic on send (and cancel idle/background timers via stopListening).
        if vad.isRunning { stopListening() }
        speechAwaitingSegment = false
        state = .waiting
        // Signal the inline view to collapse to compact mode after a send.
        collapseAfterSendToken &+= 1
    }

    // MARK: - Inline editing

    /// Enter keyboard-edit mode: pause VAD so manual edits aren't overwritten.
    func beginEditing() {
        // [T-voice-bg-fg-gap] Idempotency guard + site log. The only caller is
        // the read-only transcript's double-tap, but the device-log flap
        // (isEditingTranscript true→false→true, 12:12:41→43) needs every entry
        // attributed before it can be pinned.
        guard !isEditingTranscript else {
            VoiceLog.log("[voice-edit-site] beginEditing() ignored — already editing")
            return
        }
        // [T-voice-send-lock] Editing takes a pending send back: the text is
        // about to change under it.
        abandonFinishForSend(.textEdited)
        VoiceLog.log("[voice-edit-site] beginEditing(double-tap) false→true state=\(state)")
        isEditingTranscript = true
        // [voice-correction §5] Snapshot the pre-edit text. Whatever the user changes from
        // here is the training signal — see endEditing.
        editSnapshot = transcript
        vad.stop()
        state = .result
        // Capture paused — reply TTS may resume.
        VoiceModePreference.shared.isCapturing = false
    }

    /// Leave keyboard-edit mode and resume listening.
    func endEditing(resume: Bool) {
        if isEditingTranscript { VoiceLog.log("[voice-edit-site] endEditing(resume:\(resume)) true→false") }
        isEditingTranscript = false
        let before = editSnapshot
        let after = transcript
        editSnapshot = ""

        if resume {
            state = .waiting
            startVAD()   // the user's "resume recording" must happen NOW…
        }

        // …and the learning happens entirely off this call stack (design §12.2). Diff,
        // segmentation and the SQLite write all run in the detached task; nothing above
        // waits on any of it, and a failure in here can't reach the UI.
        //
        // Promoted from #if DEBUG to
        // production: persistence is opt-in — recordEdit's write layer is
        // gated on VoiceCorrectionCollectionConsent (default OFF, one-time
        // prompt + Settings → Permissions toggle), so without consent this
        // call is a no-op.
        if before != after, !before.isEmpty, !after.isEmpty {
            let locale = PhoneticNormalizerRegistry.normalizedLocaleKey(language)
            Task.detached(priority: .utility) {
                await VoiceCorrectionRecorder.shared.recordEdit(before: before, after: after, locale: locale)
            }
        }
    }

    /// Sync external (input-box) edits back into the transcript.
    func setTranscript(_ text: String) {
        // [T-voice-send-lock] Text changed from outside the recogniser.
        if text != transcript { abandonFinishForSend(.textEdited) }
        transcript = text
    }

    /// Delete the last character of the transcript (backspace).
    func deleteLastCharacter() {
        abandonFinishForSend(.textEdited)   // [T-voice-send-lock]
        guard !transcript.isEmpty else { return }
        transcript.removeLast()
    }

    /// Clear the whole transcript (the "clear all" affordance).
    func clearTranscript() {
        abandonFinishForSend(.textEdited)   // [T-voice-send-lock]
        guard !transcript.isEmpty else { return }
        transcript = ""
    }
}

// MARK: - VoiceActivityDelegate

extension VoiceInputViewModel: @preconcurrency VoiceActivityDelegate {
    func voiceActivityDidStart() {
        VoiceLog.log("delegate voiceActivityDidStart (state=\(state), editing=\(isEditingTranscript))")
        // Ignore detected speech while the user is hand-editing the transcript.
        guard !ignoresLateInlineAudio, !isEditingTranscript, vad.isRunning else { return }
        state = .recording
        speechAwaitingSegment = true
        // Speech detected — push the no-speech idle deadline back out.
        resetIdleTimer()
    }

    func voiceActivityDidEnd(audioData: Data, reason: SegmentEndReason) {
        guard !ignoresLateInlineAudio else { return }
        handleSegment(audioData, reason: reason)
    }

    func voiceActivityDidUpdate(pcmData: Data) {
        guard !ignoresLateInlineAudio, vad.isRunning else { return }
        waveformState.update(Self.computeWaveformLevels(from: pcmData))
    }

    /// Capture was interrupted (call/Siri/route) and couldn't auto-resume — reset
    /// to idle so the mic button reflects "stopped" instead of a frozen waveform.
    func voiceActivityInterrupted() {
        // Flush any audio captured before the interruption, then return to idle.
        guard !ignoresLateInlineAudio else { return }
        flushPendingSegments()
        state = .waiting
        listeningLabelToken &+= 1
        cancelTipCycle()
        recordingTipIndex = 0
        cancelIdleTimer()
        backgroundTimer?.invalidate(); backgroundTimer = nil
        VoiceModePreference.shared.isCapturing = false
        startError = AppLocalized("Recording was interrupted — tap the mic to resume", comment: "Voice capture interrupted")
    }

    private static func computeWaveformLevels(from pcmData: Data) -> [Float] {
        let count = 20
        return pcmData.withUnsafeBytes { bytes -> [Float] in
            let samples = bytes.bindMemory(to: Float.self)
            var levels = Array(repeating: Float(0.04), count: count)
            guard !samples.isEmpty else { return levels }
            for i in 0..<count {
                let start = i * samples.count / count
                let end = (i + 1) * samples.count / count
                guard end > start else { continue }
                var sum: Float = 0
                for j in start..<end { sum += samples[j] * samples[j] }
                let rms = sqrtf(sum / Float(end - start))
                levels[i] = max(0.04, sqrtf(min(1, rms * 14)) * 0.95)
            }
            return levels
        }
    }

    // MARK: - WAV helpers (duration / merge for the 5 s speech gate)

    /// Standard 44-byte PCM WAV header size used by both the VAD library output
    /// and our own flush encoder.
    private static let wavHeaderSize = 44

    /// Approximate duration (seconds) of a 16-bit-PCM WAV by reading its header.
    static func wavDurationSeconds(_ wav: Data) -> Double {
        guard wav.count > wavHeaderSize else { return 0 }
        // byteRate is at offset 28 (little-endian UInt32).
        let byteRate = wav.withUnsafeBytes { ptr -> UInt32 in
            ptr.loadUnaligned(fromByteOffset: 28, as: UInt32.self)
        }
        guard byteRate > 0 else { return 0 }
        let dataBytes = Double(wav.count - wavHeaderSize)
        return dataBytes / Double(UInt32(littleEndian: byteRate))
    }

    /// Merge several 16-bit-PCM WAVs (assumed same format) into one by keeping the
    /// first header, concatenating PCM bodies, and fixing the size fields.
    static func mergeWavSegments(_ segments: [Data]) -> Data? {
        let valid = segments.filter { $0.count > wavHeaderSize }
        guard let first = valid.first else { return nil }
        if valid.count == 1 { return first }

        var out = first.prefix(wavHeaderSize) + first.suffix(from: wavHeaderSize)
        for seg in valid.dropFirst() {
            out.append(seg.suffix(from: wavHeaderSize))
        }
        // Patch RIFF chunk size (offset 4) and data chunk size (offset 40).
        let dataSize = UInt32(out.count - wavHeaderSize)
        let riffSize = UInt32(out.count - 8)
        func patch(_ value: UInt32, at offset: Int) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { src in
                for i in 0..<4 { out[offset + i] = src[i] }
            }
        }
        patch(riffSize, at: 4)
        patch(dataSize, at: 40)
        return out
    }
}

/// One queue per transcript generation. An empty slot marks a failed or
/// abandoned request so later clips can still be committed.
struct VoiceTranscriptOrder {
    private var issued = 0
    private var next = 0
    private var completed: [Int: String] = [:]

    mutating func reserve() -> Int {
        defer { issued += 1 }
        return issued
    }

    mutating func finish(_ sequence: Int, text: String?) -> String? {
        completed[sequence] = text ?? ""
        var ready: [String] = []
        while let piece = completed.removeValue(forKey: next) {
            if !piece.isEmpty { ready.append(piece) }
            next += 1
        }
        return ready.isEmpty ? nil : ready.joined(separator: " ")
    }
}

// MARK: - Recognition languages

enum VoiceLanguages {
    struct Option: Identifiable, Hashable {
        let code: String       // full recognizer locale id, e.g. "zh-CN", "en-US"
        let label: String      // localized display name, e.g. "中文（中国）"
        let shortLabel: String // compact chip, e.g. "中", "EN"
        var id: String { code }
    }

    /// Persisted last-picked language (full locale id). Empty until the user
    /// chooses one, in which case `lastUsed` falls back to the system default.
    static let lastUsedKey = "voice.recognition.lastLanguage"
    static var lastUsed: String {
        get {
            let saved = UserDefaults.standard.string(forKey: lastUsedKey) ?? ""
            // Only honour a saved value that's still a supported recognizer
            // locale; otherwise fall back to the system-preferred default.
            if !saved.isEmpty, supportedIds.contains(saved) { return saved }
            return systemDefault
        }
        set { UserDefaults.standard.set(newValue, forKey: lastUsedKey) }
    }

    // Keep TinyASR choices available even when Apple Speech has no locale
    // to offer. Both the settings picker and the voice panel use this list.
    private static var supportedIds: Set<String> {
        let local = ["zh-CN", "zh-TW", "zh-HK", "en-US", "es-ES", "it-IT", "pt-PT",
                     "ja-JP", "ko-KR", "fr-FR", "de-DE", "ru-RU", "uk-UA"]
        return Set(SFSpeechRecognizer.supportedLocales().map(\.identifier)).union(local)
    }

    /// Candidate languages, ordered: the user's SYSTEM-PREFERRED languages first
    /// (each mapped to the closest supported recognizer locale), then every other
    /// supported recognizer locale. So the picker leads with what the user set in
    /// iOS Settings, then offers the rest.
    static var options: [Option] {
        let supported = supportedIds.sorted()
        var seen = Set<String>()
        var out: [Option] = []

        // 1) System-preferred languages, matched to a supported recognizer locale.
        for pref in Locale.preferredLanguages {
            guard let id = bestSupportedMatch(for: pref, in: supported),
                  !seen.contains(id) else { continue }
            seen.insert(id)
            out.append(option(for: id))
        }

        // 2) Everything else the recognizer supports.
        for id in supported where !seen.contains(id) {
            seen.insert(id)
            out.append(option(for: id))
        }

        if out.isEmpty { out = [option(for: "en-US")] }
        return out
    }

    /// First system-preferred language that maps to a supported recognizer locale.
    static var systemDefault: String {
        let supported = SFSpeechRecognizer.supportedLocales().map(\.identifier)
        for pref in Locale.preferredLanguages {
            if let id = bestSupportedMatch(for: pref, in: supported) { return id }
        }
        return supported.contains("en-US") ? "en-US" : (supported.sorted().first ?? "en-US")
    }

    /// Map a preferred-language id (e.g. "zh-Hans-CN", "en") to the best matching
    /// supported recognizer locale id (exact > region-agnostic > script-agnostic).
    private static func bestSupportedMatch(for preferred: String, in supported: [String]) -> String? {
        let loc = Locale(identifier: preferred)
        // Exact identifier hit.
        if supported.contains(where: { $0.caseInsensitiveCompare(preferred) == .orderedSame }) {
            return supported.first { $0.caseInsensitiveCompare(preferred) == .orderedSame }
        }
        // language+region (drops script), e.g. zh-Hans-CN -> zh-CN.
        if let lang = loc.language.languageCode?.identifier {
            if let region = loc.region?.identifier {
                let target = "\(lang)-\(region)"
                if let hit = supported.first(where: { $0.caseInsensitiveCompare(target) == .orderedSame }) {
                    return hit
                }
            }
            // language-only prefix, e.g. "en" -> first "en-*".
            if let hit = supported.first(where: { $0.lowercased().hasPrefix(lang.lowercased() + "-") || $0.caseInsensitiveCompare(lang) == .orderedSame }) {
                return hit
            }
        }
        return nil
    }

    static func option(for code: String) -> Option {
        let loc = Locale(identifier: code)
        let current = Locale.current
        // Prefer the full localized locale name (e.g. "中文（中国）"); fall back to
        // the bare language name, then the raw code.
        let name = current.localizedString(forIdentifier: code)
            ?? loc.language.languageCode.map { current.localizedString(forLanguageCode: $0.identifier) ?? $0.identifier }
            ?? code
        let primary = loc.language.languageCode?.identifier ?? String(code.prefix(2))
        let short = primary == "zh" ? "中"
            : primary == "ja" ? "日"
            : primary == "ko" ? "한"
            : String(primary.prefix(2)).uppercased()
        return Option(code: code, label: name, shortLabel: short)
    }
}

// MARK: - [T-voice-asr-stall-skip] User-skippable ASR attempts

// [T-voice-asr-stall-skip] BEGIN skippable-asr-attempts
/// Runs single ASR attempts so the user can abandon one that hangs.
///
/// A cloud ASR call can sit for a long time without failing — a half-dead
/// connection, an inference server that accepted the upload and went quiet —
/// and the existing fail-over only advances when an attempt THROWS. So an
/// attempt that is still running after `stallThreshold` is marked stalled
/// (only when there is somewhere to go next), and `skipStalled()` ends the
/// wait for it immediately.
///
/// Skipping does not rely on the provider honouring cancellation: the caller's
/// wait is resumed with `Skipped` right away, and the provider's own work is
/// cancelled as a courtesy. A provider that ignores cancellation keeps running
/// in the background and its late result is discarded.
///
/// Main-actor only, and UIKit-free so the standalone test can compile it.
@MainActor
final class SkippableASRAttempts {
    /// Thrown into the waiting caller when the user skips a stalled attempt.
    struct Skipped: Error {}

    private final class Attempt {
        let label: String
        /// Where a skip should send the NEXT segments (nil = no preference).
        let nextEntryId: String?
        let canSkip: Bool
        var continuation: CheckedContinuation<String, Error>?
        var work: Task<Void, Never>?
        var stallTimer: Task<Void, Never>?
        init(label: String, nextEntryId: String?, canSkip: Bool) {
            self.label = label
            self.nextEntryId = nextEntryId
            self.canSkip = canSkip
        }
        /// Resume the waiting caller exactly once, whichever side gets here first.
        func finish(_ result: Result<String, Error>) {
            guard let c = continuation else { return }
            continuation = nil
            stallTimer?.cancel()
            c.resume(with: result)
        }
    }

    let stallThreshold: TimeInterval
    /// Called with the new value whenever "any attempt is stalled" flips.
    var onStallChange: ((Bool) -> Void)?
    var log: ((String) -> Void)?

    private var live: [UUID: Attempt] = [:]
    private var stalled: Set<UUID> = [] {
        didSet {
            let now = !stalled.isEmpty
            if now != !oldValue.isEmpty { onStallChange?(now) }
        }
    }

    var hasStalled: Bool { !stalled.isEmpty }

    init(stallThreshold: TimeInterval) {
        self.stallThreshold = stallThreshold
    }

    /// Run one attempt. Returns its text, or throws its error, `Skipped`, or
    /// `CancellationError` when the calling task is cancelled.
    func run(label: String,
             nextEntryId: String?,
             canSkip: Bool,
             _ operation: @escaping () async throws -> String) async throws -> String {
        let id = UUID()
        let attempt = Attempt(label: label, nextEntryId: nextEntryId, canSkip: canSkip)
        live[id] = attempt
        defer {
            live[id] = nil
            stalled.remove(id)
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
                attempt.continuation = cont
                attempt.work = Task { @MainActor in
                    do {
                        let text = try await operation()
                        attempt.finish(.success(text))
                    } catch {
                        attempt.finish(.failure(error))
                    }
                }
                guard canSkip else { return }
                let threshold = stallThreshold
                attempt.stallTimer = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(threshold * 1_000_000_000))
                    guard !Task.isCancelled, let self, attempt.continuation != nil,
                          self.live[id] != nil else { return }
                    self.log?("ASR stall: \(attempt.label) has no result after \(Int(threshold))s — offering skip")
                    self.stalled.insert(id)
                }
            }
        } onCancel: {
            Task { @MainActor in
                attempt.work?.cancel()
                attempt.finish(.failure(CancellationError()))
            }
        }
    }

    /// Abandon every stalled attempt. Returns the `nextEntryId` of each one
    /// skipped, in no particular order (empty when nothing was stalled).
    @discardableResult
    func skipStalled() -> [String?] {
        var nexts: [String?] = []
        for id in stalled {
            guard let attempt = live[id] else { continue }
            log?("ASR stall: user skipped \(attempt.label)")
            nexts.append(attempt.nextEntryId)
            attempt.work?.cancel()
            attempt.finish(.failure(Skipped()))
        }
        stalled.removeAll()
        return nexts
    }
}
// [T-voice-asr-stall-skip] END skippable-asr-attempts
