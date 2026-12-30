"""Offline Swift probes for streaming speech, image encoding and dirty staging.

Run python3 -B -m unittest scripts/tests/test_ios_background_performance.py.
Linux needs Swift, SQLite headers/runtime and OpenSSL 3. macOS uses CryptoKit.
Timings are informational. The tests assert results and operation counts.
"""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


IOS = Path(__file__).resolve().parents[2] / "src/ios"
CHAT = IOS / "Agent/Chat"


def section(text, start, end):
    i = text.index(start)
    return text[i:text.index(end, i)]


def host_flags(tmp):
    if sys.platform == "darwin":
        return ["-lsqlite3"]
    sdk = Path.home() / ".config/xtool/components/xcode/Xcode.app/Contents/Developer"
    headers = (Path("/usr/include/sqlite3.h"),
               sdk / "Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/usr/include/sqlite3.h")
    header = next((p for p in headers if p.exists()), None)
    if not header:
        raise RuntimeError("Install SQLite development headers or the xtool SDK")
    (tmp / "module.modulemap").write_text(
        f'module SQLite3 [system] {{ header "{header}" export * }}\n')
    return ["-I", str(tmp), "-Xlinker", "-l:libsqlite3.so.0", "-Xlinker", "-l:libcrypto.so.3"]


COMMON = r'''
import Foundation
import SQLite3
#if canImport(CryptoKit)
import CryptoKit
#else
// Same SHA-256 content key on Linux, which has no Apple CryptoKit.
@_silgen_name("SHA256")
func digest(_ bytes: UnsafeRawPointer?, _ size: Int, _ result: UnsafeMutablePointer<UInt8>) -> UnsafeMutablePointer<UInt8>?
enum SHA256 {
    static func hash(data: Data) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: 32)
        _ = data.withUnsafeBytes { digest($0.baseAddress, $0.count, &result) }
        return result
    }
}
#endif

func medianMS(_ body: () -> Void) -> Double {
    (0..<3).map { _ -> Double in
        let t = DispatchTime.now().uptimeNanoseconds
        body()
        return Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
    }.sorted()[1]
}
func compare(_ label: String, _ before: Double, _ after: Double) {
    print(String(format: "%@  %.2f -> %.2f ms  %.2fx", label, before, after, before / after))
}
'''

