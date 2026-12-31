#if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
import ImageIO
import MediaPlayer
import PhotosUI
import SwiftUI

private struct DevicePlaylist: Identifiable, Equatable {
    let list: LocalMusicList
    let folder: Bool
    let parent: UInt64?
    let cloudID: String?
    let deletable: Bool
    var id: UInt64 { list.id }

    init(_ value: MPMediaPlaylist) {
        list = LocalMusicList(value)
        folder = PSLocalFolder(value)
        parent = PSLocalParent(value)?.uint64Value
        cloudID = PSLocalCloudID(value)
        deletable = PSLocalCanDeleteFolder(value)
    }
}

private struct FolderChange: Identifiable {
    let id = UUID()
    let source: DevicePlaylist
    let destination: DevicePlaylist?
    let cover: UIImage?
    let tracks: [UInt64]
}

private extension LocalMusicLibrary {
    func organizer(_ section: MusicSection) throws -> [DevicePlaylist] {
        let items = try playlists().compactMap { playlist -> DevicePlaylist? in
            if PSLocalFolder(playlist) {
                guard section != .playlistCover, playlist.name?.isEmpty == false else { return nil }
                let node = DevicePlaylist(playlist)
                guard node.cloudID != "p.playlistsroot" else { return nil }
                if section == .deleteFolder && (!node.deletable || node.cloudID == nil || node.list.count != 0) {
                    return nil
                }
                return node
            }
            guard section != .deleteFolder, PSLocalCanOrganize(playlist) else { return nil }
            return DevicePlaylist(playlist)
        }
        guard Set(items.map(\.id)).count == items.count else { throw MusicProblem.incomplete }
        return items.sorted { $0.list.name.localizedStandardCompare($1.list.name) == .orderedAscending }
    }

    private func organizerItem(_ expected: DevicePlaylist) throws -> MPMediaPlaylist {
        let all = try playlists()
        let matches = all.filter { $0.persistentID == expected.id }
        guard matches.count == 1, let value = matches.first, DevicePlaylist(value) == expected,
              expected.folder || PSLocalCanOrganize(value), value.items.count == expected.list.count else {
            throw MusicProblem.changed
        }
        return value
    }

    private func checkEmpty(_ source: DevicePlaylist) async throws {
        guard source.folder, source.deletable, source.list.count == 0, let cloudID = source.cloudID else {
            throw MusicProblem.unsupported
        }
        try await MusicCloudLibrary.verifyEmptyFolder(id: cloudID, name: source.list.name)
        let lists = try playlists()
        guard lists.filter({ PSLocalCloudID($0) == cloudID }).map(\.persistentID) == [source.id],
              !lists.contains(where: { PSLocalParent($0)?.uint64Value == source.id }) else {
            throw MusicProblem.changed
        }
    }

    func inspect(_ source: DevicePlaylist, destination: DevicePlaylist?, cover: UIImage?) async throws -> FolderChange {
        if source.folder {
            guard destination == nil, cover == nil else { throw MusicProblem.changed }
            try await checkEmpty(source)
        } else if let destination {
            guard destination.folder, source.id != destination.id, source.parent != destination.id,
                  cover == nil else { throw MusicProblem.changed }
            _ = try organizerItem(destination)
        } else if cover == nil { throw MusicProblem.unavailable }
        let current = try organizerItem(source)
        return FolderChange(source: source, destination: destination, cover: cover,
                            tracks: current.items.map(\.persistentID))
    }

    func submitFolderChange(_ plan: FolderChange, ticket: LibraryReviewTicket) async throws -> Bool {
        try await applyFolderChange(plan, ticket: ticket)
    }

    func applyFolderChange(_ plan: FolderChange, ticket: LibraryReviewTicket?) async throws -> Bool {
        let source = plan.source
        if source.folder { try await checkEmpty(source) }
        let remaining = source.folder ? Set(try playlists().map(\.persistentID)).subtracting([source.id]) : []
        let folder = try plan.destination.map { try organizerItem($0) }
        let live = try organizerItem(source)
        guard live.items.map(\.persistentID) == plan.tracks else { throw MusicProblem.changed }
        if let ticket { try await ticket.consumeMusicConfirmation(plan.id) }
        else { try await MusicWriteCoordinator.check() }
        try authorize()
        if let image = plan.cover {
            return PSLocalSetCover(live, image)
        }
        if let folder {
            guard PSLocalMovePlaylist(live, folder) else { return false }
        } else {
            guard source.folder, PSLocalDeleteFolder(live) else { return false }
        }
        return await observe {
            guard !PSLocalModelBusy() else { return false }
            let items = try playlists()
            if let destination = plan.destination {
                guard let value = items.first(where: { $0.persistentID == source.id }) else { return false }
                return PSLocalParent(value)?.uint64Value == destination.id && value.items.map(\.persistentID) == plan.tracks
            }
            return remaining.isSubset(of: Set(items.map(\.persistentID))) &&
                !items.contains { $0.persistentID == source.id || PSLocalCloudID($0) == source.cloudID }
        }
    }

