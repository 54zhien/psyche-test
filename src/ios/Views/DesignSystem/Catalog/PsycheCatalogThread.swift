#if DEBUG || PSYCHE_CATALOG
import SwiftUI

struct CatalogThread: View {
    let room: CatalogRoom
    @EnvironmentObject private var session: CatalogSession
    @Environment(\.psycheReduceMotion) private var reduceMotion
    @State private var sheet: Sheet?
    @State private var models = false
    @State private var routeOpen = false
    @State private var followsLatest = true
    @State private var viewport: CGFloat = 0
    @Namespace private var scrollSpace

    enum Sheet: String, Identifiable {
        case bot, attachment, file, room
        var id: Self { self }
    }

    private var data: CatalogExamples { session.data }
    private var running: Bool { data.responding.contains(room) }
    private var history: [CatalogMessage] { data.history[room] ?? [] }
    private var draft: Binding<String> {
        Binding(get: { data.drafts[room, default: ""] }, set: { session.data.drafts[room] = $0 })
    }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    transcript
                    if running {
                        HStack(spacing: PsycheSpacing.md) {
                            PsychePortrait(shape: data.face(room), size: BotBubbleMetrics.avatarSize,
                                           activity: .thinking, animated: true).accessibilityHidden(true)
                            PsycheShimmeringText("正在准备演示回复…")
                        }
                        .padding(.top, PsycheSpacing.lg)
                    }
                    Color.clear.frame(height: PsycheSpacing.md).id("latest")
                        .onGeometryChange(for: Bool.self) { proxy in
                            viewport <= 0 || proxy.frame(in: .named(scrollSpace)).maxY <= viewport + PsycheControlHeight.standard
                        } action: { nearBottom in
                            followsLatest = nearBottom
                        }
                }
                .padding(.horizontal, BotBubbleMetrics.rowMargin)
                .frame(maxWidth: PsycheComponentMetrics.pageWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .coordinateSpace(name: scrollSpace)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if followsLatest, viewport > 0, height < viewport { reader.scrollTo("latest", anchor: .bottom) }
                viewport = height
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: history.last?.id) { _ in
                if followsLatest || history.last?.outgoing == true { scrollToLatest(reader) }
            }
            .overlay(alignment: .bottomTrailing) {
                if !followsLatest {
                    PsycheIconButton(icon: .arrowDown, label: Text("返回最新消息")) {
                        scrollToLatest(reader)
                    }.padding(PsycheSpacing.md)
                }
            }
        }
        .background(PsycheColors.bgCanvas.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { inputBar }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .principal) { titleButton.disabled(models) }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button("选择模型") { models = true }
                    Button(data.pinOrder.contains(room) ? "取消置顶" : "置顶此对话") { session.pin(room) }
                    if room == .walk { Button("Bot 设置") { sheet = .bot } }
                    else { Button("会话资料") { sheet = .room } }
                } label: {
                    PsycheIconView(.ellipsis, size: PsycheIconMetrics.action).frame(minWidth: 44, minHeight: 44)
                }
                .disabled(models).accessibilityLabel("更多操作")
            }
        }
        .psycheFloatingPanel(isPresented: $models, title: Text("选择模型")) {
            CatalogModelBrowser(choice: $session.data.model)
        }
        .sheet(item: $sheet) { item in panel(item) }
        .onAppear { session.data.unread[room] = 0 }
    }

    private func scrollToLatest(_ reader: ScrollViewProxy) {
        withAnimation(PsycheMotion.resolved(PsycheMotion.layout, reduceMotion: reduceMotion)) {
            reader.scrollTo("latest", anchor: .bottom)
        }
    }

    private var titleButton: some View {
        Button { sheet = room == .walk ? .bot : .room } label: {
            HStack(spacing: PsycheSpacing.sm) {
                CatalogRoomPortrait(room: room, profile: data.profile, size: 32).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: data.name(room)).font(PsycheTypography.titleSmall)
                    Text(verbatim: data.model.model.rawValue).font(PsycheTypography.labelSmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                }.lineLimit(1)
            }.frame(minHeight: PsycheControlHeight.standard)
        }
        .accessibilityLabel(Text(verbatim: data.name(room)))
        .accessibilityValue(Text(verbatim: data.model.model.rawValue))
        .accessibilityHint(room == .walk ? Text("打开 Bot 设置") : Text("打开会话资料"))
    }

    @ViewBuilder private var transcript: some View {
        let opening = room == .walk ? 3 : 1
        CatalogTranscript(messages: Array(history.prefix(opening)), sender: data.name(room), face: data.face(room))
        switch room {
        case .walk:
            VStack(alignment: .leading, spacing: PsycheSpacing.md) {
                CatalogRouteCard(expanded: $routeOpen)
                CatalogSharedApproval(entry: .thread)
            }.padding(.top, PsycheSpacing.md)
        case .meetup:
            CatalogMeeting().padding(.top, PsycheSpacing.lg)
        case .files:
            CatalogImport().padding(.top, PsycheSpacing.lg)
        default:
            EmptyView()
        }
        if history.count > opening {
            CatalogTranscript(messages: Array(history.dropFirst(opening)), sender: data.name(room), face: data.face(room))
        }
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            if data.attachments.contains(room) {
                PsycheFileRow(name: "湘江路线.txt", detail: Text("本地演示附件"),
                              open: { sheet = .file }, remove: { session.data.attachments.remove(room) })
                    .padding(.horizontal, PsycheSpacing.md)
            }
            PsycheComposer(draft: draft, prompt: Text("输入演示消息"), hasAttachment: data.attachments.contains(room),
                           add: { sheet = .attachment },
                           stop: running ? { session.stop(in: room) } : nil,
                           send: { session.send(in: room) })
        }
        .frame(maxWidth: PsycheComponentMetrics.pageWidth, alignment: .leading)
        .padding(.horizontal, PsycheSpacing.md).padding(.vertical, PsycheSpacing.sm)
        .background {
            LinearGradient(colors: [PsycheColors.bgCanvas.opacity(0), PsycheColors.bgCanvas],
                           startPoint: .top, endPoint: .center).ignoresSafeArea(edges: .bottom)
        }
    }

    @ViewBuilder private func panel(_ item: Sheet) -> some View {
        switch item {
        case .bot:
            NavigationStack {
                CatalogPreferences()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("关闭") { sheet = nil } }
                    }
            }.psycheEditorPresentation()
        case .attachment:
            PsycheFittedSheet(title: "添加附件") {
                Button {
                    session.data.attachments.insert(room)
                    sheet = nil
                } label: {
                    PsycheListRow(title: Text("湘江路线.txt"),
                                  detail: data.attachments.contains(room) ? Text("已添加") : Text("本地示例 · 3 个停留点"),
                                  icon: .doc)
                }
                .buttonStyle(PsychePressableButtonStyle()).disabled(data.attachments.contains(room))
                CatalogFootnote("不需要访问照片或设备上的文件。")
            }
        case .file:
            PsycheFittedSheet(title: "湘江路线.txt") {
                PsycheCodeBlock(text: "18:00  杜甫江阁\n18:25  湘江步道\n18:50  橘子洲大桥", wraps: true)
            }
        case .room:
            PsycheFittedSheet(title: "会话资料") {
                HStack(spacing: PsycheSpacing.lg) {
                    CatalogRoomPortrait(room: room, profile: data.profile, size: 56)
                    Text(verbatim: data.name(room)).font(PsycheTypography.titleLarge)
                }
                PsycheActionButton(data.pinOrder.contains(room) ? Text("取消置顶") : Text("置顶此对话"),
                                   icon: .pin, emphasis: .secondary) { session.pin(room) }
            }
        }
    }
}

private struct CatalogRouteCard: View {
    @Binding var expanded: Bool
    var body: some View {
        PsycheToolCard(title: Text("湘江落日漫步"), summary: Text("3 个停留点 · 约 3 公里 · 1 小时"),
                       expanded: $expanded, icon: .map) {
            stop("18:00", "杜甫江阁", "从江阁南侧出发，沿河堤往北。")
            stop("18:25", "湘江步道", "到亲水平台停一会儿，等江面变成金色。")
            stop("18:50", "橘子洲大桥", "在桥下收尾，沿坡道回到街边。")
        }
    }

    private func stop(_ time: String, _ place: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: PsycheSpacing.md) {
            Text(verbatim: time).font(PsycheTypography.code).foregroundStyle(PsycheColors.messageHighlight)
            VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                Text(verbatim: place).font(PsycheTypography.titleSmall)
                CatalogFootnote(detail)
            }
        }
        .padding(.vertical, PsycheSpacing.xs)
        .accessibilityElement(children: .combine)
    }
}
#endif
