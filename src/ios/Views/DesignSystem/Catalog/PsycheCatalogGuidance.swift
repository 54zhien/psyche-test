#if DEBUG || PSYCHE_CATALOG
import SwiftUI

struct CatalogMaterial: View {
    @Environment(\.psycheReduceTransparency) private var opaque
    @EnvironmentObject private var display: CatalogDisplay
    @State private var selected = true
    @State private var counter = 0

    var body: some View {
        PsycheSection(title: Text("一层材质"), note: Text("正文和卡片用普通表面。悬起的操作与面板使用系统材质。系统半屏面板已有背景，内部不再叠一层玻璃。")) {
            PsycheCard(surface: .inset, padding: PsycheSpacing.xl) {
                HStack(spacing: PsycheSpacing.lg) {
                    PsychePortrait(shape: .helios, size: 48)
                    Spacer()
                    PsycheIconButton(icon: .plus, label: Text("增加计数"), feedback: .tap) { counter += 1 }
                    PsycheIconButton(icon: selected ? .starFilled : .star, label: Text("切换选中"),
                                     emphasis: selected ? .accent : .glass, selected: selected) { selected.toggle() }
                }
                Text(verbatim: "点按 \(counter) 次 · " + (selected ? "已选中" : "未选中"))
                    .font(PsycheTypography.bodyMedium).foregroundStyle(PsycheColors.textSecondary)
            }
            CatalogFootnote(opaque ? "当前使用不透明表面。" : "普通按钮保持清透。金色强调填充内缩 3 pt，外缘和光照交给系统。")
            PsycheActionButton("切换预览外观", icon: .sliders, emphasis: .secondary) { display.showOptions = true }
        }
        CatalogPrinciple("选择面板", [
            "短说明或单项操作使用内容自适应面板。",
            "选项较多时保留搜索和独立滚动。需要多节编辑时允许拉至全屏。",
            "临时调节可以在原页悬浮。取消有损修改前先确认，关闭不能触发默认决定。"
        ])
        CatalogLink(item: .floating)
        CatalogLink(item: .sheets)
    }
}

struct CatalogMotion: View {
    enum Spring: String, CaseIterable {
        case quick = "点按", layout = "布局", house = "过渡"
        var animation: Animation {
            switch self {
            case .quick: return PsycheMotion.quick
            case .layout: return PsycheMotion.layout
            case .house: return PsycheMotion.house
            }
        }
        var detail: String {
            switch self {
            case .quick: return "quick · 响应 0.15 秒，阻尼 0.85"
            case .layout: return "layout · 响应 0.25 秒，阻尼 1.0"
            case .house: return "house · 响应 0.30 秒，阻尼 0.825"
            }
        }
    }
    @State private var spring = Spring.layout
    @State private var end = false
    @State private var lastCue: String?
    @Environment(\.psycheReduceMotion) private var reduced

    private let cues: [(name: String, cue: PsycheHaptics.Cue)] = [
        ("改变选择", .selection), ("连续滑动", .scrub), ("切换档位", .effort(index: 2, count: 5)),
        ("进入页面", .navigate), ("点按", .tap), ("吸附", .snap), ("长按", .hold), ("停止", .stop),
        ("打开面板", .panel), ("松手可发送", .swipeReady), ("发送", .send), ("收到回复", .reply),
        ("成功", .success), ("需要注意", .warning), ("操作失败", .error)
    ]

    var body: some View {
        PsycheSection(title: Text("弹簧节奏"), note: Text(verbatim: reduced ? "已减少动态效果，状态会直接切换。" : spring.detail)) {
            PsycheSegments(label: Text("动画类型"), options: Spring.allCases.map {
                PsycheOption(id: $0, title: Text(verbatim: $0.rawValue))
            }, selection: $spring)
            PsychePortrait(shape: .hermes, size: 56)
                .frame(maxWidth: .infinity, alignment: end ? .trailing : .leading)
                .padding(PsycheSpacing.lg)
                .background(PsycheSettingsPalette.recess, in: Capsule())
            PsycheActionButton(end ? Text("回到起点") : Text("移到终点"), emphasis: .secondary) {
                withAnimation(PsycheMotion.resolved(spring.animation, reduceMotion: reduced)) { end.toggle() }
            }
        }
        PsycheSection(title: Text("触感"), note: Text("只在动作生效时触发一次。系统开关和选择器已有默认反馈。硬件和系统设置会影响实际触感。")) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130))], spacing: PsycheSpacing.sm) {
                ForEach(cues, id: \.name) { item in
                    PsycheActionButton(Text(verbatim: item.name), emphasis: .secondary) {
                        lastCue = item.name
                        PsycheHaptics.play(item.cue)
                    }
                }
            }
            if let lastCue { CatalogFootnote("上次点按 · " + lastCue) }
        }
    }
}

struct CatalogPrinciple: View {
    let heading: String
    let items: [String]

    init(_ heading: String, _ items: [String]) {
        self.heading = heading
        self.items = items
    }

