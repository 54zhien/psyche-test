#if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
import Foundation
import MediaPlayer
import MusicKit

// A MusicKit library ID need not be a MediaPlayer persistent ID.
// Keep the broad display filter separate from the identity used for selection.
struct LocalMusicCandidate: Hashable {
    struct Metadata: Hashable {
        let title: String
        let artist: String
        let album: String
    }

    let metadata: Metadata
    let storeID: String?
    let duration: Int?
    let trackNumber: Int?
    let discNumber: Int?

    init(_ song: Song) {
        metadata = Metadata(title: song.title, artist: song.artistName, album: song.albumTitle ?? "")
        storeID = MusicSongIdentity(song).storeID
        duration = song.duration.flatMap { Int(exactly: $0.rounded()) }
        trackNumber = song.trackNumber
        discNumber = song.discNumber
    }

    func verifies(_ song: LocalMusicSong) -> Bool {
        guard let storeID, !storeID.isEmpty else { return false }
        return storeID == song.storeID
    }

    var reviewDetail: String {
        var parts = [metadata.title, metadata.album]
        if let duration, duration > 0 { parts.append(String(format: "%d:%02d", duration / 60, duration % 60)) }
        if let trackNumber {
            parts.append(discNumber.map { "#\($0).\(trackNumber)" } ?? "#\(trackNumber)")
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct LocalMusicSong: Identifiable, Equatable {
    let id: UInt64
    let albumID: UInt64
    let title: String
    let artist: String
    let album: String
    let storeID: String?
    let duration: Int
    let added: Date

    init(_ item: MPMediaItem) {
        id = item.persistentID
        albumID = item.albumPersistentID
        title = item.title ?? AppLocalized("Untitled")
        artist = item.artist ?? ""
        album = item.albumTitle ?? ""
        let product = item.playbackStoreID
        storeID = product != "0" && !product.isEmpty && product.allSatisfy(\.isNumber) ? product : nil
        duration = Int(exactly: item.playbackDuration.rounded()) ?? 0
        added = item.dateAdded
    }

    var detail: String {
        [artist, album, String(format: "%d:%02d", duration / 60, duration % 60),
         added.formatted(date: .abbreviated, time: .omitted), "#\(String(id).suffix(6))"]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct LocalMusicList: Identifiable, Equatable {
    let id: UInt64
    let name: String
    let creator: String
    let count: Int

    var detail: String {
        let size = String(format: AppLocalized("%ld songs"), count)
        return [creator, size, "#\(String(id).suffix(6))"].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    init(_ playlist: MPMediaPlaylist) {
        id = playlist.persistentID
        name = playlist.name ?? AppLocalized("Untitled")
        creator = playlist.authorDisplayName ?? ""
        count = playlist.count
    }
}

struct LocalMusicImpact: Equatable {
    let list: LocalMusicList
    let tracks: [UInt64]
    let affected: Int
}

struct LocalMusicRow: Identifiable {
    let id: UInt64
    let title: String
    let detail: String
}

extension MusicSection {
    var localRemoval: PSLocalMusicAction? {
        switch self {
        case .deviceSongs, .deviceAlbums: return .removeSongs
        case .keepPlaylists: return .keepPlaylists
        case .devicePlaylists: return .removePlaylist
        default: return nil
        }
    }
}

struct LocalMusicPlan: Identifiable {
    let id = UUID()
    let section: MusicSection
    let tracks: [LocalMusicSong]
    let playlist: LocalMusicList?
    let impacts: [LocalMusicImpact]
    let albumIDs: Set<UInt64>
    let favoriteCount: Int?
    let favoriteRule: Int64?

    var preserving: Bool { section == .keepPlaylists }
    var missingStoreIDs: Int { tracks.filter { $0.storeID == nil }.count }
}

struct LocalMusicRuleChange: Identifiable {
    let id = UUID()
    let rule: PSLocalLibraryRule
    let expected: Int64
    var desired: Int64 { expected == 1 ? 2 : 1 }
    var title: String { rule == .playlist ? AppLocalized("Add Playlist Songs") : AppLocalized("Add & Delete Favorite Songs") }
    var action: String { desired == 1 ? AppLocalized("Turn on") : AppLocalized("Turn off") }
}

actor LocalMusicLibrary {
    static let shared = LocalMusicLibrary()

    func changeRule(_ change: LocalMusicRuleChange, ticket: LibraryReviewTicket) async throws -> Bool {
        try authorize()
        guard PSLocalCanChangeRule(change.rule),
              PSLocalReadRule(change.rule)?.int64Value == change.expected else { throw MusicProblem.changed }
        try await ticket.consumeMusicConfirmation(change.id)
        try authorize()
        guard let operation = PSLocalChangeRule(change.rule, change.expected, change.desired) else { return false }
        for delay in [100, 200, 400, 800, 1500, 2500, 4000] {
            if operation.succeeded != nil { break }
            try await Task.sleep(for: .milliseconds(delay))
            try await ticket.checkMusicAccess()
        }
        guard operation.succeeded?.boolValue == true else { return false }
        return await observe {
            try authorize()
            return PSLocalReadRule(change.rule)?.int64Value == change.desired
        }
    }

    func authorize() throws {
        try Task.checkCancellation()
        guard MPMediaLibrary.authorizationStatus() == .authorized else { throw MusicImportSource.Issue.access }
    }

    func songs() throws -> [MPMediaItem] {
        try authorize()
        guard let items = MPMediaQuery.songs().items else { throw MusicProblem.incomplete }
        return items.filter { $0.mediaType.contains(.music) && $0.persistentID != 0 }
    }

    func playlists() throws -> [MPMediaPlaylist] {
        try authorize()
        guard let items = MPMediaQuery.playlists().collections as? [MPMediaPlaylist] else {
            throw MusicProblem.incomplete
        }
        return items.filter { $0.persistentID != 0 }
    }

    func eligible(_ playlist: MPMediaPlaylist) -> Bool {
        PSLocalRegularPlaylist(playlist) && playlist.name?.isEmpty == false
    }

    func choices(for page: MusicSection, candidates: Set<LocalMusicCandidate>?) throws -> ([LocalMusicSong], [LocalMusicList]) {
        try authorize()
        guard let action = page.localRemoval, PSLocalMusicAvailable(action) else { throw MusicProblem.unsupported }
        if page == .devicePlaylists {
            return ([], try regularPlaylists(deletable: true))
        }
        var tracks = try songs().map(LocalMusicSong.init)
        if let candidates {
            let metadata = Set(candidates.map(\.metadata))
            tracks = tracks.filter { metadata.contains(.init(title: $0.title, artist: $0.artist, album: $0.album)) }
        }
        guard Set(tracks.map(\.id)).count == tracks.count else { throw MusicProblem.incomplete }
        return (tracks.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }, [])
    }

    func regularPlaylists(deletable: Bool = false) throws -> [LocalMusicList] {
        let results = try playlists().filter { eligible($0) && (!deletable || PSLocalCanDeletePlaylist($0)) }
            .map(LocalMusicList.init)
        guard Set(results.map(\.id)).count == results.count else { throw MusicProblem.incomplete }
        return results.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func rows(_ page: MusicSection, query: String, tracks: [LocalMusicSong],
              playlists: [LocalMusicList]) throws -> [LocalMusicRow] {
        if page == .devicePlaylists {
            return playlists.compactMap {
                guard query.isEmpty || $0.name.localizedStandardContains(query) else { return nil }
                return LocalMusicRow(id: $0.id, title: $0.name, detail: $0.detail)
            }
        }
        let search = MusicSearchTerms(query)
        var result: [LocalMusicRow] = []
        var counts: [UInt64: Int] = [:]
        var matched = Set<UInt64>()
        for song in tracks {
            try Task.checkCancellation()
            if page == .deviceAlbums {
                guard song.albumID != 0 else { continue }
                counts[song.albumID, default: 0] += 1
                if matched.contains(song.albumID) { continue }
            }
            guard search.matches([song.title, song.artist, song.album].joined(separator: " ")) else { continue }
            if page == .deviceAlbums {
                matched.insert(song.albumID)
                result.append(.init(id: song.albumID, title: song.album.isEmpty ? song.title : song.album,
                                    detail: song.artist))
            } else {
                result.append(.init(id: song.id, title: song.title, detail: song.detail))
            }
        }
        if page != .deviceAlbums { return result }
        return result.map { row in
            let count = String(format: AppLocalized("%ld songs"), counts[row.id] ?? 0)
            return LocalMusicRow(id: row.id, title: row.title, detail: row.detail + " · " + count)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func selected(_ expected: [LocalMusicSong], albums: Set<UInt64>) throws -> (items: [MPMediaItem], remaining: Set<UInt64>) {
        let ids = Set(expected.map(\.id))
        guard !ids.isEmpty, ids.count == expected.count else { throw MusicProblem.changed }
        let library = try songs()
        let results = library.filter { item in
            albums.isEmpty ? ids.contains(item.persistentID) : albums.contains(item.albumPersistentID)
        }
        guard results.count == ids.count, Set(results.map(\.persistentID)) == ids else { throw MusicProblem.changed }
        let byID = Dictionary(uniqueKeysWithValues: results.map { ($0.persistentID, $0) })
        let items = try expected.map { value in
            guard let item = byID[value.id], LocalMusicSong(item) == value else { throw MusicProblem.changed }
            return item
        }
        return (items, Set(library.map(\.persistentID)).subtracting(ids))
    }

    func list(_ expected: LocalMusicList) throws -> MPMediaPlaylist {
        let matches = try playlists().filter { $0.persistentID == expected.id }
        guard matches.count == 1, let found = matches.first, eligible(found),
              LocalMusicList(found) == expected, found.items.count == expected.count else {
            throw MusicProblem.changed
        }
        return found
    }

    private func consequences(_ targets: [LocalMusicSong]) throws -> (lists: [LocalMusicImpact], favorites: Int?) {
        let selectedIDs = Set(targets.map(\.id))
        let favorites = PSLocalFavoriteSongs()
        let favoriteCount = favorites.flatMap { list -> Int? in
            let items = list.items
            guard items.count == list.count else { return nil }
            return Set(items.map(\.persistentID)).intersection(selectedIDs).count
        }
        var result = [LocalMusicImpact]()
        for playlist in try playlists() {
            try Task.checkCancellation()
            if PSLocalFolder(playlist) || playlist.persistentID == favorites?.persistentID { continue }
            let items = playlist.items
            guard items.count == playlist.count else { throw MusicProblem.incomplete }
            let ids = items.map(\.persistentID)
            let affected = ids.lazy.filter(selectedIDs.contains).count
            guard affected > 0 else { continue }
            guard !ids.contains(0) else { throw MusicProblem.incomplete }
            result.append(.init(list: LocalMusicList(playlist), tracks: ids, affected: affected))
        }
        return (result.sorted { $0.list.id < $1.list.id }, favoriteCount)
    }

    func review(_ page: MusicSection, tracks: [LocalMusicSong], playlist: LocalMusicList?) throws -> LocalMusicPlan {
        if page == .devicePlaylists, let playlist {
            let live = try list(playlist)
            guard PSLocalCanDeletePlaylist(live) else { throw MusicProblem.unsupported }
            let content = live.items.map(LocalMusicSong.init)
            guard !content.contains(where: { $0.id == 0 }) else { throw MusicProblem.incomplete }
            return LocalMusicPlan(section: page, tracks: content,
                                  playlist: playlist, impacts: [], albumIDs: [], favoriteCount: nil, favoriteRule: nil)
        }
        guard [.deviceSongs, .deviceAlbums, .keepPlaylists, .rebuildPlaylists].contains(page),
              playlist == nil, !tracks.isEmpty else { throw MusicProblem.changed }
        let albums: Set<UInt64> = page == .deviceAlbums ? Set(tracks.map(\.albumID)) : []
        guard !albums.contains(0) else { throw MusicProblem.unavailable }
        _ = try selected(tracks, albums: albums)
        let affected = try consequences(tracks)
        return LocalMusicPlan(section: page, tracks: tracks, playlist: nil,
                              impacts: affected.lists, albumIDs: albums, favoriteCount: affected.favorites,
                              favoriteRule: PSLocalReadRule(.favorite)?.int64Value)
    }

    func submit(_ plan: LocalMusicPlan, ticket: LibraryReviewTicket) async throws -> Bool {
        guard let action = plan.section.localRemoval, (action == .removePlaylist) == (plan.playlist != nil),
              PSLocalMusicAvailable(action) else { throw MusicProblem.unsupported }
        let playlist: MPMediaPlaylist?
        let items: [MPMediaItem]
        let remaining: Set<UInt64>
        if let expected = plan.playlist {
            remaining = Set(try playlists().map(\.persistentID)).subtracting([expected.id])
            let live = try list(expected)
            guard PSLocalCanDeletePlaylist(live), live.items.map(LocalMusicSong.init) == plan.tracks else {
                throw MusicProblem.changed
            }
            playlist = live
            items = []
        } else {
            guard !plan.preserving || plan.missingStoreIDs == 0 else { throw MusicProblem.unavailable }
            let affected = try consequences(plan.tracks)
            guard affected.lists == plan.impacts, affected.favorites == plan.favoriteCount,
                  PSLocalReadRule(.favorite)?.int64Value == plan.favoriteRule else { throw MusicProblem.changed }
            (items, remaining) = try selected(plan.tracks, albums: plan.albumIDs)
            playlist = nil
        }
        let expected = plan.tracks.map { NSNumber(value: $0.id) }
        try await ticket.consumeMusicConfirmation(plan.id)
        try authorize()
        guard PSLocalMusicSubmit(action, items, playlist, expected) else { return false }

        return await observe { try verify(plan, remaining: remaining) }
    }

    // A slow library update must never trigger a second mutation.
    func observe(_ matches: () throws -> Bool) async -> Bool {
        var consecutive = 0
        for delay in [250, 500, 1000, 1500, 2500, 3500] {
            guard (try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000)) != nil else { return false }
            if (try? matches()) == true {
                consecutive += 1
                if consecutive == 2 { return true }
            } else {
                consecutive = 0
            }
        }
        return false
    }

    func verify(_ plan: LocalMusicPlan, remaining: Set<UInt64>) throws -> Bool {
        if let target = plan.playlist {
            let current = Set(try playlists().map(\.persistentID))
            return !current.contains(target.id) && remaining.isSubset(of: current)
        }
        let ids = Set(plan.tracks.map(\.id))
        let current = Set(try songs().map(\.persistentID))
        guard current.isDisjoint(with: ids), remaining.isSubset(of: current) else { return false }
        if !plan.impacts.isEmpty {
            let live = try playlists()
            let products = Dictionary(uniqueKeysWithValues: plan.tracks.map { ($0.id, $0.storeID) })
            for impact in plan.impacts {
                guard let playlist = live.first(where: { $0.persistentID == impact.list.id }) else { return false }
                let items = playlist.items
                guard items.count == playlist.count else { return false }
                if plan.preserving {
                    guard items.count == impact.tracks.count else { return false }
                    for (previous, item) in zip(impact.tracks, items) {
                        if let expected = products[previous] {
                            guard let expected, item.playbackStoreID == expected else { return false }
                        } else if item.persistentID != previous { return false }
                    }
                } else if items.map(\.persistentID) != impact.tracks.filter({ !ids.contains($0) }) {
                    return false
                }
            }
        }
        return true
    }
}
#endif
