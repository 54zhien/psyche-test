import SwiftUI
import UIKit

struct EnvironmentVariablesView: View {
    @StateObject private var store = EnvVarStore.shared
    @StateObject private var privacy = EnvVarPrivacyStore.shared
    var creationRequestID: UUID? = nil
    @State private var searchText = ""
    @State private var editor: EnvVarEditorDraft?
    @State private var revealedKeys: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copiedId: String?

    private var filteredEntries: [EnvVarEntry] {
        if searchText.isEmpty {
            return store.entries
        }
        return store.entries.filter { $0.key.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        List {
            Section {
                Toggle("Privacy Mode", isOn: $privacy.enabled)
                    .settingsSwitchTint()
                    .settingsListCardRow()
            } footer: {
                Text("When enabled, any environment variable value that appears in shell-execute output is replaced with a masked form (e.g. `sk-1********ajhks`) before reaching the model. Values shorter than 8 characters become all `*`. The user-visible output in chat is unchanged.")
                    .settingsSectionFooter()
            }
            .listSectionSeparator(.hidden)

            if store.entries.isEmpty {
                Section {
                    VStack(spacing: 8) {
                        PsycheIconView(.navTerminal, size: 28)
                            .foregroundStyle(PsycheColors.iconPrimary)
                            .accessibilityHidden(true)
                        Text("No Environment Variables")
                            .font(.headline)
                        Text("Add variables like API keys or tokens that will be available in the shell environment.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                    .settingsListCardRow()
                }
                .listSectionSeparator(.hidden)
            } else {
                ForEach(filteredEntries) { entry in
                    envVarRow(entry)
                }
                .onDelete(perform: deleteEntries)
            }
        }
        .settingsGroupedCanvas()
        .searchable(text: $searchText, prompt: "Filter by name")
        .navigationTitle("Environment Variables")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editor = EnvVarEditorDraft()
                } label: {
                    PsycheIconView(.plus, size: PsycheIconMetrics.action)
                        .foregroundStyle(PsycheColors.iconPrimary)
                        .accessibilityLabel(Text("Add Environment Variable"))
                }
            }
        }
        .sheet(item: $editor) { draft in
            EnvVarFormSheet(store: store, draft: draft)
        }
        .onAppear {
            guard let creationRequestID,
                  let pending = DeepLinkCoordinator.shared.takeEnvironmentDraft(id: creationRequestID)
            else { return }
            let key = pending.key.uppercased()
            if let existing = store.entries.first(where: { $0.key == key }) {
                // Let the user inspect or replace the value. A deep link must
                // never silently enable a disabled variable.
                edit(existing, proposedValue: pending.value, fromLink: true)
            } else {
                editor = EnvVarEditorDraft(key: key, value: pending.value, note: pending.note)
            }
        }
    }

    private func edit(_ entry: EnvVarEntry, proposedValue: String = "", fromLink: Bool = false) {
        let enabled = store.isEnabled(id: entry.id)
        editor = EnvVarEditorDraft(
            existing: entry, key: entry.key,
            value: proposedValue.isEmpty ? (store.value(forKey: entry.key) ?? "") : proposedValue,
            note: entry.note, enabled: enabled, highlightEnabled: fromLink && !enabled
        )
    }

