import MusicKit
import SwiftUI

struct MusicFoldersView: View {
    @ObservedObject var ticket: LibraryReviewTicket
    var parent: MusicCloudLibrary.Node?
    @State private var query: String
    @StateObject private var state = MusicReviewState()
    @State private var nodes = [MusicCloudLibrary.Node]()

    init(ticket: LibraryReviewTicket, parent: MusicCloudLibrary.Node? = nil, query: String = "") {
        self.ticket = ticket
        self.parent = parent
        _query = State(initialValue: query)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                MusicQueryField(query: $query)
                if parent?.isFolder != false {
                    HStack {
                        createLink(folder: true)
                        createLink(folder: false)
                    }
                }
                MusicStatus(state: state)
                let matches = nodes.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
                if !state.busy && matches.isEmpty {
                    Text(AppLocalized("No matches")).foregroundStyle(.secondary)
                    Button(AppLocalized("Refresh")) { load() }
                }
                ForEach(Array(matches.enumerated()), id: \.offset) { _, node in
                    if node.isFolder || node.type == "library-playlists" {
                        NavigationLink { MusicFoldersView(ticket: ticket, parent: node) } label: {
                            MusicNavigationRow(title: node.name, icon: node.isFolder ? "folder" : "music.note.list",
                                               detail: node.attributes?.canEdit == false ? AppLocalized("Read only") : "")
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(node.name).font(.body.weight(.medium))
                            if let artist = node.attributes?.artistName { Text(artist).font(.footnote).foregroundStyle(.secondary) }
                        }.padding(.vertical, 6)
                    }
                }
            }.buttonStyle(.plain).padding(16)
        }
        .musicReviewPage(parent?.name ?? MusicSection.folders.title, state: state, ticket: ticket)
        .scrollDismissesKeyboard(.interactively)
        .onAppear { load() }
        .refreshable { load() }
    }

    private func createLink(folder: Bool) -> some View {
        let page = folder ? MusicSection.newFolder : .newPlaylist
        return NavigationLink {
            MusicCreateView(ticket: ticket, isFolder: folder, parent: parent)
        } label: {
            Label(page.title, systemImage: page.symbol).font(.subheadline.weight(.medium))
                .multilineTextAlignment(.center).padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 46)
                .floatingGlassControl(in: Capsule())
        }
    }

    private func load() {
        state.run(ticket, cloud: true) {
            let result = try await MusicCloudLibrary.children(parent)
            try Task.checkCancellation()
            nodes = result
            ticket.musicSummary("Opened \(result.count) items. No changes.")
        }
    }
}

struct MusicCreateView: View {
    @ObservedObject var ticket: LibraryReviewTicket
    let isFolder: Bool
    var parent: MusicCloudLibrary.Node?
    @StateObject private var state = MusicReviewState()
    @State private var name: String
    @State private var details = ""

    init(ticket: LibraryReviewTicket, isFolder: Bool, parent: MusicCloudLibrary.Node? = nil, suggestedName: String = "") {
        self.ticket = ticket
        self.isFolder = isFolder
        self.parent = parent
        _name = State(initialValue: suggestedName)
    }

    private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                MusicStatus(state: state)
                if !state.complete {
                    VStack(alignment: .leading, spacing: 16) {
                        Label(parent?.name ?? AppLocalized("Library"), systemImage: "folder")
                            .font(.subheadline).foregroundStyle(.secondary)
                        TextField(isFolder ? AppLocalized("Folder name") : AppLocalized("Playlist name"), text: $name)
                        if !isFolder {
                            Divider()
                            TextField(AppLocalized("Description"), text: $details, axis: .vertical)
                                .lineLimit(2...5)
                        }
                    }.libraryCard().disabled(state.busy)
                }
            }.padding(16)
        }
        .safeAreaInset(edge: .bottom) {
            if !state.complete {
                LibraryAction(title: isFolder ? AppLocalized("Create folder") : AppLocalized("Create playlist"),
                              symbol: "plus", enabled: !state.busy && !title.isEmpty && title.count <= 200 && details.count <= 1000) {
                    create()
                }
            }
        }
        .musicReviewPage(isFolder ? MusicSection.newFolder.title : MusicSection.newPlaylist.title, state: state, ticket: ticket)
    }

    private func create() {
        let requestedName = title
        let description = details
        state.run(ticket, write: true, cloud: true) {
            do {
                if isFolder || parent != nil {
                    _ = try await MusicCloudLibrary.create(requestedName, description: description, folder: isFolder, in: parent)
                } else {
                    let created = try await MusicLibrary.shared.createPlaylist(name: requestedName, description: description)
                    guard created.name == requestedName else { throw MusicProblem.uncertain }
                }
                state.finish(ticket, isFolder ? AppLocalized("Folder created.") : AppLocalized("Playlist created."),
                             report: isFolder ? "Created one playlist folder." : "Created one empty playlist.")
            } catch {
                state.finish(ticket, MusicProblem.uncertain.localizedDescription,
                             report: "Creation not confirmed. Check Music.", success: false)
            }
        }
    }
}
