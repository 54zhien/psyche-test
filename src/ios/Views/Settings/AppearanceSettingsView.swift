// Settings > General. supportedLanguages is also edited by scripts/register_locale.py.

import SwiftUI

private struct LanguageOption: Identifiable {
    let id: String
    let name: String
}

// Keep each language recognizable even when the current UI language is unfamiliar.
private let supportedLanguages: [LanguageOption] = [
    LanguageOption(id: "en", name: "English"),
    LanguageOption(id: "zh-Hans", name: "简体中文"),
    LanguageOption(id: "zh-Hant", name: "繁體中文"),
    LanguageOption(id: "ja", name: "日本語"),
    LanguageOption(id: "ko", name: "한국어"),
    LanguageOption(id: "es", name: "Español"),
    LanguageOption(id: "fr", name: "Français"),
    LanguageOption(id: "de", name: "Deutsch"),
    LanguageOption(id: "ru", name: "Русский"),
    LanguageOption(id: "id", name: "Bahasa Indonesia"),
    LanguageOption(id: "ms", name: "Bahasa Melayu"),
    LanguageOption(id: "fil", name: "Filipino"),
    LanguageOption(id: "th", name: "ไทย"),
    LanguageOption(id: "tr", name: "Türkçe"),
    LanguageOption(id: "pl", name: "Polski"),
    LanguageOption(id: "ro", name: "Română"),
    LanguageOption(id: "pt-BR", name: "Português (Brasil)"),
    LanguageOption(id: "hr", name: "Hrvatski"),
]

private struct FontScaleRow: View {
    let label: LocalizedStringKey
    @Binding var level: FontScaleLevel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let cases = FontScaleLevel.allCases
    private var currentIndex: Int { Self.cases.firstIndex(of: level) ?? 0 }

