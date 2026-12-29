#if DEBUG || PSYCHE_CATALOG
import SwiftUI

/// Navigation, search, favorites and the detail footer use the same index.
enum CatalogGroup: String, CaseIterable, Identifiable {
    case action = "操作与选择"
    case form = "输入与设置"
    case content = "结构与内容"
    case feedback = "状态与反馈"
    case presentation = "面板与弹窗"
    case dialogue = "会话与任务"
    case assets = "图标与角色"
    case scene = "场景"
    case rules = "准则"

    var id: String { rawValue }
    static var components: [Self] { allCases.filter { $0 != .scene && $0 != .rules } }
    var entries: [CatalogItem] { CatalogItem.allCases.filter { $0.info.group == self } }
}

struct CatalogDescription {
    let group: CatalogGroup
    let icon: PsycheIcon
    let title: String
    let summary: String
    let symbols: String
    let aliases: String

    init(_ group: CatalogGroup, _ icon: PsycheIcon, _ title: String, _ summary: String,
         _ symbols: String = "", _ aliases: String = "") {
        self.group = group
        self.icon = icon
        self.title = title
        self.summary = summary
        self.symbols = symbols
        self.aliases = aliases
    }

    func matches(_ query: String) -> Bool {
        let index = [group.rawValue, title, summary, symbols, aliases, icon.rawValue]
            .joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy {
            index.localizedCaseInsensitiveContains(String($0))
        }
    }
}

enum CatalogItem: String, CaseIterable, Identifiable {
    case actions, menu, filters, selection, segments
    case fields, search, effort, settings
    case layout, navigation, files, artwork
    case status, loading, notices
    case sheets, floating, confirmations
    case conversations, bubbles, composer, tools, approvals
    case symbols, portraits
    case home, thread, models, preferences, inbox
    case foundations, typography, dimensions, material, motion, language, inclusive, flows, maintenance

    var id: Self { self }

