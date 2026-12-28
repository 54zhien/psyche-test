import SwiftUI

/// iCloud Sync settings for the V2 engine.
/// - Master enable/disable
/// - This device's friendly name
/// - Per-category upload toggles (Chat / SessionFiles / Skills / Providers / Env)
/// - Per-file size cap
/// - Discovered remote devices (read from sync_devices table populated
///   by mergeDevice hydrator on inbound SyncDeviceV2 records)
struct CloudSyncSettingsV2View: View {
    @AppStorage("cloudSync.v2.rooms") private var syncRooms = false
    @ObservedObject private var roomSync = RoomCloudSync.shared
    @State private var v2Enabled: Bool = false
    @State private var syncUnavailable = false
    @State private var confirmRoomAccountChange = false
    @State private var deviceName: String = ""
    @State private var deviceNameDraft: String = ""
    @State private var showDeviceNameEditor: Bool = false
    @State private var categoriesEnabled: [UploadPolicy.Category: Bool] = [:]
    @State private var maxFileSizeMB: Int = 1
    @State private var remoteDevices: [SyncDevice] = []
    @State private var statusText: String = ""
    @State private var issues: [PsycheSyncIssue] = []
    @State private var retrying: Set<String> = []
    @State private var retryError: String?
    @State private var issueLimit = 5
    @State private var blockedCount = 0
    @State private var blockedReasons: [String] = []
    @State private var conflictArchives: [URL] = []
    @State private var hasArchivedConflicts = false
    @State private var confirmLocalRevisions = false
    // [T-ios-migration-timer-sessionlist-uaf-crash] 5s refresh cadence is driven by
    // a `.task` async loop (see refreshLoop), NOT a process-lived
    // `Timer.publish(every:5).autoconnect()` + `.onReceive`. A graph-bound Combine
    // publisher's sink is a SwiftUI attribute AttributeGraph re-creates on every body
    // transaction; a tick delivered while it is torn down/rebuilt releases the dangling
    // `SubscriptionView` sink closure → use-after-free (CODESIGNING Invalid Page,
    // TestFlight crash1/crash2, 1.10(43)). Same mechanism 665c15fb fixed in ContentView;
    // that commit converted only the ContentView binding point, leaving this view and
    // SyncMigrationDetailView on the crashing pattern.
    private static let refreshIntervalSeconds: UInt64 = 5

