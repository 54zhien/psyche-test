//  The settings screen presented from the home toolbar: its navigation
//  destinations and the top-level groups linking to every settings page.

import SwiftUI

// MARK: - Settings Sheet

struct SettingsSheet<Actions: View>: View {
    @Binding var showTerminal: Bool
    @ObservedObject var browserPool: BrowserTabPool
    @AppStorage("appearanceMode") private var appearanceMode: Int = 0
    @AppStorage(TerminalEntry.unlockedKey) private var terminalUnlocked = false
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var deepLink = DeepLinkCoordinator.shared
    @ObservedObject private var providers = ProviderConfigStore.shared
    @State private var libraryReview: LibraryReviewTicket?
    @Binding var navPath: NavigationPath
    let destination: SettingsDeepLinkTarget
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        Group {
            switch destination {
            case .home, .soul:
                settingsHome
            case .providers:
                ProviderInstancesView()
            case .providerDetail(let id):
                ProviderInstanceDetailView(instanceId: id)
            case .models:
                ModelSettingsView()
            case .usage:
                UsageStatsView()
            case .skills:
                SkillsManagementView()
            case .tools:
                ToolsSettingsView()
            case .memory:
                MemoryManagementView()
            case .storage:
                StorageManagementView()
            case .mountedFolders:
                MountedFoldersSettingsView()
            case .sharedFolders:
                SharedFoldersSettingsView()
            case .logs:
                // Pull a one-shot tab hint from the deep link router
                // (e.g. `?tab=config-audit`). LogManagementView clears
                // its local state independently; the published value
                // here is consumed once and reset to nil.
                LogManagementView(initialTab: deepLink.pendingLogsTab ?? "logs")
                    .onAppear { deepLink.pendingLogsTab = nil }
            case .appearance:
                AppearanceSettingsView()
            case .background:
                EnhancedBackgroundSettingsView()
            case .about:
                AboutView()
            case .environments:
                EnvironmentVariablesView()
            case .createEnvironmentVariable(let id):
                EnvironmentVariablesView(creationRequestID: id)
            case .permissions:
                OffloadPermissionSettingsView()
            // [T-mcp-oauth-deeplink] Detail = the list view told to open
            // the server's edit sheet on appear; a deleted/unknown server
            // just lands on the list (no crash, sensible fallback).
            case .mcpIntegrations:
                MCPIntegrationsView()
            case .mcpServerDetail(let serverId):
                MCPIntegrationsView(initialEditServerId: serverId)
            }
        }
        // Chats and the home list hide the system bar. A direct push
        // must expose Back even when Settings home was never mounted.
        .toolbar(.visible, for: .navigationBar)
        .environment(\.psycheSettingsShowsLeadingIcons, false)
        .environment(\.psycheSettingsSectionGap, PsycheMetrics.Settings.sectionGap)
        .preferredColorScheme(appearanceMode == 1 ? .light : appearanceMode == 2 ? .dark : nil)
        .appFontScale()
        .psycheSettingsScope()
    }

    private var settingsHome: some View {
        PsycheSettingsScrollPage {
            everydaySection
            modelSection
            privacySection
            dataSection
            systemSection
        }
        .environment(\.psycheSettingsShowsLeadingIcons, true)
        .modifier(HomeSettingsChrome())
        .sheet(item: $libraryReview) { ticket in
            LibraryReviewSheet(ticket: ticket).appFontScale()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    navPath.append(SettingsDeepLinkTarget.about)
                } label: {
                    toolbarIcon(.warningCircle)
                }
                .accessibilityLabel(Text("About Psyche"))
            }
        }
        .onAppear {
            // Restore the user's location after a language-change rebuild.
            // AppearanceSettingsView's language picker writes this flag
            // right before flipping `appLanguage`, knowing the root
            // `.id(appLanguage)` will tear the whole tree down. ContentView
            // re-opens the sheet on re-mount; here we push back to the
            // destination so the user lands where they were, now rendered
            // in the new language.
            if let dest = UserDefaults.standard.string(forKey: "pendingSettingsReopen") {
                UserDefaults.standard.removeObject(forKey: "pendingSettingsReopen")
                switch dest {
                case "appearance":
                    navPath.append(SettingsDeepLinkTarget.appearance)
                default:
                    break
                }
            }
        }
    }

    @ViewBuilder
    private func toolbarIcon(_ icon: PsycheIcon) -> some View {
        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
            PsycheIconView(icon, size: PsycheIconMetrics.action)
                .foregroundStyle(PsycheColors.iconPrimary)
                .accessibilityHidden(true)
        } else {
            PsycheIconView(icon, size: PsycheIconMetrics.action)
                .foregroundStyle(PsycheColors.iconPrimary)
                .frame(width: 44, height: 44)
                .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: false))
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var modelSection: some View {
        PsycheSettingsSection("Models & Services") {
            PsycheSettingsNavRow("Model Providers", icon: .navProviders) {
                value(Text(providers.instances.count, format: .number))
                    .accessibilityLabel(Text("\(providers.instances.count) providers"))
            } destination: {
                ProviderInstancesView()
            }
            PsycheSettingsDivider()
            PsycheSettingsNavRow("Models", icon: .cpu) {
                ModelSettingsView()
            }
            PsycheSettingsDivider()
            PsycheSettingsNavRow("Custom", icon: .sliders) {
                CustomSettingsView()
            }
        }
    }

    @ViewBuilder
    private var everydaySection: some View {
        PsycheSettingsSection("Everyday Settings") {
            PsycheSettingsNavRow("General", icon: .settings) {
                value(Text(LocalizedStringKey(appearanceMode == 1 ? "Light" : appearanceMode == 2 ? "Dark" : "System")))
            } destination: {
                AppearanceSettingsView()
            }
            PsycheSettingsDivider()
            PsycheSettingsNavRow("Voice", systemImage: "waveform") {
                VoiceSettingsView()
            }
            PsycheSettingsDivider()
            PsycheSettingsNavRow("Background & Awake", icon: .sun) {
                EnhancedBackgroundSettingsView()
            }
        }
    }

    private var privacySection: some View {
        PsycheSettingsSection("Privacy & Security") {
            PsycheSettingsNavRow("Face ID Protection", systemImage: "faceid") {
                FaceIDProtectionSettingsView()
            }
            PsycheSettingsDivider()
            PsycheSettingsNavRow("Permissions", icon: .shieldCheck) {
                OffloadPermissionSettingsView()
            }
        }
    }

    @ViewBuilder
    private var dataSection: some View {
        PsycheSettingsSection("Data") {
            PsycheSettingsActionRow("Library tools", systemImage: "photo.on.rectangle.angled", showsDisclosure: true) {
                libraryReview = LibraryReviewTicket(.chooser)
            }
            PsycheSettingsDivider()
            PsycheSettingsNavRow("Storage", icon: .navStorage) {
                StorageManagementView()
            }
            PsycheSettingsDivider()
            PsycheSettingsNavRow("Data Management", systemImage: "database.cog") {
                DataManagementSettingsView()
            }
        }
    }

    private var systemSection: some View {
        PsycheSettingsSection("System Settings") {
            PsycheSettingsNavRow("Browser Settings", systemImage: "globe.badge.gearshape") {
                BrowserManagementView(pool: browserPool)
            }
            PsycheSettingsDivider()
            PsycheSettingsNavRow("Rootfs Management", systemImage: "folder.tree") {
                RootfsManagementView()
            }
            actions()
            if terminalUnlocked {
                PsycheSettingsDivider()
                PsycheSettingsActionRow("Linux Terminal", icon: .navTerminal) {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        showTerminal = true
                    }
                }
            }
        }
    }

    private func value(_ text: Text) -> some View {
        text
            .font(PsycheTypography.bodyLarge)
            .foregroundStyle(PsycheColors.textSecondary)
            .lineLimit(2)
            .multilineTextAlignment(.trailing)
    }
}

