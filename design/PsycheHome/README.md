# Psyche 首页 · SwiftUI

这是一个独立的 iPhone / iPad 目标。Codex Cloud 和 Xcode 都使用 `Sources/` 中的同一套 Swift 文件。启动后直接显示会话列表，示例数据保存在内存，不需要登录、API Key 或正式 App 的数据库。应用标识为 `com.imzhien.psyche.homepreview`。

## 在 Codex Cloud 预览

如果 Cloud 工作区有这份工程，选择 `design/PsycheHome/Sources`。工作区没有本地改动时，可在支持文件上传的客户端附上 `build/PsycheHome/PsycheHome.zip`。独立压缩包解压后选择 `PsycheHome/Sources`，无需在云端安装 Node 或 Python 依赖。

也可单独上传 `build/PsycheHome/PsycheHome.swift` 并让 Cloud 直接编译这一个文件。它由打包脚本从同一组源码合并导出。两种输入任选其一，混用会导致入口重复。Cloud 需已提供受管的 Swift 编译器和仅本人可访问的 HTTP 预览入口。

可以直接发送下面这段话。

> 用 Cloud 的 iphone-ipad-apps-and-games 技能运行 PsycheHome。以 PsycheHome 工程的 Sources 目录为唯一 SwiftUI 目标。用官方预览器编译，检查首页和搜索操作，打开仅我可访问的预览并返回链接与第三方声明。请保留原有 Swift 源码，遇到兼容性错误时列出文件、行号和诊断。不推送仓库，不改环境权限，不运行自动化测试。

后续修改同一个 Cloud 工作区的 Swift 文件时，要求重新编译并替换当前预览。页面上的 **Reload app** 只重新启动最近一次成功的构建。预览运行在 WebAssembly 中，SwiftUI 支持范围和系统外观与 iOS 有差异。[OpenAI 使用说明](https://help.openai.com/en/articles/20001545-using-codex-cloud)

## 在 Xcode 打开

打开 `PsycheHome.xcodeproj`，选择同名方案和 iOS 16 或更高版本的设备。在 `HomePreview.swift` 的 Canvas 可预览浅色、深色、搜索和放大文字四种状态。项目没有远程包、额外 Build Phase 或签名团队。真机安装时需要自己的开发者签名。

要在 Xcode 中查看简化材质，可在目标的 **Active Compilation Conditions** 里添加 `PSYCHE_PORTABLE`。该开关只替换材质，不能模拟 WebAssembly 运行时。

## 预览操作

- 搜索「小芽」可以同时看到置顶 Bot 和相关群聊。清空搜索会恢复原来的筛选和置顶布局。
- 点左下角筛选，切换工作中、等待回复、需要处理、定时任务和空闲。置顶区遵循正式首页的筛选规则。
- 点任意会话查看详情。主 Bot 始终置顶，其他会话都可以调整。超出单屏时可横向滚动。
- 点右上角加号，新建示例 Bot 或群聊。右下角收件箱可以处理示例请求。日历和文件操作只改变样例文案。
- 在左上角设置中切换深色外观、放大文字或还原示例首页。

## 从正式 App 同步

在仓库根目录使用 Node 运行 `node design/PsycheHome/sync.cjs`。同步只读取 `src/ios`，不会修改 App、签名、数据库或工程配置。要重新打包，在 Windows 运行 `py -3 design/PsycheHome/archive.py`，在 macOS 或 Linux 运行 `python3 design/PsycheHome/archive.py`。打包会先同步，再核对压缩包内容和每个源文件的字节。

| 预览文件 | 复用内容 |
| --- | --- |
| `HomeRoster.swift` | 直接同步正式 App 的置顶、排序、筛选和搜索分组 |
| `HomeNative.swift` | 同步会话行和分隔线、置顶项、尺寸与间距、工具栏与搜索栏布局、筛选项中文文案、关键词匹配、颜色和神殿粒子计算 |
| `HomeArtwork.swift` | 从 `OlympusMotion.bin` 读取 20 个头像的静态姿态，从 App 的 SVG 读取首页图标 |
| `HomePreview.swift`、`Panels.swift` | 独立入口、列表、搜索、悬浮面板和仅限预览的交互 |
| `SampleData.swift`、`Portrait.swift` | 内存数据、样例时间、SwiftUI 矢量路径与神殿静态绘制 |

前三个文件由脚本生成。修改共用布局时，编辑正式来源后再同步。只尝试新外观时，先修改独立预览层。同步脚本按源文件中的声明和结构定位代码，正式组件改名或重构后要一起更新定位规则。

预览用 SwiftUI 路径展示 Olympus 和神殿。使用 Xcode 26 或更高版本构建时，iOS 目标复用正式 App 的悬浮材质，支持系统 Liquid Glass 与降低透明度。Cloud 用描边与投影表现相同布局。正式 App 的连续头像动效、Metal 粒子交互、触感、聊天历史检索和实际授权流程仍留在正式目标。头像授权见 [Bloub-LICENSE.txt](Bloub-LICENSE.txt)。
