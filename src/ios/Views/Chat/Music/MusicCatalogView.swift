import MusicKit
import SwiftUI

struct MusicCatalogView: View {
    @ObservedObject var ticket: LibraryReviewTicket
    @State private var query: String
    @State private var section = MusicSection.songs
    @State private var results: [MusicCatalogItem] = []
    @State private var lastQuery = ""
    @State private var offset = 0
    @State private var more = false
    @State private var detail: MusicCatalogItem?
    @StateObject private var state = MusicReviewState()

    init(ticket: LibraryReviewTicket, query: String, section: MusicSection = .songs) {
        self.ticket = ticket
        _query = State(initialValue: query)
        _section = State(initialValue: section)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                MusicQueryField(query: $query) { search() }
                Picker(AppLocalized("Search"), selection: $section) {
                    ForEach([MusicSection.songs, .albums, .artists, .playlists, .videos, .stations], id: \.self) { item in
                        Text(item.title).tag(item)
                    }
                }.pickerStyle(.menu)
                MusicStatus(state: state)
                if lastQuery != query || lastQuery.isEmpty {
                    Text(AppLocalized("Your search is sent to Apple Music.")).font(.footnote).foregroundStyle(.secondary)
                    LibraryAction(title: AppLocalized("Search"), symbol: "magnifyingglass",
                                  enabled: !state.busy && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) { search() }
                } else if !state.busy && results.isEmpty {
                    Text(AppLocalized("No matches")).foregroundStyle(.secondary)
                }
                ForEach(results) { item in
                    Button { detail = item } label: {
                        MusicNavigationRow(title: item.title, icon: section.symbol, detail: item.detail, artwork: item.artwork)
                    }.buttonStyle(.plain)
                }
                if more && lastQuery == query && !state.busy {
                    Button(AppLocalized("Load more")) { search(continuing: true) }.frame(maxWidth: .infinity, minHeight: 44)
                }
            }.padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: section) { _ in
            let submitted = lastQuery == query && !lastQuery.isEmpty
            state.stop()
            results = []
            lastQuery = ""
            if submitted { search() }
        }
        .onChange(of: query) { _ in
            state.stop()
            state.message = nil
            results = []
            lastQuery = ""
        }
        .sheet(item: $detail) { MusicCatalogDetail(ticket: ticket, item: $0) }
        .musicReviewPage(section == .songs ? MusicSection.catalog.title : section.title, state: state, ticket: ticket)
    }

    private func search(continuing: Bool = false) {
        let start = continuing ? offset : 0
        let text = query
        let category = section
        state.run(ticket) {
            let page = try await MusicCatalogItem.search(text, section: category, offset: start)
            try Task.checkCancellation()
            if !continuing { results = [] }
            var seen = Set(results.map(\.id))
            let items = page.filter { seen.insert($0.id).inserted }
            results.append(contentsOf: items)
            lastQuery = text
            more = !items.isEmpty && page.count >= 25
            offset = start + page.count
            ticket.musicSummary("Apple Music returned \(results.count) catalog items for review.")
        }
    }
}

struct MusicFavoritesView: View {
    private struct FavoriteSelection: Identifiable {
        let node: MusicCloudLibrary.Node
        let item: MusicCatalogItem
        var id: String { node.type + "/" + node.id }
    }

    @ObservedObject var ticket: LibraryReviewTicket
    let mode: MusicSection
    @StateObject private var state = MusicReviewState()
    @State private var section = MusicSection.songs
    @State private var query: String
    @State private var results: [MusicCloudLibrary.Node] = []
    @State private var missing = 0
    @State private var detail: FavoriteSelection?

