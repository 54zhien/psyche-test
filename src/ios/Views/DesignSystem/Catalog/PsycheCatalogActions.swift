#if DEBUG || PSYCHE_CATALOG
import SwiftUI

struct CatalogButtons: View {
    @State private var disabled = false
    @State private var longTitles = false
    @State private var busy = false
    @State private var result = "点任意按钮查看反馈。"
    @State private var confirming = false

    var body: some View {
        PsycheSection(title: Text("动作层级")) {
            VStack(spacing: 0) {
                Toggle("禁用示例按钮", isOn: $disabled).frame(minHeight: 48)
                Toggle("使用较长文案", isOn: $longTitles).frame(minHeight: 48)
            }
            .tint(.green)
            VStack(spacing: PsycheSpacing.md) {
                PsycheActionButton("保存修改", icon: .check, busy: busy) {
                    busy = true
                    result = "正在保存示例…"
                }
                PsycheActionPair {
                    PsycheActionButton(longTitles ? Text("暂时取消本次选择") : Text("取消"), emphasis: .secondary) {
                        result = "已取消选择"
                    }
                } trailing: {
                    PsycheActionButton(longTitles ? Text("允许这一次日历请求") : Text("允许一次"), emphasis: .accent) {
                        result = "强调动作已触发，仅限本页示例"
                    }
                }
                PsycheActionButton("删除草稿", icon: .trash, emphasis: .destructive) { confirming = true }
                    .confirmationDialog("删除示例草稿？", isPresented: $confirming, titleVisibility: .visible) {
                        Button("删除草稿", role: .destructive) { result = "已删除示例草稿" }
                        Button("取消", role: .cancel) { result = "草稿已保留" }
                    }
                PsycheActionPair {
                    PsycheActionButton("更多", icon: .ellipsis, emphasis: .glass) { result = "已点按清透玻璃按钮" }
                } trailing: {
                    PsycheActionButton("稍后再说", emphasis: .plain) { result = "本次跳过" }
                }
            }
            .disabled(disabled || busy)
            CatalogFootnote(result)
        }
        .task(id: busy) {
            guard busy else { return }
            do { try await Task.sleep(nanoseconds: 1_250_000_000) } catch { return }
            result = "已保存示例"
            busy = false
            PsycheHaptics.play(.success)
        }
        CatalogLink(item: .material)
    }
}

struct CatalogMenus: View {
    @State private var pinned = false
    @State private var starred = true
    @State private var muted = false

    var body: some View {
        PsycheSection(title: Text("对话操作"), note: Text("选中后保留星标或勾选。只靠颜色会漏掉状态。")) {
            HStack(spacing: PsycheSpacing.md) {
                PsycheIconButton(icon: .pin, label: pinned ? Text("取消置顶") : Text("置顶"),
                                 emphasis: pinned ? .accent : .glass, selected: pinned, feedback: .selection) {
                    pinned.toggle()
                }
                PsycheIconButton(icon: starred ? .starFilled : .star,
                                 label: starred ? Text("取消收藏示例") : Text("收藏示例"),
                                 emphasis: .secondary, selected: starred, feedback: .selection) { starred.toggle() }
                PsycheIconButton(icon: muted ? .speakerMuted : .speaker,
                                 label: muted ? Text("打开声音") : Text("静音"), emphasis: .plain, selected: muted) {
                    muted.toggle()
                }
                Spacer(minLength: 0)
                PsycheToolMenu(label: Text("更多操作")) {
                    Button(pinned ? "取消置顶" : "置顶") { pinned.toggle() }
                    Button(starred ? "移出收藏" : "添加收藏") { starred.toggle() }
                    Toggle("静音", isOn: $muted)
                    Divider()
                    Button("恢复默认") { pinned = false; starred = true; muted = false }
                }
            }
            VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                Text(pinned ? "对话已置顶" : "对话未置顶")
                Text(starred ? "已收藏" : "未收藏")
                Text(muted ? "声音已关闭" : "声音已打开")
            }.font(PsycheTypography.bodyMedium).foregroundStyle(PsycheColors.textSecondary)
        }
    }
}

struct CatalogFilters: View {
    @State private var selected: Set<String> = []
    @State private var multiple = false
    private let tags = ["路线", "照片", "文字"]
    private let items = ["路线": ["湘江散步", "岳麓山步道"], "照片": ["橘子洲晚霞"], "文字": ["周末笔记", "电影清单"]]

    var body: some View {
        let visible = tags.filter { selected.isEmpty || selected.contains($0) }.flatMap { items[$0] ?? [] }
        PsycheSection(title: Text("按类型筛选")) {
            Toggle("允许多选", isOn: $multiple).tint(.green)
                .onChange(of: multiple) { enabled in
                    if !enabled, let first = tags.first(where: selected.contains) { selected = [first] }
                }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: PsycheSpacing.sm) {
                    PsycheFilterChip(title: Text("全部"), selected: selected.isEmpty) { selected = [] }
                    ForEach(tags, id: \.self) { tag in
                        PsycheFilterChip(title: Text(verbatim: tag), count: items[tag]?.count,
                                         selected: selected.contains(tag)) {
                            if !multiple { selected = [tag] }
                            else if !selected.insert(tag).inserted { selected.remove(tag) }
                        }
                    }
                }
            }
        }
        PsycheSection(title: Text("共 \(visible.count) 项"), spacing: 0) {
            ForEach(visible, id: \.self) { title in
                PsycheListRow(title: Text(verbatim: title), icon: .doc)
            }
        }
    }
}

struct CatalogChoices: View {
    @State private var selected = "local"
    private var options: [PsycheOption<String>] {
        [PsycheOption(id: "local", title: Text("仅在本机"), detail: Text("当前设备可用"), icon: .phone),
         PsycheOption(id: "folder", title: Text("指定文件夹"), detail: Text("下次保存时选择位置"), icon: .folder),
         PsycheOption(id: "cloud", title: Text("云端同步"), detail: Text("示例未连接账号"), icon: .cloud, enabled: false)]
    }

    var body: some View {
        PsycheSection(title: Text("直接选择"), spacing: PsycheSpacing.xs) {
            PsycheChoiceList(options: options, selection: $selected)
        }
        PsycheSection(title: Text("收纳到菜单"), note: Text("这两个入口绑定同一个值，禁用项在菜单里也不能选。")) {
            PsycheControlRow(title: Text("保存位置"), icon: .download) {
                PsycheChoiceMenu(label: Text("保存位置"), options: options, selection: $selected)
            }
        }
    }
}

struct CatalogSegments: View {
    @State private var choice = 0
    @State private var longTitles = false
    private var options: [PsycheOption<Int>] {
        let labels = longTitles ? ["全部对话", "等待我处理的事项", "还没有读过的消息"] : ["全部", "待处理", "未读"]
        return labels.enumerated().map { PsycheOption(id: $0.offset, title: Text(verbatim: $0.element)) }
    }

    var body: some View {
        PsycheSection(title: Text("会话视图"), note: Text("空间放不下或使用辅助字号时，选项会收进菜单。")) {
            Toggle("使用较长文案", isOn: $longTitles).tint(.green)
            PsycheSegments(label: Text("会话范围"), options: options, selection: $choice)
            ForEach(choice == 0 ? ["小满", "小鱼", "周末放映室"] : choice == 1 ? ["小满", "小鱼"] : ["周末放映室"], id: \.self) {
                Text(verbatim: $0).font(PsycheTypography.titleSmall).padding(.vertical, PsycheSpacing.xs)
            }
        }
    }
}
#endif
