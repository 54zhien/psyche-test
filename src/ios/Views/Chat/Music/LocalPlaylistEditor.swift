#if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
import MediaPlayer
import SwiftUI

private extension PSLocalPlaylistAction {
    var label: String {
        switch self {
        case .rename: return AppLocalized("Playlist name")
        case .details: return AppLocalized("Description")
        case .reorder: return AppLocalized("Move a song")
        case .removeEntries: return AppLocalized("Remove from playlist")
        @unknown default: return AppLocalized("Unavailable")
        }
    }
}

private struct LocalPlaylistContents {
    let list: LocalMusicList
    let details: String
    let tracks: [LocalMusicSong]
    let actions: [PSLocalPlaylistAction]

    init(_ playlist: MPMediaPlaylist) throws {
        list = LocalMusicList(playlist)
        details = playlist.descriptionText ?? ""
        tracks = playlist.items.map(LocalMusicSong.init)
        guard tracks.count == list.count else { throw MusicProblem.incomplete }
        var options: [PSLocalPlaylistAction] = [.rename, .details]
        if !tracks.isEmpty, tracks.allSatisfy({ $0.id != 0 }) {
            if tracks.count > 1 { options.append(.reorder) }
            options.append(.removeEntries)
        }
        actions = options.filter { PSLocalPlaylistAvailable(playlist, $0) }
        guard !actions.isEmpty else { throw MusicProblem.unsupported }
    }
}

private struct LocalPlaylistChange: Identifiable {
    let id = UUID()
    let original: LocalPlaylistContents
    let action: PSLocalPlaylistAction
    let text: String
    let positions: IndexSet
    let destination: Int

    var removing: Bool { action == .removeEntries }
    var finalOrder: [UInt64]? {
        var ids = original.tracks.map(\.id)
        guard original.actions.contains(action), positions.allSatisfy({ ids.indices.contains($0) }) else { return nil }
        switch action {
        case .rename:
            guard positions.isEmpty, !text.isEmpty, text.count <= 100, text != original.list.name else { return nil }
        case .details:
            guard positions.isEmpty, text.count <= 1000, text != original.details else { return nil }
        case .reorder:
            guard positions.count == 1, let from = positions.first,
                  ids.indices.contains(destination), from != destination else { return nil }
            let item = ids.remove(at: from)
            ids.insert(item, at: destination)
            guard ids != original.tracks.map(\.id) else { return nil }
        case .removeEntries:
            guard !positions.isEmpty else { return nil }
            ids = ids.enumerated().compactMap { positions.contains($0.offset) ? nil : $0.element }
        @unknown default: return nil
        }
        return ids
    }
}

private extension LocalMusicLibrary {
    func contents(of expected: LocalMusicList) throws -> LocalPlaylistContents {
        try LocalPlaylistContents(list(expected))
    }

    func edit(_ draft: LocalPlaylistChange, ticket: LibraryReviewTicket) async throws -> Bool {
        try await applyEdit(draft, ticket: ticket)
    }

    func applyEdit(_ draft: LocalPlaylistChange, ticket: LibraryReviewTicket?) async throws -> Bool {
        let original = draft.original
        guard let ids = draft.finalOrder else { throw MusicProblem.changed }
        let playlist = try list(original.list)
        let live = try LocalPlaylistContents(playlist)
        guard live.tracks == original.tracks, live.details == original.details,
              live.actions.contains(draft.action) else { throw MusicProblem.changed }
        let expected = original.tracks.map { NSNumber(value: $0.id) }
        if let ticket { try await ticket.consumeMusicConfirmation(draft.id) }
        else { try await MusicWriteCoordinator.check() }
        try authorize()
        guard PSLocalPlaylistSubmit(playlist, draft.action, draft.text, draft.positions, UInt(draft.destination), expected)
        else { return false }
        let name = draft.action == .rename ? draft.text : original.list.name
        let details = draft.action == .details ? draft.text : original.details
        return await observe {
            let matches = try playlists().filter { $0.persistentID == original.list.id }
            guard matches.count == 1, let current = matches.first else { return false }
            return current.name == name && (current.descriptionText ?? "") == details &&
                current.count == ids.count && current.items.map(\.persistentID) == ids
        }
    }
}

