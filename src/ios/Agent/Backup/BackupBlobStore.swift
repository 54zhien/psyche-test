import CryptoKit
import Foundation

private let logger = AppLogger(category: "Backup")

/// Content-addressed blob writer for the staging directory (§2).
///
/// Deliberately built in stage 1 rather than retrofitted: the design calls this
/// out explicitly ("content-addressed blobs go in now; adding them
/// later means rework"). Retrofitting would mean changing both the package
/// layout and every exporter's write path after the fact.
///
/// Two jobs:
///   1. **Dedup by content.** The same bytes referenced from several sessions —
///      or from both a message attachment and the session's file tree — are
///      stored once under their SHA-256. Callers don't coordinate; they just
///      offer files and get told which hash they landed on.
///   2. **Enforce the §3.4 size cap.** Over-limit files are refused as
///      `.skipped`, and the caller records a tombstone instead of a blob. The
///      cap is checked before any hashing or copying, so a 2GB file costs a
///      `stat`, not a read.
final class BackupBlobStore {
    /// `blobs/<first 2 hex>/<sha256>` — the two-level fan-out keeps any single
    /// directory small enough that FileManager stays fast on huge packages.
    private let blobsRoot: URL
    private let fm = FileManager.default

    /// nil = unlimited (the §3.4 default).
    private let maxFileBytes: Int64?

    /// The configured cap, for `manifest.limits.max_file_bytes`. Recorded even
    /// when nothing was skipped, so a reader can tell "unlimited" apart from
    /// "capped, but nothing happened to exceed it".
    var maxFileBytesForManifest: Int64? { maxFileBytes }

    /// Hashes already written this run. Cheap in-memory dedup so a repeated
    /// file doesn't re-hash or re-copy.
    private var seen = Set<String>()

    private(set) var blobIndex: [BackupBlobIndexEntry] = []
    private(set) var totalBytesStored: Int64 = 0
    private(set) var skippedFiles = 0
    private(set) var skippedBytes: Int64 = 0
    /// Paths dropped by the cap, surfaced on the completion screen so the user
    /// learns about the gap now rather than at restore time (§3.4).
    private(set) var skippedPaths: [(path: String, size: Int64)] = []

    /// When set, blobs are written STRAIGHT INTO the package and never copied
    /// into the staging tree.
    ///
    /// This is what keeps peak disk usage to roughly one copy of the finished
    /// package. With blobs staged first, a 3.84 GB backup needed ~11.5 GB free
    /// (staging + the system's ZIP + the copied-out result) and failed outright
    /// on a phone without the room.
    ///
    /// nil restores the staging behaviour, which the resume path still uses for
    /// packages produced by an older build.
    var packageSink: BackupZipWriter?

    /// The tree walker treats unreadable inputs as skippable. A changed file
    /// or failed ZIP write must instead abort before the category is marked done.
    private(set) var exportFailure: Error?

    init(stagingRoot: URL, maxFileBytes: Int64?) {
        self.blobsRoot = stagingRoot.appendingPathComponent("blobs", isDirectory: true)
        self.maxFileBytes = maxFileBytes
    }

    /// Entry path a blob occupies inside the package.
    static func packagePath(for digest: String) -> String {
        "blobs/\(digest.prefix(2))/\(digest)"
    }

    /// A .enc member keeps its plaintext address, so its ZIP digest differs.
    static func plaintextDigest(for path: String) throws -> String? {
        guard path.hasPrefix("blobs/"), !path.hasSuffix(".enc") else { return nil }
        guard let leaf = path.split(separator: "/").last,
              BackupRoomArchive.isDigest(String(leaf)), packagePath(for: String(leaf)) == path
        else { throw BackupZipWriter.WriteError.sourceChanged(path) }
        return String(leaf)
    }

