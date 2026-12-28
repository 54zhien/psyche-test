import Foundation
import SQLite3
import Compression
import zlib

// MARK: - Minimal ZIP Reader (in-memory)

extension SkillStore {
    struct ZipEntry {
        let name: String
        let isDirectory: Bool
        let data: Data
    }

    /// Skill bundles are small. Bound both the compressed input and the
    /// cumulative decoded size before allocating buffers for archive entries.
    static let maxSkillArchiveBytes = 64 * 1024 * 1024
    private static let maxSkillEntryBytes = 16 * 1024 * 1024
    private static let maxSkillEntries = 4096

    static func readZipEntries(data: Data) throws -> [ZipEntry] {
        guard data.count >= 22, data.count <= maxSkillArchiveBytes else {
            throw SkillError.invalidArchive
        }
        var eocdOffset = -1
        let searchStart = max(0, data.count - 65557)
        for i in stride(from: data.count - 22, through: searchStart, by: -1) {
            if readU32(data, at: i) == 0x06054B50,
               i + 22 + Int(readU16(data, at: i + 20)) == data.count {
                eocdOffset = i
                break
            }
        }
        guard eocdOffset >= 0,
              readU16(data, at: eocdOffset + 4) == 0,
              readU16(data, at: eocdOffset + 6) == 0 else {
            throw SkillError.invalidArchive
        }

        let entryCount = Int(readU16(data, at: eocdOffset + 10))
        let cdSize = Int(readU32(data, at: eocdOffset + 12))
        let cdOffset = Int(readU32(data, at: eocdOffset + 16))
        guard entryCount > 0, entryCount <= maxSkillEntries,
              cdOffset <= eocdOffset, cdSize <= eocdOffset - cdOffset else {
            throw SkillError.invalidArchive
        }

        var entries: [ZipEntry] = []
        var names = Set<String>()
        var totalSize = 0
        var pos = cdOffset
        let cdEnd = cdOffset + cdSize
        for _ in 0..<entryCount {
            guard pos + 46 <= cdEnd, readU32(data, at: pos) == 0x02014B50 else {
                throw SkillError.invalidArchive
            }
            let flags = readU16(data, at: pos + 8)
            let method = readU16(data, at: pos + 10)
            let compSize = Int(readU32(data, at: pos + 20))
            let uncompSize = Int(readU32(data, at: pos + 24))
            let nameLen = Int(readU16(data, at: pos + 28))
            let extraLen = Int(readU16(data, at: pos + 30))
            let commentLen = Int(readU16(data, at: pos + 32))
            let attributes = readU32(data, at: pos + 38)
            let localOffset = Int(readU32(data, at: pos + 42))
            let next = pos + 46 + nameLen + extraLen + commentLen
            guard next <= cdEnd, nameLen > 0, flags & 1 == 0,
                  method == 0 || method == 8,
                  compSize <= maxSkillArchiveBytes, uncompSize <= maxSkillEntryBytes,
                  totalSize <= maxSkillArchiveBytes - uncompSize,
                  let name = String(data: data.subdata(in: (pos + 46)..<(pos + 46 + nameLen)),
                                    encoding: .utf8),
                  isSafeSkillArchivePath(name), names.insert(name).inserted else {
                throw SkillError.invalidArchive
            }
            // Unix symlinks and special files are never materialised.
            let fileType = (attributes >> 16) & 0xF000
            guard fileType == 0 || fileType == 0x8000 || fileType == 0x4000 else {
                throw SkillError.invalidArchive
            }
            totalSize += uncompSize
            pos = next
            let isDir = name.hasSuffix("/")
            guard localOffset + 30 <= cdOffset,
                  readU32(data, at: localOffset) == 0x04034B50,
                  readU16(data, at: localOffset + 8) == method else {
                throw SkillError.invalidArchive
            }
            let localNameLen = Int(readU16(data, at: localOffset + 26))
            let localExtraLen = Int(readU16(data, at: localOffset + 28))
            let nameStart = localOffset + 30
            let dataStart = nameStart + localNameLen + localExtraLen
            guard localNameLen == nameLen, dataStart <= cdOffset,
                  data.subdata(in: nameStart..<(nameStart + localNameLen)) ==
                    Data(name.utf8),
                  compSize <= cdOffset - dataStart else {
                throw SkillError.invalidArchive
            }
            let compressed = data.subdata(in: dataStart..<(dataStart + compSize))
            let contents: Data
            if isDir {
                guard uncompSize == 0 else { throw SkillError.invalidArchive }
                contents = Data()
            } else if method == 0 {
                guard compSize == uncompSize else { throw SkillError.invalidArchive }
                contents = compressed
            } else if uncompSize == 0 {
                contents = Data()
            } else {
                guard let decoded = decompress(compressed, expectedSize: uncompSize),
                      decoded.count == uncompSize else { throw SkillError.invalidArchive }
                contents = decoded
            }
            entries.append(ZipEntry(name: name, isDirectory: isDir, data: contents))
        }
        guard pos == cdEnd else { throw SkillError.invalidArchive }
        return entries
    }

    nonisolated static func isSafeSkillId(_ id: String) -> Bool {
        id.utf8.count <= 255 && !id.contains("/") && isSafeSkillArchivePath(id)
    }

    nonisolated static func isSafeSkillArchivePath(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\"),
              !name.contains("\0"), !name.contains(":") else { return false }
        let path = name.hasSuffix("/") ? String(name.dropLast()) : name
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.count <= 32 &&
            parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// Resolve existing parents as well as the leaf before writing a bundle.
    nonisolated static func skillArchiveDestination(_ relativePath: String, under root: URL) -> URL? {
        guard isSafeSkillArchivePath(relativePath), !relativePath.hasSuffix("/") else { return nil }
        let out = root.appendingPathComponent(relativePath)
        let base = root.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(root.lastPathComponent).standardizedFileURL.path
        guard root.resolvingSymlinksInPath().standardizedFileURL.path == base else { return nil }
        var probe = out
        let fm = FileManager.default
        while !fm.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            guard parent.path != probe.path else { return nil }
            probe = parent
        }
        let resolved = probe.standardizedFileURL.resolvingSymlinksInPath().path
        guard resolved == base || resolved.hasPrefix(base + "/") else { return nil }
        return out
    }

    private static func readU16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readU32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset]) |
        (UInt32(data[offset + 1]) << 8) |
        (UInt32(data[offset + 2]) << 16) |
        (UInt32(data[offset + 3]) << 24)
    }

    private static func decompress(_ data: Data, expectedSize: Int) -> Data? {
        guard expectedSize > 0, !data.isEmpty else { return nil }
        var decompressed = Data(count: expectedSize)
        let result = decompressed.withUnsafeMutableBytes { destPtr -> Int in
            data.withUnsafeBytes { srcPtr -> Int in
                compression_decode_buffer(
                    destPtr.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    expectedSize,
                    srcPtr.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    data.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard result == expectedSize else { return nil }
        decompressed.count = result
        return decompressed
    }
}
