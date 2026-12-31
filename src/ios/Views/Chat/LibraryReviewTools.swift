import Combine
import MusicKit
import SwiftUI
import UIKit

/// The manual chooser and photo cleanup retain on-device review.
enum LibraryReviewKind {
    case chooser
    case music(lines: String, playlist: String, existing: String, destination: MusicImportDestination)
    case musicLibrary(section: MusicSection, query: String, entries: MusicPlaylistFilter)
    case photos(days: Int)
}

enum LibraryReviewDestination: Equatable {
    case chat(String?)
    case room(String)
}

@MainActor
final class LibraryReviewTicket: ObservableObject, Identifiable {
    typealias Result = (output: String, success: Bool)
    static let offers = PassthroughSubject<LibraryReviewTicket, Never>()

    let id = UUID()
    let kind: LibraryReviewKind
    let destination: LibraryReviewDestination?
    let sessionIsCurrent: @MainActor () -> Bool
    @Published private(set) var cancelled = false
    @Published var committing = false
    fileprivate var claimed = false
    private var appeared = false
    private var continuation: CheckedContinuation<Result, Never>?
    private var report: Result = ("Review closed. No changes were confirmed. Do not retry automatically.", true)
    private var musicWriteStarted = false
    private var musicConfirmation: (id: UUID, expires: ContinuousClock.Instant)?
    private var musicReports: [Result] = []
    private(set) var closed = false

    func confirmMusicChange(_ preview: UUID) {
        revokeMusicConfirmation()
        guard !closed, !cancelled, !committing, ExternalEntryGate.accessible,
              UIApplication.shared.applicationState == .active else { return }
        musicConfirmation = (preview, .now + .seconds(60))
    }

    func revokeMusicConfirmation() { musicConfirmation = nil }

    func consumeMusicConfirmation(_ preview: UUID) throws {
        defer { revokeMusicConfirmation() }
        try checkMusicAccess()
        guard committing, let approval = musicConfirmation, approval.id == preview,
              approval.expires > .now else { throw MusicProblem.interrupted }
    }

    func musicSummary(_ summary: String, success: Bool = true) {
        if !musicWriteStarted { record(summary, success: success) }
    }

    func startMusicReport() {
        musicWriteStarted = true
        record("Music change not yet confirmed. Do not retry automatically.", success: false)
    }

    func finishMusicReport() {
        musicReports.append(report)
        let prefix = musicReports.count > 8 ? "Last 8 operations only. " : ""
        let recent = musicReports.suffix(8)
        let results = recent.map { $0.output }.joined(separator: "\n")
        report = (prefix + results, recent.allSatisfy { $0.success })
        if musicReports.count > 9 { musicReports.removeFirst() }
    }

    init(_ kind: LibraryReviewKind, destination: LibraryReviewDestination? = nil,
         sessionIsCurrent: @escaping @MainActor () -> Bool = { true }) {
        self.kind = kind
        self.destination = destination
        self.sessionIsCurrent = sessionIsCurrent
    }

    func observePresentation() { appeared = true }

    /// Only aggregate counts cross back to the requesting chat. Keep the
    /// user's library, photos, asset handles and local edits out of tool output.
    func record(_ summary: String, success: Bool = true) { report = (summary, success) }

    func present() async -> Result {
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                guard !Task.isCancelled else {
                    waiter.resume(returning: ("Review cancelled.", false))
                    return
                }
                continuation = waiter
                Self.offers.send(self)
                guard claimed else {
                    finish(("Open the original conversation in Psyche, then use + → Library tools. No review was opened. Do not retry automatically.", false))
                    return
                }
                // A different sheet may already own this presentation host.
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    guard let self, !self.appeared, self.continuation != nil else { return }
                    self.cancel()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    func close() { finish(report) }

    private func cancel() {
        cancelled = true
        finish(("Review cancelled. No further actions are authorized. A previously confirmed operation may still finish.", false))
    }

    private func finish(_ result: Result) {
        closed = true
        revokeMusicConfirmation()
        let waiter = continuation
        continuation = nil
        waiter?.resume(returning: result)
    }
}

@MainActor
final class LibraryReviewPresenter: ObservableObject {
    @Published var presented: LibraryReviewTicket?
    // SwiftUI resets the item before onDismiss. Keep the exact ticket so a
    // swipe dismissal also completes the pending tool exactly once.
    private var active: LibraryReviewTicket?

    func open(_ ticket: LibraryReviewTicket) {
        guard active == nil, !ticket.claimed, !ticket.cancelled else { return }
        ticket.claimed = true
        active = ticket
        presented = ticket
    }

    func close() {
        let previous = active
        active = nil
        presented = nil
        previous?.close()
    }
}

struct LibraryReviewHost: ViewModifier {
    @ObservedObject var presenter: LibraryReviewPresenter
    let destination: LibraryReviewDestination
    var available = true
    @Environment(\.scenePhase) private var phase
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .onAppear { visible = true }
            .onDisappear {
                visible = false
                if presenter.presented?.committing != true { presenter.close() }
            }
            .onChange(of: destination) { _ in presenter.close() }
            .onReceive(LibraryReviewTicket.offers) { ticket in
                guard visible, available, phase == .active, ticket.destination == destination else { return }
                presenter.open(ticket)
            }
            .sheet(item: $presenter.presented, onDismiss: presenter.close) { ticket in
                LibraryReviewSheet(ticket: ticket)
                    .appFontScale()
                    .onAppear { ticket.observePresentation() }
                    .onReceive(ticket.$cancelled) { cancelled in
                        if cancelled && !ticket.committing { presenter.close() }
                    }
                    .onReceive(ticket.$committing) { committing in
                        if !committing && ticket.cancelled { presenter.close() }
                    }
            }
    }
}

enum LibraryReviewTool {
    static let music = "apple_music_import"
    static let musicLibrary = "apple_music_library"
    static let photos = "photo_cleanup_review"

    static var deviceActions: String {
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        return """
        For deletion read songs with review_action and exact persistent_ids (album_id for remove_album). Read every page. List affected playlists and favorites. remove_songs and remove_album also remove playlist entries. remove_keep_playlists preserves entries. Never switch modes or proceed on incomplete impacts. For delete_playlist read all playlist_tracks pages. For move_playlist and delete_empty_folder check playlists including folders. For remove_favorite verify favorites or search_catalog. For set_rule read status and explain the persistent system-wide effect. Never clear a rating or delete music to unfavorite it.
        """
        #else
        return "This build can edit playlists created by Psyche. Removing playlist entries leaves library songs intact. Library deletion, unfavoriting and changing system settings are unavailable."
        #endif
    }

    static let workflow = """
    No sheets. For capabilities use status only. For queries use reads only, without review_action. Before any change verify exact targets with read actions. On the final read include review_action and ALL intended write fields (use status for previously read targets). Each preview replaces the previous proposal. Wait for review_ready. Show action, title, artist, album, version, duration, destination and effects in chat. STOP for explicit approval in a new user message or a new user_ask card. Then use that exact action and fields once, omitting review_action. A denial, dismissal or timeout cancels the proposal. Never reuse approval for another change. If ambiguous, missing or changed show candidates and ask again. Never guess, use shell tools, automatically repeat a write or claim unverified success.
    """

