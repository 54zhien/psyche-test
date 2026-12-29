#if DEBUG || PSYCHE_CATALOG
import SwiftUI

struct CatalogPage<Content: View>: View {
    var inset: CGFloat = PsycheMetrics.Settings.pageInset
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PsycheMetrics.Settings.sectionGap) { content() }
                .padding(.horizontal, inset)
                .padding(.top, PsycheSpacing.md).padding(.bottom, PsycheSpacing.xxxl)
                .frame(maxWidth: PsycheComponentMetrics.pageWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(PsycheColors.bgCanvas.ignoresSafeArea())
    }
}

struct CatalogFootnote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(verbatim: text).font(PsycheTypography.bodyMedium).foregroundStyle(PsycheColors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CatalogLink: View {
    let item: CatalogItem
    var value: Text? = nil

    var body: some View {
        let info = item.info
        NavigationLink(value: item) {
            PsycheListRow(title: Text(verbatim: info.title), detail: Text(verbatim: info.summary),
                          icon: info.icon, value: value, disclosure: true)
        }
        .buttonStyle(PsychePressableButtonStyle())
    }
}

struct CatalogDirectory: View {
    let tab: CatalogTab
    @State private var query = ""
    @State private var group: CatalogGroup?
    @State private var starred = false
    @State private var resetRequested = false
    @EnvironmentObject private var display: CatalogDisplay
    @EnvironmentObject private var session: CatalogSession

    private var sections: [CatalogGroup] {
        switch tab {
        case .components: return group.map { [$0] } ?? CatalogGroup.components
        case .scenes: return [.scene]
        case .guide: return [.rules]
        }
    }

    private func items(_ section: CatalogGroup) -> [CatalogItem] {
        section.entries.filter { item in
            (tab != .scenes || item != .home)
                && (tab != .components || !starred || display.favorites.contains(item))
                && item.info.matches(query)
        }
    }

    private var count: Int { CatalogGroup.components.reduce(0) { $0 + $1.entries.count } }

    var body: some View {
        CatalogPage {
            switch tab {
            case .components: componentHeader
            case .scenes: sceneHeader
            case .guide: guideHeader
            }
            if sections.allSatisfy({ items($0).isEmpty }) {
                noResults
            } else {
                ForEach(sections) { section in
                    let pages = items(section)
                    if !pages.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            if tab == .components {
                                Text(verbatim: section.rawValue)
                                    .font(PsycheTypography.titleLarge).accessibilityAddTraits(.isHeader)
                                    .padding(.bottom, PsycheSpacing.sm)
                            }
                            ForEach(pages) { page in
                                if pages.first != page {
                                    PsycheRule(inset: PsycheComponentMetrics.iconColumn + PsycheSpacing.md)
                                }
                                CatalogLink(item: page)
                            }
                        }
                    }
                }
            }
            if tab == .scenes {
                PsycheSection(title: Text("本地演示"), note: Text("重置只清空本次场景的数据。收藏和预览选项会保留。")) {
                    PsycheActionButton("重置场景", icon: .restore, emphasis: .secondary) { resetRequested = true }
                        .confirmationDialog("清除这次演示的修改？", isPresented: $resetRequested, titleVisibility: .visible) {
                            Button("重置场景", role: .destructive) { session.reset() }
                            Button("取消", role: .cancel) {}
                        }
                }
            }
        }
        .navigationTitle(tab.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if tab == .components {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { starred.toggle() } label: {
                        PsycheIconView(starred ? .starFilled : .star, size: PsycheIconMetrics.action)
                            .foregroundStyle(starred ? PsycheColors.messageHighlight : PsycheColors.iconPrimary)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(starred ? Text("显示全部组件") : Text("只看收藏"))
                    .accessibilityAddTraits(starred ? .isSelected : [])
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) { CatalogOptionsButton() }
        }
    }

    private var componentHeader: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.lg) {
            HStack(spacing: PsycheSpacing.md) {
                PsycheImageResources.artwork("PsycheButterfly").renderingMode(.original)
                    .resizable().scaledToFit().frame(width: 56, height: 56).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                    Text(verbatim: starred ? "我的收藏" : "Psyche UI")
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text(verbatim: starred ? "本次打开时收藏的 \(display.favorites.count) 组组件" : "\(count) 组原生组件 · SwiftUI")
                        .font(PsycheTypography.bodyMedium).foregroundStyle(PsycheColors.textSecondary)
                }
            }
            PsycheSearchField(query: $query, prompt: Text("搜索用途或 Swift 类型名"))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: PsycheSpacing.sm) {
                    PsycheFilterChip(title: Text("全部"), selected: group == nil) { group = nil }
                    ForEach(CatalogGroup.components) { section in
                        PsycheFilterChip(title: Text(verbatim: section.rawValue), selected: group == section) {
                            group = section
                        }
                    }
                }
            }
        }
    }

    private var noResults: some View {
        let emptyStars = starred && display.favorites.isEmpty
        return PsycheEmptyState(icon: emptyStars ? .star : .search,
                                title: tab == .guide ? Text("没有找到准则") : emptyStars ? Text("还没有收藏") : Text("没有找到组件"),
                                message: tab == .guide ? Text("试试“间距”、“动效”或“隐私”。") :
                                    emptyStars ? Text("在组件详情页点星标，就能在这里快速找到它。") : Text("试试“授权”、“气泡”或“PsycheField”。"),
                                actionTitle: tab == .guide ? Text("清除搜索") : Text("查看全部组件"),
                                action: { starred = false; group = nil; query = "" })
    }

    private var sceneHeader: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.lg) {
            Text("从一条对话开始").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            CatalogFootnote("小满准备了一条湘江散步路线。几个页面共用同一份演示数据，可以从任意入口继续。")
            NavigationLink(value: CatalogItem.home) {
                PsycheCard(surface: .inset, padding: PsycheSpacing.xl, spacing: PsycheSpacing.lg) {
                    HStack(spacing: PsycheSpacing.sm) {
                        PsychePortrait(shape: .psyche, size: 52, activity: .wink)
                        PsychePortrait(shape: .iris, size: 52)
                        PsychePortrait(shape: .atlas, size: 52)
                        Spacer()
                    }
                    Text("首页").font(PsycheTypography.headlineSmall)
                    Text(verbatim: session.pendingCount == 0 ? "所有待处理事项已完成" : "\(session.pendingCount) 件待处理，点开看看")
                        .font(PsycheTypography.bodyMedium).foregroundStyle(PsycheColors.textSecondary)
                    HStack(spacing: PsycheSpacing.sm) {
                        Text("进入首页").font(PsycheTypography.labelLarge)
                        PsycheIconView(.arrowRight, size: PsycheIconMetrics.inline).flipsForRightToLeftLayoutDirection(true)
                    }
                    .padding(.horizontal, PsycheSpacing.lg)
                    .frame(minHeight: PsycheControlHeight.standard)
                    .modifier(PsycheActionSurface(shape: Capsule(), emphasis: .primary))
                }
                .foregroundStyle(PsycheColors.textPrimary)
                .multilineTextAlignment(.leading)
            }
            .buttonStyle(PsychePressableButtonStyle())
            CatalogFootnote("对话回复、授权和文件操作均为本地示例，不访问模型、系统日历或真实文件。")
        }
    }

    private var guideHeader: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.md) {
            Text("设计准则").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            CatalogFootnote("把注意力留给对话。文字说明发生了什么，材质说明控件在哪一层，颜色和触感只强调必要的变化。")
            PsycheSearchField(query: $query, prompt: Text("查找设计准则"))
        }
    }
}
#endif