extension LocalMusicLibrary {
    func headlessEditPlaylist(persistentID: UInt64, action: MusicPlaylistEdit, reviewed: MusicReadSet) async throws {
        let id = String(persistentID)
        let original = try LocalPlaylistContents(exactPlaylist(persistentID))
        try reviewed.require(.playlist(id, original.list.name))
        let order = try action.order(count: original.tracks.count)
        func submit(_ draft: LocalPlaylistChange) async throws {
            guard try await applyEdit(draft, ticket: nil) else { throw MusicProblem.uncertain }
        }
        switch action {
        case .rename(let name), .details(let name):
            let operation: PSLocalPlaylistAction
            if case .rename = action { operation = .rename } else { operation = .details }
            try await submit(.init(original: original, action: operation, text: name, positions: [], destination: 0))
        case .remove(let positions):
            for index in positions { try reviewed.require(.entry(id, index, String(original.tracks[index].id))) }
            try await submit(.init(original: original, action: .removeEntries, text: "",
                                   positions: IndexSet(positions), destination: 0))
        case .reorder:
            for (index, song) in original.tracks.enumerated() { try reviewed.require(.entry(id, index, String(song.id))) }
            guard original.actions.contains(.reorder) else { throw MusicProblem.unsupported }
            // The device bridge moves one entry. Revalidate each intermediate
            // sequence and stop on the first unverified move, never replay it.
            var expected = original.tracks
            let target = order.map { original.tracks[$0] }
            for index in target.indices where expected[index].id != target[index].id {
                guard let from = expected[index...].firstIndex(where: { $0.id == target[index].id }) else {
                    throw MusicProblem.changed
                }
                let live = try contents(of: original.list)
                guard live.details == original.details, live.tracks == expected else { throw MusicProblem.changed }
                try await submit(.init(original: live, action: .reorder, text: "",
                                       positions: IndexSet(integer: from), destination: index))
                expected.insert(expected.remove(at: from), at: index)
            }
        }
    }
}

struct LocalPlaylistBrowser: View {
    @ObservedObject var ticket: LibraryReviewTicket
    let entries: MusicPlaylistFilter
    @StateObject private var state = MusicReviewState()
    @State private var query: String
    @State private var playlists = [LocalMusicList]()

    init(ticket: LibraryReviewTicket, query: String, entries: MusicPlaylistFilter) {
        self.ticket = ticket
        self.entries = entries
        _query = State(initialValue: query)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                MusicStatus(state: state)
                MusicQueryField(query: $query)
                let rows = playlists.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
                if rows.isEmpty && !state.busy {
                    Text(AppLocalized("No matching playlists")).foregroundStyle(.secondary)
                    Button(AppLocalized("Refresh")) { load() }
                }
                ForEach(rows) { list in
                    NavigationLink {
                        LocalPlaylistEditor(ticket: ticket, list: list, filter: entries)
                    } label: {
                        MusicNavigationRow(title: list.name, icon: "music.note.list", detail: list.detail)
                    }
                }
            }.buttonStyle(.plain).padding(16)
        }
        .musicReviewPage(MusicSection.deviceEdit.title, state: state, ticket: ticket)
        .onAppear { load() }
    }

    private func load() {
        state.run(ticket) {
            let lists = try await LocalMusicLibrary.shared.regularPlaylists()
            try Task.checkCancellation()
            playlists = lists
            ticket.musicSummary("Device playlist browser opened. Nothing edited.")
        }
    }
}

private struct LocalPlaylistEditor: View {
    @ObservedObject var ticket: LibraryReviewTicket
    let list: LocalMusicList
    @StateObject private var state = MusicReviewState()
    @Environment(\.scenePhase) private var phase
    @State private var contents: LocalPlaylistContents?
    @State private var mode: PSLocalPlaylistAction = .rename
    @State private var text = ""
    @State private var positions = IndexSet()
    @State private var destination = 1
    @State private var review: LocalPlaylistChange?
    @State private var asking = false
    @State private var filter: MusicPlaylistFilter

    init(ticket: LibraryReviewTicket, list: LocalMusicList, filter: MusicPlaylistFilter) {
        self.ticket = ticket
        self.list = list
        _filter = State(initialValue: filter)
    }

    private func filtered(_ tracks: [LocalMusicSong]) -> [(offset: Int, element: LocalMusicSong)] {
        filter.rows(tracks) { track in
            if let id = track.storeID { return "catalog:" + id }
            return track.id == 0 ? nil : "local:\(track.id)"
        } text: { [$0.title, $0.artist, $0.album].joined(separator: " ") }
    }

    var body: some View {
        List {
            MusicStatus(state: state).listRowBackground(Color.clear)
            if let contents, !state.complete {
                if let review {
                    preview(review)
                } else {
                    editor(contents)
                }
            } else if !state.complete && !state.busy {
                Button(AppLocalized("Refresh")) { load() }
            }
        }
        .disabled(state.busy)
        .safeAreaInset(edge: .bottom) {
            if let contents, !state.complete && !state.busy {
                if let review {
                    LibraryAction(title: review.removing ? review.action.label : AppLocalized("Save"),
                                  symbol: review.removing ? "minus.circle" : "checkmark",
                                  destructive: review.removing) {
                        if review.removing { asking = true } else { submit(review) }
                    }
                } else {
                    let change = LocalPlaylistChange(original: contents, action: mode,
                        text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                        positions: positions, destination: destination - 1)
                    LibraryAction(title: AppLocalized("Review changes"), enabled: change.finalOrder != nil) {
                        review = change
                    }
                }
            }
        }
        .id(review?.id)
        .musicReviewPage(list.name, state: state, ticket: ticket)
        .onAppear { if contents == nil { load() } }
        .onChange(of: phase) { value in
            if value != .active && !ticket.committing {
                asking = false
                review = nil
                positions.removeAll()
            }
        }
        .alert(AppLocalized("Confirm removal"), isPresented: $asking, presenting: review) { change in
            Button(AppLocalized("Cancel"), role: .cancel) {}
            Button(AppLocalized("Remove from playlist"), role: .destructive) { submit(change) }
        } message: { change in
            Text(String(format: AppLocalized("Remove %ld entries from “%@”? Songs in your library will stay."),
                        change.positions.count, list.name))
        }
    }

