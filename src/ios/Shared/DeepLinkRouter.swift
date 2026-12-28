import Foundation
import UIKit

private let deepLinkLog = AppLogger(category: "DeepLink")

/// Only controls the interactive terminal. Bot shell tools have their own policy.
enum TerminalEntry {
    static let unlockedKey = "interactiveTerminalUnlocked"
    static var isUnlocked: Bool { UserDefaults.standard.bool(forKey: unlockedKey) }
}

extension Notification.Name {
    static let openWebAppDeepLink = Notification.Name("openWebAppDeepLink")
}

/// All OS entry points wait for the same foreground lock evaluation. Pending
/// work lives in memory only and never contains an executable closure.
@MainActor
enum ExternalEntryGate {
    private static var pending: [URL] = []
    private static var recentlyHandled: [Int: Date] = [:]
    private static var shortcut: UIApplicationShortcutItem?
    private static var expiry: Task<Void, Never>?
    private static var checkShare = false
    private(set) static var generation = 0

    static func cancelPending() {
        generation &+= 1
        discard()
    }

    static var accessible: Bool {
        let lock = SessionLockStore.shared
        return !lock.appIsLocked && !lock.showPrivacyScreen &&
            UIApplication.shared.applicationState == .active
    }

    static func open(_ url: URL) {
        guard url.isFileURL || url.scheme == "psyche" else { return }
        // Never retain a terminal query (including a command) while locked.
        let intent = url.scheme == "psyche" && url.host == "open_terminal"
            ? (URL(string: "psyche://open_terminal") ?? url) : url
        // SwiftUI and the scene delegate can deliver the same event on
        // adjacent run-loop turns. Do not retain the URL after consumption.
        let now = Date()
        recentlyHandled = recentlyHandled.filter { now.timeIntervalSince($0.value) < 0.75 }
        if recentlyHandled[intent.hashValue] != nil { return }
        if !pending.contains(intent), pending.count < 16 { pending.append(intent) }
        resume()
    }

    @discardableResult
    static func open(_ item: UIApplicationShortcutItem) -> Bool {
        if accessible { return QuickActionRouter.shared.handle(item) }
        shortcut = item
        scheduleExpiry()
        return true
    }

    static func requestShare() {
        checkShare = true
        resume()
    }

    private static func scheduleExpiry() {
        guard expiry == nil else { return }
        expiry = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 120_000_000_000) }
            catch { return }
            cancelPending()
        }
    }

    private static func discard() {
        expiry?.cancel()
        expiry = nil
        pending.removeAll()
        shortcut = nil
        checkShare = false
    }

    static func resume() {
        guard accessible else {
            if !pending.isEmpty || shortcut != nil || checkShare { scheduleExpiry() }
            return
        }
        let urls = pending
        let item = shortcut
        let shouldCheckShare = checkShare
        discard()
        let shares = ShareCoordinator.shared
        if let item { QuickActionRouter.shared.handle(item) }
        if shouldCheckShare { shares.checkForPendingShare() }
        var attachments = [PendingShare.Item]()
        for url in urls {
            recentlyHandled[url.hashValue] = Date()
            if BackupOpenRouter.isBackupPackage(url) {
                if !BackupOpenRouter.handle(url) {
                    ShareFeedbackToast.show(AppLocalized("Could not open the file. Please try sharing it again."))
                }
            } else if ExternalFileImporter.canIngest(url) {
                if let file = ExternalFileImporter.stage(url) { attachments.append(file) }
                else { ShareFeedbackToast.show(AppLocalized("Could not open the file. Please try sharing it again.")) }
            } else {
                DeepLinkRouter.handle(url: url, shareCoordinator: shares)
            }
        }
        if !attachments.isEmpty {
            if let existing = SharedContainerStore.loadPendingShare(),
               Date().timeIntervalSince(existing.timestamp) < 300 {
                attachments.insert(contentsOf: existing.items, at: 0)
            }
            SharedContainerStore.savePendingShare(PendingShare(items: attachments, timestamp: Date()))
            shares.raisePendingShare()
        }
    }
}

enum DeepLinkRouter {

