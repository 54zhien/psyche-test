import Combine
import SwiftUI
import UIKit

/// A tool can propose a review. No tool argument can represent permission to
/// write music, access an asset, choose a keeper or confirm a deletion.
enum LibraryReviewKind {
    case chooser
    case music(lines: String, playlist: String)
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
    @Published private(set) var cancelled = false
    @Published var committing = false
    fileprivate var claimed = false
    private var appeared = false
    private var continuation: CheckedContinuation<Result, Never>?
    private var report: Result = ("Review closed. No changes were confirmed. Do not retry automatically.", true)

    init(_ kind: LibraryReviewKind, destination: LibraryReviewDestination? = nil) {
        self.kind = kind
        self.destination = destination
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
    static let photos = "photo_cleanup_review"

    static let musicDefinition = AgentToolDefinition(
        name: music,
        description: "Open a native matching and confirmation sheet for importing a list into the user's Apple Music library. Accept titles with artists, transcribed playlists, or music.apple.com links. Writes require the user's selection and confirmation. Report only the result returned. No streaming or downloading.",
        parameters: [
            "tool_title": AgentToolParam(type: .string, description: "Brief localized title for this import."),
            "songs": AgentToolParam(type: .string, description: "One entry per line. Prefer Title - Artist. Preserve versions and order. A public Apple Music playlist or song URL can occupy its own line. Use only user-provided entries. Leave empty for manual entry."),
            "playlist_name": AgentToolParam(type: .string, description: "Optional name for a NEW playlist, only if requested. Omit to add to library only.")
        ],
        required: ["tool_title"],
        propertyOrdering: ["tool_title", "songs", "playlist_name"]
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
        }
        if permissions.permissionLevel(for: "apple-photos") != .notAllowed {
            tools.append(LibraryReviewTool.photoDefinition)
        }
        return tools
    }

    var libraryReviewGuidance: String {
        libraryReviewDefinitions.map { definition in
            if definition.name == LibraryReviewTool.music {
                return "- apple_music_import: For Apple Music playlist import use this native review, including when the user supplies song names in an image. Never invent matches or claim unconfirmed writes.\n"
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
            let lines = args["songs"] as? String ?? ""
            let playlist = args["playlist_name"] as? String ?? ""
            guard lines.utf8.count <= 262_144, playlist.count <= 200 else {
                return ("Use a shorter list or an Apple Music playlist URL.", false)
            }
            kind = .music(lines: lines, playlist: playlist)
            command = "apple-media"
        } else {
            kind = .photos(days: min(36_500, max(0, args["days"] as? Int ?? 0)))
            command = "apple-photos"
        }
        if case .denied(let reason) = await OffloadPermissionManager.shared.checkPermission(for: command, sessionId: sessionID) {
            return (reason, false)
        }
        guard sessionID == sessionId, interactiveLibraryTurn, ExternalEntryGate.accessible, !Task.isCancelled else {
            return ("Library review cancelled.", false)
        }
        return await LibraryReviewTicket(kind, destination: destination).present()
    }
}
