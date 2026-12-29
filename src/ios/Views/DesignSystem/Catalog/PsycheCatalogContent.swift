#if DEBUG || PSYCHE_CATALOG
import SwiftUI

import UIKit

struct CatalogSurfaces: View {
    @State private var spacing = 1
    private let gaps = [PsycheSpacing.sm, PsycheSpacing.md, PsycheSpacing.xl]

    var body: some View {
        PsycheSection(title: Text("内容间距")) {
            PsycheSegments(label: Text("内容间距"), options: gaps.enumerated().map {
                PsycheOption(id: $0.offset, title: Text(verbatim: "\(Int($0.element)) pt"))
            }, selection: $spacing)
        }
        PsycheCard(spacing: gaps[spacing]) {
            Text("独立内容").font(PsycheTypography.titleMedium)
            CatalogFootnote("单个任务或一份结果可以拥有独立边界。")
            PsycheRule()
            Text("下一步 · 查看路线").font(PsycheTypography.bodyLarge)
        }
        PsycheCard(surface: .inset, spacing: gaps[spacing]) {
            Text("辅助内容").font(PsycheTypography.titleMedium)
            CatalogFootnote("解释、引用和次级参数使用低对比的内嵌层。")
        }
        PsycheCard(surface: .flat, spacing: gaps[spacing]) {
            Text("直接排在页面上").font(PsycheTypography.titleMedium)
            CatalogFootnote("在系统面板和设置分组中保留页边距，省去多余的边框。")
        }
        CatalogLink(item: .dimensions)
    }
}

struct CatalogBars: View {
    @State private var name = "散步路线"
    @State private var editing = false
    @State private var back = false

    var body: some View {
        PsycheSection(title: Text("自定义标题栏"), note: Text("系统导航已提供返回键的页面只放一套导航。这里的返回键只切换样例内容。")) {
            PsycheBar(title: Text(verbatim: back ? "我的路线" : name), subtitle: back ? nil : Text("长沙 · 3 个停留点")) {
                if back {
                    PsycheIconButton(icon: .arrowRight, label: Text("打开路线")) { back = false }
                } else {
                    PsycheIconButton(icon: .chevronLeft, label: Text("回到路线列表")) { back = true }
                }
            } trailing: {
                PsycheToolMenu(label: Text("路线操作")) {
                    Button("重命名") { editing = true }
                    Button("恢复默认名称") { name = "散步路线" }
                }
            }
            .padding(.vertical, PsycheSpacing.sm)
            .background(PsycheSettingsPalette.recess, in: RoundedRectangle(cornerRadius: PsycheRadius.card))
        }
        PsycheSection(title: Text("列表行"), spacing: 0) {
            if back {
                Button { back = false } label: {
                    PsycheListRow(title: Text(verbatim: name), detail: Text("湘江沿岸"), icon: .map, disclosure: true)
                }.buttonStyle(PsychePressableButtonStyle())
            } else {
                Button { editing = true } label: {
                    PsycheListRow(title: Text("路线名称"), icon: .pencil, value: Text(verbatim: name), disclosure: true)
                }.buttonStyle(PsychePressableButtonStyle())
                PsycheRule(inset: 40)
                PsycheListRow(title: Text("预计步行"), detail: Text("含一段停留休息时间"), icon: .clock, value: Text("约 1 小时"))
                PsycheRule(inset: 40)
                CatalogLink(item: .files)
            }
        }.sheet(isPresented: $editing) { CatalogRenameSheet(name: $name) }
    }
}

struct CatalogFiles: View {
    @State private var names = ["湘江路线.txt", "沿途的树与灯光·冬季湘江慢步影像记录.pdf", "灯光参考.png"]
    @State private var selection: String?
    @State private var progress = 0.42
    @State private var removed: String?

    var body: some View {
        PsycheSection(title: Text("附件列表"), spacing: PsycheSpacing.sm) {
            PsycheFileRow(name: "长沙散步", detail: Text("\(names.count) 个附件"), directory: true)
            PsycheRule()
            ForEach(names, id: \.self) { name in
                PsycheFileRow(name: name, detail: Text("本地示例"), open: {
                    selection = selection == name ? nil : name
                }, remove: {
                    if selection == name { selection = nil }
                    names.removeAll { $0 == name }
                    removed = name
                })
            }
            if let selection {
                PsycheCard(surface: .inset) {
                    Text(verbatim: selection).font(PsycheTypography.titleSmall)
                    CatalogFootnote("附件详情示例 · 不读取设备内容。")
                }
            }
            if let removed {
                PsycheNotice(title: Text("已从草稿移除附件"), message: Text(verbatim: removed),
                             actionTitle: Text("撤销"), action: {
                    names.append(removed); self.removed = nil
                })
            }
            if names.count != 3 {
                PsycheActionButton("恢复完整列表", emphasis: .plain) {
                    names = ["湘江路线.txt", "沿途的树与灯光·冬季湘江慢步影像记录.pdf", "灯光参考.png"]
                    removed = nil
                }
            }
        }
        PsycheSection(title: Text("已知传输进度")) {
            PsycheFileRow(name: "周末拍摄素材.zip",
                          detail: Text(verbatim: progress == 1 ? "传输完成" : progress.formatted(.percent.precision(.fractionLength(0)))),
                          progress: progress)
            Slider(value: $progress, in: 0...1, step: 0.01) { Text("模拟传输进度") }
        }
        CatalogLink(item: .symbols)
    }
}

struct CatalogMedia: View {
    @Environment(\.colorScheme) private var scheme
    @State private var shown = false
    @State private var attached = true
    @State private var showRemove = true

    var body: some View {
        let artwork = PsycheImageResources.uiImage("PsycheAppIconPreview", dark: scheme == .dark)
        PsycheSection(title: Text("图片附件"), note: Text("打开后可以双击或双指缩放。查看器只接收已经加载的本地图片。")) {
            if let artwork {
                Toggle("显示移除操作", isOn: $showRemove).tint(.green)
                if attached {
                    PsycheMediaTile(thumbnail: Image(uiImage: artwork),
                                    label: Text("查看 Psyche 蝴蝶图标"), size: 128,
                                    remove: showRemove ? { attached = false } : nil) { shown = true }
                        .fullScreenCover(isPresented: $shown) {
                            PsycheMediaViewer(image: artwork, title: Text("图标原图"),
                                              description: Text("Psyche 的金色蝴蝶标记"))
                        }
                } else {
                    PsycheEmptyState(icon: .photo, title: Text("已移除附件"), actionTitle: Text("恢复图片"),
                                     action: { attached = true })
                }
            } else {
                PsycheNotice(title: Text("无法载入图标资源"), message: Text("请检查 PsycheAppIconPreview 所属的资源目录。"), tone: .error)
            }
        }
    }
}
#endif
