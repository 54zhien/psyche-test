import CryptoKit
import Foundation
import Security
import SQLite3
import UIKit
import os.log

private let logger = AppLogger(category: "ProviderConfigStore")

private extension ChatStore {
    // A rename is not a profile edit. Match the persisted value on the database
    // actor so a stale roster cannot overwrite a newer edit or recreate a Bot.
    func renameBotModel(oldId: String, legacyId: String, newId: String,
                        at date: Date, matchingEdit: Date? = nil) throws -> Bool {
        let sql = """
            UPDATE bots SET model_id_override = ?, updated_at = ?
            WHERE model_id_override IN (?, ?) AND (?5 IS NULL OR updated_at = ?5)
            """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard let db, sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
              sqlite3_bind_text(stmt, 1, newId, -1, Self.sqliteTransient) == SQLITE_OK,
              sqlite3_bind_double(stmt, 2, date.timeIntervalSince1970) == SQLITE_OK,
              sqlite3_bind_text(stmt, 3, oldId, -1, Self.sqliteTransient) == SQLITE_OK,
              sqlite3_bind_text(stmt, 4, legacyId, -1, Self.sqliteTransient) == SQLITE_OK else {
            throw ModelRenameError.bots
        }
        if let matchingEdit, sqlite3_bind_double(stmt, 5, matchingEdit.timeIntervalSince1970) != SQLITE_OK {
            throw ModelRenameError.bots
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw ModelRenameError.bots }
        return sqlite3_changes(db) > 0
    }
}

private enum ModelRenameError: LocalizedError {
    case bots, schedules, changed

    var errorDescription: String? {
        switch self {
        case .bots: return AppLocalized("Unable to save Bot data to local database.")
        case .schedules: return AppLocalized("Could not save scheduled task")
        case .changed: return AppLocalized("Model no longer available")
        }
    }
}

extension ProviderConfigStore {
    // MARK: - Model Entries

    // MARK: - Entry access (stable sort)
    //
    // The storage order of `config.modelEntries` is an implementation detail —
    // it drifts as a side-effect of `replaceEntries` (which removes all entries
    // for an instance and re-appends them at the end), concurrent auto-refresh
    // finishing in non-deterministic order, and iCloud merge insertions. None
    // of that should leak into the UI.
    //
    // All UI-facing reads go through these three getters, which apply a stable
    // sort: by `instance.createdAt` (so entries of the same provider cluster
    // together in a device-consistent order), then by `baseModel.id`
    // (alphabetic within each provider). This gives the user a predictable
    // layout that survives refreshes and syncs unchanged.
    var modelEntries: [ModelEntry] {
        sortedEntries(config.modelEntries)
    }

    /// All entries for one instance (hidden included), newest/most capable
    /// first. [T-model-release-ranking] Shares `visibleEntries`' ordering so the
    /// provider-detail list and the pickers can't disagree about which model is
    /// "first" — see that method for why alphabetical was actively harmful.
    func entries(for instanceId: String) -> [ModelEntry] {
        Self.sortedByReleaseRank(
            config.modelEntries.filter { $0.providerInstanceId == instanceId })
    }

    /// Entries a picker should show for one instance, newest/most capable first.
    ///
    /// [T-model-release-ranking] Deliberately NOT alphabetical. Sorting by
    /// `baseModel.id` puts `gpt-5` above `gpt-5.6-sol` — i.e. it surfaces the
    /// oldest model first, and in the Codex OAuth case the top of the list was
    /// a model the account cannot even call (Psyche#83: the 400 renders as an
    /// empty reply, so a new user reads it as "the app is broken"). Ranking by
    /// release date, then output price, then context window puts the six
    /// callable Codex models in the top six with no hand-maintained order.
    /// Undated models keep their alphabetical order and sit at the end — they
    /// are custom/local/relay entries, so they must stay visible.
    func visibleEntries(for instanceId: String) -> [ModelEntry] {
        Self.sortedByReleaseRank(
            config.modelEntries.filter { $0.providerInstanceId == instanceId && !$0.isHidden })
    }

