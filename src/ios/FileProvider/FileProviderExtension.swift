import FileProvider
import UniformTypeIdentifiers
import os.log

/// Replicated File Provider extension that exposes PsycheFileProvider/ to the system Files app.
/// Structure: Psyche → { memory, skills, shared }
/// Uses the modern NSFileProviderReplicatedExtension protocol (iOS 16+).
final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension {

    let domain: NSFileProviderDomain

    private static let log = OSLog(subsystem: "com.psyche.app.FileProvider", category: "Extension")

    /// Root directory for all FileProvider-visible files in the App Group container.
    static var providerRoot: URL {
        let fm = FileManager.default
        let container = fm.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.imzhien.psyche"
        ) ?? (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
              ?? fm.urls(for: .libraryDirectory, in: .userDomainMask).first!)
            .appendingPathComponent("PsycheAppGroupFallback", isDirectory: true)
        let url = container.appendingPathComponent("PsycheFileProvider", isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The three top-level subdirectories exposed via the FileProvider.
    static let topLevelSubdirs = ["memory", "skills", "shared"]

    /// Identifiers are relative paths. Never follow a guest-created link,
    /// including a link in an intermediate component or a dangling leaf.
    static func checkedURL(_ path: String, writable: Bool = false, creating: Bool = false) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let first = parts.first, topLevelSubdirs.contains(String(first)),
              !writable || (first == "shared" && parts.count > 1) else { return nil }
        var url = providerRoot
        let fm = FileManager.default
        for (index, part) in parts.enumerated() {
            let component = String(part)
            guard !component.isEmpty, !component.hasPrefix("."), !component.utf8.contains(0),
                  !(component.hasPrefix("NSFileProvider") && component.hasSuffix("Identifier")),
                  component != "mounted-folders.json", component != "logs" else { return nil }
            url.appendPathComponent(String(part))
            do {
                let attributes = try fm.attributesOfItem(atPath: url.path)
                guard let type = attributes[.type] as? FileAttributeType,
                      type == .typeDirectory || (index > 0 && index == parts.count - 1 && type == .typeRegular) else { return nil }
            } catch let error as CocoaError where creating && index == parts.count - 1 && (error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile) {
                return url
            } catch { return nil }
        }
        return url
    }

    static func destination(parent: NSFileProviderItemIdentifier, name: String) -> URL? {
        guard !name.contains("/") else { return nil }
        return checkedURL(parent.rawValue + "/" + name, writable: true, creating: true)
    }

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        super.init()
        let fm = FileManager.default
        let root = Self.providerRoot
        for sub in Self.topLevelSubdirs {
            try? fm.createDirectory(at: root.appendingPathComponent(sub, isDirectory: true),
                                    withIntermediateDirectories: true)
        }
        os_log("FileProviderExtension init — domain: %{public}@, providerRoot: %{public}@",
               log: Self.log, type: .info,
               domain.identifier.rawValue, root.path)

        let resolvedRoot = root.resolvingSymlinksInPath().path
        var rootSummaries: [String] = []
        for sub in Self.topLevelSubdirs {
            let dir = root.appendingPathComponent(sub, isDirectory: true)
            let count = (try? fm.contentsOfDirectory(atPath: dir.path).count) ?? -1
            rootSummaries.append("\(sub)=\(count)")
        }
        // [T-ios-fp-mac-bootcrash] Stamp every SUCCESSFUL launch with the app
        // version and the executable's mtime. The pre-main SIGILL launches
        // (TestFlight D8_ZguC2Ikr7Wl0fRI7Ubn, macOS 27 beta) can never log —
        // dyld dies before our code runs — so the diagnosis has to come from
        // the other side: the main app appends an "app-updated" line to this
        // same trace file when the bundle changes, and each init line here
        // carries the executable generation. If a .crash timestamp falls
        // between an "app-updated" line and the next init with a NEW exec
        // mtime, the bundle-replacement theory is confirmed from field data.
        let bundle = Bundle.main
        let ver = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        var execStamp = "?"
        if let execURL = bundle.executableURL,
           let mod = (try? fm.attributesOfItem(atPath: execURL.path))?[.modificationDate] as? Date {
            execStamp = ISO8601DateFormatter().string(from: mod)
        }
        let onMac = ProcessInfo.processInfo.isiOSAppOnMac
        FPSyncTraceLog.log("init domain=\(domain.identifier.rawValue) ver=\(ver)(\(build)) exec=\(execStamp) mac=\(onMac) providerRoot=\(root.path) resolved=\(resolvedRoot) [\(rootSummaries.joined(separator: " "))]")

        // [T-ios-fp-mac-bootcrash] Liveness heartbeat for the main app's
        // circuit breaker. Reaching this line means the appex bootstrapped —
        // dyld bound the entry stub and our code is running, which is exactly
        // what the pre-main SIGILL launches never achieve. The breaker in
        // PsycheApp arms a pending marker when it registers the domain and
        // clears it when it sees this heartbeat; registrations that never get
        // one are what trip it. Written for the CURRENT executable generation
        // so a new build always starts from a clean slate.
        FileProviderBootHealth.recordSuccessfulBoot(generation: execStamp)

        Self.recoverFakeTrashDirIfNeeded(root: root)
        Self.cleanupLegacyLogsDirIfNeeded(root: root)
        Self.cleanupLegacyMountedFoldersIfNeeded(root: root)
    }

    /// Delete leftover FileProvider extension log directories.
    /// Two historical locations exist:
    ///   1. `<providerRoot>/logs/` — original buggy location (leaked
    ///      into iOS Files).
    ///   2. `<App Group>/PsycheConfig/logs/` — second iteration; private
    ///      to the app, but still grew unbounded with one log file
    ///      written per FileProvider invocation.
    /// Both are now dead — the extension no longer writes any file
    /// logs (relies on `os_log` only), so we delete whatever is there.
    private static func cleanupLegacyLogsDirIfNeeded(root: URL) {
        let fm = FileManager.default

        // Location 1: under providerRoot (would leak into iOS Files).
        let inProvider = root.appendingPathComponent("logs", isDirectory: true)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: inProvider.path, isDirectory: &isDir), isDir.boolValue {
            try? fm.removeItem(at: inProvider)
        }

        // Location 2: under PsycheConfig (private but still pure cruft).
        if let container = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.com.imzhien.psyche") {
            let inConfig = container.appendingPathComponent("PsycheConfig/logs", isDirectory: true)
            if fm.fileExists(atPath: inConfig.path, isDirectory: &isDir), isDir.boolValue {
                try? fm.removeItem(at: inConfig)
            }
        }
    }

    /// Delete a residual `mounted-folders.json` file that the main app
    /// already migrated to `PsycheConfig/`. If both copies exist the main
    /// app prefers the current-location one and drops the legacy one,
    /// but if migration didn't run (e.g. extension launched first on a
    /// cold boot) we should still not expose the stale copy to Files.
    private static func cleanupLegacyMountedFoldersIfNeeded(root: URL) {
        let fm = FileManager.default
        let legacy = root.appendingPathComponent("mounted-folders.json")
        guard fm.fileExists(atPath: legacy.path) else { return }
        // Only delete if the canonical copy already exists under PsycheConfig —
        // otherwise we'd lose the data.
        guard let container = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.com.imzhien.psyche") else { return }
        let canonical = container.appendingPathComponent("PsycheConfig/mounted-folders.json")
        if fm.fileExists(atPath: canonical.path) {
            try? fm.removeItem(at: legacy)
        }
    }

    /// Clean up any leftover `NSFileProviderTrashContainerItemIdentifier`
    /// directory under providerRoot. Historical bug: `createItem` /
    /// `modifyItem` would happily use this literal string as a path
    /// component when iOS Files tried to move an item to trash, creating
    /// a real directory whose name collides with the system-reserved
    /// identifier. The framework then gets confused and paused syncing.
    ///
    /// Contents are moved into `shared/_recovered_trash/` so no data is
    /// lost, and the fake directory is removed.
    private static func recoverFakeTrashDirIfNeeded(root: URL) {
        let fm = FileManager.default
        let fakeTrash = root.appendingPathComponent("NSFileProviderTrashContainerItemIdentifier", isDirectory: true)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: fakeTrash.path, isDirectory: &isDir), isDir.boolValue else {
            return
        }

        let recovered = root.appendingPathComponent("shared/_recovered_trash", isDirectory: true)
        do {
            try fm.createDirectory(at: recovered, withIntermediateDirectories: true)
        } catch {
            return
        }

        if let entries = try? fm.contentsOfDirectory(atPath: fakeTrash.path) {
            for name in entries {
                let src = fakeTrash.appendingPathComponent(name)
                var dst = recovered.appendingPathComponent(name)
                var n = 1
                while fm.fileExists(atPath: dst.path) {
                    let ext = (name as NSString).pathExtension
                    let base = (name as NSString).deletingPathExtension
                    let candidate = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
                    dst = recovered.appendingPathComponent(candidate)
                    n += 1
                }
                try? fm.moveItem(at: src, to: dst)
            }
        }

        try? fm.removeItem(at: fakeTrash)
    }

    func invalidate() {
        os_log("FileProviderExtension invalidate", log: Self.log, type: .info)
    }

    // MARK: - Signal helper

    /// Notify the system that a container's contents changed so it re-enumerates.
    private func signalParent(_ parentIdentifier: NSFileProviderItemIdentifier) {
        NSFileProviderManager(for: domain)?.signalEnumerator(for: parentIdentifier) { error in
            if let error {
                os_log("signalEnumerator(%{public}@) error: %{public}@",
                       log: Self.log, type: .error,
                       parentIdentifier.rawValue, error.localizedDescription)
            }
        }
    }

    // MARK: - Item Lookup

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        os_log("item(for: %{public}@)", log: Self.log, type: .debug, identifier.rawValue)
        if identifier == .rootContainer {
            completionHandler(FileProviderItem(url: Self.providerRoot, parentIdentifier: .rootContainer, isRoot: true), nil)
            return Progress()
        }
        if identifier == .trashContainer {
            completionHandler(nil, NSFileProviderError(.noSuchItem))
            return Progress()
        }
        guard let url = Self.checkedURL(identifier.rawValue) else {
            completionHandler(nil, NSFileProviderError(.noSuchItem))
            return Progress()
        }
        let parentPath = (identifier.rawValue as NSString).deletingLastPathComponent
        let parentID = parentPath.isEmpty
            ? NSFileProviderItemIdentifier.rootContainer
            : NSFileProviderItemIdentifier(parentPath)
        completionHandler(FileProviderItem(url: url, parentIdentifier: parentID), nil)
        return Progress()
    }

    // MARK: - Enumeration

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier,
                    request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        os_log("enumerator(for: %{public}@)", log: Self.log, type: .info, containerItemIdentifier.rawValue)

        switch containerItemIdentifier {
        case .rootContainer:
            return FileProviderEnumerator(containerItemIdentifier: .rootContainer)
        case .workingSet:
            return FileProviderEnumerator(containerItemIdentifier: .rootContainer, recursive: true)
        case .trashContainer:
            return FileProviderEnumerator(containerItemIdentifier: .trashContainer)
        default:
            guard Self.checkedURL(containerItemIdentifier.rawValue) != nil else { throw NSFileProviderError(.noSuchItem) }
            return FileProviderEnumerator(containerItemIdentifier: containerItemIdentifier)
        }
    }

    // MARK: - Fetch Contents

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier,
                       version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        guard let url = Self.checkedURL(itemIdentifier.rawValue) else {
            completionHandler(nil, nil, NSFileProviderError(.noSuchItem))
            return Progress()
        }
        let parentPath = (itemIdentifier.rawValue as NSString).deletingLastPathComponent
        let parentID = parentPath.isEmpty
            ? NSFileProviderItemIdentifier.rootContainer
            : NSFileProviderItemIdentifier(parentPath)
        let item = FileProviderItem(url: url, parentIdentifier: parentID)

        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            completionHandler(nil, nil, NSFileProviderError(.noSuchItem))
            return Progress()
        }
        // The system consumes and removes the returned file. Use a single
        // temporary file so no otherwise-empty directory is left behind.
        var tempFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        if !url.pathExtension.isEmpty { tempFile = tempFile.appendingPathExtension(url.pathExtension) }
        do {
            try FileManager.default.copyItem(at: url, to: tempFile)
            completionHandler(tempFile, item, nil)
        } catch {
            try? FileManager.default.removeItem(at: tempFile)
            completionHandler(nil, nil, error)
        }
        return Progress()
    }

    // MARK: - Create Item

    /// Install `sourceURL` at `destURL` atomically: copy to a sibling temp
    /// file first, then swap it in. The old remove-then-copy sequence deleted
    /// the user's existing file before the copy even started, so a failed copy
    /// (disk full, provider-supplied temp URL gone, extension suspended) lost
    /// the original contents for good.
    private static func atomicInstall(from sourceURL: URL, to destURL: URL, replacing: Bool = true) throws {
        let fm = FileManager.default
        let sourceValues = try sourceURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard sourceValues.isRegularFile == true, sourceValues.isSymbolicLink == false else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let tmpURL = destURL.deletingLastPathComponent()
            .appendingPathComponent(".\(destURL.lastPathComponent).fp-tmp-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmpURL) }
        try fm.copyItem(at: sourceURL, to: tmpURL)
        do {
            if replacing && fm.fileExists(atPath: destURL.path) {
                _ = try fm.replaceItemAt(destURL, withItemAt: tmpURL)
            } else {
                try fm.moveItem(at: tmpURL, to: destURL)
            }
        } catch {
            try? fm.removeItem(at: tmpURL)
            throw error
        }
    }

    func createItem(basedOn itemTemplate: NSFileProviderItem,
                    fields: NSFileProviderItemFields,
                    contents url: URL?,
                    options: NSFileProviderCreateItemOptions = [],
                    request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        // Block creation directly under root — only the fixed subdirs live there.
        // Block creation under memory/ or skills/ (read-only trees).
        // Block creation under trashContainer — we do not support a trash and
        // must not let iOS Files materialize a directory named after the
        // system-reserved identifier in providerRoot.
        let parentRaw = itemTemplate.parentItemIdentifier.rawValue
        if itemTemplate.parentItemIdentifier == .rootContainer
            || itemTemplate.parentItemIdentifier == .trashContainer
            || parentRaw == "memory" || parentRaw.hasPrefix("memory/")
            || parentRaw == "skills" || parentRaw.hasPrefix("skills/") {
            completionHandler(nil, [], false,
                              NSError(domain: NSCocoaErrorDomain,
                                      code: NSFileWriteNoPermissionError))
            return Progress()
        }

        guard let destURL = Self.destination(parent: itemTemplate.parentItemIdentifier, name: itemTemplate.filename) else {
            completionHandler(nil, [], false, CocoaError(.fileWriteNoPermission))
            return Progress()
        }

        do {
            if itemTemplate.contentType == .folder {
                try FileManager.default.createDirectory(at: destURL, withIntermediateDirectories: false)
            } else if let sourceURL = url {
                try Self.atomicInstall(from: sourceURL, to: destURL, replacing: false)
            } else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            let item = FileProviderItem(url: destURL, parentIdentifier: itemTemplate.parentItemIdentifier)
            completionHandler(item, [], false, nil)
            signalParent(itemTemplate.parentItemIdentifier)
        } catch {
            completionHandler(nil, [], false, error)
        }
        return Progress()
    }

    // MARK: - Modify Item

    func modifyItem(_ item: NSFileProviderItem,
                    baseVersion version: NSFileProviderItemVersion,
                    changedFields: NSFileProviderItemFields,
                    contents newContents: URL?,
                    options: NSFileProviderModifyItemOptions = [],
                    request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let idRaw = item.itemIdentifier.rawValue

        // Block rename/move of the three fixed top-level subdirectories.
        if Self.topLevelSubdirs.contains(idRaw),
           changedFields.contains(.filename) || changedFields.contains(.parentItemIdentifier) {
            completionHandler(nil, [], false,
                              NSError(domain: NSCocoaErrorDomain,
                                      code: NSFileWriteNoPermissionError))
            return Progress()
        }

        // Block modifications to items under memory/ or skills/ (read-only).
        if idRaw.hasPrefix("memory/") || idRaw.hasPrefix("skills/") {
            completionHandler(nil, [], false,
                              NSError(domain: NSCocoaErrorDomain,
                                      code: NSFileWriteNoPermissionError))
            return Progress()
        }

        // Block moving items into the trash — we don't support a trash and
        // must not materialize a "NSFileProviderTrashContainerItemIdentifier"
        // directory in providerRoot. iOS Files will fall back to a hard
        // delete when it can't use the trash.
        if changedFields.contains(.parentItemIdentifier),
           item.parentItemIdentifier == .trashContainer {
            completionHandler(nil, [], false,
                              NSError(domain: NSCocoaErrorDomain,
                                      code: NSFileWriteNoPermissionError))
            return Progress()
        }

        guard let srcURL = Self.checkedURL(idRaw, writable: true) else {
            completionHandler(nil, [], false, CocoaError(.fileWriteNoPermission))
            return Progress()
        }

        do {
            var destURL = srcURL
            if changedFields.contains(.filename) || changedFields.contains(.parentItemIdentifier) {
                guard let target = Self.destination(parent: item.parentItemIdentifier, name: item.filename) else {
                    throw CocoaError(.fileWriteNoPermission)
                }
                destURL = target
                if srcURL != destURL {
                    try FileManager.default.moveItem(at: srcURL, to: destURL)
                }
            }

            if changedFields.contains(.contents) {
                do {
                    guard let newContents else { throw CocoaError(.fileReadNoSuchFile) }
                    guard (try destURL.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                    try Self.atomicInstall(from: newContents, to: destURL)
                } catch {
                    // A move may already have succeeded. Restore the old name
                    // when possible and notify both locations if it did not.
                    if destURL != srcURL {
                        try? FileManager.default.moveItem(at: destURL, to: srcURL)
                        let oldParent = (idRaw as NSString).deletingLastPathComponent
                        signalParent(oldParent.isEmpty ? .rootContainer : NSFileProviderItemIdentifier(oldParent))
                        signalParent(item.parentItemIdentifier)
                    }
                    throw error
                }
            }

            let resultItem = FileProviderItem(url: destURL, parentIdentifier: item.parentItemIdentifier)
            completionHandler(resultItem, [], false, nil)
            if destURL != srcURL {
                let oldParent = (idRaw as NSString).deletingLastPathComponent
                signalParent(oldParent.isEmpty ? .rootContainer : NSFileProviderItemIdentifier(oldParent))
            }
            signalParent(item.parentItemIdentifier)
        } catch {
            completionHandler(nil, [], false, error)
        }
        return Progress()
    }

    // MARK: - Delete Item

    func deleteItem(identifier: NSFileProviderItemIdentifier,
                    baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions = [],
                    request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        os_log("deleteItem id=%{public}@", log: Self.log, type: .info, identifier.rawValue)

        let idRaw = identifier.rawValue
        if Self.topLevelSubdirs.contains(idRaw)
            || idRaw.hasPrefix("memory/") || idRaw.hasPrefix("skills/") {
            completionHandler(NSError(domain: NSCocoaErrorDomain,
                                      code: NSFileWriteNoPermissionError))
            return Progress()
        }

        guard let url = Self.checkedURL(idRaw, writable: true, creating: true) else {
            completionHandler(CocoaError(.fileWriteNoPermission))
            return Progress()
        }
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                os_log("deleteItem removeItem error: %{public}@",
                       log: Self.log, type: .error, error.localizedDescription)
                completionHandler(error)
                return Progress()
            }
        }

        // Derive parent identifier and signal it to re-enumerate.
        let parentPath = (identifier.rawValue as NSString).deletingLastPathComponent
        let parentID = parentPath.isEmpty
            ? NSFileProviderItemIdentifier.rootContainer
            : NSFileProviderItemIdentifier(parentPath)
        completionHandler(nil)
        signalParent(parentID)
        return Progress()
    }
}
