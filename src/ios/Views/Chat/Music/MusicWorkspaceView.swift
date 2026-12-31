import MusicKit
import SwiftUI

struct MusicWorkspaceView: View {
    @ObservedObject var ticket: LibraryReviewTicket
    let section: MusicSection
    let query: String
    var entries = MusicPlaylistFilter()

    var body: some View {
        switch section {
        case .home:
            MusicOverview(ticket: ticket)
        case .settings:
            MusicAccessView(ticket: ticket)
        case .catalog:
            MusicCatalogView(ticket: ticket, query: query)
        case .videos, .stations:
            MusicCatalogView(ticket: ticket, query: query, section: section)
        case .favorites:
            MusicFavoritesView(ticket: ticket, query: query)
        case .albums, .artists, .genres:
            MusicLibraryCategories(ticket: ticket, section: section, query: query)
        case .playlists:
            MusicPlaylistsView(ticket: ticket, query: query, entries: entries)
        case .folders:
            MusicFoldersView(ticket: ticket, query: query)
        case .newPlaylist, .newFolder:
            MusicCreateView(ticket: ticket, isFolder: section == .newFolder, suggestedName: query)
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        case .removeFavorite:
            MusicFavoritesView(ticket: ticket, query: query, mode: section)
        case .playlistAutoAdd, .favoriteAutoAdd:
            MusicAccessView(ticket: ticket, focus: section)
        case .deviceSongs, .keepPlaylists, .rebuildPlaylists, .devicePlaylists, .deviceAlbums:
            LocalMusicReviewView(ticket: ticket, section: section, query: query)
        case .deviceEdit:
            LocalPlaylistBrowser(ticket: ticket, query: query, entries: entries)
        case .deleteFolder, .movePlaylist, .playlistCover:
            LocalMusicFolders(ticket: ticket, section: section, query: query)
        case .pins:
            LocalMusicPins(ticket: ticket, query: query)
        #endif
        default:
            MusicSongBrowser(ticket: ticket, page: section, query: query)
        }
    }
}