    var body: some View {
        PsycheSettingsScrollPage {
            syncSection
            if v2Enabled {
                deviceSection
                uploadSection
                if #available(iOS 17.0, *), !issues.isEmpty { issueSection }
                if blockedCount > 0 || !conflictArchives.isEmpty {
                    PsycheSettingsSection("Sync needs attention") {
                        if blockedCount > 0 {
                            Text("\(blockedCount) pending records need attention.")
                            ForEach(blockedReasons, id: \.self) { reason in
                                Text(LocalizedStringKey(reason)).settingsFooter()
                            }
                        }
                        if hasArchivedConflicts {
                            Button("Use local revisions") { confirmLocalRevisions = true }
                                .confirmationDialog("Replace cloud revisions with local changes?", isPresented: $confirmLocalRevisions, titleVisibility: .visible) {
                                    Button("Use local revisions", role: .destructive) {
                                        SyncCore.shared.retryArchivedLocalRevisions()
                                        refreshSyncStatus()
                                    }
                                    Button("Cancel", role: .cancel) {}
                                } message: {
                                    Text("Saved conflict copies remain on this device and can be shared below.")
                                }
                        }
                        ForEach(conflictArchives, id: \.self) { url in
                            ShareLink(item: url) {
                                Text("Share saved sync conflict")
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                    roomSyncSection
                    if syncRooms, categoriesEnabled[.chatSessions] != false, !roomSync.status.isEmpty {
                        Text(verbatim: roomSync.status).settingsFooter()
                    }
                    if syncRooms, roomSync.accountChanged {
                        Button("Use current iCloud account") { confirmRoomAccountChange = true }
                            .confirmationDialog("Connect group sync to this iCloud account?", isPresented: $confirmRoomAccountChange, titleVisibility: .visible) {
                                Button("Connect and sync") {
                                    Task { await roomSync.rebindToCurrentAccount() }
                                }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("Eligible group history and files can be uploaded to the current iCloud account. Existing data in the previous account remains unchanged.")
                            }
                    }
                }
                remoteDevicesSection
            }
        }
        .navigationTitle("iCloud Sync")
#if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
        // [T-ios-migration-timer-sessionlist-uaf-crash] `.task` async refresh loop
        // replaces the old `.task { await refresh() }` + `.onReceive(timer)` pair, so
        // there is no graph-bound Combine sink to be released mid-transaction (the crash
        // that pattern caused — see refreshIntervalSeconds). SwiftUI cancels this Task
        // on teardown.
        .task { await refreshLoop() }
        .alert("Could not retry sync", isPresented: Binding(
            get: { retryError != nil }, set: { if !$0 { retryError = nil } }
        )) { Button("OK") { retryError = nil } } message: { Text(verbatim: retryError ?? "") }
        .sheet(isPresented: $showDeviceNameEditor) {
            deviceNameEditor
        }
    }

    @available(iOS 17.0, *)
    private var issueSection: some View {
        PsycheSettingsSection("Items needing attention",
            footer: "Other items continue syncing. Retrying uses the latest local changes.") {
            ForEach(issues.prefix(issueLimit)) { issue in
                if issue.id != issues.first?.id { PsycheSettingsDivider() }
                HStack(spacing: PsycheSpacing.sm) {
                    VStack(alignment: .leading, spacing: 4) {
                        let kind = issue.direction == "download" ? AppLocalized("Download") : (issue.operation == "delete" ? AppLocalized("Delete") : AppLocalized("Upload"))
                        let name = issue.record.type == "MessageV2" ? AppLocalized("Message") : issue.record.type
                        Text(verbatim: "\(kind) · \(name) · \(issue.record.id.prefix(8))")
                            .font(PsycheTypography.bodySmall).lineLimit(2)
                        let downloadError = issue.reason == "deferred"
                            ? AppLocalized("Wait for the chat to sync and finish running, then retry.")
                            : AppLocalized("A cloud message could not be decoded.")
                        Text(verbatim: issue.direction == "download" ? downloadError : issue.reason)
                            .font(.caption).foregroundStyle(PsycheColors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Button {
                        guard retrying.insert(issue.id).inserted else { return }
                        Task { @MainActor in
                            defer { retrying.remove(issue.id) }
                            do { try await SyncCore.shared.retryTransfer(issue) }
                            catch { retryError = error.localizedDescription }
                            issues = await ChatStore.shared.transferIssues()
                        }
                    } label: {
                        if retrying.contains(issue.id) { ProgressView() }
                        else { Text("Retry") }
                    }
                    .disabled(retrying.contains(issue.id))
                    .buttonStyle(PsycheSecondaryActionStyle())
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
            if issues.count > issueLimit {
                Button("Show more") { issueLimit += 10 }.padding(.vertical, 12)
            }
        }
    }

    private var deviceNameEditor: some View {
        PsycheFittedSheet(
            title: "Device Name",
            cancel: { showDeviceNameEditor = false }, confirm: saveDeviceName, spacing: 10
        ) {
            TextField("Device name", text: $deviceNameDraft)
                .font(.body)
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
                .onSubmit(saveDeviceName)
                .frame(minHeight: 44)
            PsycheSettingsDivider(leadingInset: 0)
            Text("Friendly name shown to your other Psyche devices.")
                .settingsFooter()
        }
    }

    private func saveDeviceName() {
        let trimmed = deviceNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        UploadPolicy.customDeviceName = trimmed.isEmpty ? nil : trimmed
        deviceName = UploadPolicy.customDeviceName ?? DeviceIdentity.deviceName
        showDeviceNameEditor = false
        Task { await markDeviceDirty() }
    }

    private var syncSection: some View {
        let enabled = Binding(
            get: { v2Enabled },
            set: { newValue in
                guard #available(iOS 17.0, *) else { return }
                SyncV2Bootstrap.setEnabled(newValue)
                refreshSyncStatus()
            }
        )
        return PsycheSettingsSection(footer: syncUnavailable
            ? LocalizedStringKey(SyncCloudKit.Unavailable.message) : nil) {
            PsycheSettingsToggleRow("Enable iCloud Sync", systemImage: nil, isOn: enabled)
                .settingsSwitchTint()
                .accessibilityRepresentation {
                    Toggle("Enable iCloud Sync", isOn: enabled)
                }
                .disabled(syncUnavailable && !v2Enabled)
            if !syncUnavailable && !statusText.isEmpty {
                PsycheSettingsDivider()
                PsycheSettingsNavRow("Status", systemImage: nil) {
                    Text(verbatim: AppLocalized(String.LocalizationValue(statusText)))
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                } destination: {
                    SyncMigrationDetailView()
                }
            }
        }
    }

    private var roomSyncSection: some View {
        PsycheSettingsSection(footer: "Sync group history and member profiles, including existing rooms. Files follow your upload limits. Tasks and permissions stay on this device.") {
            PsycheSettingsToggleRow("Sync group chats", systemImage: nil, isOn: $syncRooms)
                .disabled(categoriesEnabled[.chatSessions] == false)
                .onChange(of: syncRooms) { enabled in
                    if enabled { roomSync.schedule(immediate: true) } else { roomSync.stop() }
                }
            if syncRooms, categoriesEnabled[.chatSessions] != false {
                PsycheSettingsDivider()
                Button("Sync now") { roomSync.schedule(immediate: true) }
            }
        }
    }

    private var deviceSection: some View {
        PsycheSettingsSection("Upload (This Device)") {
            PsycheSettingsActionRow("Name", systemImage: nil, showsDisclosure: true, action: {
                deviceNameDraft = deviceName
                showDeviceNameEditor = true
            }) {
                Text(deviceName)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
            }
        }
    }

    private var uploadSection: some View {
        PsycheSettingsSection(
            footer: "Credentials use the system Keychain when available. Other devices may require sign-in. Turning off app sync does not turn off Keychain sync."
        ) {
            ForEach(UploadPolicy.Category.allCases, id: \.self) { category in
                if category != UploadPolicy.Category.allCases.first {
                    PsycheSettingsDivider()
                }
                uploadToggle(category)
            }
            if categoriesEnabled[.sessionFiles] ?? true {
                PsycheSettingsDivider()
                SettingsMenuPicker(
                    "Max Per-File Size", value: maxFileSizeMB == 0 ? Text("256 KB") : Text("\(maxFileSizeMB) MB"),
                    selection: $maxFileSizeMB
                ) {
                    Text("256 KB").tag(0)
                    Text("1 MB").tag(1)
                    Text("4 MB").tag(4)
                    Text("16 MB").tag(16)
                    Text("64 MB").tag(64)
                }
                .onChange(of: maxFileSizeMB) { newValue in
                    UploadPolicy.maxFileSizeBytes = newValue == 0 ? 256 * 1024 : newValue * 1024 * 1024
                }
            }
        }
    }

    private func uploadToggle(_ category: UploadPolicy.Category) -> some View {
        let title = LocalizedStringKey(category.displayName)
        let enabled = Binding(
            get: { categoriesEnabled[category] ?? true },
            set: { newValue in
                UploadPolicy.setEnabled(category, newValue)
                categoriesEnabled[category] = newValue
                if category == .chatSessions || category == .sessionFiles { roomSync.schedule() }
                Task { await markDeviceDirty() }
            }
        )
        return PsycheSettingsToggleRow(title, systemImage: nil, isOn: enabled)
            .settingsSwitchTint()
            .accessibilityRepresentation {
                Toggle(title, isOn: enabled)
            }
    }

    @ViewBuilder
    private var remoteDevicesSection: some View {
        if remoteDevices.isEmpty {
            Text("No other devices found yet. Devices appear here once they enable iCloud Sync.")
                .settingsFooter()
        } else {
            PsycheSettingsSection("Other Devices") {
                ForEach(remoteDevices, id: \.id) { device in
                    if device.id != remoteDevices.first?.id {
                        PsycheSettingsDivider()
                    }
                    remoteDeviceRow(device)
                }
            }
        }
    }

    private func remoteDeviceRow(_ device: SyncDevice) -> some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(device.deviceName)
                    Spacer()
                    lastSeen(device)
                }
                VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                    Text(device.deviceName)
                    lastSeen(device)
                }
            }
            .font(PsycheTypography.bodyLarge)
            .foregroundStyle(PsycheColors.textPrimary)

            if !device.uploadTypes.isEmpty {
                Text(uploadTypesSummary(device.uploadTypes))
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
            }
        }
        .settingsControlRow(minHeight: PsycheMetrics.Settings.navRowMinHeight)
    }

    private func lastSeen(_ device: SyncDevice) -> some View {
        Text(relativeDate(device.lastSeen))
            .font(PsycheTypography.labelSmall)
            .monospacedDigit()
            .foregroundStyle(PsycheColors.textTertiary)
    }

    /// [T-ios-migration-timer-sessionlist-uaf-crash] Self-cancelling 5s refresh loop
    /// driven by `.task`, replacing the graph-bound `Timer.publish().autoconnect()` +
    /// `.onReceive` that AttributeGraph could tear down mid-transaction (UAF). SwiftUI
    /// cancels this Task on teardown, so no dangling subscription survives. Refreshes
    /// once immediately (mirroring the old `.task { await refresh() }`) then every 5s;
    /// skips the refresh while backgrounded and resumes on the next foreground tick.
    @MainActor
    private func refreshLoop() async {
        await refresh()
        while !Task.isCancelled {
            do {
                try await Task.sleep(nanoseconds: Self.refreshIntervalSeconds * 1_000_000_000)
            } catch {
                return  // cancelled during sleep
            }
            let backgrounded: Bool
            if #available(iOS 17.0, *) {
                backgrounded = SyncCore.shared.isAppInBackground
            } else {
                backgrounded = false
            }
            if !backgrounded {
                await refresh()
            }
        }
    }

    @MainActor
    private func refreshSyncStatus() {
        syncUnavailable = SyncCloudKit.failure != nil
        if #available(iOS 17.0, *) {
            v2Enabled = SyncV2Bootstrap.isEnabled
            statusText = v2Enabled ? (SyncCore.shared.isRunning ? "Running" : "Starting") : "Off"
            blockedCount = SyncCore.shared.blockedRecordCount
            blockedReasons = SyncCore.shared.blockedReasons
            conflictArchives = SyncCore.shared.conflictArchives
            hasArchivedConflicts = SyncCore.shared.hasArchivedConflicts
        }
    }

