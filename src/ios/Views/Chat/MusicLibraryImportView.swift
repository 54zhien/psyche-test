import SwiftUI
import MusicKit
import PhotosUI
import UniformTypeIdentifiers

@MainActor
private final class MusicImportModel: ObservableObject {
    let ticket: LibraryReviewTicket
    @Published var source: String
    @Published var entries = [MusicImportLine]()
    @Published var index = MusicImportIndex()
    @Published var busy: String?
    @Published var message: String?
    @Published var denied = false
    @Published var progress: Double?
    @Published var imported = Set<MusicItemID>()
    @Published var failed = Set<MusicItemID>()
    @Published var pendingSync = Set<MusicItemID>()
    @Published var completed = false
    @Published var confirmed = false
    private var job: Task<Void, Never>?
    private var generation = UUID()

    init(ticket: LibraryReviewTicket, lines: String) {
        self.ticket = ticket
        source = lines
    }

    var selected: [Song] {
        var seen = MusicImportIndex()
        return entries.compactMap { entry in
            guard entry.selected, entry.isAvailable, let song = entry.song, !seen.contains(song) else { return nil }
            seen.insert(song)
            return song
        }
    }

    var pending: [Song] { selected.filter { pendingSync.contains($0.id) || !index.contains($0) } }
    var canSubmit: Bool {
        !completed && busy == nil && !pending.isEmpty
    }

    func stop() {
        generation = UUID()
        job?.cancel()
        job = nil
        busy = nil
        progress = nil
    }

    func append(_ content: @escaping () async throws -> String) {
        run(AppLocalized("Reading list…")) { model in
            let text = try await content()
            try Task.checkCancellation()
            if !model.source.isEmpty && !model.source.hasSuffix("\n") { model.source += "\n" }
            model.source += text
            model.message = AppLocalized("Check the text and keep one song per line before matching.")
        }
    }

    func match() {
        run(AppLocalized("Checking Apple Music…")) { model in
            let lines = try MusicImportSource.lines(model.source)
            guard model.ticket.sessionIsCurrent(), ExternalEntryGate.accessible,
                  !model.ticket.closed, !model.ticket.cancelled else { throw MusicProblem.interrupted }
            try await MusicImportSource.authorize()
            try model.ticket.checkMusicAccess()
            async let library = MusicLibraryService.previewIndex()
            model.busy = AppLocalized("Matching songs…")
            let result = try await MusicImportSource.resolveBatch(lines) { progress in
                try model.ticket.checkMusicAccess()
                model.progress = progress
            }
            let index = try await library
            try model.ticket.checkMusicAccess()
            model.index = index
            model.entries = result
            let matches = result.filter(\.isAvailable).count
            model.ticket.musicSummary("Matched \(matches) of \(result.count) rows for review. No changes.",
                                      success: matches > 0)
        }
    }

    private func record(confirmed: Bool, added: Int) {
        let unavailable = entries.filter { !$0.isAvailable }.count
        let failures = failed.count
        let result = confirmed ? "Confirmed selected changes." : "Some or all changes are unconfirmed."
        ticket.record("\(result) \(entries.count) rows, \(unavailable) unavailable, \(added) confirmed library additions, \(pendingSync.count) pending sync, \(failures) failed. Do not retry or infer other changes.", success: confirmed)
    }