    /// Catch missing indexed members and ciphertext replaced after sealing.
    func verifyPackagedBlobs(in writer: BackupZipWriter, encryptedDigests: [String: String]?) throws {
        for entry in blobIndex {
            let path = Self.packagePath(for: entry.sha256) + (encryptedDigests == nil ? "" : ".enc")
            let expected = encryptedDigests == nil ? entry.sha256 : encryptedDigests?[path]
            guard let expected, writer.integrity[path] == expected else {
                throw BackupZipWriter.WriteError.sourceChanged(path)
            }
        }
    }

    /// Rebuild in-memory state from a staging tree left by an interrupted run.
    ///
    /// Needed because `blobs.index.jsonl` is only written once, at the very end
    /// of an export — so a resumed run cannot read its own prior index back.
    /// `files.index.jsonl` IS written incrementally, and every stored entry
    /// carries the digest, so the index is reconstructed from there and
    /// cross-checked against the blobs actually present on disk.
    ///
    /// Completed categories are skipped on resume. Never adopt a stale or
    /// incomplete blob into the dedup set on the strength of its name alone.
    func rehydrate(fromFileIndexAt url: URL) throws {
        guard fm.fileExists(atPath: url.path) else { return }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        var restored = 0
        for line in data.split(separator: 0x0A) where !line.isEmpty {
            let entry = try decoder.decode(BackupFileIndexEntry.self, from: Data(line))
            guard let sha = entry.sha256, entry.skipped == nil, entry.isDirectory != true else { continue }
            guard !seen.contains(sha) else { continue }
            guard BackupRoomArchive.isDigest(sha) else { throw CocoaError(.fileReadCorruptFile) }
            let blob = blobURL(for: sha)
            guard try Self.sha256OfFile(at: blob, expectedSize: entry.size) == sha else {
                throw BackupZipWriter.WriteError.sourceChanged(entry.path)
            }
            seen.insert(sha)
            totalBytesStored += entry.size
            blobIndex.append(BackupBlobIndexEntry(
                sha256: sha, size: entry.size, path: entry.path,
                sessionId: nil, mime: Self.mimeType(for: blob)))
            restored += 1
        }
        if restored > 0 {
            logger.info("[Backup] resume: recovered \(restored) blob(s) from a previous attempt")
        }
    }

    enum Outcome {
        case stored(sha256: String, size: Int64)
        /// Same content already in the package; no new bytes written.
        case duplicate(sha256: String, size: Int64)
        /// Excluded by the §3.4 cap. Caller must write a tombstone.
        case skippedTooLarge(size: Int64)
    }