    var body: some View {
        PsycheSection(title: Text(verbatim: heading)) {
            ForEach(items, id: \.self) { text in
                HStack(alignment: .firstTextBaseline, spacing: PsycheSpacing.sm) {
                    Text("·").bold().foregroundStyle(PsycheColors.messageHighlight).accessibilityHidden(true)
                    Text(verbatim: text).font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct CatalogLanguage: View {
    var body: some View {
        CatalogPrinciple("先说用户能做什么", [
            "按钮用动作和对象命名，例如“保存路线”“重新导入”“允许一次”。",
            "区分“正在处理”“等你回复”和“需要授权”。只有收到结果才能说操作已完成。",
            "错误先说发生了什么，再说内容是否保留，最后给一个能走通的下一步。"
        ])
        PsycheNotice(title: Text("草稿未同步"), message: Text("内容保存在本机，恢复连接后可以继续同步。"), tone: .warning)
        CatalogPrinciple("信息只到需要它的地方", [
            "收件箱和 Bot 设置只拿脱敏摘要。对话内的详细参数仍受现有权限约束。",
            "密钥默认遮盖，切到后台重新遮盖。日志、提醒、复制按钮和读屏标签都要排除秘密。",
            "复制和外发需要明确操作。时间用本地格式，动态内容按原文显示，界面文案使用本地化资源。"
        ])
        CatalogLink(item: .approvals)
        CatalogLink(item: .notices)
    }
}

struct CatalogAccessibility: View {
    @EnvironmentObject private var display: CatalogDisplay
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.psycheReduceMotion) private var reduced
    @Environment(\.psycheReduceTransparency) private var opaque
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        PsycheSection(title: Text("当前环境"), spacing: 0) {
            PsycheListRow(title: Text("字号"), value: type.isAccessibilitySize ? Text("辅助字号") : Text("常规字号"))
            PsycheListRow(title: Text("动效"), value: reduced ? Text("减少") : Text("常规"))
            PsycheListRow(title: Text("表面"), value: opaque ? Text("不透明") : Text("系统材质"))
            PsycheListRow(title: Text("阅读方向"), value: direction == .rightToLeft ? Text("从右向左") : Text("从左向右"))
            PsycheActionButton("调整预览", icon: .sliders, emphasis: .secondary) { display.showOptions = true }
        }
        CatalogPrinciple("让信息在不同环境下仍然可用", [
            "优先放大正文。必要时把值排到标题下方，操作组改为纵向。保留足够的点击空间。",
            "图标按钮朗读动作；同一行装饰图标不重复朗读。菜单以外也要有可发现的关键操作。",
            "错误和选中态保留文字或形状提示。减少动态效果时保留最终状态，降低透明度时使用实色表面。",
            "方向箭头随阅读方向变化。资源图标、头像、代码和文件内容保持原始方向。"
        ])
        CatalogLink(item: .actions)
        CatalogLink(item: .segments)
    }
}

struct CatalogFlowRules: View {
    var body: some View {
        CatalogPrinciple("首页", [
            "置顶提供快捷入口，最近会话按消息时间排序。未读、任务进度和等待决定分别计算。",
            "搜索时跨状态合并置顶和普通会话。清空搜索后恢复原筛选，键盘出现时仍保留输入框。"
        ])
        CatalogLink(item: .home)
        CatalogPrinciple("会话", [
            "同一发送者在连续时间段里共用分组，卡片和新的时间段会切断分组。",
            "输入栏只报告发送意图。提交被接收后再清草稿，停止回复要保留已经提交的内容。"
        ])
        CatalogLink(item: .thread)
        CatalogPrinciple("请求和设置", [
            "一个请求 ID 对应一份决定，所有入口共享回执。过期后不能继续确认。",
            "即时选择立即更新。多项修改保留草稿，保存才更新其他页面。界面不决定权限和模型能力。"
        ])
        CatalogLink(item: .inbox)
        CatalogLink(item: .preferences)
    }
}

struct CatalogMaintenance: View {
    var body: some View {
        CatalogPrinciple("新增一个界面", [
            "先在组件页按用途搜索，打开详情查看可复制的 SwiftUI 片段。优先复用现有语义色、字体和布局。",
            "组件接收显示数据与回调。把网络、权限、文件访问、持久化和导航决策留在业务层。",
            "缺少组件时，在 DesignSystem/Components 中增加实现，再在 Catalog 中补齐可操作示例和适用边界。"
        ])
        CatalogPrinciple("交付前真机查看", [
            "在窄屏、横屏和大字号下，走完输入、提交、取消、失败和恢复的路径。",
            "切换深浅外观、减少动态效果和降低透明度。查看键盘避让、面板拖动、玻璃边缘与返回手势。",
            "用 VoiceOver 检查焦点顺序和操作提示。示例场景只说明交互方式，真实结果需要在业务页面确认。"
        ])
        CatalogFootnote("仓库中的 design/PsycheUI/DesignSystem.md 收录完整准则和接入说明。")
    }
}
#endif
