import SwiftUI
import PhotosUI

@MainActor
private final class PhotoReviewModel: ObservableObject {
    let ticket: LibraryReviewTicket
    @Published var days: Int
    @Published var network = false
    @Published var albumID: String?
    @Published var albums = [PhotoLibraryScanner.Album]()
    @Published var access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published var scanning = false
    @Published var progress: PhotoLibraryScanner.Progress?
    @Published var result: LibraryPhotoScan?
    @Published var groups = [LibraryPhotoGroup]()
    @Published var message: String?
    @Published var albumName = ""
    @Published var albumSaved = false
    @Published var preview: LibraryPhoto?
    private var job: Task<Void, Never>?
    private var generation = UUID()
    private var deleted = 0
    private var saved = 0
    private var scannedGroups = 0
    // Keep the reviewed asset in its original scan slot for PhotoKit revalidation.
    private var preservedKeepers = [Int: LibraryPhoto]()

    init(ticket: LibraryReviewTicket, days: Int) {
        self.ticket = ticket
        self.days = days
    }

    var allowed: Bool { access == .authorized || access == .limited }
    private var pendingIndices: [Int] {
        (0..<scannedGroups).filter { preservedKeepers[$0] == nil }
    }

    var canSaveKeepers: Bool { !albumSaved && (!groups.isEmpty || !preservedKeepers.isEmpty) }

    var keepers: [LibraryPhoto] {
        var ordered = preservedKeepers
        for (index, group) in zip(pendingIndices, groups) {
            ordered[index] = group.photos.first { $0.id == group.keeperID }
        }
        var seen = Set<String>()
        return (0..<scannedGroups).compactMap { ordered[$0] }.filter { seen.insert($0.id).inserted }
    }

    func refreshAuthorization() async {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status != access, !ticket.committing {
            reset()
            albumID = nil
        }
        access = status
        let updated = allowed ? await PhotoLibraryScanner.albums() : []
        guard !Task.isCancelled else { return }
        albums = updated
        if let albumID, !albums.contains(where: { $0.id == albumID }) { self.albumID = nil }
    }

    func requestAccess() async {
        _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        await refreshAuthorization()
    }

    func stop() {
        generation = UUID()
        job?.cancel()
        job = nil
        progress = nil
        scanning = false
    }

    func reset() {
        stop()
        message = nil
        preservedKeepers = [:]
        scannedGroups = 0
        groups = []
        result = nil
        preview = nil
        albumSaved = false
    }

    func scan() {
        guard allowed, !ticket.cancelled else { return }
        let album = albums.first { $0.id == albumID }
        guard albumID == nil || album != nil else {
            message = PhotoLibraryScanner.ChangeError.stale.localizedDescription
            return
        }
        reset()
        scanning = true
        let token = generation
        job = Task { [weak self] in
            guard let self else { return }
            do {
                var scan = try await PhotoLibraryScanner.scan(days: days, album: album, network: network) { [weak self] value in
                    if self?.generation == token { self?.progress = value }
                }
                guard generation == token, !Task.isCancelled else { return }
                groups = scan.groups
                scannedGroups = groups.count
                scan.groups = []
                result = scan
                record()
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                message = error.localizedDescription
            }
            scanning = false
            progress = nil
            job = nil
        }
    }

    func selectExact() {
        let clear = allExactSelected
        for i in groups.indices where groups[i].identical {
            groups[i].selected = clear ? [] : groups[i].removable
        }
    }

    var allExactSelected: Bool {
        groups.filter(\.identical).allSatisfy { $0.selected == $0.removable }
    }