    /// Offer a file on disk to the package.
    ///
    /// `logicalPath` is only recorded in the index — the blob's location is
    /// derived purely from its content hash.
    @discardableResult
    func addFile(at url: URL, logicalPath: String, sessionId: String? = nil) throws -> Outcome {
        if let exportFailure { throw exportFailure }
        guard let size = try fm.attributesOfItem(atPath: url.path)[.size] as? Int64 else {
            throw CocoaError(.fileReadUnknown)
        }

        // Cap check FIRST — before hashing or copying. A skipped 2GB file must
        // cost a stat, not a full read.
        if let maxFileBytes, size > maxFileBytes {
            skippedFiles += 1
            skippedBytes += size
            skippedPaths.append((logicalPath, size))
            logger.info("[Backup] skip (size cap) \(logicalPath) size=\(size) > \(maxFileBytes)")
            return .skippedTooLarge(size: size)
        }

        let digest: String
        do {
            if let packageSink {
                // The first pass only selects the content address. The writer
                // verifies it against the bytes actually sent to the package.
                digest = try Self.sha256OfFile(at: url, expectedSize: size)
                if seen.contains(digest) { return .duplicate(sha256: digest, size: size) }
                do {
                    try packageSink.addFile(at: url, name: Self.packagePath(for: digest),
                                            expectedSHA256: digest, expectedSize: UInt64(size))
                } catch {
                    exportFailure = error
                    throw error
                }
            } else {
                // Encrypted and resumed exports need a private copy anyway.
                // Hash that copy, then publish it by rename under its digest.
                try fm.createDirectory(at: blobsRoot, withIntermediateDirectories: true)
                let snapshot = blobsRoot.appendingPathComponent(UUID().uuidString)
                defer { try? fm.removeItem(at: snapshot) }
                try fm.copyItem(at: url, to: snapshot)
                guard try fm.attributesOfItem(atPath: snapshot.path)[.type] as? FileAttributeType == .typeRegular else {
                    throw BackupZipWriter.WriteError.sourceChanged(logicalPath)
                }
                digest = try Self.sha256OfFile(at: snapshot, expectedSize: size)
                if seen.contains(digest) { return .duplicate(sha256: digest, size: size) }
                let dest = blobURL(for: digest)
                try fm.createDirectory(at: dest.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                try fm.moveItem(at: snapshot, to: dest)
            }
        } catch let error as BackupZipWriter.WriteError {
            exportFailure = error
            throw error
        }

        seen.insert(digest)
        totalBytesStored += size
        blobIndex.append(BackupBlobIndexEntry(
            sha256: digest, size: size, path: logicalPath,
            sessionId: sessionId, mime: Self.mimeType(for: url)))
        return .stored(sha256: digest, size: size)
    }

    /// Offer in-memory bytes (used for generated content that never hits disk).
    @discardableResult
    func addData(_ data: Data, logicalPath: String, sessionId: String? = nil) throws -> Outcome {
        let size = Int64(data.count)
        if let maxFileBytes, size > maxFileBytes {
            skippedFiles += 1
            skippedBytes += size
            skippedPaths.append((logicalPath, size))
            return .skippedTooLarge(size: size)
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if seen.contains(digest) {
            return .duplicate(sha256: digest, size: size)
        }
        if let packageSink {
            try packageSink.addData(data, name: Self.packagePath(for: digest))
        } else {
            let dest = blobURL(for: digest)
            try fm.createDirectory(at: dest.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            try data.write(to: dest, options: .atomic)
        }
        seen.insert(digest)
        totalBytesStored += size
        blobIndex.append(BackupBlobIndexEntry(
            sha256: digest, size: size, path: logicalPath,
            sessionId: sessionId, mime: Self.mimeType(for: URL(fileURLWithPath: logicalPath))))
        return .stored(sha256: digest, size: size)
    }

    private func blobURL(for digest: String) -> URL {
        blobsRoot
            .appendingPathComponent(String(digest.prefix(2)), isDirectory: true)
            .appendingPathComponent(digest)
    }

    // MARK: - Hashing

    /// Same MBK1 framing and AAD as BackupCrypto.encryptFile. Hash the exact
    /// plaintext passed to seal and the bytes emitted for later ZIP validation.
    static func encryptBlob(at source: URL, to destination: URL, key: SymmetricKey,
                            path: String, expectedSHA256: String) throws -> String {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        try BackupCrypto.magic.write(to: destination, options: .withoutOverwriting)
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: destination) } }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try output.seekToEnd()
        var plain = SHA256()
        var cipher = SHA256()
        cipher.update(data: BackupCrypto.magic)
        var index = 0
        while true {
            try Task.checkCancellation()
            let done = try autoreleasepool { () -> Bool in
                guard let chunk = try input.read(upToCount: BackupCrypto.segmentSize),
                      !chunk.isEmpty else { return true }
                plain.update(data: chunk)
                let sealed = try AES.GCM.seal(chunk, using: key,
                                              authenticating: Data("\(path)#\(index)".utf8))
                guard let combined = sealed.combined else { throw BackupCrypto.CryptoError.corruptMember(path) }
                var length = UInt32(combined.count).bigEndian
                let header = Data(bytes: &length, count: 4)
                try output.write(contentsOf: header)
                try output.write(contentsOf: combined)
                cipher.update(data: header)
                cipher.update(data: combined)
                index += 1
                return false
            }
            if done { break }
        }
        let actual = plain.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == expectedSHA256 else { throw BackupZipWriter.WriteError.sourceChanged(path) }
        complete = true
        return cipher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Streaming SHA-256 — never loads the file into memory.
    ///
    /// Media offloads run to hundreds of MB and the app has a documented jetsam
    /// history from whole-file reads, so this reads in 1MB chunks regardless of
    /// file size.
    static func sha256OfFile(at url: URL, expectedSize: Int64? = nil) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var bytesRead: Int64 = 0
        while true {
            try Task.checkCancellation()
            // [T-backup-scan-jetsam] FileHandle.read returns AUTORELEASED
            // NSData. Without a per-chunk pool every 1MB chunk of a 400MB file
            // stays alive until the enclosing pool drains — the "streaming"
            // read still accumulated the whole file in memory, which is the
            // sawtooth footprint climb (500MB → 3.3GB) that ended in the
            // 2026-08-17 02:01 jetsam SIGKILL during a 22782-blob scan.
            let done = try autoreleasepool { () -> Bool in
                let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
                if chunk.isEmpty { return true }
                bytesRead += Int64(chunk.count)
                if let expectedSize, bytesRead > expectedSize {
                    throw BackupZipWriter.WriteError.sourceChanged(url.lastPathComponent)
                }
                hasher.update(data: chunk)
                return false
            }
            if done { break }
        }
        if let expectedSize, bytesRead != expectedSize {
            throw BackupZipWriter.WriteError.sourceChanged(url.lastPathComponent)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func mimeType(for url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "heic": return "image/heic"
        case "pdf": return "application/pdf"
        case "txt", "log": return "text/plain"
        case "md": return "text/markdown"
        case "json": return "application/json"
        case "zip": return "application/zip"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "wav": return "audio/wav"
        default: return nil
        }
    }
}

// MARK: - [T-backup-scan-jetsam] Memory-pressure governor

/// Backpressure for long backup scans. The 2026-08-17 02:01 jetsam kill showed
/// the exporter charging on through CRITICAL system memory pressure (footprint
/// 3.3GB) — nothing in the pipeline ever looked at the pressure signal. This
/// governor watches the kernel's memory-pressure source and lets the scan
/// loops brake between units of work:
///   • warning  → one short 50ms breather per unit, giving reclaim a chance
///   • critical → hold (250ms slices, up to 10s) until pressure drops
/// Checks are a lock-guarded enum read when pressure is normal, so the
/// steady-state cost per file is nil. Deliberately synchronous (Thread.sleep):
/// callers are the blocking scan loops on background threads, and holding that
/// exact thread is the point — the agent's main thread is untouched.
final class BackupMemoryGovernor {
    static let shared = BackupMemoryGovernor()