    /// [T-model-release-ranking] Release-rank sort that ranks each entry ONCE
    /// (decorate-sort-undecorate), which is what every list-shaped caller should
    /// use instead of `sorted(by: releaseRankOrder)`.
    ///
    /// `releaseRankOrder` resolves BOTH sides on every comparison, so an n-entry
    /// sort performs O(n log n) `ModelReleaseIndex.rank` calls instead of n — and
    /// the first of those also pays for the lazy catalog build. Android hit
    /// exactly this and ANR'd (710b43a64): a Pixel 4a with 939 visible entries
    /// spent ~18,600 rank calls on the main thread while opening a chat, the
    /// first one parsing a 4.5 MB models.dev catalog under memory pressure. iOS
    /// has the same shape with a cheaper index; this removes the complexity
    /// cliff before it is reported.
    ///
    /// The ordering is bit-for-bit identical to `sorted(by: releaseRankOrder)` —
    /// same keys, same `baseModel.id` tiebreak, so the order stays total and the
    /// list cannot jitter. Fewer than two elements return as-is so a device with
    /// no models never triggers a catalog parse just to sort nothing.
    static func sortedByReleaseRank(_ entries: [ModelEntry]) -> [ModelEntry] {
        guard entries.count > 1 else { return entries }
        return entries
            .map { entry in
                (entry: entry, rank: ModelReleaseIndex.rank(
                    modelId: entry.baseModel.id,
                    displayName: entry.baseModel.displayName,
                    contextWindow: entry.baseModel.contextWindow))
            }
            .sorted { a, b in
                if a.rank < b.rank { return true }
                if b.rank < a.rank { return false }
                return a.entry.baseModel.id < b.entry.baseModel.id
            }
            .map(\.entry)
    }

    /// [T-model-release-ranking] The shared comparator. Falls back to the model
    /// id so the order is total and stable when two entries rank identically
    /// (both undated, same price, same context) — otherwise `sorted` could
    /// reshuffle equal elements between reads and the list would visibly jitter.
    ///
    /// Prefer `sortedByReleaseRank` for sorting a whole list — this pairwise form
    /// is for tiebreaking inside another comparator (e.g. the picker's
    /// search-relevance sort), where each side is ranked at most a few times.
    static func releaseRankOrder(_ a: ModelEntry, _ b: ModelEntry) -> Bool {
        let ra = ModelReleaseIndex.rank(modelId: a.baseModel.id,
                                        displayName: a.baseModel.displayName,
                                        contextWindow: a.baseModel.contextWindow)
        let rb = ModelReleaseIndex.rank(modelId: b.baseModel.id,
                                        displayName: b.baseModel.displayName,
                                        contextWindow: b.baseModel.contextWindow)
        if ra < rb { return true }
        if rb < ra { return false }
        return a.baseModel.id < b.baseModel.id
    }

    /// Shared sort used by the flat-list getter. Clusters entries by provider
    /// instance (in `createdAt` order), then alphabetizes by `baseModel.id`
    /// within each cluster. Instances not found in the current config fall to
    /// the end in a stable tail (handles the brief window where an entry exists
    /// but its owning instance was just removed).
    private func sortedEntries(_ entries: [ModelEntry]) -> [ModelEntry] {
        var instanceOrder: [String: Int] = [:]
        for (idx, inst) in config.instances.sorted(by: { $0.createdAt < $1.createdAt }).enumerated() {
            instanceOrder[inst.id] = idx
        }
        let orphanRank = Int.max
        return entries.sorted { a, b in
            let ai = instanceOrder[a.providerInstanceId] ?? orphanRank
            let bi = instanceOrder[b.providerInstanceId] ?? orphanRank
            if ai != bi { return ai < bi }
            return a.baseModel.id < b.baseModel.id
        }
    }

    func entry(for entryId: String) -> ModelEntry? {
        if entryId == SystemVoiceProvider.builtinProviderId
            || entryId.hasPrefix(SystemVoiceProvider.builtinProviderId + "/") {
            return SystemVoiceCatalog.entry(forCompositeId: entryId)
        }
        // [T-provider-entry-composite-key] `id` is now the compositeKey
        // ("{instanceId}/{modelId}"). Resolve by composite key first; then fall
        // back to the legacy random uuid and the old ":" composite key so a
        // reference written by an older build (or synced from a not-yet-migrated
        // peer) still resolves. The legacyUuid normalization map rewrites these
        // to composite keys over time, but this lookup keeps them working in the
        // meantime — never returns nil just because a reference is still in an
        // old form.
        // [T-composer-typing-lag] Same precedence as before, via the index.
        let index = currentEntryIndex()
        let entries = config.modelEntries
        if let i = index.byId[entryId] { return entries[i] }
        if let i = index.byUuid[entryId] { return entries[i] }
        if let mapped = legacyUuidToCompositeKey[entryId], let i = index.byId[mapped] { return entries[i] }
        if let i = index.byColonKey[entryId] { return entries[i] }
        return nil
    }