    func remove(_ selection: PhotoLibraryScanner.Selection, visible: [LibraryPhotoGroup]) {
        guard !ticket.cancelled, !ticket.committing else { return }
        let ids = Set(selection.removals.map(\.id))
        let current = PhotoLibraryScanner.Selection(groups: visible)
        guard !ids.isEmpty, ids == Set(current.removals.map(\.id)),
              selection.keepers.map(\.id) == current.keepers.map(\.id) else { return }
        commit {
            try await PhotoLibraryScanner.delete(selection)
            self.deleted += ids.count
            self.groups = zip(self.pendingIndices, self.groups).compactMap { index, group in
                let retained = group.photos.filter { !ids.contains($0.id) }
                if retained.count == group.photos.count { return group }
                if retained.count == 1, let keeper = retained.first, keeper.id == group.keeperID {
                    self.preservedKeepers[index] = keeper
                }
                guard retained.count > 1 else { return nil }
                var remaining = LibraryPhotoGroup(assets: retained.map(\.asset), identical: group.identical)
                remaining.keep(group.keeperID)
                return remaining
            }
            self.message = String(format: AppLocalized("%ld moved to Recently Deleted."), ids.count)
        }
    }

    func makeAlbum() {
        let name = albumName.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = keepers
        guard !name.isEmpty, !chosen.isEmpty, !ticket.committing, !ticket.cancelled else { return }
        commit {
            try await PhotoLibraryScanner.saveKeepers(chosen, album: name)
            self.saved += chosen.count
            self.albumSaved = true
            self.message = String(format: AppLocalized("Saved %ld keepers to a new album. No photos were removed."), chosen.count)
            self.albums = await PhotoLibraryScanner.albums()
        }
    }

    private func commit(_ change: @escaping () async throws -> Void) {
        ticket.committing = true
        message = nil
        Task {
            defer { ticket.committing = false }
            do {
                try await change()
                record()
            } catch {
                let problem = error as NSError
                if problem.domain == PHPhotosErrorDomain && problem.code == PHPhotosError.userCancelled.rawValue {
                    message = AppLocalized("Cancelled. No photos were changed.")
                } else {
                    message = error.localizedDescription
                }
            }
        }
    }

    private func record() {
        let inspected = result?.inspected ?? 0, skipped = result?.skipped ?? 0
        ticket.record("Photo review on device. Last scan: \(inspected - skipped) inspected, \(skipped) skipped, \(scannedGroups) groups. Confirmed during this review: \(deleted) deleted, \(saved) added to albums. Do not take any further action without a new request.")
    }
}

struct PhotoLibraryReviewView: View {
    @StateObject private var model: PhotoReviewModel
    @ObservedObject private var ticket: LibraryReviewTicket
    @Environment(\.scenePhase) private var phase
    @State private var confirmation: PhotoLibraryScanner.Selection?
    @State private var filter = Filter.all
    @State private var makingAlbum = false
    @State private var showLimitedPicker = false
    @State private var authorizing = false

    private enum Filter: CaseIterable { case all, identical, similar }

