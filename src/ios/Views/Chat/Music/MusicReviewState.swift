import MusicKit
import SwiftUI

@MainActor
final class MusicReviewState: ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var complete = false
    @Published var message: String?
    @Published var progress: String?
    private var task: Task<Void, Never>?
    private var token = UUID()

    func interrupt() { task?.cancel() }

    func stop() {
        task?.cancel()
        task = nil
        token = UUID()
        busy = false
        progress = nil
    }

    func run(_ ticket: LibraryReviewTicket, write: Bool = false, cloud: Bool = false,
             _ work: @escaping @MainActor () async throws -> Void) {
        guard !ticket.committing, !ticket.cancelled, !ticket.closed else { return }
        guard ticket.sessionIsCurrent(), ExternalEntryGate.accessible else {
            ticket.revokeMusicConfirmation()
            message = MusicProblem.interrupted.localizedDescription
            return
        }
        stop()
        let id = token
        busy = true
        complete = false
        message = nil
        task = Task {
            var acquired = false
            defer {
                if acquired { ticket.endMusicWrite() }
                else if write && id == token { ticket.revokeMusicConfirmation() }
                if id == token {
                    task = nil
                    busy = false
                    progress = nil
                }
            }
            do {
                if cloud { try await MusicImportSource.authorize() }
                else { try await MusicLibraryService.requestAccess() }
                try ticket.checkMusicAccess()
                if write {
                    try ticket.beginMusicWrite()
                    acquired = true
                }
                try await work()
            } catch is CancellationError {
                if acquired { ticket.record("Music operation interrupted. Inspect Music before retrying.", success: false) }
            } catch {
                guard token == id else { return }
                message = error.localizedDescription
                if acquired {
                    ticket.record("Music change not confirmed. Do not assume success or automatically retry.", success: false)
                } else if ticket.destination != nil {
                    ticket.musicSummary("Music review unavailable. No new action confirmed.", success: false)
                }
            }
        }
    }

    func finish(_ ticket: LibraryReviewTicket, _ notice: String, report: String, success: Bool = true) {
        message = notice
        complete = true
        ticket.record(report + " Do not retry or infer other changes.", success: success)
    }
}

struct MusicStatus: View {
    @ObservedObject var state: MusicReviewState
    var body: some View {
        if state.busy {
            HStack(spacing: PsycheSpacing.md) {
                ProgressView()
                Text(state.progress ?? AppLocalized("Checking Apple Music…")).font(PsycheTypography.bodyMedium)
                Spacer()
            }.libraryCard()
        } else if let message = state.message {
            LibraryNotice(message: message,
                          settings: MusicAuthorization.currentStatus == .denied || MusicAuthorization.currentStatus == .restricted,
                          icon: state.complete ? "info.circle" : "exclamationmark.circle")
                .libraryCard()
        }
    }
}

struct MusicNavigationRow: View {
    let title: String
    let icon: String
    var detail: String = ""
    var artwork: Artwork? = nil
    var selection: Bool? = nil

    var body: some View {
        HStack(spacing: PsycheSpacing.md) {
            if let artwork {
                ArtworkImage(artwork, width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous))
            } else {
                Image(systemName: icon)
                    .font(PsycheTypography.bodyLarge.weight(.medium))
                    .frame(width: 44, height: 44)
                    .background(PsycheColors.bgRecess, in: RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous))
            }
            VStack(alignment: .leading, spacing: PsycheSpacing.glassRim) {
                Text(title).font(PsycheTypography.bodyLarge.weight(.medium)).lineLimit(2)
                if !detail.isEmpty {
                    Text(detail).font(PsycheTypography.sectionHeader).foregroundStyle(PsycheColors.textSecondary).lineLimit(2)
                }
            }.multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if let selection {
                Image(systemName: selection ? "checkmark.circle.fill" : "circle")
                    .font(PsycheTypography.headlineSmall.weight(.regular))
                    .foregroundStyle(selection ? PsycheColors.messageHighlight : PsycheColors.textSecondary)
            } else {
                Image(systemName: "chevron.right").font(PsycheTypography.captionBold).foregroundStyle(PsycheColors.textTertiary)
            }
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selection == true ? .isSelected : [])
    }
}

struct MusicQueryField: View {
    @Binding var query: String
    var submit: (() -> Void)?
    var body: some View {
        PsycheSearchField(query: $query, prompt: Text(AppLocalized("Search")), floating: true, onCommit: submit)
    }
}

extension View {
    func musicReviewPage(_ title: String, state: MusicReviewState, ticket: LibraryReviewTicket) -> some View {
        self.navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(ticket.committing)
            .interactiveDismissDisabled(ticket.committing)
            .onDisappear {
                if !ticket.committing { state.stop() }
            }
    }
}