    @ViewBuilder
    private func envVarRow(_ entry: EnvVarEntry) -> some View {
        let isRevealed = revealedKeys.contains(entry.id)
        let currentValue = store.value(forKey: entry.key) ?? ""
        // [T-envvar-disable]
        let isEnabled = store.isEnabled(id: entry.id)
        let isDuplicate = store.duplicateKeys.contains(entry.key)

        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.key)
                        .font(.system(.body, design: .monospaced))
                        .fontWeight(.medium)
                        .foregroundStyle(isEnabled ? .primary : .secondary)
                    if !isEnabled {
                        // Own key, not the shared "Disabled": zh-Hans reads 已禁用
                        // here (matching Android), while other screens keep 已停用.
                        EnvVarBadge(text: AppLocalized("Disabled (environment variable)"), color: .secondary)
                    }
                    if isDuplicate {
                        EnvVarBadge(text: AppLocalized("Duplicate name"), color: .orange)
                    }
                }
                Text(isRevealed ? currentValue : (currentValue.isEmpty ? "" : "••••••••"))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    // [T-shortcut-envvar] Shortcut-stored values can be long,
                    // multi-line text; keep the row compact when revealed.
                    .lineLimit(6)
                if !entry.note.isEmpty {
                    Text(entry.note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer()

            HStack(spacing: 0) {
                Button {
                    if isRevealed {
                        revealedKeys.remove(entry.id)
                    } else {
                        revealedKeys.insert(entry.id)
                    }
                } label: {
                    PsycheIconView(isRevealed ? .eyeSlash : .eye, size: 20)
                        .foregroundStyle(PsycheColors.iconSecondary)
                        .frame(minWidth: PsycheControlHeight.standard, minHeight: PsycheControlHeight.standard)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PsychePressableButtonStyle())
                .accessibilityLabel(isRevealed ? Text("Hide Value") : Text("Reveal Value"))

                Button {
                    UIPasteboard.general.string = "\(entry.key)=\(currentValue)"
                    withAnimation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion)) { copiedId = entry.id }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        withAnimation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion)) { if copiedId == entry.id { copiedId = nil } }
                    }
                } label: {
                    PsycheIconView(copiedId == entry.id ? .check : .copy, size: 20)
                        .foregroundStyle(copiedId == entry.id ? PsycheColors.statusSuccessText : PsycheColors.iconSecondary)
                        .frame(minWidth: PsycheControlHeight.standard, minHeight: PsycheControlHeight.standard)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PsychePressableButtonStyle())
                .accessibilityLabel(Text("Copy"))
                .accessibilityValue(copiedId == entry.id ? Text("Copied") : Text(verbatim: ""))
            }
        }
        .opacity(isEnabled ? 1 : 0.6)
        .settingsListCardRow(minHeight: PsycheMetrics.Settings.navRowMinHeight)
        .onTapGesture {
            edit(entry)
        }
        .accessibilityAction(named: Text("Edit")) {
            edit(entry)
        }
        // [T-envvar-disable] Swiping left shows Delete and, beside it,
        // Disable / Enable. Declaring swipeActions replaces the implicit
        // onDelete swipe, so Delete is listed here (first = full swipe, as
        // before).
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                store.delete(id: entry.id)
            } label: {
                PsycheLabel(AppLocalized("Delete"), icon: .trash)
            }
            Button {
                store.setEnabled(id: entry.id, !isEnabled)
            } label: {
                PsycheLabel(isEnabled ? AppLocalized("Disable") : AppLocalized("Enable"),
                            icon: isEnabled ? .pauseCircle : .playCircle)
            }
            .tint(isEnabled ? .gray : .green)
        }
    }

    private func deleteEntries(at offsets: IndexSet) {
        let entriesToDelete = offsets.map { filteredEntries[$0] }
        for entry in entriesToDelete {
            store.delete(id: entry.id)
        }
    }
}

// MARK: - Form Sheet

/// Capture the initial fields and the edit target together, including for
/// deep links that supply a value before the sheet's first layout pass.
private struct EnvVarEditorDraft: Identifiable {
    let id = UUID()
    var existing: EnvVarEntry? = nil
    var key = ""
    var value = ""
    var note = ""
    var enabled = true
    var highlightEnabled = false
}

