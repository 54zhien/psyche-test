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
        guard lstat(hostPath, &info) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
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
