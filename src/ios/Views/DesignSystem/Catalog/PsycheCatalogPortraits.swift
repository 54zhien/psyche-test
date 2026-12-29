#if DEBUG || PSYCHE_CATALOG
import SwiftUI

struct CatalogFaceGrid: View {
    @Binding var selection: BotAvatarShape
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: type.isAccessibilitySize ? 120 : 76), spacing: PsycheSpacing.sm)],
                  spacing: PsycheSpacing.md) {
            ForEach(BotAvatarShape.olympusChoices, id: \.rawValue) { shape in
                let selected = shape == selection
                Button {
                    guard !selected else { return }
                    selection = shape
                    PsycheHaptics.play(.selection)
                } label: {
                    VStack(spacing: PsycheSpacing.sm) {
                        PsychePortrait(shape: shape, size: 48).accessibilityHidden(true)
                        Text(verbatim: shape.avatarTitle).font(PsycheTypography.bodySmall)
                            .lineLimit(2).minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(PsycheColors.textPrimary)
                    .frame(maxWidth: .infinity).padding(.vertical, PsycheSpacing.md)
                    .background(selected ? PsycheSettingsPalette.recess : Color.clear,
                                in: RoundedRectangle(cornerRadius: PsycheRadius.surface))
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            PsycheIconView(.checkCircleFilled, size: PsycheIconMetrics.inline)
                                .foregroundStyle(PsycheColors.messageHighlight).padding(PsycheSpacing.xs)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PsychePressableButtonStyle())
                .accessibilityLabel(Text(verbatim: shape.avatarTitle))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

struct CatalogPortraits: View {
    @State private var selected = BotAvatarShape.psyche
    @State private var activity = BloubActivity.orbit
    @State private var groupCount = 3
    @State private var choosing = false
    @Environment(\.psycheReduceMotion) private var reduceMotion

    private var phases: [PsycheOption<BloubActivity>] {
        BloubActivity.allCases.map {
            PsycheOption(id: $0, title: Text(verbatim: $0 == .idle ? "静息" : $0.replyStatus),
                         detail: Text(verbatim: $0.rawValue))
        }
    }

    var body: some View {
        VStack(spacing: PsycheSpacing.md) {
            PsychePortrait(shape: selected, size: 124, activity: activity, animated: true)
                .frame(height: 164)
            Text(verbatim: selected.avatarTitle).font(PsycheTypography.headlineSmall)
            Text(verbatim: "\(selected.rawValue) · \(selected.avatarHex)")
                .font(PsycheTypography.code).foregroundStyle(PsycheColors.textSecondary).textSelection(.enabled)
            Button { choosing = true } label: {
                PsycheListRow(title: Text("任务动作"),
                              detail: Text(verbatim: activity == .idle ? "静息" : activity.replyStatus),
                              icon: .sparkles, value: Text(verbatim: activity.rawValue), disclosure: true)
            }.buttonStyle(PsychePressableButtonStyle())
            if reduceMotion { CatalogFootnote("已减少动态效果。动作保留静态画面和对应状态。") }
        }
        .frame(maxWidth: .infinity)
        .sheet(isPresented: $choosing) {
            PsycheChoiceSheet(title: Text("任务动作"), options: phases, selection: $activity,
                              searchIndex: { $0.rawValue + " " + ($0 == .idle ? "静息" : $0.replyStatus) })
        }
        PsycheSection(title: Text("\(BotAvatarShape.olympusChoices.count) 个角色"),
                      note: Text("只有上方选中的角色播放动作，列表保持静止。")) {
            CatalogFaceGrid(selection: $selected)
        }
        PsycheSection(title: Text("轮廓与叠放"), note: Text("首页群头像按真实轮廓留空隙。对话标题里的单个角色不加描边。")) {
            let others: [BotAvatarShape] = [.atlas, .iris, .poseidon, .nyx, .ariadne, .hermes]
            let faces = [selected] + others.filter { $0 != selected }
            HStack(spacing: PsycheSpacing.xxl) {
                VStack(spacing: PsycheSpacing.sm) {
                    PsychePortraitGroup(faces: Array(faces.prefix(groupCount)), size: 76)
                    Text("首页群聊").font(PsycheTypography.bodySmall)
                }
                VStack(spacing: PsycheSpacing.sm) {
                    PsychePortrait(shape: selected, size: 42).frame(height: 76)
                    Text("对话标题").font(PsycheTypography.bodySmall)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, PsycheSpacing.lg)
            .background(PsycheSettingsPalette.recess, in: RoundedRectangle(cornerRadius: PsycheRadius.surface))
            Stepper("群成员 \(groupCount) 位", value: $groupCount, in: 1...6)
        }
    }
}
#endif
