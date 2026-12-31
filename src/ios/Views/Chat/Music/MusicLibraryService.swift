import MusicKit
import SwiftUI

#if PSYCHE_LOCAL_MUSIC && !DEBUG
#error("Local music controls require a Debug build.")
#endif
#if PSYCHE_TESTFLIGHT_MUSIC && DEBUG
#error("TestFlight music requires a Release candidate.")
#endif

enum MusicSection: String, CaseIterable {
    case home, songs, albums, artists, genres, playlists, folders, catalog
    case videos = "music-videos", stations
    case favorites, downloaded, recentlyPlayed = "recently_played"
    case duplicates, versions, mostPlayed = "most_played", recent, unplayed
    case newPlaylist = "create_playlist", newFolder = "create_folder"
    case reviewInMusic = "review_in_music", settings = "library_settings"
    #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
    case deviceSongs = "remove_songs", keepPlaylists = "remove_keep_playlists"
    case rebuildPlaylists = "remove_rebuild_playlists"
    case devicePlaylists = "delete_playlist", deviceAlbums = "remove_album"
    case deviceEdit = "edit_device_playlist"
    case deleteFolder = "delete_empty_folder", movePlaylist = "move_playlist", playlistCover = "playlist_cover"
    case pins = "library_pins"
    case removeFavorite = "remove_favorite"
    case playlistAutoAdd = "playlist_auto_add", favoriteAutoAdd = "favorite_auto_add"
    #endif

    var supportsTrackSearch: Bool {
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        if self == .deviceEdit { return true }
        #endif
        return self == .playlists
    }

    var title: String {
        switch self {
        case .home: return AppLocalized("Apple Music")
        case .songs: return AppLocalized("Songs")
        case .albums: return AppLocalized("Albums")
        case .artists: return AppLocalized("Artists")
        case .genres: return AppLocalized("Genres")
        case .favorites: return AppLocalized("Favorites")
        case .downloaded: return AppLocalized("Downloaded")
        case .recentlyPlayed: return AppLocalized("Recently played")
        case .playlists: return AppLocalized("Playlists")
        case .folders: return AppLocalized("Playlist folders")
        case .catalog: return AppLocalized("Search Apple Music")
        case .videos: return AppLocalized("Music videos")
        case .stations: return AppLocalized("Stations")
        case .duplicates: return AppLocalized("Possible duplicates")
        case .versions: return AppLocalized("Other versions")
        case .mostPlayed: return AppLocalized("Most played")
        case .recent: return AppLocalized("Recently added")
        case .unplayed: return AppLocalized("Never played")
        case .newPlaylist: return AppLocalized("New playlist")
        case .newFolder: return AppLocalized("New folder")
        case .reviewInMusic: return AppLocalized("Review in Music")
        case .settings: return AppLocalized("Library settings")
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        case .deviceSongs: return AppLocalized("Remove library songs")
        case .keepPlaylists: return AppLocalized("Remove songs and keep playlist entries")
        case .rebuildPlaylists: return AppLocalized("Remove and rebuild playlist entries")
        case .devicePlaylists: return AppLocalized("Delete a playlist")
        case .deviceAlbums: return AppLocalized("Remove an album")
        case .deviceEdit: return AppLocalized("Edit a device playlist")
        case .deleteFolder: return AppLocalized("Delete an empty folder")
        case .movePlaylist: return AppLocalized("Move a playlist")
        case .playlistCover: return AppLocalized("Change playlist cover")
        case .pins: return AppLocalized("Pinned in Music")
        case .removeFavorite: return AppLocalized("Remove from favorites")
        case .playlistAutoAdd: return AppLocalized("Add Playlist Songs")
        case .favoriteAutoAdd: return AppLocalized("Add & Delete Favorite Songs")
        #endif
        }
    }

