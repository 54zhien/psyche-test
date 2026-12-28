import Foundation

@MainActor
enum WebAppPathClassifier {
    struct Classified {
        let scope: WebAppPathScope
        let scopeContext: String?
        let htmlPath: String
    }

    static func classify(hostURL: URL) -> Classified? {
        guard hostURL.isFileURL, ["html", "htm"].contains(hostURL.pathExtension.lowercased()) else { return nil }
        let path = hostURL.standardizedFileURL.resolvingSymlinksInPath().path

        func relative(to root: URL) -> String? {
            let prefix = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
            guard path.hasPrefix(prefix), path.count > prefix.count else { return nil }
            return String(path.dropFirst(prefix.count))
        }

        if let file = relative(to: AIChatViewModel.psychePersistentBase) {
            let parts = file.split(separator: "/", maxSplits: 2)
            guard parts.count == 3 else { return nil }
            let scope: WebAppPathScope
            switch parts[1] {
            case "attachments": scope = .sessionAttachment
            case "workspace": scope = .sessionWorkspace
            default: return nil
            }
            return Classified(scope: scope, scopeContext: String(parts[0]), htmlPath: String(parts[2]))
        }
        if let file = relative(to: AIChatViewModel.psycheSharedPersistentDir) {
            return Classified(scope: .shared, scopeContext: nil, htmlPath: file)
        }

        let manager = MountedFoldersManager.shared
        for entry in manager.entries {
            if let root = manager.resolvedURL(for: entry.id), let file = relative(to: root) {
                return Classified(scope: .mount, scopeContext: entry.id.uuidString, htmlPath: file)
            }
        }
        return nil
    }
}