SPEECH = r'''
struct AIChatViewModel {
    static var visits = 0
    // PRODUCTION_SPEECH

    // Reference scanner from before the incremental cursor, including the
    // old commit rule for boundaries that only yielded filtered units.
    static func legacy(_ text: String, _ offset: inout Int, final: Bool) -> [String] {
        let tail = Array(text.dropFirst(offset))
        var start = 0, i = 0, pause = -1
        var segments = [String]()
        func fence(_ p: Int) -> Bool {
            p + 2 < tail.count && tail[p] == "`" && tail[p+1] == "`" && tail[p+2] == "`"
        }
        func emit(_ end: Int) {
            appendUnit(String(tail[start..<end])[...], into: &segments)
            start = end
            pause = -1
        }
        while i < tail.count {
            if fence(i) {
                var j = i + 3
                while j < tail.count && !fence(j) { j += 1 }
                if j == tail.count { break }
                if start < i { emit(i) }
                start = j + 3
                i = start
                pause = -1
                continue
            }
            let c = tail[i]
            if (c == "." || c == ",") && i > 0 && tail[i-1].isNumber {
                if i + 1 == tail.count { break }
                if tail[i+1].isNumber { i += 1; continue }
            }
            if speechPauses.contains(c) { pause = i }
            if speechEnders.contains(c) { emit(i + 1) }
            else if i - start + 1 >= speechSoftLimit && pause >= start { emit(pause + 1) }
            i += 1
        }
        if final || !segments.isEmpty { offset += start }
        return segments
    }

    static func check(_ deltas: [String], toggle: Bool = false) {
        var text = "", offset = 0, stream = SpeechSegmenter()
        for (i, delta) in (deltas + [""]).enumerated() {
            text += delta
            let final = i == deltas.count
            if !final && toggle && i % 5 < 3 { continue }
            let expected = legacy(text, &offset, final: final)
            let actual = stream.read(text, final: final)
            let raw = String(text.dropFirst(offset)).trimmingCharacters(in: .whitespacesAndNewlines)
            precondition(expected == actual && stream.remainder(in: text) == raw,
                         "\(text.debugDescription) \(expected) vs \(actual), raw \(raw) vs \(stream.remainder(in: text))")
        }
    }

    static func verify() {
        let samples = [
            "你好？！Really...Yes!!\n# 下一段；继续; 末尾没有标点",
            "价格 28.98，€28,98 or 1,000,000. 当前 １２.５！Total: 100.",
            "```foo!\n```上一句```let a = 2.0;```下一句。```open!",
            "----\n* Item? 12) list.\nhttps://host/path\n‼️😄\r\n末尾",
            "A.\u{301}e\u{301}，👨‍👩‍👧‍👦🇨🇳。👍🏽Z！\n\n",
            String(repeating: "甲", count: 32) + "，" + String(repeating: "字", count: 95) + "，末尾",
            String(repeating: "ab:", count: 40) + "```" + String(repeating: "x?!", count: 80) + "```end."
        ]
        for sample in samples {
            let scalars = sample.unicodeScalars.map(String.init)
            for n in [1, 2, 3, 7, 61, 500] {
                let deltas = stride(from: 0, to: scalars.count, by: n).map {
                    scalars[$0..<min($0+n, scalars.count)].joined()
                }
                check(deltas)
                check(deltas, toggle: true)
            }
        }
        check(["", "28.", "9", "8", "。", "100."])
        for (prefix, fragment) in [("", "长"), ("```未闭合", "内容。"), ("", "第一句。")] {
            var text = prefix, stream = SpeechSegmenter()
            visits = 0
            for _ in 0..<1000 {
                text += fragment
                _ = stream.read(text)
            }
            precondition(visits > 0 && visits <= text.count + 3000)
        }
        for n in [1000, 2000] {
            let delta = "无标点"
            let before = medianMS {
                var text = "", offset = 0
                for _ in 0..<n {
                    text += delta
                    precondition(legacy(text, &offset, final: false).isEmpty)
                }
            }
            let after = medianMS {
                var text = "", stream = SpeechSegmenter()
                for _ in 0..<n {
                    text += delta
                    precondition(stream.read(text).isEmpty)
                }
            }
            compare("TTS \(n) deltas", before, after)
        }
    }
}
'''

IMAGE = r'''
enum UIApplication {
    static let didReceiveMemoryWarningNotification = Notification.Name("memoryWarning")
}
let encodeLock = NSLock()
var encodes = 0
func uncached(_ data: Data) -> String {
    encodeLock.withLock { encodes += 1 }
    return data.base64EncodedString()
}
// PRODUCTION_CACHE

func verifyImages() {
    let cache = ImageBase64Cache.shared
    let a = Data(repeating: 0x33, count: 1024 * 1024)
    var b = a
    b[b.count / 2] ^= 1
    for data in [a, b, a, b] { precondition(cache.encode(data) == data.base64EncodedString()) }
    precondition(encodes == 2)
    NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    _ = cache.encode(a)
    precondition(encodes == 3)
    let big = Data(repeating: 7, count: 8 * 1024 * 1024 + 1)
    for _ in 0..<2 { precondition(cache.encode(big) == big.base64EncodedString()) }
    _ = cache.encode(a)
    precondition(encodes == 5)
    let dataSet = [a, b], expected = dataSet.map { $0.base64EncodedString() }
    DispatchQueue.concurrentPerform(iterations: 30) { i in
        precondition(cache.encode(dataSet[i % 2]) == expected[i % 2])
    }
    let before = medianMS {
        for i in 0..<24 { precondition(dataSet[i % 2].base64EncodedString().utf8.count == 1398104) }
    }
    let after = medianMS {
        for i in 0..<24 { precondition(cache.encode(dataSet[i % 2]).utf8.count == 1398104) }
    }
    compare("Base64 12 rounds x 2 x 1 MiB", before, after)
    let medium = Data(repeating: 1, count: 2 * 1024 * 1024)
    let previous = encodes
    for _ in 0..<2 { precondition(cache.encode(medium) == medium.base64EncodedString()) }
    precondition(encodes == previous + 1)
}
'''

IMAGE_HARNESSES = ("ImagePipelineReproTests", "ImageRealIosBTests", "ImageRealIosDTests", "ImageCtxIosETests")


