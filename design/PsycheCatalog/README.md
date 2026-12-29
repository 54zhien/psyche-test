# Psyche UI · 原生展示中心

这是 Psyche 的独立 iPhone / iPad 应用。打开后直接进入组件目录，演示资料只保留在当前会话。无需登录、API 密钥、外部模型或系统日历权限。

[离线手册](../PsycheUI/DesignSystem.html) · [Markdown 准则](../PsycheUI/DesignSystem.md) · [设计变量](../PsycheUI/tokens.json) · [共享组件](../../src/ios/Views/DesignSystem/Components/) · [展示中心源码](../../src/ios/Views/DesignSystem/Catalog/)

## 打开工程

1. 如果拿到的是 `PsycheCatalog.zip`，解压完整目录，保留 `design` 与 `src` 的相对位置。
2. 在 macOS 用支持项目中 Liquid Glass 接口的 Xcode 打开 [PsycheCatalog.xcodeproj](PsycheCatalog.xcodeproj)，选择 `PsycheCatalog` scheme 和 iPhone 或 iPad 运行目标。工程不依赖 CocoaPods 或第三方 Swift 包。
3. 真机安装需选择自己的签名团队和可用标识。`PsycheCatalog-unsigned.ipa` 是 iOS arm64 设备包，安装前也需要重签。默认标识为 `com.imzhien.psyche.catalog`，请保留与正式 App 的区分。
4. 在 Xcode 打开 [PsycheDesignGallery.swift](../../src/ios/Views/DesignSystem/PsycheDesignGallery.swift) 可以使用预览入口查看默认、深色、辅助字号与授权页。Windows 和 WSL 里的交叉编译只产出设备构建，不能从构建成功推断模拟器或真机观感。

## 从哪里开始

| 入口 | 可以做什么 |
| --- | --- |
| 组件 | 7 类 26 组示例。按中文用途或 Swift 类型名搜索，点星标收藏，在每页底部查看并复制用法 |
| 场景 | 从首页、对话、模型选择、设置与编辑、收件箱任意进入，使用同一份临时状态。可以单独重置场景 |
| 准则 | 9 组原生参考。查看实际语义色、字体、间距、圆角、触控高度，感受弹簧节奏和语义触感 |
| 预览选项 | 切换外观和字号，模拟减少动态效果、降低透明度与从右向左布局。此处不修改设备设置 |

### 建议真机走一遍

- **授权联动。** 从首页进入小满的对话，展开「湘江落日漫步」。先在对话查看完整参数，再从顶部头像进入 Bot 设置和工具授权。收起面板，请求仍然存在。允许一次或拒绝后到收件箱核对结果。演示从不向日历写入。
- **草稿与恢复。** 加入路线附件，发送一条演示消息，回复期间继续输入并按停止。切回首页查看新摘要。去「需要关注」筛选里重试文件导入，回到收件箱查看变化。
- **思考强度。** 在「组件 → 开关与强度」拖动石块或点按文字，查看字母和金色粒子流入裂纹、最高档常亮与回落效果。左上角返回可收起，再点行展开。「六档对照」独立保留选择，不修改示例模型的档位。
- **模型与编辑。** 切到「场景 → 模型选择」比较 Pro 的五档、Air 的开关、Mini 的无独立选项和 Reason 的三档。编辑头像、名称和备注，先取消放弃，再保存。查看首页和标题是否同步。
- **辅助显示。** 用「辅助 5」检查双操作、长标题和面板退出键。比较降低透明度前后的普通玻璃与实心金色内层。在角色页查看多人轮廓，深色和浅色都要能看清。

「组件 → 工具授权」是一条独立样例，能手动切换五种请求状态和提交中状态。场景使用不同的请求 ID。示例操作只作用于内存，复制按钮在用户主动点按时写入系统剪贴板。示例密钥请只用虚构字符。

## 共享方式