    static let libraryDefinition: AgentToolDefinition = {
        func array(_ hint: String, _ type: AgentSchemaNode, max: Int = 100) -> AgentToolParam {
            AgentToolParam(type: .array, description: hint,
                           schema: .array(description: hint, items: type, minItems: 1, maxItems: max))
        }
        var parameters: [String: AgentToolParam] = [
            "tool_title": .init(type: .string, description: "Brief localized title."),
            "action": .init(type: .string, description: "Read first. Writes require explicit confirmation in chat.",
                            enumValues: MusicToolAction.allCases.map(\.rawValue)),
            "review_action": .init(type: .string, description: "Read-only preview of this exact change. Supply its write fields too. Wait for approval after review_ready.",
                                   enumValues: MusicToolAction.allCases.filter { !$0.readOnly }.map(\.rawValue)),
            "query": .init(type: .string, description: "Search text. For playlist_tracks this filters entries without renumbering."),
            "songs": .init(type: .string, description: "resolve_songs: one Title - Artist or Apple Music song, album or playlist URL per line."),
            "kind": .init(type: .string, description: "Catalog or favorites category. Default songs.",
                          enumValues: ["songs", "albums", "playlists", "artists", "music-videos", "stations"]),
            "store_ids": array("Unique catalog IDs as strings, in order. Up to 100 tracks per playlist write, one item for favorite/rate.",
                               .string(description: nil), max: 200),
            "playlist_id": .init(type: .string, description: "Exact playlist_id from playlists. Never use a name as an ID."),
            "playlist_name": .init(type: .string, description: "New playlist/folder name, or new name for edit_playlist."),
            "description": .init(type: .string, description: "Playlist description. Empty clears it."),
            "track_indices": array("Remove these zero-based entry indices only. For edits supply exactly one change.",
                                   .integer(description: nil), max: 2000),
            "new_order": array("Full permutation of original zero-based indices.", .integer(description: nil), max: 2000),
            "rating": .init(type: .integer, description: "1 like, -1 suggest less, 0 clear rating."),
            "limit": .init(type: .integer, description: "Page size, default 50, max 200. Follow next_offset when has_more."),
            "offset": .init(type: .integer, description: "Zero-based result offset.")
        ]
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        parameters["persistent_ids"] = array("Exact library song persistent_id strings from songs. Never catalog IDs.",
                                            .string(description: nil))
        parameters["album_id"] = .init(type: .string, description: "Exact album_persistent_id from songs.")
        parameters["folder_id"] = .init(type: .string, description: "Folder playlist_id for moving or deleting an empty folder.")
        parameters["library_id"] = .init(type: .string, description: "Exact library_id from favorites, instead of store_ids.")
        parameters["rule"] = .init(type: .string, description: "System auto-add setting.", enumValues: ["playlist", "favorite"])
        parameters["enabled"] = .init(type: .boolean, description: "Confirmed system setting.")
        #endif
        return AgentToolDefinition(name: musicLibrary,
            description: "Manage Apple Music directly and return paged JSON. \(workflow) \(deviceActions)",
            parameters: parameters, required: ["tool_title", "action"],
            propertyOrdering: ["tool_title", "action"] + parameters.keys.filter { !["tool_title", "action"].contains($0) }.sorted())
    }()

    static let photoDefinition = AgentToolDefinition(
        name: photos,
        description: "Open an on-device photo review for duplicates and very similar images. User chooses scope, starts the scan and reviews keepers. Never export pictures or delete with shell commands for this task. Only aggregate counts are returned.",
        parameters: [
            "tool_title": AgentToolParam(type: .string, description: "Brief localized title for this review."),
            "days": AgentToolParam(type: .integer, description: "Suggested number of recent days to include. Omit to let the user choose.")
        ],
        required: ["tool_title"],
        propertyOrdering: ["tool_title", "days"]
    )
}

enum MusicToolAction: String, CaseIterable, Decodable {
    case status, songs, playlists, playlistTracks = "playlist_tracks", favorites
    case search = "search_catalog", resolve = "resolve_songs", duplicates, versions
    case add = "add_to_library", create = "create_playlist", folder = "create_folder"
    case append = "add_to_playlist", edit = "edit_playlist", favorite, rate
    #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
    case remove = "remove_songs", keep = "remove_keep_playlists", removeAlbum = "remove_album"
    case delete = "delete_playlist", move = "move_playlist", deleteFolder = "delete_empty_folder"
    case unfavorite = "remove_favorite", setRule = "set_rule"
    #endif

    var readOnly: Bool {
        switch self {
        case .status, .songs, .playlists, .playlistTracks, .favorites, .search, .resolve, .duplicates, .versions: return true
        default: return false
        }
    }

    // In particular, never interpret an entry removal as permission to delete
    // the playlist, or a playlist destination as permission to add to library.
    var writeParameters: Set<String> {
        switch self {
        case .add, .favorite: return ["store_ids", "kind"]
        case .rate: return ["store_ids", "kind", "rating"]
        case .create: return ["playlist_name", "description", "store_ids", "kind"]
        case .folder: return ["playlist_name"]
        case .append: return ["playlist_id", "store_ids", "kind"]
        case .edit: return ["playlist_id", "playlist_name", "description", "track_indices", "new_order"]
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        case .remove, .keep: return ["persistent_ids"]
        case .removeAlbum: return ["album_id"]
        case .delete: return ["playlist_id"]
        case .move: return ["playlist_id", "folder_id"]
        case .deleteFolder: return ["folder_id"]
        case .unfavorite: return ["library_id", "store_ids", "kind"]
        case .setRule: return ["rule", "enabled"]
        #endif
        default: return []
        }
    }
}

struct MusicToolRow {
    var fields: [String: Any]
    var keys: Set<MusicReadKey>
    init(_ fields: [String: Any], keys: Set<MusicReadKey> = []) {
        self.fields = fields
        self.keys = keys
    }

    static func song(_ song: Song, index: MusicImportIndex? = nil, catalog: Bool = false) -> Self {
        let id = catalog ? song.id.rawValue : MusicSongIdentity(song).storeID
        var row = Self(["title": song.title, "artist": song.artistName, "album": song.albumTitle ?? "",
                        "version": MusicCollectionIndex.versionHint(song.title), "playable": song.playParameters != nil])
        if !catalog { row.fields["library_id"] = song.id.rawValue }
        row.fields["duration_seconds"] = song.duration
        row.fields["isrc"] = song.isrc
        row.fields["track_number"] = song.trackNumber
        row.fields["disc_number"] = song.discNumber
        row.fields["in_library"] = index?.containsVersion(song)
        row.fields["recording_in_library"] = index?.contains(song)
        if let id {
            row.fields["store_id"] = id
            row.keys.insert(.catalog("songs", id))
        }
        return row
    }