    func submit(confirmed additions: [Song]) {
        guard canSubmit, !ticket.cancelled, !additions.isEmpty else { return }
        let confirmedIDs = Set(additions.map(\.id))
        do { try ticket.beginMusicWrite() }
        catch { message = error.localizedDescription; return }
        run(AppLocalized("Adding to library…")) { model in
            defer { model.ticket.endMusicWrite() }
            model.failed.removeAll()
            try await MusicImportSource.authorize()
            try model.ticket.checkMusicAccess()
            let fresh = try await MusicImportIndex.read()
            try model.ticket.checkMusicAccess()
            model.index = fresh
            let verified = Set(model.entries.compactMap(\.song).filter(fresh.containsVersion).map(\.id))
            model.imported.formIntersection(verified)
            model.imported.formUnion(model.pendingSync.intersection(verified))
            model.pendingSync.subtract(verified)
            guard Set(model.pending.map(\.id)) == confirmedIDs else {
                model.message = AppLocalized("Your library changed. Review the updated selection. No songs were added.")
                model.ticket.record("Library changed. Review the refreshed selection. No songs added.", success: false)
                return
            }
            var confirmed = false
            var added = 0
            defer { model.record(confirmed: confirmed, added: added) }
            let byID = Dictionary(uniqueKeysWithValues: additions.map { ($0.id, $0) })
            try await MusicCloudLibrary.addToLibrary(additions.map(MusicCatalogItem.song),
                                                      check: model.ticket.checkMusicAccess) { id, status in
                switch status {
                case .verified:
                    guard let song = byID[id] else { return }
                    model.pendingSync.remove(id)
                    model.index.insert(song)
                    model.imported.insert(song.id)
                    added += 1
                case .pendingSync:
                    model.pendingSync.insert(id)
                case .failed:
                    model.pendingSync.remove(id)
                    model.failed.insert(id)
                }
                model.progress = Double(added + model.failed.count + model.pendingSync.intersection(confirmedIDs).count)
                    / Double(additions.count)
            }
            guard model.failed.isEmpty else {
                model.message = String(format: AppLocalized("Added %ld. Failed %ld. You can retry the remaining songs."), added, model.failed.count)
                return
            }
            guard added == additions.count, model.pendingSync.isDisjoint(with: confirmedIDs) else {
                model.message = AppLocalized("Some songs are still syncing. Check Music before trying again.")
                return
            }
            try model.ticket.checkMusicAccess()
            confirmed = true
            model.confirmed = true
            model.completed = true
            model.message = String(format: AppLocalized("Added %ld songs to your library."), model.imported.count)
        }
    }

    func edit() {
        entries.removeAll()
        message = nil
        imported.removeAll()
        failed.removeAll()
        pendingSync.removeAll()
    }

    private func run(_ title: String, work: @escaping (MusicImportModel) async throws -> Void) {
        stop()
        let token = generation
        denied = false
        message = nil
        busy = title
        job = Task {
            do {
                try await work(self)
            } catch is CancellationError {
            } catch {
                guard generation == token else { return }
                denied = MusicAuthorization.currentStatus == .denied || MusicAuthorization.currentStatus == .restricted
                message = error.localizedDescription
            }
            if generation == token {
                busy = nil
                progress = nil
                job = nil
            }
        }
    }
}

struct MusicLibraryImportView: View {
    @StateObject private var model: MusicImportModel
    @ObservedObject private var ticket: LibraryReviewTicket
    @State private var screenshot: PhotosPickerItem?
    @State private var pickingFile = false
    @State private var versionPicker: MusicImportLine?
    @State private var onlyUnresolved = false
    @State private var destination: MusicImportDestination
    @State private var choosePlaylist = false
    private let proposedName: String
    private let existing: String
    private let target: Playlist?
    @FocusState private var editing: Bool

