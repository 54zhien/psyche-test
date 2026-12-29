#if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
import SwiftUI

struct LocalMusicReviewView: View {
    @ObservedObject var ticket: LibraryReviewTicket
    let section: MusicSection
    let candidates: Set<LocalMusicCandidate>?
    @StateObject private var state = MusicReviewState()
    @Environment(\.scenePhase) private var phase
    @State private var query: String
    @State private var tracks = [LocalMusicSong]()
    @State private var playlists = [LocalMusicList]()
    @State private var selection = Set<UInt64>()
    @State private var plan: LocalMusicPlan?
    @State private var rebuild: LocalMusicRebuild?
    @State private var recovery: MusicRebuildJournal?
    @State private var acknowledged = false
    @State private var recoveryChoice: RecoveryChoice?
    @State private var asking = false
    @State private var ready = false
    @State private var unsupported = false
    @State private var rows = [LocalMusicRow]()
    @State private var visibleQuery: String?

    init(ticket: LibraryReviewTicket, section: MusicSection, query: String, candidates: Set<LocalMusicCandidate>? = nil) {
        self.ticket = ticket
        self.section = section
        self.candidates = candidates
        _query = State(initialValue: query)
    }

    private var isAlbum: Bool { section == .deviceAlbums }
    private var isPlaylist: Bool { section == .devicePlaylists }
    private var rebuilding: Bool { section == .rebuildPlaylists }
    private enum RecoveryChoice { case resume, discard }
    private var selected: [LocalMusicSong] {
        tracks.filter { selection.contains(isAlbum ? $0.albumID : $0.id) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                MusicStatus(state: state)
                if !state.complete {
                    if let recovery {
                        recoveryCard(recovery)
                    } else if let plan {
                        review(plan)
                    } else if ready {
                        if rebuilding {
                            Text(AppLocalized("Experimental music controls")).font(.headline)
                            LibraryNotice(message: AppLocalized("This option deletes songs first, then rebuilds their playlist entries. Sync Library must be on and Add Playlist Songs must already be off. Psyche will check every affected playlist before asking you to confirm."), icon: "exclamationmark.triangle")
                        } else {
                            LibraryNotice(message: AppLocalized("Experimental music controls use undocumented APIs. Choose the exact items and confirm before anything is removed."), icon: "hand.raised")
                        }
                        if candidates != nil {
                            Text(AppLocalized("Several versions may match. Check the album, duration and date added before selecting."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        MusicQueryField(query: $query)
                            .task(id: query) { await search() }
                        choices
                    } else if !state.busy {
                        if unsupported && section == .keepPlaylists {
                            NavigationLink {
                                MusicWorkspaceView(ticket: ticket, section: .rebuildPlaylists, query: query)
                            } label: {
                                MusicNavigationRow(title: MusicSection.rebuildPlaylists.title,
                                                   icon: MusicSection.rebuildPlaylists.symbol,
                                                   detail: AppLocalized("Separate review required. This option deletes first."))
                            }.buttonStyle(.plain)
                        }
                        if unsupported && (section == .deviceSongs || section == .deviceAlbums) {
                            NavigationLink {
                                MusicWorkspaceView(ticket: ticket, section: .reviewInMusic, query: query)
                            } label: {
                                MusicNavigationRow(title: MusicSection.reviewInMusic.title, icon: MusicSection.reviewInMusic.symbol)
                            }.buttonStyle(.plain)
                        }
                        Button(AppLocalized("Refresh")) { load() }
                    }
                }
            }.padding(16).disabled(state.busy)
        }
        .id(plan?.id)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) { footer }
        .musicReviewPage(section.title, state: state, ticket: ticket)
        .onAppear { if !ready { load() } }
        .onChange(of: query) { _ in selection.removeAll() }
        .onChange(of: phase) { value in
            if value != .active {
                asking = false
                acknowledged = false
                recoveryChoice = nil
                if rebuilding && ticket.committing { state.interrupt() }
                if !ticket.committing && ready {
                    state.stop()
                    plan = nil
                    rebuild = nil
                    selection.removeAll()
                }
            }
        }
        .alert(rebuilding ? section.title : AppLocalized("Confirm removal"), isPresented: $asking, presenting: plan) { current in
            Button(AppLocalized("Cancel"), role: .cancel) {}
            Button(section.title, role: .destructive) { submit(current) }
        } message: { current in
            if rebuilding {
                Text(String(format: AppLocalized("Delete %ld library songs, then rebuild entries in %ld playlists? An interruption may leave songs missing or out of order. This can sync to all devices."), current.tracks.count, current.impacts.count))
            } else if let playlist = current.playlist {
                Text(String(format: AppLocalized("Delete “%@” from Music? Songs in your library will stay."), playlist.name))
            } else if current.preserving {
                Text(String(format: AppLocalized("Remove %ld songs from your library and request that their playlist entries be kept? This may sync to all devices."), current.tracks.count))
            } else {
                Text(String(format: AppLocalized("Delete %ld songs from your library and playlists? This may sync to all devices."), current.tracks.count))
            }
        }
        .alert(recoveryChoice == .discard ? AppLocalized("Discard local recovery record?") : AppLocalized("Resume playlist recovery?"),
               isPresented: Binding(get: { recoveryChoice != nil }, set: { if !$0 { recoveryChoice = nil } }),
               presenting: recoveryChoice) { choice in
            Button(AppLocalized("Cancel"), role: .cancel) {}
            if choice == .discard {
                Button(AppLocalized("Discard record"), role: .destructive) { recover(choice) }
            } else {
                Button(AppLocalized("Resume recovery")) { recover(choice) }
            }
        } message: { choice in
            Text(choice == .discard
                 ? AppLocalized("This erases the saved positions from this device. Psyche cannot resume without them. No music will be changed.")
                 : AppLocalized("Psyche will check the saved positions and continue only the unfinished playlist edits. It will not delete any songs."))
        }
    }

    @ViewBuilder private var choices: some View {
        if visibleQuery != query {
            ProgressView().frame(maxWidth: .infinity)
        } else {
            if rows.isEmpty {
                Text(isPlaylist ? AppLocalized("No matching playlists") : AppLocalized("No matches"))
                    .foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                Button { toggle(row.id) } label: {
                    MusicNavigationRow(title: row.title, icon: isPlaylist ? "music.note.list" : isAlbum ? "square.stack" : "music.note",
                                       detail: row.detail, selection: selection.contains(row.id))
                }.buttonStyle(.plain)
            }
        }
    }

    private func search() async {
        let current = query
        do {
            if !current.isEmpty { try await Task.sleep(nanoseconds: 160_000_000) }
            let result = try await LocalMusicLibrary.shared.rows(section, query: current, tracks: tracks, playlists: playlists)
            try Task.checkCancellation()
            guard current == query else { return }
            rows = result
            visibleQuery = current
        } catch is CancellationError {
        } catch { state.message = error.localizedDescription }
    }

    private func toggle(_ id: UInt64) {
        guard visibleQuery == query else { return }
        if isPlaylist { selection = selection.contains(id) ? [] : [id]; return }
        if !selection.insert(id).inserted { selection.remove(id) }
    }

    @ViewBuilder private func review(_ plan: LocalMusicPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if rebuilding {
                Text(AppLocalized("Playlist order checked on this device and in Apple Music. The recovery record stays on this device until verified or discarded."))
                Toggle(isOn: $acknowledged) {
                    Text(AppLocalized("I understand that deletion happens first and recovery can fail."))
                        .font(.subheadline.weight(.medium))
                }
            } else if let list = plan.playlist {
                Text(list.name).font(.title3.bold())
                Text(list.detail).font(.footnote).foregroundStyle(.secondary)
                Text(AppLocalized("Only the playlist will be deleted. Library songs will stay."))
            } else if plan.preserving {
                Text(AppLocalized("Remove from the library and request that playlist entries be kept. If unavailable, Psyche stops."))
            } else {
                Text(AppLocalized("These songs will be removed from your library and may disappear from all playlists."))
            }
            Label(AppLocalized("With Sync Library, changes may affect all your devices."), systemImage: "exclamationmark.triangle")
                .font(.subheadline.weight(.medium)).foregroundStyle(.red)
            if !isPlaylist && !rebuilding {
                if let count = plan.favoriteCount, count > 0 {
                    Text(String(format: AppLocalized("%ld selected songs are in Favorite Songs."), count)).font(.subheadline.bold())
                }
                if let rule = plan.favoriteRule {
                    LabeledContent(AppLocalized("Add & Delete Favorite Songs"),
                                   value: rule == 1 ? AppLocalized("On") : AppLocalized("Off"))
                        .font(.subheadline.weight(.medium))
                }
                Text(AppLocalized("If Add & Delete Favorite Songs is on, removing songs from your library can also remove them from favorites."))
                    .font(.subheadline)
            }
            if plan.missingStoreIDs > 0 && !isPlaylist {
                Text(plan.preserving ? AppLocalized("Some songs have no Apple Music catalog ID. Keeping playlist entries cannot be guaranteed, so this request is blocked.") :
                    AppLocalized("Some recordings have no catalog ID. You may not be able to restore them from Apple Music."))
                    .font(.subheadline.weight(.medium))
            }
        }.libraryCard()
        if let rebuild {
            RebuildPositions(snapshot: rebuild)
        } else if !plan.impacts.isEmpty {
            Text(AppLocalized("Affected playlists on this device")).font(.headline)
            ForEach(plan.impacts, id: \.list.id) { impact in
                HStack {
                    Text(impact.list.name)
                    Spacer()
                    Text(impact.affected.formatted()).monospacedDigit()
                }
            }
        }
        Text(String(format: AppLocalized("%ld songs"), plan.tracks.count)).font(.headline)
        ForEach(Array(plan.tracks.enumerated()), id: \.offset) { _, song in
            VStack(alignment: .leading, spacing: 3) {
                Text(song.title).font(.body.weight(.medium))
                Text(song.detail).font(.footnote).foregroundStyle(.secondary)
                if !isPlaylist && song.storeID == nil {
                    Text(AppLocalized("No catalog ID")).font(.caption).foregroundStyle(.red)
                }
            }.padding(.vertical, 4)
        }
    }