private struct CustomSettingsView: View {
    var body: some View {
        PsycheSettingsScrollPage {
            PsycheSettingsSection("Plugins") {
                PsycheSettingsNavRow("MCP Integrations", icon: .navMcp, tint: .green) {
                    MCPIntegrationsView()
                }
                PsycheSettingsDivider()
                PsycheSettingsNavRow("Skills", icon: .navSkills, tint: .purple) {
                    SkillsManagementView()
                }
                PsycheSettingsDivider()
                PsycheSettingsNavRow("Agent Tools", icon: .navTools, tint: .blue) {
                    ToolsSettingsView()
                }
            }

            PsycheSettingsSection("Memory") {
                PsycheSettingsNavRow("Global Shared Memory", icon: .navMemory, tint: .orange) {
                    MemoryManagementView()
                }
            }

            PsycheSettingsSection("Bot Setup") {
                PsycheSettingsNavRow("Sub Agents", icon: .navSubAgents, tint: .blue) {
                    HelperSettingsView()
                }
                PsycheSettingsDivider()
                PsycheSettingsNavRow("Scheduled tasks", systemImage: "calendar", tint: .orange) {
                    ScheduledTaskListView()
                }
            }

            PsycheSettingsSection("Advanced") {
                PsycheSettingsNavRow("Token Usage", icon: .navUsage, tint: .blue) {
                    UsageStatsView()
                }
                PsycheSettingsDivider()
                PsycheSettingsNavRow("Environment Variables", icon: .navEnvironment, tint: .purple) {
                    EnvironmentVariablesView()
                }
                PsycheSettingsDivider()
                PsycheSettingsNavRow("Bot API", systemImage: "bot.api", tint: .green) {
                    BotAPISettingsView()
                }
            }
        }
        .environment(\.psycheSettingsShowsLeadingIcons, true)
        .navigationTitle("Custom")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct DataManagementSettingsView: View {
    var body: some View {
        PsycheSettingsScrollPage {
            PsycheSettingsSection("Sync & Backup") {
                if #available(iOS 17.0, *) {
                    PsycheSettingsNavRow("iCloud Sync", icon: .navCloudSync, tint: .blue) {
                        CloudSyncSettingsV2View()
                    }
                    PsycheSettingsDivider()
                }
                PsycheSettingsNavRow("Backup & Restore", icon: .navBackup, tint: .green) {
                    BackupAndRestoreView()
                }
            }

            PsycheSettingsSection("Folders") {
                PsycheSettingsNavRow("Shared Folders", icon: .folderShared, tint: .orange) {
                    SharedFoldersSettingsView()
                }
                PsycheSettingsDivider()
                PsycheSettingsNavRow("Mount External Folders", systemImage: "folder.external", tint: .purple) {
                    MountedFoldersSettingsView()
                }
            }

            PsycheSettingsSection("Diagnostics") {
                PsycheSettingsNavRow("Diagnostic Logs", systemImage: "diagnostic.logs", tint: .neutral) {
                    LogManagementView()
                }
            }
        }
        .environment(\.psycheSettingsShowsLeadingIcons, true)
        .navigationTitle("Data Management")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension View {
    func settingsControlRow(minHeight: CGFloat = PsycheMetrics.Settings.rowMinHeight) -> some View {
        modifier(PsycheSettingsControlRow(minHeight: minHeight))
    }

    func settingsField(_ title: LocalizedStringKey) -> some View {
        PsycheSettingsCardGroup(title: Text(title)) {
            self
                .accessibilityLabel(Text(title))
                .foregroundStyle(PsycheColors.textPrimary)
                .settingsControlRow()
                .modifier(PsycheSettingsRowSurface(field: true))
        }
    }

    func settingsHeading() -> some View {
        modifier(PsycheSettingsHeading())
    }

    func settingsCardRow(minHeight: CGFloat = PsycheMetrics.Settings.rowMinHeight) -> some View {
        settingsControlRow(minHeight: minHeight)
            .modifier(PsycheSettingsRowSurface())
    }

    /// Keep SwiftUI's native List gestures and selection.
    func settingsListCardRow(minHeight: CGFloat = PsycheMetrics.Settings.rowMinHeight) -> some View {
        settingsControlRow(minHeight: minHeight)
            .settingsOutlinedListRows(verticalInset: PsycheSpacing.xs)
    }

    /// Apply row traits to sections containing native fields and navigation links.
    func settingsOutlinedListRows(verticalInset: CGFloat = PsycheSpacing.lg) -> some View {
        modifier(SettingsListRows(verticalInset: verticalInset))
    }

    func settingsFooter() -> some View {
        modifier(PsycheSettingsNote())
    }

    /// Grouped lists keep headings in the scrolling content.
    func psycheSettingsFlatListCanvas() -> some View {
        self
            // Plain UIKit lists pin the current header into the scroll edge.
            // Keep section labels and notes in the same scrolling plane as rows.
            .listStyle(.grouped)
            .listSectionSeparator(.hidden)
            .modifier(SettingsListSectionSpacing())
            .scrollContentBackground(.hidden)
            .background(PsycheSettingsCanvas())
            .modifier(SettingsNavBarChromeModifier())
    }

    func psycheSettingsFlatRow(top: CGFloat = 0, bottom: CGFloat = 0) -> some View {
        self
            .padding(.top, top)
            .padding(.bottom, bottom)
            .settingsListCardRow()
    }

    func settingsGroupedCanvas() -> some View {
        psycheSettingsFlatListCanvas()
    }

    func settingsSectionHeading() -> some View {
        settingsHeading()
            .modifier(SettingsListNoteInsets(heading: true))
    }

    func settingsSectionFooter() -> some View {
        settingsFooter()
            .modifier(SettingsListNoteInsets(heading: false))
    }
}

private struct SettingsListNoteInsets: ViewModifier {
    let heading: Bool
    @Environment(\.isPsycheSettings) private var settings

    func body(content: Content) -> some View {
        let inset = settings ? PsycheMetrics.Settings.pageInset : PsycheSpacing.lg
        content
            .listRowInsets(EdgeInsets(top: heading ? PsycheSpacing.md : PsycheSpacing.xs, leading: inset,
                                      bottom: heading ? PsycheSpacing.xs : PsycheSpacing.sm, trailing: inset))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

private struct SettingsListRows: ViewModifier {
    let verticalInset: CGFloat
    @Environment(\.isPsycheSettings) private var settings

    func body(content: Content) -> some View {
        if settings {
            // A standalone row already owns its vertical padding. A section
            // of native fields needs an inset of its own.
            let gap = max(0, verticalInset - PsycheSpacing.xs)
            let inset = PsycheMetrics.Settings.pageInset
            content
                .listRowInsets(EdgeInsets(top: gap, leading: inset, bottom: gap, trailing: inset))
                .listRowBackground(Color.clear)
                .listRowSeparator(.visible)
                .listRowSeparatorTint(PsycheSettingsPalette.separator)
        } else {
            let shape = RoundedRectangle(cornerRadius: PsycheSettingsHairline.capsuleRadius, style: .continuous)
            content
                .listRowInsets(EdgeInsets(top: verticalInset, leading: 2 * PsycheSpacing.lg,
                                         bottom: verticalInset, trailing: 2 * PsycheSpacing.lg))
                .listRowSeparator(.hidden)
                .listRowBackground(
                    shape.fill(PsycheSettingsHairline.cardFill)
                        .overlay { shape.strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px) }
                        .padding(.horizontal, PsycheSpacing.lg)
                        .padding(.vertical, PsycheSpacing.xs)
                        .allowsHitTesting(false)
                )
        }
    }
}

private struct SettingsListSectionSpacing: ViewModifier {
    @Environment(\.psycheSettingsSectionGap) private var sectionGap

    @ViewBuilder
    func body(content: Content) -> some View {
        if let sectionGap {
            if #available(iOS 17.0, *) {
                content
                    .environment(\.defaultMinListHeaderHeight, 0)
                    .listSectionSpacing(sectionGap)
            } else {
                content.environment(\.defaultMinListHeaderHeight, PsycheSpacing.md)
            }
        } else {
            content.environment(\.defaultMinListHeaderHeight, 0)
        }
    }
}

struct SettingsEditorActions: View {
    var title: LocalizedStringKey = "Save"
    var isSaveDisabled = false
    let save: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: PsycheSpacing.xs) {
            Button(action: save) {
                Text(title)
                    .font(PsycheTypography.titleSmall)
                    .frame(minWidth: 120, minHeight: 24)
            }
            .buttonStyle(PsychePrimaryCapsuleButtonStyle())
            .disabled(isSaveDisabled)

            Button(role: .cancel, action: cancel) {
                Text("Cancel")
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .frame(minWidth: 88, minHeight: 44)
            }
            .buttonStyle(PsychePressableButtonStyle())
        }
        .frame(maxWidth: .infinity)
    }
}

struct SettingsDisclosure: View {
    var systemImage = "chevron.forward"
    var body: some View {
        PsycheIconView(systemName: systemImage, size: 16)
            .foregroundStyle(PsycheColors.iconDisclosure.opacity(0.75))
            .accessibilityHidden(true)
    }
}

struct SettingsNavBarChromeModifier: ViewModifier {
    @Environment(\.isPsycheSettings) private var settings