    var symbol: String {
        switch self {
        case .home, .songs: return "music.note"
        case .albums: return "square.stack"
        case .artists: return "music.mic"
        case .genres: return "guitars"
        case .favorites: return "star"
        case .downloaded: return "arrow.down.circle"
        case .recentlyPlayed: return "clock.arrow.circlepath"
        case .playlists: return "music.note.list"
        case .folders: return "folder"
        case .catalog: return "magnifyingglass"
        case .videos: return "music.note.tv"
        case .stations: return "radio"
        case .duplicates: return "square.on.square"
        case .versions: return "rectangle.stack"
        case .mostPlayed: return "chart.bar.fill"
        case .recent: return "clock"
        case .unplayed: return "play.circle"
        case .newPlaylist: return "text.badge.plus"
        case .newFolder: return "folder.badge.plus"
        case .reviewInMusic: return "arrow.up.right.square"
        case .settings: return "slider.horizontal.3"
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        case .deviceSongs, .deviceAlbums: return "minus.circle"
        case .keepPlaylists: return "text.badge.minus"
        case .rebuildPlaylists: return "arrow.counterclockwise.circle"
        case .devicePlaylists: return "list.bullet.rectangle"
        case .deviceEdit: return "pencil"
        case .deleteFolder: return "folder.badge.minus"
        case .movePlaylist: return "folder"
        case .playlistCover: return "photo"
        case .pins: return "pin"
        case .removeFavorite: return "star.slash"
        case .playlistAutoAdd, .favoriteAutoAdd: return "slider.horizontal.3"
        #endif
        }
    }
}

enum MusicProblem: LocalizedError {
    case changed, busy, interrupted, incomplete, unavailable, uncertain, unsupported, unsafeEntry
    var errorDescription: String? {
        switch self {
        case .changed: return AppLocalized("The library changed. Reload and review your selection again.")
        case .busy: return AppLocalized("Another music change is in progress. Wait for it to finish.")
        case .interrupted: return AppLocalized("Return to the unlocked app and review the request again.")
        case .incomplete: return AppLocalized("Apple Music returned an incomplete list. Refresh before editing.")
        case .unavailable: return AppLocalized("This item is unavailable in Apple Music.")
        case .uncertain: return AppLocalized("The result could not be verified. Check Music before trying again.")
        case .unsupported: return AppLocalized("This operation is unavailable on this device.")
        case .unsafeEntry: return AppLocalized("Some playlist entries are unavailable. Editing the track list could remove them.")
        }
    }
}

// Keep the reservation across suspension points. A concurrent write fails fast
// instead of queuing a second mutation behind a possibly stale selection.
@MainActor
enum MusicWriteCoordinator {
    static weak var ticket: LibraryReviewTicket?
    private static var owner: (@MainActor () -> Bool)?
    static var busy: Bool { ticket != nil || owner != nil }

    static var accessible: Bool {
        // ExternalEntryGate also tests foreground visibility for UI presentation.
        if ExternalEntryGate.accessible { return true }
        let lock = SessionLockStore.shared
        return !lock.appIsLocked && !lock.showPrivacyScreen
    }

    static func check() throws {
        try Task.checkCancellation()
        guard owner?() == true, accessible,
              OffloadPermissionManager.shared.permissionLevel(for: "apple-media") == .bypass
        else { throw MusicProblem.interrupted }
        guard MusicAuthorization.currentStatus == .authorized else { throw MusicImportSource.Issue.access }
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        guard !PSLocalModelBusy() else { throw MusicProblem.busy }
        #endif
    }

    static func write<T>(whileCurrent: @escaping @MainActor () -> Bool,
                         _ body: () async throws -> T) async throws -> T {
        guard !busy else { throw MusicProblem.busy }
        owner = whileCurrent
        MusicLibraryService.invalidateIndex()
        defer { owner = nil; MusicLibraryService.invalidateIndex() }
        try check()
        return try await body()
    }
}

@MainActor
extension LibraryReviewTicket {

    func beginMusicWrite() throws {
        guard !MusicWriteCoordinator.busy, !committing else { throw MusicProblem.busy }
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        guard !PSLocalModelBusy() else { throw MusicProblem.busy }
        #endif
        guard UIApplication.shared.applicationState == .active else { throw MusicProblem.interrupted }
        try checkMusicAccess()
        MusicWriteCoordinator.ticket = self
        MusicLibraryService.invalidateIndex()
        startMusicReport()
        committing = true
    }

