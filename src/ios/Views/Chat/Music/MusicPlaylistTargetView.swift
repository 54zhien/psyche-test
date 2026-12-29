import MusicKit
import SwiftUI

struct MusicPlaylistTargetView: View {
    @ObservedObject var ticket: LibraryReviewTicket
    let songs: [Song]
    let target: Playlist?
    let destination: MusicImportDestination?
    let libraryAdditions: [Song]
    var onFinish: ((String, Bool) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @StateObject private var state = MusicReviewState()
    @State private var query: String
    @State private var name = ""
    @State private var creating = false
    @State private var targets: [Playlist] = []
    @State private var snapshot: MusicPlaylistSnapshot?
    @State private var pending: [Song] = []
    @State private var ready = false
    @State private var autoAdd: Int64?
    @State private var checkedManually = false
    @State private var showSettings = false

    init(ticket: LibraryReviewTicket, songs: [Song], search: String = "", target: Playlist? = nil,
         proposedName: String = "", destination: MusicImportDestination? = nil, libraryAdditions: [Song] = [],
         onFinish: ((String, Bool) -> Void)? = nil) {
        self.ticket = ticket
        self.songs = songs
        self.target = target
        self.destination = destination
        self.libraryAdditions = libraryAdditions
        self.onFinish = onFinish
        _query = State(initialValue: search)
        _name = State(initialValue: proposedName)
        _creating = State(initialValue: target == nil && !proposedName.isEmpty)
    }

    private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var needsLibraryWrite: Bool { destination == .both && !libraryAdditions.isEmpty }
    private var needsRuleCheck: Bool {
        guard destination == .playlist, !libraryAdditions.isEmpty else { return false }
        if creating { return true }
        let missing = Set(libraryAdditions.map(\.id))
        return pending.contains { missing.contains($0.id) }
    }
    private var canContinue: Bool {
        !needsRuleCheck || autoAdd == 2 || (autoAdd == nil && checkedManually)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    MusicStatus(state: state)
                    if !state.complete {
                        if target == nil && snapshot == nil {
                            Picker(AppLocalized("Destination"), selection: $creating) {
                                Text(AppLocalized("Existing playlist")).tag(false)
                                Text(MusicSection.newPlaylist.title).tag(true)
                            }.pickerStyle(.segmented)
                        }
                        if creating {
                            TextField(AppLocalized("Playlist name"), text: $name).libraryCard()
                            summary(songs)
                        } else if let snapshot {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(snapshot.playlist.name).font(.headline)
                                    Text(snapshot.playlist.reviewDetail).font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if target == nil { Button(AppLocalized("Change")) { self.snapshot = nil; pending = [] } }
                            }.libraryCard()
                            if pending.isEmpty {
                                LibraryNotice(message: AppLocalized("All selected songs are already in this playlist."))
                            }
                            summary(pending)
                        } else if let target {
                            if !state.busy { Button(AppLocalized("Reload playlist")) { select(target) } }
                        } else {
                            MusicQueryField(query: $query)
                            let results = targets.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
                            if results.isEmpty && !state.busy {
                                Text(AppLocalized("No matching playlists")).foregroundStyle(.secondary)
                                Button(AppLocalized("Refresh")) { load() }
                            }
                            ForEach(results) { playlist in
                                Button { select(playlist) } label: {
                                    MusicNavigationRow(title: playlist.name, icon: "music.note.list",
                                                       detail: playlist.reviewDetail, artwork: playlist.artwork)
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }.padding(16).disabled(state.busy)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(AppLocalized("Add to playlist"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(state.complete ? AppLocalized("Done") : AppLocalized("Cancel")) { dismiss() }
                        .disabled(ticket.committing)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !state.busy && !state.complete {
                    if creating {
                        LibraryAction(title: AppLocalized("Create playlist"), symbol: "plus",
                                      enabled: canContinue && !title.isEmpty && title.count <= 200 && !songs.isEmpty) { save(to: nil) }
                    } else if let snapshot, !pending.isEmpty || needsLibraryWrite {
                        let label = pending.isEmpty
                            ? String(format: AppLocalized("Add %ld to library"), libraryAdditions.count)
                            : String(format: AppLocalized("Append %ld songs"), pending.count)
                        LibraryAction(title: label, symbol: "text.badge.plus", enabled: canContinue) { save(to: snapshot) }
                    }
                }
            }
        }
        .interactiveDismissDisabled(ticket.committing)
        .psycheEditorPresentation()
        .onAppear {
            refreshRule()
            if !ready && !creating {
                if let target { select(target) } else { load() }
            }
        }
        .onChange(of: creating) { value in
            if !value && !ready { load() }
            refreshRule()
        }
        .onChange(of: phase) { value in
            if value == .active { refreshRule() }
            else { checkedManually = false }
        }
        .sheet(isPresented: $showSettings, onDismiss: refreshRule) {
            NavigationStack {
                playlistSettings
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(AppLocalized("Done")) { showSettings = false }.disabled(ticket.committing)
                        }
                    }
            }
            .interactiveDismissDisabled(ticket.committing)
            .psycheEditorPresentation()
        }
        .onDisappear { if !ticket.committing { state.stop() } }
    }

    @ViewBuilder private var playlistSettings: some View {
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        MusicAccessView(ticket: ticket, focus: .playlistAutoAdd)
        #else
        MusicAccessView(ticket: ticket)
        #endif
    }

    @ViewBuilder private func summary(_ tracks: [Song]) -> some View {
        if tracks.count < songs.count {
            Text(String(format: AppLocalized("Skipping %ld repeated or existing recordings."), songs.count - tracks.count))
                .font(.subheadline).foregroundStyle(.secondary)
        }
        if destination == .both {
            VStack(alignment: .leading, spacing: 8) {
                Text(String(format: AppLocalized("Also add %ld missing songs to the library"), libraryAdditions.count)).font(.headline)
                if !libraryAdditions.isEmpty {
                    DisclosureGroup(AppLocalized("Review library additions")) {
                        ForEach(libraryAdditions) { song in MusicMatchTitle(song: song) }
                    }
                }
            }.libraryCard()
        } else if needsRuleCheck {
            VStack(alignment: .leading, spacing: 10) {
                if autoAdd == 1 {
                    Text(AppLocalized("Add Playlist Songs is on. Turn it off before adding to the playlist only."))
                } else if autoAdd == 2 {
                    Label(AppLocalized("Add Playlist Songs is off."), systemImage: "checkmark.circle")
                } else {
                    Text(AppLocalized("Psyche cannot read this setting. Music may also add these songs to your library."))
                    Toggle(AppLocalized("I checked that Add Playlist Songs is off in Music settings."), isOn: $checkedManually)
                }
                Button(MusicSection.settings.title) { showSettings = true }.frame(minHeight: 44)
            }.font(.subheadline).libraryCard()
        } else if destination == nil {
            LibraryNotice(message: AppLocalized("Music may also add songs to your library depending on your settings."))
        }
        ForEach(tracks) { song in MusicMatchTitle(song: song) }
    }

    private func currentRule() -> Int64? {
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        return PSLocalReadRule(.playlist)?.int64Value
        #else
        return nil
        #endif
    }

    private func refreshRule() {
        checkedManually = false
        if destination == .playlist { autoAdd = currentRule() }
    }

    private func load() {
        state.run(ticket) {
            let all = try await MusicLibraryService.all(Playlist.self)
            try Task.checkCancellation()
            targets = all.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            ready = true
        }
    }

    private func select(_ target: Playlist) {
        state.run(ticket) {
            let live = try await MusicLibraryService.snapshot(target.id)
            guard live.playlist.name == target.name, live.playlist.curatorName == target.curatorName else {
                throw MusicProblem.changed
            }
            var index = MusicImportIndex()
            for entry in live.entries {
                guard entry.item != nil else { throw MusicProblem.incomplete }
                if case .song(let song) = entry.item { index.insert(song) }
            }
            try Task.checkCancellation()
            pending = songs.filter { song in
                guard !index.contains(song) else { return false }
                index.insert(song)
                return true
            }
            snapshot = live
            ready = true
        }
    }

    private func save(to original: MusicPlaylistSnapshot?) {
        guard !state.busy, !state.complete, canContinue, phase == .active else { return }
        let proposedTitle = title
        let additions = original == nil ? songs : pending
        let checkRule = needsRuleCheck
        let expectedRule = autoAdd
        let manual = checkedManually

        state.run(ticket, write: true, cloud: true) {
            if destination != nil {
                let index = try await MusicImportIndex.read()
                let missing = songs.filter { !index.contains($0) }
                guard missing.map(\.id) == libraryAdditions.map(\.id) else { throw MusicProblem.changed }
            }
            @MainActor func authorizeWrite() throws {
                try ticket.checkMusicAccess()
                if checkRule {
                    let live = currentRule()
                    guard live == expectedRule, live == 2 || (live == nil && manual) else {
                        throw MusicProblem.changed
                    }
                }
            }

            var accepted = 0
            let notice: String
            let report: String
            if let original {
                var playlist = try await original.validate()
                do {
                    for song in additions {
                        try authorizeWrite()
                        state.progress = "\(accepted + 1) / \(additions.count)"
                        playlist = try await MusicLibrary.shared.add(song, to: playlist)
                        guard playlist.id == original.playlist.id else { throw MusicProblem.uncertain }
                        accepted += 1
                    }
                } catch {
                    let message = String(format: AppLocalized("Appended %ld of %ld. Check Music before retrying. The playlist may be read-only."), accepted, additions.count)
                    finish(message, "Music accepted \(accepted) of \(additions.count) appends. Final contents not verified.", verified: false)
                    return
                }
                if !additions.isEmpty {
                    guard await MusicPlaylistSnapshot.matchesSaved(id: original.playlist.id, name: original.playlist.name,
                                                                   entries: original.entries, appended: additions) else {
                        finish(MusicProblem.uncertain.localizedDescription, "Append submitted but the final track order was not verified.", verified: false)
                        return
                    }
                }
                notice = additions.isEmpty ? AppLocalized("All selected songs are already in this playlist.") :
                    String(format: AppLocalized("Appended %ld songs."), accepted)
                report = "Appended \(accepted) songs. Skipped \(songs.count - accepted) repeated or existing recordings."
            } else {
                try authorizeWrite()
                do {
                    let playlist = try await MusicLibrary.shared.createPlaylist(name: proposedTitle, items: songs)
                    guard await MusicPlaylistSnapshot.matchesSaved(id: playlist.id, name: proposedTitle, appended: songs)
                    else { throw MusicProblem.uncertain }
                } catch {
                    finish(MusicProblem.uncertain.localizedDescription, "Could not confirm playlist creation.", verified: false)
                    return
                }
                notice = AppLocalized("Playlist created.")
                report = "Created a playlist with \(songs.count) selected tracks."
            }
            await reconcileLibrary(notice, report)
        }
    }

    private func reconcileLibrary(_ notice: String, _ report: String) async {
        guard let destination, !libraryAdditions.isEmpty else { finish(notice, report); return }
        var accepted = 0
        do {
            state.progress = AppLocalized("Checking changes in Music…")
            try ticket.checkMusicAccess()
            var index = try await MusicImportIndex.read()
            try ticket.checkMusicAccess()
            if destination == .playlist {
                if !libraryAdditions.contains(where: index.contains) {
                    try await Task.sleep(for: .milliseconds(1500))
                    try ticket.checkMusicAccess()
                    index = try await MusicImportIndex.read()
                    try ticket.checkMusicAccess()
                }
                let extras = libraryAdditions.filter(index.contains).count
                if extras > 0 {
                    let warning = String(format: AppLocalized("%ld songs also appeared in your library. No songs were deleted."), extras)
                    finish(notice + " " + warning, report + " \(extras) songs also appeared in the library. Do not remove them.", verified: false)
                } else {
                    finish(notice, report + " Only playlist changes requested. No new library additions seen yet.")
                }
                return
            }
            guard destination == .both else { throw MusicProblem.changed }
            // The playlist operation may have already added some recordings to the library.
            for song in libraryAdditions where !index.contains(song) {
                try ticket.checkMusicAccess()
                try await MusicLibrary.shared.add(song)
                index.insert(song)
                accepted += 1
            }
            for delay in [0, 1000, 2500] {
                try ticket.checkMusicAccess()
                if accepted > 0 || delay != 0 {
                    try await Task.sleep(for: .milliseconds(delay))
                    try ticket.checkMusicAccess()
                    index = try await MusicImportIndex.read()
                }
                if songs.allSatisfy(index.contains) {
                    let message = String(format: AppLocalized("Verified %ld selected songs in your library."), songs.count)
                    finish(notice + " " + message, report + " Verified all \(songs.count) selected recordings in the library.")
                    return
                }
            }
        } catch {
            // The playlist change already succeeded. Never undo it on a library error.
        }
        let message = AppLocalized("The playlist was verified. Check your music library for partial changes.")
        finish(message, report + " Music accepted \(accepted) explicit library additions. Library result unconfirmed.", verified: false)
    }

    private func finish(_ notice: String, _ report: String, verified: Bool = true) {
        state.finish(ticket, notice, report: report, success: verified)
        onFinish?(notice, verified)
    }
}