private struct MusicOverview: View {
    @ObservedObject var ticket: LibraryReviewTicket
    @StateObject private var state = MusicReviewState()
    @State private var index: MusicCollectionIndex?
    @State private var artistCount: Int?
    @State private var albumCount: Int?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                MusicStatus(state: state)
                if let index {
                    VStack(alignment: .leading, spacing: PsycheSpacing.md) {
                        HStack {
                            Text(AppLocalized("Library")).font(PsycheTypography.titleLarge.bold())
                            Spacer()
                            Button { load() } label: { Image(systemName: "arrow.clockwise").frame(width: 44, height: 44) }
                                .accessibilityLabel(AppLocalized("Refresh")).disabled(state.busy)
                        }
                        HStack(spacing: PsycheSpacing.md) {
                            metric(index.songs.count, MusicSection.songs.title)
                            metric(artistCount, MusicSection.artists.title)
                            metric(albumCount, MusicSection.albums.title)
                        }
                        Text(String(format: AppLocalized("%ld hours of music · %ld plays"), Int(index.totalTime / 3600), index.plays))
                            .foregroundStyle(PsycheColors.textSecondary).font(PsycheTypography.sectionHeader)
                    }.libraryCard()
                } else if !state.busy {
                    LibraryAction(title: AppLocalized("Open music library"), symbol: "music.note") { load() }
                }
                VStack(spacing: 0) {
                    NavigationLink { MusicLibraryImportView(ticket: ticket, lines: "", playlist: "") } label: {
                        MusicNavigationRow(title: AppLocalized("Import songs"), icon: "text.viewfinder",
                                           detail: AppLocalized("Text, screenshots and Apple Music links"))
                    }
                    Divider().padding(.leading, PsycheSpacing.s56)
                    links([.catalog, .favorites, .playlists, .folders])
                }.libraryCard()
                Text(AppLocalized("Browse")).font(PsycheTypography.titleMedium).padding(.leading, PsycheSpacing.xs)
                VStack(spacing: 0) { links([.songs, .artists, .albums, .genres, .downloaded]) }.libraryCard()
                VStack(spacing: 0) { links([.recent, .recentlyPlayed, .mostPlayed, .unplayed]) }.libraryCard()
                Text(AppLocalized("Compare recordings")).font(PsycheTypography.titleMedium).padding(.leading, PsycheSpacing.xs)
                VStack(spacing: 0) { links([.duplicates, .versions]) }.libraryCard()
                VStack(spacing: 0) { links([.reviewInMusic, .settings]) }.libraryCard()
                #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
                Text(AppLocalized("Experimental music controls")).font(PsycheTypography.titleMedium).padding(.leading, PsycheSpacing.xs)
                Text(AppLocalized("These controls use undocumented Apple Music APIs and may be unavailable on your device."))
                    .font(PsycheTypography.sectionHeader).foregroundStyle(PsycheColors.textSecondary).padding(.horizontal, PsycheSpacing.xs)
                VStack(spacing: 0) { links([.deviceEdit, .movePlaylist, .playlistCover, .pins, .removeFavorite]) }.libraryCard()
                VStack(spacing: 0) { links([.deviceSongs, .keepPlaylists, .rebuildPlaylists, .deviceAlbums, .devicePlaylists, .deleteFolder]) }.libraryCard()
                #endif
            }
            .buttonStyle(.plain).padding(PsycheSpacing.lg)
        }
        .musicReviewPage(MusicSection.home.title, state: state, ticket: ticket)
        .onAppear {
            if MusicAuthorization.currentStatus == .authorized && !state.busy { load() }
        }
    }

    private func metric(_ value: Int?, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.glassRim) {
            Text(value?.formatted() ?? "—").font(PsycheTypography.headlineSmall.weight(.semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.65)
            Text(label).font(PsycheTypography.sectionHeader).foregroundStyle(PsycheColors.textSecondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func links(_ sections: [MusicSection]) -> some View {
        ForEach(sections, id: \.self) { page in
            if page != sections.first { Divider().padding(.leading, PsycheSpacing.s56) }
            NavigationLink {
                switch page {
                case .songs, .recent, .recentlyPlayed, .mostPlayed, .unplayed, .duplicates, .versions, .reviewInMusic:
                    MusicSongBrowser(ticket: ticket, page: page, query: "", initial: index)
                default: MusicWorkspaceView(ticket: ticket, section: page, query: "")
                }
            } label: {
                MusicNavigationRow(title: page.title, icon: page.symbol)
            }
        }
    }

    private func load() {
        state.run(ticket) {
            async let albums = try? MusicLibraryService.all(Album.self).count
            async let artists = try? MusicLibraryService.all(Artist.self).count
            let value = try await MusicCollectionIndex.load()
            let counts = await (albums, artists)
            try Task.checkCancellation()
            index = value
            (albumCount, artistCount) = counts
            let summary = ["\(value.songs.count) songs", counts.0.map { "\($0) albums" }, counts.1.map { "\($0) artists" }]
            ticket.musicSummary("Library summary: " + summary.compactMap { $0 }.joined(separator: ", ") + ". No changes.")
        }
    }
}

struct MusicAccessView: View {
    @ObservedObject var ticket: LibraryReviewTicket
    var focus: MusicSection = .settings
    @StateObject private var state = MusicReviewState()
    @State private var subscription: MusicSubscription?
    @Environment(\.scenePhase) private var phase
    #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
    @State private var removalChecks: [MusicSection: Bool] = [:]
    private let removalSections: [MusicSection] = [.deviceSongs, .deviceAlbums, .keepPlaylists, .devicePlaylists]
    @State private var rules: [PSLocalLibraryRule: Int64] = [:]
    @State private var proposal: LocalMusicRuleChange?
    @State private var deviceDetails: String?
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PsycheSpacing.lg) {
                MusicStatus(state: state)
                VStack(spacing: PsycheSpacing.mdPlus) {
                    if let subscription {
                        LabeledContent(AppLocalized("Catalog playback"),
                                       value: subscription.canPlayCatalogContent ? AppLocalized("Available") : AppLocalized("Unavailable"))
                        Divider()
                        LabeledContent(AppLocalized("Sync Library"),
                                       value: subscription.hasCloudLibraryEnabled ? AppLocalized("On") : AppLocalized("Off"))
                        Divider()
                    }
                    Button { refresh() } label: {
                        Label(AppLocalized("Check access"), systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }.disabled(state.busy)
                }.libraryCard()
                #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
                if focus == .settings, !removalChecks.isEmpty {
                    VStack(alignment: .leading, spacing: PsycheSpacing.md) {
                        Text(AppLocalized("Device support")).font(PsycheTypography.titleMedium)
                        ForEach(removalSections, id: \.self) { section in
                            LabeledContent(section.title,
                                value: removalChecks[section] == true ? AppLocalized("Detected") : AppLocalized("Unavailable"))
                        }
                        Text(AppLocalized("This checks for device support only. No music is removed. Some items may still be protected."))
                            .font(PsycheTypography.sectionHeader).foregroundStyle(PsycheColors.textSecondary)
                        if let deviceDetails {
                            DisclosureGroup(AppLocalized("Read-only device details")) {
                                Text(verbatim: deviceDetails)
                                    .font(PsycheTypography.monoMeta)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                                    .padding(.top, PsycheSpacing.sm)
                            }
                        }
                    }.libraryCard()
                }
                #endif
                Text(AppLocalized("Settings → Apps → Music")).font(PsycheTypography.titleMedium).padding(.leading, PsycheSpacing.xs)
                VStack(alignment: .leading, spacing: PsycheSpacing.md) {
                    #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
                    Text(AppLocalized("Experimental controls change Music settings for future actions, including actions outside Psyche."))
                        .font(PsycheTypography.sectionHeader).foregroundStyle(PsycheColors.textSecondary)
                    if focus != .favoriteAutoAdd {
                        playlistExplanation
                        ruleControl(.playlist)
                    }
                    if focus == .settings { Divider() }
                    if focus != .playlistAutoAdd {
                        favoriteExplanation
                        ruleControl(.favorite)
                    }
                    #else
                    playlistExplanation
                    Divider()
                    favoriteExplanation
                    #endif
                }.libraryCard()
            }.padding(PsycheSpacing.lg)
        }
        .musicReviewPage(focus.title, state: state, ticket: ticket)
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        .alert(proposal?.title ?? "", isPresented: Binding(get: { proposal != nil }, set: { if !$0 { proposal = nil } }),
               presenting: proposal) { change in
            Button(change.action, role: .destructive) { apply(change) }
            Button(AppLocalized("Cancel"), role: .cancel) {}
        } message: { change in
            Text(String(format: AppLocalized("Change “%@” from %@ to %@? This changes a system setting and stays in effect until you change it again."),
                        change.title, ruleValue(change.expected), ruleValue(change.desired)))
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            proposal = nil
        }
        #endif
        .onAppear { if MusicAuthorization.currentStatus == .authorized { refresh() } }
        .onChange(of: phase) { value in
            if value == .active && !state.busy {
                if MusicAuthorization.currentStatus == .authorized { refresh() }
                else { resetStatus() }
            }
        }
    }

    @ViewBuilder private var playlistExplanation: some View {
        Text(AppLocalized("Add Playlist Songs")).font(PsycheTypography.titleMedium)
        Text(AppLocalized("When enabled, songs you add to playlists also join your library."))
            .font(PsycheTypography.bodyMedium).foregroundStyle(PsycheColors.textSecondary)
    }

    @ViewBuilder private var favoriteExplanation: some View {
        Text(AppLocalized("Add & Delete Favorite Songs")).font(PsycheTypography.titleMedium)
        Text(AppLocalized("This can add favorites to your library and remove them from favorites when you delete library songs. Options vary by iOS version."))
            .font(PsycheTypography.bodyMedium).foregroundStyle(PsycheColors.textSecondary)
    }

    private func resetStatus() {
        subscription = nil
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        removalChecks.removeAll()
        deviceDetails = nil
        rules.removeAll()
        proposal = nil
        #endif
    }

    #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
    private func ruleValue(_ value: Int64) -> String {
        value == 1 ? AppLocalized("On") : AppLocalized("Off")
    }

    @ViewBuilder private func ruleControl(_ rule: PSLocalLibraryRule) -> some View {
        if let current = rules[rule] {
            HStack {
                Text(ruleValue(current)).font(PsycheTypography.bodyMedium.weight(.medium))
                Spacer()
                if PSLocalCanChangeRule(rule) {
                    let change = LocalMusicRuleChange(rule: rule, expected: current)
                    Button(change.action) { proposal = change }
                        .padding(.horizontal, PsycheSpacing.lg).frame(minHeight: 44)
                        .floatingGlassControl(in: Capsule())
                        .disabled(state.busy || ticket.committing)
                        .accessibilityLabel(change.action + " " + change.title)
                }
            }
        } else if !state.busy {
            Text(AppLocalized("Check the current value in Music settings. Psyche cannot change an unknown value."))
                .font(PsycheTypography.sectionHeader).foregroundStyle(PsycheColors.textSecondary)
        }
    }

    private func apply(_ change: LocalMusicRuleChange) {
        guard phase == .active, !state.busy, rules[change.rule] == change.expected else { return }
        ticket.confirmMusicChange(change.id)
        state.run(ticket, write: true) {
            state.progress = AppLocalized("Checking changes in Music…")
            let verified = try await LocalMusicLibrary.shared.changeRule(change, ticket: ticket)
            rules[change.rule] = PSLocalReadRule(change.rule)?.int64Value
            if verified && rules[change.rule] == change.desired {
                let rule = change.rule == .playlist ? "playlist" : "favorite"
                state.finish(ticket, AppLocalized("Music setting verified on this device."),
                             report: "Verified \(rule) auto-add \(change.desired == 1 ? "on" : "off") on this device after user confirmation.")
            } else {
                state.finish(ticket, MusicProblem.uncertain.localizedDescription,
                             report: "The Music setting change could not be verified.", success: false)
            }
        }
    }
    #endif

    private func refresh() {
        resetStatus()
        state.run(ticket) {
            #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
            let summary: String
            if focus == .settings {
                for rule in [PSLocalLibraryRule.playlist, .favorite] {
                    rules[rule] = PSLocalReadRule(rule)?.int64Value
                }
                for section in removalSections {
                    removalChecks[section] = section.localRemoval.map { PSLocalMusicAvailable($0) } ?? false
                }
                deviceDetails = PSLocalMusicCapabilities()
                let detected = removalSections.filter { removalChecks[$0] == true }.map(\.rawValue)
                summary = "Detected removal methods: \(detected.isEmpty ? "none" : detected.joined(separator: ", ")). Individual items may be protected. Nothing removed."
            } else {
                let rule: PSLocalLibraryRule = focus == .playlistAutoAdd ? .playlist : .favorite
                let current = PSLocalReadRule(rule)?.int64Value
                rules[rule] = current
                let status = current.map { $0 == 1 ? "on" : "off" } ?? "unknown"
                summary = "\(focus.rawValue) on this device: \(status). No changes."
            }
            #else
            let summary = "Library settings reviewed on device. No settings changed."
            #endif
            let value = try await MusicSubscription.current
            try ticket.checkMusicAccess()
            subscription = value
            ticket.musicSummary(summary)
        }
    }
}

