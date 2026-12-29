#if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
import MediaPlayer
import SwiftUI

private struct PinItem: Identifiable, Equatable {
    struct Key: Hashable {
        let kind: String
        let record: UInt64
    }
    let id: Key
    let name: String
    let detail: String

    var icon: String {
        switch id.kind {
        case "song": return MusicSection.songs.symbol
        case "album": return MusicSection.albums.symbol
        case "artist": return MusicSection.artists.symbol
        default: return MusicSection.playlists.symbol
        }
    }
}

private struct PinPosition: Equatable {
    let id: PinItem.Key
    let position: Int64
}

private struct PinChange: Identifiable {
    let id = UUID()
    let item: PinItem
    let action: PSLocalPinAction
    let pins: [PinPosition]
    let destination: Int

    var title: String {
        switch action {
        case .pin: return AppLocalized("Pin in Music")
        case .unpin: return AppLocalized("Unpin from Music")
        case .move: return AppLocalized("Move pin")
        @unknown default: return AppLocalized("Unavailable")
        }
    }
}

private extension LocalMusicLibrary {
    func pinPositions() async throws -> [PinPosition] {
        try authorize()
        let values: [PSLocalPin]? = await withCheckedContinuation { continuation in
            PSReadLocalPins { continuation.resume(returning: $0) }
        }
        try authorize()
        guard let values else { throw MusicProblem.unsupported }
        let rows = values.map { value in
            PinPosition(id: .init(kind: value.kind, record: value.recordID), position: value.position)
        }
        guard Set(rows.map(\.id)).count == rows.count,
              Set(rows.map(\.position)).count == rows.count else { throw MusicProblem.incomplete }
        return rows.sorted { $0.position < $1.position }
    }

    func pinChoices() throws -> [PinItem.Key: PinItem] {
        try authorize()
        guard let items = MPMediaQuery.songs().items else { throw MusicProblem.incomplete }
        var result: [PinItem.Key: PinItem] = [:]
        func add(_ kind: String, _ record: UInt64, _ name: String?, _ detail: String) {
            guard record != 0, let name, !name.isEmpty else { return }
            let key = PinItem.Key(kind: kind, record: record)
            result[key] = PinItem(id: key, name: name, detail: detail)
        }
        for item in items where item.mediaType.contains(.music) {
            try Task.checkCancellation()
            let artist = item.artist ?? ""
            add("song", item.persistentID, item.title, [artist, item.albumTitle ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
            add("album", item.albumPersistentID, item.albumTitle, item.albumArtist ?? artist)
            add("artist", item.artistPersistentID, item.artist, MusicSection.artists.title)
        }
        for playlist in try regularPlaylists() {
            add("playlist", playlist.id, playlist.name, playlist.detail)
        }
        return result
    }

    func submitPin(_ plan: PinChange, ticket: LibraryReviewTicket) async throws -> Bool {
        guard try await pinPositions() == plan.pins, try pinChoices()[plan.item.id] == plan.item else {
            throw MusicProblem.changed
        }
        let key = plan.item.id
        let before = plan.pins.map(\.id)
        var expected = before
        let target: Int64
        switch plan.action {
        case .pin:
            guard !before.contains(key) else { throw MusicProblem.changed }
            target = 0
        case .unpin:
            guard let from = before.firstIndex(of: key) else { throw MusicProblem.changed }
            expected.remove(at: from)
            target = 0
        case .move:
            guard let from = before.firstIndex(of: key), before.indices.contains(plan.destination),
                  from != plan.destination else { throw MusicProblem.changed }
            expected.remove(at: from)
            expected.insert(key, at: plan.destination)
            target = plan.pins[plan.destination].position
        @unknown default: throw MusicProblem.unsupported
        }
        try await ticket.consumeMusicConfirmation(plan.id)
        try authorize()
        guard PSChangeLocalPin(plan.action, key.kind, key.record, target) else { return false }
        for delay in [350, 650, 1200, 2500, 4000] {
            guard (try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000)) != nil else { return false }
            if PSLocalModelBusy() { continue }
            guard let after = try? await pinPositions().map(\.id) else { return false }
            if plan.action == .pin {
                if after.contains(key), after.filter({ $0 != key }) == before { return true }
            } else if after == expected { return true }
        }
        return false
    }
}

struct LocalMusicPins: View {
    @ObservedObject var ticket: LibraryReviewTicket
    @StateObject private var state = MusicReviewState()
    @Environment(\.scenePhase) private var phase
    @State private var query: String
    @State private var category = "song"
    @State private var pins: [PinPosition] = []
    @State private var choices: [PinItem.Key: PinItem] = [:]
    @State private var matches: [PinItem] = []
    @State private var review: PinChange?
    @State private var asking = false
    @State private var ready = false
    @State private var searchID = UUID()