    @ViewBuilder private var footer: some View {
        if !state.busy && !state.complete {
            if let recovery, PSLocalMusicDatabaseID() == recovery.snapshot.database {
                LibraryAction(title: AppLocalized("Resume recovery"), symbol: "arrow.counterclockwise") {
                    recoveryChoice = .resume
                }
            } else if let plan, ready {
                VStack(spacing: 0) {
                    Button(AppLocalized("Back to selection")) {
                        self.plan = nil
                        rebuild = nil
                        acknowledged = false
                        state.message = nil
                        selection.removeAll()
                        load()
                    }.frame(minHeight: 44)
                    LibraryAction(title: section.title, symbol: "trash",
                                  enabled: rebuilding ? acknowledged && rebuild?.id == plan.id : !(plan.preserving && plan.missingStoreIDs > 0),
                                  destructive: true) { asking = true }
                }
            } else if ready {
                LibraryAction(title: String(format: AppLocalized("Review selection (%ld)"), selection.count),
                              enabled: !selection.isEmpty && visibleQuery == query) { prepare() }
            }
        }
    }

    private func load() {
        ready = false
        unsupported = false
        visibleQuery = nil
        rows = []
        state.run(ticket) {
            do {
                if rebuilding, let saved = try await LocalMusicLibrary.shared.pendingRebuild() {
                    try ticket.checkMusicAccess()
                    recovery = saved
                    ticket.musicSummary("An unfinished playlist operation needs manual review. Nothing changed.", success: false)
                    return
                }
                if rebuilding { try await LocalMusicLibrary.shared.checkRebuildAccess() }
                let rows = try await LocalMusicLibrary.shared.choices(for: rebuilding ? .deviceSongs : section, candidates: candidates)
                try ticket.checkMusicAccess()
                tracks = rows.0
                playlists = rows.1
                ready = true
                ticket.musicSummary("Device selection opened. Nothing deleted.")
            } catch MusicProblem.unsupported {
                try ticket.checkMusicAccess()
                unsupported = true
                state.message = section == .keepPlaylists
                    ? AppLocalized("This device cannot remove songs while keeping playlist entries. Nothing was deleted.")
                    : MusicProblem.unsupported.localizedDescription
                ticket.musicSummary("\(section.rawValue) unavailable on this device. Nothing deleted. Never substitute another removal action.", success: false)
            }
        }
    }