    func checkMusicAccess() throws {
        try Task.checkCancellation()
        guard !closed, !cancelled, ExternalEntryGate.accessible, sessionIsCurrent(),
              !committing || UIApplication.shared.applicationState == .active,
              destination == nil || OffloadPermissionManager.shared.permissionLevel(for: "apple-media") != .notAllowed
        else { throw MusicProblem.interrupted }
        guard MusicAuthorization.currentStatus == .authorized else { throw MusicImportSource.Issue.access }
    }

    func endMusicWrite() {
        guard MusicWriteCoordinator.ticket === self else { return }
        revokeMusicConfirmation()
        finishMusicReport()
        MusicWriteCoordinator.ticket = nil
        MusicLibraryService.invalidateIndex()
        committing = false
    }
}

extension Playlist {
    var reviewDetail: String {
        let when = (lastModifiedDate ?? libraryAddedDate)?.formatted(date: .abbreviated, time: .shortened)
        return [curatorName, when, "#\(id.rawValue.suffix(6))"]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

// Only rows actually returned to this conversation are eligible for a later
// write. IDs remain strings on the wire, including 64-bit device identifiers.
enum MusicReadKey: Hashable {
    case status
    case catalog(String, String)
    case favorite(String, String)
    case playlist(String, String)
    case entry(String, Int, String)
    case entryCount(String, Int)
    #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
    case albumCount(UInt64, Int)
    case song(MusicToolAction, LocalMusicSong, [LocalSongMembership], Int64?)
    case rule(String, Int64)
    #endif
}

struct MusicReadSet {
    var keys = Set<MusicReadKey>()

    func require(_ key: MusicReadKey) throws {
        guard keys.contains(key) else { throw MusicToolError.review }
    }

    func covers(_ operation: MusicWriteFingerprint) -> Bool {
        func playlist(_ id: String) -> Bool {
            keys.contains { if case .playlist(id, _) = $0 { return true }; return false }
        }
        func entries(_ id: String, positions: [Int]? = nil) -> Bool {
            let indices = Set(keys.compactMap { key -> Int? in
                if case .entry(id, let index, _) = key { return index }
                return nil
            })
            if let positions { return !positions.isEmpty && Set(positions).isSubset(of: indices) }
            return keys.contains(.entryCount(id, indices.count))
        }
        switch operation {
        case .catalog(_, let kind, let ids, _): return ids.allSatisfy { keys.contains(.catalog(kind, $0)) }
        case .create(_, _, let ids):
            return ids.isEmpty ? keys.contains(.status) : ids.allSatisfy { keys.contains(.catalog("songs", $0)) }
        case .folder: return keys.contains(.status)
        case .append(let id, let ids): return playlist(id) && ids.allSatisfy { keys.contains(.catalog("songs", $0)) }
        case .edit(let id, let edit):
            guard playlist(id) else { return false }
            switch edit {
            case .remove(let positions): return entries(id, positions: positions)
            case .reorder: return entries(id)
            default: return true
            }
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        case .remove(let action, let ids):
            let checked = Set(keys.compactMap { key -> UInt64? in
                if case .song(action, let song, _, _) = key { return song.id }
                return nil
            })
            return Set(ids).isSubset(of: checked)
        case .album(let id):
            let checked = Set(keys.compactMap { key -> UInt64? in
                if case .song(.removeAlbum, let song, _, _) = key, song.albumID == id { return song.id }
                return nil
            })
            return !checked.isEmpty && keys.contains(.albumCount(id, checked.count))
        case .delete(let id): return playlist(String(id)) && entries(String(id))
        case .move(let id, let folder): return playlist(String(id)) && playlist(String(folder))
        case .deleteFolder(let folder): return playlist(String(folder))
        case .unfavorite(let kind, let id): return keys.contains(.favorite(kind, id))
        case .rule(let name, _): return keys.contains(.rule(name, 1)) || keys.contains(.rule(name, 2))
        #endif
        }
    }
}

// Compare the actual mutation, independent of provider JSON spelling. Only
// playlist appends, initial tracks and permutations preserve input order.
enum MusicWriteFingerprint: Hashable {
    case catalog(MusicToolAction, String, [String], Int?)
    case create(String, String, [String])
    case folder(String)
    case append(String, [String])
    case edit(String, MusicPlaylistEdit)
    #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
    case remove(MusicToolAction, [UInt64])
    case album(UInt64)
    case delete(UInt64)
    case move(UInt64, UInt64)
    case deleteFolder(UInt64)
    case unfavorite(String, String)
    case rule(String, Bool)
    #endif
}

enum MusicToolError: LocalizedError {
    case review, invalid(String), partial([String], String)

    var errorDescription: String? {
        switch self {
        case .review: return "Use a read with review_action and the exact proposed write fields. Show the result in chat and wait for a new user reply or an answered user_ask before writing."
        case .invalid(let message): return message
        case .partial(_, let message): return message
        }
    }
}

enum MusicPlaylistEdit: Hashable {
    case rename(String), details(String), remove([Int]), reorder([Int])

    func order(count: Int) throws -> [Int] {
        let indices = 0..<count
        switch self {
        case .rename, .details: return Array(indices)
        case .remove(let positions):
            let removed = Set(positions)
            guard !removed.isEmpty, removed.count == positions.count,
                  removed.allSatisfy(indices.contains) else { throw MusicProblem.changed }
            return indices.filter { !removed.contains($0) }
        case .reorder(let order):
            guard order.count == count, Set(order) == Set(indices) else { throw MusicProblem.changed }
            return order
        }
    }
}

enum MusicLibraryService {
    @MainActor private static var cached: (expires: ContinuousClock.Instant, index: MusicImportIndex)?
    @MainActor private static var collection: (expires: ContinuousClock.Instant, index: MusicCollectionIndex)?
    @MainActor private static var resolved: (expires: ContinuousClock.Instant, input: [String], rows: [MusicImportLine])?
    @MainActor private static var generation = 0

    @MainActor static func invalidateIndex() {
        generation &+= 1
        cached = nil
        collection = nil
        resolved = nil
    }

    @MainActor static func previewCollection() async throws -> MusicCollectionIndex {
        if let collection, collection.expires > .now { return collection.index }
        let current = generation
        let index = try await MusicCollectionIndex.load()
        if generation == current && !MusicWriteCoordinator.busy {
            collection = (.now + .seconds(30), index)
        }
        return index
    }

    // Following next_offset must not reissue every search in a long import.
    @MainActor static func previewMatches(_ input: [String]) async throws -> [MusicImportLine] {
        if let resolved, resolved.expires > .now, resolved.input == input { return resolved.rows }
        let current = generation
        let rows = try await MusicImportSource.resolveBatch(input, candidates: input.count > 1 ? 5 : 8)
        if generation == current && !MusicWriteCoordinator.busy && rows.count <= 2000 {
            resolved = (.now + .seconds(30), input, rows)
        }
        return rows
    }

    // Never use cached previews for commit-time selection or verification.
    @MainActor static func previewIndex() async throws -> MusicImportIndex {
        guard MusicAuthorization.currentStatus == .authorized else { throw MusicImportSource.Issue.access }
        if let cached, cached.expires > .now { return cached.index }
        let current = generation
        let index = try await MusicImportIndex.read()
        if generation == current && !MusicWriteCoordinator.busy {
            cached = (.now + .seconds(30), index)
        }
        return index
    }

    static func musicLink(_ url: URL?) -> URL? {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              ["music.apple.com", "geo.music.apple.com"].contains(host),
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        return url
    }

    static func requestAccess() async throws {
        guard await MusicAuthorization.request() == .authorized else { throw MusicImportSource.Issue.access }
        try Task.checkCancellation()
    }

    static func all<T: MusicLibraryRequestable>(_ type: T.Type,
                                               configure: (inout MusicLibraryRequest<T>) -> Void = { _ in }) async throws -> [T] {
        var request = MusicLibraryRequest<T>()
        request.limit = 300
        configure(&request)
        var values: [T] = []
        var seen = Set<MusicItemID>()
        while true {
            try Task.checkCancellation()
            let items = try await request.response().items
            guard !items.isEmpty else { break }
            for item in items {
                guard seen.insert(item.id).inserted else { throw MusicProblem.incomplete }
                values.append(item)
            }
            if !items.hasNextBatch && items.count < request.limit { break }
            request.offset = values.count
        }
        return values
    }

    static func batches<T: MusicItem & Decodable>(_ first: MusicItemCollection<T>?) async throws -> [T] {
        guard var batch = first else { throw MusicProblem.incomplete }
        var items: [T] = []
        var pages = Set<[MusicItemID]>()
        while true {
            try Task.checkCancellation()
            guard pages.insert(batch.map(\.id)).inserted else { throw MusicProblem.incomplete }
            items.append(contentsOf: batch)
            guard batch.hasNextBatch else { return items }
            guard !batch.isEmpty, let next = try await batch.nextBatch(), !next.isEmpty else {
                throw MusicProblem.incomplete
            }
            batch = next
        }
    }

    static func playlist(_ id: MusicItemID) async throws -> Playlist {
        var request = MusicLibraryRequest<Playlist>()
        request.filter(matching: \.id, equalTo: id)
        let items = try await request.response().items
        guard items.count == 1, let result = items.first, result.id == id else { throw MusicProblem.changed }
        return result
    }

    static func snapshot(_ id: MusicItemID) async throws -> MusicPlaylistSnapshot {
        let playlist = try await playlist(id)
        let loaded = try await playlist.with([.entries], preferredSource: .library)
        let entries = try await batches(loaded.entries)
        guard Set(entries.map(\.id)).count == entries.count else { throw MusicProblem.incomplete }
        return MusicPlaylistSnapshot(playlist: playlist, entries: entries)
    }

    @MainActor
    static func play<T: PlayableMusicItem>(_ items: [T]) async throws {
        guard !items.isEmpty, ExternalEntryGate.accessible else { throw MusicProblem.unavailable }
        let player = SystemMusicPlayer.shared
        player.queue = SystemMusicPlayer.Queue(for: items)
        try await player.play()
    }
}

struct MusicSongIdentity {
    // MusicKit exposes PlayParameters as Codable, without public ID accessors.
    private struct Parameters: Decodable {
        let id: String?
        let catalogId: String?
        let catalogID: String?
        let isLibrary: Bool?
    }

    let storeID: String?
    let playbackID: String?
    let isLibrary: Bool

    init(_ song: Song) {
        let parameters = song.playParameters.flatMap { value -> Parameters? in
            guard let data = try? JSONEncoder().encode(value) else { return nil }
            return try? JSONDecoder().decode(Parameters.self, from: data)
        }
        let raw = song.id.rawValue
        playbackID = parameters?.id.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
        isLibrary = parameters?.isLibrary == true || raw.hasPrefix("i.")
        let catalog = parameters?.catalogId ?? parameters?.catalogID
        if let catalog {
            storeID = Self.productID(catalog)
        } else if !isLibrary {
            storeID = Self.productID(raw) ?? parameters?.id.flatMap(Self.productID)
        } else {
            storeID = nil
        }
    }

    private static func productID(_ value: String) -> String? {
        guard let number = UInt64(value), number > 0, String(number) == value else { return nil }
        return value
    }
}

struct MusicPlaylistSnapshot {
    let playlist: Playlist
    let entries: [Playlist.Entry]

    var editableItems: Bool { entries.allSatisfy { $0.item != nil } }

    // Import deduplication may collapse releases of a recording. A saved playlist
    // must preserve each release at its exact position.
    private static func matchesSong(_ expected: Song, _ actual: Song) -> Bool {
        let left = MusicSongIdentity(expected), right = MusicSongIdentity(actual)
        if let a = left.storeID, let b = right.storeID { return a == b }
        if expected.id == actual.id || left.playbackID == actual.id.rawValue ||
            right.playbackID == expected.id.rawValue { return true }
        if let id = left.playbackID, id == right.playbackID { return true }

        // Only a catalog-to-library conversion can fall back to version metadata.
        guard left.isLibrary != right.isLibrary else { return false }
        if let a = expected.discNumber, let b = actual.discNumber, a != b { return false }
        if let a = expected.trackNumber, let b = actual.trackNumber, a != b { return false }
        let album = expected.albumTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let otherAlbum = actual.albumTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard (left.isLibrary ? right : left).storeID != nil,
              !album.isEmpty, album == otherAlbum,
              !expected.title.isEmpty, expected.title == actual.title,
              !expected.artistName.isEmpty, expected.artistName == actual.artistName,
              let a = expected.duration, let b = actual.duration, a > 0, b > 0,
              abs(a - b) <= 1 else { return false }
        if let a = MusicImportIndex.recording(expected), let b = MusicImportIndex.recording(actual) {
            return a == b
        }
        return true
    }

    static func matchesSaved(id: MusicItemID, name: String, details: String? = nil,
                             entries: [Playlist.Entry] = [], appended: [Song] = []) async -> Bool {
        for delay in [0, 300, 800, 1600] {
            do {
                try await Task.sleep(for: .milliseconds(delay))
                let current = try await MusicLibraryService.snapshot(id)
                guard current.playlist.name == name,
                      details == nil || (current.playlist.standardDescription ?? "") == details,
                      current.entries.count == entries.count + appended.count else { continue }
                // Saving can regenerate entry IDs and convert catalog songs into library songs.
                let existing = zip(entries, current.entries).allSatisfy { before, after in
                    switch (before.item, after.item) {
                    case (.song(let a), .song(let b)): return matchesSong(a, b)
                    case (.musicVideo(let a), .musicVideo(let b)): return a.id == b.id
                    case (nil, nil): return before.id == after.id
                    default: return false
                    }
                }
                let added = zip(appended, current.entries.dropFirst(entries.count)).allSatisfy { expected, entry in
                    guard case .song(let actual) = entry.item else { return false }
                    return matchesSong(expected, actual)
                }
                if existing && added { return true }
            } catch is CancellationError { return false }
            catch { continue }
        }
        return false
    }

    func validate() async throws -> Playlist {
        let live = try await MusicLibraryService.snapshot(playlist.id)
        guard live.playlist.id == playlist.id, live.playlist.name == playlist.name,
              live.playlist.curatorName == playlist.curatorName,
              live.playlist.standardDescription == playlist.standardDescription,
              live.playlist.lastModifiedDate == playlist.lastModifiedDate,
              live.entries.count == entries.count,
              zip(live.entries, entries).allSatisfy({ $0.id == $1.id && $0.item == $1.item }) else {
            throw MusicProblem.changed
        }
        return live.playlist
    }
}

struct MusicPlaylistFilter: Equatable {
    var query = ""
    var repeatedOnly = false
    var active: Bool { !query.isEmpty || repeatedOnly }

    func rows<T>(_ tracks: [T], key: (T) -> String?, text: (T) -> String) -> [(offset: Int, element: T)] {
        guard active else { return Array(tracks.enumerated()) }
        var repeated = Set<String>()
        if repeatedOnly {
            var seen = Set<String>()
            for track in tracks {
                if let value = key(track), !seen.insert(value).inserted { repeated.insert(value) }
            }
        }
        let search = MusicSearchTerms(query)
        return tracks.enumerated().filter { _, track in
            if repeatedOnly && key(track).map(repeated.contains) != true { return false }
            return query.isEmpty || search.matches(text(track))
        }
    }
}

struct MusicSongGroup: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let songs: [Song]
}

struct MusicSearchTerms {
    private let lines: [[String]]