def image_wire_source(harness):
    # Run each standalone script's own extractor. The full Catalyst suites
    # use the same generated declarations with their UIKit image fixtures.
    path = IOS / "PsycheTests/Standalone" / (harness + ".swift")
    wire = subprocess.check_output(["swift", "-D", "IMAGE_WIRE_ONLY", str(path)], text=True)
    agent = (IOS / "Providers/AgentProvider.swift").read_text(encoding="utf-8")
    return (COMMON + section(agent, "enum AgentContentPart:", "/// Native reasoning payload")
            + section(agent, "struct ToolCallMetadata:", "// MARK: - Protocol")
            + (IOS / "Providers/Gemini/GeminiWireFormat.swift").read_text(encoding="utf-8")
            + wire + r'''
#if canImport(UIKit)
import UIKit
#else
enum UIApplication {
    static let didReceiveMemoryWarningNotification = Notification.Name("memoryWarning")
}
#endif
struct Log { func info(_ message: String) {} }
let logger = Log()
struct LLMModel { let id: String }
struct AgentMessage {
    enum Role { case user, assistant }
    let role: Role
    let parts: [AgentContentPart]
}

let a = Data([0, 1, 2, 3]), b = Data([0, 1, 9, 3])
for model in [LLMModel(id: "gemini-2"), LLMModel(id: "gemini-3")] {
    let gemini = GeminiAgentProvider(model: model)
    let antigravity = AntigravityAgentProvider(model: model)
    for (first, second) in [(a, b), (b, a), (a, b)] {
        let turns = [
            AgentMessage(role: .user, parts: [.imageData(data: first, mimeType: "image/png")]),
            AgentMessage(role: .assistant, parts: [.toolUse(id: "t", name: "read_image", input: [:])]),
            AgentMessage(role: .user, parts: [.toolResult(id: "t", name: "", content: "ok", isError: false,
                                                       imageData: second, imageMimeType: "image/jpeg")])
        ]
        for messages in [gemini.convertMessages(turns), antigravity.convertMessages(turns)] {
            let images = messages.flatMap { $0["parts"] as! [[String: Any]] }
                                 .compactMap { $0["inlineData"] as? [String: String] }
            precondition(images == [["mimeType": "image/png", "data": first.base64EncodedString()],
                                    ["mimeType": "image/jpeg", "data": second.base64EncodedString()]])
        }
    }
}
''')


