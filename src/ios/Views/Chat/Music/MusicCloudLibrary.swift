import Foundation
import MusicKit

enum MusicCatalogItem: Identifiable {
    case song(Song), album(Album), playlist(Playlist), artist(Artist)
    case video(MusicVideo), station(Station), libraryFavorite(MusicCloudLibrary.Node)

    var id: String { resource + "/" + identifier.rawValue }
    var musicLink: URL? {
        switch self {
        case .song(let value): return MusicLibraryService.musicLink(value.url)
        case .album(let value): return MusicLibraryService.musicLink(value.url)
        case .playlist(let value): return MusicLibraryService.musicLink(value.url)
        case .artist(let value): return MusicLibraryService.musicLink(value.url)
        case .video(let value): return MusicLibraryService.musicLink(value.url)
        case .station(let value): return MusicLibraryService.musicLink(value.url)
        case .libraryFavorite(let node): return MusicLibraryService.musicLink(node.attributes?.url.flatMap(URL.init(string:)))
        }
    }
    var canAddToLibrary: Bool {
        switch self {
        case .song, .album, .playlist, .video: return true
        case .artist, .station, .libraryFavorite: return false
        }
    }
    var supportsRatings: Bool {
        switch self {
        case .song, .album, .playlist: return true
        default: return false
        }
    }
    var resource: String {
        switch self {
        case .song: return "songs"
        case .album: return "albums"
        case .playlist: return "playlists"
        case .artist: return "artists"
        case .video: return "music-videos"
        case .station: return "stations"
        case .libraryFavorite(let node): return String(node.type.dropFirst("library-".count))
        }
    }
    var identifier: MusicItemID {
        switch self {
        case .song(let value): return value.id
        case .album(let value): return value.id
        case .playlist(let value): return value.id
        case .artist(let value): return value.id
        case .video(let value): return value.id
        case .station(let value): return value.id
        case .libraryFavorite(let node): return MusicItemID(node.id)
        }
    }
    var title: String {
        switch self {
        case .song(let value): return value.title
        case .album(let value): return value.title
        case .playlist(let value): return value.name
        case .artist(let value): return value.name
        case .video(let value): return value.title
        case .station(let value): return value.name
        case .libraryFavorite(let node): return node.name
        }
    }
    var detail: String {
        switch self {
        case .song(let value): return [value.artistName, value.albumTitle].compactMap { $0 }.joined(separator: " · ")
        case .album(let value): return value.artistName
        case .playlist(let value): return value.curatorName ?? AppLocalized("Playlist")
        case .artist: return MusicSection.artists.title
        case .video(let value): return value.artistName
        case .station(let value): return value.stationProviderName ?? MusicSection.stations.title
        case .libraryFavorite(let node): return node.detail
        }
    }
    var artwork: Artwork? {
        switch self {
        case .song(let value): return value.artwork
        case .album(let value): return value.artwork
        case .playlist(let value): return value.artwork
        case .artist(let value): return value.artwork
        case .video(let value): return value.artwork
        case .station(let value): return value.artwork
        case .libraryFavorite: return nil
        }
    }

    func add() async throws {
        switch self {
        case .song(let song): try await MusicLibrary.shared.add(song)
        case .album(let album): try await MusicLibrary.shared.add(album)
        case .playlist(let playlist): try await MusicLibrary.shared.add(playlist)
        case .video(let video): try await MusicLibrary.shared.add(video)
        case .artist, .station, .libraryFavorite: throw MusicProblem.unsupported
        }
    }

