import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Host side of a guest mount. FileManager handles package and hidden-file
/// policy. One lstat supplies the type and modification stamp without
/// resolving every component of every URL, or following a symlink out of
/// the tree. Entries are delivered immediately, including the root.
enum ISHHostFileTree {
    struct Entry {
        let path: String
        let status: stat

        private var kind: mode_t { status.st_mode & mode_t(S_IFMT) }
        var isDirectory: Bool { kind == mode_t(S_IFDIR) }
        var isRegular: Bool { kind == mode_t(S_IFREG) }
        var isLink: Bool { kind == mode_t(S_IFLNK) }
    }

    static func walk(
        at root: URL, linuxPrefix: String, options: FileManager.DirectoryEnumerationOptions,
        visit: (Entry) throws -> Void
    ) throws {
        let hostPath = root.path
        var info = stat()
        guard lstat(hostPath, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let first = Entry(path: linuxPrefix, status: info)
        try visit(first)
        guard first.isDirectory else { return }
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [], options: options
        ) else { throw CocoaError(.fileReadUnknown) }

        let base = hostPath.hasSuffix("/") ? hostPath : hostPath + "/"
        let offset = base.utf8.count
        let guest = linuxPrefix.hasSuffix("/") ? linuxPrefix : linuxPrefix + "/"
        func next(_ url: URL) throws {
            let path = url.path
            // iSH can remove an entry after readdir and before lstat.
            guard path.utf8.starts(with: base.utf8), lstat(path, &info) == 0 else { return }
            let suffix = String(decoding: path.utf8.dropFirst(offset), as: UTF8.self)
            let entry = Entry(path: guest + suffix, status: info)
            if entry.isLink { enumerator.skipDescendants() }
            try visit(entry)
        }
        while let object = enumerator.nextObject() {
            guard let url = object as? URL else { continue }
            #if canImport(ObjectiveC)
            try autoreleasepool { try next(url) }
            #else
            try next(url)
            #endif
        }
    }
}

/// Keep one pre-command index. The second pass only allocates paths for
/// changed files, never a second dictionary or a complete array of URLs.
struct ISHShellFileSnapshot: Sendable {
    private struct Stamp: Equatable, Sendable {
        let inode: UInt64
        let size: Int64
        let seconds: Int
        let nanoseconds: Int

        init(_ status: stat) {
            inode = UInt64(status.st_ino)
            size = Int64(status.st_size)
            #if canImport(Darwin)
            let modified = status.st_mtimespec
            #else
            let modified = status.st_mtim
            #endif
            seconds = modified.tv_sec
            nanoseconds = modified.tv_nsec
        }
    }

    private let root: URL
    private let linuxPrefix: String
    private let stamps: [Data: Stamp]

    init(at root: URL, linuxPrefix: String) throws {
        self.root = root
        self.linuxPrefix = linuxPrefix
        var files: [Data: Stamp] = [:]
        try Self.scan(at: root, linuxPrefix: linuxPrefix) { path, stamp in
            files[Data(path.utf8)] = stamp
        }
        stamps = files
    }

    func changedPaths() throws -> [String] {
        var paths: [String] = []
        try Self.scan(at: root, linuxPrefix: linuxPrefix) { path, stamp in
            // A rename over an existing file can keep its size and mtime.
            if stamps[Data(path.utf8)] != stamp { paths.append(path) }
        }
        return paths.sorted()
    }

    private static func scan(at root: URL, linuxPrefix: String, visit: (String, Stamp) -> Void) throws {
        try Task.checkCancellation()
        do {
            try ISHHostFileTree.walk(at: root, linuxPrefix: linuxPrefix,
                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) { entry in
                try Task.checkCancellation()
                guard entry.isRegular else { return }
                visit(entry.path, Stamp(entry.status))
            }
        } catch let error as POSIXError where error.code == .ENOENT {
            // First use: the command may be the one that creates the root.
        }
    }
}