SQL = r'''
struct Log {
    func warning(_ s: String) {}
    func debug(_ s: String) {}
    func info(_ s: String) {}
    func error(_ s: String) {}
}
let iCloudLogger = Log()
final class Defaults {
    static let standard = Defaults()
    var values: [String: Any] = ["cloudSync.v2.enabled": true]
    func set(_ value: Any, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values[key] = nil }
    func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
    func integer(forKey key: String) -> Int { values[key] as? Int ?? 0 }
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func string(forKey key: String) -> String? { values[key] as? String }
}
enum SessionFileSync { static func allows(relativePath: String) -> Bool { true } }
enum UploadPolicy { static func allowsRecordType(_ type: String) -> Bool { true } }
enum SyncV2Bootstrap { static let isEnabled = true }
final class SyncCore {
    static let shared = SyncCore()
    private let lock = NSLock()
    private var count = 0
    var sends: Int { lock.withLock { count } }
    func scheduleSend() { lock.withLock { count += 1 } }
    enum Trigger { case migration }
    let isRunning = true
    var sentRows: [Int] = []
    func sendNow(trigger: Trigger) async {
        sentRows.append(await ChatStore.shared.scalar("SELECT count(*) FROM sync_dirty_records"))
        await ChatStore.shared.exec("DELETE FROM sync_dirty_records")
    }
    func dirtySummary() async -> (total: Int, byType: [String: Int]) {
        (await ChatStore.shared.scalar("SELECT count(*) FROM sync_dirty_records"), [:])
    }
}
typealias CloudSyncEngine = SyncCore
nonisolated(unsafe) var commits = 0
actor ChatStore {
    static let shared = ChatStore()
    var db: OpaquePointer?
    let syncZoneName = "test"
    var syncSendDeferred = true
    var scans = 0
    static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    func bindText(_ stmt: OpaquePointer?, index: Int32, value: String) {
        precondition(sqlite3_bind_text(stmt, index, value, -1, Self.sqliteTransient) == SQLITE_OK)
    }
    func countDirtyRecords() -> (total: Int, byType: [String: Int]) { (0, [:]) }
    func kickHistoricalBacklogScan(force: Bool) { scans += 1 }
    func recordDeletedRecordTombstone(type: String, id: String) {}
    func scanAndMarkSessionFiles(sessionId: String, priority: Int) -> Int {
        markDirty(recordType: "SessionFile", recordId: sessionId + ":workspace/p.png", priority: priority) ? 1 : 0
    }
    // PRODUCTION_STORE
    // PRODUCTION_DIRTY

    func exec(_ sql: String) {
        precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, String(cString: sqlite3_errmsg(db)))
    }
    func scalar(_ sql: String) -> Int {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        precondition(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK && sqlite3_step(stmt) == SQLITE_ROW)
        return Int(sqlite3_column_int(stmt, 0))
    }
    func open() {
        precondition(sqlite3_open(":memory:", &db) == SQLITE_OK)
        exec("""
            CREATE TABLE sessions(id TEXT PRIMARY KEY, source TEXT, updated_at REAL);
            CREATE TABLE messages(id TEXT PRIMARY KEY, session_id TEXT);
            CREATE TABLE compact_markers(id TEXT PRIMARY KEY, session_id TEXT);
            CREATE TABLE sync_dirty_records(record_type TEXT, record_id TEXT, zone_name TEXT, operation TEXT,
                priority INTEGER, created_at REAL, PRIMARY KEY(record_type, record_id));
            INSERT INTO sessions VALUES ('s','bot',42),('r','room',17);
            INSERT INTO messages VALUES ('m','s'), ('rm','r');
            INSERT INTO compact_markers VALUES ('c','s');
            """)
        sqlite3_commit_hook(db, { _ in commits += 1; return 0 }, nil)
    }
    func verify() async {
        open()
        precondition(markDirty(recordType: "Message", recordId: "m"))
        let cached = dirtyStatements
        precondition(cached.count == 2)
        for _ in 0..<10 {
            precondition(!markDirty(recordType: "Message", recordId: "rm"))
            precondition(markDirty(recordType: "Message", recordId: "m"))
        }
        precondition(dirtyStatements == cached)
        for stmt in cached.values {
            precondition(sqlite3_stmt_busy(stmt) == 0)
            let sql = sqlite3_expanded_sql(stmt)!
            precondition(String(cString: sql).contains("NULL"))
            sqlite3_free(sql)
        }
        precondition(scalar("SELECT count(*) FROM sync_dirty_records") == 1)
        Defaults.standard.set("failed", forKey: "cloudSync.v2.migrationStatus")
        precondition(markDirty(recordType: "Message", recordId: "m"))
        precondition(scalar("SELECT count(*) FROM sync_dirty_records") == 2)
        Defaults.standard.removeObject(forKey: "cloudSync.v2.migrationStatus")
        closeDatabase()
        precondition(dirtyStatements.isEmpty && db == nil)
        open()
        let sender = SyncCore.shared
        let initial = "cloudSync.v2.initialBacklogMarked"
        let fileKey = "cloudSync.v2.estimatedExtraSessionFiles"
        let rows = "SELECT count(*) FROM sync_dirty_records"
        syncSendDeferred = false
        exec("""
            CREATE TRIGGER reject BEFORE INSERT ON sync_dirty_records WHEN NEW.record_type = 'CompactMarkerV2'
            BEGIN SELECT RAISE(ABORT, 'fixture'); END;
            """)
        exec("BEGIN; INSERT INTO sessions VALUES ('outer','local',2)")
        precondition(!markAllLocalForReupload(force: true))
        precondition(sqlite3_get_autocommit(db) == 0 && scalar(rows) == 0)
        exec("COMMIT; DROP TRIGGER reject")
        precondition(scalar("SELECT count(*) FROM sessions WHERE id='outer'") == 1)
        precondition(!Defaults.standard.bool(forKey: initial) && scans == 0)
        // A deferred constraint fails at RELEASE, after every INSERT succeeded.
        exec("""
            PRAGMA foreign_keys = ON;
            CREATE TABLE invalid_child(id TEXT REFERENCES sessions(id) DEFERRABLE INITIALLY DEFERRED);
            CREATE TRIGGER bad_commit AFTER INSERT ON sync_dirty_records
            BEGIN INSERT INTO invalid_child VALUES('unavailable'); END;
            """)
        precondition(!markAllLocalForReupload(force: true))
        precondition(sqlite3_get_autocommit(db) != 0 && scalar(rows) == 0)
        precondition(!Defaults.standard.bool(forKey: initial) && scans == 0)
        exec("DROP TRIGGER bad_commit; BEGIN; SAVEPOINT outer_batch")
        precondition(!markAllLocalForReupload(force: true))
        precondition(scalar(rows) == 4 && sender.sends == 0 && scans == 0)
        exec("ROLLBACK TO outer_batch; COMMIT")
        try! await Task.sleep(nanoseconds: 100_000_000)
        precondition(scalar(rows) == 0 && sender.sends == 0 && scans == 0)
        precondition(!Defaults.standard.bool(forKey: initial) && Defaults.standard.integer(forKey: fileKey) == 0)
        exec("BEGIN")
        precondition(!markAllLocalForReupload(force: true))
        try! await Task.sleep(nanoseconds: 70_000_000)
        precondition(scans == 0 && sender.sends == 0)
        exec("COMMIT")
        try! await Task.sleep(nanoseconds: 100_000_000)
        precondition(sender.sends == 1 && scans == 1 && Defaults.standard.bool(forKey: initial))
        commits = 0
        precondition(markAllLocalForReupload(force: true))
        try! await Task.sleep(nanoseconds: 50_000_000)
        precondition(commits == 1 && sender.sends == 2 && scans == 2)
        precondition(scalar(rows) == 4 && Defaults.standard.integer(forKey: fileKey) == 2)
        syncSendDeferred = true
        precondition(markAllLocalForReupload(force: true))
        try! await Task.sleep(nanoseconds: 50_000_000)
        precondition(sender.sends == 2 && syncSendDeferred && reuploadBatch == nil)

        // Same markDirty, forcing a cold prepare per row for the baseline.
        let n = 3000
        func write(cold: Bool) {
            for _ in 0..<n {
                if cold {
                    for stmt in dirtyStatements.values { sqlite3_finalize(stmt) }
                    dirtyStatements.removeAll(keepingCapacity: true)
                }
                precondition(markDirty(recordType: "Message", recordId: "m", priority: 1))
            }
        }
        exec("BEGIN")
        let cold = medianMS { write(cold: true) }
        let hot = medianMS { write(cold: false) }
        exec("COMMIT")
        compare("markDirty \(n) cold vs reused", cold, hot)
        exec("""
            WITH RECURSIVE n(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM n WHERE x<\(n))
            INSERT INTO messages SELECT 'm'||x,'s' FROM n;
            """)
        let ids = ["m"] + (1...n).map { "m\($0)" }
        commits = 0
        let single = medianMS {
            for id in ids { precondition(markDirty(recordType: "Message", recordId: id, priority: 1)) }
        }
        precondition(commits == 3 * ids.count)
        commits = 0
        let batch = medianMS { markAllLocalForReupload(force: true) }
        precondition(commits == 3 && scalar(rows) == n + 4)
        compare("SQLite autocommit \(ids.count) messages vs whole window", single, batch)
        closeDatabase()
    }
}
'''


