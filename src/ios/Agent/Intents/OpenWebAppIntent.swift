import AppIntents
import Foundation

struct OpenWebAppIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Local Web Page"
    static var openAppWhenRun = true

    @Parameter(title: "Saved Page")
    var page: SavedWebPage

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let url = WebAppShortcut.localURL(id: page.id) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        ExternalEntryGate.open(url)
        return .result()
    }
}

struct SavedWebPage: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Saved Page")
    static var defaultQuery = SavedWebPageQuery()

    let id: String
    let title: String
    let symbol: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", image: .init(systemName: symbol))
    }

    @MainActor
    init?(_ shortcut: WebAppShortcut) {
        guard shortcut.allowsLocalAccess, UUID(uuidString: shortcut.id) != nil else { return nil }
        id = shortcut.id
        title = shortcut.title
        if case let .preset(icon) = shortcut.iconRef, icon.hasPrefix("category:"),
           let category = WebPageCategory(rawValue: String(icon.dropFirst("category:".count))) {
            symbol = category.symbol
        } else {
            symbol = "globe"
        }
    }
}

struct SavedWebPageQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [SavedWebPage] {
        var pages = [SavedWebPage]()
        for id in identifiers {
            if let shortcut = await ChatStore.shared.webAppShortcut(id: id),
               let page = await SavedWebPage(shortcut) {
                pages.append(page)
            }
        }
        return pages
    }

    func suggestedEntities() async throws -> [SavedWebPage] {
        Array(try await entities(matching: "").prefix(40))
    }

    func entities(matching string: String) async throws -> [SavedWebPage] {
        let rows = await ChatStore.shared.webAppShortcuts()
        return await MainActor.run {
            rows.compactMap { row in
                guard string.isEmpty || row.title.localizedCaseInsensitiveContains(string) else { return nil }
                return SavedWebPage(row)
            }
        }
    }
}

extension WebAppShortcut {
    // Only this opaque identifier leaves the app. Resolve the path again after unlock.
    static func localURL(id: String) -> URL? {
        guard UUID(uuidString: id) != nil else { return nil }
        return URL(string: "psyche://open?id=\(id)")
    }

    @MainActor
    var allowsLocalAccess: Bool {
        let locks = SessionLockStore.shared
        guard locks.permitsShortcut(sourceSessionId) else { return false }
        switch pathScope {
        case .sessionAttachment, .sessionWorkspace:
            guard let id = scopeContext, !id.isEmpty, id != ".", id != "..",
                  !id.contains("/"), !id.contains("\\"), !id.contains("\0") else { return false }
            return locks.permitsShortcut(id)
        case .shared, .mount:
            return true
        }
    }
}
