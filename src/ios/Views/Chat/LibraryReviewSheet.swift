import SwiftUI

struct LibraryReviewSheet: View {
    @ObservedObject var ticket: LibraryReviewTicket
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var path = [Page]()

    private enum Page: Hashable { case music, photos, library }

    private var choosing: Bool {
        if case .chooser = ticket.kind { return path.isEmpty }
        return false
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                switch ticket.kind {
                case .chooser:
                    chooser
                case .music(let lines, let playlist, let existing, let destination):
                    MusicLibraryImportView(ticket: ticket, lines: lines, playlist: playlist, existing: existing, destination: destination)
                case .musicLibrary(let section, let query, let entries):
                    MusicWorkspaceView(ticket: ticket, section: section, query: query, entries: entries)
                case .photos(let days):
                    PhotoLibraryReviewView(ticket: ticket, days: days)
                }
            }
            .navigationDestination(for: Page.self) { page in
                Group {
                    switch page {
                    case .music: MusicLibraryImportView(ticket: ticket, lines: "", playlist: "")
                    case .library: MusicWorkspaceView(ticket: ticket, section: .home, query: "")
                    case .photos: PhotoLibraryReviewView(ticket: ticket, days: 0)
                    }
                }
                .navigationBarBackButtonHidden(ticket.committing)
                .toolbar { done }
            }
            .toolbar { done }
        }
        .interactiveDismissDisabled(ticket.committing)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            ticket.revokeMusicConfirmation()
        }
        .psychePanelPresentation(choosing && !typeSize.isAccessibilitySize
            ? [.height(394), .large] : [.fraction(0.76), .large])
        .tint(PsycheColors.textPrimary)
    }

    @ToolbarContentBuilder private var done: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button(AppLocalized("Done")) { dismiss() }
                .disabled(ticket.committing)
        }
    }

    private var chooser: some View {
        ScrollView {
            VStack(spacing: 0) {
                destination(.library, icon: "music.note", title: AppLocalized("Apple Music"),
                            subtitle: AppLocalized("Browse your library, compare recordings and manage playlists."))
                Divider().padding(.leading, 68)
                destination(.music, icon: "music.note.list", title: AppLocalized("Import songs"),
                            subtitle: AppLocalized("Match a list of songs and review versions before adding."))
                Divider().padding(.leading, 68)
                destination(.photos, icon: "photo.on.rectangle.angled", title: AppLocalized("Photo cleanup"),
                            subtitle: AppLocalized("Find duplicates and similar photos on this device."))
            }
            .libraryCard(padding: 0)
            .padding(.horizontal, 16)
            .padding(.top, 12)
        }
        .navigationTitle(AppLocalized("Library tools"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func destination(_ page: Page, icon: String, title: String, subtitle: String) -> some View {
        NavigationLink(value: page) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 42, height: 42)
                    .floatingGlassControl(in: Circle(), interactive: false)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.body.weight(.semibold))
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
            }
            .padding(16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension View {
    func libraryCard(padding: CGFloat = 15) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PsycheSettingsPalette.recess, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

struct LibraryAction: View {
    let title: String
    var symbol: String?
    var enabled = true
    var destructive = false
    let action: () -> Void

    var body: some View {
        Button(role: destructive ? .destructive : nil, action: action) {
            HStack(spacing: 8) {
                if let symbol { Image(systemName: symbol) }
                Text(title).multilineTextAlignment(.center)
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(destructive && enabled ? Color.red : enabled ? PsycheColors.glassButtonLabel : Color.secondary)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: 50)
            .floatingGlassControl(in: Capsule(), style: enabled && !destructive ? .selected : .standard)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

struct LibraryNotice: View {
    let message: String
    var settings = false
    var icon = "info.circle"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label { Text(message).fixedSize(horizontal: false, vertical: true) } icon: {
                Image(systemName: icon)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            if settings, let url = URL(string: UIApplication.openSettingsURLString) {
                Link(AppLocalized("Open Settings"), destination: url).font(.subheadline.bold())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