MIGRATION = r'''
struct MigrationState {
    enum Phase { case v2InitialPush, v1ZoneDelete }
    var phase = Phase.v2InitialPush
    var progress: [String: Int] = [:]
}

@MainActor final class MigrationProbe {
    let logger = Log()
    var drainActivity: MigrationDrain.Activity?
    var drainStarts = 0
    func drainProbe() -> MigrationDrain.Probe {
        drainStarts += 1
        return .init(dirtyTotal: { await SyncCore.shared.dirtySummary().total },
                     pushedCount: { 0 }, historicalBacklogPending: { false }, externalBlock: { nil },
                     now: { Date() }, sleep: { _ in fatalError("unexpected wait") },
                     isCancelled: { false }, nudgeSend: {}, onActivity: { _ in }, onWindowEnd: { _ in })
    }
    // PRODUCTION_PHASE

    func verify() async throws {
        let store = ChatStore.shared
        await store.open()
        await store.exec("CREATE TRIGGER reject BEFORE INSERT ON sync_dirty_records WHEN NEW.record_type = 'CompactMarkerV2' BEGIN SELECT RAISE(ABORT, 'fail first page'); END;")
        var state = MigrationState()
        do {
            try await phaseV2InitialPush(&state)
            fatalError("rolled back staging was accepted as drained")
        } catch MigrationError.initialBacklogNotCommitted {}
        let remaining = await SyncCore.shared.dirtySummary().total
        precondition(remaining == 0 && Defaults.standard.values["cloudSync.v2.backlogScanCursorAt"] == nil)
        precondition(!Defaults.standard.bool(forKey: "cloudSync.v2.initialBacklogMarked"))
        precondition(state.phase == .v2InitialPush && drainStarts == 0 && SyncCore.shared.sentRows.isEmpty)
        await store.exec("DROP TRIGGER reject")
        try await phaseV2InitialPush(&state)
        precondition(state.phase == .v1ZoneDelete && drainStarts == 1 && SyncCore.shared.sentRows == [4])
        await store.closeDatabase()
    }
}
'''


