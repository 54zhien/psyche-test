import Foundation
import CloudKit
import CryptoKit
import os.log

private let logger = AppLogger(category: "CloudSync")

@available(iOS 17.0, *)
extension CloudSyncEngine {
    // MARK: - Start / Stop

    /// [T-icloud-zone-delete-resurrect] Tear the CKSyncEngine down so the
    /// `saveZone` changes it keeps pending for `device-<myId>` and the legacy
    /// `devices` zone cannot land after the user deletes those zones from the
    /// Zones inventory. Deliberately does NOT touch `isEnabled`: this is a
    /// momentary hold, not the user turning sync off, and the preference must
    /// survive so `resumeAfterZonePurge()` can put things back exactly as they
    /// were. Dropping the engine also drops its queued changes, which is the
    /// point — `state.remove(pendingDatabaseChanges:)` has no public spelling
    /// for "forget this saveZone".
    func suspendForZonePurge() {
        guard syncEngine != nil else { return }
        logger.info("[CloudSync] suspending engine for zone purge")
        syncEngine = nil
        stopForegroundSyncTimer()
        pendingSendTask?.cancel()
        pendingSendTask = nil
    }

    /// Restart after a zone purge, but only if sync is still switched on.
    /// `start()` is idempotent, and `queueZonesAndDeviceRecord` now skips any
    /// zone on the purge list, so restarting cannot undo the delete.
    func resumeAfterZonePurge() async {
        guard isEnabled else { return }
        logger.info("[CloudSync] resuming engine after zone purge")
        await start()
    }

    /// [T-icloud-zone-delete-resurrect] Zone names the user has explicitly
    /// deleted from the Zones inventory. Persisted, because the resurrection
    /// otherwise comes back on the NEXT LAUNCH: `start()` unconditionally
    /// re-queues `saveZone` for this device's v1 zone and the legacy `devices`
    /// zone, so without a durable record the zone the user deleted today is
    /// simply re-created tomorrow.
    ///
    /// This is a v1-only tombstone. v1 is the legacy engine being migrated
    /// away from, and re-creating its zones has no value once the user has
    /// deliberately reclaimed that space; if v1 ever genuinely needs the zone
    /// again (sync re-enabled from scratch), `clearZonePurgeTombstones()`
    /// drops the list.
    private static let purgedZonesKey = "cloudSync.v1.purgedZones"