private enum MusicLibraryCategory: Identifiable {
    case album(Album), artist(Artist), genre(Genre)

    var id: MusicItemID {
        switch self {
        case .album(let value): return value.id
        case .artist(let value): return value.id
        case .genre(let value): return value.id
        }
    }

    var name: String {
        switch self {
        case .album(let value): return value.title
        case .artist(let value): return value.name
        case .genre(let value): return value.name
        }
    }

    var detail: String {
        if case .album(let album) = self { return album.artistName }
        return ""
    }

    var artwork: Artwork? {
        switch self {
        case .album(let value): return value.artwork
        case .artist(let value): return value.artwork
        case .genre: return nil
        }
    }

    func songs() async throws -> MusicCollectionIndex {
        MusicCollectionIndex(try await MusicLibraryService.all(Song.self) { request in
            switch self {
            case .album(let value): request.filter(matching: \.albums, contains: value)
            case .artist(let value): request.filter(matching: \.artists, contains: value)
            case .genre(let value): request.filter(matching: \.genres, contains: value)
            }
        })
    }

    static func load(_ section: MusicSection) async throws -> [Self] {
        let values: [Self]
        switch section {
        case .albums: values = try await MusicLibraryService.all(Album.self).map(Self.album)
        case .artists: values = try await MusicLibraryService.all(Artist.self).map(Self.artist)
        case .genres: values = try await MusicLibraryService.all(Genre.self).map(Self.genre)
        default: throw MusicProblem.unsupported
        }
        return values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

private struct MusicLibraryCategories: View {
    @ObservedObject var ticket: LibraryReviewTicket
    let section: MusicSection
    @StateObject private var state = MusicReviewState()
    @State private var items = [MusicLibraryCategory]()
    @State private var query: String

    init(ticket: LibraryReviewTicket, section: MusicSection, query: String) {
        self.ticket = ticket
        self.section = section
        _query = State(initialValue: query)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: PsycheSpacing.md) {
                MusicQueryField(query: $query)
                MusicStatus(state: state)
                let search = MusicSearchTerms(query)
                let filtered = items.filter { search.matches($0.name + " " + $0.detail) }
                if !state.busy && filtered.isEmpty {
                    PsycheEmptyState(
                        icon: .search, title: Text(AppLocalized("No matches")),
                        actionTitle: Text(AppLocalized("Refresh")), action: { load() }
                    )
                }
                ForEach(filtered) { item in
                    NavigationLink {
                        MusicSongBrowser(ticket: ticket, page: section, query: "", category: item)
                    } label: {
                        MusicNavigationRow(title: item.name, icon: section.symbol, detail: item.detail, artwork: item.artwork)
                    }.buttonStyle(.plain)
                }
            }.padding(PsycheSpacing.lg)
        }
        .musicReviewPage(section.title, state: state, ticket: ticket)
        .scrollDismissesKeyboard(.interactively)
        .onAppear { if items.isEmpty { load() } }
        .refreshable { load() }
    }