    /// Normalize an entry reference in
    /// any historical form (composite key, legacy random uuid, legacy ":"
    /// composite) to the entry's CURRENT id (the composite key). Returns the
    /// input unchanged when nothing resolves — callers validate afterwards, so
    /// a truly-unknown reference still fails their existence check.
    func normalizeEntryRef(_ ref: String) -> String {
        entry(for: ref)?.id ?? ref
    }

    /// Add a model entry, deduplicating by providerInstanceId + baseModel.id across all entries.
    /// Returns `false` if a duplicate already exists.
    @discardableResult
    func addEntry(_ entry: ModelEntry) -> Bool {
        guard !config.modelEntries.contains(where: {
            $0.providerInstanceId == entry.providerInstanceId && $0.baseModel.id == entry.baseModel.id
        }) else { return false }
        let inferredModel = entry.baseModel.withInferredModality()
        // Stamp userModifiedAt — addEntry is only called when the user explicitly
        // creates a custom entry (UI "Add Model" flow), so the entry carries user intent.
        // [T-provider-entry-composite-key] uuid param wants the random uuid,
        // not entry.id (which is now the composite key).
        let e = ModelEntry(uuid: entry.uuid, providerInstanceId: entry.providerInstanceId,
                           model: inferredModel, overrides: entry.overrides,
                           isCustom: entry.isCustom, isHidden: entry.isHidden,
                           userModifiedAt: Date())
        config.modelEntries.append(e)
        save()
        return true
    }

    @discardableResult
    func updateEntry(_ entry: ModelEntry) -> Bool {
        guard let idx = config.modelEntries.firstIndex(where: { $0.id == entry.id && $0.uuid == entry.uuid }) else {
            return false
        }
        guard config.modelEntries[idx] != entry else { return true }
        var stamped = entry
        stamped.userModifiedAt = Date()
        config.modelEntries[idx] = stamped
        save()
        return true
    }

    func updateEntry(_ entry: ModelEntry, replacing originalId: String) async throws -> Bool {
        if originalId == entry.id { return updateEntry(entry) }
        guard let old = config.modelEntries.first(where: { $0.id == originalId }),
              old.uuid == entry.uuid, old.providerInstanceId == entry.providerInstanceId,
              old.isCustom, entry.isCustom,
              !config.modelEntries.contains(where: { $0.id == entry.id }) else { return false }
        let oldKeys = [old.id, old.legacyColonCompositeKey]
        func refersToOld(_ id: String?) -> Bool { id.map(oldKeys.contains) ?? false }

        // Match the resumable records in ScheduledJobPersistence.saveNow(),
        // including disabled timers. Do not re-arm jobs or change their history.
        let jobs = AgentJobRegistry.shared.list().filter {
            $0.origin != .tool && $0.trigger != .immediate &&
                ($0.state == .pending || $0.state == .running) && refersToOld($0.modelEntryId)
        }.map { ($0, $0.modelEntryId) }
        if !jobs.isEmpty {
            for (job, _) in jobs { job.modelEntryId = entry.id }
            guard ScheduledJobPersistence.shared.saveNow() else {
                for (job, previous) in jobs { job.modelEntryId = previous }
                throw ModelRenameError.schedules
            }
        }

        let store = ChatStore.shared
        let editTime = Date()
        let botsChanged: Bool
        let idx: Int
        do {
            botsChanged = try await store.renameBotModel(
                oldId: old.id, legacyId: old.legacyColonCompositeKey, newId: entry.id, at: editTime)
            // A refresh or another sheet may have edited the catalog during
            // the actor hop. Only undo Bot rows written by this rename.
            guard let current = config.modelEntries.firstIndex(of: old),
                  !config.modelEntries.contains(where: { $0.id == entry.id }) else {
                if botsChanged {
                    _ = try await store.renameBotModel(oldId: entry.id, legacyId: entry.id,
                        newId: old.id, at: Date(), matchingEdit: editTime)
                    await BotStore.shared.reload()
                }
                throw ModelRenameError.changed
            }
            idx = current
        } catch {
            if !jobs.isEmpty {
                for (job, previous) in jobs where job.modelEntryId == entry.id { job.modelEntryId = previous }
                guard ScheduledJobPersistence.shared.saveNow() else { throw ModelRenameError.schedules }
            }
            throw error
        }

        var stamped = entry
        stamped.userModifiedAt = Date()
        // Publish the replacement and its local references in one config change.
        // V3 updates the same UUID. Only the legacy snapshot retires the old key.
        var updated = config
        updated.modelEntries[idx] = stamped
        if refersToOld(updated.defaultPrimaryEntryId) { updated.defaultPrimaryEntryId = entry.id }
        if refersToOld(updated.defaultSubEntryId) { updated.defaultSubEntryId = entry.id }
        if refersToOld(updated.visionEntryId) { updated.visionEntryId = entry.id }
        updated.agentLoopModelEntryIds = updated.agentLoopModelEntryIds.map { refersToOld($0) ? entry.id : $0 }
        for (id, binding) in config.sessionBindings {
            if refersToOld(binding.primarySource.preferredReference) {
                updated.sessionBindings[id]?.primarySource = entry.sessionSource
            }
            if refersToOld(binding.subModelSource?.preferredReference) {
                updated.sessionBindings[id]?.subModelSource = entry.sessionSource
            }
        }
        updated.deletedModelEntries.removeAll { $0.id == entry.id }
        Self.recordTombstone(in: &updated.deletedModelEntries, ids: [old.id])
        legacyUuidToCompositeKey[entry.uuid] = entry.id
        config = updated

        let voice = VoiceSelectionStore.shared
        if refersToOld(voice.inputEntryId) { voice.inputEntryId = entry.id }
        if refersToOld(voice.outputEntryId) { voice.outputEntryId = entry.id }
        for var agent in SubAgentStore.shared.subAgents where refersToOld(agent.modelEntryId) {
            agent.modelEntryId = entry.id
            SubAgentStore.shared.upsertSubAgent(agent)
        }
        save()
        if botsChanged { await BotStore.shared.reload() }
        return true
    }

