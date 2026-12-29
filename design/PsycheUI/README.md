# Psyche UI · 设计系统

[离线手册](DesignSystem.html) · [完整准则](DesignSystem.md) · [SwiftUI 组件目录](../../src/ios/Views/DesignSystem/Components/) · [原生展示中心](../PsycheCatalog/README.md)

新界面按设计手册和原生实现接入。手册可以离线搜索，含 13 章准则、26 组用法和明暗色板。下方的网页样板用于快速讨论四个页面和备选状态。

## 网页设计样板

用浏览器直接打开 [index.html](index.html)。所有字体以外的图形和交互都已内嵌，文字使用设备的系统字体。无需服务器或网络。桌面宽窗口并排显示四屏，点下方的页面名称可单独查看。窄窗口默认使用单屏。

在项目根目录运行 `node design/PsycheUI/build.cjs --preview` 可额外导出一个直接打开思考强度页的离线单文件，位于 `build/PsycheCatalog/Preview/Psyche-Thinking.html`。

[思考强度条](index.html?tab=library&section=thinking) · [对话与尺寸](index.html?scene=chat) · [明暗对照](index.html?scene=models&layout=split) · [20 个 Bot](index.html?tab=library&section=bot) · [五种授权状态](index.html?tab=library&section=approvals) · [图标库](index.html?tab=library&section=icons) · [设计变量](tokens.json)

## 先体验三条路径

1. 在对话中点「湘江落日漫步」，查看三站路线。关闭行程，在「允许一次」和「拒绝」中任选一项。再从首页右下角的收件箱、对话顶部的小满头像进入工具授权，查看同一条回执。授权成功只说明用户允许了这次请求。
2. 重置演示。点首页左下角的筛选，选择「待处理」。小满在等日历授权，小鱼在等你决定集合地点。进入小鱼的对话，选集合地点，返回看剩余的请求。也可以切到「需要关注」，体验文件导入中断和重试。
3. 在「悬浮面板」搜索模型，比较有多档思考强度、只有开关和没有独立选项时的布局。向下拖动把手收起面板。点对话顶部头像，在 Bot 设置中查看当前模型。

右上角能切换明暗、并排比较、调整字号、降低透明度和减弱动态效果。明暗两侧共享操作和滚动位置。沉浸预览用于检查实际窗口下的内容排布。Esc 依次收起当前面板或退出预览。回车发送样例消息，Shift + 回车换行。重置演示会清空临时对话、修改的偏好和授权结果，保留当前的预览外观。

所有会话、日历、语音、文件、模型能力和设备设置都是本地示例。刷新页面即清空，不连接模型、不请求设备权限、不写入应用数据库。组件库中的五种授权状态可独立切换，不会处理四屏中的请求。

## 六组设计规则

| 范围 | 设计取舍 | 对应的原生实现 |
| --- | --- | --- |
| [颜色与排版](index.html?tab=guide&section=foundation) | 内容以中性色为主。浅色底小字采用深金 `#895B00`，强调填充采用 `#FDD017`，金色上的文字用 `#1B1B18`。 | `PsycheColors`、`PsycheTypography`、`PsycheTokens` |
| [材质与层级](index.html?tab=guide&section=material) | 普通工具按钮保持清透。需要金色填充的控件保留 3 pt 透明边缘。内容卡片用普通表面，面板由外层提供材质。 | `PsycheFloatingGlassSurface`、`PsycheFloatingGlassSheetModifier` |
| [组件](index.html?tab=guide&section=controls) | 控件状态同时用形状、文案或勾选传达。复用 250 枚项目 SVG 和 20 个 Olympus 角色的 15 种姿态。群聊叠放时区分轮廓，聊天标题保持无描边。 | `PsycheIcons`、`PsycheIconMetrics`、`BloubAvatar` |
| [页面布局](index.html?tab=guide&section=layout) | 保留首页、对话、设置各自的密度。短面板适应内容高度，选择列表独立滚动，长编辑器可以展开。 | `HomeDockMetrics`、`BotBubbleMetrics`、`PsycheComposerGeometry`、`PsycheMetrics.Settings` |
| [动效与触感](index.html?tab=guide&section=motion) | 按实际发生的变化提供反馈。按钮按下和决定生效分开。减少动态效果时，仍显示状态和退出路径。 | `PsycheMotion`、`PsycheHaptics` |
| [任务与反馈](index.html?tab=guide&section=pattern) | 分清等待授权、等你回复、工作中、需要关注和定时任务。区分授权回执与工具执行结果。 | `HomeStatusResolver`、`BotApprovalCenter` |

## 设计提案与当前应用的边界