    var info: CatalogDescription {
        switch self {
        case .actions:
            return .init(.action, .arrowUpRight, "按钮与操作组", "主次、强调、危险、忙碌和禁用",
                         "PsycheActionButton PsycheActionPair PsycheActionSurface", "button CTA 胶囊 金色")
        case .menu:
            return .init(.action, .ellipsisCircle, "图标按钮与菜单", "收藏、更多操作和选中反馈",
                         "PsycheIconButton PsycheToolMenu", "Menu context menu 浮动")
        case .filters:
            return .init(.action, .sliders, "筛选标签", "单选、多选和结果计数",
                         "PsycheFilterChip", "chips 标签 filter")
        case .selection:
            return .init(.action, .checkCircle, "选择行与菜单", "即时选择、禁用项和行内选项",
                         "PsycheOption PsycheChoiceRow PsycheChoiceList PsycheChoiceMenu", "Picker 单选下拉")
        case .segments:
            return .init(.action, .rectangle, "分段选择", "比较同一组内容的不同视图",
                         "PsycheSegments", "segmented control 切换")
        case .fields:
            return .init(.form, .pencilLine, "文本输入", "单行、多行、地址、密钥和校验",
                         "PsycheField PsycheFieldFeedback", "TextField SecureField 密码 错误")
        case .search:
            return .init(.form, .search, "搜索框", "实时过滤、无结果和清除",
                         "PsycheSearchField", "search bar 关键词")
        case .effort:
            return .init(.form, .thinking, "开关与强度", "思考强度条的金色粒子、石纹与分档吸附",
                         "PsycheControlRow PsycheEffortPicker BotThinkingControl ThinkingGoldRail", "Toggle reasoning 思考强度 金色流光 大理石")
        case .settings:
            return .init(.form, .settings, "设置分组", "跳转行、操作行、开关和页脚",
                         "PsycheSettingsSection PsycheSettingsNavRow PsycheSettingsActionRow PsycheSettingsToggleRow PsycheSettingsDivider", "form 表单")
        case .layout:
            return .init(.content, .cube, "卡片与分组", "内容表面、内嵌层和单像素分隔",
                         "PsycheCard PsycheSection PsycheRule", "divider separator 容器")
        case .navigation:
            return .init(.content, .chevronLeft, "标题栏与列表", "返回、更多、摘要值和次级入口",
                         "PsycheBar PsycheListRow", "NavigationLink toolbar 导航")
        case .files:
            return .init(.content, .folder, "文件与附件", "类型图标、长文件名、传输和移除",
                         "PsycheFileRow PsycheFileTypeIconView PsycheProgressBar", "attachment pdf 图片 附件 目录")
        case .artwork:
            return .init(.content, .photo, "媒体与查看器", "缩略图、全屏查看、缩放与关闭",
                         "PsycheMediaTile PsycheMediaViewer", "image photo 图片 预览")
        case .status:
            return .init(.feedback, .clock, "状态与未读", "任务状态和未读数量分别表达",
                         "PsycheStatusBadge PsycheConversationStatus PsycheUnreadCount", "计数 badge")
        case .loading:
            return .init(.feedback, .refresh, "加载与恢复", "骨架、空内容、失败重试和进度",
                         "PsycheLoadable PsycheSkeletonView PsycheShimmeringText PsycheProgressBar PsycheEmptyState", "loading error empty")
        case .notices:
            return .init(.feedback, .info, "提示与回执", "持续提示、短消息和可执行的恢复操作",
                         "PsycheNotice PsycheTransientNotice psycheTransientNotice", "toast banner feedback")
        case .sheets:
            return .init(.presentation, .rectangleStackBadgePlus, "系统面板", "短表单、可搜索选择器和长编辑器",
                         "PsycheFittedSheet PsycheChoiceSheet PsycheEditorSheet", "sheet detent 弹层 保存")
        case .floating:
            return .init(.presentation, .viewport, "悬浮面板", "点按背景、下拉或按关闭键退出",
                         "psycheFloatingPanel psycheFloatingGlassSheet", "glass sheet 液态 玻璃")
        case .confirmations:
            return .init(.presentation, .warning, "确认与撤销", "需要明确决定时才中断当前任务",
                         "Alert confirmationDialog PsycheNotice", "删除 alert 确认框")
        case .conversations:
            return .init(.dialogue, .chatBubbles, "会话与置顶", "单聊、群聊、待处理和未读",
                         "PsycheConversationRow PsychePinnedConversation", "home conversation 首页")
        case .bubbles:
            return .init(.dialogue, .textBubble, "消息气泡", "连续消息、间隔、时间和头像列",
                         "PsycheMessageBubble BubbleGroups ChatBubbleShape BotBubbleColumn", "chat 气泡 分组")
        case .composer:
            return .init(.dialogue, .composerSend, "消息输入栏", "草稿、多行、附件、发送和停止",
                         "PsycheComposer ComposerInputRowLayout ComposerSurface", "chat input 发送框")
        case .tools:
            return .init(.dialogue, .terminal, "工具与代码", "折叠执行过程、代码选择和复制",
                         "PsycheToolCard PsycheCodeBlock", "tool Markdown 结果")
        case .approvals:
            return .init(.dialogue, .shieldCheck, "工具授权", "一次性决定和请求失效后的回执",
                         "PsycheApprovalCard PsycheApprovalState", "approval permission 收件箱")
        case .symbols:
            return .init(.assets, .navTools, "图标浏览器", "按资源名、系统别名和用途查找",
                         "PsycheIconView PsycheGlyphCatalog PsycheGlyphView PsycheFileTypeIconView", "icon svg symbol 文件")
        case .portraits:
            return .init(.assets, .bot, "Olympus 角色", "角色、动作和群头像轮廓",
                         "PsychePortrait PsychePortraitGroup OlympusMotion", "Bot Bloub avatar 头像 希腊")
        case .home: return .init(.scene, .home, "首页", "搜索对话、切换筛选、管理置顶和待处理项")
        case .thread: return .init(.scene, .chatBubbles, "对话", "查看湘江行程、处理请求、发送一条消息")
        case .models: return .init(.scene, .cpu, "模型选择", "查找模型，比较不同的思考强度选项")
        case .preferences: return .init(.scene, .settings, "设置与编辑", "编辑小满的资料，保存或放弃修改")
        case .inbox: return .init(.scene, .navFiles, "收件箱", "区分待授权、等你回复和需要关注")
        case .foundations: return .init(.rules, .palette, "色彩与对比", "按用途选色，查看当前深浅外观的真实色值")
        case .typography: return .init(.rules, .pencil, "文字层级", "对照标题、正文、标签、辅助信息和等宽字")
        case .dimensions: return .init(.rules, .scope, "尺寸与布局", "对齐间距、圆角、操作热区和页面边距")
        case .material: return .init(.rules, .sun, "玻璃与层级", "区分内容、悬浮控件、系统面板和金色强调")
        case .motion: return .init(.rules, .speedometer, "动效与触感", "试用三档弹簧和按语义区分的触感")
        case .language: return .init(.rules, .quote, "文案与隐私", "写清动作后果、授权范围和可恢复的失败")
        case .inclusive: return .init(.rules, .eye, "无障碍与适配", "大字号、减少动态效果、降低透明度和阅读方向")
        case .flows: return .init(.rules, .routeSplit, "页面与任务", "首页、会话、模型和设置之间如何传递状态")
        case .maintenance: return .init(.rules, .code, "接入与维护", "选组件、提供业务数据、补充示例和真机核对")
        }
    }
}
#endif