    init(ticket: LibraryReviewTicket, days: Int) {
        self.ticket = ticket
        _model = StateObject(wrappedValue: PhotoReviewModel(ticket: ticket, days: days))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if let message = model.message {
                    LibraryNotice(message: message).libraryCard()
                }
                if model.scanning {
                    progress
                } else if let result = model.result {
                    review(result)
                } else {
                    scope
                }
            }
            .padding(16)
            .disabled(ticket.committing)
        }
        .navigationTitle(AppLocalized("Photo cleanup"))
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { footer }
        .task { await model.refreshAuthorization() }
        .onChange(of: phase) { phase in
            if phase == .active && !model.scanning && !ticket.committing {
                Task { await model.refreshAuthorization() }
            }
        }
        .onDisappear { if model.scanning { model.stop() } }
        .background {
            LimitedLibraryAccessPicker(present: $showLimitedPicker) {
                model.reset()
                Task { await model.refreshAuthorization() }
            }.frame(width: 0, height: 0)
        }
        .sheet(item: $model.preview) { photo in
            LibraryPhotoPreview(photo: photo, network: model.network)
        }
        .alert(AppLocalized("Create an album for keepers"), isPresented: $makingAlbum) {
            TextField(AppLocalized("Album name"), text: $model.albumName)
            Button(AppLocalized("Cancel"), role: .cancel) {}
            Button(AppLocalized("Create")) { model.makeAlbum() }
                .disabled(model.albumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text(AppLocalized("One marked keeper from each group will be added. The originals stay in your library."))
        }
        .confirmationDialog(
            String(format: AppLocalized("Remove %ld photos?"), confirmation?.removals.count ?? 0),
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            titleVisibility: .visible, presenting: confirmation
        ) { selection in
            Button(AppLocalized("Move to Recently Deleted"), role: .destructive) {
                model.remove(selection, visible: model.groups.filter(isVisible))
            }
            Button(AppLocalized("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(AppLocalized("Only checked photos will be removed. With iCloud Photos, deletion also syncs to your other devices. iOS will ask you to confirm."))
        }
    }

    private var scope: some View {
        VStack(alignment: .leading, spacing: 16) {
            LibraryNotice(message: AppLocalized("Photos are compared on this device. The review sends no photos or identifiers to the Bot. You choose what to keep and what to delete."), icon: "hand.raised")
                .libraryCard()
            if model.allowed {
                if model.access == .limited {
                    VStack(alignment: .leading, spacing: 10) {
                        LibraryNotice(message: AppLocalized("Only photos you shared with Psyche can be scanned."))
                        Button(AppLocalized("Change selected photos")) { showLimitedPicker = true }
                            .font(PsycheTypography.labelLarge)
                    }.libraryCard()
                }
                VStack(alignment: .leading, spacing: 8) {
                    Picker(AppLocalized("Scan range"), selection: $model.days) {
                        Text(AppLocalized("All dates")).tag(0)
                        ForEach(Array(Set([7, 30, 90, 365, model.days])).filter { $0 > 0 }.sorted(), id: \.self) { n in
                            Text(String(format: AppLocalized("Last %ld days"), n)).tag(n)
                        }
                    }
                    if !model.albums.isEmpty {
                        Divider()
                        Picker(AppLocalized("Album"), selection: $model.albumID) {
                            Text(AppLocalized("All accessible photos")).tag(nil as String?)
                            ForEach(model.albums) { album in Text(album.name).tag(Optional(album.id)) }
                        }
                    }
                    Divider()
                    Toggle(AppLocalized("Download from iCloud if needed"), isOn: $model.network)
                    Text(AppLocalized("Off by default. Downloading originals for comparison may use mobile data."))
                        .font(.footnote).foregroundStyle(.secondary)
                }.pickerStyle(.menu).libraryCard()
            } else if model.access == .notDetermined {
                LibraryNotice(message: AppLocalized("Allow access to selected photos or your entire library. You can change access in Settings at any time."))
            } else {
                LibraryNotice(message: AppLocalized("Allow Photos access for Psyche to start a review."), settings: true)
                    .libraryCard()
            }
            LibraryNotice(message: AppLocalized("Favorites, Live Photos, bursts, edited and read-only photos are protected. Similar photos always require manual selection."), icon: "lock")
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(AppLocalized("Comparing on device…"), systemImage: "photo.stack").font(.headline)
            if let info = model.progress, info.total > 0 {
                ProgressView(value: Double(info.inspected), total: Double(info.total))
                HStack {
                    Text("\(info.inspected) / \(info.total)").monospacedDigit()
                    Spacer()
                    Text(String(format: AppLocalized("%ld groups"), info.groups))
                }.font(.subheadline)
            } else { ProgressView() }
            Text(AppLocalized("Keep this page open. Stopping a scan changes nothing in Photos."))
                .font(.footnote).foregroundStyle(.secondary)
        }.libraryCard()
    }

    @ViewBuilder private func review(_ result: LibraryPhotoScan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(String(format: AppLocalized("%ld compared · %ld groups"), result.inspected - result.skipped, model.groups.count))
                    .font(.headline).monospacedDigit()
                Spacer()
                Button(AppLocalized("Scan again")) { filter = .all; model.reset() }.font(PsycheTypography.labelLarge)
            }
            if result.skipped > 0 {
                LibraryNotice(message: String(format: AppLocalized("%ld could not be read. Check access or include iCloud downloads."), result.skipped))
            }
            if model.groups.isEmpty {
                Text(result.total == 0 ? AppLocalized("No accessible photos in this range.")
                    : AppLocalized("No groups to review in the photos compared."))
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                LibraryNotice(message: AppLocalized("Tap a photo to zoom in. Tap Keep to change the keeper. Only photos marked for deletion will be removed."))
            }
            if model.canSaveKeepers {
                Button { makingAlbum = true } label: {
                    Label(AppLocalized("Save keepers to a new album"), systemImage: "rectangle.stack.badge.plus")
                        .font(PsycheTypography.labelLarge)
                }
            }
        }.libraryCard()
        if !model.groups.isEmpty {
            Picker(AppLocalized("Type"), selection: $filter) {
                Text(AppLocalized("All")).tag(Filter.all)
                Text(AppLocalized("Identical")).tag(Filter.identical)
                Text(AppLocalized("Similar")).tag(Filter.similar)
            }.pickerStyle(.segmented)
            if filter != .similar && model.groups.contains(where: { $0.identical && !$0.removable.isEmpty }) {
                Button { model.selectExact() } label: {
                    Label(model.allExactSelected ? AppLocalized("Deselect identical extras") : AppLocalized("Select identical extras"),
                          systemImage: model.allExactSelected ? "minus.circle" : "checkmark.circle")
                        .font(.subheadline.weight(.medium))
                        .frame(minHeight: 34)
                }
            }
            if !model.groups.contains(where: isVisible) {
                Text(AppLocalized("No groups of this type.")).foregroundStyle(.secondary)
            }
            ForEach($model.groups) { $group in
                if isVisible(group) {
                    LibraryPhotoGroupView(group: $group, network: model.network) { photo in model.preview = photo }
                }
            }
        }
    }

    private func isVisible(_ group: LibraryPhotoGroup) -> Bool {
        filter == .all || (group.identical ? filter == .identical : filter == .similar)
    }

    @ViewBuilder private var footer: some View {
        if ticket.committing || authorizing {
            ProgressView().padding()
        } else if model.scanning {
            LibraryAction(title: AppLocalized("Stop scan"), symbol: "stop.fill") { model.stop() }
        } else if model.result != nil {
            let visible = model.groups.filter(isVisible)
            let count = visible.reduce(0) { $0 + $1.selected.count }
            if count > 0 {
                LibraryAction(title: String(format: AppLocalized("Remove %ld selected"), count),
                              symbol: "trash", destructive: true) {
                    confirmation = PhotoLibraryScanner.Selection(groups: visible)
                }
            }
        } else if model.allowed {
            LibraryAction(title: AppLocalized("Start scan"), symbol: "magnifyingglass") { model.scan() }
        } else if model.access == .notDetermined {
            LibraryAction(title: AppLocalized("Choose photo access"), symbol: "photo") {
                authorizing = true
                Task {
                    await model.requestAccess()
                    authorizing = false
                }
            }
        }
    }
}