    func removeEntry(_ entryId: String) {
        config.modelEntries.removeAll { $0.id == entryId }
        clearSelections(for: [entryId])
        config.agentLoopModelEntryIds.removeAll { $0 == entryId }
        Self.recordTombstone(in: &config.deletedModelEntries, ids: [entryId])
        save()
        // [T-icloud-provider-sync-consistency] emitV3MarkDirty no longer
        // infers deletes from the snapshot diff, so an explicit removal must
        // emit its own V3 delete tombstone here.
        Task { await ChatStore.shared.markDirty(recordType: "ProviderModelEntryV3", recordId: entryId, operation: "delete") }
    }

    @discardableResult
    func replaceEntries(for instanceId: String, models rawModels: [LLMModel], caller: String = #function) -> ModelListDiff {
        // [T-icloud-provider-sync-consistency] Deduplicate the incoming model
        // list by id BEFORE building entries. Some provider /v1/models
        // endpoints (notably the OpenAI-compatible OAuth path) can return the
        // same model id multiple times; without this guard each duplicate
        // became its own entry row (one model showing up 2-3× in the picker).
        // Keep first occurrence, preserve order.
        var seenModelIds = Set<String>()
        let models = rawModels.filter { seenModelIds.insert($0.id).inserted }
        if models.count != rawModels.count {
            logger.warning("[ModelList] replaceEntries caller=\(caller) instance=\(instanceId.prefix(8)) — provider returned \(rawModels.count - models.count) duplicate model id(s); deduped to \(models.count)")
        }
        // [T-model-entry-voice-seed-doubling] One entry per uuid. Builds since
        // 974c19cbf appended an absent voice-template seed twice per refresh
        // (see `preservedVoice` below), so a store can hold the same entry
        // 2^n times; collapsing the copies here heals it on the next refresh.
        let existing = Self.collapsingRepeatedEntries(
            config.modelEntries.filter { $0.providerInstanceId == instanceId })
        let existingEntryIds = Set(existing.map(\.id))
        let beforeIds = existing.map { $0.baseModel.id }.sorted()
        let afterIds = models.map { $0.id }.sorted()
        let beforeSet = Set(beforeIds)
        let afterSet = Set(afterIds)
        let added = afterSet.subtracting(beforeSet).sorted()
        let removed = beforeSet.subtracting(afterSet).sorted()
        let kept = beforeSet.intersection(afterSet).count
        let instanceLabel = config.instances.first(where: { $0.id == instanceId })?.label ?? "?"
        logger.info("[ModelList] replaceEntries caller=\(caller) instance=\(instanceLabel)(\(instanceId.prefix(8))) before=\(beforeIds.count) after=\(afterIds.count) kept=\(kept) added=\(added.count)[\(added.prefix(10).joined(separator: ","))] removed=\(removed.count)[\(removed.prefix(10).joined(separator: ","))]")

        // Build a single lookup: baseModel.id → existing entry (prefer non-custom if both exist).
        // Read baseModel.id here so lookup keys align with API-reported ids, not overridden names.
        var existingByModelId: [String: ModelEntry] = [:]
        for entry in existing {
            if let prev = existingByModelId[entry.baseModel.id] {
                // Prefer non-custom so its UUID is reused over a custom duplicate
                if entry.isCustom && !prev.isCustom { continue }
            }
            existingByModelId[entry.baseModel.id] = entry
        }

        config.modelEntries.removeAll { $0.providerInstanceId == instanceId }

        let refreshedModelIds = Set(models.map(\.id))
        // Template-sourced voice models have authoritative modalityOverride that
        // must never be overwritten by API-inferred modality (which typically lacks
        // audio bits). Build a lookup: model.id → template's modalityOverride.
        let templateModalityById: [String: ModelModality] = {
            guard let tpl = VoiceProviderTemplate.template(forBaseURL: config.instances.first(where: { $0.id == instanceId })?.effectiveCustomBaseURL) else { return [:] }
            var dict: [String: ModelModality] = [:]
            for m in tpl.mockModels {
                if let mod = m.modalityOverride, mod.contains(.audioInput) || mod.contains(.audioOutput) {
                    dict[m.id] = mod
                }
            }
            return dict
        }()
        let newEntries = models.map { model -> ModelEntry in
            let prior = existingByModelId[model.id]
            var resolved = model.withInferredModality()
            if let templateModality = templateModalityById[model.id] {
                resolved = resolved.withModalityOverride(templateModality)
            }
            return ModelEntry(
                uuid: prior?.uuid ?? UUID().uuidString,  // [composite-key] keep random uuid, not id(=compositeKey)
                providerInstanceId: instanceId,
                model: resolved,
                overrides: prior?.overrides ?? ModelOverrides(),
                isCustom: false,
                isHidden: prior?.isHidden ?? false,
                userModifiedAt: prior?.userModifiedAt,
                // [T-model-absence-grace] Listed again ⇒ clear any absence
                // mark. A model that comes back is indistinguishable from one
                // that never left, overrides included.
                absentSince: nil
            )
        }
        config.modelEntries.append(contentsOf: newEntries)

        let now = Date()
        let absentCatalog = existing.filter { !$0.isCustom && !refreshedModelIds.contains($0.baseModel.id) }
        var keptAbsent: [ModelEntry] = []
        var expiredAbsent: [ModelEntry] = []
        for entry in absentCatalog {
            let since = entry.absentSince ?? now
            if now.timeIntervalSince(since) > Self.modelAbsenceGracePeriod {
                expiredAbsent.append(entry)
            } else {
                var kept = entry
                kept.absentSince = since   // first miss stamps the clock; later misses keep it
                keptAbsent.append(kept)
            }
        }
        config.modelEntries.append(contentsOf: keptAbsent)
        if !keptAbsent.isEmpty {
            let newlyAbsent = keptAbsent.filter { $0.absentSince == now }.count
            logger.info("[ModelList] replaceEntries caller=\(caller) instance=\(instanceLabel)(\(instanceId.prefix(8))) kept \(keptAbsent.count) unlisted catalog entr(ies) within the \(Int(Self.modelAbsenceGracePeriod / 3600))h grace window (\(newlyAbsent) newly absent): [\(keptAbsent.map { $0.baseModel.id }.prefix(10).joined(separator: ","))]")
        }
        if !expiredAbsent.isEmpty {
            logger.info("[ModelList] replaceEntries caller=\(caller) instance=\(instanceLabel)(\(instanceId.prefix(8))) dropped \(expiredAbsent.count) catalog entr(ies) absent for more than the grace window: [\(expiredAbsent.map { $0.baseModel.id }.prefix(10).joined(separator: ","))]")
        }

        // Keep custom entries whose model ID was NOT covered by the refreshed list — enrich them too
        let remainingCustom = existing.filter { $0.isCustom && !refreshedModelIds.contains($0.baseModel.id) }
        let enrichedCustom = remainingCustom.map { entry in
            ModelEntry(
                uuid: entry.uuid,
                providerInstanceId: entry.providerInstanceId,
                model: entry.baseModel.withInferredModality(),
                overrides: entry.overrides,
                isCustom: true,
                isHidden: entry.isHidden,
                userModifiedAt: entry.userModifiedAt,
                // Custom entries were never deleted for being unlisted, so they
                // carry no absence state; preserve whatever they had rather than
                // silently resetting it.
                absentSince: entry.absentSince
            )
        }
        config.modelEntries.append(contentsOf: enrichedCustom)
        if !enrichedCustom.isEmpty {
            logger.info("[ModelList] replaceEntries caller=\(caller) instance=\(instanceLabel)(\(instanceId.prefix(8))) preserved \(enrichedCustom.count) custom entries: [\(enrichedCustom.map { $0.baseModel.id }.prefix(10).joined(separator: ","))]")
        }

        // [T-mimo-shadow-voice] Preserve AUDIO-modality template seed entries that
        // the real /models list didn't return. Vendors like MiMo ride their ASR/TTS
        // on /v1/chat/completions and never expose those models via /v1/models, so
        // the voice seed entries (from VoiceProviderTemplate.mockModels) aren't in
        // `refreshedModelIds` — without this they'd be wiped on every refresh (the
        // dual-purpose DashScope bug), breaking the Voice Services shadow view. Keep
        // any non-custom (custom already handled above) existing entry that is (a)
        // absent from the refreshed list, (b) audio-modality, and (c) a member of
        // this instance's voice template mockModels — so we only protect genuine
        // template seeds, not stray audio entries.
        if let tpl = VoiceProviderTemplate.template(forBaseURL: config.instances.first(where: { $0.id == instanceId })?.effectiveCustomBaseURL) {
            let templateVoiceIds = Set(tpl.mockModels
                .filter { ($0.modalityOverride ?? []).contains(.audioInput) || ($0.modalityOverride ?? []).contains(.audioOutput) }
                .map { $0.id })
            // [T-model-entry-voice-seed-doubling] Skip seeds the absence-grace
            // pass above already re-added: a non-custom entry missing from the
            // list is in `keptAbsent` too, and appending it here as well put
            // two copies back on every refresh - each copy was then preserved
            // twice on the next one (2^n; 1,048,574 copies of two MiniMax
            // speech seeds and a 303 MB provider-config.json after ~20
            // refreshes, so launch blew the 19 s scene-create watchdog).
            let keptAbsentUUIDs = Set(keptAbsent.map(\.uuid))
            let preservedVoice = existing.filter { e in
                !e.isCustom
                && !refreshedModelIds.contains(e.baseModel.id)
                && templateVoiceIds.contains(e.baseModel.id)
                && !keptAbsentUUIDs.contains(e.uuid)
            }
            if !preservedVoice.isEmpty {
                config.modelEntries.append(contentsOf: preservedVoice)
                logger.info("[ModelList] replaceEntries caller=\(caller) instance=\(instanceLabel)(\(instanceId.prefix(8))) preserved \(preservedVoice.count) voice-template seed entries: [\(preservedVoice.map { $0.baseModel.id }.prefix(10).joined(separator: ","))]")
            }
        }

        let survivingEntryIds = Set(config.modelEntries.map(\.id))
        let prunedEntryIds = existingEntryIds.subtracting(survivingEntryIds)
        let suspiciousShrink = existing.count >= 4 && models.count * 2 < existing.count
        if !prunedEntryIds.isEmpty {
            if suspiciousShrink {
                logger.warning("[ModelList] replaceEntries caller=\(caller) instance=\(instanceLabel)(\(instanceId.prefix(8))) SUSPICIOUS SHRINK before=\(existing.count) after=\(models.count) — stale entries removed from modelEntries but agent-loop references PRESERVED as stale (user will see them as unavailable)")
            } else {
                clearSelections(for: prunedEntryIds)
                config.agentLoopModelEntryIds.removeAll { prunedEntryIds.contains($0) }
            }
        }

        save()
        // `removed` is what really left the list now; a model the provider
        // merely stopped listing stays for the grace window and is `unlisted`.
        return ModelListDiff(total: models.count, added: added.count,
                             removed: expiredAbsent.count, unlisted: keptAbsent.count)
    }
}
