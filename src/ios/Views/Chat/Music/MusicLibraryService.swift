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

@MainActor
extension LibraryReviewTicket {
    private static weak var musicWriter: LibraryReviewTicket?

    func beginMusicWrite() throws {
        guard Self.musicWriter == nil, !committing else { throw MusicProblem.busy }
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        guard !PSLocalModelBusy() else { throw MusicProblem.busy }
        #endif
        guard UIApplication.shared.applicationState == .active else { throw MusicProblem.interrupted }
        try checkMusicAccess()
        Self.musicWriter = self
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
        guard Self.musicWriter === self else { return }
        revokeMusicConfirmation()
        finishMusicReport()
        Self.musicWriter = nil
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

enum MusicLibraryService {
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