    private enum Level { case normal, warning, critical }
    private let lock = NSLock()
    private var level: Level = .normal
    private let source: DispatchSourceMemoryPressure

    private init() {
        source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical],
            queue: DispatchQueue.global(qos: .utility))
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let event = self.source.data
            let next: Level = event.contains(.critical) ? .critical
                : event.contains(.warning) ? .warning : .normal
            self.lock.lock()
            let prev = self.level
            self.level = next
            self.lock.unlock()
            if prev != next {
                logger.info("[Backup] memory pressure \(prev) → \(next)")
            }
        }
        source.activate()
    }

    private var currentLevel: Level {
        lock.lock(); defer { lock.unlock() }
        return level
    }

    /// Call between units of work (per file, per session). Blocks the calling
    /// background thread while the system reports critical pressure.
    func throttleIfNeeded(context: @autoclosure () -> String) {
        switch currentLevel {
        case .normal:
            return
        case .warning:
            Thread.sleep(forTimeInterval: 0.05)
        case .critical:
            let start = CFAbsoluteTimeGetCurrent()
            logger.warning("[Backup] PAUSE (\(context())) — system memory pressure critical; holding scan")
            while currentLevel == .critical,
                  CFAbsoluteTimeGetCurrent() - start < 10 {
                Thread.sleep(forTimeInterval: 0.25)
            }
            let waited = CFAbsoluteTimeGetCurrent() - start
            logger.warning("[Backup] RESUME (\(context())) after \(String(format: "%.1f", waited))s (pressure now \(currentLevel == .critical ? "still critical — proceeding slowly" : "relieved"))")
        }
    }
}