    init(ticket: LibraryReviewTicket, lines: String, playlist: String, existing: String = "", target: Playlist? = nil,
         destination: MusicImportDestination? = nil) {
        self.ticket = ticket
        proposedName = playlist
        self.existing = existing
        self.target = target
        let defaultMode: MusicImportDestination = target != nil || !existing.isEmpty || !playlist.isEmpty ? .playlist : .library
        _destination = State(initialValue: destination ?? defaultMode)
        _model = StateObject(wrappedValue: MusicImportModel(ticket: ticket, lines: lines))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if let busy = model.busy {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(busy).font(.headline)
                            Spacer()
                            if !ticket.committing { Button(AppLocalized("Stop")) { model.stop() } }
                        }
                        if let progress = model.progress { ProgressView(value: progress) }
                        else { ProgressView() }
                    }.libraryCard()
                }
                if let message = model.message {
                    LibraryNotice(message: message, settings: model.denied, icon: model.confirmed ? "checkmark.circle" : "info.circle")
                        .libraryCard()
                }
                if model.entries.isEmpty {
                    editor.disabled(model.busy != nil)
                } else {
                    review.disabled(model.busy != nil || model.completed)
                }
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(AppLocalized("Import songs"))
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { footer }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.plainText, .commaSeparatedText, .tabSeparatedText]) { result in
            switch result {
            case .success(let url): model.append { try await MusicImportSource.readTextFile(url) }
            case .failure(let error): model.message = error.localizedDescription
            }
        }
        .onChange(of: screenshot) { item in
            guard let item else { return }
            screenshot = nil
            model.append {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw MusicImportSource.Issue.unreadable
                }
                return try await MusicImportSource.recognize(data)
            }
        }
        .sheet(item: $versionPicker) { row in versionChoices(row) }
        .sheet(isPresented: $choosePlaylist) {
            MusicPlaylistTargetView(ticket: ticket, songs: model.selected, search: existing, target: target,
                                    proposedName: proposedName, destination: destination, libraryAdditions: model.pending) { notice, confirmed in
                model.completed = true
                model.confirmed = confirmed
                model.message = notice
            }
        }
        .onDisappear { if !ticket.committing { model.stop() } }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(AppLocalized("Song list")).font(.headline)
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    if model.source.isEmpty {
                        Text(AppLocalized("Paste one song per line or an Apple Music song, album or playlist link."))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8).padding(.horizontal, 5)
                    }
                    TextEditor(text: $model.source)
                        .scrollContentBackground(.hidden)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($editing)
                        .frame(minHeight: 154, idealHeight: 182)
                }
                Divider()
                HStack(spacing: 20) {
                    PhotosPicker(selection: $screenshot, matching: .images) {
                        Label(AppLocalized("Screenshot"), systemImage: "text.viewfinder")
                    }
                    Button { pickingFile = true } label: {
                        Label(AppLocalized("Text file"), systemImage: "doc")
                    }
                    Spacer(minLength: 0)
                    if !model.source.isEmpty {
                        Button { model.source = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel(AppLocalized("Clear"))
                    }
                }
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 36)
            }.libraryCard()
            playlistField
            LibraryNotice(message: AppLocalized("Screenshots are read on this device. Matching sends the edited list to Apple Music. Review the results before anything is added."), icon: "hand.raised")
        }
    }

    private var playlistField: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(AppLocalized("Destination"), selection: $destination) {
                ForEach(MusicImportDestination.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }.pickerStyle(.segmented)
            if destination != .library {
                if let target {
                    Text(target.name).font(.headline)
                    Text(target.reviewDetail).font(.footnote).foregroundStyle(.secondary)
                } else if !proposedName.isEmpty {
                    Label(proposedName, systemImage: "text.badge.plus")
                } else if !existing.isEmpty {
                    Label(existing, systemImage: "magnifyingglass")
                } else {
                    Text(AppLocalized("Choose or create a playlist after reviewing the matches."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }.libraryCard()
    }

    @ViewBuilder private var review: some View {
        let selected = model.selected.count
        let additions = model.pending.count
        let needsReview = model.entries.filter { !$0.selected || !$0.isAvailable }.count
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(String(format: AppLocalized("%ld selected · %ld new"), selected, additions))
                    .font(.headline).monospacedDigit()
                Spacer()
                Button(AppLocalized("Edit list")) { onlyUnresolved = false; model.edit() }
                    .font(.subheadline.weight(.medium))
            }
            Text(destination == .library ? AppLocalized("Songs already in your library and repeated recordings are skipped.") : AppLocalized("Tracks already in the playlist will be skipped."))
                .font(.footnote).foregroundStyle(.secondary)
            if needsReview > 0 || onlyUnresolved {
                Toggle(String(format: AppLocalized("Only to review (%ld)"), needsReview), isOn: $onlyUnresolved)
                    .font(.subheadline)
            }
        }.libraryCard()
        playlistField
        ForEach($model.entries) { $row in
            if !onlyUnresolved || !row.selected || !row.isAvailable {
                matchRow($row)
            }
        }
    }

    private func matchRow(_ binding: Binding<MusicImportLine>) -> some View {
        let row = binding.wrappedValue
        return HStack(spacing: 11) {
            if let song = row.song {
                Button {
                    binding.wrappedValue.selected.toggle()
                } label: {
                    Image(systemName: row.selected ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(row.selected ? PsycheColors.messageHighlight : PsycheColors.textSecondary)
                        .frame(width: 34, height: 44)
                }
                .disabled(!row.isAvailable)
                .accessibilityLabel(Text(song.title))
                .accessibilityAddTraits(row.selected ? .isSelected : [])
                Button {
                    if row.options.count > 1 { versionPicker = row }
                    else if row.isAvailable { binding.wrappedValue.selected.toggle() }
                } label: {
                    HStack(spacing: 10) {
                        MusicMatchTitle(song: song)
                        if row.options.count > 1 {
                            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                        }
                    }.contentShape(Rectangle())
                }
            } else {
                Image(systemName: "questionmark.circle").font(.title3)
                Text(row.input).font(.body.weight(.medium))
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .musicReviewCard(row: row, status: status(row))
    }

    private func status(_ row: MusicImportLine) -> String? {
        guard let song = row.song else { return row.note }
        if model.failed.contains(song.id) { return AppLocalized("Could not add. Try again.") }
        if model.pendingSync.contains(song.id) { return AppLocalized("Waiting for library sync") }
        if !row.isAvailable { return AppLocalized("Unavailable in your region") }
        if model.index.contains(song) {
            return model.imported.contains(song.id) ? AppLocalized("Added to library") : AppLocalized("Already in library")
        }
        return row.note
    }

    private func versionChoices(_ row: MusicImportLine) -> some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text(row.input).font(.subheadline).foregroundStyle(.secondary)
                    ForEach(Array(row.options.enumerated()), id: \.offset) { index, song in
                        Button {
                            guard let i = model.entries.firstIndex(where: { $0.id == row.id }) else { return }
                            model.entries[i].index = index
                            model.entries[i].selected = true
                            model.entries[i].note = nil
                            versionPicker = nil
                        } label: {
                            HStack(spacing: 12) {
                                MusicMatchTitle(song: song)
                                if index == row.index && row.selected { Image(systemName: "checkmark") }
                            }.libraryCard()
                        }
                        .buttonStyle(.plain)
                        .disabled(song.playParameters == nil)
                    }
                }.padding(16)
            }
            .navigationTitle(AppLocalized("Choose a version"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalized("Cancel")) { versionPicker = nil }
                }
            }
        }.psycheEditorPresentation()
    }

    @ViewBuilder private var footer: some View {
        if model.busy == nil && !model.completed {
            if model.entries.isEmpty {
                LibraryAction(title: AppLocalized("Match songs"), symbol: "magnifyingglass",
                              enabled: !model.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    editing = false
                    model.match()
                }
            } else if destination != .library {
                LibraryAction(title: AppLocalized("Choose playlist"), symbol: "music.note.list", enabled: !model.selected.isEmpty) {
                    editing = false
                    choosePlaylist = true
                }
            } else {
                let additions = model.pending
                let title = String(format: AppLocalized("Add %ld to library"), additions.count)
                LibraryAction(title: title, symbol: "plus", enabled: model.canSubmit) {
                    editing = false
                    model.submit(confirmed: additions)
                }
            }
        }
    }
}

struct MusicMatchTitle: View {
    let song: Song

    var body: some View {
        HStack(spacing: 11) {
            if let art = song.artwork {
                ArtworkImage(art, width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(song.title).font(.body.weight(.medium)).lineLimit(2)
                Text([song.artistName, song.albumTitle].compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }.multilineTextAlignment(.leading)
    }
}

private extension View {
    func musicReviewCard(row: MusicImportLine, status: String?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if row.song != nil, row.input != row.song?.title {
                Text(row.input).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            self
            if let status { Text(status).font(.footnote.weight(.medium)).foregroundStyle(.secondary) }
        }.libraryCard()
    }
}
