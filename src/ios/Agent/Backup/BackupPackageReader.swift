import Compression
import Foundation

/// Minimal read-side access to a `.psychebak` archive.
///
/// Scope is deliberately narrow: list entry names, and pull ONE small entry
/// (manifest / index) by name. It exists so stage 1's export can be verified —
/// the real importer is a later task and will need streaming extraction of
/// large blobs, which this does not attempt.
///
/// Why not reuse `SkillStore.readZipEntries`: that one decodes the entire
/// archive into `[ZipEntry]` in memory, which is right for a small skill bundle
/// and wrong for a backup that can run to gigabytes. This reads the central
/// directory by seeking, so listing a 2GB package costs a few KB.
enum BackupPackageReader {

    struct Entry {
        let name: String
        let compressedSize: Int
        let uncompressedSize: Int
        let isCompressed: Bool
        let localHeaderOffset: Int
    }

    enum ReaderError: LocalizedError {
        case notAZip
        case unsupportedCompression(UInt16)
        case entryNotFound(String)
        case truncated

        var errorDescription: String? {
            switch self {
            case .notAZip: return "Not a ZIP archive (no end-of-central-directory record)"
            case .unsupportedCompression(let m): return "Unsupported ZIP compression method \(m)"
            case .entryNotFound(let n): return "Entry not found in package: \(n)"
            case .truncated: return "Package is truncated"
            }
        }
    }

    /// Entry names, read from the central directory only.
    static func listEntries(at url: URL) throws -> [String] {
        try readCentralDirectory(at: url).map(\.name)
    }

    /// Read a single entry's bytes.
    ///
    /// `name` is matched on suffix as well as equality, because
    /// `NSFileCoordinator(.forUploading)` wraps the staging directory in an
    /// outer folder — entries arrive as `psychebak-<uuid>/manifest.json`, not
    /// bare `manifest.json`.
    static func readEntry(at url: URL, named name: String) throws -> Data? {
        let entries = try readCentralDirectory(at: url)
        guard let entry = entries.first(where: { $0.name == name || $0.name.hasSuffix("/" + name) })
        else { return nil }

        guard entry.compressedSize <= 64 * 1024 * 1024,
              entry.uncompressedSize <= 64 * 1024 * 1024 else { throw ReaderError.truncated }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        // Local file header: the name/extra field lengths there can differ from
        // the central directory's, so the data offset must be computed from the
        // LOCAL header rather than assumed.
        try handle.seek(toOffset: UInt64(entry.localHeaderOffset))
        guard let header = try handle.read(upToCount: 30), header.count == 30 else {
            throw ReaderError.truncated
        }
        let nameLen = Int(readU16(header, 26))
        let extraLen = Int(readU16(header, 28))
        try handle.seek(toOffset: UInt64(entry.localHeaderOffset + 30 + nameLen + extraLen))
        guard let raw = try handle.read(upToCount: entry.compressedSize),
              raw.count == entry.compressedSize else {
            throw ReaderError.truncated
        }

        if !entry.isCompressed { return raw }
        // Deflate — NSFileCoordinator's zips are typically stored, but handle
        // the compressed case so this doesn't silently return garbage.
        return try inflate(raw, expectedSize: entry.uncompressedSize)
    }

    // MARK: - Central directory