    init(ticket: LibraryReviewTicket, query: String, mode: MusicSection = .favorites) {
        self.ticket = ticket
        self.mode = mode
        _query = State(initialValue: query)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                MusicQueryField(query: $query)
                Picker(MusicSection.favorites.title, selection: $section) {
                    ForEach([MusicSection.songs, .albums, .artists, .playlists, .videos], id: \.self) { item in
                        Text(item.title).tag(item)
                    }
                }.pickerStyle(.menu)
                MusicStatus(state: state)
                Text(AppLocalized("Only favorites in your synced library are shown."))
                    .font(.footnote).foregroundStyle(.secondary)
                #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
                Text(AppLocalized("Select an item to review it. Removing a favorite is experimental and requires confirmation."))
                    .font(.footnote).foregroundStyle(.secondary)
                #else
                Text(AppLocalized("To remove a favorite, open it in Music and tap the star. Clearing a rating is a separate action."))
                    .font(.footnote).foregroundStyle(.secondary)
                #endif
                if missing > 0 {
                    LibraryNotice(message: String(format: AppLocalized("Favorite status unavailable for %ld items."), missing))
                }
                let search = MusicSearchTerms(query)
                let rows = results.filter { search.matches($0.name + " " + $0.detail) }
                if rows.isEmpty && !state.busy {
                    if missing == 0 && state.message == nil {
                        Text(AppLocalized("No matches")).foregroundStyle(.secondary)
                    }
                    Button(AppLocalized("Refresh")) { load() }
                }
                NavigationLink {
                    MusicCatalogView(ticket: ticket, query: query, section: section)
                } label: {
                    Label(MusicSection.catalog.title, systemImage: MusicSection.catalog.symbol)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }.disabled(state.busy)
                ForEach(rows) { node in
                    Button {
                        state.run(ticket, cloud: true) {
                            let item = (try? await MusicCatalogItem.catalogMatch(for: node)) ?? .libraryFavorite(node)
                            try ticket.checkMusicAccess()
                            detail = FavoriteSelection(node: node, item: item)
                        }
                    } label: {
                        MusicNavigationRow(title: node.name, icon: section.symbol, detail: node.detail)
                    }.buttonStyle(.plain).disabled(state.busy)
                }
            }.padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .sheet(item: $detail, onDismiss: load) {
            MusicCatalogDetail(ticket: ticket, item: $0.item, libraryItem: $0.node)
        }
        .musicReviewPage(mode.title, state: state, ticket: ticket)
        .onChange(of: section) { _ in load() }
        .onAppear { load() }
        .refreshable { load() }
    }

    private func load() {
        let category = section
        results = []
        missing = 0
        state.run(ticket, cloud: true) {
            let page = try await MusicCloudLibrary.favorites(category)
            try Task.checkCancellation()
            guard category == section else { return }
            results = page.items
            missing = page.unknown
            let search = MusicSearchTerms(query)
            let count = page.items.filter { search.matches($0.name + " " + $0.detail) }.count
            ticket.musicSummary("Synced library favorites in \(category.rawValue): \(count) matches, \(missing) unknown. No changes.")
        }
    }
}

private struct MusicCatalogDetail: View {
    enum Action: Identifiable {
        case add, favorite, like, dislike, clear
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        case unfavorite
        #endif
        var id: Self { self }
        var destructive: Bool {
            #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
            if self == .unfavorite { return true }
            #endif
            return self == .clear
        }
        var title: String {
            switch self {
            case .add: return AppLocalized("Add to library")
            case .favorite: return AppLocalized("Add to favorites")
            #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
            case .unfavorite: return AppLocalized("Remove from favorites")
            #endif
            case .like: return AppLocalized("Like")
            case .dislike: return AppLocalized("Suggest less")
            case .clear: return AppLocalized("Clear rating")
            }
        }
    }