private struct LibraryPhotoGroupView: View {
    @Binding var group: LibraryPhotoGroup
    let network: Bool
    let preview: (LibraryPhoto) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(group.identical ? AppLocalized("Identical originals") : AppLocalized("Visually similar"))
                    .font(.headline)
                Text("\(group.photos.count)").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                if !group.selected.isEmpty {
                    Text(String(format: AppLocalized("%ld selected"), group.selected.count))
                        .font(PsycheTypography.sectionHeader.weight(.medium)).foregroundStyle(PsycheColors.destructiveLabel)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(group.photos) { photo in
                        VStack(alignment: .leading, spacing: 7) {
                            Button { preview(photo) } label: {
                                LibraryPhotoImage(photo: photo, network: network, pixels: 480)
                                    .frame(width: 144, height: 144)
                                    .clipShape(RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous))
                                    .overlay(alignment: .topLeading) {
                                        if photo.id == group.keeperID {
                                            Text(AppLocalized("Keeper")).font(.caption.weight(.semibold))
                                                .padding(.horizontal, 10).padding(.vertical, 6)
                                                .floatingGlassControl(in: Capsule(), style: .selected, interactive: false)
                                                .padding(7)
                                        }
                                    }
                                    .overlay {
                                        if group.selected.contains(photo.id) {
                                            RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
                                                .strokeBorder(PsycheColors.statusErrorText, lineWidth: 2.5)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(AppLocalized("Enlarge photo"))
                            Text("\(photo.asset.pixelWidth) × \(photo.asset.pixelHeight)")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            if let date = photo.asset.creationDate {
                                Text(date, format: .dateTime.year().month().day().hour().minute())
                                    .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                            }
                            if let protection = photo.protection {
                                Label(protection, systemImage: "lock.fill")
                                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            }
                            if group.keeperID != photo.id {
                                HStack(spacing: 6) {
                                    Button { group.keep(photo.id) } label: {
                                        Text(AppLocalized("Keep")).font(.footnote.weight(.medium))
                                            .frame(maxWidth: .infinity, minHeight: 40)
                                            .floatingGlassControl(in: Capsule())
                                    }
                                    if photo.protection == nil {
                                        let selected = group.selected.contains(photo.id)
                                        Button { group.toggle(photo) } label: {
                                            Image(systemName: selected ? "checkmark.circle.fill" : "trash")
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(selected ? PsycheColors.destructiveLabel : PsycheColors.textPrimary)
                                                .frame(width: 42, height: 42)
                                                .floatingGlassControl(in: Circle())
                                        }
                                        .accessibilityLabel(selected ? AppLocalized("Unmark for deletion") : AppLocalized("Mark for deletion"))
                                        .accessibilityAddTraits(selected ? .isSelected : [])
                                    }
                                }.buttonStyle(.plain)
                            }
                        }
                        .frame(width: 144, alignment: .leading)
                    }
                }.padding(.vertical, 3)
            }
        }.libraryCard()
    }
}