    private func load() {
        state.run(ticket) {
            let values = try await MusicLibraryCategory.load(section)
            try Task.checkCancellation()
            items = values
            let search = MusicSearchTerms(query)
            let count = values.filter { search.matches($0.name + " " + $0.detail) }.count
            ticket.musicSummary("Library \(section.rawValue): \(count) matching items. No changes.")
        }
    }
}

private struct MusicSongBrowser: View {
    @ObservedObject var ticket: LibraryReviewTicket
    let page: MusicSection
    let category: MusicLibraryCategory?
    @StateObject private var state = MusicReviewState()
    @State private var index: MusicCollectionIndex?
    @State private var groups: [MusicSongGroup] = []
    @State private var query: String
    @State private var selected = Set<MusicItemID>()
    @State private var expanded = Set<String>()
    @State private var adding = false
    @State private var catalogSearch: Song?
    @State private var revision = UUID()
    @State private var filtering = false
    @State private var preserveTicketReport = false
    #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
    @State private var removal: MusicSection?
    #endif

    init(ticket: LibraryReviewTicket, page: MusicSection, query: String, initial: MusicCollectionIndex? = nil,
         category: MusicLibraryCategory? = nil) {
        self.ticket = ticket
        self.page = page
        self.category = category
        _query = State(initialValue: query)
        _index = State(initialValue: initial)
    }

