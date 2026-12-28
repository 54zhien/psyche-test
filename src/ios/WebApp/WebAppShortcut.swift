import Foundation

/// Persist relative paths because iOS can change the sandbox container URL.
enum WebAppPathScope: String, Codable, Hashable, Sendable {
    case sessionAttachment = "session_attachment"
    case sessionWorkspace = "session_workspace"
    case shared = "shared"
    case mount = "mount"
}

/// Decode icon references from existing shortcuts as well as current presets.
enum WebAppIconRef: Codable, Hashable, Sendable {
    case preset(String)
    case file(String)
    case htmlExtracted

    var encoded: String {
        switch self {
        case .preset(let name): return "preset:\(name)"
        case .file(let path):   return "file:\(path)"
        case .htmlExtracted:    return "html"
        }
    }

    init(encoded: String) {
        if encoded == "html" {
            self = .htmlExtracted
        } else if let p = encoded.dropPrefixIfPresent("preset:") {
            self = .preset(p)
        } else if let p = encoded.dropPrefixIfPresent("file:") {
            self = .file(p)
        } else {
            self = .preset("globe")
        }
    }
}

private extension String {
    func dropPrefixIfPresent(_ prefix: String) -> String? {
        guard hasPrefix(prefix) else { return nil }
        return String(dropFirst(prefix.count))
    }
}

struct WebAppShortcut: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var htmlPath: String
    var pathScope: WebAppPathScope
    var scopeContext: String?
    var title: String
    var iconRef: WebAppIconRef
    var iconCachePath: String?
    let createdAt: Date
    var sourceSessionId: String?

    init(
        id: String = UUID().uuidString,
        htmlPath: String,
        pathScope: WebAppPathScope,
        scopeContext: String? = nil,
        title: String,
        iconRef: WebAppIconRef,
        iconCachePath: String? = nil,
        createdAt: Date = Date(),
        sourceSessionId: String? = nil
    ) {
        self.id = id
        self.htmlPath = htmlPath
        self.pathScope = pathScope
        self.scopeContext = scopeContext
        self.title = title
        self.iconRef = iconRef
        self.iconCachePath = iconCachePath
        self.createdAt = createdAt
        self.sourceSessionId = sourceSessionId
    }
}
