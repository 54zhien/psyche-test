import AVFoundation
import SwiftUI

struct EnhancedBackgroundSettingsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var keepAlive = BackgroundKeepAliveManager.shared
    @State private var systemActivitiesEnabled = AgentLiveActivityManager.systemActivitiesEnabled
    @ObservedObject private var deepLink = DeepLinkCoordinator.shared
    /// [T-settings-focus-highlight] Focus directives consumed once from the
    /// deep-link coordinator (parsing lives in DeepLinkCoordinator). Each row
    /// asks `DeepLinkCoordinator.shouldFocus(_:current:in:)` whether to show its
    /// yellow border; because it reads the live toggle value the border clears
    /// reactively once the row reaches the expected state.
    @State private var focus: [String: Bool?] = [:]

    private func shouldFocus(_ key: String, current: Bool) -> Bool {
        DeepLinkCoordinator.shouldFocus(key, current: current, in: focus)
    }

    var body: some View {
        PsycheSettingsScrollPage {
            SettingsKeepAwakeSection()

            PsycheSettingsSection("Background") {
                Toggle("Enhanced Background Execution", isOn: $keepAlive.enhancedBackgroundEnabled)
                    .settingsSwitchTint()
                    .settingsControlRow()
                    .focusHighlight(shouldFocus("enhancedBackgroundExecution", current: keepAlive.enhancedBackgroundEnabled), reduceMotion: reduceMotion)
                Text("Keeps tasks running in the background and enables background speech.")
                    .settingsFooter()

                // [T-bka-continued-setting] iOS 26+ only (BGContinuedProcessingTask).
                // Shown whatever Enhanced Background says: the task is the
                // fallback keep-alive exactly when that (or Background Speak) is
                // off, so the switch must be reachable then too.
                if #available(iOS 26.0, *) {
                    PsycheSettingsDivider().padding(.top, PsycheSpacing.md)
                    Toggle("Prefer Continued Background Processing (iOS 26+)", isOn: $keepAlive.continuedProcessingPreferred)
                        .settingsSwitchTint()
                        .settingsControlRow()
                        .focusHighlight(shouldFocus("continuedProcessingPreferred", current: keepAlive.continuedProcessingPreferred), reduceMotion: reduceMotion)
                    Text("Shows task status to keep background work active.")
                        .settingsFooter()
                }
            }

            PsycheSettingsSection("Notifications", footer: "Hides chat content in notifications and Live Activities.") {
                // [T-ipad16-liveactivity-restore-crash] Hidden on devices where
                // Live Activities don't exist (iPad < iPadOS 17, iOS-on-Mac,
                // failed runtime probe) — the switch would do nothing there, and
                // GH#82 showed this device class is exactly where ActivityKit
                // must never be touched.
                if AgentLiveActivityManager.isLiveActivitySupported {
                    Toggle("Live Activity", isOn: $keepAlive.liveActivityEnabled)
                        .settingsSwitchTint()
                        .settingsControlRow()
                        .focusHighlight(shouldFocus("liveActivityEnabled", current: keepAlive.liveActivityEnabled), reduceMotion: reduceMotion)
                    if keepAlive.liveActivityEnabled && !AgentLiveActivityManager.widgetInstalled {
                        Text("The Live Activity widget is missing. Keep the widget extension when signing Psyche.")
                            .settingsFooter()
                    } else if keepAlive.liveActivityEnabled && !systemActivitiesEnabled {
                        Text("Live Activities are turned off for Psyche in iOS Settings.")
                            .settingsFooter()
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .settingsControlRow()
                    } else {
                        Text("Shows task progress on the Lock Screen and Dynamic Island.")
                            .settingsFooter()
                    }
                    PsycheSettingsDivider().padding(.top, PsycheSpacing.md)
                }

                Toggle("Task Notifications", isOn: $keepAlive.backgroundNotificationsEnabled)
                    .settingsSwitchTint()
                    .settingsControlRow()
                PsycheSettingsDivider()

                // Display name only — the persisted key stays
                // `liveActivityPrivacyMode` so existing installs keep their setting.
                Toggle("Task Status Privacy", isOn: $keepAlive.liveActivityPrivacyMode)
                    .settingsSwitchTint()
                    .settingsControlRow()
            }

            PsycheSettingsSection("Advanced", footer: "Lets the agent keep working in the background and keeps the task Live Activity refreshing in real time. Uses coarse, low-accuracy location only as a background heartbeat — it does not track or store your precise location.") {
                Toggle("Background Speak", isOn: $keepAlive.backgroundSpeakEnabled)
                    .settingsSwitchTint()
                    .settingsControlRow()
                    .focusHighlight(shouldFocus("backgroundSpeakEnabled", current: keepAlive.backgroundSpeakEnabled), reduceMotion: reduceMotion)
                PsycheSettingsDivider()
                Toggle("Location Tracking", isOn: $keepAlive.locationTrackingEnabled)
                    .settingsSwitchTint()
                    .onChange(of: keepAlive.locationTrackingEnabled) { enabled in
                        if enabled && keepAlive.locationAuthStatus == .notDetermined {
                            keepAlive.requestLocationPermission()
                        }
                    }
                    .settingsControlRow()
                    .focusHighlight(shouldFocus("locationTrackingEnabled", current: keepAlive.locationTrackingEnabled), reduceMotion: reduceMotion)
            }

            PsycheSettingsSection("Status", footer: "How long the app can keep working after moving to the background. Without any keep-alive mechanism, iOS suspends apps after roughly 30 seconds; enabling Location Tracking (and granting location permission) or Background Speak extends this for the duration of a task.") {
                // Shows the app's background
                // SURVIVAL CAPABILITY tier, not whether a task is running:
                // ~30s system grace by default, long-lived when the location
                // heartbeat and/or background audio leg is enabled.
                HStack {
                    Text("Keep-Alive")
                    Spacer()
                    switch keepAlive.survivalTier {
                    case .short:
                        Text("Short-Lived (~30s)")
                            .foregroundColor(.secondary)
                    case .extended(let location, let audio):
                        HStack(spacing: 4) {
                            Circle()
                                .fill(PsycheColors.connectionReady)
                                .frame(width: PsycheSpacing.sm, height: PsycheSpacing.sm)
                                .accessibilityHidden(true)
                            Text(extendedTierLabel(location: location, audio: audio))
                                .foregroundColor(PsycheColors.connectionReady)
                        }
                    }
                }
                .settingsControlRow()

                PsycheSettingsDivider()
                HStack {
                    Text("Location Permission")
                    Spacer()
                    Text(locationStatusText)
                        .foregroundColor(locationStatusColor)
                }
                .settingsControlRow()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            systemActivitiesEnabled = AgentLiveActivityManager.systemActivitiesEnabled
        }
        .navigationTitle("Background & Awake")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // [T-settings-focus-highlight] One-shot consume of the parsed focus
            // directives (parsing + decision live in DeepLinkCoordinator). Held
            // locally so a later plain navigation doesn't re-arm the borders.
            let consumed = deepLink.consumeFocus()
            if !consumed.isEmpty { focus = consumed }
            // This screen shows the
            // location-permission row, and the status is no longer read in the
            // manager's init (that IPC is what tripped the scene-create
            // watchdog). Refresh it here so the row is accurate even if this
            // view is somehow reached before setup() ran, and so it reflects a
            // permission the user changed in Settings.app while we were away.
            keepAlive.refreshLocationAuthStatus()
        }
    }

    // MARK: - Location Status

    /// Label for the extended tier naming the
    /// enabled keep-alive legs.
    private func extendedTierLabel(location: Bool, audio: Bool) -> String {
        switch (location, audio) {
        case (true, true): return AppLocalized("Extended (Location + Audio)", comment: "Keep-alive tier")
        case (true, false): return AppLocalized("Extended (Location)", comment: "Keep-alive tier")
        case (false, true): return AppLocalized("Extended (Audio)", comment: "Keep-alive tier")
        case (false, false): return AppLocalized("Extended (Continued Task)", comment: "Keep-alive tier")
        }
    }

    /// Localized location-permission status. These are consumed as
    /// `Text(locationStatusText)` — a String variable, which selects SwiftUI's
    /// VERBATIM initializer and performs no catalog lookup. So the localization
    /// has to happen here via `String(localized:)`; returning bare literals kept
    /// this row English in every language.
    private var locationStatusText: String {
        switch keepAlive.locationAuthStatus {
        case .notDetermined: return AppLocalized("Not Requested", comment: "Location permission status")
        case .restricted: return AppLocalized("Restricted", comment: "Location permission status")
        case .denied: return AppLocalized("Denied", comment: "Location permission status")
        case .authorizedWhenInUse: return AppLocalized("When In Use", comment: "Location permission status")
        case .authorizedAlways: return AppLocalized("Always", comment: "Location permission status")
        @unknown default: return AppLocalized("Unknown", comment: "Location permission status")
        }
    }

    private var locationStatusColor: Color {
        switch keepAlive.locationAuthStatus {
        case .authorizedAlways: return PsycheColors.connectionReady
        case .authorizedWhenInUse: return PsycheColors.statusWarningText
        case .denied, .restricted: return PsycheColors.statusErrorText
        default: return PsycheColors.textSecondary
        }
    }
}