    init(ticket: LibraryReviewTicket, query: String) {
        self.ticket = ticket
        _query = State(initialValue: query)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                MusicStatus(state: state)
                if let review {
                    preview(review)
                } else if !state.busy && !state.complete {
                    if ready {
                        current
                        Divider()
                        picker
                    } else {
                        Button(AppLocalized("Refresh")) { load() }
                    }
                }
            }.padding(16).disabled(state.busy)
        }
        .scrollDismissesKeyboard(.interactively)
        .id(review?.id)
        .musicReviewPage(MusicSection.pins.title, state: state, ticket: ticket)
        .onAppear { if !ready { load() } }
        .onChange(of: phase) { value in
            if value != .active && !ticket.committing {
                asking = false
                review = nil
            }
        }
        .alert(AppLocalized("Unpin from Music"), isPresented: $asking, presenting: review) { plan in
            Button(AppLocalized("Cancel"), role: .cancel) {}
            Button(plan.title, role: .destructive) { submit(plan) }
        } message: { plan in
            Text(String(format: AppLocalized("Unpin “%@”? The item will stay in your library."), plan.item.name))
        }
    }

    @ViewBuilder private var current: some View {
        Text(MusicSection.pins.title).font(.headline)
        ForEach(Array(pins.enumerated()), id: \.element.id) { index, pin in
            if let item = choices[pin.id] {
                Menu {
                    if pins.count > 1 {
                        ForEach(pins.indices, id: \.self) { offset in
                            if offset != index {
                                Button(String(format: AppLocalized("New position: %ld"), offset + 1)) {
                                    review = PinChange(item: item, action: .move, pins: pins, destination: offset)
                                }
                            }
                        }
                    }
                    Button(AppLocalized("Unpin from Music"), role: .destructive) {
                        review = PinChange(item: item, action: .unpin, pins: pins, destination: index)
                    }
                } label: {
                    MusicNavigationRow(title: "\(index + 1). \(item.name)", icon: item.icon, detail: item.detail)
                }.buttonStyle(.plain)
            } else {
                Text(AppLocalized("Unavailable")).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var picker: some View {
        Text(AppLocalized("Pin in Music")).font(.headline)
        Picker(AppLocalized("Browse"), selection: $category) {
            Text(MusicSection.songs.title).tag("song")
            Text(MusicSection.albums.title).tag("album")
            Text(MusicSection.artists.title).tag("artist")
            Text(MusicSection.playlists.title).tag("playlist")
        }.pickerStyle(.segmented).onChange(of: category) { _ in refreshSearch() }
        MusicQueryField(query: $query).onChange(of: query) { _ in refreshSearch() }
            .task(id: searchID) {
                let values = choices
                let excluded = Set(pins.map(\.id))
                let search = MusicSearchTerms(query)
                let kind = category
                let found = await Self.filter(values, ignoring: excluded, search: search, kind: kind)
                if !Task.isCancelled { matches = found }
            }
        ForEach(matches) { item in
            Button {
                review = PinChange(item: item, action: .pin, pins: pins, destination: 0)
            } label: {
                MusicNavigationRow(title: item.name, icon: item.icon, detail: item.detail)
            }.buttonStyle(.plain)
        }
    }

    nonisolated private static func filter(_ values: [PinItem.Key: PinItem], ignoring: Set<PinItem.Key>,
                                           search: MusicSearchTerms, kind: String) async -> [PinItem] {
        values.values.filter {
            !Task.isCancelled && $0.id.kind == kind && !ignoring.contains($0.id) && search.matches($0.name + " " + $0.detail)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func refreshSearch() {
        matches = []
        searchID = UUID()
    }

    private func preview(_ plan: PinChange) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(plan.item.name).font(.headline)
            Text(plan.item.detail).font(.subheadline).foregroundStyle(.secondary)
            if plan.action == .move {
                Text(String(format: AppLocalized("New position: %ld"), plan.destination + 1))
            }
            Text(AppLocalized("With Sync Library, changes may affect all your devices.")).font(.footnote)
            Button(AppLocalized("Back to selection")) { review = nil }
            LibraryAction(title: plan.title, symbol: plan.action == .unpin ? "pin.slash" : "pin") {
                if plan.action == .unpin { asking = true } else { submit(plan) }
            }
        }.libraryCard()
    }

    private func load() {
        state.run(ticket) {
            let positions = try await LocalMusicLibrary.shared.pinPositions()
            let items = try await LocalMusicLibrary.shared.pinChoices()
            try Task.checkCancellation()
            pins = positions
            choices = items
            ready = true
            refreshSearch()
            ticket.musicSummary("Opened \(positions.count) device pins. No changes.")
        }
    }

    private func submit(_ change: PinChange) {
        guard phase == .active, change.id == review?.id, !state.busy, !state.complete else { return }
        ticket.confirmMusicChange(change.id)
        state.run(ticket, write: true) {
            guard review?.id == change.id else { throw MusicProblem.changed }
            state.progress = AppLocalized("Checking changes in Music…")
            let verified = try await LocalMusicLibrary.shared.submitPin(change, ticket: ticket)
            state.finish(ticket, verified ? AppLocalized("Pins updated.") : MusicProblem.uncertain.localizedDescription,
                         report: verified ? "Verified one pin change. No library deletion." : "Pin change unconfirmed.", success: verified)
            review = nil
        }
    }
}
#endif