    @ViewBuilder private func editor(_ value: LocalPlaylistContents) -> some View {
        Section {
            Picker(AppLocalized("Edit playlist"), selection: $mode) {
                ForEach(value.actions, id: \.rawValue) { action in Text(action.label).tag(action) }
            }.onChange(of: mode) { _ in reset(value) }
            if mode == .rename || mode == .details {
                TextField(mode.label, text: $text, axis: .vertical).lineLimit(1...6)
            } else if mode == .reorder {
                Stepper(String(format: AppLocalized("New position: %ld"), destination),
                        value: $destination, in: 1...max(value.tracks.count, 1))
            }
        } footer: {
            Text(AppLocalized("With Sync Library, changes may affect all your devices."))
        }
        if mode == .reorder || mode == .removeEntries {
            MusicPlaylistFilters(filter: $filter)
                .onChange(of: filter) { _ in positions.removeAll() }
            let rows = filtered(value.tracks)
            Section(String(format: AppLocalized("%ld songs"), rows.count)) {
                if rows.isEmpty { Text(AppLocalized("No matches")).foregroundStyle(.secondary) }
                ForEach(rows, id: \.offset) { index, song in
                    Button {
                        if mode == .reorder { positions = IndexSet(integer: index) }
                        else if positions.contains(index) { positions.remove(index) }
                        else { positions.insert(index) }
                    } label: {
                        MusicNavigationRow(title: "\(index + 1). \(song.title)", icon: "music.note",
                                           detail: song.detail, selection: positions.contains(index))
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private func preview(_ change: LocalPlaylistChange) -> some View {
        Section(change.action.label) {
            Text(list.name).font(.headline)
            Text(list.detail).font(.footnote).foregroundStyle(.secondary)
            if change.action == .rename || change.action == .details {
                if change.action == .details && !change.original.details.isEmpty {
                    Text(change.original.details).foregroundStyle(.secondary)
                }
                Text(change.text.isEmpty ? AppLocalized("Clear description") : change.text)
            } else if change.removing {
                Text(AppLocalized("This only removes entries from the playlist. Library songs will stay."))
            } else {
                Text(String(format: AppLocalized("New position: %ld"), change.destination + 1))
            }
            Button(AppLocalized("Back to editing")) { review = nil }
        }
        ForEach(Array(change.positions), id: \.self) { position in
            let song = change.original.tracks[position]
            VStack(alignment: .leading, spacing: 4) {
                Text("\(position + 1). \(song.title)")
                Text(song.detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func reset(_ value: LocalPlaylistContents) {
        text = mode == .details ? value.details : (mode == .rename ? value.list.name : "")
        positions.removeAll()
        destination = 1
    }

    private func load() {
        state.run(ticket) {
            let value = try await LocalMusicLibrary.shared.contents(of: list)
            try Task.checkCancellation()
            guard let first = value.actions.first else { throw MusicProblem.unsupported }
            contents = value
            mode = filter.active && value.actions.contains(.removeEntries) ? .removeEntries : first
            reset(value)
            ticket.musicSummary("Opened a device playlist with \(value.tracks.count) entries, \(filtered(value.tracks).count) matching the filter. No changes.")
        }
    }

    private func submit(_ change: LocalPlaylistChange) {
        guard phase == .active, change.id == review?.id, !state.busy, !state.complete else { return }
        ticket.confirmMusicChange(change.id)
        state.run(ticket, write: true) {
            guard review?.id == change.id else { throw MusicProblem.changed }
            state.progress = AppLocalized("Checking changes in Music…")
            let verified = try await LocalMusicLibrary.shared.edit(change, ticket: ticket)
            if verified {
                let removed = change.removing ? change.positions.count : 0
                state.finish(ticket, AppLocalized("Playlist updated."),
                             report: "Device playlist changed. \(removed) entries removed. No library deletion.")
            } else {
                state.finish(ticket, MusicProblem.uncertain.localizedDescription,
                             report: "Device playlist change unconfirmed. Inspect Music.", success: false)
            }
            review = nil
            positions.removeAll()
        }
    }
}
#endif
