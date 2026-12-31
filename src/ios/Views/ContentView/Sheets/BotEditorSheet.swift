import SwiftUI
import UIKit

private enum BotFeatureDestination: String, Identifiable {
    case routines
    case approvals
    case aboutMe
    case findings
    case proactivity

    var id: String { rawValue }
}

enum BotEditorAppearanceDefaults {
    static func shape(for bot: BotProfile?) -> BotAvatarShape {
        guard let bot else { return .nephele }
        return bot.flatShape.olympusShape ?? bot.flatShape
    }

    static func color(for bot: BotProfile?) -> String {
        bot?.flatColor ?? shape(for: bot).avatarHex
    }

    static func colorFollowsShape(for bot: BotProfile?) -> Bool {
        bot?.flatColor == nil
    }

    static func savedColor(current: String?, draft: String, edited: Bool) -> String? {
        edited ? draft : current
    }

    static func normalizedHex(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard digits.count == 6,
              digits.unicodeScalars.allSatisfy({
                  CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0)
              }) else { return nil }
        return "#" + digits.uppercased()
    }

    static func hex(_ color: Color) -> String? {
        let uiColor = UIColor(color)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        // UIColor can return extended sRGB values for a Display P3 swatch.
        func byte(_ channel: CGFloat) -> Int { Int((min(1, max(0, channel)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }
}

struct BotEditorSheet: View {
    let existingBot: BotProfile
    let onSaved: (BotProfile) -> Void

    var body: some View {
        NavigationStack {
            BotEditorPage(existingBot: existingBot, onSaved: onSaved)
        }
        .psycheEditorPresentation()
    }
}

/// Creation uses the home navigation stack, so model and provider pages
/// push onto that same stack and Back returns to the in-progress draft.
struct BotEditorPage: View {
    let existingBot: BotProfile?
    let onSaved: (BotProfile) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var botStore = BotStore.shared
    @ObservedObject private var providerStore = ProviderConfigStore.shared
    @ObservedObject private var mcpStore = MCPStore.shared
    @ObservedObject private var skillStore = SkillStore.shared

    @State private var name: String
    @State private var isPrivate: Bool
    @State private var style: String
    @State private var soulBody: String
    @State private var soulLang: String
    @State private var flatShape: BotAvatarShape
    @State private var flatColor: String
    @State private var partialHex: String?
    @State private var colorEdited = false
    @State private var colorFollowsShape: Bool
    @State private var avatarShapeEdited = false
    @State private var modelEntryId: String?
    @State private var creationError: String?
    @State private var thinkingLevel: ThinkingLevel?
    @State private var shellEnabled: Bool
    @State private var browserEnabled: Bool
    @State private var memoryEnabled: Bool
    @State private var subAgentsEnabled: Bool
    @State private var inheritAllMCPServers: Bool
    @State private var selectedMCPIds: Set<String>
    @State private var inheritAllSkills: Bool
    @State private var selectedSkillIds: Set<String>
    @State private var approvalMode: BotApprovalMode
    @State private var autoApproveRules: BotAutoApproveRules
    @State private var alwaysAllow: [String]
    @State private var newAlwaysAllowEntry: String
    @State private var alwaysAllowError: String?
    @State private var didLoadSoul = false
    @State private var isSaving = false
    @State private var addingProvider = false
    @State private var presentedFeature: BotFeatureDestination?

    init(existingBot: BotProfile?, initialIsPrivate: Bool = false, onSaved: @escaping (BotProfile) -> Void = { _ in }) {
        self.existingBot = existingBot
        self.onSaved = onSaved

        let policy = existingBot?.toolPolicy ?? .default
        let allowedMCP = policy.allowedMCPServerIds
        let allowedSkills = policy.allowedSkillIds

        _name = State(initialValue: existingBot?.name ?? "")
        _isPrivate = State(initialValue: existingBot?.isPrivate ?? (!BotStore.shared.bots.isEmpty && initialIsPrivate))
        _style = State(initialValue: "")
        _soulBody = State(initialValue: "")
        _soulLang = State(initialValue: "auto")
        _flatShape = State(initialValue: BotEditorAppearanceDefaults.shape(for: existingBot))
        _flatColor = State(initialValue: BotEditorAppearanceDefaults.color(for: existingBot))
        _colorFollowsShape = State(initialValue: BotEditorAppearanceDefaults.colorFollowsShape(for: existingBot))
        let modelReference = existingBot?.modelIdOverride
        let currentModel = modelReference.flatMap { id in
            try? ProviderConfigStore.shared.chatModel(sessionId: nil, botModelId: id).get()
        }
        _modelEntryId = State(initialValue: currentModel?.id ?? modelReference)
        _thinkingLevel = State(initialValue: existingBot?.thinkingLevelOverride)
        _shellEnabled = State(initialValue: policy.shellEnabled)
        _browserEnabled = State(initialValue: policy.browserEnabled)
        _memoryEnabled = State(initialValue: policy.memoryEnabled)
        _subAgentsEnabled = State(initialValue: policy.subAgentsEnabled)
        _inheritAllMCPServers = State(initialValue: allowedMCP == nil)
        _selectedMCPIds = State(initialValue: Set(allowedMCP ?? []))
        _inheritAllSkills = State(initialValue: allowedSkills == nil)
        _selectedSkillIds = State(initialValue: Set(allowedSkills ?? []))
        _approvalMode = State(initialValue: existingBot?.approvalMode ?? (BotStore.shared.bots.isEmpty ? .ask : .defaultMode))
        _autoApproveRules = State(initialValue: existingBot?.autoApproveRules ?? .default)
        _alwaysAllow = State(initialValue: BotApprovalPolicy.normalizedAlwaysAllowList(existingBot?.alwaysAllow ?? []))
        _newAlwaysAllowEntry = State(initialValue: "")
        _alwaysAllowError = State(initialValue: nil)
    }

    private var isMain: Bool { existingBot?.isMain ?? botStore.bots.isEmpty }

    private var avatarChoices: [BotAvatarShape] {
        guard let existingBot, existingBot.flatShape.olympusShape == nil else {
            return BotAvatarShape.olympusChoices
        }
        return BotAvatarShape.olympusChoices + [existingBot.flatShape]
    }

    private var modelIsValid: Bool {
        BotCreationRules.canSave(isNew: existingBot == nil, selectedID: modelEntryId,
                                 availableIDs: providerStore.chatEntries.map(\.id))
    }

    private var tokenCount: Int { SoulStore.tokenCount(soulBody) }

    private var isOverTokenLimit: Bool { tokenCount > SoulStore.bodyTokenLimit }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isOverTokenLimit
            && partialHex == nil && BotEditorAppearanceDefaults.normalizedHex(flatColor) != nil
            && !isSaving && modelIsValid
            && (existingBot == nil || didLoadSoul)
    }

    var body: some View {
        PsycheSettingsScrollPage {
            identitySection
            avatarSection
            if !isMain {
                PsycheSettingsSection {
                    Toggle("Private Bot", isOn: $isPrivate)
                        .frame(minHeight: PsycheControlHeight.settingsRow)
                }
            }
            modelSection
            personalitySection
            approvalsSection
            allowedToolsSection
            capabilitiesSection
            if existingBot != nil {
                featuresSection
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(Text(LocalizedStringKey(existingBot == nil ? "New Bot" : "Edit Bot")))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if existingBot != nil {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    Task { await save() }
                }
                .disabled(!canSave)
                .accessibilityIdentifier("bot.editor.save")
            }
        }
        .task {
            loadSoulIfNeeded()
        }
        .alert("Couldn’t create Bot", isPresented: Binding(
            get: { creationError != nil }, set: { if !$0 { creationError = nil } }
        )) { Button("OK", role: .cancel) {} } message: {
            Text(verbatim: creationError ?? "")
        }
        .sheet(item: $presentedFeature) { feature in
            featureSheet(feature)
                .psycheEditorPresentation()
        }
        .sheet(isPresented: $addingProvider) {
            AddProviderView().psycheEditorPresentation()
        }
        .onChange(of: inheritAllMCPServers) { inherit in
            guard !inherit, selectedMCPIds.isEmpty else { return }
            selectedMCPIds = Set(mcpStore.servers.filter(\.enabled).map(\.id))
        }
        .onChange(of: inheritAllSkills) { inherit in
            guard !inherit, selectedSkillIds.isEmpty else { return }
            selectedSkillIds = Set(skillStore.skills.filter(\.isEnabled).map(\.id))
        }
    }

    private var identitySection: some View {
        VStack(spacing: PsycheSpacing.xxs) {
            BloubAvatar(name: name, size: 128, live: true,
                        shape: flatShape, expression: existingBot?.flatExpression ?? .curious,
                        hex: flatColor, playground: true)
                .frame(height: 106)
            TextField("Enter Bot name", text: $name)
                .font(PsycheTypography.headlineSmall.weight(.semibold))
                .multilineTextAlignment(.center)
                .submitLabel(.done)
                .frame(minHeight: PsycheControlHeight.standard)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, PsycheSpacing.sm)
    }

    private var avatarSection: some View {
        PsycheSettingsSection("Avatar") {
            VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Shape").font(PsycheTypography.bodyLarge)
                    Spacer()
                    Text(verbatim: flatShape.avatarTitle)
                        .font(PsycheTypography.bodyMedium.weight(.medium))
                        .foregroundStyle(PsycheColors.textSecondary)
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: PsycheSpacing.glassRim), count: 5), spacing: PsycheSpacing.xsPlus) {
                    ForEach(avatarChoices, id: \.self) { shape in avatarChoice(shape) }
                }

                HStack(spacing: PsycheSpacing.sm) {
                    Text("Color").font(PsycheTypography.bodyLarge)
                    ColorPicker("Choose avatar color", selection: avatarColorBinding, supportsOpacity: false)
                        .labelsHidden()
                        .frame(width: 38, height: 38)
                        .accessibilityLabel(Text(verbatim: BotAvatarShape.usesChineseNames
                            ? "自定义头像颜色" : AppLocalized("Choose avatar color")))
                    TextField(flatShape.avatarHex, text: Binding(
                        get: { partialHex ?? flatColor },
                        set: { value in
                            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                            if let normalized = BotEditorAppearanceDefaults.normalizedHex(trimmed) {
                                setAvatarColor(normalized)
                            } else {
                                // Keep the last complete colour on the portrait while typing.
                                partialHex = trimmed
                            }
                        }))
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(PsycheTypography.monoCode)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(Text(verbatim: BotAvatarShape.usesChineseNames
                            ? "头像颜色十六进制值" : AppLocalized("Avatar color in RGB hex")))
                    if !colorFollowsShape || partialHex != nil {
                        Button("Reset") { resetAvatarColor() }
                            .font(PsycheTypography.bodyMedium.weight(.medium))
                            .accessibilityIdentifier("bot.editor.avatar.color.reset")
                    }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6)) {
                    ForEach(BloubStyle.palette, id: \.self) { hex in
                        Button {
                            if flatColor.uppercased() != hex { PsycheHaptics.play(.selection) }
                            setAvatarColor(hex)
                        } label: {
                            Circle().fill(Color(uiColor: BloubStyle.color(hex)))
                                .frame(width: 30, height: 30)
                                .padding(PsycheSpacing.xs)
                                .overlay {
                                    if flatColor.uppercased() == hex { Circle().strokeBorder(.primary, lineWidth: 2) }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: hex))
                        .accessibilityIdentifier("bot.editor.color." + hex)
                        .accessibilityAddTraits(flatColor.uppercased() == hex ? .isSelected : [])
                    }
                }
            }
            .padding(.vertical, PsycheSpacing.xs)
        }
    }

    private func avatarChoice(_ shape: BotAvatarShape) -> some View {
        let isSelected = flatShape == shape
        let color = isSelected ? flatColor : shape.avatarHex
        return Button { selectAvatar(shape) } label: {
            VStack(spacing: PsycheSpacing.xxs) {
                BloubAvatar(name: name, size: 36, live: false, shape: shape,
                            expression: existingBot?.flatExpression ?? .curious, hex: color, playground: true)
                    .frame(height: 37)
                Text(verbatim: shape.avatarTitle)
                    .font(PsycheTypography.micro.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
                    .foregroundStyle(isSelected ? PsycheColors.textPrimary : PsycheColors.textSecondary)
            }
            .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.settingsRow)
            .padding(.horizontal, PsycheSpacing.xxs)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
                        .fill(PsycheColors.interactivePrimaryBg.opacity(0.12))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: shape.avatarTitle))
        .accessibilityIdentifier("bot.editor.shape." + shape.rawValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func selectAvatar(_ shape: BotAvatarShape) {
        guard flatShape != shape else { return }
        PsycheHaptics.play(.selection)
        flatShape = shape
        avatarShapeEdited = true
        partialHex = nil
        if colorFollowsShape {
            flatColor = shape.avatarHex
            colorEdited = true
        }
    }

    private func setAvatarColor(_ color: String) {
        partialHex = nil
        flatColor = color
        colorEdited = true
        colorFollowsShape = false
    }

    private var avatarColorBinding: Binding<Color> {
        Binding(
            get: { Color(uiColor: BloubStyle.color(flatColor)) },
            set: { color in
                guard let hex = BotEditorAppearanceDefaults.hex(color) else { return }
                setAvatarColor(hex)
            }
        )
    }

    private func resetAvatarColor() {
        PsycheHaptics.play(.selection)
        partialHex = nil
        flatColor = flatShape.avatarHex
        colorEdited = true
        colorFollowsShape = true
    }

    // MARK: - Personality

    private var personalitySection: some View {
        PsycheSettingsSection("Personality") {
            TextField("Reply style (optional)", text: $style)
                .frame(minHeight: PsycheControlHeight.settingsRow)
            PsycheSettingsDivider()
            TextEditor(text: $soulBody)
                .font(PsycheTypography.bodyLarge)
                .frame(minHeight: 132)
                .scrollContentBackground(.hidden)
                .accessibilityLabel(Text("Personality"))
            Text(verbatim: AppLocalized("\(tokenCount) / \(SoulStore.bodyTokenLimit) tokens"))
                .font(PsycheTypography.sectionHeader.monospacedDigit())
                .foregroundStyle(isOverTokenLimit ? PsycheColors.statusErrorText : PsycheColors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.bottom, PsycheSpacing.mdPlus)
            if isOverTokenLimit {
                Text("Over the \(SoulStore.bodyTokenLimit)-token limit. Shorten the personality body before saving.")
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .padding(.bottom, PsycheSpacing.md)
            }
        }
    }

    // MARK: - Model & Thinking

    private var selectedEntry: ModelEntry? {
        if existingBot == nil { return providerStore.chatEntries.first { $0.id == modelEntryId } }
        return try? providerStore.chatModel(sessionId: nil, botModelId: modelEntryId).get()
    }

    private var thinkingSteps: [ThinkingLevel] {
        selectedEntry?.selectableThinkingLevels ?? []
    }

    /// An unavailable model may recover after unlocking the keychain. Preserve
    /// its stored preference when editing unrelated Bot details.
    private var savedThinkingLevel: ThinkingLevel? {
        guard let entry = selectedEntry, let level = thinkingLevel else { return thinkingLevel }
        return entry.chatThinkingLevel(for: level)
    }

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheSettingsSection("Model") {
                VStack(spacing: 0) {
                    NavigationLink {
                        BotModelChooser(selection: $modelEntryId, allowDefault: existingBot != nil)
                    } label: {
                        HStack(spacing: PsycheSpacing.smPlus) {
                            Text("Chat Model")
                                .font(PsycheTypography.bodyLarge)
                                .fixedSize(horizontal: false, vertical: true)
                                .layoutPriority(1)
                            Spacer(minLength: PsycheSpacing.sm)
                            if let entry = selectedEntry {
                                BotModelMark(entry: entry)
                                Text(verbatim: entry.model.displayName)
                                    .foregroundStyle(PsycheColors.textSecondary)
                                    .lineLimit(1).truncationMode(.middle)
                                if existingBot != nil && modelEntryId == nil {
                                    PsycheStatusBadge(title: Text("Default"), icon: .checkCircle)
                                }
                            } else if modelEntryId != nil {
                                PsycheStatusBadge(title: Text("Unavailable"), tone: .warning)
                            } else {
                                Text("Select a model").foregroundStyle(PsycheColors.textSecondary)
                            }
                            PsycheIconView(systemName: "chevron.right", size: PsycheIconMetrics.compact)
                                .foregroundStyle(PsycheColors.textSecondary)
                        }
                        .frame(minHeight: PsycheControlHeight.settingsRow)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PsycheNavigationButtonStyle(plain: true))
                    .accessibilityIdentifier("bot.editor.model")
                    let levels = thinkingSteps
                    if !levels.isEmpty {
                        PsycheSettingsDivider()
                        BotThinkingControl(levels: levels, selection: $thinkingLevel)
                            .frame(minHeight: PsycheControlHeight.settingsRow)
                    }
                }
            }
            if !modelIsValid {
                Text("Choose a model before creating this Bot.")
                    .font(PsycheTypography.sectionHeader)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .padding(.horizontal, PsycheSpacing.lg)
                    .accessibilityIdentifier("bot.editor.model.required")
                if providerStore.chatEntries.isEmpty {
                    BotProviderActions(hasProviders: !providerStore.instances.isEmpty, adding: $addingProvider)
                        .padding(.horizontal, PsycheSpacing.lg)
                }
            }
        }
        .onChange(of: modelEntryId) { _ in
            if let current = thinkingLevel, !thinkingSteps.contains(current) {
                thinkingLevel = selectedEntry?.chatThinkingLevel(for: current)
            }
        }
    }

    // MARK: - Capabilities

    private var capabilitiesSection: some View {
        PsycheSettingsSection("Capabilities") {
            Toggle("Shell & Terminal (iSH)", isOn: $shellEnabled).frame(minHeight: PsycheControlHeight.settingsRow)
            PsycheSettingsDivider()
            Toggle("Built-in Browser", isOn: $browserEnabled)
                .frame(minHeight: PsycheControlHeight.settingsRow)
            PsycheSettingsDivider()
            Toggle("Per-Bot Memory", isOn: $memoryEnabled)
                .frame(minHeight: PsycheControlHeight.settingsRow)
            PsycheSettingsDivider()
            Toggle("Sub-Agents", isOn: $subAgentsEnabled)
                .frame(minHeight: PsycheControlHeight.settingsRow)

            PsycheSettingsDivider()
            Toggle("Inherit All Enabled MCP Servers", isOn: $inheritAllMCPServers)
                .frame(minHeight: PsycheControlHeight.settingsRow)

            if !inheritAllMCPServers {
                if mcpStore.servers.isEmpty {
                    PsycheEmptyState(icon: .mcp, title: Text("No MCP servers configured"))
                        .foregroundStyle(PsycheColors.textSecondary)
                } else {
                    ForEach(mcpStore.servers) { server in
                        PsycheSettingsDivider()
                        Toggle(isOn: mcpBinding(for: server.id)) {
                            VStack(alignment: .leading, spacing: PsycheSpacing.px) {
                                Text(verbatim: server.id)
                                if !server.enabled {
                                    Text("Globally disabled")
                                        .font(PsycheTypography.bodySmall)
                                        .foregroundStyle(PsycheColors.textTertiary)
                                }
                            }
                        }
                        .frame(minHeight: PsycheControlHeight.settingsRow)
                    }
                }
            }

            PsycheSettingsDivider()
            Toggle("Inherit All Enabled Skills", isOn: $inheritAllSkills)
                .frame(minHeight: PsycheControlHeight.settingsRow)

            if !inheritAllSkills {
                if skillStore.skills.isEmpty {
                    PsycheEmptyState(icon: .skills, title: Text("No skills installed"))
                        .foregroundStyle(PsycheColors.textSecondary)
                } else {
                    ForEach(skillStore.skills) { skill in
                        PsycheSettingsDivider()
                        Toggle(isOn: skillBinding(for: skill.id)) {
                            VStack(alignment: .leading, spacing: PsycheSpacing.px) {
                                Text(verbatim: skill.name)
                                if !skill.description.isEmpty {
                                    Text(verbatim: skill.description)
                                        .font(PsycheTypography.bodySmall)
                                        .foregroundStyle(PsycheColors.textTertiary)
                                }
                                if !skill.isEnabled {
                                    Text("Globally disabled")
                                        .font(PsycheTypography.bodySmall)
                                        .foregroundStyle(PsycheColors.textTertiary)
                                }
                            }
                        }
                        .frame(minHeight: PsycheControlHeight.settingsRow)
                    }
                }
            }
        }
    }

    private func mcpBinding(for serverId: String) -> Binding<Bool> {
        Binding(
            get: { selectedMCPIds.contains(serverId) },
            set: { isOn in
                if isOn {
                    selectedMCPIds.insert(serverId)
                } else {
                    selectedMCPIds.remove(serverId)
                }
            }
        )
    }

    private func skillBinding(for skillId: String) -> Binding<Bool> {
        Binding(
            get: { selectedSkillIds.contains(skillId) },
            set: { isOn in
                if isOn {
                    selectedSkillIds.insert(skillId)
                } else {
                    selectedSkillIds.remove(skillId)
                }
            }
        )
    }

    // MARK: - Approvals

    private var approvalsSection: some View {
        PsycheSettingsSection("Approvals") {
            HStack {
                Text("Approval Mode")
                Spacer()
                Menu {
                    Picker("Approval Mode", selection: $approvalMode) {
                        ForEach(BotApprovalMode.allCases, id: \.self) { mode in
                            Text(verbatim: mode.localizedDisplayName).tag(mode)
                        }
                    }
                } label: {
                    HStack(spacing: PsycheSpacing.xsPlus) {
                        Text(verbatim: approvalMode.localizedDisplayName)
                        PsycheIconView(.chevronUpDown, size: PsycheIconMetrics.compact)
                    }
                    .foregroundStyle(PsycheColors.textSecondary)
                    .frame(minHeight: PsycheControlHeight.standard)
                }
                .buttonStyle(.plain)
            }
            .frame(minHeight: PsycheControlHeight.settingsRow)
            if approvalMode != .full {
                PsycheSettingsDivider()
                Toggle("Own-file reads", isOn: $autoApproveRules.ownFileReads)
                    .frame(minHeight: PsycheControlHeight.settingsRow)
                if approvalMode != .ask {
                    PsycheSettingsDivider()
                    Toggle("Read-only shell commands", isOn: $autoApproveRules.readOnlyShell)
                        .frame(minHeight: PsycheControlHeight.settingsRow)
                    PsycheSettingsDivider()
                    Toggle("Read-only browser actions", isOn: $autoApproveRules.readOnlyBrowser)
                        .frame(minHeight: PsycheControlHeight.settingsRow)
                    PsycheSettingsDivider()
                    Toggle("Web search", isOn: $autoApproveRules.webSearch)
                        .frame(minHeight: PsycheControlHeight.settingsRow)
                }
            }
            Text(verbatim: approvalMode.localizedDetail)
                .font(PsycheTypography.sectionHeader)
                .foregroundStyle(PsycheColors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, PsycheSpacing.mdPlus)
        }
    }

    private var allowedToolsSection: some View {
        PsycheSettingsSection("Always allowed tools", footer: "Matching tools can write, delete, or send without asking. Use * to match multiple names.") {
            VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                HStack(spacing: PsycheSpacing.sm) {
                    TextField("Tool name or pattern", text: $newAlwaysAllowEntry)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    let canAdd = !newAlwaysAllowEntry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && alwaysAllow.count < BotApprovalPolicy.maxAlwaysAllowEntries
                    let emphasis: PsycheActionEmphasis = canAdd ? .primary : .secondary
                    PsycheActionButton("Add", emphasis: emphasis, fillsWidth: false, action: addAlwaysAllowEntry)
                        .disabled(!canAdd)
                }

                Text(verbatim: "\(alwaysAllow.count) / \(BotApprovalPolicy.maxAlwaysAllowEntries)")
                    .font(PsycheTypography.bodySmall.monospacedDigit())
                    .foregroundStyle(alwaysAllow.count >= BotApprovalPolicy.maxAlwaysAllowEntries ? PsycheColors.statusErrorText : PsycheColors.textSecondary)

                if let alwaysAllowError {
                    PsycheNotice(title: Text(verbatim: alwaysAllowError), tone: .error)
                }
            }

            .padding(.vertical, PsycheSpacing.md)
            ForEach(alwaysAllow, id: \.self) { entry in
                    PsycheSettingsDivider()
                    HStack(spacing: PsycheSpacing.sm) {
                        Text(verbatim: entry)
                        Spacer(minLength: PsycheSpacing.sm)
                        PsycheIconButton(icon: .minusCircle, label: Text(verbatim: AppLocalized("Remove \(entry)")),
                                         emphasis: .destructive) {
                            removeAlwaysAllowEntry(entry)
                        }
                    }
            }
        }
    }

    private func addAlwaysAllowEntry() {
        switch BotApprovalPolicy.addAlwaysAllowEntry(newAlwaysAllowEntry, to: alwaysAllow) {
        case .success(let next):
            if alwaysAllow != next { PsycheHaptics.play(.snap) }
            alwaysAllow = next
            newAlwaysAllowEntry = ""
            alwaysAllowError = nil
        case .failure(let error):
            PsycheHaptics.play(.warning)
            alwaysAllowError = AppLocalized(String.LocalizationValue(stringLiteral: error.message))
        }
    }

    private func removeAlwaysAllowEntry(_ entry: String) {
        PsycheHaptics.play(.tap)
        alwaysAllow.removeAll { $0 == entry }
        alwaysAllowError = nil
    }

    // MARK: - Features

    private var featuresSection: some View {
        PsycheSettingsSection("Bot features") {
            featureButton("Routines", "clock.arrow.circlepath", .routines)
            PsycheSettingsDivider()
            featureButton("Approvals", "hand.raised", .approvals)
            PsycheSettingsDivider()
            featureButton("About Me", "person.text.rectangle", .aboutMe)
            PsycheSettingsDivider()
            featureButton("Findings", "list.bullet.rectangle", .findings)
            PsycheSettingsDivider()
            featureButton("Proactivity", "bolt", .proactivity)
        }
    }

    private func featureButton(
        _ title: LocalizedStringKey, _ icon: String, _ feature: BotFeatureDestination
    ) -> some View {
        Button {
            PsycheHaptics.play(.panel)
            presentedFeature = feature
        } label: {
            HStack(spacing: PsycheSpacing.md) {
                PsycheIconView(systemName: icon, size: PsycheIconMetrics.action)
                Text(title)
                Spacer()
                PsycheIconView(systemName: "chevron.right", size: PsycheIconMetrics.compact)
                    .foregroundStyle(PsycheColors.textTertiary)
            }
            .frame(minHeight: PsycheControlHeight.settingsRow)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func featureSheet(_ feature: BotFeatureDestination) -> some View {
        if let bot = existingBot {
            switch feature {
            case .routines:
                BotRoutineListView(botId: bot.id, botName: bot.name)
            case .approvals:
                BotApprovalInboxView(botId: bot.id, botName: bot.name)
            case .aboutMe:
                BotAboutMeView(botName: bot.name, isPrivate: bot.isPrivate)
            case .findings:
                BotFindingsView(botId: bot.id, botName: bot.name)
            case .proactivity:
                BotProactivityView(botId: bot.id, botName: bot.name)
            }
        }
    }

    // MARK: - Load / save

    private func loadSoulIfNeeded() {
        guard !didLoadSoul else { return }
        didLoadSoul = true
        guard let existingBot,
              let soul = SoulStore.load(botId: existingBot.id) else { return }
        style = soul.metadata.style
        soulBody = soul.body
        soulLang = soul.metadata.lang
    }

    private func save() async {
        guard canSave else { return }
        isSaving = true
        defer { isSaving = false }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let policy = BotToolPolicy(
            shellEnabled: shellEnabled,
            browserEnabled: browserEnabled,
            memoryEnabled: memoryEnabled,
            subAgentsEnabled: subAgentsEnabled,
            allowedMCPServerIds: inheritAllMCPServers ? nil : selectedMCPIds.sorted(),
            allowedSkillIds: inheritAllSkills ? nil : selectedSkillIds.sorted()
        )
        let normalizedAlwaysAllow = BotApprovalPolicy.normalizedAlwaysAllowList(alwaysAllow)

        if let existingBot {
            var metadata = SoulStore.load(botId: existingBot.id)?.metadata ?? .default
            metadata.name = trimmedName
            metadata.style = style
            metadata.lang = soulLang
            let soulFile = SoulFile(metadata: metadata, body: soulBody)

            var updated = botStore.bot(id: existingBot.id) ?? existingBot
            updated.name = trimmedName
            updated.isPrivate = isMain ? existingBot.isPrivate : isPrivate
            if avatarShapeEdited { updated.flatShape = flatShape }
            updated.flatColor = colorFollowsShape && colorEdited
                ? nil
                : BotEditorAppearanceDefaults.savedColor(current: updated.flatColor,
                                                         draft: flatColor, edited: colorEdited)
            updated.modelIdOverride = modelEntryId
            updated.thinkingLevelOverride = savedThinkingLevel
            updated.toolPolicy = policy
            updated.approvalMode = approvalMode
            updated.autoApproveRules = autoApproveRules
            updated.alwaysAllow = normalizedAlwaysAllow

            await botStore.updateBot(updated, soulFile: soulFile)
            PsycheHaptics.play(botStore.lastPersistenceError == nil ? .success : .error)
            var saved = botStore.bot(id: updated.id) ?? updated
            saved.approvalMode = updated.approvalMode
            saved.autoApproveRules = updated.autoApproveRules
            saved.alwaysAllow = updated.alwaysAllow
            onSaved(saved)
        } else {
            guard let created = await botStore.createBot(
                name: trimmedName,
                flatColor: colorFollowsShape ? nil : flatColor,
                isPrivate: isPrivate,
                flatShape: flatShape,
                flatExpression: .curious,
                modelIdOverride: modelEntryId,
                thinkingLevelOverride: savedThinkingLevel,
                toolPolicy: policy,
                approvalMode: approvalMode,
                autoApproveRules: autoApproveRules,
                alwaysAllow: normalizedAlwaysAllow,
                soulStyle: style,
                soulLang: soulLang,
                soulBody: soulBody
            ) else {
                PsycheHaptics.play(.error)
                creationError = botStore.lastPersistenceError ?? AppLocalized("Choose a model before creating this Bot.")
                return
            }
            PsycheHaptics.play(botStore.lastPersistenceError == nil ? .success : .warning)
            onSaved(created)
        }
        dismiss()
    }
}

// MARK: - Localized display

extension BotApprovalMode {
    var localizedDisplayName: String {
        AppLocalized(String.LocalizationValue(stringLiteral: displayName))
    }

    var localizedDetail: String {
        AppLocalized(String.LocalizationValue(stringLiteral: detail))
    }
}
