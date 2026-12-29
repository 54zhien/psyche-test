#if (DEBUG && PSYCHE_LOCAL_MUSIC) || PSYCHE_TESTFLIGHT_MUSIC
import Foundation
import MediaPlayer
import MusicKit

enum MusicRebuildIssue: LocalizedError {
    case autoAdd, recording, favorites, coverage, playlist(String), pending, storage

    var errorDescription: String? {
        switch self {
        case .autoAdd:
            return AppLocalized("Add Playlist Songs must already be off. Psyche will not change this setting.")
        case .recording:
            return AppLocalized("Select distinct, available Apple Music songs that each appear in a playlist. Local uploads and ambiguous versions cannot be rebuilt.")
        case .favorites:
            return AppLocalized("A song is in Favorite Songs or its favorite status is unclear. Psyche cannot safely rebuild that playlist.")
        case .coverage:
            return AppLocalized("Playlists on this device differ from Apple Music. Wait for Sync Library and check again.")
        case .playlist(let name):
            return String(format: AppLocalized("“%@” cannot be fully rebuilt. Check edit access, duplicate entries, availability and track order."), name)
        case .pending:
            return AppLocalized("A playlist recovery record is already saved. Review it before starting another removal.")
        case .storage:
            return AppLocalized("The local recovery record could not be verified. No further changes were requested.")
        }
    }
}

struct LocalMusicRebuild: Codable, Equatable, Identifiable {
    struct Track: Codable, Equatable {
        let id: UInt64
        let product: String
        let title: String
        let artist: String
        let album: String
    }

    struct Entry: Codable, Equatable {
        let product: String
        // A restored entry can get a new persistent ID. All other IDs must stay identical.
        let retainedID: UInt64?
    }

    struct List: Codable, Equatable, Identifiable {
        let id: UInt64
        let cloudID: String
        let name: String
        let original: [Entry]

        var positions: [Int] { original.indices.filter { original[$0].retainedID == nil } }
        var removed: [String] { positions.map { original[$0].product } }

        var moves: [(from: Int, to: Int)] {
            let positions = self.positions
            let start = original.count - positions.count
            return positions.enumerated().compactMap { index, destination in
                start + index == destination ? nil : (start + index, destination)
            }
        }

        // Step zero is the post-delete order. One append precedes any individual moves.
        func order(after step: Int) throws -> [Entry] {
            guard (0...(moves.count + 1)).contains(step) else { throw MusicRebuildIssue.storage }
            if step == 0 { return original.filter { $0.retainedID != nil } }
            let pending = positions.dropFirst(step - 1)
            let tail = Set(pending)
            return original.indices.filter { !tail.contains($0) }.map { original[$0] } + pending.map { original[$0] }
        }
    }

    let id: UUID
    let database: String
    let storefront: String
    let membership: [String: String]
    let tracks: [Track]
    let lists: [List]

    static func validProduct(_ id: String) -> Bool {
        guard let number = UInt64(id), number > 0 else { return false }
        return String(number) == id
    }

    fileprivate func validate() throws {
        let products = Set(tracks.map(\.product))
        let ids = Set(tracks.map(\.id))
        guard !database.isEmpty, !storefront.isEmpty, !tracks.isEmpty, !lists.isEmpty,
              !ids.contains(0), ids.count == tracks.count, products.count == tracks.count,
              Set(membership.keys) == products, Set(membership.values).count == products.count,
              Set(lists.map(\.id)).count == lists.count, Set(lists.map(\.cloudID)).count == lists.count,
              Set(lists.flatMap(\.removed)) == products else { throw MusicRebuildIssue.storage }
        for list in lists {
            let removed = list.removed
            guard list.id != 0, !list.cloudID.isEmpty, !removed.isEmpty, Set(removed).count == removed.count,
                  list.original.allSatisfy({ entry in
                      guard Self.validProduct(entry.product) else { return false }
                      if let id = entry.retainedID { return id != 0 && !ids.contains(id) && !products.contains(entry.product) }
                      return products.contains(entry.product)
                  }) else { throw MusicRebuildIssue.storage }
        }
    }
}