    func artwork(_ data: Data) throws -> UIImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1200
              ] as CFDictionary) else { throw MusicImportSource.Issue.unreadable }
        let side = min(bitmap.width, bitmap.height)
        let crop = CGRect(x: (bitmap.width - side) / 2, y: (bitmap.height - side) / 2, width: side, height: side)
        guard let square = bitmap.cropping(to: crop) else { throw MusicProblem.unavailable }
        return UIImage(cgImage: square)
    }
}

extension LocalMusicLibrary {
    func headlessMovePlaylist(persistentID: UInt64, folderID: UInt64, reviewed: MusicReadSet) async throws {
        let source = DevicePlaylist(try exactPlaylist(persistentID))
        let folder = DevicePlaylist(try exactPlaylist(folderID))
        guard !source.folder, folder.folder, folder.cloudID != "p.playlistsroot" else { throw MusicProblem.unsupported }
        try reviewed.require(.playlist(String(persistentID), source.list.name))
        try reviewed.require(.playlist(String(folderID), folder.list.name))
        let plan = try await inspect(source, destination: folder, cover: nil)
        guard try await applyFolderChange(plan, ticket: nil) else { throw MusicProblem.uncertain }
    }

    func headlessDeleteEmptyFolder(folderID: UInt64, reviewed: MusicReadSet) async throws {
        let folder = DevicePlaylist(try exactPlaylist(folderID))
        guard folder.folder else { throw MusicProblem.unsupported }
        try reviewed.require(.playlist(String(folderID), folder.list.name))
        let plan = try await inspect(folder, destination: nil, cover: nil)
        guard try await applyFolderChange(plan, ticket: nil) else { throw MusicProblem.uncertain }
    }
}

struct LocalMusicFolders: View {
    @ObservedObject var ticket: LibraryReviewTicket
    let section: MusicSection
    @Environment(\.scenePhase) private var phase
    @StateObject private var state = MusicReviewState()
    @State private var query: String
    @State private var items = [DevicePlaylist]()
    @State private var selected: DevicePlaylist?
    @State private var destination: DevicePlaylist?
    @State private var photo: PhotosPickerItem?
    @State private var image: UIImage?
    @State private var plan: FolderChange?
    @State private var asking = false

    init(ticket: LibraryReviewTicket, section: MusicSection, query: String) {
        self.ticket = ticket
        self.section = section
        _query = State(initialValue: query)
    }

    private var deleting: Bool { section == .deleteFolder }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                MusicStatus(state: state)
                if !state.complete {
                    if let plan {
                        preview(plan)
                    } else if let selected {
                        chosen(selected)
                    } else {
                        if deleting {
                            LibraryNotice(message: AppLocalized("Only empty folders verified on this device and in your synced library can be deleted."))
                        }
                        MusicQueryField(query: $query)
                        let rows = items.filter { $0.folder == deleting && (query.isEmpty || $0.list.name.localizedStandardContains(query)) }
                        if !state.busy && rows.isEmpty {
                            Text(AppLocalized("No matches")).foregroundStyle(.secondary)
                            Button(AppLocalized("Refresh")) { load() }
                        }
                        ForEach(rows) { item in
                            Button { selected = item } label: {
                                MusicNavigationRow(title: item.list.name, icon: deleting ? "folder" : "music.note.list",
                                                   detail: item.list.detail)
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }.padding(16).disabled(state.busy)
        }
        .id(plan?.id)
        .safeAreaInset(edge: .bottom) { footer }
        .musicReviewPage(section.title, state: state, ticket: ticket)
        .onAppear { if items.isEmpty && !state.busy { load() } }
        .onChange(of: photo) { item in
            image = nil
            guard let item else { return }
            state.run(ticket) {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw MusicProblem.unavailable }
                let cover = try await LocalMusicLibrary.shared.artwork(data)
                try Task.checkCancellation()
                if item == photo { image = cover }
            }
        }
        .onChange(of: phase) { value in
            if value != .active {
                asking = false
                if !ticket.committing { plan = nil }
            }
        }
        .alert(AppLocalized("Confirm removal"), isPresented: $asking, presenting: plan) { current in
            Button(AppLocalized("Cancel"), role: .cancel) {}
            Button(section.title, role: .destructive) { submit(current) }
        } message: { current in
            Text(String(format: AppLocalized("Delete the empty folder “%@” from your synced music library?"), current.source.list.name))
        }
    }

