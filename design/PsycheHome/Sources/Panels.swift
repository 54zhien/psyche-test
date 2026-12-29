import SwiftUI
import Foundation

extension HomePreview {
    func floatingPanel(_ target: HomePanel) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .bottom) {
                Button { panel = nil } label: {
                    Color.black.opacity(0.24).ignoresSafeArea().contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起")
                VStack(spacing: 6) {
                    Capsule().fill(palette.timestamp.opacity(0.45)).frame(width: 34, height: 4)
                    HStack {
                        Text(panelTitle(target)).font(.system(size: 21, weight: .bold))
                        Spacer()
                        Button { panel = nil } label: {
                            icon("x", side: 17)
                                .frame(width: 34, height: 34).background(Circle().fill(palette.quiet))
                                .frame(width: 44, height: 44).contentShape(Circle())
                        }
                        .buttonStyle(.plain).accessibilityLabel("关闭")
                    }
                    .padding(.leading, 4)
                    ViewThatFits(in: .vertical) {
                        panelContent(target).fixedSize(horizontal: false, vertical: true)
                        ScrollView { panelContent(target) }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 11)
                .padding(.bottom, 20)
                .frame(maxWidth: 520)
                .modifier(PanelSurface(palette: palette))
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
                .frame(maxHeight: max(140, proxy.size.height - 12), alignment: .bottom)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func panelTitle(_ target: HomePanel) -> String {
        switch target {
        case .settings: return "设置"
        case .create: return createGroup ? "新建群聊" : "新建 Bot"
        case .filter: return "筛选会话"
        case .inbox: return "收件箱"
        case .detail: return "会话详情"
        }
    }

    @ViewBuilder
    private func panelContent(_ target: HomePanel) -> some View {
        switch target {
        case .settings:
            VStack(spacing: 6) {
                choice("深色外观", checked: dark) { dark.toggle() }
                choice("放大文字", checked: largeText) { largeText.toggle() }
                Divider()
                action("还原示例首页") {
                    conversations = SampleConversation.initial
                    unread = ["asteria", "orpheus"]
                    dark = false
                    largeText = false
                    pinOrder = 3
                    filter = nil
                    clearSearch()
                    panel = nil
                }
            }
        case .create:
            creation
        case .filter:
            VStack(spacing: 0) {
                choice("全部", checked: filter == nil) {
                    filter = nil
                    panel = nil
                }
                Divider()
                ForEach(HomeFilterKind.allCases) { kind in
                    choice(kind.label, checked: filter == kind) {
                        filter = filter == kind ? nil : kind
                        panel = nil
                    }
                }
            }
        case .inbox:
            let waiting = conversations.filter { $0.state == .needsReply || $0.state == .failed }
            VStack(spacing: 0) {
                if waiting.isEmpty {
                    Text("所有事项都处理好了").foregroundStyle(palette.secondary).padding(.vertical, 36)
                }
                ForEach(waiting) { sample in
                    Button { open(sample) } label: {
                        HStack(spacing: 12) {
                            RosterPortrait(faces: sample.faces, side: 42, palette: palette)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(sample.name).bold()
                                Text(sample.preview).font(.subheadline).foregroundStyle(palette.secondary)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity)
        case .detail:
            if let index = conversations.firstIndex(where: { $0.id == currentID }) {
                details(index)
            }
        }
    }

    private func details(_ index: Int) -> some View {
        let sample = conversations[index]
        return VStack(spacing: 12) {
            RosterPortrait(faces: sample.faces, side: 74, palette: palette)
            Text(sample.name).font(.title2).bold()
            Text(sample.preview).foregroundStyle(palette.secondary).multilineTextAlignment(.center)
            if sample.id == "asteria" && sample.state == .needsReply {
                Text("在日历中添加「周六 10:00 看展」。此操作仅用于预览。")
                    .font(.footnote).foregroundStyle(palette.secondary)
                HStack(spacing: 10) {
                    action("拒绝") { resolve(index, "已拒绝日历请求。") }
                    action("允许一次", primary: true) { resolve(index, "周六 10:00 的看展行程已添加。") }
                }
            } else if sample.state == .failed {
                action("重新导入", primary: true) { resolve(index, "文件已导入。") }
            } else if sample.state == .needsReply {
                action("标为已处理", primary: true) { resolve(index, "已处理 · " + sample.preview) }
            }
            if !sample.isMain {
                action(sample.isPinned ? "取消置顶" : "置顶会话") {
                    pinOrder += 1
                    conversations[index].pinnedAt = sample.isPinned ? nil : Date(timeIntervalSince1970: Double(pinOrder))
                    clearSearch()
                    panel = nil
                }
            } else {
                action("返回首页") { panel = nil }
            }
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity)
    }

    private func resolve(_ index: Int, _ summary: String) {
        conversations[index].preview = summary
        conversations[index].state = .idle
        panel = nil
    }

    private var creation: some View {
        let options = SampleConversation.availableFaces
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(spacing: 14) {
            HStack(spacing: 8) {
                choice("Bot", checked: !createGroup) { createGroup = false }
                choice("群聊", checked: createGroup) { createGroup = true }
            }
            if createGroup {
                RosterPortrait(faces: ["psyche", "atlas", "gaia"], side: 62, palette: palette)
                Text("成员为 Psyche、Atlas 和小芽").font(.subheadline).foregroundStyle(palette.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(0..<options.count, id: \.self) { index in
                            Button { newFace = index } label: {
                                HomeVector(name: options[index], side: 42, palette: palette)
                                    .frame(width: 52, height: 52)
                                    .background(Circle().fill(newFace == index ? palette.quiet : Color.clear))
                                    .overlay(Circle().stroke(newFace == index ? palette.accent : Color.clear, lineWidth: 2))
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain).accessibilityLabel(Text(options[index]))
                        }
                    }
                    .padding(3)
                }
            }
            TextField(createGroup ? "群聊名称" : "Bot 名称", text: $newName)
                .padding(.horizontal, 16).frame(height: 50)
                .background(Capsule().fill(palette.quiet))
            action("创建", primary: true) {
                let order = conversations.count + 100
                let members = createGroup ? ["psyche", "atlas", "gaia"] : [options[newFace]]
                let item = SampleConversation("local-\(order)", String(name.prefix(32)), "刚刚",
                                              createGroup ? "群聊已创建。" : "你好，很高兴认识你。",
                                              .idle, order, members: members)
                conversations.insert(item, at: 0)
                clearSearch()
                filter = nil
                panel = nil
            }
            .disabled(name.isEmpty)
            .opacity(name.isEmpty ? 0.5 : 1)
        }
    }

    private func choice(_ title: String, checked: Bool, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 10) {
                Text(title).font(.system(size: 17, weight: .medium))
                Spacer()
                if checked { icon("check", side: 20) }
            }
            .padding(.horizontal, 8)
            .frame(height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(Text(checked ? "已选中" : "未选中"))
    }

    private func action(_ title: String, primary: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(primary ? palette.onAccent : palette.ink)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Capsule().fill(primary ? palette.accent : palette.quiet))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct PanelSurface: ViewModifier {
    let palette: HomePalette
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 32)
        #if os(iOS) && compiler(>=6.2) && !PSYCHE_PORTABLE
        content.modifier(PsycheFloatingGlassSurface(shape: shape, palette: palette, interactive: false))
        #else
        content.background(shape.fill(palette.surface.opacity(0.98)))
            .overlay(shape.stroke(Color.white.opacity(0.28), lineWidth: 1).allowsHitTesting(false))
        #endif
    }
}