    @MainActor
    private func refresh() async {
        refreshSyncStatus()
        issues = await ChatStore.shared.transferIssues()
        deviceName = UploadPolicy.customDeviceName ?? DeviceIdentity.deviceName
        for cat in UploadPolicy.Category.allCases {
            categoriesEnabled[cat] = UploadPolicy.isEnabled(cat)
        }
        let bytes = UploadPolicy.maxFileSizeBytes
        maxFileSizeMB = bytes < 1024 * 1024 ? 0 : Int((Double(bytes) / (1024 * 1024)).rounded())
        let me = DeviceIdentity.deviceId
        let all = await ChatStore.shared.listSyncDevices()
        remoteDevices = all.filter { $0.id != me }.sorted { $0.lastSeen > $1.lastSeen }
    }

    /// Whenever the user changes their upload preferences or device
    /// name, re-broadcast our SyncDeviceV2 record so peers learn about
    /// the new state.
    private func markDeviceDirty() async {
        await ChatStore.shared.markDirty(
            recordType: "SyncDeviceV2",
            recordId: DeviceIdentity.deviceId
        )
        if #available(iOS 17.0, *) {
            SyncCore.shared.scheduleSend(delay: 1)
        }
    }

    private func uploadTypesSummary(_ csv: [String]) -> String {
        guard !csv.isEmpty else { return AppLocalized("No categories enabled") }
        return csv.joined(separator: " · ")
    }

    private func relativeDate(_ d: Date) -> String {
        let secs = Int(Date().timeIntervalSince(d))
        if secs < 60 { return AppLocalized("Just now") }
        let mins = secs / 60
        if mins < 60 { return AppLocalized("\(mins) min ago") }
        let hrs = mins / 60
        if hrs < 24 { return AppLocalized("\(hrs) hr ago") }
        let days = hrs / 24
        return AppLocalized("\(days) day ago")
    }
}