struct MusicRebuildJournal: Codable, Equatable, Identifiable {
    enum State: Equatable {
        case none
        case recoverable(MusicRebuildJournal)
        case corrupted
        case temporarilyUnavailable
    }

    let snapshot: LocalMusicRebuild
    let created: Date
    var listIndex = 0
    var step = 0
    var issued = false
    // Absent in v1 records with an unknown outcome. Only a definite failure
    // permits checking the pre-append order on a later, authorized resume.
    var appendNotApplied: Bool?
    var id: UUID { snapshot.id }

    private static func location() throws -> URL {
        let files = FileManager.default
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var directory = support.appendingPathComponent("PsycheMusicRecovery", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        return directory.appendingPathComponent("playlist-entries-v1.json")
    }

    fileprivate static func read() -> State {
        guard let url = try? location() else { return .temporarilyUnavailable }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile { return .none }
        catch { return .temporarilyUnavailable }

        do {
            let journal = try JSONDecoder().decode(Self.self, from: data)
            try journal.snapshot.validate()
            let lists = journal.snapshot.lists
            guard (0...lists.count).contains(journal.listIndex), journal.step >= 0,
                  journal.appendNotApplied == nil || (journal.issued && journal.step == 0)
            else { return .corrupted }
            if journal.listIndex == lists.count {
                guard journal.step == 0, !journal.issued else { return .corrupted }
            } else if journal.step > lists[journal.listIndex].moves.count { return .corrupted }
            return .recoverable(journal)
        } catch { return .corrupted }
    }

    fileprivate func save(replacing previous: Self?) throws {
        guard Self.read() == (previous.map(State.recoverable) ?? .none) else { throw MusicRebuildIssue.pending }
        let data = try JSONEncoder().encode(self)
        try data.write(to: Self.location(), options: [.atomic, .completeFileProtection])
        guard Self.read() == .recoverable(self) else { throw MusicRebuildIssue.storage }
    }

    fileprivate static func clear(_ expected: State) throws {
        switch expected {
        case .recoverable, .corrupted:
            guard read() == expected else { throw MusicRebuildIssue.storage }
            try FileManager.default.removeItem(at: location())
        case .none, .temporarilyUnavailable:
            throw MusicRebuildIssue.storage
        }
    }
}

extension LocalMusicLibrary {
    func pendingRebuild() -> MusicRebuildJournal.State {
        MusicRebuildJournal.read()
    }

    func checkRebuildAccess() throws {
        _ = try rebuildDatabase()
        guard PSLocalMusicAvailable(.removeSongs) else { throw MusicProblem.unsupported }
    }

    func discardRebuild(_ expected: MusicRebuildJournal.State, approval: UUID, ticket: LibraryReviewTicket) async throws {
        try await ticket.consumeMusicConfirmation(approval)
        try MusicRebuildJournal.clear(expected)
    }

    private func rebuildDatabase(_ expected: String? = nil) throws -> String {
        try authorize()
        guard PSLocalReadRule(.playlist)?.int64Value == 2 else { throw MusicRebuildIssue.autoAdd }
        guard let id = PSLocalMusicDatabaseID(), !id.isEmpty, expected == nil || expected == id else {
            throw MusicProblem.changed
        }
        return id
    }

    private func checkPreview(_ plan: LocalMusicPlan) throws {
        guard plan.section == .rebuildPlaylists, plan.playlist == nil, plan.albumIDs.isEmpty,
              PSLocalMusicAvailable(.removeSongs) else { throw MusicProblem.unsupported }
        let live = try review(.rebuildPlaylists, tracks: plan.tracks, playlist: nil)
        guard live.impacts == plan.impacts, live.favoriteCount == plan.favoriteCount,
              live.favoriteRule == plan.favoriteRule else { throw MusicProblem.changed }
        guard (live.favoriteCount ?? 0) == 0 else { throw MusicRebuildIssue.favorites }
    }

