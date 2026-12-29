#if DEBUG || PSYCHE_CATALOG
import SwiftUI

struct CatalogModelBrowser: View {
    @Binding var choice: CatalogModelChoice
    @State private var query = ""

    private var available: [PsycheOption<CatalogModel>] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return CatalogModel.allCases.filter {
            key.isEmpty || ($0.rawValue + " " + $0.description).localizedCaseInsensitiveContains(key)
        }.map { model in
            PsycheOption(id: model, title: Text(verbatim: model.rawValue),
                         detail: Text(verbatim: model.description), icon: .cpu)
        }
    }

    var body: some View {
        PsycheSearchField(query: $query, prompt: Text("按名称或能力查找"))
        if available.isEmpty {
            PsycheEmptyState(icon: .search, title: Text("没有匹配的模型"),
                             actionTitle: Text("清除搜索"), action: { query = "" })
        } else {
            PsycheChoiceList(options: available, selection: $choice.model)
        }
        if choice.model != .compact {
            PsycheRule()
            CatalogEffortControl(choice: $choice)
        }
        CatalogFootnote("选择即时生效。模型与能力都是本地示例。")
    }
}

struct CatalogModels: View {
    @EnvironmentObject private var session: CatalogSession
    @State private var floating = false

    var body: some View {
        CatalogPage {
            PsycheCard(surface: .inset) {
                Text("当前模型").font(PsycheTypography.labelLarge).foregroundStyle(PsycheColors.textSecondary)
                Text(verbatim: session.data.model.model.rawValue).font(PsycheTypography.headlineSmall)
                CatalogFootnote(session.data.model.current.isEmpty ? "由模型自动处理思考过程。" :
                                    "思考强度 · \(session.data.model.current)")
                PsycheActionButton("在悬浮面板中选择", icon: .sliders, emphasis: .glass) { floating = true }
            }
            PsycheSection(title: Text("可用模型")) {
                CatalogModelBrowser(choice: $session.data.model)
            }
        }
        .navigationTitle("模型选择").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) { CatalogOptionsButton().disabled(floating) }
        }
        .psycheFloatingPanel(isPresented: $floating, title: Text("选择模型")) {
            CatalogModelBrowser(choice: $session.data.model)
        }
    }
}

struct CatalogPreferences: View {
    @EnvironmentObject private var session: CatalogSession
    @State private var presented: Sheet?
    @State private var reset = false

    enum Sheet: String, Identifiable {
        case profile, authorization
        var id: Self { self }
    }

    var body: some View {
        CatalogPage {
            Button { presented = .profile } label: {
                VStack(spacing: PsycheSpacing.md) {
                    PsychePortrait(shape: session.data.profile.shape, size: 84)
                        .padding(.vertical, PsycheSpacing.md)
                    Text(verbatim: session.data.profile.name).font(PsycheTypography.headlineSmall)
                    if !session.data.profile.note.isEmpty {
                        Text(verbatim: session.data.profile.note).font(PsycheTypography.bodyMedium)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    Text("编辑资料").font(PsycheTypography.labelLarge).foregroundStyle(PsycheColors.messageHighlight)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(PsychePressableButtonStyle())
            .foregroundStyle(PsycheColors.textPrimary)
            PsycheSettingsSection("小助手", footer: "这些选择也会出现在首页和与该角色的对话中。") {
                PsycheSettingsNavRow("模型与思考强度", icon: .cpu) {
                    Text(verbatim: session.data.model.model.rawValue)
                        .font(PsycheTypography.bodyMedium).foregroundStyle(PsycheColors.textSecondary)
                } destination: { CatalogModels() }
                PsycheSettingsDivider()
                PsycheSettingsActionRow("工具授权", icon: .shieldCheck, showsDisclosure: true,
                                        action: { presented = .authorization }) {
                    session.data.receipt.title.font(PsycheTypography.bodySmall).foregroundStyle(PsycheColors.textSecondary)
                }
            }
            PsycheSettingsSection("首页显示", footer: "只改变示例会话的显示。") {
                PsycheSettingsToggleRow("显示消息预览", systemImage: "eye", isOn: $session.data.previewText)
                PsycheSettingsDivider()
                PsycheSettingsToggleRow("紧凑列表", subtitle: "收紧行与行之间的留白", systemImage: "list.bullet",
                                         isOn: $session.data.compactList)
                PsycheSettingsDivider()
                PsycheSettingsToggleRow("显示未读数量", systemImage: "bubble.left", isOn: $session.data.notifications)
            }
            PsycheSettingsSection {
                PsycheSettingsActionRow("恢复角色资料", icon: .restore, isDestructive: true) { reset = true }
                    .disabled(session.data.profile == CatalogProfile())
                    .confirmationDialog("恢复默认名称、头像和备注？", isPresented: $reset, titleVisibility: .visible) {
                        Button("恢复默认资料", role: .destructive) { session.data.profile = CatalogProfile() }
                        Button("取消", role: .cancel) {}
                    }
            }
        }
        .psycheSettingsScope()
        .environment(\.psycheSettingsShowsLeadingIcons, true)
        .navigationTitle("Bot 设置").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .navigationBarTrailing) { CatalogOptionsButton() } }
        .sheet(item: $presented) { item in
            switch item {
            case .profile:
                CatalogProfileEditor()
            case .authorization:
                PsycheFittedSheet(title: "工具授权") {
                    CatalogSharedApproval(entry: .settings, flat: true)
                }
            }
        }
    }
}

private struct CatalogProfileEditor: View {
    @EnvironmentObject private var session: CatalogSession

    var body: some View {
        PsycheEditorSheet(title: Text("编辑资料"), value: session.data.profile,
                          validate: { $0.valid }, save: { profile in
            session.data.profile = profile
            session.data.profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            PsycheHaptics.play(.success)
        }) { profile in
            PsycheField(label: Text("名称"), text: profile.name, placeholder: Text("输入角色名称"),
                        feedback: CatalogInputs.nameFeedback(profile.wrappedValue.name))
            PsycheField(label: Text("备注"), text: profile.note, placeholder: Text("描述这个角色的用途"), kind: .multiline)
            NavigationLink {
                CatalogPage { CatalogFaceGrid(selection: profile.shape) }
                    .navigationTitle("选择头像").navigationBarTitleDisplayMode(.inline)
            } label: {
                HStack(spacing: PsycheSpacing.md) {
                    PsychePortrait(shape: profile.wrappedValue.shape, size: 44)
                    PsycheListRow(title: Text("头像"), value: Text(verbatim: profile.wrappedValue.shape.avatarTitle),
                                  disclosure: true)
                }
            }
            .buttonStyle(PsychePressableButtonStyle())
        }
    }
}
#endif
