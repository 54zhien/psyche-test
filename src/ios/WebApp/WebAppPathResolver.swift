import Foundation

enum WebAppPathResolver {
    struct Resolved {
        let htmlURL: URL
        let readAccessRoot: URL
    }

    enum ResolveError: Error {
        case missingContext, unknownMount, sourceMissing, escapesScope
    }

    @MainActor
    static func resolve(_ shortcut: WebAppShortcut) throws -> Resolved {
        let base: URL
        let readRoot: URL
        switch shortcut.pathScope {
        case .sessionAttachment, .sessionWorkspace:
            guard let sid = shortcut.scopeContext, !sid.isEmpty, sid != ".", sid != "..",
                  !sid.contains("/"), !sid.contains("\\"), !sid.contains("\0") else {
                throw ResolveError.missingContext
            }
            base = shortcut.pathScope == .sessionAttachment
                ? AIChatViewModel.psycheAttachmentsPersistentDir(for: sid)
                : AIChatViewModel.psycheWorkspacePersistentDir(for: sid)
            // HTML may reference assets in the sibling workspace or attachments directory.
            readRoot = base.deletingLastPathComponent()
        case .shared:
            base = AIChatViewModel.psycheSharedPersistentDir
            readRoot = base
        case .mount:
            guard let raw = shortcut.scopeContext, let mountID = UUID(uuidString: raw) else {
                throw ResolveError.missingContext
            }
            guard let url = MountedFoldersManager.shared.resolvedURL(for: mountID) else {
                throw ResolveError.unknownMount
            }
            base = url
            readRoot = url
        }

        // WebKit checks the real paths for both the target and the read grant.
        let folder = base.standardizedFileURL.resolvingSymlinksInPath()
        let root = readRoot.standardizedFileURL.resolvingSymlinksInPath()
        let file = base.appendingPathComponent(shortcut.htmlPath).standardizedFileURL.resolvingSymlinksInPath()
        guard file.path.hasPrefix(folder.path + "/"), file.path.hasPrefix(root.path + "/"),
              ["html", "htm"].contains(file.pathExtension.lowercased()) else {
            throw ResolveError.escapesScope
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { throw ResolveError.sourceMissing }
        return Resolved(htmlURL: file, readAccessRoot: root)
    }
}