    private var selection: [Song] {
        groups.flatMap { $0.songs.filter { selected.contains($0.id) } }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: PsycheSpacing.md) {
                MusicQueryField(query: $query)
                MusicStatus(state: state)
                if page == .duplicates || page == .versions {
                    LibraryNotice(message: AppLocalized("Compare the album, recording and duration. Similar titles may be different performances. Nothing is selected automatically."))
                }
                if page == .reviewInMusic {
                    LibraryNotice(message: AppLocalized("Open a song in Music to review it there. If the song has no link, search for its title and artist in Music. Opening a link never deletes anything."))
                }
                if filtering { ProgressView().frame(maxWidth: .infinity) }
                if !state.busy && !filtering && index != nil {
                    if groups.isEmpty {
                        PsycheEmptyState(icon: .search, title: Text(AppLocalized("No matches")))
                    } else {
                        HStack {
                            Text(String(format: AppLocalized("%ld songs"), groups.reduce(0) { $0 + $1.songs.count }))
                                .font(PsycheTypography.bodyMedium).foregroundStyle(PsycheColors.textSecondary)
                            Spacer()
                            if page != .reviewInMusic {
                                Button(selected.isEmpty ? AppLocalized("Select all") : AppLocalized("Clear selection")) {
                                    selected = selected.isEmpty ? Set(groups.flatMap { $0.songs.map(\.id) }) : []
                                }.font(PsycheTypography.bodyMedium.weight(.medium))
                            }
                        }
                    }
                    ForEach(groups) { group in
                        if !group.title.isEmpty { groupHeader(group) }
                        if group.title.isEmpty || expanded.contains(group.id) {
                            ForEach(group.songs) { song in
                                if page == .reviewInMusic { handoff(song) }
                                else { songRow(song) }
                            }
                        }
                    }
                }
            }.padding(PsycheSpacing.lg)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable {
            guard !state.busy, !ticket.committing else { return }
            preserveTicketReport = false
            load()
        }
        .safeAreaInset(edge: .bottom) {
            if !selected.isEmpty && !filtering {
                #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
                selectionBar
                #else
                LibraryAction(title: String(format: AppLocalized("Add %ld to playlist"), selected.count),
                              symbol: "text.badge.plus", enabled: !state.busy) { adding = true }
                #endif
            }
        }
        .sheet(isPresented: $adding) { MusicPlaylistTargetView(ticket: ticket, songs: selection) }
        .sheet(item: $catalogSearch) { song in
            NavigationStack {
                MusicCatalogView(ticket: ticket, query: song.title + " " + song.artistName)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(AppLocalized("Done")) { catalogSearch = nil }.disabled(ticket.committing)
                        }
                    }
            }.psycheEditorPresentation().interactiveDismissDisabled(ticket.committing)
        }
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        .sheet(isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
               onDismiss: {
                   guard !ticket.committing else { return }
                   preserveTicketReport = true
                   load()
               }) {
            if let removal {
                let selection = self.selection
                NavigationStack {
                    LocalMusicReviewView(ticket: ticket, section: removal, query: "",
                                         candidates: Set(selection.map(LocalMusicCandidate.init)),
                                         requestedCount: selection.count)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(AppLocalized("Close")) { self.removal = nil }.disabled(ticket.committing)
                            }
                        }
                }.psycheEditorPresentation().interactiveDismissDisabled(ticket.committing)
            }
        }
        #endif
        .musicReviewPage(category?.name ?? page.title, state: state, ticket: ticket)
        .onAppear { if index == nil && !state.busy { load() } }
        .onChange(of: query) { _ in
            preserveTicketReport = false
            selected = []
            expanded = []
            revision = UUID()
        }
        .task(id: revision) { await filter() }
    }

    #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
    private var selectionBar: some View {
        HStack(spacing: PsycheSpacing.smPlus) {
            Button { adding = true } label: {
                Label(String(format: AppLocalized("Add to playlist (%ld)"), selected.count), systemImage: "text.badge.plus")
                    .padding(.horizontal, PsycheSpacing.md)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .floatingGlassControl(in: Capsule(), style: .selected)
            }
            Menu {
                Button(MusicSection.deviceSongs.title, role: .destructive) { removal = .deviceSongs }
                Button(MusicSection.keepPlaylists.title) { removal = .keepPlaylists }
                Button(MusicSection.rebuildPlaylists.title, role: .destructive) { removal = .rebuildPlaylists }
            } label: {
                Label(AppLocalized("Remove…"), systemImage: "trash")
                    .foregroundStyle(PsycheColors.destructiveLabel)
                    .padding(.horizontal, 18)
                    .frame(minHeight: 46)
                    .background(PsycheColors.destructiveLabel.opacity(0.1), in: Capsule())
                    .contentShape(Capsule())
            }
        }
        .font(PsycheTypography.labelLarge)
        .buttonStyle(.plain)
        .disabled(state.busy || ticket.committing)
        .padding(.horizontal, PsycheSpacing.lg).padding(.vertical, PsycheSpacing.smPlus)
        .background(PsycheColors.bgCanvas)
    }
    #endif

    private func groupHeader(_ group: MusicSongGroup) -> some View {
        let open = expanded.contains(group.id)
        return Button {
            if open { expanded.remove(group.id) } else { expanded.insert(group.id) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: PsycheSpacing.glassRim) {
                    Text(group.title).font(PsycheTypography.titleMedium).multilineTextAlignment(.leading)
                    if !group.subtitle.isEmpty { Text(group.subtitle).font(PsycheTypography.sectionHeader).foregroundStyle(PsycheColors.textSecondary) }
                }
                Spacer()
                Text(group.songs.count.formatted()).monospacedDigit().foregroundStyle(PsycheColors.textSecondary)
                Image(systemName: open ? "chevron.up" : "chevron.down").font(PsycheTypography.captionBold)
            }.libraryCard()
        }.buttonStyle(.plain)
    }

    private func handoff(_ song: Song) -> some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.smPlus) {
            MusicMatchTitle(song: song)
            if let url = MusicLibraryService.musicLink(song.url) {
                Link(destination: url) { Label(AppLocalized("Open in Music"), systemImage: "arrow.up.right.square") }
                    .frame(minHeight: 44)
            } else {
                Text(song.title + " — " + song.artistName).textSelection(.enabled)
                    .font(PsycheTypography.bodyMedium).foregroundStyle(PsycheColors.textSecondary)
                Button { catalogSearch = song } label: {
                    Label(MusicSection.catalog.title, systemImage: "magnifyingglass").frame(minHeight: 44)
                }
            }
        }.libraryCard()
    }

    private func songRow(_ song: Song) -> some View {
        let isSelected = selected.contains(song.id)
        return HStack(spacing: 0) {
            Button {
                if !selected.insert(song.id).inserted { selected.remove(song.id) }
            } label: {
                HStack(spacing: PsycheSpacing.smPlus) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(PsycheTypography.headlineSmall.weight(.regular))
                        .foregroundStyle(isSelected ? PsycheColors.messageHighlight : PsycheColors.textTertiary)
                        .accessibilityHidden(true)
                    Group {
                        if let artwork = song.artwork {
                            ArtworkImage(artwork, width: 52, height: 52)
                        } else {
                            Image(systemName: "music.note").foregroundStyle(PsycheColors.textSecondary)
                                .frame(width: 52, height: 52).background(PsycheColors.bgRecess)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous))
                    .accessibilityHidden(true)
                    songDetails(song)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            Button {
                state.run(ticket) { try await MusicLibraryService.play([song]) }
            } label: {
                Image(systemName: "play.fill").font(PsycheTypography.bodyMedium)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(AppLocalized("Play")).disabled(state.busy || song.playParameters == nil)
            Menu {
                if song.playParameters != nil {
                    Button { enqueue(song, next: true) } label: {
                        Label(AppLocalized("Play next"), systemImage: "text.insert")
                    }
                    Button { enqueue(song, next: false) } label: {
                        Label(AppLocalized("Play last"), systemImage: "text.append")
                    }
                }
                if let url = MusicLibraryService.musicLink(song.url) {
                    Link(destination: url) { Label(AppLocalized("Open in Music"), systemImage: "arrow.up.right.square") }
                    ShareLink(item: url)
                }
                Button { catalogSearch = song } label: {
                    Label(MusicSection.catalog.title, systemImage: "magnifyingglass")
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(state.busy).accessibilityLabel(AppLocalized("Song options"))
        }.padding(.vertical, PsycheSpacing.xxs)
    }

    private func songDetails(_ song: Song) -> some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.glassRim) {
            Text(song.title).font(PsycheTypography.bodyLarge.weight(.medium))
            Text([song.artistName, song.albumTitle].compactMap { $0 }.joined(separator: " · "))
                .font(PsycheTypography.bodyMedium).foregroundStyle(PsycheColors.textSecondary)
            HStack(spacing: PsycheSpacing.sm) {
                if let value = song.duration, let seconds = Int(exactly: value.rounded()) {
                    Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                }
                if let count = song.playCount { Text(String(format: AppLocalized("%ld plays"), count)) }
                if page == .recent, let date = song.libraryAddedDate { Text(date, style: .date) }
                if page == .recentlyPlayed, let date = song.lastPlayedDate { Text(date, style: .relative) }
            }.font(PsycheTypography.bodySmall).foregroundStyle(PsycheColors.textTertiary).monospacedDigit()
        }.lineLimit(1)
    }

    private func enqueue(_ song: Song, next: Bool) {
        state.run(ticket) {
            try await SystemMusicPlayer.shared.queue.insert(song, position: next ? .afterCurrentEntry : .tail)
            state.message = AppLocalized("Added to the playback queue.")
            ticket.musicSummary("Queued one song for playback. No library changes.")
        }
    }

    private func load() {
        selected = []
        groups = []
        expanded = []
        index = nil
        state.run(ticket) {
            let value: MusicCollectionIndex
            if let category { value = try await category.songs() }
            else { value = try await MusicCollectionIndex.load(downloaded: page == .downloaded) }
            try Task.checkCancellation()
            index = value
            revision = UUID()
        }
    }

    private func filter() async {
        guard let index else { return }
        let current = revision
        filtering = true
        defer { if current == revision { filtering = false } }
        do {
            if !query.isEmpty { try await Task.sleep(nanoseconds: 180_000_000) }
            let value = try await index.results(page, query: query)
            try Task.checkCancellation()
            guard revision == current else { return }
            groups = value
            if page == .duplicates || page == .versions { expanded = Set(value.prefix(4).map(\.id)) }
            guard !preserveTicketReport else { return }
            let total = value.reduce(0) { $0 + $1.songs.count }
            if page == .reviewInMusic {
                ticket.musicSummary("Found \(total) matches for manual review. No deletion performed or verified.")
            } else {
                ticket.musicSummary("On-device \(page.rawValue) review: \(total) songs in \(value.count) groups. No changes.")
            }
        } catch is CancellationError {
        } catch { state.message = error.localizedDescription }
    }
}
