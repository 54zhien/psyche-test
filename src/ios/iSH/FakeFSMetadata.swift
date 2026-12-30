import Foundation
import SQLite3

/// Host-side writes to iSH's meta.db. Paths are byte keys, not SQLite text.
/// A path and its stat must become visible together, even when the guest is
/// modifying the same mount. No connection survives a call or a rootfs reset.
struct FakeFSMetadata {
    let databaseURL: URL

    struct Batch {
        fileprivate struct Entry {
            let path: String
            let mode: UInt32
            let parent: Bool
        }

        fileprivate var entries: [Entry] = []
        // Swift.String equality folds canonically equivalent spellings. Linux
        // can have both byte sequences in the same directory.
        private var parents = Set<Data>()

        mutating func addParents(of path: String) {
            var directory = (path as NSString).deletingLastPathComponent
            let start = entries.count
            while directory != "/" && !directory.isEmpty {
                guard parents.insert(Data(directory.utf8)).inserted else { break }
                entries.append(Entry(path: directory, mode: 0o040755, parent: true))
                directory = (directory as NSString).deletingLastPathComponent
            }
            entries[start...].reverse()
        }

        mutating func add(_ path: String, isDirectory: Bool, mode: UInt32? = nil, includingParents: Bool = false) {
            if includingParents { addParents(of: path) }
            let mode = mode ?? (isDirectory ? 0o040755 : 0o100644)
            entries.append(Entry(path: path, mode: mode, parent: false))
        }
    }

    struct Report {
        var checked = 0
        var inserted = 0
        var updated = 0
    }

    enum Failure: Error {
        case invalidPath
        case sqlite(Int32)
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static func check(_ status: Int32, expecting expected: Int32 = SQLITE_OK) throws {
        if status != expected { throw Failure.sqlite(status) }
    }

