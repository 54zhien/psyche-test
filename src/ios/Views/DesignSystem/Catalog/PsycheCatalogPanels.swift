#if DEBUG || PSYCHE_CATALOG
import SwiftUI

struct CatalogSheets: View {
    enum Sheet: String, Identifiable {
        case fitted, selection, editor
        var id: Self { self }
    }
    @State private var sheet: Sheet?
    @State private var name = "湘江落日漫步"
    @State private var mode = "步行"
    @State private var reminder = false
    private let options = ["步行", "骑行", "公交", "地铁", "出租车", "自驾", "轮渡"]

    var body: some View {
        PsycheSection(title: Text("同一份行程"), note: Text("短面板由内容撑开。选择即生效，编辑则点保存后才生效。")) {
            VStack(spacing: 0) {
                row("出发提醒", icon: .alarm, value: reminder ? "提前 15 分钟" : "关闭", sheet: .fitted)
                PsycheRule(inset: 40)
                row("出行方式", icon: .routeSplit, value: mode, sheet: .selection)
                PsycheRule(inset: 40)
                row("路线名称", icon: .pencil, value: name, sheet: .editor)
            }
        }
        .sheet(item: $sheet) { active in
            switch active {
            case .fitted:
                PsycheFittedSheet(title: "出发提醒") {
                    Toggle("提前 15 分钟提醒", isOn: $reminder).tint(.green)
                    CatalogFootnote("只改变当前示例的显示，不会创建系统通知。")
                }
            case .selection:
                PsycheChoiceSheet(title: Text("出行方式"), options: options.map {
                    PsycheOption(id: $0, title: Text(verbatim: $0))
                }, selection: $mode, searchIndex: { $0 })
            case .editor:
                CatalogRenameSheet(name: $name)
            }
        }
        CatalogLink(item: .preferences)
        CatalogLink(item: .floating)
    }

    private func row(_ title: String, icon: PsycheIcon, value: String, sheet: Sheet) -> some View {
        Button { self.sheet = sheet } label: {
            PsycheListRow(title: Text(verbatim: title), icon: icon, value: Text(verbatim: value), disclosure: true)
        }.buttonStyle(PsychePressableButtonStyle())
    }
}

struct CatalogFloating: View {
    @State private var showing = false
    @State private var selection = "湘江沿岸"

    var body: some View {
        PsycheSection(title: Text("页内选择"), note: Text("只有把手接管下拉手势。面板打开后，背景内容暂时停止响应。")) {
            PsycheCard {
                Text("散步区域").font(PsycheTypography.titleMedium)
                Text(verbatim: selection).font(PsycheTypography.bodyLarge)
                PsycheActionButton("打开悬浮面板", icon: .map, emphasis: .glass) { showing = true }
            }
        }
        .fullScreenCover(isPresented: $showing) { CatalogFloatingCanvas(selection: $selection) }
        CatalogLink(item: .models)
    }
}

private struct CatalogFloatingCanvas: View {
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var presented = true
    private let zones = ["湘江沿岸", "岳麓山", "橘子洲", "西园北里", "潮宗街"]

    var body: some View {
        VStack(spacing: PsycheSpacing.xl) {
            PsycheBar(title: Text("步行路线")) {
                PsycheIconButton(icon: .close, label: Text("关闭示例")) { dismiss() }
            } trailing: {
                PsycheIconButton(icon: .map, label: Text("选择区域")) { presented = true }
            }
            Spacer()
            PsychePortrait(shape: .poseidon, size: 104)
            Text(verbatim: selection).font(.largeTitle.bold())
            PsycheActionButton("选择区域", emphasis: .secondary, fillsWidth: false) { presented = true }
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PsycheColors.bgCanvas.ignoresSafeArea())
        .psycheFloatingPanel(isPresented: $presented, title: Text("选择区域")) {
            PsycheChoiceList(options: zones.map { PsycheOption(id: $0, title: Text(verbatim: $0), icon: .map) },
                             selection: $selection) { _ in presented = false }
        }
    }
}
#endif
