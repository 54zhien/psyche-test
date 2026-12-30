// swift SyncFileSafetyTests.swift [Swift compiler flags for SQLite3 on Linux]
// Compile the production tracker, queue checks, V1 cases, V2 hydrators and
// inbound batch handling with a temporary file tree and in-memory SQLite.
import Foundation

let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
func source(_ file: String) throws -> String {
    try String(contentsOf: ios.appendingPathComponent("Agent/\(file).swift"), encoding: .utf8)
}
func section(_ text: String, _ start: String, _ end: String) -> Substring {
    let from = text.range(of: start)!.lowerBound
    let to = text.range(of: end, range: from..<text.endIndex)!.lowerBound
    return text[from..<to]
}
let backup = try source("Backup/BackupFileTreeExporter")
let dirty = try source("Chat/ChatStore+SyncDirty")
let hydrators = try source("Sync/V2/ChatStoreSyncHydrators")
let core = try source("Sync/V2/SyncCore")
let tracker = try source("Sync/V2/SessionFileChangeTracker")
let v1In = try source("Sync/CloudSyncEngine+RemoteRecords")
let v1Out = try source("Sync/CloudSyncEngine+RecordMapping")
let script = #"""
import Foundation
import SQLite3
\#(try source("Sync/V2/PortableRecord"))
\#(try source("Sync/V2/Syncable"))
\#(try source("Sync/V2/SyncableTypeRegistry"))
\#(section(try source("Sync/V2/SyncedTypes"), "struct SyncedSessionFile:", "// MARK: - SyncedSkill"))
enum BackupCategory { case chats, bots }
enum UploadPolicy {
    static let maxFileSizeBytes = 1024
    static func allowsRecordType(_ type: String) -> Bool { true }
}
struct Log {
    init(category: String = "") {}
    func verbose(_ message: String) {}
    func info(_ message: String) {}
    func warning(_ message: String) {}
    func debug(_ message: String) {}
    func error(_ message: String) {}
}
let logger = Log(), iCloudLogger = Log()
typealias AppLogger = Log
\#(section(backup, "enum BrowserArtifactPolicy", "/// Walks a directory"))
\#(section(hydrators, "enum SessionFileSync", "/// Connects sync records"))
\#(section(tracker, "actor SessionFileChangeTracker", "// MARK: - ISHKernel installation"))
struct TestDefaults {
    static let standard = TestDefaults()
    func bool(forKey key: String) -> Bool { true }
    func string(forKey key: String) -> String? { nil }
}
enum SyncV2Bootstrap { static let isEnabled = true }
struct MockSender {
    static let shared = MockSender()
    func scheduleSend() { fatalError("unexpected send") }
}
typealias SyncCore = MockSender
typealias CloudSyncEngine = MockSender
typealias ChatStore = MockSyncChatStore
actor MockSyncChatStore {
    static let instance = MockSyncChatStore()
    static let shared = instance
    let psycheBaseURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var pendingSyncSessionIds = Set<String>()
    var db: OpaquePointer?
    let syncZoneName = "test", syncSendDeferred = true
    var dirtyStatements: [String: OpaquePointer] = [:]
    var reuploadBatch: ReuploadBatch?
    func recordDeletedRecordTombstone(type: String, id: String) {}
    var marked: [String] {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "SELECT record_type || ':' || record_id FROM sync_dirty_records ORDER BY rowid"
        precondition(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
        var rows: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW { rows.append(String(cString: sqlite3_column_text(stmt, 0))) }
        return rows
    }
    func isResurrectionOfDeleted(_ id: String, remoteUpdatedAt: Date) -> Bool { false }
    func isRecentlyDeletedRecord(type: String, id: String, remoteUpdatedAt: Date) -> Bool { false }
    func noteMissingMessageBody(_ id: SyncRecordID) { fatalError("unexpected message") }
    func clearTransferIssue(_ id: SyncRecordID, direction: String) { fatalError("unexpected message") }
    func exec(_ sql: String) { precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK) }
    func prepare() {
        precondition(sqlite3_open(":memory:", &db) == SQLITE_OK)
        exec("""
            CREATE TABLE sessions(id TEXT, source TEXT);
            INSERT INTO sessions VALUES ('sid', 'local');
            CREATE TABLE sync_dirty_records(record_type TEXT, record_id TEXT, operation TEXT,
                zone_name TEXT, priority INTEGER, created_at REAL, PRIMARY KEY (record_type, record_id));
            CREATE TABLE sync_transfer_issues(record_type TEXT, record_id TEXT, direction TEXT, operation TEXT);
            """)
    }
    func deferScan(_ pending: Bool) { pendingSyncSessionIds = pending ? ["sid"] : [] }
    func close() {
        for stmt in dirtyStatements.values { sqlite3_finalize(stmt) }
        dirtyStatements.removeAll()
        precondition(sqlite3_close(db) == SQLITE_OK)
    }
    nonisolated static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    \#(section(dirty, "enum OrdinaryUploadScope", "/// Force-mark everything locally").replacingOccurrences(of: "UserDefaults.", with: "TestDefaults."))
    \#(dirty[dirty.range(of: "// MARK: - Session file conflicts")!.lowerBound...])

struct CKAsset { let fileURL: URL? }
final class MockRecord {
    var modificationDate: Date? = .distantFuture
    var fields = [String: Any]()
    subscript(key: String) -> Any? {
        get { fields[key] }
        set { fields[key] = newValue }
    }
}
enum Legacy {
    static let maxSyncFileSize = 1024
    static func mimeType(for ext: String) -> String { "text/plain" }
    static func build(id: String) -> MockRecord? {
        let record = MockRecord()
        switch "SessionFile" {
        \#(section(v1Out, "case \"SessionFile\":", "case \"Skill\":"))
        default: fatalError()
        }
        return record
    }
    static func merge(_ record: MockRecord) async {
        switch "SessionFile" {
        \#(section(v1In, "case \"SessionFile\":", "case \"Skill\":"))
        default: fatalError()
        }
    }
}

\#(try source("Sync/V2/SyncCoreHydrators"))
enum PsycheMessagePayload {
    static func expanded(_ record: PortableRecord) async throws -> PortableRecord { record }
}
extension Notification.Name {
    static let cloudSyncDidFetchChanges = Notification.Name("test")
}
typealias ChatStoreSyncHydrators = Tests
@MainActor final class Inbound {
    var inboundTail: Task<Void, Never>?
    var failedFileFetches = Set<String>(), loggedUnknownFieldKeys = Set<String>()
    var lastFetchAt: Date?, totalReceived = 0, recentlyPushedIds = [String: Date]()
    let echoTTL: TimeInterval = 30
    static let scrollPauseBudget: TimeInterval = 0
    static func waitWhileChatScrolls(budget: TimeInterval) async -> TimeInterval { 0 }
    \#(section(core, "private static let applyRank:", "// MARK: - Diagnostics"))
    func flush() async { await drainSessionFileChangesIntoDirty() }
    \#(section(core, "private func drainSessionFileChangesIntoDirty()", "\n}"))
}

@MainActor final class ProviderConfigStore {
    static let shared = ProviderConfigStore()
    var db: Snapshot?
    struct Snapshot {
        let rows: [[String: Any]]?
        func loadAllInstanceRows() async -> [[String: Any]]? { rows }
        func loadAllEntryRows() async -> [[String: Any]]? { rows }
    }
}

@MainActor enum Tests {
    \#(section(hydrators, "// MARK: - SessionFile", "// MARK: - Skill"))
    \#(section(hydrators, "private enum SessionFileMimeMap", "// MARK: - Soul"))
    \#(section(hydrators, "// MARK: - Field accessors", "// MARK: - V3 Provider"))
    \#(section(hydrators, "static func providerRowConfirmedMissing(", "/// Build a SyncedProviderInstanceV3"))

    static func run() async throws {
        let store = MockSyncChatStore.instance, fm = FileManager.default
        await store.prepare()
        let root = store.psycheBaseURL
        defer { try? fm.removeItem(at: root) }
        func url(_ path: String) -> URL { root.appendingPathComponent("sid/" + path) }
        let local = Data("local edit".utf8), remote = Data("remote bytes".utf8)
        func write(_ path: String) throws {
            try fm.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try local.write(to: url(path))
        }
        func verify(_ path: String, _ expected: Data) throws {
            let actual = try Data(contentsOf: url(path))
            precondition(actual == expected, path)
        }
        SyncableTypeRegistry.shared.register(SyncedSessionFile.self)
        let cookie = "offloads/env_cookies_example_org_123.sh"
        let blocked = [cookie, "workspace/ENV_COOKIES_Test.SH", "browser/BrowserCookieBackup/state",
                       "offloads/BROWSERcookieBACKUP.json", "workspace/BrowserCookieBackup.JSON",
                       "offloads/.psyche-sync-tmp-stale"]
        let allowed = ["offloads/env_cookies_report.txt", "browser/image.png", "attachments/a:b.md",
                       "workspace/browser/file", "workspace/BrowserCookieBackup.json.txt"]
        for path in blocked + allowed { try write(path) }
        let count = await store.scanAndMarkSessionFiles(sessionId: "sid")
        let scanned = await store.marked
        precondition(count == allowed.count && Set(scanned) == Set(allowed.map { "SessionFileV2:sid:" + $0 }))
        for path in ["browser", "browser/profile", "bots/123/BROWSER/profile"] {
            precondition(BrowserArtifactPolicy.isPrivate(relativePath: path, category: .bots), path)
        }
        for category in [BackupCategory.bots, .chats] {
            precondition(!BrowserArtifactPolicy.isPrivate(relativePath: "workspace/browser/file", category: category))
        }
        precondition(!BrowserArtifactPolicy.isPrivate(relativePath: "browser/profile", category: .chats))
        for path in blocked + allowed {
            let id = "sid:" + path
            for type in ["SessionFile", "SessionFileV2"] {
                let scope = await store.ordinaryUploadScope(recordType: type, recordId: id)
                precondition(scope == (blocked.contains(path) ? .missing : .ordinary), id)
            }
            let record = await buildSessionFile(id: id)
            let legacy = Legacy.build(id: id)
            precondition((legacy == nil) == blocked.contains(path), id)
            if blocked.contains(path) { precondition(record == nil, id) }
            else { precondition(record?.assets["asset"]?.fileURL.path == url(path).path, id) }
        }
        try fm.createSymbolicLink(at: url("workspace/alias"), withDestinationURL: url(cookie))
        let alias = await buildSessionFile(id: "sid:workspace/alias")
        precondition(alias == nil && Legacy.build(id: "sid:workspace/alias") == nil)
        print("PASS scan, V1/V2 queued upload gates, asset builder and ordinary files")

        let source = root.appendingPathComponent("asset")
        func inbound(_ path: String, size: Int, updated: Date = .distantFuture) -> PortableRecord {
            let asset = PortableAsset(key: "asset", fileURL: source, size: size, mimeType: nil)
            return PortableRecord(
                id: SyncRecordID(type: "SessionFileV2", id: "sid:" + path),
                fields: ["sessionId": .string("sid"), "relativePath": .string(path)],
                assets: ["asset": asset], updatedAt: updated)
        }
        func merge(_ path: String, size: Int, updated: Date = .distantFuture,
                   expect: SessionFileSync.ApplyResult = .applied) async {
            let result = await mergeSessionFile(record: inbound(path, size: size, updated: updated))
            precondition(result == expect, "Unexpected merge outcome \(result) for \(path)")
        }
        func legacyMerge(_ path: String, size: Int) async {
            let record = MockRecord()
            record["sessionId"] = "sid"
            record["relativePath"] = path
            record["fileSize"] = size
            record["asset"] = CKAsset(fileURL: source)
            await Legacy.merge(record)
        }
        let file = "workspace/document"
        try write(file)
        await merge(file, size: remote.count, expect: .failed) // missing source
        await legacyMerge(file, size: remote.count)
        try verify(file, local)
        try remote.write(to: source)
        await merge(file, size: remote.count + 1, expect: .failed) // fails after staging
        await legacyMerge(file, size: remote.count + 1)
        try verify(file, local)
        for path in blocked {
            await merge(path, size: remote.count, expect: .skipped)
            await legacyMerge(path, size: remote.count)
            await applySessionFileDeletion(id: "sid:" + path)
            try verify(path, local)
        }
        await legacyMerge("workspace/legacy", size: remote.count)
        try verify("workspace/legacy", remote)
        try write("workspace/legacy")
        await legacyMerge("workspace/legacy", size: remote.count)
        try verify("workspace/legacy", remote)
        let core = Inbound()
        var commits = 0
        func poll(_ record: PortableRecord, last: Bool) {
            let commit: (() -> Void)? = last ? { commits += 1 } : nil
            core.processInbound(SyncInboundBatch(records: [record], deletes: [], sourceDeviceId: nil,
                                                 onApplied: commit), from: "test")
        }
        poll(inbound(file, size: remote.count + 1), last: false)
        poll(inbound("workspace/slice", size: remote.count), last: true)
        await core.inboundTail?.value
        precondition(commits == 0)
        try verify(file, local)
        poll(inbound(file, size: remote.count), last: true)
        await core.inboundTail?.value
        precondition(commits == 1)
        try verify(file, remote)
        print("PASS V1 atomic install and V2 failure propagation across poll slices and retry")
        await merge(file, size: remote.count)
        await merge("workspace/new", size: remote.count)
        try verify(file, remote)
        try verify("workspace/new", remote)
        let contents = try fm.contentsOfDirectory(atPath: url("workspace").path)
        precondition(!contents.contains { $0.hasPrefix(".psyche-sync-tmp-") })
        print("PASS failed copy, rejected staging, atomic overwrite, first install and inbound cookie refusal")

        await store.exec("""
            INSERT INTO sync_dirty_records(record_type, record_id, operation) VALUES ('SessionFile','sid:workspace/v1','upsert'),
                ('SessionFileV2','sid:WORKSPACE/CAFE\u{301}.TXT','upsert'),
                ('SessionFileV2','other:workspace/document','upsert'),
                ('SessionFileV2','sid:workspace/v2','upsert'), ('SessionFileV2','sid:workspace/new','delete');
            INSERT INTO sync_transfer_issues VALUES ('SessionFileV2','sid:workspace/failed','upload','upsert');
            """)
        for path in [file, "workspace/new"] {
            await applySessionFileDeletion(id: "sid:" + path)
            precondition(!fm.fileExists(atPath: url(path).path))
        }
        for name in ["v1", "v2", "café.txt", "failed", "deferred"] {
            let path = "workspace/" + name
            try write(path)
            if name == "deferred" { await store.deferScan(true) }
            let localDate = try fm.attributesOfItem(atPath: url(path).path)[.modificationDate] as! Date
            await merge(path, size: remote.count, updated: localDate.addingTimeInterval(-2), expect: .skipped)
            await legacyMerge(path, size: remote.count)
            try verify(path, local)
            await applySessionFileDeletion(id: "sid:" + path)
            try verify(path, local)
            let marked = await store.marked
            let original = name == "café.txt" ? "WORKSPACE/CAFE\u{301}.TXT" : path
            precondition(marked.last == "SessionFileV2:sid:" + original)
        }
        await store.deferScan(false)
        let tracker = SessionFileChangeTracker.shared
        let shell = "workspace/résumé"
        try write(shell)
        await tracker.recordBatch([("sid", "/var/psyche/Workspace/RE\u{301}SUME\u{301}", 0, 0)], psycheBaseURL: root)
        for phase in ["pending", "flushing"] {
            if phase == "flushing" {
                let drained = await tracker.drainAllWithMtimeFilter(psycheBaseURL: root)
                precondition(drained["sid"]?.count == 1)
            }
            await merge(shell, size: remote.count, expect: .skipped)
            await legacyMerge(shell, size: remote.count)
            await applySessionFileDeletion(id: "sid:" + shell)
            try verify(shell, local)
        }
        await tracker.recordBatch([("sid", "/var/psyche/workspace/next", 0, 0)], psycheBaseURL: root)
        await tracker.finishFlush(persisted: ["sid": ["Workspace/RE\u{301}SUME\u{301}"]])
        let next = await tracker.pendingOperation(sessionId: "sid", relativePath: "workspace/next")
        precondition(next == .upsert)
        await merge(shell, size: remote.count)
        try verify(shell, remote)
        print("PASS two-second dirty overwrite, Unicode/case aliases, tracker before and during flush")

        // Fail sqlite3_step for one V2 row in a mixed batch. The successful
        // sibling must leave the tracker while the failed edit stays protected.
        let retry = "workspace/retry"
        try write(retry)
        try write("workspace/ok")
        await store.exec("""
            CREATE TRIGGER reject_dirty BEFORE INSERT ON sync_dirty_records
            WHEN NEW.record_type = 'SessionFileV2' AND NEW.record_id = 'sid:workspace/retry'
            BEGIN SELECT RAISE(ABORT, 'forced dirty write failure'); END;
            """)
        await tracker.recordBatch([("sid", "/var/psyche/workspace/retry", 0, 0),
                                   ("sid", "/var/psyche/workspace/ok", 0, 0)], psycheBaseURL: root)
        await core.flush()
        let afterFailure = await store.marked
        precondition(afterFailure.contains("SessionFileV2:sid:workspace/ok"))
        precondition(!afterFailure.contains("SessionFileV2:sid:" + retry))
        let pendingRetry = await tracker.pendingOperation(sessionId: "sid", relativePath: retry)
        let pendingOK = await tracker.pendingOperation(sessionId: "sid", relativePath: "workspace/ok")
        precondition(pendingRetry == .upsert && pendingOK == nil)
        await merge(retry, size: remote.count, expect: .skipped)
        await applySessionFileDeletion(id: "sid:" + retry)
        try verify(retry, local)
        await store.exec("DROP TRIGGER reject_dirty")
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 10)], ofItemAtPath: url(retry).path)
        await core.flush()
        let afterRetry = await store.marked
        let pendingAfterRetry = await tracker.pendingOperation(sessionId: "sid", relativePath: retry)
        precondition(afterRetry.contains("SessionFileV2:sid:" + retry) && pendingAfterRetry == nil)
        await merge(retry, size: remote.count, expect: .skipped)
        try verify(retry, local)

        await tracker.recordBatch([("sid", "/var/psyche/workspace/race", 0, 0)], psycheBaseURL: root)
        _ = await tracker.drainAllWithMtimeFilter(psycheBaseURL: root)
        await tracker.recordBatch([("sid", "/var/psyche/workspace/race", 1, 0)], psycheBaseURL: root)
        await tracker.finishFlush(persisted: [:])
        let latest = await tracker.pendingOperation(sessionId: "sid", relativePath: "workspace/race")
        precondition(latest == .delete)
        print("PASS failed SQLite handoff retains protection, retries selectively and preserves newer events")

        for type in ["ProviderInstanceV3", "ProviderModelEntryV3"] {
            let id = SyncRecordID(type: type, id: "target")
            for (rows, expected) in [(nil, false), ([["id": "target"]], false), ([], true)] as [([[String: Any]]?, Bool)] {
                ProviderConfigStore.shared.db = .init(rows: rows)
                let missing = await providerRowConfirmedMissing(id)
                precondition(missing == expected)
            }
        }
        print("PASS provider dirty cleanup requires a completed read confirming absence")
        await store.exec("DROP TABLE sync_transfer_issues")
        try write("workspace/unknown")
        await merge("workspace/unknown", size: remote.count, expect: .failed)
        await applySessionFileDeletion(id: "sid:workspace/unknown")
        try verify("workspace/unknown", local)
        await store.close()
        print("PASS clean and delete-only removal, pending V1/V2, parked, deferred and unavailable queue protection")
    }
}
try await Tests.run()
"""#

// Foundation.Process is available only on the test host.
#if os(macOS) || os(Linux)
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
process.arguments = ["swift"] + CommandLine.arguments.dropFirst() + ["-"]
let pipe = Pipe()
process.standardInput = pipe
try process.run()
pipe.fileHandleForWriting.write(Data(script.utf8))
pipe.fileHandleForWriting.closeFile()
process.waitUntilExit()
exit(process.terminationStatus)
#endif
