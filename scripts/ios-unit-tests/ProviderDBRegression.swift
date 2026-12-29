// Run with bash scripts/ios-unit-tests/ProviderDBOAuthRefreshTests.sh.
// These fixtures replace only the app model and logger dependencies.
import Foundation
#if canImport(SQLite3)
import SQLite3
#endif

struct AppLogger {
    let category: String
    func info(_ message: String) {}
    func warning(_ message: String) {}
    func error(_ message: String) { print(message) }
}

enum ProviderType: String, Codable { case custom, unsupported }
enum ProviderCredential: String, Codable { case apiKey }
enum ImageEndpointMode: String, Codable { case auto }
struct ProviderInstance: Codable {
    var id: String, label: String, providerType: ProviderType, credentialType: ProviderCredential
    var isEnabled: Bool, createdAt: Date, customBaseURL: String?, appendV1Suffix: Bool
    var imageEndpointMode: ImageEndpointMode, imageEndpointResolved: ImageEndpointMode?
    var customUserAgent: String?, azureMode: Bool, unknownProviderTypeRaw: String?
}
struct LLMModel: Codable { let name: String }
struct ModelOverrides: Codable {
    var label: String?
    var isEmpty: Bool { label == nil }
}
struct ModelEntry: Codable {
    var uuid: String, providerInstanceId: String, model: LLMModel, overrides: ModelOverrides
    var isCustom: Bool, isHidden: Bool, userModifiedAt: Date?
    var baseModel: LLMModel { model }
}
struct SessionModelBinding: Codable {}
struct SessionInferenceConfig: Codable {}
struct ProviderConfig: Codable {
    var instances: [ProviderInstance], modelEntries: [ModelEntry]
    var defaultPrimaryEntryId: String?, defaultSubEntryId: String?
    var sessionBindings: [String: SessionModelBinding] = [:], agentLoopModelEntryIds: [String] = []
    var visionEntryId: String?, sessionInferenceConfigs: [String: SessionInferenceConfig] = [:]
}