    static func catalogMatch(for node: MusicCloudLibrary.Node) async throws -> Self {
        let identifier = try await MusicCloudLibrary.catalogID(for: node)
        let item: Self?
        switch node.type {
        case "library-songs":
            item = try await MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: identifier)
                .response().items.first.map(Self.song)
        case "library-albums":
            item = try await MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: identifier)
                .response().items.first.map(Self.album)
        case "library-playlists":
            item = try await MusicCatalogResourceRequest<Playlist>(matching: \.id, equalTo: identifier)
                .response().items.first.map(Self.playlist)
        case "library-artists":
            item = try await MusicCatalogResourceRequest<Artist>(matching: \.id, equalTo: identifier)
                .response().items.first.map(Self.artist)
        case "library-music-videos":
            item = try await MusicCatalogResourceRequest<MusicVideo>(matching: \.id, equalTo: identifier)
                .response().items.first.map(Self.video)
        default: throw MusicProblem.unavailable
        }
        guard let item, item.identifier == identifier else { throw MusicProblem.unavailable }
        return item
    }

    static func search(_ query: String, section: MusicSection, offset: Int) async throws -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        var request: MusicCatalogSearchRequest
        switch section {
        case .albums: request = MusicCatalogSearchRequest(term: term, types: [Album.self])
        case .playlists: request = MusicCatalogSearchRequest(term: term, types: [Playlist.self])
        case .artists: request = MusicCatalogSearchRequest(term: term, types: [Artist.self])
        case .videos: request = MusicCatalogSearchRequest(term: term, types: [MusicVideo.self])
        case .stations: request = MusicCatalogSearchRequest(term: term, types: [Station.self])
        default: request = MusicCatalogSearchRequest(term: term, types: [Song.self])
        }
        request.limit = 25
        request.offset = offset
        let response = try await request.response()
        switch section {
        case .albums: return response.albums.map(Self.album)
        case .playlists: return response.playlists.map(Self.playlist)
        case .artists: return response.artists.map(Self.artist)
        case .videos: return response.musicVideos.map(Self.video)
        case .stations: return response.stations.map(Self.station)
        default: return response.songs.map(Self.song)
        }
    }
}