    static func catalog(_ item: MusicCatalogItem, index: MusicImportIndex?) -> Self {
        if case .song(let song) = item { return .song(song, index: index, catalog: true) }
        return Self(["store_id": item.identifier.rawValue, "kind": item.resource, "title": item.title,
                     "detail": item.detail], keys: [.catalog(item.resource, item.identifier.rawValue)])
    }
}

struct MusicToolResult {
    var fields: [String: Any]
    var keys: Set<MusicReadKey>
    init(_ fields: [String: Any], keys: Set<MusicReadKey> = []) {
        self.fields = fields
        self.keys = keys
    }

    static func failure(_ message: String) -> Self {
        Self(["error": String(message.prefix(1000)), "candidates": [], "retry_automatically": false])
    }

    func output(_ action: String) -> LibraryReviewTicket.Result {
        var json = fields
        let success = fields["error"] == nil
        json["ok"] = success
        json["action"] = action
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes]),
              data.count < 15_000 else {
            return (#"{"ok":false,"error":"Result too large. Narrow the query. Do not repeat a write."}"#, false)
        }
        return (String(decoding: data, as: UTF8.self), success)
    }
}

struct MusicToolPage {
    let offset: Int
    let limit: Int

    // Leave space for the envelope below the native tool's 15k truncation limit.
    // Never split a row or mark an ID as reviewed if it did not fit.
    func rows<T>(_ values: [T], extra: [String: Any] = [:], transform: (T) -> MusicToolRow) -> MusicToolResult {
        var result = MusicToolResult(extra)
        var items = [[String: Any]]()
        var bytes = (try? JSONSerialization.data(withJSONObject: extra).count) ?? 0
        for value in values.dropFirst(offset).prefix(limit) {
            let row = transform(value)
            guard let encoded = try? JSONSerialization.data(withJSONObject: row.fields),
                  bytes + encoded.count + 1 <= 14_000 else {
                if items.isEmpty { return .failure("One item exceeds the output budget. Narrow the query or inspect it in Music.") }
                break
            }
            bytes += encoded.count + 1
            items.append(row.fields)
            result.keys.formUnion(row.keys)
        }
        result.fields["items"] = items
        result.fields["offset"] = offset
        result.fields["total"] = values.count
        result.fields["has_more"] = offset + items.count < values.count
        if offset + items.count < values.count { result.fields["next_offset"] = offset + items.count }
        return result
    }
}

private struct MusicToolRequest: Decodable {
    let action: MusicToolAction
    let reviewAction: MusicToolAction?
    let query, songs, playlistId, playlistName, description, kind: String?
    let storeIds: [String]?
    let trackIndices, newOrder: [Int]?
    let rating, limit, offset: Int?
    #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
    let persistentIds: [String]?
    let albumId, folderId, libraryId, rule: String?
    let enabled: Bool?
    #endif