def swift_source():
    sse = (CHAT / "AIChatViewModel+SSEStream.swift").read_text(encoding="utf-8")
    speech = section(sse, "    nonisolated static let speechEnders:", "    /// The stream iterator")
    speech = speech.replace("while i < text.endIndex {", "while i < text.endIndex { AIChatViewModel.visits += 1")
    cache = section((CHAT / "ContentPart+ProviderConversion.swift").read_text(encoding="utf-8"),
                    "final class ImageBase64Cache", "// MARK: - Anthropic Conversion")
    cache = cache.replace("data.base64EncodedString()", "uncached(data)")
    store = section((CHAT / "ChatStore.swift").read_text(encoding="utf-8"),
                    "    var dirtyStatements:", "    func reloadDatabase()")
    dirty = section((CHAT / "ChatStore+SyncDirty.swift").read_text(encoding="utf-8"),
                    "    enum OrdinaryUploadScope", "    /// Baseline record count")
    engine = (IOS / "Agent/Sync/V2/MigrationEngine.swift").read_text(encoding="utf-8")
    migration = (section(engine, "enum MigrationDrain {", "// MARK: - State persistence")
                 + section(engine, "@MainActor\nenum V2InitialPusher", "// CKError import alias")
                 + MIGRATION.replace("// PRODUCTION_PHASE", section(
                     engine, "    private func phaseV2InitialPush(", "    /// [T-icloud-migration-keeps-going]")))
    return (COMMON + SPEECH.replace("// PRODUCTION_SPEECH", speech)
            + IMAGE.replace("// PRODUCTION_CACHE", cache)
            + SQL.replace("// PRODUCTION_STORE", store)
                 .replace("// PRODUCTION_DIRTY", dirty.replace("UserDefaults.", "Defaults."))
            + migration
            + '\nswitch CommandLine.arguments[1] {\n'
              'case "speech": AIChatViewModel.verify()\ncase "images": verifyImages()\n'
              'case "migration": try await MigrationProbe().verify()\n'
              'case "sqlite": await ChatStore().verify()\ndefault: fatalError()\n}\n')


class BackgroundPerformanceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        sandbox = tempfile.TemporaryDirectory()
        cls.addClassCleanup(sandbox.cleanup)
        tmp = Path(sandbox.name)
        main = tmp / "main.swift"
        main.write_text(swift_source(), encoding="utf-8")
        cls.binary = tmp / "background"
        subprocess.run(["swiftc", "-O", "-swift-version", "5", *host_flags(tmp),
                        str(main), "-o", str(cls.binary)], check=True)

    def test_speech(self):
        subprocess.run([self.binary, "speech"], check=True)

    def test_images(self):
        subprocess.run([self.binary, "images"], check=True)

    def test_sqlite(self):
        subprocess.run([self.binary, "sqlite"], check=True)

    def test_initial_staging_failure_stops_migration(self):
        subprocess.run([self.binary, "migration"], check=True)

    def test_standalone_image_converters(self):
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            flags = host_flags(tmp)
            for harness in IMAGE_HARNESSES:
                with self.subTest(harness=harness):
                    main = tmp / "main.swift"
                    main.write_text(image_wire_source(harness), encoding="utf-8")
                    subprocess.run(["swiftc", "-swift-version", "5", *flags,
                                    str(main), "-o", str(tmp / harness)], check=True)
                    subprocess.run([tmp / harness], check=True)