    private func rebuildList(_ impact: LocalMusicImpact, selected: [UInt64: String],
                             products: Set<String>) throws -> LocalMusicRebuild.List {
        let live = try list(impact.list)
        let blocked = MusicRebuildIssue.playlist(impact.list.name)
        guard PSLocalCanOrganize(live), let cloud = PSLocalCloudID(live), !cloud.isEmpty else { throw blocked }
        let items = live.items
        guard items.map(\.persistentID) == impact.tracks else { throw MusicProblem.changed }
        let entries = try items.map { item -> LocalMusicRebuild.Entry in
            let id = item.playbackStoreID
            let target = selected[item.persistentID]
            guard item.mediaType.contains(.music), LocalMusicRebuild.validProduct(id),
                  target == (products.contains(id) ? id : nil) else { throw blocked }
            return .init(product: id, retainedID: target == nil ? item.persistentID : nil)
        }
        let result = LocalMusicRebuild.List(id: live.persistentID, cloudID: cloud, name: impact.list.name, original: entries)
        guard result.removed.count == impact.affected, Set(result.removed).count == impact.affected,
              result.moves.isEmpty || PSLocalPlaylistAvailable(live, .reorder),
              try result.order(after: result.moves.count + 1) == entries else { throw blocked }
        return result
    }

