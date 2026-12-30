import Foundation
import SQLite3

@main
enum FakeFSMetadataRegression {
    // An optional performance probe, with no machine-dependent pass threshold.
    // Use the same temporary WAL database as the regression checks.
    private static func benchmark(_ meta: FakeFSMetadata, root: URL) throws {
        func measure(_ name: String, _ run: (Int) throws -> Void) rethrows {
            var samples: [Double] = []
            for i in 0...7 {
                let start = DispatchTime.now().uptimeNanoseconds
                try run(i)
                if i > 0 {
                    samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                }
            }
            let median = samples.sorted()[samples.count / 2]
            print(name, "median_ms", String(format: "%.3f", median), "samples_ms",
                  samples.map { String(format: "%.3f", $0) }.joined(separator: " "))
        }

        func register(_ prefix: String, inserted: Int) throws {
            var batch = FakeFSMetadata.Batch()
            for i in 0..<300 {
                batch.add("/\(prefix)/widgets/lib/\(i % 12)/sub/file_\(i)", isDirectory: false,
                          mode: 0o100444, includingParents: true)
            }
            let result = try meta.register(batch, updatingModes: true)
            precondition(result.checked == 327 && result.inserted == inserted && result.updated == 0)
        }
        try measure("fakefs.new-300") { i in try register("bench-\(i)", inserted: 327) }
        try measure("fakefs.existing-300") { _ in try register("bench-0", inserted: 0) }

        let fm = FileManager.default
        let mount = root.appendingPathComponent("snapshot")
        for dir in 0..<16 {
            let folder = mount.appendingPathComponent("workspace/工作\(dir)")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for i in 0..<128 { try Data().write(to: folder.appendingPathComponent("file \(i).txt")) }
        }
        let path = mount.appendingPathComponent("workspace/工作0/file 0.txt")
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        try fm.setAttributes([.modificationDate: when], ofItemAtPath: path.path)
        try measure("shell.before-after-2048") { i in
            let before = try ISHShellFileSnapshot(at: mount, linuxPrefix: "/var/psyche")
            let new = mount.appendingPathComponent("workspace/new \(i).txt")
            try Data([UInt8(i)]).write(to: new)
            try Data([UInt8(i)]).write(to: path, options: .atomic)
            try fm.setAttributes([.modificationDate: when], ofItemAtPath: path.path)
            try fm.createSymbolicLink(at: mount.appendingPathComponent("workspace/link\(i)"),
                                      withDestinationURL: root.appendingPathComponent("meta.db"))
            let changed = try before.changedPaths()
            precondition(changed == ["/var/psyche/workspace/new \(i).txt", "/var/psyche/workspace/工作0/file 0.txt"])
        }
    }

    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("fakefs-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let databaseURL = root.appendingPathComponent("meta.db")
        let meta = FakeFSMetadata(databaseURL: databaseURL)
        var batch = FakeFSMetadata.Batch()
        batch.add("/var/测试/bin/main", isDirectory: false, mode: 0o100755, includingParents: true)
        batch.add("/var/测试/bin/file", isDirectory: false, includingParents: true)
        precondition((try? meta.register(batch)) == nil && !fm.fileExists(atPath: databaseURL.path))

        var db: OpaquePointer?
        precondition(sqlite3_open(databaseURL.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        func execute(_ sql: String) {
            precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, String(cString: sqlite3_errmsg(db)))
        }
        func scalar(_ sql: String) -> Int64 {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            precondition(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
            precondition(sqlite3_step(stmt) == SQLITE_ROW, sql)
            return sqlite3_column_int64(stmt, 0)
        }
        // Same BLOB key, reverse index and foreign key as fake-migrate.c.
        execute("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE stats (inode INTEGER PRIMARY KEY, stat BLOB);
            CREATE TABLE paths (path BLOB PRIMARY KEY, inode INTEGER REFERENCES stats(inode));
            CREATE INDEX inode_to_path ON paths(inode, path);
            CREATE TABLE orphans (inode INTEGER PRIMARY KEY);
            """)
        let result = try meta.register(batch)
        precondition(result.checked == 5 && result.inserted == 5)
        precondition(scalar("SELECT count(*) FROM paths WHERE typeof(path)='blob'") == 5)
        precondition(scalar("SELECT count(*) FROM stats WHERE length(stat)=16") == 5)
        precondition(scalar("SELECT count(*) FROM stats WHERE substr(stat,1,4)=x'ed410000'") == 3)
        let inode = scalar("SELECT inode FROM paths WHERE path=CAST('/var/测试/bin/main' AS BLOB)")
        precondition(scalar("SELECT stat=x'ed810000000000000000000000000000' FROM stats WHERE inode=\(inode)") == 1)
        let unchanged = try meta.register(batch, updatingModes: true)
        precondition(unchanged.updated == 0 && unchanged.inserted == 0)
        print("PASS missing database, parent ordering, byte keys and repeated registration")

        execute("UPDATE stats SET stat=x'ed810000123456789abcdef00badbeef' WHERE inode=\(inode)")
        var overlay = FakeFSMetadata.Batch()
        overlay.add("/var/测试/bin/main", isDirectory: false, mode: 0o100444)
        let keep = try meta.register(overlay)
        precondition(keep.updated == 0)
        let refresh = try meta.register(overlay, updatingModes: true)
        precondition(refresh.updated == 1)
        precondition(scalar("SELECT stat=x'24810000123456789abcdef00badbeef' FROM stats WHERE inode=\(inode)") == 1)
        print("PASS mode refresh preserves inode, uid, gid and device")

        execute("""
            CREATE TRIGGER fail_insert BEFORE INSERT ON paths
            WHEN new.path=CAST('/new/fail' AS BLOB)
            BEGIN SELECT RAISE(ABORT,'intentional path failure'); END;
            """)
        var failed = FakeFSMetadata.Batch()
        failed.add("/new/fail", isDirectory: false, includingParents: true)
        precondition((try? meta.register(failed)) == nil)
        precondition(scalar("SELECT count(*) FROM stats") == 5 && scalar("SELECT count(*) FROM paths") == 5)
        do {
            try meta.registerCopiedFiles { batch in
                batch.add("/new/fail", isDirectory: false, includingParents: true)
            }
            fatalError("ZIP metadata rejection was swallowed")
        } catch FakeFSMetadata.Failure.sqlite {}
        execute("DROP TRIGGER fail_insert; BEGIN IMMEDIATE")
        precondition((try? meta.register(failed)) == nil)
        execute("ROLLBACK")
        // A short writer burst beyond the old 50 ms deadline must recover.
        execute("BEGIN IMMEDIATE")
        let retryTask = Task.detached { [failed] in try meta.register(failed) }
        try await Task.sleep(nanoseconds: 120_000_000)
        execute("ROLLBACK")
        let retry = try await retryTask.value
        precondition(retry.inserted == 2)
        print("PASS rejected path, writer contention, transaction rollback and retry")

        var siblings = FakeFSMetadata.Batch()
        for path in ["/var/测试/bin.ext", "/var/测试/bin0", "/var/测试/binary", "/var/测试/bin/🙂"] {
            siblings.add(path, isDirectory: false)
        }
        _ = try meta.register(siblings)
        execute("INSERT INTO paths VALUES (CAST('/retained' AS BLOB), \(inode))")
        execute("CREATE TRIGGER fail_delete BEFORE DELETE ON stats BEGIN SELECT RAISE(ABORT,'stop'); END")
        let original = scalar("SELECT count(*) FROM paths")
        precondition((try? meta.remove("/var/测试/bin")) == nil)
        precondition(scalar("SELECT count(*) FROM paths") == original)
        execute("DROP TRIGGER fail_delete")
        let removed = try meta.remove("/var/测试/bin/")
        precondition(removed == 4)
        precondition(scalar("SELECT count(*) FROM paths WHERE CAST(path AS TEXT) LIKE '/var/测试/bin%'") == 3)
        precondition(scalar("SELECT count(*) FROM paths JOIN stats USING(inode) WHERE inode=\(inode)") == 1)
        precondition(scalar("SELECT count(*) FROM pragma_foreign_key_check") == 0)
        _ = try meta.remove("/retained")
        precondition(scalar("SELECT count(*) FROM stats WHERE inode=\(inode)") == 0)
        precondition((try? meta.remove("/")) == nil && (try? meta.remove("")) == nil)
        print("PASS subtree boundaries, rollback, hard links and root protection")

        // A prior version could remove the stat of a surviving hard link.
        // Repair its inode in place, without blocking unrelated registrations.
        execute("INSERT INTO paths VALUES (CAST('/dangling' AS BLOB), 31000)")
        var legacy = FakeFSMetadata.Batch()
        legacy.add("/dangling", isDirectory: false)
        legacy.add("/é/x", isDirectory: false, includingParents: true)
        legacy.add("/e\u{301}/x", isDirectory: false, includingParents: true)
        let repaired = try meta.register(legacy, updatingModes: true)
        precondition(repaired.checked == 5)
        precondition(scalar("SELECT count(*) FROM stats WHERE inode=31000 AND length(stat)=16") == 1)
        precondition(scalar("SELECT count(*) FROM pragma_foreign_key_check") == 0)
        print("PASS surviving legacy inode repaired and byte-distinct parent paths retained")

        do {
            try meta.registerCopiedFiles { batch in
                batch.add("/partial", isDirectory: false)
                throw CocoaError(.fileWriteUnknown)
            }
            fatalError("copy failure was swallowed")
        } catch is CocoaError {}
        precondition(scalar("SELECT count(*) FROM paths WHERE path=CAST('/partial' AS BLOB)") == 1)
        print("PASS partial copy registration and ZIP metadata rejection")

        let tree = root.appendingPathComponent("tree")
        let sub = tree.appendingPathComponent("sub")
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data().write(to: tree.appendingPathComponent(".hidden"))
        for i in 0..<520 { try Data().write(to: sub.appendingPathComponent("file \(i)")) }
        try fm.createSymbolicLink(at: tree.appendingPathComponent("loop"), withDestinationURL: tree)
        let first = try meta.registerTree(at: tree, linuxPrefix: "/mount", skippingHidden: true, updatingModes: false)
        precondition(first.checked == 523 && first.inserted == 523)
        let second = try meta.registerTree(at: tree, linuxPrefix: "/mount", skippingHidden: false, updatingModes: true)
        precondition(second.checked == 524 && second.inserted == 1)
        precondition(scalar("SELECT count(*) FROM paths WHERE path=CAST('/mount/sub/file 519' AS BLOB)") == 1)
        precondition(scalar("SELECT count(*) FROM stats LEFT JOIN paths USING(inode) WHERE path IS NULL") == 0)
        print("PASS bounded tree batches, hidden file policy and symlink loop")

        let workspace = root.appendingPathComponent("workspace")
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        let before = try ISHShellFileSnapshot(at: workspace, linuxPrefix: "/var/psyche/workspace")
        let regular = workspace.appendingPathComponent("first file.txt")
        let hidden = workspace.appendingPathComponent(".hidden")
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        try Data([1]).write(to: regular)
        try fm.setAttributes([.modificationDate: when], ofItemAtPath: regular.path)
        try Data().write(to: hidden)
        try fm.createSymbolicLink(at: workspace.appendingPathComponent("alias"), withDestinationURL: databaseURL)
        let created = try before.changedPaths()
        precondition(created == ["/var/psyche/workspace/first file.txt"])
        let after = try ISHShellFileSnapshot(at: workspace, linuxPrefix: "/var/psyche/workspace")
        let unchangedPaths = try after.changedPaths()
        precondition(unchangedPaths.isEmpty)
        try Data([2]).write(to: regular, options: .atomic)
        try fm.setAttributes([.modificationDate: when], ofItemAtPath: regular.path)
        let other = workspace.appendingPathComponent("a.txt")
        try Data([3]).write(to: other)
        let changed = try after.changedPaths()
        precondition(changed == ["/var/psyche/workspace/a.txt", "/var/psyche/workspace/first file.txt"])
        try fm.removeItem(at: regular)
        let remaining = try after.changedPaths()
        precondition(remaining == ["/var/psyche/workspace/a.txt"])
        let privateRoot = root.appendingPathComponent("bots/private/private_shared")
        let attachments = root.appendingPathComponent("sessions/A/attachments")
        let shadow = root.appendingPathComponent("guest/workspace")
        try fm.createDirectory(at: shadow, withIntermediateDirectories: true)
        let generic = try ISHShellFileSnapshot(at: root.appendingPathComponent("guest"),
                                              linuxPrefix: "/var/psyche", excluding: ["/var/psyche/workspace"])
        let routed = try ISHShellFileSnapshot(roots: [
            "/var/psyche/workspace": workspace, "/var/psyche/shared": privateRoot,
            "/var/psyche/attachments": attachments,
        ])
        try fm.createDirectory(at: privateRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: attachments, withIntermediateDirectories: true)
        try Data().write(to: privateRoot.appendingPathComponent("private.txt"))
        try Data().write(to: attachments.appendingPathComponent("a.txt"))
        try Data().write(to: shadow.appendingPathComponent("stale.txt"))
        let oldDate = try other.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
        try Data([4]).write(to: other, options: .atomic)
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: other.path)
        let genericChanges = try generic.changedPaths()
        let routedChanges = try routed.changedPaths()
        precondition(genericChanges.isEmpty)
        precondition(routedChanges == ["/var/psyche/attachments/a.txt", "/var/psyche/shared/private.txt", "/var/psyche/workspace/a.txt"])
        print("PASS routed snapshot roots, shadow exclusion and atomic replacement")

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try after.changedPaths()
        }
        do {
            _ = try await task.value
            fatalError("Cancelled scan returned a partial file list")
        } catch is CancellationError {}
        print("PASS shell snapshots, same-time replacements, hidden files, symlink targets and cancellation")
        if CommandLine.arguments.dropFirst().contains("--bench") {
            try benchmark(meta, root: root)
        }
    }
}