    @ViewBuilder private func chosen(_ item: DevicePlaylist) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.list.name).font(.headline)
            Text(item.list.detail).font(.footnote).foregroundStyle(.secondary)
            Button(AppLocalized("Change")) { clear(); load() }
        }.libraryCard()
        if section == .playlistCover {
            PhotosPicker(selection: $photo, matching: .images) {
                Label(AppLocalized("Choose cover"), systemImage: "photo").frame(minHeight: 44)
            }
            if let image { artwork(image) }
        } else if section == .movePlaylist {
            Text(AppLocalized("Destination")).font(.headline)
            let folders = items.filter { $0.folder && $0.id != item.parent }
            if folders.isEmpty { Text(AppLocalized("No matches")).foregroundStyle(.secondary) }
            ForEach(folders) { folder in
                Button { destination = folder } label: {
                    MusicNavigationRow(title: folder.list.name, icon: "folder", detail: folder.list.detail,
                                       selection: destination?.id == folder.id)
                }.buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private func preview(_ current: FolderChange) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(current.source.list.name).font(.headline)
            Text(current.source.list.detail).font(.footnote).foregroundStyle(.secondary)
            if let target = current.destination {
                Label(target.list.name, systemImage: "folder")
                Text(target.list.detail).font(.footnote).foregroundStyle(.secondary)
            }
            if let cover = current.cover {
                artwork(cover)
                Text(AppLocalized("Saving sends this cover to Apple Music. Anyone who can view the playlist may see it."))
            }
            Label(AppLocalized("With Sync Library, changes may affect all your devices."), systemImage: "exclamationmark.triangle")
                .font(.subheadline)
            Button(AppLocalized("Back to selection")) { plan = nil }
        }.libraryCard()
    }

    private func artwork(_ image: UIImage) -> some View {
        Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 220).clipShape(RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous))
    }

    @ViewBuilder private var footer: some View {
        if let selected, !state.busy && !state.complete {
            if let plan {
                LibraryAction(title: section.title, symbol: section.symbol, destructive: deleting) {
                    if deleting { asking = true } else { submit(plan) }
                }
            } else {
                LibraryAction(title: AppLocalized("Review changes"), enabled: deleting || destination != nil || image != nil) {
                    state.run(ticket, cloud: true) {
                        let value = try await LocalMusicLibrary.shared.inspect(selected, destination: destination, cover: image)
                        try Task.checkCancellation()
                        guard phase == .active else { throw MusicProblem.interrupted }
                        plan = value
                    }
                }
            }
        }
    }

    private func clear() {
        selected = nil
        destination = nil
        plan = nil
        image = nil
        photo = nil
    }

    private func load() {
        state.run(ticket) {
            let result = try await LocalMusicLibrary.shared.organizer(section)
            try Task.checkCancellation()
            items = result
            ticket.musicSummary("Opened local playlist organizer. No changes.")
        }
    }

    private func submit(_ change: FolderChange) {
        guard phase == .active, plan?.id == change.id, !state.busy, !state.complete else { return }
        ticket.confirmMusicChange(change.id)
        state.run(ticket, write: true, cloud: true) {
            guard plan?.id == change.id else { throw MusicProblem.changed }
            state.progress = AppLocalized("Checking changes in Music…")
            let result = try await LocalMusicLibrary.shared.submitFolderChange(change, ticket: ticket)
            if result && change.cover != nil {
                state.finish(ticket, AppLocalized("Cover change submitted. Check the playlist in Music after syncing."),
                             report: "One cover request submitted. Final artwork unverified.")
            } else if result {
                state.finish(ticket, deleting ? AppLocalized("Removal verified on this device. Other devices may still be syncing.") :
                                AppLocalized("Playlist updated."),
                             report: deleting ? "One empty folder deleted on device." : "One playlist moved on device.")
            } else {
                state.finish(ticket, MusicProblem.uncertain.localizedDescription,
                             report: "Folder or playlist change unconfirmed. Inspect Music.", success: false)
            }
            clear()
        }
    }
}
#endif