    static var purgedZoneNames: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: purgedZonesKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: purgedZonesKey) }
    }

    static func markZonePurged(_ zoneName: String) {
        var set = purgedZoneNames
        guard !set.contains(zoneName) else { return }
        set.insert(zoneName)
        purgedZoneNames = set
        logger.info("[CloudSync] zone marked purged (will not be re-created): \(zoneName)")
    }

    /// Forget every purge tombstone — used when the user re-enables sync or
    /// runs the "Delete iCloud Data" recovery flow, both of which legitimately
    /// want a clean slate rather than the old suppressions.
    static func clearZonePurgeTombstones() {
        guard !purgedZoneNames.isEmpty else { return }
        UserDefaults.standard.removeObject(forKey: purgedZonesKey)
        logger.info("[CloudSync] cleared zone purge tombstones")
    }

    func start() async {
        guard isEnabled else {
            syncStatus = .disabled
            return
        }
        guard syncEngine == nil else { return }

        // [T-ios-reboot-keychain-identity-rotation] Refuse to start on a
        // provisional identity. `start()` is reached from the scenePhase→.active
        // handler, which iOS can run on a background relaunch BEFORE first unlock
        // after a reboot; the Keychain is unreadable in that window, so
        // `DeviceIdentity.deviceId` answers with a throwaway id. Starting here
        // would name the zone `device-provisional-…`, register a duplicate
        // SyncDevice, and orphan this device's real zone — and every
        // `$0.id != DeviceIdentity.deviceId` filter below would then treat our own
        // records as a peer's. Bail; the same handler runs again after unlock (and
        // `syncEngine == nil` still holds, so it starts properly then).
        guard !DeviceIdentity.isProvisional else {
            logger.warning("[CloudSync] start deferred — device identity is provisional (keychain locked after reboot); will start after first unlock")
            return
        }

        guard let container = try? SyncCloudKit.container() else {
            isEnabled = false
            syncStatus = .error(SyncCloudKit.Unavailable().localizedDescription)
            return
        }

        logger.info("[CloudSync] Starting sync engine for device \(DeviceIdentity.zoneName)")

        // Set zone name on ChatStore so markDirty() works
        await ChatStore.shared.setSyncZoneName(DeviceIdentity.zoneName)

        // Detect fresh install: if local DB has no sessions, allow importing
        // own-zone records from iCloud (normally skipped to avoid duplicates).
        let localSessions = await ChatStore.shared.listSessions()
        isRestoringFromCloud = localSessions.isEmpty
        if isRestoringFromCloud {
            logger.info("[CloudSync] Fresh install detected — will import own-zone records from iCloud")
            // Reset backfill key so remote→local merge runs after restore
            UserDefaults.standard.removeObject(forKey: "cloudSync.backfillDone.v1")
        }

        let config: CKSyncEngine.Configuration
        if let state = stateSerialization {
            config = CKSyncEngine.Configuration(
                database: container.privateCloudDatabase,
                stateSerialization: state,
                delegate: self
            )
        } else {
            config = CKSyncEngine.Configuration(
                database: container.privateCloudDatabase,
                stateSerialization: nil,
                delegate: self
            )
        }

        let engine = CKSyncEngine(config)
        self.syncEngine = engine

        // Restore global etags (SyncDevice/Skill/ProviderConfig/EnvVar)
        // before any upload so the first post-launch save reuses the
        // server's existing etag instead of colliding with "record to
        // insert already exists".
        loadGlobalEtagCache()

        // Queue zones + device record via CKSyncEngine pending changes (no direct CloudKit calls)
        queueZonesAndDeviceRecord()

        // Discover and subscribe to remote device zones
        await discoverDeviceZones()

        // One-time backfill: merge remote_sessions/messages into local tables
        // (handles data fetched before mergeRemoteSession was added)
        let backfillKey = "cloudSync.backfillDone.v1"
        if !UserDefaults.standard.bool(forKey: backfillKey) {
            await ChatStore.shared.backfillRemoteToLocal()
            UserDefaults.standard.set(true, forKey: backfillKey)
        }

        // Start periodic dirty scanner for skills
        SyncDirtyScanner.shared.start()

        // Start periodic foreground sync (every 60s)
        startForegroundSyncTimer()

        // Pre-compute pending changes so nextRecordZoneChangeBatch can return them synchronously
        await refreshPendingChanges()
    }

    private func startForegroundSyncTimer() {
        foregroundSyncTimer?.invalidate()
        foregroundSyncTimer = Timer.scheduledTimer(withTimeInterval: 180, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                guard self.syncEngine != nil else { return }
                let t0 = CFAbsoluteTimeGetCurrent()
                logger.info("[CloudSync] Periodic foreground sync")
                // Reset device record fail counter so periodic sync can retry
                self.deviceRecordFailCount = 0
                self.queueDeviceRecord()
                let t1 = CFAbsoluteTimeGetCurrent()
                // Re-discover device zones periodically in case new devices registered
                await self.discoverDeviceZones()
                let t2 = CFAbsoluteTimeGetCurrent()
                await self.triggerSend()
                let t3 = CFAbsoluteTimeGetCurrent()
                await self.triggerFetch()
                let t4 = CFAbsoluteTimeGetCurrent()
                logger.info("[CloudSync] Periodic sync done: queue=\(String(format: "%.0f", (t1-t0)*1000))ms discover=\(String(format: "%.0f", (t2-t1)*1000))ms send=\(String(format: "%.0f", (t3-t2)*1000))ms fetch=\(String(format: "%.0f", (t4-t3)*1000))ms total=\(String(format: "%.0f", (t4-t0)*1000))ms")
            }
        }
    }

    func stopForegroundSyncTimer() {
        foregroundSyncTimer?.invalidate()
        foregroundSyncTimer = nil
    }

    /// Build CKRecords from dirty records. Must be called OUTSIDE delegate callbacks.
    func refreshPendingChanges() async {
        let refreshStart = CFAbsoluteTimeGetCurrent()
        let enabled = enabledRecordTypes
        let dirtyRecords = await ChatStore.shared.loadDirtyRecords(limit: 100 + blockedRevisions.count)
            .filter { enabled.contains($0.recordType) }

        // Skip records that are already queued in pendingChanges to avoid
        // building duplicate CKRecords when willSendChanges is called before
        // the previous batch's clearDirtyRecord has completed.
        let alreadyQueued = pendingChanges.queuedRecordNames()
        let filteredDirty = dirtyRecords.filter { dirty in
            let recordName = "\(dirty.recordType):\(dirty.recordId)"
            if let blocked = blockedRevisions[recordName], blocked == dirty.createdAt { return false }
            return !alreadyQueued.contains(recordName) && queuedDirtyRevisions[recordName] == nil
        }
        guard !filteredDirty.isEmpty else { return }

        // Build CKRecords off the main actor to avoid blocking UI.
        // buildCKRecord reads SQLite (via ChatStore actor), encodes JSON, and may
        // ZIP skill files — all CPU/IO-intensive work that shouldn't run on @MainActor.
        let (records, deleteIDs) = await Task.detached { [weak self] () -> ([CKRecord], [CKRecord.ID]) in
            guard let self else { return ([], []) }
            var records: [CKRecord] = []
            var deleteIDs: [CKRecord.ID] = []

            for dirty in filteredDirty {
                // Guard against empty values — CKRecord.ID throws NSException for empty recordName
                guard !dirty.recordType.isEmpty, !dirty.recordId.isEmpty, !dirty.zoneName.isEmpty else {
                    logger.warning("[CloudSync] Skipping dirty record with empty fields: type='\(dirty.recordType)' id='\(dirty.recordId)' zone='\(dirty.zoneName)'")
                    let recordName = "\(dirty.recordType):\(dirty.recordId)"
                    await ChatStore.shared.clearDirtyRecord(recordName: recordName)
                    continue
                }
                if dirty.operation != "delete" {
                    switch await ChatStore.shared.ordinaryUploadScope(
                        recordType: dirty.recordType, recordId: dirty.recordId
                    ) {
                    case .roomExecution, .missing:
                        await ChatStore.shared.clearDirtyRecord(
                            recordName: "\(dirty.recordType):\(dirty.recordId)",
                            ifOperation: dirty.operation, ifCreatedAtAtMost: dirty.createdAt)
                        continue
                    case .unavailable: continue
                    case .ordinary, .unrelated: break
                    }
                }
                if dirty.operation == "delete" {
                    // Sync the deletion to CloudKit so the cloud record is removed.
                    // Other devices will receive the deletion but won't delete local data —
                    // they just clean up reference tables. The deleted content will only
                    // re-appear in the cloud if it's genuinely modified on another device.
                    let zoneID = CKRecordZone.ID(zoneName: dirty.zoneName)
                    let deleteRecordName = "\(dirty.recordType):\(dirty.recordId)"
                    var deleteRecordID: CKRecord.ID?
                    let deleteOk = noff_try_objc {
                        deleteRecordID = CKRecord.ID(recordName: deleteRecordName, zoneID: zoneID)
                    }
                    guard deleteOk, let deleteRecordID else {
                        logger.error("[CloudSync] CKRecord.ID threw for delete recordName '\(deleteRecordName)' — clearing")
                        await ChatStore.shared.clearDirtyRecord(recordName: deleteRecordName)
                        continue
                    }
                    deleteIDs.append(deleteRecordID)
                    logger.info("[CloudSync] Queued cloud deletion: \(deleteRecordName)")
                } else {
                    if let record = await self.buildCKRecord(type: dirty.recordType, id: dirty.recordId) {
                        records.append(record)
                    } else {
                        // Messages with a failed payload and unstable Skills must remain dirty.
                        // For other types, nil means the record no longer exists — clear it.
                        if dirty.recordType == "Message",
                           await ChatStore.shared.sessionIdForMessage(dirty.recordId) != nil {
                            logger.warning("[CloudSync] Message asset preparation failed; keeping dirty revision")
                            continue
                        }
                        if dirty.recordType == "Skill" {
                            let localExists = await MainActor.run { SkillStore.shared.skills.contains { $0.id == dirty.recordId } }
                            if localExists {
                                logger.info("[SkillSync] QUEUE deferred: '\(dirty.recordId)' still exists but unstable — keeping dirty for next cycle")
                                continue
                            } else {
                                logger.info("[SkillSync] QUEUE clear: '\(dirty.recordId)' no longer exists locally — removing dirty entry")
                            }
                        }
                        let recordName = "\(dirty.recordType):\(dirty.recordId)"
                        logger.debug("[CloudSync] buildCKRecord returned nil for \(recordName), clearing stale dirty")
                        await ChatStore.shared.clearDirtyRecord(recordName: recordName)
                    }
                }
            }
            return (records, deleteIDs)
        }.value

        let revisions = Dictionary(uniqueKeysWithValues: filteredDirty.map {
            ("\($0.recordType):\($0.recordId)", $0.createdAt)
        })
        for record in records {
            queuedDirtyRevisions[record.recordID.recordName] = revisions[record.recordID.recordName]
        }
        for id in deleteIDs {
            queuedDirtyRevisions[id.recordName] = revisions[id.recordName]
        }
        pendingChanges.append(records: records, deleteIDs: deleteIDs)

        if !records.isEmpty || !deleteIDs.isEmpty {
            let refreshMs = (CFAbsoluteTimeGetCurrent() - refreshStart) * 1000
            var typeCounts: [String: Int] = [:]
            for r in records { typeCounts[r.recordType, default: 0] += 1 }
            let breakdown = typeCounts.sorted { $0.value > $1.value }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            logger.info("[CloudSync] ⏱ refreshPendingChanges: \(records.count) to save, \(deleteIDs.count) to delete in \(String(format: "%.0f", refreshMs))ms (dirty=\(dirtyRecords.count) filtered=\(filteredDirty.count)) [\(breakdown)]")
        }
    }

    func triggerFetch() async {
        guard let engine = syncEngine else { return }
        syncStatus = .syncing
        // Call engine.fetchChanges() in a detached task to avoid re-entering
        // CKSyncEngine from @MainActor context that may overlap with delegate callbacks.
        do {
            try await Task.detached { [engine] in
                try await engine.fetchChanges()
            }.value
            syncStatus = .idle
            lastSyncDate = Date()
        } catch {
            logger.error("[CloudSync] Fetch error: \(error)")
            syncStatus = .error(error.localizedDescription)
        }
    }

    func triggerSend() async {
        guard let engine = syncEngine else { return }
        guard !isSending else {
            logger.debug("[CloudSync] triggerSend skipped — already sending")
            return
        }
        isSending = true
        let s0 = CFAbsoluteTimeGetCurrent()
        await cleanStalePendingRecords()
        let s1 = CFAbsoluteTimeGetCurrent()
        await refreshPendingChanges()
        let s2 = CFAbsoluteTimeGetCurrent()
        syncStatus = .syncing
        do {
            try await Task.detached { [engine] in
                try await engine.sendChanges()
            }.value
            syncStatus = .idle
            lastSyncDate = Date()
        } catch {
            logger.error("[CloudSync] Send error: \(error)")
            syncStatus = .error(error.localizedDescription)
        }
        let s3 = CFAbsoluteTimeGetCurrent()
        logger.info("[CloudSync] triggerSend: cleanStale=\(String(format: "%.0f", (s1-s0)*1000))ms refresh=\(String(format: "%.0f", (s2-s1)*1000))ms sendChanges=\(String(format: "%.0f", (s3-s2)*1000))ms")
        isSending = false
    }

    /// Schedule a debounced send after a short delay (default 3s).
    /// Cancels any previously scheduled send, coalescing rapid markDirty calls.
    func scheduleSend(delay: TimeInterval = 3.0) {
        guard isEnabled, syncEngine != nil else { return }
        pendingSendTask?.cancel()
        pendingSendTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                return // cancelled
            }
            await self.triggerSend()
        }
    }

    /// Full state wipe for account switches — clears everything including dirty records.
    func resetSyncState() async {
        syncEngine = nil
        stateSerialization = nil
        try? FileManager.default.removeItem(at: stateURL)
        serverRecordCache.removeAll()
        loadedSessionCaches.removeAll()
        dirtySessionCaches.removeAll()
        sessionCacheLRU.removeAll()
        try? FileManager.default.removeItem(at: sessionCacheDir)
        try? FileManager.default.createDirectory(at: sessionCacheDir, withIntermediateDirectories: true)
        await ChatStore.shared.clearAllRemoteTables()
        knownDevices = []
        lastSyncDate = nil
        syncStatus = .idle
    }

    /// Remove any CKSyncEngine pending saves not backed by a dirty record.
    /// Prevents "ghost" pendings left from crash recovery that block the queue.
    private func cleanStalePendingRecords() async {
        guard let engine = syncEngine else { return }
        let dirtyRecords = await ChatStore.shared.loadDirtyRecords()
        let dirtyNames = Set(dirtyRecords.map { "\($0.recordType):\($0.recordId)" })

        var staleChanges: [CKSyncEngine.PendingRecordZoneChange] = []
        for pending in engine.state.pendingRecordZoneChanges {
            if case .saveRecord(let recordID) = pending {
                let name = recordID.recordName
                if !dirtyNames.contains(name) {
                    staleChanges.append(pending)
                }
            }
        }
        if !staleChanges.isEmpty {
            logger.info("[CloudSync] Removing \(staleChanges.count) stale pending records")
            engine.state.remove(pendingRecordZoneChanges: staleChanges)
        }
    }
}