    @MainActor
    static func handle(url: URL, shareCoordinator: ShareCoordinator) {
        guard ExternalEntryGate.accessible, url.scheme == "psyche", let host = url.host else {
            deepLinkLog.info("ignored — non-psyche or missing host")
            return
        }
        let coord = DeepLinkCoordinator.shared

        switch host {
        case "share":
            // Funnel through ShareCoordinator so any leftover
            // fullScreenCover (gallery / WebApp / camera) is dismissed
            // before the share UI tries to surface.
            shareCoordinator.raisePendingShare()

        case "views":
            // Only one view route today; future ones land here.
            if url.path == "/alarm" {
                coord.showAlarmList = true
            }

        case "open_terminal":
            guard TerminalEntry.isUnlocked else { return }
            // A link is a navigation request. Never inject a URL into the PTY.
            coord.terminalInitCommand = nil
            coord.showTerminal = true

        case "open":
            openWebPage(url)

        case "session", "sessions":
            // `session/<id>` (legacy singular) and `sessions/<id>` (canonical,
            // matches psyche-sessions-cli) both route to the same place. Post
            // `.openSessionFromIntent` so we reuse the same code path the
            // App Intents flow uses — which already pops the navigation
            // stack back to root before opening the target session.
            let id = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !id.isEmpty, id.count <= 256, id != ".", id != "..",
                  !id.contains("/"), !id.contains("\0") else {
                deepLinkLog.info("\(host) URL missing id")
                return
            }
            NotificationCenter.default.post(
                name: .openSessionFromIntent,
                object: nil,
                userInfo: ["sessionId": id]
            )

        case "settings":
            handleSettings(url: url, coord: coord)

        default:
            deepLinkLog.info("unrecognized link")
        }
    }

    // MARK: - Settings sub-router

