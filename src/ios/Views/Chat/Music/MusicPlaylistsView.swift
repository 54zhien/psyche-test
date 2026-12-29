import MusicKit
import SwiftUI

struct MusicPlaylistsView: View {
    @ObservedObject var ticket: LibraryReviewTicket
    let entries: MusicPlaylistFilter
    @StateObject private var state = MusicReviewState()
    @State private var query: String
    @State private var playlists = [Playlist]()

    init(ticket: LibraryReviewTicket, query: String, entries: MusicPlaylistFilter) {
        self.ticket = ticket
        self.entries = entries
        _query = State(initialValue: query)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                MusicQueryField(query: $query)
                NavigationLink {
                    MusicCreateView(ticket: ticket, isFolder: false)
                } label: {
                    MusicNavigationRow(title: MusicSection.newPlaylist.title, icon: MusicSection.newPlaylist.symbol)
                }
                MusicStatus(state: state)
                let visible = playlists.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
                if !state.busy && visible.isEmpty {
                    Text(AppLocalized("No matching playlists")).foregroundStyle(.secondary)
                    Button(AppLocalized("Refresh")) { load() }
                }
                ForEach(visible) { playlist in
                    NavigationLink {
                        MusicPlaylistEditor(ticket: ticket, playlist: playlist, filter: entries)
                    } label: {
                        MusicNavigationRow(title: playlist.name, icon: "music.note.list",
                                           detail: playlist.reviewDetail, artwork: playlist.artwork)
                    }
                }
            }.buttonStyle(.plain).padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .musicReviewPage(MusicSection.playlists.title, state: state, ticket: ticket)
        .onAppear { load() }
        .refreshable { load() }
    }

    private func load() {
        state.run(ticket) {
            let list = try await MusicLibraryService.all(Playlist.self)
            try Task.checkCancellation()
            playlists = list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let count = list.filter { query.isEmpty || $0.name.localizedStandardContains(query) }.count
            ticket.musicSummary("\(count) matching playlists on device. No changes.")
        }
    }
}

struct MusicPlaylistFilters: View {
    @Binding var filter: MusicPlaylistFilter

    var body: some View {
        Section {
            MusicQueryField(query: $filter.query)
            Toggle(AppLocalized("Repeated recordings only"), isOn: $filter.repeatedOnly)
        } footer: {
            if filter.repeatedOnly {
                Text(AppLocalized("All matching occurrences are shown. Check their positions before choosing which to remove."))
            }
        }
    }
}

struct MusicPlaylistEditor: View {
    @ObservedObject var ticket: LibraryReviewTicket
    let playlist: Playlist
    @StateObject private var state = MusicReviewState()
    @Environment(\.scenePhase) private var phase
    @State private var original: MusicPlaylistSnapshot?
    @State private var draft: [Playlist.Entry] = []
    @State private var name = ""
    @State private var details = ""
    @State private var editing = false
    @State private var reviewing = false
    @State private var copying = false
    @State private var confirmRemoval = false
    @State private var previewID = UUID()
    @State private var filter: MusicPlaylistFilter

    init(ticket: LibraryReviewTicket, playlist: Playlist, filter: MusicPlaylistFilter) {
        self.ticket = ticket
        self.playlist = playlist
        _filter = State(initialValue: filter)
    }

    private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var itemsChanged: Bool { draft.map(\.id) != original?.entries.map(\.id) }
    private var metadataChanged: Bool {
        title != original?.playlist.name || details != (original?.playlist.standardDescription ?? "")
    }
    private var removed: [(offset: Int, element: Playlist.Entry)] {
        let keep = Set(draft.map(\.id))
        return original?.entries.enumerated().filter { !keep.contains($0.element.id) } ?? []
    }
    private var visibleEntries: [(offset: Int, element: Playlist.Entry)] {
        filter.rows(draft) { entry in
            switch entry.item {
            case .song(let song):
                if let code = MusicImportIndex.recording(song) { return "isrc:" + code }
                return "song:" + song.id.rawValue
            case .musicVideo(let video): return "video:" + video.id.rawValue
            default: return nil
            }
        } text: { [$0.title, $0.artistName, $0.albumTitle].compactMap { $0 }.joined(separator: " ") }
    }