    var body: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PsycheSpacing.xs))
            : AnyLayout(HStackLayout(spacing: PsycheSpacing.sm))
        layout {
            Text(label)
                .font(PsycheTypography.bodyLarge)
                .scaleEffect(level.multiplier, anchor: stacked ? .leading : .center)
                .foregroundStyle(PsycheColors.textPrimary)
            if !stacked { Spacer(minLength: 0) }
            HStack(spacing: 0) {
                stepButton(-1, icon: .minusCircle, title: "Decrease Font Size")
                Text(Double(level.multiplier), format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .frame(minWidth: 50)
                stepButton(1, icon: .plusCircle, title: "Increase Font Size")
            }
            .fixedSize()
            .background(PsycheColors.bgSecondary, in: Capsule())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(Double(level.multiplier), format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
    }

    private func step(_ delta: Int) {
        let index = currentIndex + delta
        guard Self.cases.indices.contains(index) else { return }
        level = Self.cases[index]
        PsycheHaptics.play(.selection)
    }

    private func stepButton(_ delta: Int, icon: PsycheIcon, title: LocalizedStringKey) -> some View {
        Button {
            step(delta)
        } label: {
            PsycheIconView(icon, size: PsycheIconMetrics.action)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .opacity(Self.cases.indices.contains(currentIndex + delta) ? 1 : 0.3)
        .disabled(!Self.cases.indices.contains(currentIndex + delta))
        .accessibilityLabel(Text(title))
    }
}

struct AppearanceSettingsView: View {
    @AppStorage(PsycheUIOptions.key) private var intelligentUI = false
    @AppStorage(PsycheHaptics.settingsKey) private var hapticsEnabled = PsycheHaptics.defaultEnabled
    @AppStorage(ChatImageLoader.autoLoadKey) private var autoLoadRemoteImages = false
    @AppStorage("appearanceMode") private var appearanceMode: Int = 0
    @AppStorage("appLanguage") private var appLanguage: String = ""
    /// 0 = Return inserts a newline (default), 1 = Return sends the message.
    @AppStorage("returnKeyBehavior") private var returnKeyBehavior: Int = 0
    /// [T-keyboard-auto-pop default flip] When true, the input field becomes
    /// the first responder ~1.5 s after the model finishes a reply (the
    /// historical behavior). ON by default — most users want the composer
    /// ready for a follow-up immediately. Existing users who explicitly
    /// toggled OFF keep their stored false; users who never opened the
    /// toggle get the new ON default via @AppStorage's fallback.
    @AppStorage("chat.autoFocusAfterReply") private var autoFocusAfterReply: Bool = true
    /// [T-stop-confirm] Ask before the composer's stop button stops a running
    /// task. Read by ChatSendButton through `StopConfirmPolicy.settingsKey`;
    /// [T-stop-mode-longpress] OFF by default, also set from the stop button's long-press.
    @AppStorage(StopConfirmPolicy.settingsKey) private var confirmBeforeStopping: Bool = StopConfirmPolicy.defaultValue
    @ObservedObject private var fontSettings = FontSettings.shared

    var body: some View {
        PsycheSettingsScrollPage {
            themeSection
            fontSection
            chatSections
            PsycheSettingsSection("Advanced") {
                Toggle("Intelligent UI", isOn: $intelligentUI)
                    .settingsSwitchTint()
                    .settingsControlRow()
                    .accessibilityIdentifier("psyche-ui-enabled")
                    .onChange(of: intelligentUI) { _ in
                        NotificationCenter.default.post(name: .psycheUISettingChanged, object: nil)
                    }
            }
        }
        .navigationTitle("General")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var themeSection: some View {
        PsycheSettingsSection {
            SettingsMenuPicker("Appearance", value: Text(appearanceLabel), selection: $appearanceMode) {
                Text("System").tag(0)
                Text("Light").tag(1)
                Text("Dark").tag(2)
            }

            PsycheSettingsDivider()
            languagePicker
            PsycheSettingsDivider()
            Toggle(AppLocalized("Haptic Feedback"), isOn: $hapticsEnabled)
                .settingsSwitchTint()
                .settingsControlRow()
                .onChange(of: hapticsEnabled) { enabled in
                    if enabled { PsycheHaptics.preparePatterns() }
                    else { PsycheHaptics.discardPatterns() }
                }
        }
        .onChange(of: appearanceMode) { _ in
            guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
            windowScene.windows.forEach { window in
                window.overrideUserInterfaceStyle = appearanceMode == 1 ? .light : appearanceMode == 2 ? .dark : .unspecified
            }
        }
    }

    private var appearanceLabel: LocalizedStringKey {
        switch appearanceMode {
        case 1: "Light"
        case 2: "Dark"
        default: "System"
        }
    }

    private var languagePicker: some View {
        SettingsMenuPicker(
            "App Language", value: Text(verbatim: languageLabel),
            selection: Binding(get: { appLanguage }, set: changeLanguage)
        ) {
            Text("System").tag("")
            ForEach(supportedLanguages) { language in
                Text(verbatim: language.name).tag(language.id)
            }
        }
    }

    private var languageLabel: String {
        supportedLanguages.first { $0.id == appLanguage }?.name ?? AppLocalized("System")
    }

    private func changeLanguage(_ id: String) {
        guard appLanguage != id else { return }
        // Save the return destination and keep active agents alive across the root language remount.
        UserDefaults.standard.set("appearance", forKey: "pendingSettingsReopen")
        ViewModelCache.shared.suspendAllForTreeRemount()
        appLanguage = id
        Bundle.setLanguage(id.isEmpty ? nil : id)
    }

    private var fontSection: some View {
        PsycheSettingsSection("Font Scale") {
            FontScaleRow(label: "Chat Input", level: $fontSettings.chatInputScale)
                .settingsControlRow()
            PsycheSettingsDivider()
            FontScaleRow(label: "Message Text", level: $fontSettings.messageBaseScale)
                .settingsControlRow()
            PsycheSettingsDivider()
            FontScaleRow(label: "App Base", level: $fontSettings.appBaseScale)
                .settingsControlRow()
            if fontSettings.isModified {
                PsycheSettingsDivider()
                PsycheSettingsActionRow("Reset to Defaults", isDestructive: true) {
                    fontSettings.resetToDefaults()
                }
            }
        }
    }

    private var chatSections: some View {
        PsycheSettingsSection("Messages") {
            SettingsMenuPicker(
                "Return Key", value: returnKeyBehavior == 1 ? Text("Send") : Text("Newline"),
                selection: $returnKeyBehavior
            ) {
                Text("Newline").tag(0)
                Text("Send").tag(1)
            }
            PsycheSettingsDivider()
            Toggle(AppLocalized("Auto-Focus Input After Reply"), isOn: $autoFocusAfterReply)
                .settingsSwitchTint()
                .settingsControlRow()
            PsycheSettingsDivider()
            Toggle(AppLocalized("Automatically load remote images"), isOn: $autoLoadRemoteImages)
                .settingsSwitchTint()
                .settingsControlRow()
            PsycheSettingsDivider()
            Toggle(AppLocalized("Confirm Before Stopping"), isOn: $confirmBeforeStopping)
                .settingsSwitchTint()
                .settingsControlRow()
        }
    }
}

struct SettingsKeepAwakeSection: View {
    /// When true, holds `UIApplication.isIdleTimerDisabled` while any session
    /// is running a task. See `KeepScreenAwakeController`.
    @AppStorage("keepScreenAwakeDuringTasks") private var keepScreenAwakeDuringTasks: Bool = false
    /// [T-always-on-idle-setting] Screen Saver: seconds without a touch before
    /// the black screen, 0 = Off (default). See `AlwaysOnController.idleDelay`.
    @AppStorage(AlwaysOnController.idleSecondsKey) private var alwaysOnIdleSeconds: Int = 0

    /// Settings' choices, plus a value set from `psyche-config` that is not one
    /// of them, so the picker never shows an empty selection.
    private var screenSaverChoices: [Int] {
        let base = AlwaysOnController.idleChoices
        return base.contains(alwaysOnIdleSeconds) ? base : (base + [alwaysOnIdleSeconds]).sorted()
    }

    private static func screenSaverLabel(_ seconds: Int) -> String {
        switch seconds {
        case ..<1: return AppLocalized("Off")
        case 30: return AppLocalized("After 30 Seconds")
        case 60: return AppLocalized("After 1 Minute")
        case 120: return AppLocalized("After 2 Minutes")
        case 300: return AppLocalized("After 5 Minutes")
        default: return String(format: AppLocalized("After %d Seconds"), seconds)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheSettingsSection("Screen Saver") {
                Toggle(AppLocalized("Keep Screen Awake"), isOn: $keepScreenAwakeDuringTasks)
                    .settingsSwitchTint()
                    .settingsControlRow()
                if keepScreenAwakeDuringTasks {
                    SettingsMenuPicker(
                        "Screen Saver", value: Text(Self.screenSaverLabel(alwaysOnIdleSeconds)),
                        selection: $alwaysOnIdleSeconds
                    ) {
                        ForEach(screenSaverChoices, id: \.self) { seconds in
                            Text(Self.screenSaverLabel(seconds)).tag(seconds)
                        }
                    }
                    .overlay(alignment: .top) {
                        PsycheSettingsDivider()
                    }
                }
            }
            if keepScreenAwakeDuringTasks && alwaysOnIdleSeconds > 0 {
                Text("The screen saver hides the chat until you tap the screen.")
                    .settingsFooter()
            }
        }
    }
}