extension ProviderConfigDB {
    private func scalar(_ sql: String) -> Int64 {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        precondition(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
        precondition(sqlite3_step(stmt) == SQLITE_ROW)
        return sqlite3_column_int64(stmt, 0)
    }

    func exerciseUpdates() {
        precondition(scalar("PRAGMA foreign_keys") == 1)
        let empty = dumpProviderConfig()!
        precondition(empty.defaultPrimaryEntryId == nil && empty.defaultSubEntryId == nil && empty.visionEntryId == nil)
        precondition(empty.sessionBindings.isEmpty && empty.sessionInferenceConfigs.isEmpty && empty.agentLoopModelEntryIds.isEmpty)
        let provider = ProviderInstance(id: "p", label: "before", providerType: .custom,
            credentialType: .apiKey, isEnabled: true, createdAt: Date(timeIntervalSince1970: 100),
            customBaseURL: nil, appendV1Suffix: true, imageEndpointMode: .auto, imageEndpointResolved: nil,
            customUserAgent: nil, azureMode: false, unknownProviderTypeRaw: nil)
        let model = ModelEntry(uuid: "p/custom", providerInstanceId: "p", model: LLMModel(name: "private"),
            overrides: ModelOverrides(label: "mine"), isCustom: true, isHidden: true,
            userModifiedAt: Date(timeIntervalSince1970: 200))
        var config = ProviderConfig(instances: [provider], modelEntries: [model], defaultPrimaryEntryId: model.uuid)
        precondition(bulkReplace(from: config))
        let original = loadAllEntryRows()! as NSArray
        precondition(original.count == 1 && dumpProviderConfig()?.modelEntries.first?.isCustom == true)
        let rowID = scalar("SELECT rowid FROM provider_instances")
        func checkModel() {
            precondition(scalar("PRAGMA foreign_keys") == 1)
            precondition(scalar("SELECT rowid FROM provider_instances") == rowID)
            precondition(loadAllEntryRows()! as NSArray == original)
        }

        config.instances[0].label = "renamed"
        precondition(bulkReplace(from: config))
        precondition(instanceRow(id: "p")?["label"] as? String == "renamed")
        checkModel()

        func sync(_ label: String, _ timestamp: Double) -> Bool {
            upsertInstanceFromInbound(id: "p", label: label, providerType: "custom", credentialType: "apiKey",
                customBaseURL: nil, appendV1Suffix: true, imageEndpointMode: "auto", imageEndpointResolved: nil,
                isEnabled: true, sortOrder: 0, secretBlob: nil, secretKind: nil, secretUpdatedAt: nil,
                createdAt: 100, updatedAt: timestamp, extrasJson: nil, customUserAgent: nil)
        }
        let timestamp = (instanceRow(id: "p")!["updated_at"] as! Double) + 10
        precondition(sync("renamed", timestamp))
        precondition(instanceRow(id: "p")?["updated_at"] as? Double == timestamp)
        checkModel()
        precondition(sync("synced", timestamp + 1) && !sync("stale", timestamp))
        precondition(instanceRow(id: "p")?["label"] as? String == "synced")
        checkModel()

        // A failed parent write must neither report a successful merge nor
        // commit the earlier local-state DELETEs in a bulk transaction.
        precondition(Self.exec(db: db!, """
            CREATE TRIGGER reject BEFORE UPDATE ON provider_instances
            BEGIN SELECT RAISE(ABORT, 'injected update failure'); END;
            """) == SQLITE_OK)
        precondition(!sync("rejected", timestamp + 2))
        config.defaultPrimaryEntryId = nil
        precondition(!bulkReplace(from: config))
        precondition(sqlite3_get_autocommit(db) == 1 && localKV("defaultPrimaryEntryId") == model.uuid)
        checkModel()
        precondition(Self.exec(db: db!, "DROP TRIGGER reject") == SQLITE_OK)
    }

    func exerciseSnapshotFailures() {
        let handle = db!
        precondition(Self.exec(db: handle, """
            UPDATE provider_instances SET secret_blob = 'private', secret_kind = 'oauth-token',
                secret_updated_at = 456, extras_json = '{"provider":1}';
            UPDATE provider_model_entries SET extras_json = '{"entry":2}';
            """) == SQLITE_OK)
        let original = loadAllInstanceRows()! as NSArray
        let entries = loadAllEntryRows()! as NSArray
        var change = dumpProviderConfig()!
        change.instances[0].label = "must not commit"
        change.modelEntries[0].isHidden.toggle()
        change.defaultPrimaryEntryId = nil
        func unchanged() {
            precondition(sqlite3_get_autocommit(handle) == 1)
            precondition(loadAllInstanceRows()! as NSArray == original)
            precondition(loadAllEntryRows()! as NSArray == entries)
            precondition(localKV("defaultPrimaryEntryId") == "p/custom")
        }

        // Deny SELECT of a preserved column without denying its INSERT/UPDATE.
        for table in ["provider_instances", "provider_model_entries"] {
            table.withCString { name in
                precondition(sqlite3_set_authorizer(handle, { target, action, table, column, _, _ in
                    if action == SQLITE_READ, let target, let table, let column,
                       strcmp(target.assumingMemoryBound(to: CChar.self), table) == 0,
                       String(cString: column) == "extras_json" { return SQLITE_DENY }
                    return SQLITE_OK
                }, UnsafeMutableRawPointer(mutating: name)) == SQLITE_OK)
                defer { sqlite3_set_authorizer(handle, nil, nil) }
                precondition(dumpProviderConfig() == nil)
                precondition(!bulkReplace(from: change))
            }
            unchanged()
        }

        // Abort on the next SQLite VM instruction after a row was produced.
        // The partial result must be discarded, even though prepare succeeded.
        var interrupt = true
        withUnsafeMutablePointer(to: &interrupt) { flag in
            precondition(sqlite3_trace_v2(handle, UInt32(SQLITE_TRACE_ROW), { _, context, raw, _ in
                let stmt = OpaquePointer(raw)
                if let sql = sqlite3_sql(stmt), String(cString: sql).contains("FROM provider_model_entries") {
                    sqlite3_progress_handler(sqlite3_db_handle(stmt), 1, { context in
                        let flag = context!.assumingMemoryBound(to: Bool.self)
                        guard flag.pointee else { return 0 }
                        flag.pointee = false // allow the subsequent ROLLBACK
                        return 1
                    }, context)
                }
                return 0
            }, flag) == SQLITE_OK)
            defer {
                sqlite3_progress_handler(handle, 0, nil, nil)
                sqlite3_trace_v2(handle, 0, nil, nil)
            }
            precondition(loadAllEntryRows() == nil && !flag.pointee)
            sqlite3_progress_handler(handle, 0, nil, nil)
            flag.pointee = true
            precondition(!bulkReplace(from: change) && !flag.pointee)
        }
        unchanged()

        // SQLITE_TOOBIG on optional columns would otherwise silently bind NULL.
        let limit = sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, 1024)
        let oversized = String(repeating: "x", count: 2048)
        change.instances[0].customUserAgent = oversized
        precondition(!bulkReplace(from: change))
        unchanged()
        change.instances[0].customUserAgent = nil
        change.modelEntries[0].overrides.label = oversized
        precondition(!bulkReplace(from: change))
        unchanged()
        precondition(!upsertEntryFromInbound(id: "p/custom", providerInstanceId: "p",
            baseModelJson: "{}", overridesJson: nil, isCustom: true, isHidden: false,
            userModifiedAt: nil, sortOrder: 0, updatedAt: Date().timeIntervalSince1970 + 100,
            extrasJson: oversized))
        sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, limit)
        unchanged()
        print("PASS ProviderDB: denied reads, interrupted scan, optional binding failures and preserved metadata")
    }

    func exerciseLocalSnapshotFailures() {
        let handle = db!
        var config = dumpProviderConfig()!
        config.defaultSubEntryId = "sub"
        config.visionEntryId = "vision"
        config.sessionBindings["s"] = SessionModelBinding()
        config.sessionInferenceConfigs["s"] = SessionInferenceConfig()
        config.agentLoopModelEntryIds = ["p/custom"]
        precondition(bulkReplace(from: config))

        for table in ["provider_local_kv", "provider_session_bindings",
                      "provider_session_inference_configs", "provider_agent_loop_ids"] {
            table.withCString { name in
                let target = UnsafeMutableRawPointer(mutating: name)
                precondition(sqlite3_set_authorizer(handle, { target, action, table, _, _, _ in
                    if action == SQLITE_READ, let target, let table,
                       strcmp(target.assumingMemoryBound(to: CChar.self), table) == 0 { return SQLITE_DENY }
                    return SQLITE_OK
                }, target) == SQLITE_OK)
                precondition(dumpProviderConfig() == nil, "accepted denied read of \(table)")
                precondition(sqlite3_set_authorizer(handle, nil, nil) == SQLITE_OK)

                // Interrupt only after the target SELECT has yielded a row.
                precondition(sqlite3_trace_v2(handle, UInt32(SQLITE_TRACE_ROW), { _, target, raw, _ in
                    let stmt = OpaquePointer(raw)
                    if let target, let sql = sqlite3_sql(stmt),
                       strstr(sql, target.assumingMemoryBound(to: CChar.self)) != nil {
                        sqlite3_progress_handler(sqlite3_db_handle(stmt), 1, { _ in 1 }, nil)
                    }
                    return 0
                }, target) == SQLITE_OK)
                defer {
                    sqlite3_progress_handler(handle, 0, nil, nil)
                    sqlite3_trace_v2(handle, 0, nil, nil)
                }
                precondition(dumpProviderConfig() == nil, "accepted interrupted scan of \(table)")
            }
            let restored = dumpProviderConfig()!
            precondition(restored.defaultPrimaryEntryId == "p/custom" && restored.defaultSubEntryId == "sub")
            precondition(restored.visionEntryId == "vision" && restored.agentLoopModelEntryIds == ["p/custom"])
            precondition(restored.sessionBindings["s"] != nil && restored.sessionInferenceConfigs["s"] != nil)
        }
        print("PASS ProviderDB: empty local tables, denied reads and interrupted scans of all four local tables")
    }

    func checkCascade() {
        precondition(counts().entries == 0 && counts().instances == 0)
        precondition(!upsertEntryFromInbound(id: "orphan", providerInstanceId: "p", baseModelJson: "{}",
            overridesJson: nil, isCustom: true, isHidden: false, userModifiedAt: nil,
            sortOrder: 0, updatedAt: 500, extrasJson: nil))
    }
}