    private func prepare() {
        let requested = selected
        let list = isPlaylist ? playlists.first { selection.contains($0.id) } : nil
        state.run(ticket, cloud: rebuilding) {
            let value = try await LocalMusicLibrary.shared.review(section, tracks: requested, playlist: list)
            if rebuilding {
                state.progress = AppLocalized("Checking playlist access and track order…")
                let preview = try await LocalMusicLibrary.shared.prepareRebuild(value, ticket: ticket)
                try Task.checkCancellation()
                rebuild = preview
                acknowledged = false
            }
            try Task.checkCancellation()
            guard phase == .active else { throw MusicProblem.interrupted }
            plan = value
            ticket.musicSummary("Preview only. Nothing deleted.")
        }
    }

    @ViewBuilder private func recoveryCard(_ saved: MusicRebuildJournal) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(AppLocalized("Playlist recovery")).font(.headline)
            Text(saved.created.formatted(date: .abbreviated, time: .shortened))
                .foregroundStyle(.secondary).font(.footnote)
            Text(AppLocalized("Check Music first. Recovery only continues from a verified position. An unconfirmed write will not be repeated."))
            Text(String(format: AppLocalized("%ld of %ld playlists verified"), saved.listIndex, saved.snapshot.lists.count))
                .font(.subheadline.weight(.medium))
        }.libraryCard()
        if PSLocalMusicDatabaseID() == saved.snapshot.database {
            RebuildPositions(snapshot: saved.snapshot)
        } else {
            LibraryNotice(message: AppLocalized("Switch back to the original music library to see or recover these entries."), icon: "lock")
        }
        Button(AppLocalized("Discard local recovery record"), role: .destructive) {
            recoveryChoice = .discard
        }.frame(minHeight: 44)
    }

    private func submitRebuild(_ snapshot: LocalMusicRebuild, plan reviewed: LocalMusicPlan) {
        ticket.confirmMusicChange(reviewed.id)
        state.run(ticket, write: true, cloud: true) {
            guard acknowledged, plan?.id == reviewed.id, rebuild == snapshot else { throw MusicProblem.interrupted }
            state.progress = AppLocalized("Checking and rebuilding playlist entries…")
            defer {
                acknowledged = false
                rebuild = nil
                plan = nil
                selection.removeAll()
            }
            do {
                try await LocalMusicLibrary.shared.deleteAndRebuild(snapshot, plan: reviewed, ticket: ticket)
                finishRebuild(snapshot)
            } catch {
                guard let saved = try await LocalMusicLibrary.shared.pendingRebuild(), saved.id == snapshot.id else {
                    throw error
                }
                ready = false
                recovery = saved
                let reason = error is MusicRebuildIssue || error is MusicCloudLibrary.ResponseError ? error.localizedDescription + "\n" : ""
                state.message = reason + AppLocalized("Removal or playlist recovery is unconfirmed. Check Music before resuming. No deletion will be repeated.")
                ticket.record("Removal or playlist reconstruction unconfirmed. Inspect Music. Never retry deletion.", success: false)
            }
        }
    }

    private func recover(_ choice: RecoveryChoice) {
        guard phase == .active, !state.busy, let saved = recovery else { return }
        let approval = UUID()
        ticket.confirmMusicChange(approval)
        state.run(ticket, write: true, cloud: choice == .resume) {
            switch choice {
            case .discard:
                try await LocalMusicLibrary.shared.discardRebuild(saved, approval: approval, ticket: ticket)
                recovery = nil
                state.finish(ticket, AppLocalized("Recovery record discarded. Music was not changed."),
                             report: "Local recovery record discarded. No music changed.")
            case .resume:
                state.progress = AppLocalized("Checking and rebuilding playlist entries…")
                do {
                    try await LocalMusicLibrary.shared.resumeRebuild(saved, approval: approval, ticket: ticket)
                    recovery = nil
                    finishRebuild(saved.snapshot)
                } catch {
                    recovery = try await LocalMusicLibrary.shared.pendingRebuild()
                    throw error
                }
            }
        }
    }

    private func finishRebuild(_ snapshot: LocalMusicRebuild) {
        state.finish(ticket, AppLocalized("Library removal and original playlist order verified on this device and in Apple Music. Other devices may still be syncing."),
                     report: "\(snapshot.tracks.count) songs absent from the library. Original order verified in \(snapshot.lists.count) playlists.")
    }

    private func submit(_ reviewed: LocalMusicPlan) {
        guard phase == .active, reviewed.id == plan?.id, !state.complete, !state.busy else { return }
        if rebuilding {
            guard let rebuild, rebuild.id == reviewed.id, acknowledged else { return }
            submitRebuild(rebuild, plan: reviewed)
            return
        }
        ticket.confirmMusicChange(reviewed.id)
        state.run(ticket, write: true) {
            guard reviewed.id == plan?.id else { throw MusicProblem.changed }
            state.progress = AppLocalized("Checking changes in Music…")
            let confirmed = try await LocalMusicLibrary.shared.submit(reviewed, ticket: ticket)
            if confirmed {
                let summary = reviewed.playlist != nil ? "One playlist deleted" :
                    "\(reviewed.tracks.count) library songs removed, keep playlist entries: \(reviewed.preserving)"
                state.finish(ticket, AppLocalized("Removal verified on this device. Other devices may still be syncing."),
                             report: summary + ". Verified on this device only.")
            } else {
                state.finish(ticket, MusicProblem.uncertain.localizedDescription,
                             report: "Removal unconfirmed or partial. Inspect Music.", success: false)
            }
            plan = nil
            selection.removeAll()
        }
    }
}

private struct RebuildPositions: View {
    let snapshot: LocalMusicRebuild

    var body: some View {
        Text(AppLocalized("Affected playlists on this device")).font(.headline)
        ForEach(snapshot.lists) { list in
            DisclosureGroup {
                ForEach(list.positions, id: \.self) { index in
                    let entry = list.original[index]
                    if let track = snapshot.tracks.first(where: { $0.product == entry.product }) {
                        HStack(alignment: .firstTextBaseline) {
                            Text((index + 1).formatted()).monospacedDigit().foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title).font(.body.weight(.medium))
                                Text([track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }.padding(.vertical, 4)
                    }
                }
            } label: {
                HStack {
                    Text(list.name)
                    Spacer()
                    Text(list.removed.count.formatted()).monospacedDigit()
                }
            }.libraryCard()
        }
    }
}
#endif