    var page: MusicToolPage {
        MusicToolPage(offset: min(1_000_000, max(0, offset ?? 0)), limit: min(200, max(1, limit ?? 50)))
    }
    var search: String { (query ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    var category: MusicSection { MusicSection(rawValue: kind ?? "songs") ?? .songs }

    static func parse(_ args: [String: Any], legacy: Bool) throws -> Self {
        var input = args.filter { !($0.value is NSNull) }
        for key in ["action", "review_action", "kind", "playlist_id", "playlist_name", "description",
                    "folder_id", "album_id", "library_id", "rule", "destination", "existing_playlist"] {
            if let value = input[key] as? String { input[key] = value.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        for key in ["store_ids", "persistent_ids"] {
            if let values = input[key] as? [String] {
                input[key] = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
        }
        if legacy {
            // An old text proposal can only resolve candidates. A confirmed
            // follow-up with exact catalog IDs may use the same legacy name.
            let mode = input.removeValue(forKey: "destination") as? String
            let existing = input.removeValue(forKey: "existing_playlist") as? String
            if input["store_ids"] == nil {
                input["action"] = "resolve_songs"
            } else if mode == "both" || (mode == "library" && (existing != nil || input["playlist_id"] != nil || input["playlist_name"] != nil)) {
                throw MusicToolError.invalid("Confirm library and playlist destinations separately with apple_music_library.")
            } else if input["playlist_id"] != nil {
                input["action"] = "add_to_playlist"
            } else if existing != nil || (mode == "playlist" && input["playlist_name"] == nil) {
                throw MusicToolError.invalid("Resolve the playlist ID and confirm each destination using apple_music_library.")
            } else {
                input["action"] = input["playlist_name"] == nil ? "add_to_library" : "create_playlist"
            }
            if input["store_ids"] != nil { input.removeValue(forKey: "songs") }
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let schema = LibraryReviewTool.libraryDefinition.parameters
        guard Set(input.keys).isSubset(of: schema.keys), JSONSerialization.isValidJSONObject(input),
              let data = try? JSONSerialization.data(withJSONObject: input), data.count <= 262_144,
              let request = try? decoder.decode(Self.self, from: data),
              request.kind.map({ schema["kind"]?.enumValues?.contains($0) == true }) ?? true,
              request.search.utf8.count <= 4096,
              (request.description?.count ?? 0) <= 1000, (request.playlistName?.count ?? 0) <= 100,
              (request.trackIndices?.count ?? 0) <= 2000, (request.newOrder?.count ?? 0) <= 2000
        else { throw MusicToolError.invalid("Use a supported action and schema. Supply exact IDs as strings, indices as integers.") }
        if let proposed = request.reviewAction {
            guard request.action.readOnly, !proposed.readOnly else {
                throw MusicToolError.invalid("review_action is only for a read that previews a write.")
            }
        }
        let operation = request.reviewAction ?? request.action
        if let ids = request.storeIds {
            let maximum = [.create, .append].contains(operation) ? 100 : 200
            guard !ids.isEmpty, ids.count <= maximum, ids.count == Set(ids).count,
                  ids.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 256 }) else {
                throw MusicToolError.invalid("Use 1–\(maximum) unique store_ids from catalog results.")
            }
        }
        if !operation.readOnly {
            let readFields: Set<String> = request.action.readOnly ? ["review_action", "songs", "query", "offset", "limit"] : []
            let extra = Set(input.keys).subtracting(["action", "tool_title"]).subtracting(readFields).subtracting(operation.writeParameters)
            guard extra.isEmpty else {
                throw MusicToolError.invalid("Unexpected parameters for this change: " + extra.sorted().joined(separator: ", "))
            }
        }
        return request
    }

    func fingerprint() throws -> MusicWriteFingerprint {
        let operation = reviewAction ?? action
        let ids = storeIds ?? []
        if [.create, .append].contains(operation), category != .songs {
            throw MusicToolError.invalid("Playlist tracks require kind songs.")
        }
        func playlist() throws -> String {
            guard let id = playlistId, !id.isEmpty else { throw MusicToolError.invalid("Specify playlist_id.") }
            return id
        }
        switch operation {
        case .folder: return .folder(try name())
        case .create: return .create(try name(), description ?? "", ids)
        case .append:
            guard !ids.isEmpty else { throw MusicToolError.invalid("Specify store_ids.") }
            return .append(try playlist(), ids)
        case .edit: return .edit(try playlist(), try editAction())
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        case .remove, .keep:
            let targets = try (persistentIds ?? []).map(deviceID)
            guard !targets.isEmpty, targets.count <= 100, Set(targets).count == targets.count else {
                throw MusicToolError.invalid("Supply 1–100 unique persistent_ids from songs.")
            }
            return .remove(operation, targets.sorted())
        case .removeAlbum: return .album(try deviceID(albumId))
        case .delete: return .delete(try deviceID(playlistId))
        case .move: return .move(try deviceID(playlistId), try deviceID(folderId))
        case .deleteFolder: return .deleteFolder(try deviceID(folderId))
        case .unfavorite where libraryId != nil:
            guard let id = libraryId, !id.isEmpty, ids.isEmpty else { throw MusicProblem.changed }
            return .unfavorite(category.rawValue, id)
        case .setRule:
            guard let enabled, let rule, ["playlist", "favorite"].contains(rule) else {
                throw MusicToolError.invalid("Specify the rule and enabled.")
            }
            return .rule(rule, enabled)
        #endif
        default:
            guard !operation.readOnly, !ids.isEmpty, operation == .add || ids.count == 1 else {
                throw MusicToolError.invalid("Provide exact store_ids for the proposed action.")
            }
            if operation == .rate, ![-1, 0, 1].contains(rating ?? 2) {
                throw MusicToolError.invalid("Use -1, 0 or 1.")
            }
            return .catalog(operation, category.rawValue, ids.sorted(), rating)
        }
    }

    func name() throws -> String {
        guard let value = playlistName?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            throw MusicToolError.invalid("A nonempty playlist_name is required.")
        }
        return value
    }

    func editAction() throws -> MusicPlaylistEdit {
        let supplied = [playlistName != nil, description != nil, trackIndices != nil, newOrder != nil]
        guard supplied.filter({ $0 }).count == 1 else {
            throw MusicToolError.invalid("Supply exactly one of playlist_name, description, track_indices or new_order.")
        }
        if playlistName != nil { return .rename(try name()) }
        if let description { return .details(description) }
        if let trackIndices { return .remove(trackIndices.sorted()) }
        return .reorder(newOrder ?? [])
    }

    #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
    func deviceID(_ value: String?) throws -> UInt64 {
        guard let value, let id = UInt64(value), id != 0, String(id) == value else {
            throw MusicToolError.invalid("Read songs or playlists first. Use an exact nonzero persistent ID string.")
        }
        return id
    }
    #endif
}


private extension MusicToolRequest {
    func read() async throws -> MusicToolResult {
        switch action {
        case .status:
            let authorized = MusicAuthorization.currentStatus == .authorized
            var result = MusicToolResult(["authorized": authorized, "authorization": String(describing: MusicAuthorization.currentStatus),
                                          "actions": MusicToolAction.allCases.map(\.rawValue)], keys: [.status])
            #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
            if authorized {
                result.fields["can_remove_songs"] = PSLocalMusicAvailable(.removeSongs)
                result.fields["can_keep_playlists"] = PSLocalMusicAvailable(.keepPlaylists)
                result.fields["can_delete_playlist"] = PSLocalMusicAvailable(.removePlaylist)
                for (name, rule) in [("favorite", PSLocalLibraryRule.favorite), ("playlist", .playlist)] {
                    if let value = PSLocalReadRule(rule)?.int64Value {
                        result.fields[name + "_auto_add"] = value == 1
                        result.fields[name + "_can_change"] = PSLocalCanChangeRule(rule)
                        result.keys.insert(.rule(name, value))
                    }
                }
            }
            #endif
            return result
        case .songs:
            #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
            return try await LocalMusicLibrary.shared.headlessSongs(query: search, ids: try (persistentIds ?? []).map(deviceID),
                albumID: try albumId.map(deviceID), page: page, reviewAction: reviewAction)
            #else
            return try await collection(.songs)
            #endif
        case .duplicates, .versions:
            return try await collection(action == .duplicates ? .duplicates : .versions)
        case .playlists:
            #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
            if let result = try? await LocalMusicLibrary.shared.headlessPlaylists(query: search, page: page),
               (result.fields["total"] as? Int ?? 0) > 0 { return result }
            #endif
            let terms = MusicSearchTerms(search)
            let lists = try await MusicLibraryService.all(Playlist.self).filter { terms.matches($0.name) }
                .sorted { $0.id.rawValue < $1.id.rawValue }
            return page.rows(lists) { playlist in
                let id = playlist.id.rawValue
                var row = MusicToolRow(["playlist_id": id, "name": playlist.name, "is_folder": false,
                                        "creator": playlist.curatorName ?? ""], keys: [.playlist(id, playlist.name)])
                row.fields["count"] = playlist.entries.flatMap { $0.hasNextBatch ? nil : $0.count }
                return row
            }
        case .playlistTracks:
            guard let id = playlistId, !id.isEmpty else { throw MusicToolError.invalid("Choose playlist_id from playlists.") }
            #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
            if let value = try? deviceID(id) {
                return try await LocalMusicLibrary.shared.headlessTracks(value, query: search, page: page)
            }
            #endif
            let snapshot = try await MusicLibraryService.snapshot(MusicItemID(id))
            let items = snapshot.entries
            let terms = MusicSearchTerms(search)
            let matches = items.enumerated().filter { _, entry in
                terms.matches([entry.title, entry.artistName, entry.albumTitle ?? ""].joined(separator: " "))
            }
            let extra: [String: Any] = ["playlist_id": id, "name": snapshot.playlist.name,
                "description": snapshot.playlist.standardDescription ?? "", "count": items.count]
            var result = page.rows(matches, extra: extra) { position, entry in
                var row = MusicToolRow(["title": entry.title, "artist": entry.artistName, "album": entry.albumTitle ?? ""])
                if case .song(let song) = entry.item { row = .song(song) }
                row.fields["index"] = position
                row.fields["entry_id"] = entry.id.rawValue
                row.fields["duration_seconds"] = entry.duration
                row.keys.insert(.entry(id, position, entry.id.rawValue))
                return row
            }
            result.keys.insert(.playlist(id, snapshot.playlist.name))
            result.keys.insert(.entryCount(id, items.count))
            return result
        case .favorites:
            let favorites = try await MusicCloudLibrary.favorites(category)
            let terms = MusicSearchTerms(search)
            let matches = favorites.items.filter { terms.matches($0.name + " " + $0.detail) }
            return page.rows(matches, extra: ["unknown": favorites.unknown]) { node in
                var row = MusicToolRow(["library_id": node.id, "title": node.name, "detail": node.detail,
                                        "kind": category.rawValue, "version": MusicCollectionIndex.versionHint(node.name)],
                                       keys: [.favorite(category.rawValue, node.id)])
                row.fields["artist"] = node.attributes?.artistName
                row.fields["album"] = node.attributes?.albumName
                row.fields["duration_ms"] = node.attributes?.durationInMillis
                if let id = node.attributes?.playParams?.catalogId {
                    row.fields["store_id"] = id
                    row.keys.insert(.catalog(category.rawValue, id))
                }
                return row
            }
        case .search, .resolve:
            async let index: MusicImportIndex? = category == .songs ? try? MusicLibraryService.previewIndex() : nil
            if let ids = storeIds {
                let items = try await MusicCloudLibrary.catalogItems(ids, kind: category)
                let library = await index
                let found = Set(items.map { $0.identifier.rawValue })
                return page.rows(items, extra: ["missing_ids": ids.filter { !found.contains($0) }]) {
                    .catalog($0, index: library)
                }
            }
            if action == .resolve {
                let lines = try MusicImportSource.lines(songs ?? search)
                guard lines.count <= 200 else { throw MusicImportSource.Issue.tooLarge }
                let matches = try await MusicLibraryService.previewMatches(lines)
                let library = await index
                let options = matches.enumerated().flatMap { i, line in
                    (0..<max(1, line.options.count)).map { (i, $0) }
                }
                return page.rows(options, extra: ["input_count": matches.count]) { i, j in
                    let line = matches[i]
                    var row = line.options.isEmpty ? MusicToolRow(["error": line.note ?? "No match"]) :
                        .song(line.options[j], index: library, catalog: true)
                    row.fields["input"] = line.input
                    row.fields["input_index"] = i
                    row.fields["candidate_count"] = line.options.count
                    return row
                }
            }
            guard !search.isEmpty else { throw MusicImportSource.Issue.empty }
            let values = try await MusicImportSource.retryLimited {
                try await MusicCatalogItem.search(search, section: category, offset: page.offset)
            }
            let library = await index
            let window = MusicToolPage(offset: 0, limit: page.limit)
            var result = window.rows(values) { .catalog($0, index: library) }
            let count = (result.fields["items"] as? [[String: Any]])?.count ?? 0
            result.fields["offset"] = page.offset
            result.fields["total"] = page.offset + values.count
            result.fields["total_is_lower_bound"] = values.count == 25
            if count < values.count || values.count == 25 {
                result.fields["has_more"] = true
                result.fields["next_offset"] = page.offset + count
            }
            return result
        default: throw MusicProblem.unsupported
        }
    }

    func collection(_ section: MusicSection) async throws -> MusicToolResult {
        let library = try await MusicLibraryService.previewCollection()
        let groups = try await library.results(section, query: search)
        let rows = groups.enumerated().flatMap { i, group in group.songs.map { (i, $0) } }
        return page.rows(rows) { group, song in
            var row = MusicToolRow.song(song)
            row.fields["in_library"] = true
            if section != .songs { row.fields["group"] = group }
            return row
        }
    }
}


private extension MusicToolRequest {
    func candidates(_ message: String) async -> MusicToolResult {
        var fields: [String: Any] = ["action": "playlists", "limit": 10, "query": search]
        switch action {
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        case .remove, .keep, .removeAlbum:
            fields["action"] = "songs"
            if search.isEmpty {
                fields["persistent_ids"] = persistentIds
                fields["album_id"] = albumId
            }
        case .unfavorite where libraryId != nil:
            fields["action"] = "favorites"
            fields["kind"] = category.rawValue
        case .setRule: return .failure(message)
        #endif
        case .edit where playlistId != nil:
            fields["action"] = "playlist_tracks"
            fields["playlist_id"] = playlistId
        case .add, .favorite, .rate, .create:
            fields["action"] = "search_catalog"
            fields["store_ids"] = storeIds
            fields["kind"] = category.rawValue
        default: break
        }
        guard let request = try? Self.parse(fields, legacy: false),
              var result = try? await request.read() else { return .failure(message) }
        result.fields["candidates"] = result.fields.removeValue(forKey: "items")
        result.fields["error"] = message
        result.fields["retry_automatically"] = false
        return result
    }


    func write(reviewed: MusicReadSet) async throws -> MusicToolResult {
        guard search.isEmpty else {
            throw MusicToolError.invalid("Use a read-only search, review candidates and pass only exact IDs for changes.")
        }
        switch action {
        case .folder:
            try reviewed.require(.status)
            let created = try await MusicCloudLibrary.create(name(), description: "", folder: true, in: nil)
            return MusicToolResult(["cloud_id": created.id, "name": created.name])
        case .edit:
            guard let id = playlistId else { throw MusicToolError.invalid("Read playlists and choose playlist_id.") }
            let edit = try editAction()
            #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
            if let value = try? deviceID(id) {
                try await LocalMusicLibrary.shared.headlessEditPlaylist(persistentID: value, action: edit, reviewed: reviewed)
                return MusicToolResult(["playlist_id": id, "verified": true])
            }
            #endif
            let snapshot = try await MusicLibraryService.snapshot(MusicItemID(id))
            try await MusicCloudLibrary.editPlaylistHeadless(snapshot, action: edit, reviewed: reviewed)
            return MusicToolResult(["playlist_id": id, "verified": true])
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        case .remove, .keep, .removeAlbum, .delete:
            let local = LocalMusicLibrary.shared
            let plan: LocalMusicPlan
            if action == .delete {
                plan = try await local.headlessDeletePlaylist(persistentID: deviceID(playlistId), reviewed: reviewed)
            } else if action == .removeAlbum {
                plan = try await local.headlessRemoveAlbum(albumID: deviceID(albumId), reviewed: reviewed)
            } else {
                let ids = try (persistentIds ?? []).map(deviceID)
                guard !ids.isEmpty, ids.count <= 100, Set(ids).count == ids.count else {
                    throw MusicToolError.invalid("Supply 1–100 unique persistent_ids from songs, never names or store_ids.")
                }
                plan = try await local.headlessRemoveSongs(persistentIDs: ids, keepPlaylists: action == .keep, reviewed: reviewed)
            }
            var extra: [String: Any] = ["verified": true, "keep_playlists": plan.preserving,
                                        "removed_songs": plan.playlist == nil ? plan.tracks.count : 0]
            extra["removed_playlist"] = plan.playlist.map { String($0.id) }
            extra["album_id"] = albumId
            extra["persistent_ids"] = persistentIds
            extra["affected_favorites"] = plan.favoriteCount
            extra["affected_playlist_count"] = plan.impacts.count
            return MusicToolPage(offset: 0, limit: 200).rows(plan.impacts, extra: extra) { impact in
                MusicToolRow(["playlist_id": String(impact.list.id), "name": impact.list.name, "affected": impact.affected])
            }
        case .move:
            try await LocalMusicLibrary.shared.headlessMovePlaylist(persistentID: deviceID(playlistId),
                folderID: deviceID(folderId), reviewed: reviewed)
            return MusicToolResult(["verified": true, "playlist_id": playlistId ?? "", "folder_id": folderId ?? ""])
        case .deleteFolder:
            try await LocalMusicLibrary.shared.headlessDeleteEmptyFolder(folderID: deviceID(folderId), reviewed: reviewed)
            return MusicToolResult(["verified": true, "folder_id": folderId ?? ""])
        case .setRule:
            guard let enabled, let rule, ["playlist", "favorite"].contains(rule) else {
                throw MusicToolError.invalid("Specify rule and enabled after checking status.")
            }
            try await LocalMusicLibrary.shared.headlessChangeRule(rule == "playlist" ? .playlist : .favorite,
                                                                   enabled: enabled, reviewed: reviewed)
            return MusicToolResult(["verified": true, "rule": rule, "enabled": enabled])
        case .unfavorite where libraryId != nil:
            guard let id = libraryId, storeIds == nil else { throw MusicProblem.changed }
            try reviewed.require(.favorite(category.rawValue, id))
            let candidates = try await MusicCloudLibrary.favorites(category).items.filter { $0.id == id }
            guard candidates.count == 1, let node = candidates.first else { throw MusicProblem.changed }
            try await MusicCloudLibrary.removeFavoriteHeadless(.libraryFavorite(node), in: node)
            return MusicToolResult(["verified": true, "library_id": id])
        #endif
        default:
            return try await catalogWrite(reviewed: reviewed)
        }
    }

    func catalogWrite(reviewed: MusicReadSet) async throws -> MusicToolResult {
        let ids = storeIds ?? []
        guard ![.create, .append].contains(action) || category == .songs else { throw MusicProblem.unsupported }
        if ids.isEmpty {
            guard action == .create else { throw MusicToolError.invalid("Use exact store_ids from search_catalog or resolve_songs.") }
            try reviewed.require(.status)
        }
        for id in ids { try reviewed.require(.catalog(category.rawValue, id)) }
        async let library = additionIndex()
        let items = ids.isEmpty ? [] : try await MusicCloudLibrary.catalogItems(ids, kind: category)
        guard items.map({ $0.identifier.rawValue }) == ids else {
            var result = page.rows(items) { .catalog($0, index: nil) }
            result.fields["error"] = "Some IDs were unavailable or ambiguous. Review candidates again. No changes."
            result.fields["candidates"] = result.fields.removeValue(forKey: "items")
            return result
        }
        try await MusicWriteCoordinator.check()
        switch action {
        case .add:
            let index = try await library
            var skipped = [String]()
            let pending = items.filter { item in
                if case .song(let song) = item, index?.containsVersion(song) == true {
                    skipped.append(song.id.rawValue)
                    return false
                }
                return true
            }
            var outcomes = [String: MusicCloudLibrary.AdditionStatus]()
            var interruption: String?
            do {
                try await MusicCloudLibrary.addToLibrary(pending, check: MusicWriteCoordinator.check) { id, status in
                    outcomes[id.rawValue] = status
                }
            } catch {
                interruption = error.localizedDescription
            }
            let verified = ids.filter { outcomes[$0] == .verified }
            let syncing = ids.filter { outcomes[$0] == .pendingSync }
            let failed = ids.filter { outcomes[$0] == .failed }
            let unknown = pending.map { $0.identifier.rawValue }.filter { outcomes[$0] == nil }
            let failedWrite = !failed.isEmpty || !unknown.isEmpty || interruption != nil
            var result = MusicToolResult(["verified_ids": verified, "pending_sync_ids": syncing, "failed_ids": failed,
                                          "skipped_ids": skipped, "unconfirmed_ids": unknown,
                                          "verified": !failedWrite && syncing.isEmpty,
                                          "sync_pending": !syncing.isEmpty, "retry_automatically": false,
                                          "status": failedWrite ? "failed" : (syncing.isEmpty ? "verified" : "pending_sync")])
            if failedWrite { result.fields["error"] = interruption ?? "Some additions failed. Check Music before retrying." }
            else if !syncing.isEmpty { result.fields["error"] = "Only verified_ids are confirmed. Check pending_sync_ids later." }
            return result
        case .create, .append:
            let tracks = try items.map { item -> Song in
                guard case .song(let song) = item else { throw MusicProblem.unsupported }
                return song
            }
            if action == .create {
                let created = try await MusicCloudLibrary.createPlaylistHeadless(name(), details: description, songs: tracks)
                return MusicToolResult(["playlist_id": created.id.rawValue, "name": created.name, "count": tracks.count, "verified": true])
            }
            guard let id = playlistId else { throw MusicToolError.invalid("Use playlist_id from playlists.") }
            #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
            if let device = try? deviceID(id) {
                let local = LocalMusicLibrary.shared
                if try await local.appendSyncedPlaylist(device, songs: tracks, reviewed: reviewed) {
                    return MusicToolResult(["playlist_id": id, "appended": tracks.count, "verified": true])
                }
            }
            #endif
            let snapshot = try await MusicLibraryService.snapshot(MusicItemID(id))
            try reviewed.require(.playlist(id, snapshot.playlist.name))
            try await MusicCloudLibrary.appendHeadless(tracks, to: snapshot)
            return MusicToolResult(["playlist_id": id, "appended": tracks.count, "verified": true])
        case .rate, .favorite:
            guard items.count == 1, let item = items.first else { throw MusicToolError.invalid("Specify one store_id.") }
            if action == .favorite {
                try await MusicCloudLibrary.favoriteHeadless(item)
            } else {
                guard let rating, (-1...1).contains(rating) else { throw MusicToolError.invalid("Use -1, 0 or 1.") }
                let value = rating == 0 ? nil : rating
                try await MusicCloudLibrary.rate(item, value: value)
                guard try await MusicCloudLibrary.rating(item) == value else { throw MusicProblem.uncertain }
            }
            return MusicToolResult(["verified": true, "store_id": item.identifier.rawValue])
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        case .unfavorite:
            guard items.count == 1, let item = items.first else { throw MusicProblem.changed }
            try await MusicCloudLibrary.removeFavoriteHeadless(item, in: nil)
            return MusicToolResult(["verified": true, "store_id": item.identifier.rawValue])
        #endif
        default: throw MusicProblem.unsupported
        }
    }

    func additionIndex() async throws -> MusicImportIndex? {
        guard action == .add, category == .songs else { return nil }
        return try await MusicImportIndex.read()
    }
}


extension AIChatViewModel {
    private var interactiveLibraryTurn: Bool {
        !isHelper && !programmaticSilentTurn && (programmaticTurnOrigin == nil || programmaticTurnOrigin == .userAskAnswer)
    }

    private var musicLibraryTurn: Bool {
        if interactiveLibraryTurn { return true }
        // LocalSwiftBotRuntime wraps human Bot messages and room handoffs as
        // jobs. Do not expose music to unrelated scheduled or helper runs.
        guard !isHelper, case .job(let job) = programmaticTurnOrigin, let sessionId else { return false }
        if job.hasPrefix("bot-person-") { return !programmaticSilentTurn }
        return job.hasPrefix("bot-handoff-") && BotRoomStore.shared.room(forWorker: sessionId) != nil
    }

    var libraryReviewDefinitions: [AgentToolDefinition] {
        let permissions = OffloadPermissionManager.shared
        var tools: [AgentToolDefinition] = []
        if musicLibraryTurn && permissions.permissionLevel(for: "apple-media") != .notAllowed {
            tools.append(LibraryReviewTool.libraryDefinition)
        }
        if interactiveLibraryTurn && permissions.permissionLevel(for: "apple-photos") != .notAllowed {
            tools.append(LibraryReviewTool.photoDefinition)
        }
        guard let profile = policyBotProfile else { return tools }
        return tools.filter { !BotApprovalPolicy.matchesAny(profile.toolsOff, toolName: $0.name) }
    }

    var libraryReviewGuidance: String {
        libraryReviewDefinitions.map { definition in
            if definition.name == LibraryReviewTool.musicLibrary {
                return "- apple_music_library: \(LibraryReviewTool.workflow) \(LibraryReviewTool.deviceActions) Check all pages with next_offset. Read status before creating an empty playlist or folder. Automatic additions may affect library membership. Never change settings implicitly.\n"
            }
            return "- photo_cleanup_review: Use this local review for duplicate or similar photo cleanup. Do not enumerate, export or delete photos with other tools for this task. Only the user can choose what to remove.\n"
        }.joined()
    }

    // Keep only in-memory evidence from the preceding human turn. The Bot
    // interprets consent in chat. A tool argument cannot invent that turn.
    private struct MusicTurn: Hashable {
        let session: String
        let bot: String?
        let personMessage: String
    }

    private enum MusicCardOutcome {
        case waiting, approved, rejected
    }

    private struct MusicProposal {
        let operation: MusicWriteFingerprint
        let reads: MusicReadSet
        let cardsBeforeRead: [String: MusicCardOutcome]

        func cancelled(by cards: [String: MusicCardOutcome]) -> Bool {
            cards.contains { id, state in state == .rejected && cardsBeforeRead[id] != .rejected }
        }
    }

    private struct MusicTurnEvidence {
        var reads = MusicReadSet()
        var pending: MusicProposal?
        var attempted = Set<MusicWriteFingerprint>()
    }

    private static var musicReads = [MusicTurn: MusicTurnEvidence]()

    // A chat reply or card may authorize only the most recent proposal.
    // Keep paged read evidence and replay protection when dropping proposals.
    private static func clearMusicProposals(for turn: MusicTurn) {
        for key in musicReads.keys where key.session == turn.session && key.bot == turn.bot {
            musicReads[key]?.pending = nil
        }
    }

    private func musicTurnID(_ message: ChatMessage) -> String {
        if let row = message.historySourceIds.min() { return row }
        if let anchor = message.historyAnchorId {
            return agentHistory.last(where: { $0.anchorId == anchor })?.dbMessageId ?? anchor.uuidString
        }
        return "\(message.timestamp.timeIntervalSince1970.bitPattern):\(message.content)"
    }

    private func musicTurns(session: String) async -> [MusicTurn] {
        var ids = [String]()
        if let room = BotRoomStore.shared.room(forWorker: session) {
            let history = await ChatStore.shared.listRoomMessages(roomId: room.id)
            ids = history.reversed().filter { $0.senderKind == .person }.prefix(2).map(\.id)
        } else {
            for message in messages.reversed() where message.isUserTurnAnchor {
                // Send and loadSession both attach the persisted raw row. A
                // drained queue can have multiple bubbles for that same row.
                let id = musicTurnID(message)
                if ids.last != id { ids.append(id) }
                if ids.count == 2 { break }
            }
        }
        return ids.map { MusicTurn(session: session, bot: activeBotId, personMessage: $0) }
    }

    // Queue draining loses the programmatic origin. UserAskDeferred.answerMessage
    // leaves its marker in the stored text even when the UI hides reminders.
    private var latestMusicReplyIsCard: Bool {
        guard let message = messages.last(where: \.isUserTurnAnchor) else { return false }
        let marker = "<system-reminder>The user's answers to your earlier question card.</system-reminder>"
        if message.content.contains(marker) { return true }
        let raw = agentHistory.last { row in
            row.anchorId == message.historyAnchorId || row.dbMessageId.map(message.historySourceIds.contains) == true
        }
        return raw?.parts.contains { part in
            if case .text(let text) = part { return text.contains(marker) }
            return false
        } == true
    }

    // Inspect every card since the proposal, including deferred results
    // patched in place. A later approved card must never hide a refusal.
    private var musicQuestions: [String: MusicCardOutcome] {
        var questions = [String: MusicCardOutcome]()
        var latestAnchor: String?
        for message in messages.reversed() {
            if message.isUserTurnAnchor {
                let id = musicTurnID(message)
                if let latestAnchor, id != latestAnchor { break }
                latestAnchor = id
            }
            guard message.role == .assistant, !message.isCompactedHistory else { continue }
            for block in message.blocks.reversed() where block.kind == .userAskTool {
                guard let id = block.toolUseId, !id.isEmpty else { continue }
                let json = try? JSONSerialization.jsonObject(with: Data(block.content.utf8)) as? [String: Any]
                let results = json?["results"] as? [[String: Any]] ?? []
                let statuses = results.map { UserAskResultStatus.parse($0["status"] as? String ?? "") }
                if statuses.contains(where: { [.denied, .timeout, .dismissed, .unavailable, .delegated].contains($0) }) {
                    questions[id] = .rejected
                } else if !statuses.isEmpty && statuses.allSatisfy({ [.approved, .answered, .other].contains($0) }) {
                    questions[id] = .approved
                } else {
                    questions[id] = .waiting
                }
            }
        }
        return questions
    }

    private func recordMusicRead(_ result: inout MusicToolResult, request: MusicToolRequest,
                                 turns: [MusicTurn]) throws -> LibraryReviewTicket.Result {
        guard let turn = turns.first else { return result.output(request.action.rawValue) }
        let cards = musicQuestions
        if request.reviewAction != nil || turns.contains(where: { Self.musicReads[$0]?.pending?.cancelled(by: cards) == true }) {
            Self.clearMusicProposals(for: turn)
        }
        guard result.fields["error"] == nil else { return result.output(request.action.rawValue) }
        var evidence = Self.musicReads[turn] ?? MusicTurnEvidence()
        evidence.reads.keys.formUnion(result.keys)
        if let proposed = request.reviewAction {
            let operation = try request.fingerprint()
            let incomplete = result.fields["playlist_impacts_incomplete"] as? Bool == true
            let ready = !incomplete && evidence.reads.covers(operation) && !evidence.attempted.contains(operation)
            result.fields["review_action"] = proposed.rawValue
            result.fields["review_ready"] = ready
            #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
            if [.remove, .keep, .removeAlbum].contains(proposed) {
                guard request.action == .songs else {
                    throw MusicToolError.invalid("Preview a removal using songs with the exact IDs and review_action.")
                }
                result.fields["playlist_entry_effect"] = proposed == .keep ? "preserve" : "remove"
            }
            #endif
            if ready {
                evidence.pending = MusicProposal(operation: operation, reads: evidence.reads, cardsBeforeRead: cards)
            }
        }
        let output = result.output(request.action.rawValue)
        if output.success {
            Self.musicReads = Self.musicReads.filter {
                $0.key.session != turn.session || $0.key.bot != turn.bot || turns.contains($0.key)
            }
            if Self.musicReads.count >= 32, Self.musicReads[turn] == nil,
               let stale = Self.musicReads.keys.first(where: { !turns.contains($0) }) {
                Self.musicReads.removeValue(forKey: stale)
            }
            Self.musicReads[turn] = evidence
        }
        return output
    }

    private func consumeMusicReview(_ operation: MusicWriteFingerprint, turns: [MusicTurn]) throws -> MusicReadSet {
        let cards = musicQuestions
        for (index, turn) in turns.enumerated() {
            guard let proposal = Self.musicReads[turn]?.pending else { continue }
            if proposal.cancelled(by: cards) {
                Self.clearMusicProposals(for: turn)
                throw MusicToolError.review
            }
            let cardAnswered = cards.contains { id, state in
                state == .approved && proposal.cardsBeforeRead[id] == nil
            }
            let replied = index > 0 && !latestMusicReplyIsCard
            guard proposal.operation == operation, replied || cardAnswered else { throw MusicToolError.review }
            // Consume before the first suspension in the write. An uncertain
            // result cannot be replayed by resending equivalent arguments.
            Self.clearMusicProposals(for: turn)
            Self.musicReads[turn]?.attempted.insert(operation)
            return proposal.reads
        }
        throw MusicToolError.review
    }

    private func runMusicTool(_ args: [String: Any], legacy: Bool) async -> LibraryReviewTicket.Result {
        var action = args["action"] as? String ?? (legacy ? "resolve_songs" : "unknown")
        do {
            let request = try MusicToolRequest.parse(args, legacy: legacy)
            action = request.action.rawValue
            guard let session = sessionId, !session.isEmpty else { throw MusicProblem.interrupted }
            let owner = activeBotId
            let current: @MainActor () -> Bool = { [weak self] in
                guard let self, self.sessionId == session, self.activeBotId == owner,
                      self.libraryReviewDefinitions.contains(where: { $0.name == LibraryReviewTool.musicLibrary }),
                      MusicWriteCoordinator.accessible, !Task.isCancelled else { return false }
                if legacy, let profile = self.policyBotProfile,
                   BotApprovalPolicy.matchesAny(profile.toolsOff, toolName: LibraryReviewTool.music) { return false }
                return OffloadPermissionManager.shared.permissionLevel(for: "apple-media") == .bypass
            }
            guard current() else { throw MusicProblem.interrupted }
            if request.action != .status {
                if MusicAuthorization.currentStatus == .notDetermined { try await MusicLibraryService.requestAccess() }
                guard current(), MusicAuthorization.currentStatus == .authorized else { throw MusicImportSource.Issue.access }
            }
            let turns = await musicTurns(session: session)
            guard current() else { throw MusicProblem.interrupted }
            if request.action.readOnly {
                var result = try await request.read()
                guard current(), await musicTurns(session: session).first == turns.first, current() else {
                    throw MusicProblem.interrupted
                }
                return try recordMusicRead(&result, request: request, turns: turns)
            }
            func alternatives(_ message: String) async throws -> LibraryReviewTicket.Result {
                guard current() else { throw MusicProblem.interrupted }
                let result = await request.candidates(message)
                guard current() else { throw MusicProblem.interrupted }
                return result.output(action)
            }
            do {
                let operation = try request.fingerprint()
                let result = try await MusicWriteCoordinator.write(whileCurrent: current) {
                    let reviewed = try self.consumeMusicReview(operation, turns: turns)
                    return try await request.write(reviewed: reviewed)
                }
                return result.output(action)
            } catch MusicToolError.partial(let accepted, let message) {
                var result = MusicToolResult.failure(message)
                result.fields["accepted_ids"] = accepted
                return result.output(action)
            } catch MusicToolError.review {
                return try await alternatives(MusicToolError.review.localizedDescription)
            } catch MusicProblem.changed {
                return try await alternatives(MusicProblem.changed.localizedDescription)
            } catch MusicToolError.invalid(let message) {
                return try await alternatives(message)
            }
        } catch {
            return MusicToolResult.failure(error.localizedDescription).output(action)
        }
    }


    func reviewLibrary(name: String, args: [String: Any]) async -> LibraryReviewTicket.Result {
        if name == LibraryReviewTool.musicLibrary || name == LibraryReviewTool.music {
            return await runMusicTool(args, legacy: name == LibraryReviewTool.music)
        }
        guard name == LibraryReviewTool.photos, libraryReviewDefinitions.contains(where: { $0.name == name }),
              let sessionID = sessionId, !sessionID.isEmpty, ExternalEntryGate.accessible,
              UIApplication.shared.applicationState == .active, !Task.isCancelled else {
            return ("Library review is unavailable for this session. Open the chat in Psyche and use + → Library tools.", false)
        }
        let destination: LibraryReviewDestination
        if let room = BotRoomStore.shared.room(forWorker: sessionID) {
            destination = .room(room.id)
        } else {
            guard Self.activeSessionId == sessionID else { return ("This conversation is not visible.", false) }
            destination = .chat(sessionID)
        }

        let kind = LibraryReviewKind.photos(days: min(36_500, max(0, args["days"] as? Int ?? 0)))
        let command = "apple-photos"
        if case .denied(let reason) = await OffloadPermissionManager.shared.checkPermission(for: command, sessionId: sessionID) {
            return (reason, false)
        }
        guard sessionID == sessionId, libraryReviewDefinitions.contains(where: { $0.name == name }),
              ExternalEntryGate.accessible, !Task.isCancelled,
              UIApplication.shared.applicationState == .active else {
            return ("Library review cancelled.", false)
        }
        let owner = activeBotId
        let ticket = LibraryReviewTicket(kind, destination: destination) { [weak self] in
            guard let self, sessionID == self.sessionId, self.activeBotId == owner,
                  self.libraryReviewDefinitions.contains(where: { $0.name == name }) else { return false }
            switch destination {
            case .chat: return Self.activeSessionId == sessionID
            case .room(let id): return BotRoomStore.shared.room(forWorker: sessionID)?.id == id
            }
        }
        guard ticket.sessionIsCurrent() else { return ("The original conversation is no longer active.", false) }
        return await ticket.present()
    }
}