@main
@MainActor
enum ProviderDBRegression {
    // Sync deletes do not delete Keychain data. Holding the bytes constant
    // isolates the effect of the committed deletion on the generation.
    static func context() -> OAuthRefreshContext<String> {
        OAuthRefreshContext.load(instanceId: "p", read: { _ in Data(#""account""#.utf8) },
                                 write: { _, _ in preconditionFailure("stale write") })!
    }

    static func checkInvalidated(_ old: OAuthRefreshContext<String>) throws {
        do {
            _ = try old.validatedToken()
            preconditionFailure("deleted instance still has a live refresh context")
        } catch is CancellationError {}
    }

    static func main() async throws {
        let url = URL(string: "file::memory:")!
        precondition(url.path == ":memory:")
        let store = try ProviderConfigDB(url: url)
        let initial = context()
        await store.exerciseUpdates()
        await store.exerciseSnapshotFailures()
        await store.exerciseLocalSnapshotFailures()
        let snapshot = await store.dumpProviderConfig()!
        // A missing parent fails the entry insert after the parent DELETE.
        // The rollback must preserve both the model and the login generation.
        var invalid = snapshot
        invalid.instances = []
        invalid.modelEntries[0].providerInstanceId = "missing"
        let writer = ProviderSnapshotWriter()
        writer.lastSavedSnapshot = snapshot
        writer.enqueue(invalid, db: store, preserveLocalOnlyStateIfEmpty: true) { _ in
            preconditionFailure("failed merge scheduled pruning or dirty records")
        }
        let failed = await writer.pending!.value
        precondition(!failed && writer.lastSavedSnapshot?.instances.first?.label == "synced")
        let counts = await store.counts()
        precondition(counts.instances == 1 && counts.entries == 1)
        _ = try initial.validatedToken()
        var retry = snapshot
        retry.instances[0].label = "retry"
        var baselines: [String] = []
        writer.enqueue(retry, db: store) { prior in baselines.append(prior!.instances[0].label) }
        writer.enqueue(invalid, db: store) { _ in preconditionFailure("failed save emitted dirty records") }
        writer.enqueue(snapshot, db: store) { prior in baselines.append(prior!.instances[0].label) }
        let succeeded = await writer.pending!.value
        precondition(succeeded && baselines == ["synced", "retry"])
        print("PASS ProviderDB: failed commits skip effects and preserve ordered diff baselines")
        await store.deleteInstanceRow(id: "p")
        try checkInvalidated(initial)
        await store.checkCascade()
        let restored = await store.bulkReplace(from: snapshot)
        precondition(restored)
        let next = context()
        let removed = await store.bulkReplace(from: ProviderConfig(instances: [], modelEntries: []))
        precondition(removed)
        try checkInvalidated(next)
        await store.checkCascade()
        print("PASS ProviderDB: rename, timestamp, inbound LWW, rollback, cascade and foreign keys")
        print("PASS ProviderDB: refresh invalidation on direct and bulk deletion only after commit")
    }
}