    var body: some View {
        List {
            MusicStatus(state: state).listRowBackground(Color.clear)
            if let original, !state.complete {
                if reviewing {
                    review(original)
                } else {
                    Section {
                        if editing {
                            TextField(AppLocalized("Playlist name"), text: $name)
                            TextField(AppLocalized("Description"), text: $details, axis: .vertical)
                                .lineLimit(2...5)
                            Button(AppLocalized("Discard edits")) { reset(original) }
                        } else {
                            if let text = original.playlist.standardDescription, !text.isEmpty {
                                Text(text).font(.subheadline).foregroundStyle(.secondary)
                            }
                            if let url = MusicLibraryService.musicLink(original.playlist.url) {
                                Link(destination: url) { Label(AppLocalized("Open in Music"), systemImage: "arrow.up.right.square") }
                            }
                            NavigationLink {
                                MusicLibraryImportView(ticket: ticket, lines: "", playlist: "",
                                                       existing: original.playlist.name, target: original.playlist)
                            } label: {
                                Label(AppLocalized("Add songs"), systemImage: "text.badge.plus")
                            }
                            Button { editing = true } label: {
                                Label(AppLocalized("Edit playlist"), systemImage: "pencil")
                            }
                        }
                    } footer: {
                        Text(AppLocalized("Psyche can edit playlists it created. Save a copy to keep the original unchanged."))
                    }
                    if !original.editableItems {
                        LibraryNotice(message: MusicProblem.unsafeEntry.localizedDescription)
                    }
                    MusicPlaylistFilters(filter: $filter)
                    let rows = visibleEntries
                    Section(String(format: AppLocalized("%ld songs"), rows.count)) {
                        if rows.isEmpty { Text(AppLocalized("No matches")).foregroundStyle(.secondary) }
                        if editing && filter.active {
                            Text(AppLocalized("Clear filters to reorder the whole playlist."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        ForEach(rows, id: \.element.id) { position, entry in
                            HStack {
                                if editing && original.editableItems {
                                    Button(role: .destructive) {
                                        draft.removeAll { $0.id == entry.id }
                                    } label: {
                                        Image(systemName: "minus.circle.fill").frame(width: 36, height: 44)
                                    }.buttonStyle(.borderless).accessibilityLabel(AppLocalized("Remove from playlist"))
                                }
                                entryLabel(entry, position: position)
                                if !editing && entry.playParameters != nil {
                                    Button {
                                        state.run(ticket) { try await MusicLibraryService.play([entry]) }
                                    } label: {
                                        Image(systemName: "play.fill").frame(width: 44, height: 44)
                                    }.buttonStyle(.borderless).accessibilityLabel(AppLocalized("Play"))
                                }
                            }
                        }
                        .onMove { offsets, position in
                            if editing && !filter.active && original.editableItems {
                                draft.move(fromOffsets: offsets, toOffset: position)
                            }
                        }
                        .moveDisabled(!editing || filter.active || !original.editableItems)
                    }
                }
            }
            if !state.busy && (original == nil || state.message != nil) {
                Button(AppLocalized("Reload playlist")) { load() }
            }
        }
        .disabled(state.busy)
        .environment(\.editMode, .constant(editing && !reviewing && !filter.active ? .active : .inactive))
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) { footer }
        .musicReviewPage(original?.playlist.name ?? playlist.name, state: state, ticket: ticket)
        .onAppear { if !editing { load() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            confirmRemoval = false
            previewID = UUID()
            if !ticket.committing && !removed.isEmpty { reviewing = false }
        }
        .confirmationDialog(AppLocalized("Remove these entries from the playlist?"), isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button(String(format: AppLocalized("Remove %ld entries"), removed.count), role: .destructive) {
                guard phase == .active, !state.busy, reviewing, !copying, !removed.isEmpty else { return }
                ticket.confirmMusicChange(previewID)
                save()
            }
            Button(AppLocalized("Cancel"), role: .cancel) {}
        } message: {
            Text(AppLocalized("Your library songs will stay in Music. Playlist changes may sync to your other devices."))
        }
    }

    @ViewBuilder private var footer: some View {
        if let original, editing && !state.busy && !state.complete {
            if reviewing {
                LibraryAction(title: copying ? AppLocalized("Create copy") : AppLocalized("Save changes"),
                              destructive: !copying && !removed.isEmpty) {
                    if !copying && !removed.isEmpty { confirmRemoval = true }
                    else { save() }
                }
            } else {
                let valid = !title.isEmpty && title.count <= 200 && details.count <= 1000
                VStack(spacing: 0) {
                    if original.editableItems && valid {
                        Button(AppLocalized("Save as a new playlist")) { copying = true; reviewing = true }
                            .font(.subheadline.weight(.medium)).frame(minHeight: 40)
                    }
                    LibraryAction(title: AppLocalized("Review changes"),
                                  enabled: valid && (itemsChanged || metadataChanged)) {
                        previewID = UUID()
                        copying = false
                        reviewing = true
                    }
                }
            }
        }
    }

    @ViewBuilder private func review(_ original: MusicPlaylistSnapshot) -> some View {
        Section(copying ? AppLocalized("Create copy") : AppLocalized("Review changes")) {
            Text(title).font(.headline)
            Text(original.playlist.reviewDetail).font(.footnote).foregroundStyle(.secondary)
            if !details.isEmpty { Text(details).font(.subheadline) }
            Text(String(format: AppLocalized("%ld songs"), draft.count))
            if copying {
                Text(AppLocalized("The original playlist will not change.")).foregroundStyle(.secondary)
            }
            Button(AppLocalized("Back to editing")) { reviewing = false }
        }
        if !copying && !removed.isEmpty {
            Section(AppLocalized("Remove from playlist")) {
                ForEach(removed, id: \.element.id) { index, entry in entryLabel(entry, position: index) }
            }
        }
        Section(AppLocalized("Final order")) {
            ForEach(Array(draft.enumerated()), id: \.element.id) { index, entry in entryLabel(entry, position: index) }
        }
    }

    private func entryLabel(_ entry: Playlist.Entry, position: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(position + 1). \(entry.title)").font(.body.weight(.medium))
            Text([entry.artistName, entry.albumTitle].compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(.secondary).font(.footnote)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func load() {
        state.run(ticket) {
            let value = try await MusicLibraryService.snapshot(playlist.id)
            try Task.checkCancellation()
            reset(value)
            ticket.musicSummary("Opened a playlist containing \(value.entries.count) entries, \(visibleEntries.count) matching the filter. No changes.")
        }
    }

    private func reset(_ snapshot: MusicPlaylistSnapshot) {
        previewID = UUID()
        original = snapshot
        draft = snapshot.entries
        name = snapshot.playlist.name
        details = snapshot.playlist.standardDescription ?? ""
        editing = false
        reviewing = false
        copying = false
    }

    private func save() {
        guard let original, reviewing, !state.complete, !state.busy, phase == .active else { return }
        let token = previewID
        let entries = draft
        let proposed = title
        let description = details
        let replace = itemsChanged
        let dropped = removed.count
        let copy = copying
        state.run(ticket, write: true, cloud: true) {
            let target = try await original.validate()
            try ticket.checkMusicAccess()
            guard reviewing && token == previewID else { throw MusicProblem.interrupted }
            if !copy && dropped > 0 { try ticket.consumeMusicConfirmation(token) }
            guard !replace || original.editableItems else { throw MusicProblem.unsafeEntry }
            do {
                let updated: Playlist
                if copy {
                    updated = try await MusicLibrary.shared.createPlaylist(name: proposed, description: description, items: entries)
                } else if replace {
                    updated = try await MusicLibrary.shared.edit(target, name: proposed, description: description, items: entries)
                } else {
                    updated = try await MusicLibrary.shared.edit(target, name: proposed, description: description)
                }
                guard (copy ? updated.id != target.id : updated.id == target.id),
                      await MusicPlaylistSnapshot.matchesSaved(id: updated.id, name: proposed, details: description,
                                                               entries: entries) else {
                    state.finish(ticket, MusicProblem.uncertain.localizedDescription,
                                 report: "Playlist changes submitted but not verified.", success: false)
                    return
                }
                state.finish(ticket, copy ? AppLocalized("Playlist created.") : AppLocalized("Playlist updated."),
                             report: copy ? "Created a playlist copy with \(entries.count) entries." :
                                "Updated playlist. \(dropped) entries removed, \(entries.count) remain. No library deletion.")
            } catch {
                let notice = copy ? MusicProblem.uncertain.localizedDescription :
                    AppLocalized("Music did not confirm the edit. Check the playlist. Only playlists created by Psyche can be edited.")
                state.finish(ticket, notice, report: "Playlist changes not confirmed.", success: false)
            }
        }
    }
}