    func body(content: Content) -> some View {
        if !settings {
            content
        } else if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
            content
        } else {
            content
                .toolbarBackground(PsycheColors.bgCanvas, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        }
    }
}

/// Only the selected value participates in the system menu's glass transition.
/// The title is a sibling, so opening the menu cannot resize or lift it.
struct SettingsMenuPicker<Selection: Hashable, Options: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey?
    let value: Text
    let selection: Binding<Selection>
    @ViewBuilder let options: () -> Options

    init(_ title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil, value: Text, selection: Binding<Selection>,
         @ViewBuilder options: @escaping () -> Options) {
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.selection = selection
        self.options = options
    }

    var body: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PsycheSpacing.xs))
            : AnyLayout(HStackLayout(spacing: PsycheSpacing.sm))
        layout {
            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(title)
                if let subtitle {
                    Text(subtitle)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            }
            .layoutPriority(1)
            .accessibilityHidden(true)
            if !stacked { Spacer(minLength: 0) }
            Menu {
                Picker(title, selection: selection, content: options)
                    .labelsHidden()
            } label: {
                HStack(spacing: PsycheSpacing.xs) {
                    value.lineLimit(2).multilineTextAlignment(.trailing)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .fixedSize(horizontal: subtitle != nil, vertical: true)
                    SettingsDisclosure(systemImage: "chevron.up.chevron.down")
                }
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .accessibilityLabel(Text(title))
            .accessibilityValue(value)
            .accessibilityHint(Text(subtitle ?? ""))
        }
        .font(PsycheTypography.bodyLarge)
        .foregroundStyle(PsycheColors.textPrimary)
        .frame(maxWidth: .infinity,
               minHeight: PsycheControlHeight.settingsRow,
               alignment: .leading)
    }
}

struct SettingsRowMenu<Actions: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        Menu(content: actions) {
            PsycheIconView(.ellipsis, size: PsycheIconMetrics.action)
                .foregroundStyle(PsycheColors.iconSecondary)
                .frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(title))
    }
}

#Preview {
    ContentView()
}