    init(_ query: String) {
        lines = Self.key(query).split(whereSeparator: \.isNewline).map {
            $0.split(whereSeparator: \.isWhitespace).map(String.init).filter { !["-", "–", "—"].contains($0) }
        }.filter { !$0.isEmpty }
    }

    static func key(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: .current)
    }

    func matches(_ text: String, normalized: Bool = false) -> Bool {
        guard !lines.isEmpty else { return true }
        let key = normalized ? text : Self.key(text)
        return lines.contains { terms in terms.allSatisfy { key.contains($0) } }
    }
}

struct MusicCollectionIndex {
    static func load(downloaded: Bool = false) async throws -> Self {
        Self(try await MusicLibraryService.all(Song.self) { $0.includeOnlyDownloadedContent = downloaded })
    }

    let songs: [Song]
    let totalTime: TimeInterval
    let plays: Int
    private let searchKeys: [String]
    private static let versionSuffix = try? NSRegularExpression(
        pattern: #"(?i)\s*[\(\[（【\-–—]\s*[^()\[\]（）【】]*(?:live|remix|edit|version|acoustic|remaster|instrumental|现场|現場|伴奏|版|重制|重製)[^()\[\]（）【】]*[\)\]）】]?\s*$"#
    )

    static func versionHint(_ title: String) -> String {
        let range = NSRange(title.startIndex..., in: title)
        guard let match = versionSuffix?.firstMatch(in: title, range: range),
              let suffix = Range(match.range, in: title) else { return "" }
        return String(title[suffix]).trimmingCharacters(in: .whitespaces)
    }