enum MusicCloudLibrary {
    struct Node: Decodable, Identifiable, Hashable {
        struct Links: Decodable, Hashable {
            struct Items: Decodable, Hashable {
                let data: [Resource]
                let next: String?
            }
            let library: Items?
            let catalog: Items?
            #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
            let tracks: Items?
            #endif
        }
        struct Attributes: Decodable, Hashable {
            struct PlayParams: Decodable, Hashable { let catalogId: String? }
            let name: String?
            let artistName: String?
            let canEdit: Bool?
            let inFavorites: Bool?
            let albumName: String?
            let durationInMillis: Int?
            let curatorName: String?
            let playParams: PlayParams?
            let url: String?
        }
        let id: String
        let type: String
        let attributes: Attributes?
        let relationships: Links?
        var isFolder: Bool { type == "library-playlist-folders" }
        var name: String { attributes?.name ?? AppLocalized("Untitled") }
        var detail: String {
            [attributes?.artistName, attributes?.albumName, attributes?.curatorName]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    struct Resource: Decodable, Hashable {
        let id: String
        let type: String
        var isLibrary: Bool { type.hasPrefix("library-") }
        var category: String { isLibrary ? String(type.dropFirst("library-".count)) : type }
    }

    private struct Page: Decodable {
        let data: [Node]
        let next: String?
    }

    private static func endpoint(_ path: String, query: [URLQueryItem] = [], store: String? = nil) throws -> URL {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.music.apple.com"
        if let store {
            guard valid(store) else { throw MusicProblem.unavailable }
            parts.path = "/v1/catalog/\(store)/" + path
        } else {
            parts.path = "/v1/me/" + path
        }
        if !query.isEmpty { parts.queryItems = query }
        guard let url = parts.url else { throw MusicProblem.unavailable }
        return url
    }

    private static func valid(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".." && id.utf8.count <= 256 &&
        id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    struct ResponseError: LocalizedError {
        let status: Int
        var errorDescription: String? {
            String(format: AppLocalized("Apple Music returned HTTP %ld. Check Music before trying again."), status)
        }
    }

    private static func makeRequest(_ url: URL, method: String, body: [String: Any]?) throws -> URLRequest {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        req.httpMethod = method
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        try Task.checkCancellation()
        return req
    }

    private static func request(_ url: URL, method: String = "GET", body: [String: Any]? = nil) async throws -> Data {
        try await send(makeRequest(url, method: method, body: body))
    }

    private static func send(_ req: URLRequest) async throws -> Data {
        let response: MusicDataResponse
        do {
            response = try await MusicDataRequest(urlRequest: req).response()
        } catch let error as MusicDataRequest.Error {
            throw ResponseError(status: error.status)
        }
        let status = response.urlResponse.statusCode
        guard (200...299).contains(status) else { throw ResponseError(status: status) }
        return response.data
    }

    static func children(_ parent: Node?) async throws -> [Node] {
        let id = parent?.id ?? "p.playlistsroot"
        guard valid(id) else { throw MusicProblem.unavailable }
        let resource = parent?.isFolder == false ? "playlists/\(id)/tracks" : "playlist-folders/\(id)/children"
        return try await pages(endpoint("library/" + resource))
    }

    #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
    static func verifyRebuildCoverage(_ lists: [LocalMusicRebuild.List], membership: [String: String],
                                      ticket: LibraryReviewTicket) async throws {
        let inventory = try await pages(endpoint("library/playlists", query: [URLQueryItem(name: "include", value: "tracks")]))
        let affected = Set(lists.map(\.cloudID))
        let cloudIDs = Set(inventory.map(\.id))
        let libraryIDs = Set(membership.values)
        guard cloudIDs.count == inventory.count, affected.isSubset(of: cloudIDs),
              libraryIDs.count == membership.count else { throw MusicRebuildIssue.coverage }
        for playlist in inventory {
            try await ticket.checkMusicAccess()
            guard playlist.type == "library-playlists", valid(playlist.id) else { throw MusicRebuildIssue.coverage }
            if affected.contains(playlist.id) { continue }
            let tracks: [Resource]
            if let inline = playlist.relationships?.tracks, inline.next == nil {
                tracks = inline.data
            } else {
                tracks = try await children(playlist).map { Resource(id: $0.id, type: $0.type) }
            }
            for track in tracks {
                guard valid(track.id) else { throw MusicRebuildIssue.coverage }
                switch track.type {
                case "library-songs" where !libraryIDs.contains(track.id): continue
                case "songs" where membership[track.id] == nil: continue
                case "music-videos", "library-music-videos": continue
                default: throw MusicRebuildIssue.playlist(playlist.name)
                }
            }
        }
    }

    static func playlistOrder(id: String, name: String) async throws -> [String] {
        guard valid(id) else { throw MusicProblem.unavailable }
        let url = try endpoint("library/playlists/" + id)
        let page = try JSONDecoder().decode(Page.self, from: await request(url))
        guard page.next == nil, page.data.count == 1, let playlist = page.data.first,
              playlist.id == id, playlist.type == "library-playlists", playlist.attributes?.name == name,
              playlist.attributes?.canEdit == true else { throw MusicRebuildIssue.playlist(name) }
        var products: [String] = []
        for row in try await children(playlist) {
            let product: String
            switch row.type {
            case "songs": product = row.id
            case "library-songs":
                if let id = row.attributes?.playParams?.catalogId {
                    product = id
                } else {
                    product = try await catalogID(for: row).rawValue
                }
            default: throw MusicRebuildIssue.playlist(name)
            }
            guard LocalMusicRebuild.validProduct(product) else { throw MusicRebuildIssue.playlist(name) }
            products.append(product)
        }
        return products
    }

    static func rebuildMembership(_ ids: [String], store: String, checkFavorites: Bool? = nil) async throws -> [String: String] {
        guard !ids.isEmpty, ids.allSatisfy(LocalMusicRebuild.validProduct),
              try await MusicDataRequest.currentCountryCode == store else { throw MusicProblem.changed }
        var membership = [String: String]()
        for offset in stride(from: 0, to: ids.count, by: 25) {
            let batch = Array(ids.dropFirst(offset).prefix(25))
            var query = [URLQueryItem(name: "ids", value: batch.joined(separator: ",")),
                         URLQueryItem(name: "include", value: "library")]
            if checkFavorites != nil { query.append(favoriteAttribute) }
            let rows = try await pages(endpoint("songs", query: query, store: store))
            guard rows.count == batch.count, Set(rows.map(\.id)) == Set(batch) else { throw MusicProblem.unavailable }
            for row in rows {
                guard row.type == "songs", row.attributes?.playParams != nil else { throw MusicRebuildIssue.recording }
                let linked: [Resource]
                if let library = row.relationships?.library {
                    guard library.next == nil else { throw MusicRebuildIssue.recording }
                    linked = library.data
                } else {
                    let url = try endpoint("songs/\(row.id)/library", store: store)
                    linked = try await pages(url).map { Resource(id: $0.id, type: $0.type) }
                }
                guard linked.count <= 1, linked.allSatisfy({ $0.type == "library-songs" && valid($0.id) })
                else { throw MusicRebuildIssue.recording }
                membership[row.id] = linked.first?.id
                if let needsCloudCheck = checkFavorites {
                    guard let resource = linked.first else { throw MusicProblem.changed }
                    var favorite = row.attributes?.inFavorites
                    if needsCloudCheck && favorite == nil {
                        favorite = try await favoriteNode(resource).attributes?.inFavorites
                    }
                    if favorite == true || (needsCloudCheck && favorite != false) { throw MusicRebuildIssue.favorites }
                }
            }
        }
        return membership
    }

    struct AppendNotApplied: Error {
        let cause: Error
    }

    static func appendForRebuild(_ ids: [String], playlist: String) async throws {
        let req: URLRequest
        do {
            guard valid(playlist), !ids.isEmpty, Set(ids).count == ids.count,
                  ids.allSatisfy(LocalMusicRebuild.validProduct) else { throw MusicProblem.changed }
            let url = try endpoint("library/playlists/\(playlist)/tracks")
            req = try makeRequest(url, method: "POST", body: ["data": ids.map { ["id": $0, "type": "songs"] }])
        } catch {
            // Includes cancellation at the final check before dispatch.
            throw AppendNotApplied(cause: error)
        }
        do {
            _ = try await send(req)
        } catch let error as ResponseError where [400, 401, 403, 404, 405, 413, 415, 422].contains(error.status) {
            throw AppendNotApplied(cause: error)
        }
        // Even cancellation inside response() can be too late to prevent a write.
    }

    static func verifyEmptyFolder(id: String, name: String) async throws {
        guard valid(id), id != "p.playlistsroot" else { throw MusicProblem.unsupported }
        let url = try endpoint("library/playlist-folders/" + id)
        let page = try JSONDecoder().decode(Page.self, from: await request(url))
        guard page.data.count == 1, let folder = page.data.first, folder.id == id, folder.isFolder,
              folder.attributes?.name == name, try await children(folder).isEmpty else { throw MusicProblem.changed }
    }
    #endif

    private static func pages(_ url: URL) async throws -> [Node] {
        var next: URL? = url
        var seen = Set<URL>()
        var nodes: [Node] = []
        while let current = next {
            guard seen.insert(current).inserted else { throw MusicProblem.incomplete }
            let page = try JSONDecoder().decode(Page.self, from: await request(current))
            nodes.append(contentsOf: page.data)
            guard let link = page.next else { break }
            guard let candidate = URL(string: link, relativeTo: url)?.absoluteURL,
                  candidate.scheme == url.scheme, candidate.host == url.host, candidate.path == url.path,
                  candidate.port == nil, candidate.user == nil, candidate.password == nil else {
                throw MusicProblem.incomplete
            }
            next = candidate
        }
        return nodes
    }

    private static let favoriteAttribute = URLQueryItem(name: "extend", value: "inFavorites")

    static func favorites(_ section: MusicSection) async throws -> (items: [Node], unknown: Int) {
        guard [.songs, .artists, .albums, .playlists, .videos].contains(section) else { throw MusicProblem.unsupported }
        let url = try endpoint("library/" + section.rawValue, query: [favoriteAttribute])
        let items = try await pages(url)
        let unknown = items.filter { $0.attributes?.inFavorites == nil }.count
        return (items.filter { $0.attributes?.inFavorites == true }, unknown)
    }

    static func catalogID(for node: Node) async throws -> MusicItemID {
        let category = String(node.type.dropFirst("library-".count))
        guard ["songs", "albums", "playlists", "artists", "music-videos"].contains(category),
              node.type == "library-" + category, valid(node.id) else { throw MusicProblem.unavailable }
        let url = try endpoint("library/\(category)/\(node.id)/catalog")
        let page = try JSONDecoder().decode(Page.self, from: await request(url))
        guard page.data.count == 1, let target = page.data.first, target.type == category,
              valid(target.id) else { throw MusicProblem.unavailable }
        return MusicItemID(target.id)
    }

    struct FavoriteStatus: Equatable {
        let target: Resource
        let active: Bool?
    }

    private static func favoriteNode(_ target: Resource, includeLibrary: Bool = false) async throws -> Node {
        guard valid(target.id), ["songs", "artists", "albums", "playlists", "music-videos", "stations"].contains(target.category),
              target.type != "library-stations" else { throw MusicProblem.unavailable }
        let url: URL
        if target.isLibrary {
            url = try endpoint("library/\(target.category)/\(target.id)", query: [favoriteAttribute])
        } else {
            var query = [favoriteAttribute]
            if includeLibrary && ["songs", "albums", "playlists", "music-videos"].contains(target.type) {
                query.append(URLQueryItem(name: "include", value: "library"))
            }
            let store = try await MusicDataRequest.currentCountryCode
            url = try endpoint("\(target.type)/\(target.id)", query: query, store: store)
        }
        let page = try JSONDecoder().decode(Page.self, from: await request(url))
        guard page.next == nil, page.data.count == 1, let current = page.data.first,
              current.type == target.type, current.id == target.id else { throw MusicProblem.changed }
        return current
    }

    static func favoriteStatus(_ item: MusicCatalogItem, in libraryItem: Node?) async throws -> FavoriteStatus {
        if let node = libraryItem {
            guard node.type == "library-" + item.resource else { throw MusicProblem.changed }
            let ref = Resource(id: node.id, type: node.type)
            let current = try await favoriteNode(ref)
            guard current.name == node.name, current.detail == node.detail else { throw MusicProblem.changed }
            if case .libraryFavorite(let selected) = item {
                guard selected.id == node.id, selected.type == node.type else { throw MusicProblem.changed }
            } else {
                guard try await catalogID(for: current) == item.identifier else { throw MusicProblem.changed }
            }
            return FavoriteStatus(target: ref, active: current.attributes?.inFavorites)
        }
        if case .libraryFavorite = item { throw MusicProblem.changed }
        let ref = Resource(id: item.identifier.rawValue, type: item.resource)
        let current = try await favoriteNode(ref, includeLibrary: true)
        if item.resource != "stations", let links = current.relationships?.library {
            guard links.next == nil, links.data.count <= 1 else { throw MusicProblem.changed }
            if let match = links.data.first {
                guard match.type == "library-" + item.resource else { throw MusicProblem.changed }
                let linked = try await favoriteNode(match)
                guard try await catalogID(for: linked) == item.identifier else { throw MusicProblem.changed }
                if let a = current.attributes?.inFavorites, let b = linked.attributes?.inFavorites, a != b {
                    throw MusicProblem.changed
                }
                return FavoriteStatus(target: match, active: linked.attributes?.inFavorites ?? current.attributes?.inFavorites)
            }
        }
        return FavoriteStatus(target: ref, active: current.attributes?.inFavorites)
    }

    @MainActor
    static func verifyFavorite(_ target: Resource, expected: Bool, ticket: LibraryReviewTicket) async -> Bool {
        await verifyFavorite(target, expected: expected, check: ticket.checkMusicAccess)
    }

    @MainActor
    private static func verifyFavorite(_ target: Resource, expected: Bool, check: () throws -> Void) async -> Bool {
        var consecutive = 0
        for delay in [0, 600, 1200, 2400, 4000, 6000] {
            do {
                try await Task.sleep(for: .milliseconds(delay))
                try check()
                let node = try await favoriteNode(target)
                try check()
                // A missing library record is never evidence of a successful unfavorite.
                consecutive = node.attributes?.inFavorites == expected ? consecutive + 1 : 0
                if consecutive == 2 { return true }
            } catch { return false }
        }
        return false
    }

    static func create(_ name: String, description: String, folder: Bool, in parent: Node?) async throws -> Node {
        let resource = folder ? "playlist-folders" : "playlists"
        var attributes = ["name": name]
        if !folder && !description.isEmpty { attributes["description"] = description }
        var body: [String: Any] = ["attributes": attributes]
        if let parent {
            guard parent.isFolder, valid(parent.id) else { throw MusicProblem.changed }
            body["relationships"] = ["parent": ["data": [["type": parent.type, "id": parent.id]]]]
        }
        let data = try await request(endpoint("library/" + resource), method: "POST", body: body)
        guard let page = try? JSONDecoder().decode(Page.self, from: data), page.data.count == 1,
              let created = page.data.first, created.type == "library-" + resource, valid(created.id),
              created.attributes?.name == name
        else { throw MusicProblem.uncertain }
        return created
    }

    private static func favoriteURL(_ target: Resource) throws -> URL {
        guard valid(target.id) else { throw MusicProblem.unavailable }
        let ids = URLQueryItem(name: "ids[\(target.type)]", value: target.id)
        return try endpoint("favorites", query: [ids])
    }

    @MainActor
    static func favorite(_ item: MusicCatalogItem, preview: FavoriteStatus, ticket: LibraryReviewTicket) async throws {
        let live = try await favoriteStatus(item, in: nil)
        guard live == preview, live.active != true else { throw MusicProblem.changed }
        try ticket.checkMusicAccess()
        _ = try await request(favoriteURL(live.target), method: "POST")
    }

    #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
    @MainActor
    static func removeFavorite(_ item: MusicCatalogItem, in libraryItem: Node?, preview: FavoriteStatus,
                               ticket: LibraryReviewTicket, confirmation: UUID) async throws {
        do {
            let live = try await favoriteStatus(item, in: libraryItem)
            guard live == preview, live.active == true else { throw MusicProblem.changed }
        } catch is ResponseError {
            throw MusicProblem.changed
        }
        let url = try favoriteURL(preview.target)
        try ticket.consumeMusicConfirmation(confirmation)
        _ = try await request(url, method: "DELETE")
    }
    #endif

    static func rating(_ item: MusicCatalogItem) async throws -> Int? {
        struct Ratings: Decodable {
            struct Entry: Decodable {
                struct Attributes: Decodable { let value: Int }
                let attributes: Attributes
            }
            let data: [Entry]
        }
        guard item.supportsRatings, valid(item.identifier.rawValue) else { throw MusicProblem.unavailable }
        let url = try endpoint("ratings/" + item.id)
        let page = try JSONDecoder().decode(Ratings.self, from: await request(url))
        return page.data.first?.attributes.value
    }

    static func rate(_ item: MusicCatalogItem, value: Int?) async throws {
        guard item.supportsRatings, valid(item.identifier.rawValue) else { throw MusicProblem.unavailable }
        let url = try endpoint("ratings/" + item.id)
        if let value {
            guard value == 1 || value == -1 else { throw MusicProblem.unsupported }
            _ = try await request(url, method: "PUT", body: ["type": "rating", "attributes": ["value": value]])
        } else {
            _ = try await request(url, method: "DELETE")
        }
    }
}

extension MusicCloudLibrary {
    static func catalogItems(_ ids: [String], kind: MusicSection) async throws -> [MusicCatalogItem] {
        guard !ids.isEmpty, ids.count <= 200, Set(ids).count == ids.count,
              ids.allSatisfy(valid) else { throw MusicToolError.invalid("Provide unique catalog IDs from search_catalog.") }
        var items = [MusicCatalogItem]()
        let size = kind == .songs ? 100 : 25
        for start in stride(from: 0, to: ids.count, by: size) {
            try Task.checkCancellation()
            let batch = ids.dropFirst(start).prefix(size).map { MusicItemID($0) }
            switch kind {
            case .songs:
                items += try await MusicImportSource.retryLimited {
                    var request = MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: batch)
                    request.limit = batch.count
                    let result = try await request.response()
                    return try await MusicLibraryService.batches(result.items).map(MusicCatalogItem.song)
                }
            case .albums:
                let request = MusicCatalogResourceRequest<Album>(matching: \.id, memberOf: batch)
                items += try await request.response().items.map(MusicCatalogItem.album)
            case .playlists:
                let request = MusicCatalogResourceRequest<Playlist>(matching: \.id, memberOf: batch)
                items += try await request.response().items.map(MusicCatalogItem.playlist)
            case .artists:
                let request = MusicCatalogResourceRequest<Artist>(matching: \.id, memberOf: batch)
                items += try await request.response().items.map(MusicCatalogItem.artist)
            case .videos:
                let request = MusicCatalogResourceRequest<MusicVideo>(matching: \.id, memberOf: batch)
                items += try await request.response().items.map(MusicCatalogItem.video)
            case .stations:
                let request = MusicCatalogResourceRequest<Station>(matching: \.id, memberOf: batch)
                items += try await request.response().items.map(MusicCatalogItem.station)
            default: throw MusicProblem.unsupported
            }
        }
        let matches = Dictionary(grouping: items) { $0.identifier.rawValue }
        // Never take the first result for an ambiguous ID or accept a substitute release.
        return ids.compactMap { matches[$0]?.count == 1 ? matches[$0]?.first : nil }
    }

    @MainActor
    static func favoriteHeadless(_ item: MusicCatalogItem) async throws {
        let status = try await favoriteStatus(item, in: nil)
        guard status.active != true else { return }
        try MusicWriteCoordinator.check()
        _ = try await request(favoriteURL(status.target), method: "POST")
        guard await verifyFavorite(status.target, expected: true, check: MusicWriteCoordinator.check)
        else { throw MusicProblem.uncertain }
    }

    #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
    @MainActor
    static func removeFavoriteHeadless(_ item: MusicCatalogItem, in libraryItem: Node?) async throws {
        let status = try await favoriteStatus(item, in: libraryItem)
        guard status.active == true else { throw MusicProblem.changed }
        try MusicWriteCoordinator.check()
        _ = try await request(favoriteURL(status.target), method: "DELETE")
        guard await verifyFavorite(status.target, expected: false, check: MusicWriteCoordinator.check)
        else { throw MusicProblem.uncertain }
    }
    #endif

    // Verify non-song catalog links by exact ID, without conflating the
    // catalog identifier with the library identifier returned by Apple.
    private static func linkedProducts(_ ids: [String], kind: String) async throws -> Set<String> {
        let store = try await MusicDataRequest.currentCountryCode
        var linked = Set<String>()
        for start in stride(from: 0, to: ids.count, by: 25) {
            let batch = ids.dropFirst(start).prefix(25)
            let query = [URLQueryItem(name: "ids", value: batch.joined(separator: ",")),
                         URLQueryItem(name: "include", value: "library")]
            let rows = try await pages(endpoint(kind, query: query, store: store))
            for row in rows where row.type == kind && batch.contains(row.id) {
                guard let library = row.relationships?.library, library.next == nil,
                      library.data.contains(where: { $0.type == "library-" + kind && valid($0.id) }) else { continue }
                linked.insert(row.id)
            }
        }
        return linked
    }

    enum AdditionStatus: String {
        case verified, pendingSync = "pending_sync", failed
    }

    @MainActor
    static func addToLibrary(_ items: [MusicCatalogItem], check: @escaping @MainActor () throws -> Void,
                             progress: @MainActor (MusicItemID, AdditionStatus) -> Void) async throws {
        guard let first = items.first else { return }
        guard items.allSatisfy({ $0.canAddToLibrary && $0.resource == first.resource && valid($0.identifier.rawValue) }),
              Set(items.map(\.identifier)).count == items.count else { throw MusicProblem.changed }
        var pending = Set<MusicItemID>()
        var stopped: Error?
        func record(_ id: MusicItemID, _ status: AdditionStatus) {
            if status == .pendingSync { pending.insert(id) }
            progress(id, status)
        }
        for start in stride(from: 0, to: items.count, by: 50) {
            let batch = Array(items.dropFirst(start).prefix(50))
            try check()
            if batch.count > 1 {
                let ids = batch.map { $0.identifier.rawValue }.joined(separator: ",")
                let query = URLQueryItem(name: "ids[\(first.resource)]", value: ids)
                let url = try endpoint("library", query: [query])
                do {
                    _ = try await MusicImportSource.retryLimited {
                        try check()
                        return try await request(url, method: "POST")
                    }
                    // HTTP 202 acknowledges the request, not individual IDs.
                    for item in batch { record(item.identifier, .pendingSync) }
                    continue
                } catch {
                    try check()
                    let status = MusicImportSource.httpStatus(error)
                    if ![400, 404, 422].contains(status ?? 0) {
                        // Never fan out authentication failures, an exhausted
                        // rate limit or a request with an ambiguous outcome.
                        let rejected = status.map { (400...499).contains($0) && $0 != 408 } ?? false
                        for item in batch { record(item.identifier, rejected ? .failed : .pendingSync) }
                        if rejected { throw error }
                        if start + batch.count < items.count { stopped = error }
                        break
                    }
                }
            }
            try await addIndividually(batch, check: check, progress: record)
        }

        // Share each fresh read across all submitted batches. Do not resubmit
        // an ID that is still absent when this bounded sync window closes.
        for delay in [0, 400, 1100] {
            guard !pending.isEmpty else { break }
            try await Task.sleep(for: .milliseconds(delay))
            try check()
            let verified: [MusicItemID]
            do {
                if first.resource == "songs" {
                    let fresh = try await MusicImportIndex.read()
                    verified = items.compactMap { item in
                        guard case .song(let song) = item, pending.contains(song.id),
                              fresh.containsVersion(song) else { return nil }
                        return song.id
                    }
                } else {
                    let linked = try await linkedProducts(pending.map(\.rawValue), kind: first.resource)
                    verified = pending.compactMap { linked.contains($0.rawValue) ? $0 : nil }
                }
            } catch {
                try check()
                if MusicImportSource.stopBatch(error) { throw error }
                continue
            }
            try check()
            for id in verified where pending.remove(id) != nil { progress(id, .verified) }
        }
        if let stopped { throw stopped }
    }

    @MainActor
    private static func addIndividually(_ batch: [MusicCatalogItem], check: @escaping @MainActor () throws -> Void,
                                        progress: @MainActor (MusicItemID, AdditionStatus) -> Void) async throws {
        try await withThrowingTaskGroup(of: (MusicItemID, AdditionStatus).self) { group in
            var remaining = batch.makeIterator()
            func enqueue(_ item: MusicCatalogItem) {
                group.addTask {
                    try await check()
                    do {
                        try await MusicImportSource.retryLimited {
                            try await check()
                            try await item.add()
                        }
                        return (item.identifier, .pendingSync)
                    } catch {
                        try await check()
                        if MusicImportSource.stopBatch(error) { throw error }
                        return (item.identifier, .failed)
                    }
                }
            }
            for _ in 0..<4 { if let item = remaining.next() { enqueue(item) } }
            while let (id, status) = try await group.next() {
                progress(id, status)
                if let item = remaining.next() { enqueue(item) }
            }
        }
    }
    static func appendTracks(_ songs: [Song], playlistID id: String) async throws {
        guard valid(id), id.hasPrefix("p."), !songs.isEmpty, songs.count <= 100,
              songs.allSatisfy({ $0.playParameters != nil }) else { throw MusicProblem.unavailable }
        let tracks = songs.map { ["id": $0.id.rawValue, "type": "songs"] }
        let url = try endpoint("library/playlists/\(id)/tracks")
        try await MusicWriteCoordinator.check()
        _ = try await request(url, method: "POST", body: ["data": tracks])
    }

    static func appendHeadless(_ songs: [Song], to snapshot: MusicPlaylistSnapshot) async throws {
        guard !songs.isEmpty, songs.allSatisfy({ $0.playParameters != nil }) else { throw MusicProblem.unavailable }
        let playlist = try await snapshot.validate()
        if playlist.id.rawValue.hasPrefix("p.") {
            try await appendTracks(songs, playlistID: playlist.id.rawValue)
        } else {
            // MusicKit can return a device-only ID. Never guess a cloud ID
            // from the name or replace an unrelated playlist's entire contents.
            var target = playlist
            var accepted = [String]()
            do {
                for song in songs {
                    try await MusicWriteCoordinator.check()
                    target = try await MusicLibrary.shared.add(song, to: target)
                    guard target.id == playlist.id else { throw MusicProblem.uncertain }
                    accepted.append(song.id.rawValue)
                }
            } catch {
                throw MusicToolError.partial(accepted, error.localizedDescription)
            }
        }
        guard await MusicPlaylistSnapshot.matchesSaved(id: playlist.id, name: playlist.name,
                entries: snapshot.entries, appended: songs) else { throw MusicProblem.uncertain }
    }
    static func createPlaylistHeadless(_ name: String, details: String?, songs: [Song]) async throws -> Playlist {
        guard songs.allSatisfy({ $0.playParameters != nil }) else { throw MusicProblem.unavailable }
        try await MusicWriteCoordinator.check()
        let playlist: Playlist
        if songs.isEmpty {
            playlist = try await MusicLibrary.shared.createPlaylist(name: name, description: details)
        } else {
            playlist = try await MusicLibrary.shared.createPlaylist(name: name, description: details, items: songs)
        }
        guard await MusicPlaylistSnapshot.matchesSaved(id: playlist.id, name: name, details: details, appended: songs)
        else { throw MusicProblem.uncertain }
        return playlist
    }

    static func editPlaylistHeadless(_ snapshot: MusicPlaylistSnapshot, action: MusicPlaylistEdit,
                                     reviewed: MusicReadSet) async throws {
        let original = snapshot.playlist
        let id = original.id.rawValue
        try reviewed.require(.playlist(id, original.name))
        var name = original.name
        var details = original.standardDescription ?? ""
        let order = try action.order(count: snapshot.entries.count)
        let entries = order.map { snapshot.entries[$0] }
        var replace = false
        switch action {
        case .rename(let value): name = value
        case .details(let value): details = value
        case .remove(let indices), .reorder(let indices):
            guard snapshot.editableItems else { throw MusicProblem.unsafeEntry }
            for index in indices { try reviewed.require(.entry(id, index, snapshot.entries[index].id.rawValue)) }
            replace = true
        }
        let target = try await snapshot.validate()
        try await MusicWriteCoordinator.check()
        let updated: Playlist
        if replace {
            updated = try await MusicLibrary.shared.edit(target, name: name, description: details, items: entries)
        } else {
            updated = try await MusicLibrary.shared.edit(target, name: name, description: details)
        }
        guard updated.id == original.id,
              await MusicPlaylistSnapshot.matchesSaved(id: updated.id,
                  name: name, details: details, entries: entries) else { throw MusicProblem.uncertain }
    }
}