- 思考强度条保留原有石纹、金色裂纹和希腊字母粒子。在「组件库 → 思考强度」拖动石块、点选档位或使用左右方向键。网页从 `ThinkingGoldStone.swift` 读取轮廓、断面与裂纹，内嵌 `ThinkingMarble` 原图，以 Canvas 近似动画。原生展示中心直接调用正式对话使用的 `BotThinkingControl`，触感与原生渲染以 iPhone 为准。
- 首页使用项目的金蝶标记和神庙意象。网页重绘了粒子立面与点按散开效果，居中的 Psyche 字标、湘江路线卡片和所有演示文案均为本轮设计提案。网页使用浏览器的模糊、阴影和缓动近似液态玻璃与弹簧，无法体现原生折射、系统键盘和触感。
- `tokens.json` 的 `native` 记录生成时从 Swift 直接读取的颜色、别名、尺寸、字型和弹簧参数。`proposal` 记录本轮的语义映射、授权文案、材质和呈现方式。网页的字号缩放与 iOS 动态字体各自独立。不要把网页像素或 CSS 阴影直接写回 App。
- 原生展示中心以 `PsycheDesignGallery.swift` 为根，分为组件、场景与准则。正式 App 的 Debug 预览和独立 iOS 目标引用相同源文件。正式 App 的 Release 不包含演示入口，独立工程的 Release 保留展示能力。
- 正式 App 的页面与业务逻辑维持原样。`BotApprovalOutcome` 只有批准、拒绝、取消三种终态。当前请求超时为 300 秒，过期也会返回 `cancelled`。网页和原生样板单列「请求已过期」供设计比较。正式接入需要可靠的取消原因，缺失时只显示「请求已取消」。

## 正式业务页面接入建议

| 顺序 | 当前差异 | 建议与边界 |
| --- | --- | --- |
| 1 · 授权操作 | `BotApprovalCardView` 已用「允许一次」，`HomeInboxView` 仍用 36 pt 的「允许」，`BotApprovalInboxView` 用通用主按钮并在脚注解释单次范围。 | 逐页使用 `PsycheApprovalCard`，复用「允许一次」、44 pt 最小触控区域和可访问性说明。保留各入口的外层材质，沿用请求 ID 和原有决策回调。收起面板不能隐式拒绝。 |
| 2 · 首页状态 | `HomeStatusResolver` 将工具授权、用户问答和部分群聊活动归入 `needsReply`，`HomeBotRows` 共用同一提示。 | 保留筛选和排序，在展示层补充要做的事。相同请求只计一次，回答问题与授权互不影响。 |
| 3 · 面板 | 项目已有短面板、系统选择面板、编辑器、会话内浮层。 | 按任务复用 `PsycheFittedSheet`、`psychePanelPresentation`、`psycheEditorPresentation` 和 `psycheFloatingGlassSheet`。保留取消、草稿、滚动锚点与下拉关闭行为。 |
| 4 · 正式页面 | 网页中的样例数据不能覆盖所有实际会话或模型能力。 | 分别处理首页、对话和设置。保留已确认的头像动作、发消息路径与键盘避让。重点在真机查看大字、深色、低透明度、长参数、输入法和面板拖动。 |

正式接入时以现有 `BotApprovalRequest` 的可展示范围为准。完整命令预览只在原本允许的活跃对话展示。收件箱继续使用已脱敏、长度受限的摘要。确认按钮的样式不改变授权策略。

## 维护

在 Psyche 仓库根目录运行下方命令即可从工作区的 Swift 源文件、资源目录和 Olympus 动作源重新生成 `index.html` 与 `tokens.json`。只使用 Node.js 内置模块。

```powershell
node design/PsycheUI/build.cjs
```

更新准则、组件目录或 SwiftUI 片段后，另用装有 `markdown-it-py` 3 的 Python 3.10 以上环境运行 `python3 design/PsycheUI/handbook.py` 生成离线手册。已生成的手册无需 Python 即可打开。

| 源文件 | 负责内容 |
| --- | --- |
| `DesignSystem.md`、`handbook.py`、`src/handbook.*` | 准则、从原生目录读取用法、离线检索与色板 |
| `src/roles.json`、`build.cjs` | 设计提案、读取原生变量、内嵌资源与许可 |
| `src/art.js` | Olympus 矢量动作渲染、神庙粒子、湘江插画 |
| `src/components.js`、`src/screens.js` | 共享控件、页面、面板与演示内容 |
| `src/library.js`、`src/inspector.js` | 组件库、规范与单屏尺寸说明 |
| `src/page.html`、`src/workbench.js`、`src/*.css` | 预览外壳、共享状态、交互和适配 |

离线压缩包用于评审，解压后打开 `index.html` 即可。重新生成网页和抽取上游声明需要完整工作区。原生 `PsycheCatalog.zip` 已包含独立工程所需的源码、资源和手册。Olympus 所用 Bloub 的 MIT 许可保留在 HTML 源码中。
