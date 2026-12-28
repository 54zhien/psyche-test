// The app and File Provider extension share directory visibility preferences
// through App Group defaults.

import Foundation

enum SharedFolderVisibility {
    /// The three top-level FileProvider subdirs we expose.
    /// Must match FileProviderExtension.topLevelSubdirs.
    static let allFolderNames: [String] = ["shared", "skills", "memory"]

    private static let appGroupID = "group.com.imzhien.psyche"
    private static let userDefaultsKeyPrefix = "fileProviderVisible."

    private static var store: UserDefaults {
        // Prefer the App Group suite so the FileProvider extension sees the
        // same values; fall back to standard if unavailable.
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    /// Whether the given folder name (e.g. "shared") is currently visible in Files.
    /// Defaults to `true` if no explicit value has been set.
    static func isVisible(_ name: String) -> Bool {
        let key = userDefaultsKeyPrefix + name
        // If the key doesn't exist, default to visible.
        if store.object(forKey: key) == nil {
            return true
        }
        return store.bool(forKey: key)
    }

    /// Update the visibility for a folder name. Caller is responsible for
    /// asking the FileProvider to re-enumerate afterwards.
    static func setVisible(_ name: String, to visible: Bool) {
        store.set(visible, forKey: userDefaultsKeyPrefix + name)
    }

    /// Names of all currently-visible folders.
    static var visibleFolderNames: Set<String> {
        Set(allFolderNames.filter { isVisible($0) })
    }
}