/// Speech controls and voice selection, split into its own Settings destination
/// while sharing the existing keep-alive preferences and preview audio lifecycle.
struct VoiceSettingsView: View {
    @ObservedObject private var keepAlive = BackgroundKeepAliveManager.shared
    // [T-audio-session-preview]
    @StateObject private var previewPlayer = SpeechPreviewPlayer()

    var body: some View {
        PsycheSettingsScrollPage {
            TinyASRModelsSection()

            PsycheSettingsSection("Speech") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Rate")
                        Spacer()
                        Text(String(format: "%.2f", keepAlive.speechRate))
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                    Slider(
                        value: $keepAlive.speechRate,
                        in: AVSpeechUtteranceMinimumSpeechRate...AVSpeechUtteranceMaximumSpeechRate,
                        step: 0.05
                    )
                    .tint(PsycheColors.interactiveProgressFill)
                    .accessibilityLabel(Text("Rate"))
                }
                .settingsControlRow()

                PsycheSettingsDivider()
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Pitch")
                        Spacer()
                        Text(String(format: "%.1f", keepAlive.speechPitch))
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $keepAlive.speechPitch, in: 0.5...2.0, step: 0.1)
                        .tint(PsycheColors.interactiveProgressFill)
                        .accessibilityLabel(Text("Pitch"))
                }
                .settingsControlRow()

                PsycheSettingsDivider()
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Volume")
                        Spacer()
                        Text(String(format: "%.1f", keepAlive.speechVolume))
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $keepAlive.speechVolume, in: 0.0...1.0, step: 0.1)
                        .tint(PsycheColors.interactiveProgressFill)
                        .accessibilityLabel(Text("Volume"))
                }
                .settingsControlRow()
            }

            PsycheSettingsSection("Language") {
                voicePicker(label: "English Voice", language: "en", selection: $keepAlive.speechVoiceEn)
                    .settingsControlRow()
                PsycheSettingsDivider()
                voicePicker(label: "中文语音", language: "zh", selection: $keepAlive.speechVoiceZh)
                    .settingsControlRow()
            }

            PsycheSettingsSection {
                PsycheSettingsActionRow("Reset to Defaults") {
                    keepAlive.resetSpeechSettings()
                }
                PsycheSettingsDivider()
                PsycheSettingsActionRow("Preview", systemImage: nil) {
                    previewSpeech()
                }
            }
        }
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func voicePicker(label: String, language: String, selection: Binding<String>) -> some View {
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(language) }
            .sorted { $0.name < $1.name }

        HStack {
            Text(LocalizedStringKey(label))
                .foregroundStyle(PsycheColors.textPrimary)
            Spacer(minLength: PsycheSpacing.sm)
            Picker(LocalizedStringKey(label), selection: selection) {
                Text("System Default").tag("")
                ForEach(voices, id: \.identifier) { voice in
                    Text(voiceDisplayName(voice)).tag(voice.identifier)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .tint(PsycheColors.textSecondary)
        }
    }

    private func voiceDisplayName(_ voice: AVSpeechSynthesisVoice) -> String {
        let quality: String
        switch voice.quality {
        case .enhanced: quality = AppLocalized("Enhanced", comment: "Speech voice quality")
        case .premium: quality = AppLocalized("Premium", comment: "Speech voice quality")
        default: quality = ""
        }
        let suffix = quality.isEmpty ? "" : " (\(quality))"
        return "\(voice.name)\(suffix)"
    }

    private func previewSpeech() {
        let text = keepAlive.speechVoiceZh.isEmpty && keepAlive.speechVoiceEn.isEmpty
            ? "Hello, this is a speech preview."
            : {
                if !keepAlive.speechVoiceZh.isEmpty && keepAlive.speechVoiceEn.isEmpty {
                    return "你好，这是语音预览。"
                }
                return "Hello, this is a speech preview."
            }()
        let utterance = AVSpeechUtterance(string: text)
        let lang = text.range(of: "\\p{Han}", options: .regularExpression) != nil ? "zh-CN" : "en-US"
        utterance.voice = keepAlive.voiceForLanguage(lang)
        utterance.rate = keepAlive.speechRate
        utterance.pitchMultiplier = keepAlive.speechPitch
        utterance.volume = keepAlive.speechVolume
        previewPlayer.speak(utterance)
    }
}

