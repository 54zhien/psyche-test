import Foundation

private let logger = AppLogger(category: "Backup")

/// Crash-safety marker + persistent staging for a restore in flight
/// (docs/backup-restore-design.md §8.1, review finding B4).
///
/// The rollback snapshot used to live inside the importer's tmp work directory,
/// which a `defer` deletes — so it was guaranteed to be gone or unreachable on
/// the exact failure it existed for. Two consequences: a restore killed
/// mid-flight left the live directories half-overwritten with no recovery path,
/// and nothing on the next launch even knew a restore had been interrupted.
///
/// This moves the snapshot to Application Support (persistent, not purged like
/// tmp) and writes a small marker around the restore so the next launch can
/// reconcile.
enum BackupRestoreJournal {

    private static var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
        return base.appendingPathComponent("BackupRestore", isDirectory: true)
    }

    private static var markerURL: URL {
        supportDir.appendingPathComponent("in-progress.json")
    }

    /// Snapshot directory for one restore run.
    ///
    /// [review I3] Per-run rather than a fixed path. It used to be a single
    /// shared `rollback/` directory, while `finish()` deletes the whole thing
    /// on a `defer` — so two overlapping restores clobbered each other's
    /// snapshots, and whichever finished first deleted the other's only
    /// recovery state. Overlap is reachable: every call site builds a FRESH
    /// `BackupImporter()` (actor isolation only serialises calls on one
    /// instance), the root-level restore sheet can be opened from any screen,
    /// and the debug RPC path is independent of both. `runId` keeps the paths
    /// disjoint even if the exclusion guard is ever bypassed.
    static func stagingRoot(runId: String) -> URL {
        supportDir.appendingPathComponent("rollback-\(runId)", isDirectory: true)
    }

    private static let pendingName = ".staging"
    private static let committedPrefix = "snapshot-"
    static let providerSnapshotName = "providers-provider-config.json"

    /// Each category is prepared before importCategory can touch its live
    /// data. Publish the payload and target together by a same-parent rename.
    /// A crash even after writing .live-path but before the move is harmless.
    static func commitSnapshot(of live: URL, named name: String, in root: URL) throws -> URL {
        let fm = FileManager.default
        let pending = root.appendingPathComponent(pendingName, isDirectory: true)
        let committed = root.appendingPathComponent(committedPrefix + name, isDirectory: true)
        try fm.createDirectory(at: pending, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: pending) }
        try fm.copyItem(at: live, to: pending.appendingPathComponent("payload"))
        try Data(live.path.utf8).write(to: pending.appendingPathComponent(".live-path"), options: .atomic)
        try fm.moveItem(at: pending, to: committed)
        return committed.appendingPathComponent("payload")
    }

    struct Marker: Codable {
        var backupId: String
        var startedAt: Date
        var categories: [String]
    }

    static func begin(backupId: String, categories: [String]) throws {
        do {
            guard !FileManager.default.fileExists(atPath: markerURL.path) else {
                throw CocoaError(.fileWriteFileExists, userInfo: [
                    NSLocalizedDescriptionKey: "A previous restore still has recovery data. Restart the app to retry recovery before restoring again."
                ])
            }
            try FileManager.default.createDirectory(at: supportDir,
                                                    withIntermediateDirectories: true)
            let marker = Marker(backupId: backupId, startedAt: Date(), categories: categories)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(marker).write(to: markerURL, options: .atomic)
        } catch {
            logger.error("[Restore] couldn't write in-progress marker: \(error.localizedDescription)")
            throw error
        }
    }

    /// Clear the marker and this run's snapshot after a clean finish.
    ///
    /// Scoped to `runId` so a concurrent restore's staging survives (I3).
    static func finish(runId: String) {
        finish(roots: [stagingRoot(runId: runId)])
    }

    /// Unlinking the marker commits completion. Until that succeeds every
    /// published snapshot must remain available for another launch.
    private static func finish(roots: [URL]) {
        do {
            try FileManager.default.removeItem(at: markerURL)
        } catch {
            logger.error("[Restore] kept snapshots after marker removal failed: \(error.localizedDescription)")
            return
        }
        discardCompletedRoots(roots)
    }

    private static func discardCompletedRoots(_ roots: [URL]) {
        let fm = FileManager.default
        for root in roots {
            do {
                try fm.removeItem(at: root)
            } catch {
                logger.warning("[Restore] will retry snapshot cleanup at launch: \(error.localizedDescription)")
            }
        }
    }

    /// A restore that never completed, if any.
    static func interrupted() -> Marker? {
        guard let data = try? Data(contentsOf: markerURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Marker.self, from: data)
    }

    /// Called at launch. Reports an interrupted restore and restores whatever
    /// snapshot survived.
    ///
    /// Deliberately conservative: it puts back the directories it has a
    /// complete copy-aside for and then clears the marker. It does NOT try to
    /// undo the DB-backed categories — those are Merge/LWW and idempotent, so
    /// a half-applied merge is a superset of the previous state rather than a
    /// corruption, and re-running the same restore converges.
    @discardableResult
    static func reconcileAtLaunch() -> Marker? {
        let fm = FileManager.default
        // Confirm absence by listing the journal. A failed read or decode of
        // an existing marker must never discard the only rollback copy.
        guard let contents = try? fm.contentsOfDirectory(atPath: supportDir.path) else { return nil }
        let roots = contents.filter { $0 == "rollback" || $0.hasPrefix("rollback-") }
            .map { supportDir.appendingPathComponent($0, isDirectory: true) }
        guard contents.contains(markerURL.lastPathComponent) else {
            discardCompletedRoots(roots)
            return nil
        }
        guard let marker = interrupted() else {
            logger.warning("[Restore] retained rollback staging with an unreadable marker")
            return nil
        }
        logger.error("[Restore] previous restore did NOT complete: backupId=\(marker.backupId) startedAt=\(marker.startedAt) categories=\(marker.categories.joined(separator: ","))")

        var restored = 0
        var complete = true
        let directoryTargets: [String: URL] = {
            let dirs: [(BackupCategory, URL)] = [
                (.sharedFiles, AIChatViewModel.psycheSharedPersistentDir),
                (.memory, AIChatViewModel.psycheMemoryPersistentDir),
                (.bots, BotDirectoryLayout.botsRootURL),
                (.mcpServers, MCPStore.syncFileURL.deletingLastPathComponent())
            ]
            return Dictionary(uniqueKeysWithValues: dirs.map {
                ("\($0.0.rawValue)-\($0.1.lastPathComponent)", $0.1)
            })
        }()
        for root in roots {
            guard let names = try? fm.contentsOfDirectory(atPath: root.path) else {
                complete = false
                continue
            }
            for name in names {
                let saved = root.appendingPathComponent(name)
                do {
                    if name == pendingName {
                        // Never replay a partial copy, even if its metadata exists.
                        try fm.removeItem(at: saved)
                        continue
                    }
                    if name.hasPrefix(committedPrefix) {
                        let target = String(name.dropFirst(committedPrefix.count))
                        let path = try String(contentsOf: saved.appendingPathComponent(".live-path"), encoding: .utf8)
                        let payload = saved.appendingPathComponent("payload")
                        if target == providerSnapshotName {
                            let live = ProviderConfigStore.configFileURLForBackup
                            guard path == live.path else { throw CocoaError(.fileReadCorruptFile) }
                            try restoreSnapshotFile(payload, to: live)
                        } else {
                            guard let live = directoryTargets[target], path == live.path,
                                  try payload.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                            else { throw CocoaError(.fileReadCorruptFile) }
                            try restoreMissingFiles(directory: payload, onto: live)
                        }
                        restored += 1
                    } else if name == providerSnapshotName + fileSnapshotSidecarSuffix {
                        // Legacy snapshots predate the atomic directory envelope.
                        let live = ProviderConfigStore.configFileURLForBackup
                        let path = try String(contentsOf: saved, encoding: .utf8)
                        guard path == live.path else { throw CocoaError(.fileReadCorruptFile) }
                        try restoreSnapshotFile(root.appendingPathComponent(providerSnapshotName), to: live)
                        restored += 1
                    } else if name.hasSuffix(fileSnapshotSidecarSuffix) {
                        throw CocoaError(.fileReadCorruptFile)
                    } else if name == providerSnapshotName {
                        // The sidecar handles this file.
                        continue
                    } else {
                        guard let live = directoryTargets[name] else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        // The legacy copier wrote this file last, before import.
                        // Confirm absence by listing the directory: an unreadable
                        // marker or a damaged committed snapshot must fail closed.
                        guard try fm.contentsOfDirectory(atPath: saved.path).contains(".live-path") else {
                            logger.info("[Restore] discarded unfinished legacy copy \(name)")
                            continue
                        }
                        let path = try String(contentsOf: saved.appendingPathComponent(".live-path"), encoding: .utf8)
                        guard path == live.path else { throw CocoaError(.fileReadCorruptFile) }
                        try restoreMissingFiles(directory: saved, onto: live, legacyMetadata: true)
                        restored += 1
                    }
                } catch {
                    complete = false
                    logger.error("[Restore] retained snapshot \(name): \(error.localizedDescription)")
                }
            }
        }
        if complete { finish(roots: roots) }
        logger.info("[Restore] launch reconcile: restored \(restored) snapshot(s), complete=\(complete)")
        return marker
    }

    /// Suffix for the sidecar that records a FILE snapshot's live target.
    static let fileSnapshotSidecarSuffix = ".live-path-of"

    /// Preserve a file changed after the snapshot. Keep the older copy beside
    /// it for manual recovery when its contents differ.
    static func restoreSnapshotFile(_ saved: URL, to live: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: live.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fm.fileExists(atPath: live.path) else {
            try fm.copyItem(at: saved, to: live)
            return
        }
        if fm.contentsEqual(atPath: saved.path, andPath: live.path) { return }
        let recovery = live.appendingPathExtension("recovery-\(UUID().uuidString)")
        try fm.copyItem(at: saved, to: recovery)
    }

    /// Restore only missing files. A user or a background task may have
    /// changed the live tree since the snapshot was taken.
    static func restoreMissingFiles(directory saved: URL, onto live: URL,
                                    legacyMetadata: Bool = false) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: live, withIntermediateDirectories: true)
        var walkError: Error?
        guard let entries = fm.enumerator(at: saved,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                errorHandler: { _, error in walkError = error; return false })
        else { throw CocoaError(.fileReadUnknown) }
        let prefix = saved.standardizedFileURL.path + "/"
        for case let entry as URL in entries {
            let values = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                if values.isDirectory == true { entries.skipDescendants() }
                continue
            }
            guard entry.standardizedFileURL.path.hasPrefix(prefix) else { continue }
            let relative = String(entry.standardizedFileURL.path.dropFirst(prefix.count))
            if legacyMetadata && relative == ".live-path" { continue }
            let destination = live.appendingPathComponent(relative)
            let rootPath = live.resolvingSymlinksInPath().standardizedFileURL.path
            let destinationPath = destination.resolvingSymlinksInPath().standardizedFileURL.path
            guard destinationPath.hasPrefix(rootPath + "/") else { continue }
            if values.isDirectory == true {
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            } else if !fm.fileExists(atPath: destination.path) {
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: entry, to: destination)
            }
        }
        if let walkError { throw walkError }
    }

    /// Replace `live` with `saved` without a window where neither exists.
    ///
    /// The previous `removeItem` + `copyItem` pair left the user's directory
    /// deleted and not yet replaced if the process died between the two — for
    /// the shared-files category that is the whole directory. `replaceItemAt`
    /// is the atomic swap this needs.
    static func atomicReplace(directory saved: URL, onto live: URL) throws {
        let fm = FileManager.default
        // replaceItemAt needs the replacement to sit next to the target, and it
        // consumes it, so work from a copy.
        let staged = live.deletingLastPathComponent()
            .appendingPathComponent(".restore-swap-\(UUID().uuidString)", isDirectory: true)
        try? fm.removeItem(at: staged)
        try fm.copyItem(at: saved, to: staged)
        // Don't carry the bookkeeping file into the live tree.
        try? fm.removeItem(at: staged.appendingPathComponent(".live-path"))
        if fm.fileExists(atPath: live.path) {
            _ = try fm.replaceItemAt(live, withItemAt: staged)
        } else {
            try fm.moveItem(at: staged, to: live)
        }
    }
}