private struct LibraryPhotoImage: View {
    let photo: LibraryPhoto
    let network: Bool
    let pixels: CGFloat
    var fit = false
    @State private var image: UIImage?
    @State private var unavailable = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
                    .accessibilityHidden(true)
            } else if unavailable {
                Label(AppLocalized("Preview unavailable"), systemImage: "icloud.slash")
                    .font(.caption).multilineTextAlignment(.center).padding(8)
            } else { ProgressView() }
        }
        .task(id: photo.id) {
            unavailable = false
            image = nil
            let loaded = await LibraryPhotoIO.image(photo.asset, pixels: pixels, network: network)
            guard !Task.isCancelled else { return }
            image = loaded
            unavailable = loaded == nil
        }
    }
}

private struct LibraryPhotoPreview: View {
    let photo: LibraryPhoto
    let network: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let scale = max(1, min(6, zoom * pinch))
                ScrollView([.horizontal, .vertical], showsIndicators: false) {
                    LibraryPhotoImage(photo: photo, network: network, pixels: 2560, fit: true)
                        .frame(width: geo.size.width * scale, height: geo.size.height * scale)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { zoom = zoom > 1 ? 1 : 2.5 }
                }
                .simultaneousGesture(MagnificationGesture()
                    .updating($pinch) { value, state, _ in state = value }
                    .onEnded { value in zoom = max(1, min(6, zoom * value)) })
            }
            .navigationTitle("\(photo.asset.pixelWidth) × \(photo.asset.pixelHeight)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(AppLocalized("Done")) { dismiss() } }
            }
        }.psychePanelPresentation([.large])
    }
}

/// Use the sheet's actual controller, including when more than one scene is open.
private struct LimitedLibraryAccessPicker: UIViewControllerRepresentable {
    @Binding var present: Bool
    var onChange: () -> Void

    func makeUIViewController(context: Context) -> UIViewController { UIViewController() }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        guard present, controller.presentedViewController == nil, controller.view.window != nil else { return }
        DispatchQueue.main.async {
            guard present, controller.presentedViewController == nil else { return }
            present = false
            PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: controller) { _ in
                DispatchQueue.main.async { onChange() }
            }
        }
    }
}
