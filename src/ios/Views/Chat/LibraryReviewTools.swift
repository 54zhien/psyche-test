import Combine
import SwiftUI
import UIKit

/// A tool can propose a review. No tool argument can represent permission to
/// write music, access an asset, choose a keeper or confirm a deletion.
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
        This build supports removal through apple_music_library. Open the on-device confirmation screen for library songs (remove_songs), albums (remove_album), songs while keeping playlist entries (remove_keep_playlists), playlists (delete_playlist) and empty folders (delete_empty_folder).
        Do not claim you cannot delete library songs. When asked to delete specific library songs, call apple_music_library(section: "remove_songs", query: ...) directly with the requested songs, one per line. Do not use section: "songs". If the user asks to keep playlist entries, use remove_keep_playlists. Never substitute full deletion for keeping entries.
        Only the user can select targets and confirm changes on screen. These experimental actions use undocumented APIs and may fail. Never assume success or retry automatically. Use library_settings to check removal support.
        Open remove_rebuild_playlists only for an explicit request to delete and reconstruct playlist entries or resume a saved reconstruction. It requires separate confirmation, never changes system settings and never repeats a deletion on resume. Never change settings automatically. Use playlist_auto_add or favorite_auto_add to review a specific system-wide setting. Changes persist outside Psyche.
        Use remove_favorite for a synced favorite or catalog for a catalog favorite. Use edit_device_playlist for entries, order, name or description without deleting library songs. Use move_playlist for a folder move, playlist_cover to choose a cover, library_pins to pin, unpin or reorder.
        """
        #else
        return "This build cannot delete library songs, albums or entire playlists. For manual removal, use review_in_music to locate songs and open Music if a link is available. Use favorites to locate a favorite for manual removal in Music. A handoff is not a deletion. Removing entries from a Psyche-created playlist does not remove library songs."
        #endif
    }

    private static var sectionDescription: String {
        let base = "Use playlists to review or edit a playlist, catalog for catalog actions, library_settings to check access and see how to change automatic additions in Apple Music settings. No action runs automatically."
        #if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
        return base + " Use remove_songs with query when the user asks to delete library songs (do not use songs)."
        #else
        return base
        #endif
    }

    static let libraryDefinition = AgentToolDefinition(
        name: musicLibrary,
        description: "Open Apple Music library management. Browse songs, albums, artists, genres, downloads, favorites and play history. Compare versions and duplicates. Create playlists or folders, append tracks, or edit a Psyche-created playlist (rename, reorder, remove entries). Use catalog for search, adding to favorites, liking, suggesting less or clearing a rating. Use music-videos or stations for those catalog searches. Only status and counts are returned. \(deviceActions)",
        parameters: [
            "tool_title": AgentToolParam(type: .string, description: "Brief localized title."),
            "section": AgentToolParam(type: .string, description: sectionDescription, enumValues: MusicSection.allCases.map(\.rawValue)),
            "query": AgentToolParam(type: .string, description: "Search text from the user, e.g. a playlist name, or the proposed name for an explicit create request. For songs, use one per line. Never send IDs or authorization."),
            "track_query": AgentToolParam(type: .string, description: "For playlist browsing or editing only. Filter entries within the playlist the person chooses, one title or artist per line. Leave query for the playlist name. This selects nothing."),
            "repeated_only": AgentToolParam(type: .boolean, description: "For playlist browsing or editing only. Show all occurrences of repeated recordings for comparison. The user chooses which, if any, to remove.")
        ], required: ["tool_title", "section"], propertyOrdering: ["tool_title", "section", "query", "track_query", "repeated_only"]
    )

    static let musicDefinition = AgentToolDefinition(
        name: music,
        description: "Review song matches from text or Apple Music links. Select library, playlist or both. Set playlist_name for a new list or existing_playlist to choose an existing list. Do not change system settings implicitly. All changes need on-device review.",
        parameters: [
            "tool_title": AgentToolParam(type: .string, description: "Brief localized title for this import."),
            "songs": AgentToolParam(type: .string, description: "One entry per line. Prefer Title - Artist. Preserve versions and order. A public Apple Music playlist or song URL can occupy its own line. Use only user-provided entries. Leave empty for manual entry."),
            "playlist_name": AgentToolParam(type: .string, description: "Optional name for a NEW playlist, only if requested."),
            "existing_playlist": AgentToolParam(type: .string, description: "Search for an EXISTING playlist instead. The user selects the exact playlist. Never combine with playlist_name."),
            "destination": AgentToolParam(type: .string, description: "library adds to the library alone. playlist requests only playlist changes and checks auto-add. both includes missing library songs. Respect the requested destination.", enumValues: MusicImportDestination.allCases.map(\.rawValue))
        ],
        required: ["tool_title"],
        propertyOrdering: ["tool_title", "songs", "destination", "playlist_name", "existing_playlist"]
    )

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

extension AIChatViewModel {
    private var interactiveLibraryTurn: Bool {
        !isHelper && !programmaticSilentTurn && (programmaticTurnOrigin == nil || programmaticTurnOrigin == .userAskAnswer)
    }

    var libraryReviewDefinitions: [AgentToolDefinition] {
        guard interactiveLibraryTurn else { return [] }
        let permissions = OffloadPermissionManager.shared
        var tools: [AgentToolDefinition] = []
        if permissions.permissionLevel(for: "apple-media") != .notAllowed {
            tools.append(LibraryReviewTool.musicDefinition)
            tools.append(LibraryReviewTool.libraryDefinition)
        }
        if permissions.permissionLevel(for: "apple-photos") != .notAllowed {
            tools.append(LibraryReviewTool.photoDefinition)
        }
        guard let profile = policyBotProfile else { return tools }
        return tools.filter { !BotApprovalPolicy.matchesAny(profile.toolsOff, toolName: $0.name) }
    }

    var libraryReviewGuidance: String {
        libraryReviewDefinitions.map { definition in
            if definition.name == LibraryReviewTool.music {
                return "- apple_music_import: Match songs, album or playlist links, text or screenshots. Set destination to library, playlist or both. Use playlist_name for a new playlist or existing_playlist to append. Do not switch Music settings silently or delete songs to undo automatic additions. The user reviews the matches. Playback controls are separate.\n"
            }
            if definition.name == LibraryReviewTool.musicLibrary {
                return "- apple_music_library: Open the relevant music review for browsing, statistics, duplicates, versions, favorites, playlist or folder management. \(LibraryReviewTool.deviceActions) Never clear a rating or delete a song to unfavorite it. Never use shell probes to answer capability questions, bypass the review, invent results or retry changes automatically.\n"
            }
            return "- photo_cleanup_review: Use this local review for duplicate or similar photo cleanup. Do not enumerate, export or delete photos with other tools for this task. Only the user can choose what to remove.\n"
        }.joined()
    }

    func reviewLibrary(name: String, args: [String: Any]) async -> LibraryReviewTicket.Result {
        guard libraryReviewDefinitions.contains(where: { $0.name == name }),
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

        let kind: LibraryReviewKind
        let command: String
        if name == LibraryReviewTool.music {
            guard Set(args.keys).isSubset(of: ["tool_title", "songs", "playlist_name", "existing_playlist", "destination"]),
                  args.values.allSatisfy({ $0 is String || $0 is NSNull }) else {
                return ("Pass only text for the music review. Authorization cannot be provided by a tool.", false)
            }
            let lines = args["songs"] as? String ?? ""
            let playlist = (args["playlist_name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let existing = (args["existing_playlist"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard lines.utf8.count <= 262_144, playlist.count <= 200, existing.count <= 200,
                  existing.isEmpty || playlist.isEmpty else {
                return ("Use a shorter list and specify at most one playlist destination.", false)
            }
            let fallback = existing.isEmpty && playlist.isEmpty ? "library" : "playlist"
            guard let mode = MusicImportDestination(rawValue: args["destination"] as? String ?? fallback),
                  mode != .library || (playlist.isEmpty && existing.isEmpty) else {
                return ("Choose library alone, playlist alone, or both. Library alone cannot include a playlist.", false)
            }
            kind = .music(lines: lines, playlist: playlist, existing: existing, destination: mode)
            command = "apple-media"
        } else if name == LibraryReviewTool.musicLibrary {
            guard let key = args["section"] as? String, let section = MusicSection(rawValue: key),
                  args.allSatisfy({ $0.value is NSNull || ($0.key == "repeated_only" ? $0.value is Bool : $0.value is String) }),
                  Set(args.keys).isSubset(of: ["section", "query", "tool_title", "track_query", "repeated_only"]) else {
                return ("Unsupported music action. The tool can only open a review. Never pass confirmation.", false)
            }
            let query = (args["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let tracks = (args["track_query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let filter = MusicPlaylistFilter(query: tracks, repeatedOnly: args["repeated_only"] as? Bool ?? false)
            guard !filter.active || section.supportsTrackSearch else {
                return ("Use track_query or repeated_only only when browsing or editing playlist entries. Do not delete the playlist.", false)
            }
            guard query.utf8.count <= 4096, query.split(whereSeparator: \.isNewline).count <= 100,
                  tracks.utf8.count <= 4096, tracks.split(whereSeparator: \.isNewline).count <= 100,
                  ![.newPlaylist, .newFolder].contains(section) || query.count <= 200 else {
                return ("Use a shorter search or name.", false)
            }
            kind = .musicLibrary(section: section, query: query, entries: filter)
            command = "apple-media"
        } else {
            kind = .photos(days: min(36_500, max(0, args["days"] as? Int ?? 0)))
            command = "apple-photos"
        }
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
