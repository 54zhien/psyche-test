#if DEBUG || PSYCHE_CATALOG
import SwiftUI

struct CatalogHome: View {
    @EnvironmentObject private var session: CatalogSession
    @Environment(\.dynamicTypeSize) private var type
    @StateObject private var controls = HomeListControls()
    @State private var focused = false
    @State private var composing = false

    private var key: String { controls.query }
    private var showPins: Bool { key.isEmpty && !session.data.pinOrder.isEmpty }
    private var rooms: [CatalogRoom] {
        let data = session.data
        return CatalogRoom.allCases.filter { room in
            if !key.isEmpty {
                return (data.name(room) + " " + data.summary(room)).localizedCaseInsensitiveContains(key)
            }
            guard !data.pinOrder.contains(room) else { return false }
            let status = data.status(room)
            switch controls.filter {
            case nil: return true
            case .needsReply: return status == .awaitingApproval || status == .awaitingReply
            case .working: return status == .working
            case .failed: return status == .failed
            case .scheduled: return status == .scheduled
            case .idle: return status == .idle
            }
        }.sorted {
            (data.history[$0]?.last?.date ?? .distantPast) > (data.history[$1]?.last?.date ?? .distantPast)
        }
    }

    var body: some View {
        let visible = rooms
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 1).id("start")
                    if showPins { pins }
                    if let filter = controls.filter, key.isEmpty {
                        PsycheFilterChip(title: Text(filter.title), count: visible.count, selected: true) {
                            controls.filter = nil
                        }
                        .accessibilityHint("清除筛选")
                        .padding(.horizontal, HomeDockMetrics.rowInset)
                    }
                    if visible.isEmpty && (!showPins || controls.filter != nil) {
                        PsycheEmptyState(icon: key.isEmpty ? .checkCircle : .search,
                                         title: key.isEmpty ? Text("这组暂时没有会话") : Text("没找到匹配的会话"),
                                         actionTitle: Text("查看全部会话"), action: { controls.searchText = ""; controls.filter = nil })
                            .padding(.top, PsycheSpacing.xxxl)
                    } else {
                        ForEach(visible) { room in
                            if room != visible.first { HomeRowSeparator() }
                            row(room)
                        }
                    }
                }
                .padding(.bottom, PsycheSpacing.lg)
                .frame(maxWidth: PsycheComponentMetrics.pageWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: controls.filter) { _ in reader.scrollTo("start", anchor: .top) }
            .onChange(of: controls.searchText) { _ in reader.scrollTo("start", anchor: .top) }
        }
        .modifier(HomeTempleScene(visible: showPins, topInset: 0))
        .background(PsycheColors.bgCanvas.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { dock }
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                NavigationLink(value: CatalogItem.preferences) {
                    PsycheIconView(.settings, size: PsycheIconMetrics.action)
                        .frame(minWidth: 44, minHeight: 44)
                }.accessibilityLabel("Bot 设置")
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { composing = true } label: {
                    PsycheIconView(.plus, size: PsycheIconMetrics.action).frame(minWidth: 44, minHeight: 44)
                }.accessibilityLabel("发起消息")
            }
        }
        .navigationDestination(for: CatalogRoom.self) { room in CatalogThread(room: room) }
        .sheet(isPresented: $composing) {
            NavigationStack {
                CatalogPage {
                    ForEach(CatalogRoom.allCases) { room in
                        NavigationLink {
                            CatalogThread(room: room)
                        } label: {
                            HStack(spacing: PsycheSpacing.md) {
                                avatar(room, size: HomeDockMetrics.rowAvatarSize)
                                PsycheListRow(title: Text(verbatim: session.data.name(room)), disclosure: true)
                            }
                        }
                        .buttonStyle(PsychePressableButtonStyle())
                    }
                }
                .navigationTitle("发起消息").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { composing = false } } }
            }.psycheEditorPresentation()
        }
    }

    private var pins: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: HomeDockMetrics.starTileSpacing) {
                ForEach(session.data.pinOrder) { room in
                    NavigationLink(value: room) {
                        PsychePinnedConversation(name: Text(verbatim: session.data.name(room)), unread: count(room)) {
                            avatar(room, size: HomeDockMetrics.starAvatarSize)
                        }
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                    .contextMenu { menu(room) }
                }
            }
            .padding(.horizontal, HomeDockMetrics.rowInset)
            .padding(.vertical, PsycheSpacing.md)
        }
        .padding(.top, HomeTempleScene.headroom)
        .padding(.bottom, PsycheSpacing.sm)
        .anchorPreference(key: HomeTempleStarBounds.self, value: .bounds) { $0 }
    }

    private func count(_ room: CatalogRoom) -> Int {
        session.data.notifications ? session.data.unread[room, default: 0] : 0
    }

    private func avatar(_ room: CatalogRoom, size: CGFloat) -> some View {
        CatalogRoomPortrait(room: room, profile: session.data.profile, size: size,
                            moving: session.data.responding.contains(room))
    }

    private func row(_ room: CatalogRoom) -> some View {
        let data = session.data
        return NavigationLink(value: room) {
            PsycheConversationRow(title: Text(verbatim: data.name(room)), summary: Text(verbatim: data.summary(room)),
                                  date: data.history[room]?.last?.date, status: data.status(room), unread: count(room)) {
                avatar(room, size: HomeDockMetrics.rowAvatarSize)
            }
            .padding(.horizontal, HomeDockMetrics.rowInset)
            .padding(.vertical, data.compactList ? 0 : PsycheSpacing.xs)
        }
        .buttonStyle(PsychePressableButtonStyle())
        .contextMenu { menu(room) }
    }

    @ViewBuilder private func menu(_ room: CatalogRoom) -> some View {
        Button(session.data.pinOrder.contains(room) ? "取消置顶" : "置顶") { session.pin(room) }
        let unread = session.data.unread[room, default: 0] > 0
        Button(unread ? "标为已读" : "标为未读") { session.data.unread[room] = unread ? 0 : 1 }
    }

    private var dock: some View {
        let stacked = type.isAccessibilitySize
        let expanded = focused || !controls.searchText.isEmpty
        return VStack(spacing: PsycheSpacing.xs) {
            if stacked { search }
            HStack(spacing: PsycheSpacing.sm) {
                if !expanded { HomeFilterButton(controls: controls).fixedSize() }
                if !stacked { search } else { Spacer() }
                if !expanded {
                    NavigationLink(value: CatalogItem.inbox) {
                        PsycheIconView(systemName: "tray", size: PsycheIconMetrics.action)
                            .frame(width: HomeDockMetrics.pillHeight, height: HomeDockMetrics.pillHeight)
                            .modifier(PsycheActionSurface(shape: Circle(), emphasis: .glass))
                            .overlay(alignment: .topTrailing) {
                                PsycheUnreadCount(count: session.pendingCount).accessibilityHidden(true)
                            }
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                    .accessibilityLabel("收件箱").accessibilityValue(Text("\(session.pendingCount) 件待处理"))
                }
            }
        }
        .padding(.horizontal, HomeDockMetrics.toolbarInset)
        .padding(.vertical, PsycheSpacing.sm)
        .frame(maxWidth: PsycheComponentMetrics.pageWidth)
        .background {
            LinearGradient(colors: [PsycheColors.bgCanvas.opacity(0), PsycheColors.bgCanvas],
                           startPoint: .top, endPoint: .bottom).ignoresSafeArea(edges: .bottom)
        }
    }

    private var search: some View {
        PsycheSearchField(query: $controls.searchText, prompt: Text("搜索对话"), floating: true,
                          onFocusChange: { focused = $0 })
    }
}
#endif