    init(_ songs: [Song]) {
        self.songs = songs
        totalTime = songs.reduce(0) { sum, song in
            guard let duration = song.duration, duration.isFinite, duration > 0 else { return sum }
            return sum + duration
        }
        plays = songs.reduce(0) { $0 + max(0, $1.playCount ?? 0) }
        searchKeys = songs.map { MusicSearchTerms.key([$0.title, $0.artistName, $0.albumTitle ?? ""].joined(separator: " ")) }
    }

    func results(_ page: MusicSection, query: String) async throws -> [MusicSongGroup] {
        let search = MusicSearchTerms(query)
        var matches: [Song] = []
        for index in songs.indices {
            try Task.checkCancellation()
            if search.matches(searchKeys[index], normalized: true) { matches.append(songs[index]) }
        }
        try Task.checkCancellation()
        var ordered = matches
        switch page {
        case .duplicates, .versions:
            var buckets: [String: [Song]] = [:]
            let matchingIDs = Set(matches.map(\.id))
            for song in songs {
                try Task.checkCancellation()
                let key: String
                switch page {
                case .duplicates:
                    if let isrc = MusicImportIndex.recording(song) {
                        key = "isrc:" + isrc
                    } else {
                        guard let time = song.duration, let seconds = Int(exactly: time.rounded()), seconds > 0 else { continue }
                        key = "meta:" + MusicSearchTerms.key(song.artistName + "\u{1f}" + song.title) + "|\(seconds)"
                    }
                default:
                    let base = Self.versionSuffix?.stringByReplacingMatches(in: song.title,
                        range: NSRange(song.title.startIndex..., in: song.title), withTemplate: "") ?? song.title
                    key = MusicSearchTerms.key(song.artistName + "\u{1f}" + base)
                }
                buckets[key, default: []].append(song)
            }
            return buckets.compactMap { key, values -> MusicSongGroup? in
                guard values.count > 1, let first = values.first,
                      values.contains(where: { matchingIDs.contains($0.id) }) else { return nil }
                if page == .versions {
                    let recordings = Set(values.map { MusicImportIndex.recording($0) ?? $0.id.rawValue })
                    guard recordings.count > 1 else { return nil }
                }
                return MusicSongGroup(id: key, title: first.title, subtitle: first.artistName, songs: values)
            }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .albums:
            ordered.sort {
                ($0.discNumber ?? 0, $0.trackNumber ?? 0) < ($1.discNumber ?? 0, $1.trackNumber ?? 0)
            }
        case .mostPlayed:
            ordered = matches.filter { ($0.playCount ?? 0) > 0 }.sorted { ($0.playCount ?? 0) > ($1.playCount ?? 0) }
        case .recent:
            ordered.sort { ($0.libraryAddedDate ?? .distantPast) > ($1.libraryAddedDate ?? .distantPast) }
        case .recentlyPlayed:
            ordered = matches.filter { $0.lastPlayedDate != nil }
                .sorted { ($0.lastPlayedDate ?? .distantPast) > ($1.lastPlayedDate ?? .distantPast) }
        case .unplayed:
            ordered = matches.filter { $0.playCount == 0 && $0.lastPlayedDate == nil }
        default:
            ordered.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        return ordered.isEmpty ? [] : [MusicSongGroup(id: page.rawValue, title: "", subtitle: "", songs: ordered)]
    }
}
