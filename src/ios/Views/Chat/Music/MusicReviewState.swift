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
            HStack(spacing: 12) {
                ProgressView()
                Text(state.progress ?? AppLocalized("Checking Apple Music…")).font(.subheadline)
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
        HStack(spacing: 12) {
            if let artwork {
                ArtworkImage(artwork, width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 44, height: 44)
                    .background(PsycheSettingsPalette.recess, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium)).lineLimit(2)
                if !detail.isEmpty {
                    Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
            }.multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if let selection {
                Image(systemName: selection ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(selection ? Color(uiColor: PsycheUIColors.messageHighlight) : Color.secondary)
            } else {
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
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
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(AppLocalized("Search"), text: $query)
                .autocorrectionDisabled().submitLabel(.search).onSubmit { submit?() }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: 36, height: 42)
                }.accessibilityLabel(AppLocalized("Clear"))
            }
        }
        .padding(.leading, 16).padding(.trailing, 6)
        .frame(minHeight: 46)
        .floatingGlassControl(in: Capsule(), interactive: false)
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
