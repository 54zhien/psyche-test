import SwiftUI

struct BotProviderActions: View {
    let hasProviders: Bool
    @Binding var adding: Bool

    var body: some View {
        VStack(spacing: PsycheSpacing.sm) {
            PsycheActionButton("Add AI Provider", icon: .plus, emphasis: .accent, feedback: .panel) {
                adding = true
            }
            if hasProviders {
                NavigationLink { ProviderInstancesView() } label: {
                    Text("Model Providers")
                        .font(PsycheTypography.bodyMedium.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, PsycheSpacing.sm)
    }
}

struct BotModelMark: View {
    let entry: ModelEntry

    var body: some View {
        let instance = ProviderConfigStore.shared.instance(for: entry.providerInstanceId)
        ModelBrandMark(model: entry.model, providerBrand: instance.flatMap { ProviderBrand.resolve($0) }, size: 20)
            .accessibilityHidden(true)
    }
}

/// The creation form requires an explicit chat model. Existing Bots can
/// continue to inherit the user's global default.
struct BotModelChooser: View {
    @Binding var selection: String?
    let allowDefault: Bool
    @ObservedObject private var providers = ProviderConfigStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var addingProvider = false

    private var matchingEntries: [ModelEntry] {
        providers.chatEntries.filter { entry in
            let provider = providers.instance(for: entry.providerInstanceId)?.label ?? ""
            return query.isEmpty || entry.model.displayName.localizedCaseInsensitiveContains(query)
                || provider.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        PsycheSettingsScrollPage {
            PsycheSearchField(query: $query)
                .padding(.horizontal, PsycheMetrics.Settings.pageInset)
            PsycheSettingsSection("Select a model") {
                let entries = matchingEntries
                if allowDefault && query.isEmpty {
                    choice(nil, title: AppLocalized("Default"), provider: "")
                }
                ForEach(entries) { entry in
                    let name = entry.model.displayName
                    let provider = providers.instance(for: entry.providerInstanceId)?.label ?? ""
                    if (allowDefault && query.isEmpty) || entry.id != entries.first?.id {
                        PsycheRule()
                    }
                    choice(entry, title: name, provider: provider)
                }
                if entries.isEmpty {
                    PsycheEmptyState(
                        icon: query.isEmpty ? .cpu : .search,
                        title: query.isEmpty ? Text("No available models") : Text("No matches")
                    )
                }
            }
            BotProviderActions(hasProviders: !providers.instances.isEmpty, adding: $addingProvider)
                .padding(.horizontal, PsycheMetrics.Settings.pageInset)
        }
        .sheet(isPresented: $addingProvider) {
            AddProviderView().psycheEditorPresentation()
        }
        .navigationTitle("Select a model")
        .navigationBarTitleDisplayMode(.inline)
        .environment(\.psycheSettingsSectionGap, PsycheMetrics.Settings.sectionGap)
    }

    private func choice(_ entry: ModelEntry?, title: String, provider: String) -> some View {
        Button {
            if selection != entry?.id {
                selection = entry?.id
                PsycheHaptics.play(.selection)
            }
            dismiss()
        } label: {
            HStack(spacing: PsycheSpacing.md) {
                if let entry { BotModelMark(entry: entry) }
                else { PsycheIconView(systemName: "slider.horizontal.3", size: PsycheIconMetrics.menu) }
                VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                    Text(verbatim: title).font(PsycheTypography.bodyLarge)
                    if !provider.isEmpty {
                        Text(verbatim: provider).font(PsycheTypography.bodySmall).foregroundStyle(PsycheColors.textSecondary)
                    }
                }
                Spacer(minLength: PsycheSpacing.xs)
                if entry?.id == selection {
                    PsycheIconView(systemName: "checkmark", size: PsycheIconMetrics.inline).foregroundStyle(PsycheColors.iconAccent)
                }
            }
            .padding(.vertical, PsycheSpacing.sm)
            .frame(minHeight: PsycheControlHeight.settingsRow)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(entry?.id == selection ? .isSelected : [])
    }
}