private struct EnvVarFormSheet: View {
    @ObservedObject var store: EnvVarStore
    @State var draft: EnvVarEditorDraft
    @Environment(\.dismiss) private var dismiss
    @State private var showingDeleteConfirm = false
    @State private var showsValue = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case key, value, note }

    private var duplicate: Bool {
        draft.key != draft.existing?.key && store.entries.contains { $0.key == draft.key }
    }

    private var isValid: Bool {
        EnvVarStore.isValidKey(draft.key) && !duplicate
    }

    var body: some View {
        PsycheFittedSheet(
            title: draft.existing == nil ? "Add Variable" : "Edit Variable",
            actionTitle: draft.existing == nil ? "Add" : "Save",
            isActionDisabled: !isValid, confirm: save, spacing: 12
        ) {
            nameField
            PsycheSettingsDivider(leadingInset: 0)
            valueField
            PsycheSettingsDivider(leadingInset: 0)
            VStack(alignment: .leading, spacing: 2) {
                fieldLabel("Note")
                TextField("Describe what this variable is for (optional)", text: $draft.note, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($focusedField, equals: .note)
                    .frame(minHeight: 44, alignment: .leading)
            }
            if draft.existing != nil {
                PsycheSettingsDivider(leadingInset: 0)
                Toggle(isOn: $draft.enabled) {
                    HStack(spacing: 8) {
                        if draft.highlightEnabled && !draft.enabled {
                            PsycheIconView(.warningCircle, size: 18)
                                .foregroundStyle(PsycheColors.statusWarningText)
                                .accessibilityHidden(true)
                        }
                        Text("Enabled")
                    }
                }
                .settingsSwitchTint()
                .frame(minHeight: 44)
                PsycheSettingsDivider(leadingInset: 0)
                Button(role: .destructive) { showingDeleteConfirm = true } label: {
                    Text("Delete Variable")
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(PsycheColors.statusErrorText)
            }
        }
        .alert(AppLocalized("Delete this variable?"), isPresented: $showingDeleteConfirm) {
            Button(AppLocalized("Delete"), role: .destructive) {
                if let existing = draft.existing { store.delete(id: existing.id) }
                dismiss()
            }
            Button(AppLocalized("Cancel"), role: .cancel) {}
        }
        .task {
            // Transfer focus away from the terminal/chat before requesting it
            // inside a newly presented sheet. Do not steal a manual field tap.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            guard draft.existing == nil else { return }
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, focusedField == nil else { return }
            focusedField = isValid ? .value : .key
        }
    }

    private func fieldLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(PsycheColors.textSecondary)
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 2) {
            fieldLabel("Name")
            TextField("e.g. API_KEY", text: Binding(
                get: { draft.key },
                set: { draft.key = $0.uppercased() }
            ))
            .font(.system(.body, design: .monospaced))
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .focused($focusedField, equals: .key)
            .submitLabel(.next)
            .onSubmit { focusedField = .value }
            .frame(minHeight: 44)
            if !draft.key.isEmpty && !isValid {
                Text(duplicate ? AppLocalized("Duplicate name")
                     : AppLocalized("Must start with a letter and contain only letters, digits, and underscores."))
                    .font(.footnote)
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var valueField: some View {
        VStack(alignment: .leading, spacing: 2) {
            fieldLabel("Value")
            HStack(spacing: 6) {
                Group {
                    if EnvVarStore.isShortcutKey(draft.key) {
                        // Shortcuts are allowed to store multi-line text.
                        TextField("Enter or paste a value", text: $draft.value, axis: .vertical)
                            .lineLimit(1...8)
                    } else if showsValue {
                        TextField("Enter or paste a value", text: $draft.value)
                            .submitLabel(.next)
                            .onSubmit { focusedField = .note }
                    } else {
                        SecureField("Enter or paste a value", text: $draft.value)
                            .textContentType(.oneTimeCode)
                            .submitLabel(.next)
                            .onSubmit { focusedField = .note }
                    }
                }
                .font(.system(.body, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focusedField, equals: .value)
                .privacySensitive()
                if !EnvVarStore.isShortcutKey(draft.key) {
                    Button {
                        let keepFocus = focusedField == .value
                        showsValue.toggle()
                        if keepFocus {
                            DispatchQueue.main.async { focusedField = .value }
                        }
                    } label: {
                        PsycheIconView(showsValue ? .eyeSlash : .eye, size: 20)
                            .foregroundStyle(PsycheColors.iconSecondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showsValue ? Text("Hide Value") : Text("Reveal Value"))
                }
            }
            .frame(minHeight: 44)
        }
    }

    private func save() {
        guard isValid else { return }
        let note = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = draft.existing {
            store.update(id: existing.id, key: draft.key, value: draft.value, note: note)
            if store.isEnabled(id: existing.id) != draft.enabled {
                store.setEnabled(id: existing.id, draft.enabled)
            }
        } else {
            store.add(key: draft.key, value: draft.value, note: note)
        }
        dismiss()
    }
}

/// [T-envvar-disable] Small capsule tag on a variable row.
private struct EnvVarBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
            .lineLimit(1)
            .fixedSize()
    }
}
