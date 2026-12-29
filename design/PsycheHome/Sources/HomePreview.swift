import SwiftUI
import Foundation

@main
struct PsycheHomeApp: App {
    var body: some Scene {
        WindowGroup { HomePreview() }
    }
}

enum HomePanel: Equatable {
    case settings, create, filter, inbox, detail
}

struct HomePreview: View {
    @State var conversations = SampleConversation.initial
    @State var filter: HomeFilterKind?
    @State var query = ""
    @State var currentID = ""
    @State var panel: HomePanel?
    @State var dark = false
    @State var largeText = false
    @State var createGroup = false
    @State var newName = ""
    @State var newFace = 0
    @State var pinOrder = 3
    @State var unread = ["asteria", "orpheus"]
    @FocusState var fieldFocused: Bool

    var palette: HomePalette { HomePalette(dark: dark) }
    var fonts: HomeSampleFont { HomeSampleFont(large: largeText) }
    var isSearchExpanded: Bool { fieldFocused || !query.isEmpty }
    var search: String? { SearchKeywords.terms(query).isEmpty ? nil : query }

    var roster: HomeRoster {
        HomeRoster(bots: conversations.filter { !$0.isRoom },
                   rooms: conversations.filter { $0.isRoom },
                   snapshot: HomeStatusSnapshot(), filter: filter,
                   search: search, timestamp: { $0.updatedAt })
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            palette.canvas.ignoresSafeArea()
            VStack(spacing: 0) {
                appToolbar
                timeline
                appDock.padding(.vertical, 8)
            }
            .frame(maxWidth: 680)
            .accessibilityHidden(panel != nil)
            if let panel {
                floatingPanel(panel)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(palette.ink)
        .preferredColorScheme(dark ? .dark : .light)
    }

    private var timeline: some View {
        let list = roster
        return ScrollView {
            VStack(spacing: 0) {
                if !list.stars.isEmpty {
                    starStrip(list.stars)
                        .padding(.bottom, list.rows.isEmpty ? 0 : 8)
                }
                if list.rows.isEmpty {
                    emptyResults
                }
                ForEach(list.rows) { item in
                    let sample = item.sample
                    HomeFlatRow(title: sample.name, subtitle: sample.preview, timestamp: sample.time,
                                highlightQuery: search, palette: palette, fontSettings: fonts) {
                        portrait(sample, side: HomeDockMetrics.rowAvatarSize)
                    } action: {
                        open(sample)
                    }
                    .overlay(alignment: .bottom) {
                        if item.id != list.rows.last?.id {
                            HomeRowSeparator(palette: palette)
                        }
                    }
                }
            }
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func starStrip(_ items: [HomeChatItem]) -> some View {
        ZStack(alignment: .top) {
            HomeTempleDrawing(palette: palette)
            HomeStarGeometry { width, capacity in
                if items.count <= capacity {
                    tiles(items, width: width)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        tiles(items, width: width).padding(.horizontal, 12)
                    }
                }
            }
            .padding(.top, HomeTempleGeometry.headroom)
        }
        .frame(height: HomeTempleGeometry.headroom + HomeDockMetrics.starAvatarSize + fonts.scaledApp(22) + 22)
        .clipped()
    }

    private func tiles(_ items: [HomeChatItem], width: CGFloat) -> some View {
        HStack(alignment: .top, spacing: HomeDockMetrics.starTileSpacing) {
            ForEach(items) { item in
                let sample = item.sample
                HomeStarTile(title: sample.name, width: width, action: { open(sample) },
                             palette: palette, fontSettings: fonts) {
                    portrait(sample, side: HomeDockMetrics.starAvatarSize)
                }
            }
        }
    }

    private func portrait(_ sample: SampleConversation, side: CGFloat) -> some View {
        RosterPortrait(faces: sample.faces, side: side, palette: palette)
            .overlay(alignment: .topLeading) {
                if unread.contains(sample.id) {
                    Circle().fill(Color.blue)
                        .frame(width: side * 0.17, height: side * 0.17)
                        .padding(2.5).background(Circle().fill(palette.canvas))
                        .offset(x: side * 0.04, y: side * 0.04)
                        .accessibilityLabel("未读")
                }
            }
            .overlay(alignment: .topTrailing) {
                if sample.state == .scheduled {
                    Circle().fill(palette.ready)
                        .frame(width: 9, height: 9)
                        .padding(1.5).background(Circle().fill(palette.canvas))
                        .accessibilityLabel("已安排")
                }
            }
    }

    private var emptyResults: some View {
        VStack(spacing: 14) {
            Text(search == nil ? "暂时没有符合条件的会话" : "没有找到相关会话")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(palette.secondary)
            Button(search == nil ? "显示全部" : "清空搜索") {
                if search == nil { filter = nil } else { clearSearch() }
            }
            .foregroundStyle(palette.highlight)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 68)
    }

    func show(_ target: HomePanel) {
        fieldFocused = false
        panel = target
    }

    func open(_ sample: SampleConversation) {
        currentID = sample.id
        unread.removeAll { $0 == sample.id }
        show(.detail)
    }

    func clearSearch() {
        query = ""
        fieldFocused = false
    }

    var homeProfileButton: some View {
        control("settings", label: "设置", side: HomeDockMetrics.topBarControlSize) { show(.settings) }
    }

    var homeNewBotButton: some View {
        control("plus", label: "新建", side: HomeDockMetrics.topBarControlSize) {
            newName = ""
            newFace = 0
            createGroup = false
            show(.create)
        }
    }

    var inboxButton: some View {
        control("inbox", label: "收件箱", side: HomeDockMetrics.pillHeight) { show(.inbox) }
    }

    var filterButton: some View {
        Button { show(.filter) } label: {
            HomeFilterGlyph()
                .stroke(style: StrokeStyle(lineWidth: 1.87, lineCap: .round))
                .frame(width: 22, height: 22)
                .foregroundStyle(filter == nil ? palette.ink : palette.highlight)
                .frame(width: HomeDockMetrics.pillHeight, height: HomeDockMetrics.pillHeight)
                .overlay(alignment: .topTrailing) {
                    if filter != nil {
                        Circle().fill(palette.accent).frame(width: 6, height: 6).padding(13)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(DockSurface(palette: palette))
        .accessibilityLabel("筛选")
        .accessibilityValue(Text(filter?.label ?? "全部"))
    }

    var searchCapsule: some View {
        HStack(spacing: 8) {
            Button { fieldFocused = true } label: {
                icon("search").frame(height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("搜索会话")
            TextField("搜索", text: $query)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(palette.ink)
                .focused($fieldFocused)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit { fieldFocused = false }
            if isSearchExpanded {
                Button(action: clearSearch) {
                    icon("x").frame(width: 48, height: 52).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("清空搜索")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, isSearchExpanded ? 2 : 14)
        .frame(maxWidth: .infinity)
        .frame(height: HomeDockMetrics.pillHeight)
        .modifier(DockSurface(palette: palette))
    }

    func icon(_ name: String, side: CGFloat = 22) -> some View {
        HomeVector(name: name, side: side, palette: palette, isIcon: true)
    }

    func control(_ name: String, label: String, side: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            icon(name).frame(width: side, height: side).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(DockSurface(palette: palette))
        .accessibilityLabel(Text(label))
    }
}

// Cloud can render the same controls without the iOS glass compositor.
struct DockSurface: ViewModifier {
    let palette: HomePalette
    func body(content: Content) -> some View {
        #if os(iOS) && compiler(>=6.2) && !PSYCHE_PORTABLE
        content.modifier(PsycheFloatingGlassSurface(shape: Capsule(), palette: palette))
        #else
        content
            .background(
                Capsule().fill(palette.surface.opacity(0.95))
                    .shadow(color: Color.black.opacity(palette.dark ? 0.32 : 0.105), radius: 11, x: 0, y: 3)
            )
            .overlay(Capsule().stroke(palette.ink.opacity(0.075), lineWidth: 0.7).allowsHitTesting(false))
        #endif
    }
}

#if DEBUG && os(iOS)
// The same entry point is also available in Xcode's preview canvas.
struct PsycheHomeCanvas: PreviewProvider {
    static var previews: some View {
        Group {
            HomePreview().previewDisplayName("浅色首页")
            HomePreview(dark: true).previewDisplayName("深色首页")
            HomePreview(query: "小芽").previewDisplayName("搜索结果")
            HomePreview(largeText: true).previewDisplayName("放大文字")
        }
    }
}
#endif
