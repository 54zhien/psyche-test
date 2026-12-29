#if DEBUG || PSYCHE_CATALOG
import SwiftUI

import UIKit

struct CatalogColors: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type
    @State private var copied: String?

    private typealias Colors = PsycheUIColors
    private typealias Sample = (name: String, value: UIColor)
    private let groups: [(title: String, colors: [Sample])] = [
        ("强调与文字", [
            ("glassButtonGold", Colors.glassButtonGold), ("glassButtonLabel", Colors.glassButtonLabel),
            ("messageHighlight", Colors.messageHighlight), ("textPrimary", Colors.textPrimary),
            ("textSecondary", Colors.textSecondary), ("textTertiary", Colors.textTertiary),
            ("textAccent", Colors.textAccent), ("textLink", Colors.textLink)
        ]),
        ("画布与内容", [
            ("bgCanvas", Colors.bgCanvas), ("bgCanvasSubtle", Colors.bgCanvasSubtle),
            ("bgPrimary", Colors.bgPrimary), ("bgSecondary", Colors.bgSecondary),
            ("bgTertiary", Colors.bgTertiary), ("bgElevatedPrimary", Colors.bgElevatedPrimary),
            ("bgGrouped", Colors.bgGrouped), ("bgGroupedSurface", Colors.bgGroupedSurface),
            ("bgListIcon", Colors.bgListIcon), ("bgUserBubble", Colors.bgUserBubble),
            ("bgCodeBlock", Colors.bgCodeBlock), ("bgInlineCode", Colors.bgInlineCode),
            ("bgScrim", Colors.bgScrim), ("bgProgressTrack", Colors.bgProgressTrack)
        ]),
        ("图标与分隔", [
            ("iconPrimary", Colors.iconPrimary), ("iconSecondary", Colors.iconSecondary),
            ("iconTertiary", Colors.iconTertiary), ("iconAccent", Colors.iconAccent),
            ("iconDisclosure", Colors.iconDisclosure), ("borderLight", Colors.borderLight),
            ("borderDefault", Colors.borderDefault), ("borderHeavy", Colors.borderHeavy),
            ("borderInput", Colors.borderInput), ("borderListIcon", Colors.borderListIcon),
            ("separator", Colors.separator)
        ]),
        ("交互", [
            ("interactivePrimaryBg", Colors.interactivePrimaryBg), ("interactivePrimaryLabel", Colors.interactivePrimaryLabel),
            ("interactiveSecondaryBg", Colors.interactiveSecondaryBg), ("interactiveRowPress", Colors.interactiveRowPress),
            ("interactiveControlDefault", Colors.interactiveControlDefault), ("interactiveProgressFill", Colors.interactiveProgressFill)
        ]),
        ("状态与加载", [
            ("destructiveLabel", Colors.destructiveLabel), ("statusErrorBg", Colors.statusErrorBg),
            ("statusErrorText", Colors.statusErrorText),
            ("statusSuccessBg", Colors.statusSuccessBg), ("statusSuccessText", Colors.statusSuccessText),
            ("statusWarningBg", Colors.statusWarningBg), ("statusWarningText", Colors.statusWarningText),
            ("connectionReady", Colors.connectionReady), ("streamingHighlight", Colors.streamingHighlight),
            ("thinkingNeutral", Colors.thinkingNeutral), ("loadingBg", Colors.loadingBg), ("loadingFg", Colors.loadingFg)
        ])
    ]

    var body: some View {
        CatalogFootnote("先确定语义，再选颜色。金色填充配深字，浅色底的小字用深金。点一行复制当前外观的色值，半透明颜色最后两位为透明度。")
        ForEach(groups, id: \.title) { group in
            PsycheSection(title: Text(verbatim: group.title), spacing: PsycheSpacing.xs) {
                ForEach(group.colors, id: \.name) { sample in
                    swatch(sample)
                }
            }
        }
        CatalogLink(item: .material)
    }

    private func swatch(_ sample: Sample) -> some View {
        let value = Self.hex(sample.value, dark: scheme == .dark)
        return Button {
            UIPasteboard.general.string = value
            copied = sample.name
        } label: {
            HStack(spacing: PsycheSpacing.md) {
                RoundedRectangle(cornerRadius: PsycheRadius.control)
                    .fill(Color(uiColor: sample.value))
                    .overlay(RoundedRectangle(cornerRadius: PsycheRadius.control).strokeBorder(PsycheColors.borderHeavy))
                    .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                    Text(verbatim: sample.name).font(PsycheTypography.code)
                    Text(verbatim: value).font(PsycheTypography.bodySmall).monospacedDigit()
                        .foregroundStyle(PsycheColors.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !type.isAccessibilitySize {
                    PsycheIconView(copied == sample.name ? .check : .copy, size: PsycheIconMetrics.inline)
                        .foregroundStyle(copied == sample.name ? PsycheColors.statusSuccessText : PsycheColors.iconSecondary)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(PsycheColors.textPrimary).multilineTextAlignment(.leading)
            .frame(minHeight: PsycheControlHeight.settingsRow).contentShape(Rectangle())
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityHint("复制色值")
        .accessibilityValue(copied == sample.name ? Text("已复制") : Text(verbatim: ""))
    }

    private static func hex(_ color: UIColor, dark: Bool) -> String {
        let resolved = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard resolved.getRed(&r, green: &g, blue: &b, alpha: &a) else { return resolved.description }
        let channels = [r, g, b] + (a < 1 ? [a] : [])
        return "#" + channels.map { String(format: "%02X", Int((min(1, max(0, $0)) * 255).rounded())) }.joined()
    }
}

struct CatalogTypography: View {
    private let styles: [(name: String, font: Font, example: String)] = [
        ("headlineSmall", PsycheTypography.headlineSmall, "湘江落日漫步"),
        ("titleLarge", PsycheTypography.titleLarge, "路线概览"),
        ("titleMedium", PsycheTypography.titleMedium, "杜甫江阁"),
        ("titleSmall", PsycheTypography.titleSmall, "从江阁南侧出发"),
        ("bodyLarge", PsycheTypography.bodyLarge, "沿着江边向北走，傍晚六点在桥下碰面。"),
        ("bodyMedium", PsycheTypography.bodyMedium, "预计步行 3 公里，约需 1 小时。"),
        ("bodySmall", PsycheTypography.bodySmall, "刚刚更新 · 3 个停留点"),
        ("labelLarge", PsycheTypography.labelLarge, "保存路线"),
        ("labelMedium", PsycheTypography.labelMedium, "等待回复"),
        ("labelSmall", PsycheTypography.labelSmall, "18:30"),
        ("sectionHeader", PsycheTypography.sectionHeader, "更多选项"),
        ("code", PsycheTypography.code, "route.stops.count → 3")
    ]

    var body: some View {
        CatalogFootnote("语义字体跟随系统字号。多行标题先换行，按钮放不下就改成上下排。代码块保留等宽字和原始缩进。")
        ForEach(styles, id: \.name) { style in
            VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                Text(verbatim: style.name).font(PsycheTypography.code).textSelection(.enabled)
                    .foregroundStyle(PsycheColors.textSecondary)
                Text(verbatim: style.example).font(style.font).fixedSize(horizontal: false, vertical: true)
                PsycheRule().padding(.top, PsycheSpacing.sm)
            }
        }
        CatalogLink(item: .inclusive)
    }
}

struct CatalogDimensions: View {
    private typealias Scale = (name: String, value: CGFloat)
    private let spaces: [Scale] = [
        ("xxs", PsycheSpacing.xxs), ("xs", PsycheSpacing.xs), ("xsPlus", PsycheSpacing.xsPlus),
        ("sm", PsycheSpacing.sm), ("smPlus", PsycheSpacing.smPlus), ("md", PsycheSpacing.md),
        ("mdPlus", PsycheSpacing.mdPlus), ("lg", PsycheSpacing.lg), ("xl", PsycheSpacing.xl),
        ("xxl", PsycheSpacing.xxl), ("xxxl", PsycheSpacing.xxxl), ("s36", PsycheSpacing.s36),
        ("s48", PsycheSpacing.s48), ("s56", PsycheSpacing.s56), ("s64", PsycheSpacing.s64)
    ]
    private let radii: [Scale] = [
        ("xs", PsycheRadius.xs), ("sm", PsycheRadius.sm), ("md", PsycheRadius.md),
        ("control", PsycheRadius.control), ("surface", PsycheRadius.surface), ("card", PsycheRadius.card)
    ]
    private let controls: [Scale] = [
        ("小型视觉面", PsycheControlHeight.sm), ("紧凑视觉面", PsycheControlHeight.compact),
        ("常规热区", PsycheControlHeight.standard), ("设置行", PsycheControlHeight.settingsRow),
        ("开关行", PsycheControlHeight.settingsToggle), ("双行导航", PsycheControlHeight.settingsNavMultiLine)
    ]

    var body: some View {
        PsycheSection(title: Text("间距 · pt"), note: Text("短标签和图标用 4–8，组内用 12–16，组间用 24–32。分隔线根据屏幕倍率取一个物理像素。")) {
            ForEach(spaces, id: \.name) { sample in
                HStack {
                    Text(verbatim: sample.name).font(PsycheTypography.code)
                    Spacer()
                    Capsule().fill(PsycheColors.iconPrimary).frame(width: sample.value, height: 8)
                    Text(verbatim: "\(Int(sample.value))").monospacedDigit().frame(minWidth: 36, alignment: .trailing)
                }
            }
        }
        PsycheSection(title: Text("连续圆角")) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88))], spacing: PsycheSpacing.lg) {
                ForEach(radii, id: \.name) { sample in
                    VStack {
                        RoundedRectangle(cornerRadius: sample.value, style: .continuous)
                            .fill(PsycheColors.bgSecondary).frame(width: 72, height: 56)
                        Text(verbatim: "\(sample.name) · \(Int(sample.value))").font(PsycheTypography.bodySmall)
                    }
                }
            }
        }
        PsycheSection(title: Text("控件高度"), note: Text("视觉面可以小于 44 pt。独立操作至少保留 44 × 44 pt，内容变大时行高继续增长。")) {
            ForEach(controls, id: \.name) { control in
                Text(verbatim: "\(control.name) · \(Int(control.value)) pt")
                    .font(PsycheTypography.bodyMedium)
                    .frame(maxWidth: .infinity, minHeight: control.value)
                    .background(PsycheSettingsPalette.recess, in: RoundedRectangle(cornerRadius: PsycheRadius.control))
            }
        }
        CatalogLink(item: .layout)
    }
}
#endif
