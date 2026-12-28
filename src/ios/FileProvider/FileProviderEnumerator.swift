import FileProvider
import os.log

/// Enumerates the contents of a directory in the shared folder.
final class FileProviderEnumerator: NSObject, NSFileProviderEnumerator {
    private let containerItemIdentifier: NSFileProviderItemIdentifier
    private let recursive: Bool
    private static let log = OSLog(subsystem: "com.psyche.app.FileProvider", category: "Enumerator")

    init(containerItemIdentifier: NSFileProviderItemIdentifier, recursive: Bool = false) {
        self.containerItemIdentifier = containerItemIdentifier
        self.recursive = recursive
        super.init()
    }

    private let lifetime = Progress(totalUnitCount: 1)
    func invalidate() { lifetime.cancel() }

    // MARK: - Full enumeration (initial sync)

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        let items: [FileProviderItem]
        do { items = try listItems() } catch { observer.finishEnumeratingWithError(error); return }
        os_log("enumerateItems container=%{public}@ recursive=%d count=%d",
               log: Self.log, type: .info,
               containerItemIdentifier.rawValue, recursive ? 1 : 0, items.count)
        FPSyncTraceLog.log("enumerateItems id=\(containerItemIdentifier.rawValue) recursive=\(recursive) count=\(items.count)")
        observer.didEnumerate(items)
        observer.finishEnumerating(upTo: nil)
    }

    // MARK: - Change enumeration (incremental updates)

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from syncAnchor: NSFileProviderSyncAnchor) {
        let items: [FileProviderItem]
        do { items = try listItems() } catch { observer.finishEnumeratingWithError(error); return }
        let currentAnchor = buildSyncAnchor(items)
        os_log("enumerateChanges container=%{public}@ anchorMatch=%d itemCount=%d",
               log: Self.log, type: .info,
               containerItemIdentifier.rawValue,
               syncAnchor == currentAnchor ? 1 : 0,
               items.count)
        FPSyncTraceLog.log("enumerateChanges id=\(containerItemIdentifier.rawValue) anchorOld=\(Self.hex(syncAnchor.rawValue)) anchorNew=\(Self.hex(currentAnchor.rawValue)) match=\(syncAnchor == currentAnchor) count=\(items.count)")

        if syncAnchor == currentAnchor {
            observer.finishEnumeratingChanges(upTo: currentAnchor, moreComing: false)
            return
        }

        // External writes (iSH shell, FileBrowserView, etc.) cause the anchor to
        // change but we have no per-anchor history to compute a precise diff.
        //
        // Empirically, returning `.syncAnchorExpired` here causes iOS Files to
        // refuse re-enumeration in many cases — the container stays stuck on
        // its cached listing, which is the user-visible "writes don't appear"
        // bug. Instead, replay every current item via `didUpdate` and finish
        // with the new anchor: iOS dedups by itemIdentifier and refreshes
        // metadata for items that already existed, while picking up newly-
        // appeared ones. We can't report deletions this way, but in-app
        // deletions go through `deleteItem` (which signals directly) and
        // external deletions are handled by the AppGroupChangeWatcher's
        // periodic foreground reconciliation.
        observer.didUpdate(items)
        observer.finishEnumeratingChanges(upTo: currentAnchor, moreComing: false)
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler((try? listItems()).map { buildSyncAnchor($0) })
    }

    /// Hex-encode an 8-byte anchor for human-readable log lines. Falls back
    /// to a length tag for non-standard anchor sizes (shouldn't happen, but
    /// keeps the log line readable if framework changes the format).
    private static func hex(_ data: Data) -> String {
        if data.count == 8 {
            return data.map { String(format: "%02x", $0) }.joined()
        }
        return "len=\(data.count)"
    }

    // MARK: - Helpers

    /// True if `name` looks like a FileProvider framework-reserved identifier
    /// (e.g. "NSFileProviderTrashContainerItemIdentifier"). Such names must
    /// never appear as real filenames in providerRoot.
    private static func isReservedIdentifier(_ name: String) -> Bool {
        return name.hasPrefix("NSFileProvider") && name.hasSuffix("Identifier")
    }

    /// Names of metadata files/dirs that historically lived under providerRoot
    /// and must never be exposed to iOS Files. Even after migration to
    /// PsycheConfig/, a stale copy might still be around after upgrading —
    /// this list protects against that.
    private static let metadataBlacklist: Set<String> = [
        "mounted-folders.json",
        "logs",
    ]

    /// True if `name` is either a dotfile, reserved FP identifier, or a
    /// known metadata filename that must not appear in iOS Files.
    private static func isHiddenMetadata(_ name: String) -> Bool {
        if name.hasPrefix(".") { return true }
        if isReservedIdentifier(name) { return true }
        if metadataBlacklist.contains(name) { return true }
        return false
    }

    private func listItems() throws -> [FileProviderItem] {
        guard containerItemIdentifier != .trashContainer else { return [] }
        let root = FileProviderExtension.providerRoot
        let visible = SharedFolderVisibility.visibleFolderNames
        let fm = FileManager.default
        var directories = [containerItemIdentifier]
        var visited = Set<String>()
        var items: [FileProviderItem] = []
        while let parent = directories.popLast() {
            if lifetime.isCancelled { throw CancellationError() }
            let isRoot = parent == .rootContainer
            let directory: URL
            if isRoot { directory = root }
            else if let checked = FileProviderExtension.checkedURL(parent.rawValue) { directory = checked }
            else { continue }
            guard visited.insert(directory.standardizedFileURL.path).inserted else { continue }
            // Fail the page rather than publishing a partial snapshot as complete.
            guard visited.count <= 20_000 else { throw CocoaError(.fileReadTooLarge) }
            let children = try fm.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
            for url in children {
                if lifetime.isCancelled { throw CancellationError() }
                let name = url.lastPathComponent
                guard !Self.isHiddenMetadata(name), !isRoot || visible.contains(name),
                      let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      values.isSymbolicLink == false else { continue }
                guard items.count < 100_000 else { throw CocoaError(.fileReadTooLarge) }
                let item = FileProviderItem(url: url, parentIdentifier: parent)
                items.append(item)
                if recursive && values.isDirectory == true { directories.append(item.itemIdentifier) }
            }
        }
        return items
    }

    /// Build a compact, deterministic sync anchor from directory contents.
    /// Uses a fixed-size 8-byte representation to avoid exceeding the system's
    /// vendor-token size limit (which causes an assertion in FPXObserver).
    private func buildSyncAnchor(_ items: [FileProviderItem]) -> NSFileProviderSyncAnchor {

        // Base hash: item count (even 0 is fine — we still fold visibility in below).
        var hash: UInt64 = UInt64(items.count)

        // Mix the current visibility state into the anchor so toggling a
        // shared folder's "Show in Files app" switch causes iOS Files to
        // discard its cache and re-enumerate. Without this, the recursive
        // working-set path can keep returning stale entries even after the
        // non-recursive listItems() path has started filtering them out.
        for name in SharedFolderVisibility.allFolderNames {
            let isVisible = SharedFolderVisibility.visibleFolderNames.contains(name)
            hash = hash &* 31 &+ (isVisible ? 1 : 0)
            // Also fold in the name so adding new names later doesn't collide.
            for byte in name.utf8 {
                hash = hash &* 31 &+ UInt64(byte)
            }
        }

        for item in items {
            let mtime = item.contentModificationDate ?? Date.distantPast
            hash = hash &+ UInt64(bitPattern: Int64(mtime.timeIntervalSince1970 * 1000))
            // Mix in the identifier to detect renames
            for byte in item.itemIdentifier.rawValue.utf8 {
                hash = hash &* 31 &+ UInt64(byte)
            }
        }
        var hashBytes = hash
        return NSFileProviderSyncAnchor(Data(bytes: &hashBytes, count: 8))
    }

}