    @ObservedObject var ticket: LibraryReviewTicket
    let item: MusicCatalogItem
    var libraryItem: MusicCloudLibrary.Node?
    @Environment(\.dismiss) private var dismiss
    @StateObject private var state = MusicReviewState()
    @State private var action: Action?
    @State private var playlist = false
    @State private var libraryAdditions: [Song] = []
    @State private var readingFavorite = true
    @State private var favorite: MusicCloudLibrary.FavoriteStatus?
    @State private var rating: Int?
    @State private var confirmation = UUID()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let artwork = item.artwork {
                        ArtworkImage(artwork, width: 138, height: 138)
                            .clipShape(RoundedRectangle(cornerRadius: PsycheRadius.card, style: .continuous))
                    }
                    VStack(spacing: 5) {
                        Text(item.title).font(.title3.weight(.semibold))
                        Text(item.detail).font(.subheadline).foregroundStyle(.secondary)
                    }.multilineTextAlignment(.center)
                    MusicStatus(state: state)
                    if state.complete, let url = item.musicLink {
                        Link(destination: url) { Label(AppLocalized("Open in Music"), systemImage: "arrow.up.right.square") }
                    }
                    if !state.complete {
                        VStack(alignment: .leading, spacing: 2) {
                            if let url = item.musicLink {
                                Link(destination: url) {
                                    Label(AppLocalized("Open in Music"), systemImage: "arrow.up.right.square")
                                        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                                }
                            }
                            if item.canAddToLibrary && libraryItem == nil && favorite?.target.isLibrary != true {
                                row(.add, "plus.circle")
                            }
                            if readingFavorite {
                                ProgressView(AppLocalized("Checking Apple Music…"))
                                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                            } else if favorite?.active == true {
                                Label(AppLocalized("In favorites"), systemImage: "star.fill")
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                                #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
                                row(.unfavorite, "star.slash")
                                #else
                                Text(AppLocalized("To remove a favorite, open it in Music and tap the star. Clearing a rating is a separate action."))
                                    .font(.footnote).foregroundStyle(.secondary).padding(.bottom, 8)
                                #endif
                            } else if libraryItem == nil && favorite != nil {
                                row(.favorite, "star")
                            } else if favorite?.active == false {
                                Text(AppLocalized("This item is no longer in favorites."))
                                    .font(.footnote).foregroundStyle(.secondary)
                            } else {
                                Text(AppLocalized("Favorite status could not be confirmed. Check Music before making changes."))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            if case .song(let song) = item {
                                Button {
                                    state.run(ticket, cloud: true) {
                                        let index = try await MusicImportIndex.read()
                                        try ticket.checkMusicAccess()
                                        libraryAdditions = index.contains(song) ? [] : [song]
                                        playlist = true
                                    }
                                } label: {
                                    Label(AppLocalized("Add to playlist"), systemImage: "text.badge.plus")
                                        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                                }
                                if song.playParameters != nil {
                                    Button {
                                        state.run(ticket) { try await MusicLibraryService.play([song]) }
                                    } label: {
                                        Label(AppLocalized("Play"), systemImage: "play.fill")
                                            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                                    }
                                }
                            }
                            if item.supportsRatings {
                                Divider()
                                if let rating {
                                    Text(rating > 0 ? AppLocalized("Current rating: Like") : AppLocalized("Current rating: Suggest less"))
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                row(.like, "hand.thumbsup")
                                row(.dislike, "hand.thumbsdown")
                                row(.clear, "minus.circle")
                            }
                        }.buttonStyle(.plain).libraryCard().disabled(state.busy)
                    }
                }.padding(16)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLocalized("Done")) { dismiss() }.disabled(ticket.committing)
                }
            }
            .confirmationDialog(item.title, isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } }),
                                titleVisibility: .visible, presenting: action) { change in
                Button(change.title, role: change.destructive ? .destructive : nil) { apply(change) }
                Button(AppLocalized("Cancel"), role: .cancel) {}
            } message: { change in
                switch change {
                case .clear: Text(AppLocalized("Clear this rating? The item will stay in your library."))
                case .favorite: Text(AppLocalized("Adding a favorite may also add it to your library."))
                #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
                case .unfavorite:
                    Text(item.detail + "\n" + AppLocalized("Remove this favorite across synced devices? This experimental request does not delete the library item or change its rating."))
                #endif
                default: Text(item.detail)
                }
            }
            .sheet(isPresented: $playlist) {
                if case .song(let song) = item {
                    MusicPlaylistTargetView(ticket: ticket, songs: [song], destination: .playlist,
                                            libraryAdditions: libraryAdditions)
                }
            }
        }
        .interactiveDismissDisabled(ticket.committing)
        .psycheEditorPresentation()
        .task(id: item.id) {
            readingFavorite = true
            do {
                try ticket.checkMusicAccess()
                async let starred = try? MusicCloudLibrary.favoriteStatus(item, in: libraryItem)
                async let rated = try? MusicCloudLibrary.rating(item)
                let status = await starred
                try ticket.checkMusicAccess()
                favorite = status
                readingFavorite = false
                let score = await rated
                try ticket.checkMusicAccess()
                rating = score
            } catch {
                if !Task.isCancelled { readingFavorite = false }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            action = nil
            confirmation = UUID()
        }
        .onDisappear { if !ticket.committing { state.stop() } }
    }

    private func row(_ change: Action, _ symbol: String) -> some View {
        Button { confirmation = UUID(); action = change } label: {
            Label(change.title, systemImage: symbol).frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                .foregroundStyle(change.destructive ? PsycheColors.destructiveLabel : PsycheColors.textPrimary)
        }
    }

    private func apply(_ change: Action) {
        guard !state.busy, !state.complete else { return }
        let id = confirmation
        if change.destructive { ticket.confirmMusicChange(id) }
        state.run(ticket, write: true, cloud: true) {
            switch change {
            case .add:
                try await item.add()
                state.finish(ticket, AppLocalized("Added to library"), report: "Added one catalog item to the library.")
            case .favorite:
                guard let favorite else { throw MusicProblem.changed }
                try await MusicCloudLibrary.favorite(item, preview: favorite, ticket: ticket)
                if await MusicCloudLibrary.verifyFavorite(favorite.target, expected: true, ticket: ticket) {
                    state.finish(ticket, AppLocalized("In favorites"), report: "One item verified in favorites.")
                } else {
                    state.finish(ticket, AppLocalized("Apple accepted the favorite request. Check Music after syncing."),
                                 report: "One favorite request accepted by Apple. Sync not verified.", success: false)
                }
            #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
            case .unfavorite:
                guard let favorite, favorite.active == true else { throw MusicProblem.changed }
                state.progress = AppLocalized("Checking changes in Music…")
                do {
                    try await MusicCloudLibrary.removeFavorite(item, in: libraryItem, preview: favorite, ticket: ticket, confirmation: id)
                    guard await MusicCloudLibrary.verifyFavorite(favorite.target, expected: false, ticket: ticket)
                    else { throw MusicProblem.uncertain }
                    let retained = favorite.target.isLibrary
                    state.finish(ticket, retained ? AppLocalized("Removed from favorites. The item is still in your library.")
                                                 : AppLocalized("Removed from favorites."),
                                 report: retained ? "One favorite removal verified. The library record is still present." :
                                                    "One catalog favorite removal verified. No rating or library deletion requested.")
                } catch let error as MusicCloudLibrary.ResponseError {
                    state.finish(ticket, error.localizedDescription,
                                 report: "Favorite removal unverified (Apple Music HTTP \(error.status)). No rating or library deletion requested.", success: false)
                } catch MusicProblem.changed {
                    state.finish(ticket, AppLocalized("Favorite status could not be confirmed. Check Music before making changes."),
                                 report: "Could not validate the favorite. No removal was requested.", success: false)
                } catch {
                    state.finish(ticket, AppLocalized("Could not confirm removal. Open Music and check the star before trying again."),
                                 report: "Favorite removal unavailable or unverified. No rating or library deletion requested.", success: false)
                }
            #endif
            case .like, .dislike, .clear:
                if change == .clear { try ticket.consumeMusicConfirmation(id) }
                try await MusicCloudLibrary.rate(item, value: change == .clear ? nil : (change == .like ? 1 : -1))
                state.finish(ticket, AppLocalized("Rating updated."), report: "Updated one rating. No library removal.")
            }
        }
    }
}
