#if DEBUG || PSYCHE_CATALOG
import SwiftUI

enum CatalogTab: String, CaseIterable, Identifiable {
    case components = "组件", scenes = "场景", guide = "准则"

    var id: Self { self }
    var icon: PsycheIcon {
        switch self {
        case .components: return .cube
        case .scenes: return .chatBubbles
        case .guide: return .docRichtext
        }
    }
    var fallbackIcon: String {
        switch self {
        case .components: return "square.grid.2x2"
        case .scenes: return "bubble.left.and.bubble.right"
        case .guide: return "book"
        }
    }
}

@MainActor final class CatalogDisplay: ObservableObject {
    enum Theme: String, CaseIterable {
        case system = "系统", light = "浅色", dark = "深色"
        var scheme: ColorScheme? {
            switch self {
            case .system: return nil
            case .light: return .light
            case .dark: return .dark
            }
        }
    }

    enum TypeSize: String, CaseIterable {
        case system = "系统", standard = "标准", large = "特大", accessible = "辅助 2", maximum = "辅助 5"
        var size: DynamicTypeSize? {
            switch self {
            case .system: return nil
            case .standard: return .large
            case .large: return .xxxLarge
            case .accessible: return .accessibility2
            case .maximum: return .accessibility5
            }
        }
    }

    @Published var theme = Theme.system
    @Published var type = TypeSize.system
    @Published var reduceMotion = false
    @Published var opaque = false
    @Published var rtl = false
    @Published var showOptions = false
    @Published var favorites: Set<CatalogItem> = []

    var customized: Bool { theme != .system || type != .system || reduceMotion || opaque || rtl }

    func restore() {
        theme = .system
        type = .system
        reduceMotion = false
        opaque = false
        rtl = false
    }

    func toggleFavorite(_ item: CatalogItem) {
        if !favorites.insert(item).inserted { favorites.remove(item) }
        PsycheHaptics.play(.selection)
    }
}

struct CatalogOptionsButton: View {
    @EnvironmentObject private var display: CatalogDisplay
    @State private var presented = false
    var body: some View {
        Button { presented = true } label: {
            PsycheIconView(.sliders, size: PsycheIconMetrics.action)
                .foregroundStyle(PsycheColors.iconPrimary)
                .overlay(alignment: .topTrailing) {
                    if display.customized {
                        Circle().fill(PsycheColors.glassButtonGold)
                            .frame(width: PsycheSpacing.sm, height: PsycheSpacing.sm)
                            .offset(x: PsycheSpacing.xs, y: -PsycheSpacing.xs)
                    }
                }
                .frame(minWidth: PsycheControlHeight.standard, minHeight: PsycheControlHeight.standard)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("预览选项")
        .accessibilityValue(display.customized ? Text("已自定义") : Text("跟随系统"))
        .sheet(isPresented: $presented) { CatalogOptions() }
    }
}

struct CatalogOptions: View {
    @EnvironmentObject private var display: CatalogDisplay
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var systemMotion
    @Environment(\.accessibilityReduceTransparency) private var systemTransparency

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PsycheMetrics.Settings.sectionGap) {
                    PsycheSection(title: Text("外观")) {
                        PsycheSegments(label: Text("外观"), options: CatalogDisplay.Theme.allCases.map {
                            PsycheOption(id: $0, title: Text(verbatim: $0.rawValue))
                        }, selection: $display.theme)
                        PsycheControlRow(title: Text("字号"), icon: .pencil) {
                            PsycheChoiceMenu(label: Text("字号"), options: CatalogDisplay.TypeSize.allCases.map {
                                PsycheOption(id: $0, title: Text(verbatim: $0.rawValue))
                            }, selection: $display.type)
                        }
                        PsycheCard(surface: .inset, spacing: PsycheSpacing.xs) {
                            Text("湘江落日漫步").font(PsycheTypography.titleMedium)
                            Text("傍晚六点，从杜甫江阁出发。")
                                .font(PsycheTypography.bodyLarge).foregroundStyle(PsycheColors.textSecondary)
                        }
                    }
                    PsycheSettingsSection("辅助显示", footer: "只影响展示中心里的组件。系统已开启的辅助选项会始终保留。") {
                        PsycheSettingsToggleRow("减少动态效果", isOn: systemMotion ? .constant(true) : $display.reduceMotion)
                            .disabled(systemMotion)
                        PsycheSettingsDivider()
                        PsycheSettingsToggleRow("降低透明度", isOn: systemTransparency ? .constant(true) : $display.opaque)
                            .disabled(systemTransparency)
                        PsycheSettingsDivider()
                        PsycheSettingsToggleRow("从右向左布局", isOn: $display.rtl)
                    }
                    PsycheActionButton("跟随系统设置", icon: .restore, emphasis: .secondary) { display.restore() }
                        .disabled(!display.customized)
                }
                .psycheSettingsScope()
                .padding(.horizontal, PsycheMetrics.Settings.pageInset)
                .padding(.vertical, PsycheSpacing.lg)
                .frame(maxWidth: PsycheComponentMetrics.pageWidth)
            }
            .navigationTitle("预览选项").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .psycheEditorPresentation()
        .preferredColorScheme(display.theme.scheme)
    }
}
#endif