private struct TinyASRModelsSection: View {
    @ObservedObject private var models = TinyASRModelManager.shared
    @AppStorage(VoiceLanguages.lastUsedKey) private var recognitionLanguage = VoiceLanguages.lastUsed

    var body: some View {
        PsycheSettingsSection(
            "Local Speech Recognition · TinyASR",
            footer: "TinyASR downloads the selected language on first use. If the model is unavailable, system recognition takes over and may send audio to Apple."
        ) {
            LabeledContent("Recognition language") {
                Picker("Recognition language", selection: $recognitionLanguage) {
                    ForEach(VoiceLanguages.options) { option in
                        Text(option.label).tag(option.code)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
            .settingsControlRow()

            PsycheSettingsDivider()
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Language pack storage", value: size(models.usedBytes))
                HStack {
                    asset("Silero VAD", available: models.vad != nil)
                    Spacer()
                    asset("TinyPar", available: models.paragraphs != nil)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .settingsControlRow()

            ForEach(TinyASRModelPack.all) { pack in
                PsycheSettingsDivider()
                modelRow(pack)
                    .settingsControlRow()
            }
        }
    }

    private func asset(_ name: String, available: Bool) -> some View {
        VStack(alignment: .leading) {
            Text(name)
            if available {
                Label("Built-in", systemImage: "checkmark.circle")
            } else {
                Label("Unavailable", systemImage: "exclamationmark.triangle")
            }
        }
    }

    private func modelRow(_ pack: TinyASRModelPack) -> some View {
        let bytes = models.installed[pack.id]?.bytes
        let progress = models.progress[pack.id]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(pack.displayName)
                    Text(bytes.map(size) ?? "≈ \(pack.approxDownloadMB) MB")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let progress {
                    Text(progress, format: .percent)
                        .font(.caption.monospacedDigit())
                    Button("Cancel") { models.cancel(pack) }
                } else if bytes != nil {
                    Button("Delete", role: .destructive) { models.delete(pack) }
                } else {
                    Button("Download") { models.download(pack) }
                }
            }
            .buttonStyle(.borderless)
            if let progress {
                ProgressView(value: progress)
                    .tint(PsycheColors.interactiveProgressFill)
                    .accessibilityLabel(Text(pack.displayName))
            }
            if let error = models.errors[pack.id] {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - Focus highlight

private extension View {
    /// Use the page gutters for the outline. The toggle already fills the row,
    /// including its first letter and the trailing edge of the switch.
    func focusHighlight(_ focused: Bool, reduceMotion: Bool) -> some View {
        background {
            let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
            shape.fill(PsycheColors.glassButtonGold.opacity(0.09))
                .overlay(shape.strokeBorder(PsycheColors.glassButtonGold, lineWidth: 1.5))
                .padding(.horizontal, -10)
                .padding(.vertical, 3)
                .opacity(focused ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: focused)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Owns the settings "speech preview" synthesizer and balances its
/// AudioSessionCoordinator `.replyTTS` intent. A SwiftUI `View` struct can't be
/// an `AVSpeechSynthesizerDelegate`, so the begin/end lifecycle lives here.
/// [T-audio-session-preview]
@MainActor
final class SpeechPreviewPlayer: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    /// Whether we currently hold a `.replyTTS` intent — guards against a double
    /// `end` (re-tap fires didCancel for the old utterance after we've already
    /// begun a fresh intent) and against `end` without a matching `begin`.
    private var holdingIntent = false

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ utterance: AVSpeechUtterance) {
        // Stop any in-progress preview first. This fires didCancel synchronously
        // on some OS versions, which would `end` the intent we're about to hold;
        // releasing it here first keeps begin/end balanced regardless of ordering.
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        releaseIntent()
        AudioSessionCoordinator.shared.begin(.replyTTS)
        holdingIntent = true
        synthesizer.speak(utterance)
    }

    private func releaseIntent() {
        guard holdingIntent else { return }
        holdingIntent = false
        AudioSessionCoordinator.shared.end(.replyTTS)
    }

    // AVSpeechSynthesizer delivers delegate callbacks on the main thread; hop to
    // the MainActor to touch the (@MainActor) coordinator + our state.
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didFinish utterance: AVSpeechUtterance) {
        MainActor.assumeIsolated { releaseIntent() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                       didCancel utterance: AVSpeechUtterance) {
        MainActor.assumeIsolated { releaseIntent() }
    }
}