    private static func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(db, sql, -1, &statement, nil))
        guard let statement else { throw Failure.sqlite(SQLITE_ERROR) }
        return statement
    }

    private static func bind(_ path: String, to statement: OpaquePointer, at index: Int32 = 1) throws {
        guard path.utf8.first == UInt8(ascii: "/"), !path.utf8.contains(0) else { throw Failure.invalidPath }
        let count = UInt64(path.utf8.count)
        try path.withCString {
            try check(sqlite3_bind_blob64(statement, index, $0, count, transient))
        }
    }

    private func transaction<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        // A missing rootfs must never turn into an empty database.
        try Self.check(sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE, nil))
        guard let db = handle else { throw Failure.sqlite(SQLITE_CANTOPEN) }
        // Allow short guest write bursts to finish. Persistent contention
        // still reaches the caller as SQLITE_BUSY, with no partial transaction.
        try Self.check(sqlite3_busy_timeout(db, 500))
        try Self.check(sqlite3_exec(db, "PRAGMA foreign_keys=ON; BEGIN IMMEDIATE", nil, nil, nil))
        do {
            let result = try body(db)
            try Self.check(sqlite3_exec(db, "COMMIT", nil, nil, nil))
            return result
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    /// Mounts, skills and direct file writes preserve guest permissions.
    /// An overlay may explicitly change a mode, never uid/gid/rdev or the
    /// mode of an ancestor that just happened to be on its path.
    @discardableResult
    func register(_ batch: Batch, updatingModes: Bool = false) throws -> Report {
        guard !batch.entries.isEmpty else { return Report() }
        return try transaction { db in
            let lookup = try Self.prepare(db,
                "SELECT p.inode, s.stat FROM paths p LEFT JOIN stats s USING(inode) WHERE p.path = ?")
            defer { sqlite3_finalize(lookup) }
            let create = try Self.prepare(db, "INSERT INTO stats (stat) VALUES (?)")
            defer { sqlite3_finalize(create) }
            let link = try Self.prepare(db, "INSERT INTO paths (path, inode) VALUES (?, last_insert_rowid())")
            defer { sqlite3_finalize(link) }
            let update = try Self.prepare(db, """
                INSERT INTO stats (stat, inode) VALUES (?, ?)
                ON CONFLICT(inode) DO UPDATE SET stat = excluded.stat
                """)
            defer { sqlite3_finalize(update) }

            var report = Report()
            for entry in batch.entries {
                report.checked += 1
                try Self.bind(entry.path, to: lookup)
                defer { sqlite3_reset(lookup) }
                // struct ish_stat = four little-endian uint32_t fields.
                var stat = [entry.mode.littleEndian, 0, 0, 0]
                switch sqlite3_step(lookup) {
                case SQLITE_ROW:
                    // Older subtree removal could leave a surviving hard
                    // link without a stat. Keep that link's original inode.
                    guard sqlite3_column_type(lookup, 0) == SQLITE_INTEGER else {
                        throw Failure.sqlite(SQLITE_CORRUPT)
                    }
                    if sqlite3_column_type(lookup, 1) != SQLITE_NULL && (!updatingModes || entry.parent) {
                        continue
                    }
                    if sqlite3_column_bytes(lookup, 1) == 16, let old = sqlite3_column_blob(lookup, 1) {
                        if old.loadUnaligned(as: UInt32.self) == stat[0] { continue }
                        for i in 1..<stat.count {
                            stat[i] = old.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
                        }
                    }
                    try Self.check(sqlite3_bind_blob(update, 1, stat, 16, Self.transient))
                    try Self.check(sqlite3_bind_int64(update, 2, sqlite3_column_int64(lookup, 0)))
                    try Self.check(sqlite3_step(update), expecting: SQLITE_DONE)
                    sqlite3_reset(update)
                    report.updated += 1
                case SQLITE_DONE:
                    try Self.check(sqlite3_bind_blob(create, 1, stat, 16, Self.transient))
                    try Self.check(sqlite3_step(create), expecting: SQLITE_DONE)
                    sqlite3_reset(create)
                    try Self.bind(entry.path, to: link)
                    try Self.check(sqlite3_step(link), expecting: SQLITE_DONE)
                    sqlite3_reset(link)
                    report.inserted += 1
                case let status:
                    throw Failure.sqlite(status)
                }
            }
            return report
        }
    }

    /// Preserve metadata for files copied before a later copy failed. On
    /// success, commit must succeed before the caller can report completion.
    func registerCopiedFiles(_ copy: (inout Batch) throws -> Void) throws {
        var batch = Batch()
        do {
            try copy(&batch)
        } catch {
            let copyError = error
            try register(batch)
            throw copyError
        }
        try register(batch)
    }

    /// Walk outside the write transaction. Limit both peak memory and the
    /// time a large import can keep the guest waiting for meta.db.
    @discardableResult
    func registerTree(
        at hostRoot: URL, linuxPrefix: String, skippingHidden: Bool, updatingModes: Bool,
        includingParents: Bool = false
    ) throws -> Report {
        var batch = Batch()
        var total = Report()
        func flush() throws {
            let result = try register(batch, updatingModes: updatingModes)
            total.checked += result.checked
            total.inserted += result.inserted
            total.updated += result.updated
            batch = Batch()
        }
        if includingParents { batch.addParents(of: linuxPrefix) }
        try ISHHostFileTree.walk(at: hostRoot, linuxPrefix: linuxPrefix,
                                 options: skippingHidden ? [.skipsHiddenFiles] : []) { entry in
            batch.add(entry.path, isDirectory: entry.isDirectory)
            if batch.entries.count >= 512 { try flush() }
        }
        try flush()
        return total
    }

    /// Use the same byte interval as iSH's path_rename: '/' is immediately
    /// below '0'. Both the exact key and its descendants use the path index.
    @discardableResult
    func remove(_ linuxPath: String) throws -> Int {
        var path = linuxPath
        while path.hasSuffix("/") { path.removeLast() }
        guard !path.isEmpty else { throw Failure.invalidPath }
        return try transaction { db in
            let predicate = "path = ?1 OR (path >= ?2 AND path < ?3)"
            func run(_ sql: String) throws {
                let statement = try Self.prepare(db, sql)
                defer { sqlite3_finalize(statement) }
                try Self.bind(path, to: statement)
                try Self.bind(path + "/", to: statement, at: 2)
                try Self.bind(path + "0", to: statement, at: 3)
                try Self.check(sqlite3_step(statement), expecting: SQLITE_DONE)
            }
            try Self.check(sqlite3_exec(db, "CREATE TEMP TABLE removed (inode INTEGER PRIMARY KEY)", nil, nil, nil))
            try run("INSERT OR IGNORE INTO removed SELECT inode FROM paths WHERE \(predicate)")
            guard sqlite3_changes(db) != 0 else { return 0 }
            try run("DELETE FROM paths WHERE \(predicate)")
            let count = Int(sqlite3_changes(db))
            // Another hard link may live outside the subtree.
            try Self.check(sqlite3_exec(db, """
                DELETE FROM stats WHERE inode IN (SELECT inode FROM removed)
                  AND NOT EXISTS (SELECT 1 FROM paths WHERE inode = stats.inode)
                """, nil, nil, nil))
            return count
        }
    }
}
