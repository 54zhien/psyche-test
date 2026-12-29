#if DEBUG || PSYCHE_CATALOG
import SwiftUI

struct CatalogInputs: View {
    @State private var name = "小满"
    @State private var note = "傍晚沿湘江走走，避开人多的路段。"
    @State private var url = "https://example.com"
    @State private var secret = "sample-only"
    @State private var locked = false

    static func nameFeedback(_ value: String) -> PsycheFieldFeedback {
        if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .invalid(Text("请填写名称。")) }
        if value.count > 20 { return .invalid(Text("超出 \(value.count - 20) 个字，请缩短名称。")) }
        return .valid(Text("还可以输入 \(20 - value.count) 个字。"))
    }

    private var addressFeedback: PsycheFieldFeedback {
        guard !url.isEmpty else { return .neutral }
        let address = URLComponents(string: url)
        if address?.scheme?.lowercased() == "https", address?.host?.isEmpty == false {
            return .valid(Text("地址格式正确，未连接服务器。"))
        }
        return .invalid(Text("请填写包含 https:// 和主机名的完整地址。"))
    }

    var body: some View {
        Toggle("只读示例", isOn: $locked).tint(.green)
        VStack(alignment: .leading, spacing: PsycheSpacing.xl) {
            PsycheField(label: Text("显示名称"), text: $name, placeholder: Text("最多 20 个字"),
                        feedback: Self.nameFeedback(name))
            PsycheField(label: Text("备注"), text: $note, placeholder: Text("写下偏好"),
                        hint: Text("多行文本可以直接换行。"), kind: .multiline)
            PsycheField(label: Text("服务地址"), text: $url, placeholder: Text(verbatim: "https://example.com"),
                        feedback: addressFeedback, kind: .url)
            PsycheField(label: Text("示例密钥"), text: $secret, placeholder: Text("仅用虚构字符"),
                        hint: Text("只用示例值，别输入真实密钥。切到后台会重新遮盖。"), kind: .secret)
        }.disabled(locked)
        PsycheActionPair {
            PsycheActionButton("显示错误", emphasis: .secondary) { name = ""; url = "example" }
        } trailing: {
            PsycheActionButton("恢复示例", emphasis: .plain) {
                name = "小满"; url = "https://example.com"; secret = "sample-only"
                note = "傍晚沿湘江走走，避开人多的路段。"
            }
        }.disabled(locked)
    }
}

struct CatalogSearch: View {
    @State private var query = ""
    @State private var floating = false
    @State private var show = ""
    private let values = ["湘江落日漫步", "周末散步手记", "城市地图", "长沙老街", "橘子洲头"]

    var body: some View {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = values.filter { key.isEmpty || $0.localizedCaseInsensitiveContains(key) }
        PsycheSection(title: Text("搜索路线")) {
            Toggle("使用悬浮样式", isOn: $floating).tint(.green)
            PsycheSearchField(query: $query, prompt: Text("试试“散步”"), floating: floating,
                              onCommit: { show = matches.first ?? "" })
                .onChange(of: query) { _ in show = "" }
            if matches.isEmpty {
                PsycheEmptyState(icon: .search, title: Text("没有匹配的路线"),
                                 message: Text("换个短一点的词，或清除搜索条件。"),
                                 actionTitle: Text("清除搜索"), action: { query = "" })
            } else {
                VStack(spacing: 0) {
                    ForEach(matches, id: \.self) { title in
                        PsycheChoiceRow(title: Text(verbatim: title), icon: .map,
                                        selected: show == title) { show = title }
                    }
                }
            }
        }
    }
}

struct CatalogEffortControl: View {
    @Binding var choice: CatalogModelChoice

    var body: some View {
        switch choice.model {
        case .standard, .reasoning:
            PsycheEffortPicker(levels: choice.model.levels, selection: $choice.level)
                .id(choice.model)
        case .swift:
            Toggle("启用思考", isOn: $choice.airEnabled)
                .frame(minHeight: PsycheComponentMetrics.hit)
                .tint(.green)
        case .compact:
            EmptyView()
        }
    }
}

struct CatalogEffort: View {
    @State private var choice = CatalogModelChoice()
    @State private var fullRange: ThinkingLevel? = .ultra
    @State private var showingFullRange = false

    var body: some View {
        PsycheSection(title: Text("能力驱动"), note: Text("每个示例模型各自记住有效档位。切到 Mini 时不显示强度选项。")) {
            PsycheControlRow(title: Text("示例模型")) {
                PsycheChoiceMenu(label: Text("示例模型"),
                                 options: CatalogModel.allCases.map { PsycheOption(id: $0, title: Text(verbatim: $0.rawValue)) },
                                 selection: $choice.model)
            }
            CatalogFootnote(choice.model.description)
            CatalogEffortControl(choice: $choice)
            if choice.model.levels.count > 1 {
                CatalogFootnote("拖动石块或点按档位，观察字母汇入金色裂纹。最高档常亮。左上角可收起强度条。")
                DisclosureGroup("六档对照", isExpanded: $showingFullRange) {
                    if showingFullRange {
                        PsycheEffortPicker(levels: ThinkingLevel.chatLevels, selection: $fullRange)
                    }
                }
                .font(PsycheTypography.titleMedium)
            }
        }
        CatalogLink(item: .models)
    }
}

struct CatalogSettingsRows: View {
    @State private var preview = true
    @State private var icons = true
    @State private var name = "周末计划"
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: PsycheMetrics.Settings.sectionGap) {
            PsycheSettingsSection("对话", footer: "设置行只保留一个点击目标。开关和跳转操作分开。") {
                PsycheSettingsNavRow("会话列表", subtitle: "查看单聊、群聊和置顶样式", icon: .chatBubbles) {
                    CatalogDestination(item: .conversations)
                }
                PsycheSettingsDivider()
                PsycheSettingsActionRow("重命名", icon: .pencil, showsDisclosure: true, action: { editing = true }) {
                    Text(verbatim: name).font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary).lineLimit(1)
                }
                PsycheSettingsDivider()
                PsycheSettingsToggleRow("显示消息预览", subtitle: "关闭后在列表隐藏消息摘要",
                                         systemImage: "eye", isOn: $preview)
            }
            PsycheSettingsSection("布局") {
                PsycheSettingsToggleRow("显示行图标", systemImage: "star", isOn: $icons)
            }
            PsycheConversationRow(title: Text(verbatim: name),
                                  summary: preview ? Text("傍晚六点，杜甫江阁见。") : Text("消息预览已隐藏")) {
                PsychePortrait(shape: .iris, size: HomeDockMetrics.rowAvatarSize)
            }
        }
        .psycheSettingsScope()
        .environment(\.psycheSettingsShowsLeadingIcons, icons)
        .sheet(isPresented: $editing) { CatalogRenameSheet(name: $name) }
    }
}

struct CatalogRenameSheet: View {
    @Binding var name: String

    var body: some View {
        PsycheEditorSheet(title: Text("重命名"), value: name,
                          validate: { !CatalogInputs.nameFeedback($0).failed },
                          save: { name = $0.trimmingCharacters(in: .whitespacesAndNewlines) }) { draft in
            PsycheField(label: Text("名称"), text: draft, placeholder: Text("最多 20 个字"),
                        feedback: CatalogInputs.nameFeedback(draft.wrappedValue))
        }
    }
}
#endif