    /// Delegates to `BackupZipExtractor`, which parses the same structure.
    ///
    /// This used to be a second, byte-identical copy of that parser — and when
    /// ZIP64 support was added, the copy here was the one that mattered most:
    /// this type reads the MANIFEST, so a >4 GB package was rejected as "not a
    /// ZIP" before a restore could even begin. Two hand-rolled parsers of the
    /// same format will drift again, so there is now one.
    private static func readCentralDirectory(at url: URL) throws -> [Entry] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        do {
            return try BackupZipExtractor.centralDirectory(handle: handle).map {
                Entry(name: $0.name, compressedSize: $0.compressedSize,
                      uncompressedSize: $0.uncompressedSize,
                      isCompressed: $0.isCompressed,
                      localHeaderOffset: $0.localHeaderOffset)
            }
        } catch {
            // Keep this type's own error vocabulary: callers (and the rescue
            // path that falls back to a forward scan) branch on it.
            throw ReaderError.notAZip
        }
    }

    // MARK: - Inflate

    // MARK: - Forward scan (damaged central directory)

    /// One member recovered by scanning local file headers.
    struct ScannedEntry {
        let name: String
        let data: Data?
        /// Set when the member was located but its bytes could not be read
        /// (truncated payload, unsupported compression).
        let problem: String?
    }

    /// Recover what can be read by scanning `PK\03\04` local headers from the
    /// front of the file.
    ///
    /// Every other read path in this type goes through the central directory,
    /// which lives at the very END of a ZIP — so a truncated package (the most
    /// common real damage, and what a failed upload or a full disk produces)
    /// makes all of them fail at once. That is exactly the case rescue exists
    /// for, so it cannot depend on the structure most likely to be missing.
    ///
    /// ZIP is well suited to this: each member is stored independently and
    /// begins with a magic number, so the archive can be walked front-to-back
    /// with no index at all.
    ///
    /// Deliberately best-effort — it returns what it can and records why the
    /// rest failed, rather than throwing. A partial answer is the entire point.
    ///
    /// `maxBytes` caps how much is read per member so a corrupt length field
    /// cannot make this allocate wildly.
    static func forwardScan(at url: URL, maxBytes: Int = 8 * 1024 * 1024) -> [ScannedEntry] {
        guard maxBytes > 0, maxBytes <= 64 * 1024 * 1024,
              let handle = try? FileHandle(forReadingFrom: url),
              let length = try? handle.seekToEnd(), length <= UInt64(Int.max) else { return [] }
        defer { try? handle.close() }
        let end = Int(length)
        var out: [ScannedEntry] = []
        var recoveredBytes = 0
        var offset = 0
        while offset + 30 <= end, out.count < 16_384 {
            guard let start = nextLocalHeader(handle: handle, after: offset, end: end),
                  start + 30 <= end,
                  let header = read(handle, at: start, count: 30) else { break }
            let flags = readU16(header, 6)
            let method = readU16(header, 8)
            let compressed = Int(readU32(header, 18))
            let uncompressed = Int(readU32(header, 22))
            let nameLen = Int(readU16(header, 26))
            let extraLen = Int(readU16(header, 28))
            let dataStart = start + 30 + nameLen + extraLen
            guard nameLen > 0, dataStart <= end,
                  let nameData = read(handle, at: start + 30, count: nameLen),
                  let name = String(data: nameData, encoding: .utf8) else {
                offset = start + 4
                continue
            }
            let streamed = flags & 0x0008 != 0 && compressed == 0
            let payloadEnd = streamed
                ? (nextLocalHeader(handle: handle, after: dataStart, end: end) ?? end)
                : dataStart + compressed
            guard payloadEnd >= dataStart, payloadEnd <= end else {
                out.append(ScannedEntry(name: name, data: nil, problem: "payload truncated"))
                break
            }
            offset = max(payloadEnd, start + 4)
            let count = payloadEnd - dataStart
            if name.hasSuffix("/") { continue }
            guard count > 0, count <= maxBytes, uncompressed <= maxBytes,
                  recoveredBytes <= 64 * 1024 * 1024 - maxBytes,
                  let raw = read(handle, at: dataStart, count: count) else {
                out.append(ScannedEntry(name: name, data: nil, problem: "member exceeds recovery limit or is truncated"))
                continue
            }
            let contents: Data?
            if flags & 1 != 0 {
                contents = nil
            } else if method == 0 {
                contents = raw
            } else if method == 8 {
                contents = try? inflate(raw, expectedSize: uncompressed > 0 ? uncompressed : maxBytes)
            } else {
                contents = nil
            }
            if let contents, contents.count <= maxBytes {
                recoveredBytes += contents.count
                out.append(ScannedEntry(name: name, data: contents, problem: nil))
            } else {
                out.append(ScannedEntry(name: name, data: nil, problem: "could not decompress"))
            }
        }
        return out
    }

    private static func read(_ handle: FileHandle, at offset: Int, count: Int) -> Data? {
        guard offset >= 0, count >= 0 else { return nil }
        do {
            try handle.seek(toOffset: UInt64(offset))
            guard let data = try handle.read(upToCount: count), data.count == count else { return nil }
            return data
        } catch {
            return nil
        }
    }

    private static func nextLocalHeader(handle: FileHandle, after from: Int, end: Int) -> Int? {
        var offset = from
        while offset + 4 <= end {
            let count = min(64 * 1024, end - offset)
            guard let chunk = read(handle, at: offset, count: count) else { return nil }
            for i in 0..<(count - 3) where chunk[i] == 0x50 && chunk[i + 1] == 0x4B
                && chunk[i + 2] == 0x03 && chunk[i + 3] == 0x04 {
                return offset + i
            }
            offset += count - 3
        }
        return nil
    }

    private static func inflate(_ data: Data, expectedSize: Int) throws -> Data {
        // Raw deflate stream (no zlib header) — wrap for Compression's zlib
        // decoder via the raw algorithm.
        guard expectedSize > 0, expectedSize <= 64 * 1024 * 1024 else { throw ReaderError.truncated }
        var out = Data(count: expectedSize)
        let written: Int = out.withUnsafeMutableBytes { dst -> Int in
            data.withUnsafeBytes { src -> Int in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(d, max(expectedSize, 1), s, data.count,
                                                 nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0, written <= expectedSize else { throw ReaderError.unsupportedCompression(8) }
        out.removeSubrange(written...)
        return out
    }

    // MARK: - Little-endian helpers

    private static func readU16(_ d: Data, _ off: Int) -> UInt16 {
        let i = d.startIndex + off
        guard i + 1 < d.endIndex else { return 0 }
        return UInt16(d[i]) | (UInt16(d[i + 1]) << 8)
    }

    private static func readU32(_ d: Data, _ off: Int) -> UInt32 {
        let i = d.startIndex + off
        guard i + 3 < d.endIndex else { return 0 }
        return UInt32(d[i]) | (UInt32(d[i + 1]) << 8)
             | (UInt32(d[i + 2]) << 16) | (UInt32(d[i + 3]) << 24)
    }
}