    func prepareRebuild(_ plan: LocalMusicPlan, ticket: LibraryReviewTicket) async throws -> LocalMusicRebuild {
        guard pendingRebuild() == .none else { throw MusicRebuildIssue.pending }
        let database = try rebuildDatabase()
        try checkPreview(plan)
        let targets = try plan.tracks.map { track -> LocalMusicRebuild.Track in
            guard let id = track.storeID, LocalMusicRebuild.validProduct(id) else { throw MusicRebuildIssue.recording }
            return .init(id: track.id, product: id, title: track.title, artist: track.artist, album: track.album)
        }
        let ids = Set(targets.map(\.id))
        let products = Set(targets.map(\.product))
        guard !targets.isEmpty, products.count == targets.count,
              try songs().allSatisfy({ !products.contains($0.playbackStoreID) || ids.contains($0.persistentID) })
        else { throw MusicRebuildIssue.recording }
        let selected = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0.product) })
        let snapshots = try plan.impacts.map { try rebuildList($0, selected: selected, products: products) }
        guard Set(snapshots.flatMap(\.removed)) == products,
              Set(snapshots.map(\.cloudID)).count == snapshots.count else { throw MusicRebuildIssue.recording }
        let storefront = try await MusicDataRequest.currentCountryCode
        try await ticket.checkMusicAccess()
        let membership = try await MusicCloudLibrary.rebuildMembership(targets.map(\.product), store: storefront,
                                                                      checkFavorites: plan.favoriteCount == nil)
        guard membership.count == targets.count else { throw MusicRebuildIssue.recording }
        try await MusicCloudLibrary.verifyRebuildCoverage(snapshots, membership: membership, ticket: ticket)
        for snapshot in snapshots {
            try await ticket.checkMusicAccess()
            guard try await MusicCloudLibrary.playlistOrder(id: snapshot.cloudID, name: snapshot.name) ==
                snapshot.original.map(\.product) else { throw MusicRebuildIssue.playlist(snapshot.name) }
        }
        try await ticket.checkMusicAccess()
        _ = try rebuildDatabase(database)
        try checkPreview(plan)
        let snapshot = LocalMusicRebuild(id: plan.id, database: database, storefront: storefront,
                                         membership: membership, tracks: targets, lists: snapshots)
        try snapshot.validate()
        return snapshot
    }

    func deleteAndRebuild(_ preview: LocalMusicRebuild, plan: LocalMusicPlan,
                          ticket: LibraryReviewTicket) async throws {
        guard preview.id == plan.id, try await prepareRebuild(plan, ticket: ticket) == preview
        else { throw MusicProblem.changed }
        let selection = try selected(plan.tracks, albums: [])
        let ids = plan.tracks.map { NSNumber(value: $0.id) }
        let chosen = Dictionary(uniqueKeysWithValues: preview.tracks.map { ($0.id, $0.product) })
        let products = Set(chosen.values)
        let live = try plan.impacts.map { try rebuildList($0, selected: chosen, products: products) }
        guard live == preview.lists else { throw MusicProblem.changed }
        try await ticket.consumeMusicConfirmation(preview.id)
        let journal = MusicRebuildJournal(snapshot: preview, created: Date())
        try journal.save(replacing: nil)
        do {
            try await ticket.checkMusicAccess()
            _ = try rebuildDatabase(preview.database)
            try checkPreview(plan)
        } catch {
            try MusicRebuildJournal.clear(.recoverable(journal))
            throw error
        }
        guard PSLocalMusicSubmit(.removeSongs, selection.items, nil, ids),
              await observe({ try verify(plan, remaining: selection.remaining) }) else { throw MusicProblem.uncertain }
        try await restore(journal, ticket: ticket)
    }

    func resumeRebuild(_ journal: MusicRebuildJournal, approval: UUID, ticket: LibraryReviewTicket) async throws {
        guard pendingRebuild() == .recoverable(journal) else { throw MusicProblem.changed }
        try await ticket.consumeMusicConfirmation(approval)
        try await restore(journal, ticket: ticket)
    }

    private func localPlaylist(_ list: LocalMusicRebuild.List) throws -> MPMediaPlaylist {
        let matches = try playlists().filter { $0.persistentID == list.id }
        guard matches.count == 1, let current = matches.first, current.name == list.name,
              PSLocalCloudID(current) == list.cloudID, PSLocalCanOrganize(current),
              list.moves.isEmpty || PSLocalPlaylistAvailable(current, .reorder) else {
            throw MusicRebuildIssue.playlist(list.name)
        }
        return current
    }

    private func matches(_ playlist: MPMediaPlaylist, _ order: [LocalMusicRebuild.Entry]) -> Bool {
        let items = playlist.items
        guard items.count == playlist.count, items.count == order.count else { return false }
        return zip(items, order).allSatisfy { item, entry in
            item.persistentID != 0 && item.playbackStoreID == entry.product &&
                (entry.retainedID == nil || item.persistentID == entry.retainedID)
        }
    }

    private func absent(_ snapshot: LocalMusicRebuild) throws -> Bool {
        _ = try rebuildDatabase(snapshot.database)
        let ids = Set(snapshot.tracks.map(\.id))
        let products = Set(snapshot.tracks.map(\.product))
        return try songs().allSatisfy { !ids.contains($0.persistentID) && !products.contains($0.playbackStoreID) }
    }

    private func verifyOrder(_ list: LocalMusicRebuild.List, after step: Int,
                             snapshot: LocalMusicRebuild, ticket: LibraryReviewTicket) async throws {
        let order = try list.order(after: step)
        for delay in [0, 500, 1000, 2000, 4000, 6000] {
            try await Task.sleep(for: .milliseconds(delay))
            try await ticket.checkMusicAccess()
            guard try absent(snapshot) else { throw MusicProblem.changed }
            if try matches(localPlaylist(list), order),
               try await MusicCloudLibrary.playlistOrder(id: list.cloudID, name: list.name) == order.map(\.product) {
                try await ticket.checkMusicAccess()
                if try matches(localPlaylist(list), order) { return }
            }
        }
        throw MusicRebuildIssue.playlist(list.name)
    }

    private func verifyRemoval(_ snapshot: LocalMusicRebuild, ticket: LibraryReviewTicket) async throws {
        for delay in [0, 600, 1200, 2400, 4800] {
            try await Task.sleep(for: .milliseconds(delay))
            try await ticket.checkMusicAccess()
            guard try absent(snapshot) else { throw MusicProblem.changed }
            if try await MusicCloudLibrary.rebuildMembership(snapshot.tracks.map(\.product), store: snapshot.storefront).isEmpty {
                return
            }
        }
        throw MusicProblem.uncertain
    }

    private func recordUnappliedAppend(_ issued: MusicRebuildJournal, ticket: LibraryReviewTicket) async throws {
        // Cancellation, lost access or a failed GET can also prevent verification.
        // Keep the failure evidence so a later resume can check the same step.
        var pending = issued
        pending.appendNotApplied = true
        try pending.save(replacing: issued)
        // The caller may already be cancelled. Only verify and update the local
        // cursor here, with all ticket checks still enforced.
        _ = try await Task { [pending] in
            try await resetUnappliedAppend(pending, ticket: ticket)
        }.value
    }

    private func resetUnappliedAppend(_ pending: MusicRebuildJournal,
                                      ticket: LibraryReviewTicket) async throws -> MusicRebuildJournal {
        let snapshot = pending.snapshot
        let list = snapshot.lists[pending.listIndex]
        try await verifyOrder(list, after: pending.step, snapshot: snapshot, ticket: ticket)
        var retry = pending
        retry.issued = false
        retry.appendNotApplied = nil
        try retry.save(replacing: pending)
        return retry
    }

    // The durable cursor is set before each write. A previous request with an
    // unknown outcome can only be verified, never issued again.
    private func restore(_ saved: MusicRebuildJournal, ticket: LibraryReviewTicket) async throws {
        let snapshot = saved.snapshot
        guard pendingRebuild() == .recoverable(saved) else { throw MusicRebuildIssue.storage }
        try await verifyRemoval(snapshot, ticket: ticket)
        var journal = saved
        if saved.appendNotApplied == true {
            journal = try await resetUnappliedAppend(saved, ticket: ticket)
        }
        for (index, list) in snapshot.lists.enumerated() {
            let step = index < journal.listIndex ? list.moves.count + 1 :
                index == journal.listIndex ? journal.step + (journal.issued ? 1 : 0) : 0
            try await verifyOrder(list, after: step, snapshot: snapshot, ticket: ticket)
        }
        while journal.listIndex < snapshot.lists.count {
            let list = snapshot.lists[journal.listIndex]
            let moves = list.moves
            guard journal.step <= moves.count else { throw MusicRebuildIssue.storage }
            if !journal.issued {
                let before = try list.order(after: journal.step)
                try await verifyRemoval(snapshot, ticket: ticket)
                try await verifyOrder(list, after: journal.step, snapshot: snapshot, ticket: ticket)
                try await ticket.checkMusicAccess()
                let previous = journal
                journal.issued = true
                try journal.save(replacing: previous)
                let current: MPMediaPlaylist
                do {
                    try await ticket.checkMusicAccess()
                    current = try localPlaylist(list)
                    guard try absent(snapshot), matches(current, before) else { throw MusicProblem.changed }
                } catch {
                    if journal.step == 0 {
                        try await recordUnappliedAppend(journal, ticket: ticket)
                    } else {
                        try previous.save(replacing: journal)
                    }
                    throw error
                }
                if journal.step == 0 {
                    do {
                        try await MusicCloudLibrary.appendForRebuild(list.removed, playlist: list.cloudID)
                    } catch let failure as MusicCloudLibrary.AppendNotApplied {
                        try await recordUnappliedAppend(journal, ticket: ticket)
                        throw failure.cause
                    }
                } else {
                    let move = moves[journal.step - 1]
                    let expected = current.items.map { NSNumber(value: $0.persistentID) }
                    guard matches(current, before),
                          PSLocalPlaylistSubmit(current, .reorder, "", IndexSet(integer: move.from), UInt(move.to), expected)
                    else { throw MusicProblem.uncertain }
                }
            }
            try await verifyOrder(list, after: journal.step + 1, snapshot: snapshot, ticket: ticket)
            let previous = journal
            journal.issued = false
            journal.step += 1
            if journal.step == moves.count + 1 {
                journal.listIndex += 1
                journal.step = 0
            }
            try journal.save(replacing: previous)
        }
        for list in snapshot.lists {
            try await verifyOrder(list, after: list.moves.count + 1, snapshot: snapshot, ticket: ticket)
        }
        try await verifyRemoval(snapshot, ticket: ticket)
        try await ticket.checkMusicAccess()
        try MusicRebuildJournal.clear(.recoverable(journal))
    }
}
#endif