    @MainActor
    private static func handleSettings(url: URL, coord: DeepLinkCoordinator) {
        let segments = url.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0) }
        guard let head = segments.first else {
            // bare `psyche://settings`
            coord.pendingSettingsTarget = .home
            return
        }
        let arg = segments.count > 1 ? segments[1] : nil
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)

        switch head {
        case "providers":
            coord.pendingSettingsTarget = (arg?.isEmpty == false)
                ? .providerDetail(instanceId: arg!)
                : .providers

        case "models": coord.pendingSettingsTarget = .models

        case "usage", "usage-stats", "usage_stats":
            coord.pendingSettingsTarget = .usage

        case "skills":
            coord.pendingSettingsTarget = .skills

        // [T-ios-assistant-header-open-soul] Previously fell through to the
        // `default` branch and landed on Settings home, even though the Soul
        // screen exists — so a `psyche://settings/soul` link (or the agent
        // generating one) quietly under-delivered.
        case "soul":
            coord.pendingSettingsTarget = .soul

        case "tools":
            coord.pendingSettingsTarget = .tools

        // [T-mcp-oauth-deeplink] psyche://settings/mcp-servers/<serverId> —
        // jump straight to the server's edit form (Authorize button). The
        // AUTH_REQUIRED error from psyche-mcp-cli embeds this link. Server
        // names may be percent-encoded; url.path already decodes them.
        case "mcp-servers", "mcp_servers", "mcp":
            coord.pendingSettingsTarget = (arg?.isEmpty == false)
                ? .mcpServerDetail(serverId: arg!)
                : .mcpIntegrations

        case "memory":
            coord.pendingSettingsTarget = .memory

        case "storage":
            coord.pendingSettingsTarget = .storage

        case "mount-external", "mount_external", "mounts",
             "mounted-folders", "mounted_folders":
            coord.pendingSettingsTarget = .mountedFolders

        case "shared-folders", "shared_folders":
            coord.pendingSettingsTarget = .sharedFolders

        case "logs":
            // Optional ?tab=… selects the segmented control on the
            // Logs screen. Currently recognized: "logs" (default),
            // "config-audit". Unknown values fall back to the default.
            coord.pendingLogsTab = components?.queryItems?
                .first(where: { $0.name == "tab" })?.value
            coord.pendingSettingsTarget = .logs

        case "appearance":
            coord.pendingSettingsTarget = .appearance

        case "background":
            // [T-settings-focus-highlight] Optional `?focus=key=true,key2` —
            // parsing + decision logic lives in DeepLinkCoordinator so the
            // router (and every settings screen) stays free of `key=value` rules.
            coord.setFocus(rawQueryValue: components?.queryItems?
                .first(where: { $0.name == "focus" })?.value)
            coord.pendingSettingsTarget = .background

        case "about":
            coord.pendingSettingsTarget = .about

        case "permissions":
            coord.pendingSettingsTarget = .permissions

        case "environments":
            // `create_key` is the only required param. Missing
            // `create_value`/`create_note` default to empty so a link
            // like `…?create_key=GH_TOKEN&create_value=` (present-but-
            // empty) still opens the prefilled form. Without
            // `create_key`, plain navigation to the env vars list.
            let key = components?.queryItems?.first(where: { $0.name == "create_key" })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let key, !key.isEmpty {
                let value = components?.queryItems?.first(where: { $0.name == "create_value" })?.value ?? ""
                let note = components?.queryItems?.first(where: { $0.name == "create_note" })?.value ?? ""
                coord.openEnvironmentVariables(prefilling: .init(key: key, value: value, note: note))
            } else {
                coord.openEnvironmentVariables(prefilling: nil)
            }

        case "rootfs", "rootfs-management", "rootfs_management",
             "mirrors":
            // RootfsManagementView lives in its own sheet on iOS, not
            // inside the SettingsSheet stack. Mirrors live as a section
            // inside it, so /mirrors and /rootfs route to the same
            // destination, matching the Android implementation.
            coord.pendingRootfsManagement = true

        default:
            // Unknown path → land on Settings home instead of failing,
            // so an LLM-generated link still gets the user *somewhere*
            // they can browse from. Mirrors Android.
            deepLinkLog.info("unrecognized settings link")
            coord.pendingSettingsTarget = .home
        }
    }

    @MainActor
    private static func openWebPage(_ url: URL) {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let item = query.first(where: { $0.name == "id" }) {
            guard query.count == 1, let id = item.value, UUID(uuidString: id) != nil else { return }
            let generation = ExternalEntryGate.generation
            Task { @MainActor in
                let page = await ChatStore.shared.webAppShortcut(id: id)
                guard ExternalEntryGate.accessible, ExternalEntryGate.generation == generation else { return }
                guard let page else {
                    ShareFeedbackToast.show(AppLocalized("This page is no longer available."))
                    return
                }
                presentWebPage(page)
            }
            return
        }

        // Older shortcuts encode the scope and path in the link.
        let session = query.first(where: { $0.name == "session" })?.value
        guard let rawPath = query.first(where: { $0.name == "path" })?.value else { return }

        let scope: WebAppPathScope
        let ctx: String?
        let htmlPath: String

        if rawPath.hasPrefix("attachments/") {
            guard let sid = session, !sid.isEmpty else {
                deepLinkLog.warning("psyche://open path=attachments/… missing session")
                return
            }
            scope = .sessionAttachment
            ctx = sid
            htmlPath = String(rawPath.dropFirst("attachments/".count))
        } else if rawPath.hasPrefix("workspace/") {
            guard let sid = session, !sid.isEmpty else {
                deepLinkLog.warning("psyche://open path=workspace/… missing session")
                return
            }
            scope = .sessionWorkspace
            ctx = sid
            htmlPath = String(rawPath.dropFirst("workspace/".count))
        } else if rawPath.hasPrefix("shared:") {
            scope = .shared
            ctx = nil
            htmlPath = String(rawPath.dropFirst("shared:".count))
        } else if rawPath.hasPrefix("mount:") {
            // mount:<uuid>/<rest>
            let rest = rawPath.dropFirst("mount:".count)
            guard let slash = rest.firstIndex(of: "/") else {
                deepLinkLog.warning("psyche://open path=mount:… missing /<rest>")
                return
            }
            scope = .mount
            ctx = String(rest[..<slash])
            htmlPath = String(rest[rest.index(after: slash)...])
        } else {
            deepLinkLog.warning("psyche://open unknown path prefix")
            return
        }

        guard !htmlPath.isEmpty, !htmlPath.hasPrefix("/"),
              !htmlPath.split(separator: "/").contains(".."),
              !htmlPath.contains("\0"), !htmlPath.contains("\\") else { return }
        if scope == .mount, UUID(uuidString: ctx ?? "") == nil { return }
        if let ctx, scope == .sessionAttachment || scope == .sessionWorkspace {
            guard !ctx.contains("/"), ctx != ".", ctx != "..",
                  !SessionLockStore.shared.isVisuallyLocked(ctx) else { return }
        }
        let title = url.fragment.flatMap { $0.removingPercentEncoding } ?? ""
        let shortcut = WebAppShortcut(
            id: UUID().uuidString,
            htmlPath: htmlPath,
            pathScope: scope,
            scopeContext: ctx,
            title: title,
            iconRef: .preset("globe"),
            iconCachePath: nil,
            createdAt: Date(),
            sourceSessionId: (scope == .sessionAttachment || scope == .sessionWorkspace) ? ctx : nil
        )

        presentWebPage(shortcut)
    }

    @MainActor
    private static func presentWebPage(_ shortcut: WebAppShortcut) {
        guard shortcut.allowsLocalAccess else {
            ShareFeedbackToast.show(AppLocalized("This session is locked"))
            return
        }
        // The previous full-screen cover must finish dismissing first.
        NotificationCenter.default.post(name: .dismissAllImmersivePresentations, object: nil)
        let generation = ExternalEntryGate.generation
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard ExternalEntryGate.accessible, ExternalEntryGate.generation == generation,
                  shortcut.allowsLocalAccess else { return }
            NotificationCenter.default.post(
                name: .openWebAppDeepLink,
                object: nil,
                userInfo: ["shortcut": shortcut]
            )
        }
    }
}