- 正式工程的 `DesignSystem` 使用 Xcode 文件系统同步组。组件位于 `Components/`，独立工程通过相对路径引用同一份 Swift 实现。基础来源包括颜色、排版、动效、触感、设置行、图标、消息分组、输入栏布局与表面、Olympus 动作和资源加载。
- 思考强度条直接引用正式工程的 `BotThinkingControl`、`ThinkingGoldRail`、`ThinkingGoldStone`、`ThinkingGoldStream`、`ThinkingFlow` 和 `ThinkingMarble` 纹理。生成器从 `LLMTypes.swift` 取出原始 `ThinkingLevel` 声明。手势、金色粒子与分档触感由原控件处理，持续动效遵循设备的系统「减弱动态效果」设置。
- `Catalog/` 与 `PsycheDesignGallery.swift` 受 `DEBUG || PSYCHE_CATALOG` 条件保护。独立应用的 Debug 和 Release 都定义 `PSYCHE_CATALOG`。正式应用没有新增导航入口，正式 Release 不编入展示页面和示例数据。
- `App/CatalogBindings.swift` 从正式设置、首页和角色声明抽取展示所需的最少内容。`App/CatalogTemple.swift` 从正式首页和金色粒子着色器生成。独立应用通过 Metal 运行时加载同一段程序，增加 iOS 16 回调兼容和预览动效开关。正式应用仍使用自己的 Metal 编译流程。
- `App/PsycheCatalogApp.swift` 只提供启动根和本地化适配。`Catalog.xcassets` 中的独立图标取自 Psyche 的现成深色图稿。原生图标、角色与动作保留原资源和 Bloub 许可。
- 组件按源文件和 App 内部类型复用。完整源码压缩包包含构建所需的目录，省去业务存储、提供方、完整会话工程和用户资料。仅复制 `Components/` 会缺少基础定义与资源。

## 在完整仓库中维护

改组件的实现会同时作用于两个 target。新增、移动或删除 Swift 文件，修改抽取来源或资源后，在仓库根目录重新生成。不要手改 `CatalogBindings.swift`、`CatalogTemple.swift` 或生成的 `project.pbxproj`。

```powershell
node design/PsycheUI/build.cjs
wsl.exe -d Ubuntu-24.04 --exec python3 /mnt/d/Psyche-Project/design/PsycheUI/handbook.py
py -3 design/PsycheCatalog/project.py --archive
```

第二行按实际路径调整。手册生成使用 Python 3.10 以上和 `markdown-it-py` 3，工程生成只用 Python 标准库。运行 `project.py` 不带参数时只更新工程和宿主适配。`--archive` 会按工程输入生成 `build/PsycheCatalog/PsycheCatalog.zip` 并回读文件内容。解压后的独立工程已经包含生成结果，可以直接编译。

### 从独立包做本地设备构建

下面的命令在已配置 Swift、iOS SDK、xtool 和 `rsvg-convert` 的 Linux / WSL 环境运行。使用全新解压目录，避免上一次构建缓存覆盖本次源文件。进入解压后的 `PsycheCatalog` 根目录再运行。

```sh
cd design/PsycheCatalog
xtool dev build --scheme PsycheCatalog --configuration release
python3 package_ipa.py
```

输出位于解压目录的 `build/PsycheCatalog/PsycheCatalog-unsigned.ipa`。如需指定位置可加 `--output /path/to/PsycheCatalog-unsigned.ipa`。打包脚本沿用项目的 `PsycheGlyphs` 与 `OlympusMotion.bin` 读取方式，逐项回读压缩内容，保留主程序执行权限。Xcode 编译则直接使用资源目录。

### 新增组件页

1. 复用 `PsycheColors`、`PsycheTypography`、`PsycheSpacing` 等语义变量，先让组件接受最少的值、绑定与动作。
2. 在 `Catalog/PsycheCatalogIndex.swift` 登记分组、图标、名称、说明和类型名，在 `PsycheCatalogDestination.swift` 增加详情视图与代码片段。
3. 在对应分组补齐典型内容、长文案、禁用或失败情况。跨场景的数据集中到 `PsycheCatalogSession.swift`。不要引入真实数据库、权限或网络请求。
4. 更新准则和本地化键，重新生成工程与手册。最后按使用场景做人工验收，单独记录编译、打包和真机结论。
