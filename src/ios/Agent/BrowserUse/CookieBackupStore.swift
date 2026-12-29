import Foundation
import WebKit

private let logger = AppLogger(category: "CookieBackup")

/// The first browser WebView can recover a completely empty shared store
/// after a cold start. Once WebKit is active, its cookies are authoritative:
/// a missing login cookie can mean the site has just logged the user out.
/// Changes are mirrored to disk even between browser actions.
///
/// Storage is a **local file per domain**, deliberately not the Keychain: this
/// is a purely local anti-ITP cache, and we do NOT want the login state synced
/// across devices or uploaded to iCloud. Files live under Application Support
/// (unreachable from the guest rootfs so shell code can't read raw auth
/// cookies), get `completeUntilFirstUserAuthentication` file protection (system
/// at-rest encryption, unreadable before first unlock), and are marked
/// excluded-from-backup so they never migrate off this device. The Netscape
/// text is the file's content so the format stays the line-based industry
/// standard our own `set_cookies` already parses.
///
/// Bounded growth: a per-domain `lastVisit` map (a sibling file) is refreshed
/// on every navigate via `noteVisit`. A domain not visited for
/// `domainRetention` (30 days) has its backup dropped and stops being
/// restored — so the backup set tracks "domains actually used recently"
/// instead of growing without bound. Visits (real navigations), not the
/// re-injected cookies themselves, drive aging, so recovery can't keep a dead
/// domain alive forever.
@MainActor
final class CookieBackupStore: NSObject {
    static let shared = CookieBackupStore()

    /// Periodic fallback for browser actions. Store changes bypass the timer.
    static let syncInterval: TimeInterval = 60

    /// A domain unvisited for this long is dropped from the backup and no
    /// longer restored. Mirrors ITP's own 30-day window, but keyed on any
    /// real navigation (including agent-driven) rather than a user gesture.
    static let domainRetention: TimeInterval = 30 * 24 * 3600

    /// Hard cap on the number of backed-up domains. Beyond this, the
    /// oldest-visited domains are evicted regardless of the retention window.
    static let maxDomains = 1000

    /// All tabs wait for the same initialization before their first action.
    private var startupTask: Task<Void, Never>?
    private var editGeneration = 0
    private var clearsInFlight = 0
    private var pendingRestoreDomain: String?
    private var observedChange = false
    private var lastSyncAt: Date?
    private var syncing = false
    /// Keys persisted by the previous sync — used to only log the full
    /// backup listing when the set actually changed, so the 60s cadence
    /// doesn't flood the log with identical listings.
    private var lastLoggedKeys: Set<String> = []

    private struct BackupCookie: Codable {
        var name: String
        var value: String
        var domain: String
        var path: String
        /// Unix seconds; nil = session cookie.
        var expires: Double?
        var secure: Bool
        var httpOnly: Bool

        var key: String { "\(domain)|\(path)|\(name)" }

        /// Log-safe description: metadata only, never the value itself.
        var logLabel: String {
            var attrs: [String] = ["len=\(value.count)"]
            if let expires {
                attrs.append("exp=\(ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: expires)))")
            } else {
                attrs.append("SESSION")
            }
            if httpOnly { attrs.append("HttpOnly") }
            return "\(name)[\(attrs.joined(separator: " "))]"
        }

        init(name: String, value: String, domain: String, path: String,
             expires: Double?, secure: Bool, httpOnly: Bool) {
            self.name = name
            self.value = value
            self.domain = domain
            self.path = path
            self.expires = expires
            self.secure = secure
            self.httpOnly = httpOnly
        }

        init(from cookie: HTTPCookie) {
            name = cookie.name
            value = cookie.value
            domain = cookie.domain
            path = cookie.path
            expires = cookie.expiresDate?.timeIntervalSince1970
            secure = cookie.isSecure
            httpOnly = cookie.isHTTPOnly
        }

        func toHTTPCookie() -> HTTPCookie? {
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: name,
                .value: value,
                .domain: domain,
                .path: path,
            ]
            if secure { properties[.secure] = "TRUE" }
            if httpOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            if let expires {
                properties[.expires] = Date(timeIntervalSince1970: expires)
            }
            return HTTPCookie(properties: properties)
        }
    }

    /// Local backup directory: one `<registrable-domain>.txt` per domain plus
    /// a `.lastVisit.json` sibling. Created on demand; excluded from backup so
    /// the login state never leaves this device.
    private var backupDirURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory,
                                           in: .userDomainMask)[0]
            .appendingPathComponent("BrowserCookieBackup", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var mutable = dir
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? mutable.setResourceValues(values)
        }
        return dir
    }

    /// Backup file for a registrable domain. `.lastVisit.json` is reserved for
    /// the visit map, so a real domain literally named that (impossible — it
    /// has no dot-separated TLD form here) can't collide.
    private func cookieFileURL(domain: String) -> URL {
        backupDirURL.appendingPathComponent("\(domain).txt")
    }

    private var visitMapURL: URL {
        backupDirURL.appendingPathComponent(".lastVisit.json")
    }

    /// Group key for the per-domain backup file: the registrable domain
    /// (last two labels, leading dot stripped) so ".x.com", "x.com" and
    /// "api.x.com" cookies all land in `x.com.txt`.
    private static func registrableDomain(_ domain: String) -> String {
        let bare = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        let parts = bare.split(separator: ".")
        guard parts.count > 2 else { return bare }
        return parts.suffix(2).joined(separator: ".")
    }

    /// Record a real navigation to `url`'s registrable domain so its backup
    /// stays alive. Called from the navigate action; the visit — not the
    /// re-injected cookies — is what resets the retention clock.
    func noteVisit(url: URL?) {
        guard let host = url?.host else { return }
        let domain = Self.registrableDomain(host)
        var map = loadVisitMap()
        map[domain] = Date().timeIntervalSince1970
        persistVisitMap(map)
    }

    /// Run once per shared WebKit container, never once per tab or action.
    func start() {
        guard startupTask == nil else { return }
        let store = WKWebsiteDataStore.default().httpCookieStore
        store.add(self)
        startupTask = Task { @MainActor in
            if editGeneration == 0, lastSyncAt == nil {
                await restoreAtStartupIfEmpty(store)
            }
            await updateBackupIfNeeded()
        }
    }

    private func restoreAtStartupIfEmpty(_ store: WKHTTPCookieStore) async {
        guard await store.allCookies().isEmpty, editGeneration == 0, !observedChange else { return }
        let now = Date().timeIntervalSince1970
        let visits = loadVisitMap()
        var valid: [String: BackupCookie] = [:]
        for entry in loadBackup() {
            if let expiry = entry.expires, expiry <= now { continue }
            let domain = Self.registrableDomain(entry.domain)
            if let last = visits[domain], now - last > Self.domainRetention { continue }
            valid[entry.key] = entry
        }
        let domains = Set(valid.values.map { Self.registrableDomain($0.domain) })
        let retained = Set(domains.sorted { (visits[$0] ?? 0) > (visits[$1] ?? 0) }.prefix(Self.maxDomains))
        for entry in valid.values where retained.contains(Self.registrableDomain(entry.domain)) {
            guard editGeneration == 0 else { return }
            guard let cookie = entry.toHTTPCookie() else { continue }
            pendingRestoreDomain = cookie.domain
            await store.setCookie(cookie)
            // Undo an in-flight write cleared by Settings, but leave a cookie
            // from an unrelated domain alone.
            if pendingRestoreDomain == nil {
                await store.deleteCookie(cookie)
                return
            }
            pendingRestoreDomain = nil
        }
    }

    /// Settings deletes every cookie with this exact domain. Ignore a stale
    /// WebKit result for it, but keep cookies from sibling subdomains.
    func reconcileDomainAfterUserEdit(_ rawDomain: String) async {
        guard clearsInFlight == 0 else { return }
        editGeneration += 1
        if pendingRestoreDomain == rawDomain { pendingRestoreDomain = nil }
        let generation = editGeneration
        let live = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        guard generation == editGeneration else { return }
        let remaining = live.filter { $0.domain != rawDomain }
        let key = Self.registrableDomain(rawDomain)
        if !remaining.contains(where: { Self.registrableDomain($0.domain) == key }) {
            var visits = loadVisitMap()
            if visits.removeValue(forKey: key) != nil { persistVisitMap(visits) }
        }
        persistLiveCookies(remaining)
    }

    /// Invalidate the restore synchronously, before WebKit starts removeData.
    /// A setCookie already in flight will delete its own late write. Drop the
    /// disk copy now as well, in case the app exits before the callback.
    func beginClearAll() {
        clearsInFlight += 1
        invalidateBackup()
    }

    /// Called by removeData's completion. Keep sync suspended until the last
    /// outstanding clear finishes, including across overlapping requests.
    func forgetAll() {
        invalidateBackup()
        if clearsInFlight > 0 { clearsInFlight -= 1 }
        lastSyncAt = nil
        logger.info("cleared entire cookie backup (user cleared all website data)")
    }

    private func invalidateBackup() {
        editGeneration += 1
        pendingRestoreDomain = nil
        try? FileManager.default.removeItem(at: backupDirURL)
        try? FileManager.default.removeItem(at: legacyJSON)
    }

    /// One-way sync only. An empty running store is also authoritative.
    func syncIfNeeded() async {
        await startupTask?.value
        await updateBackupIfNeeded()
    }

    private func updateBackupIfNeeded() async {
        guard clearsInFlight == 0, !syncing else { return }
        if let last = lastSyncAt, Date().timeIntervalSince(last) < Self.syncInterval { return }
        syncing = true
        defer { syncing = false }
        repeat {
            lastSyncAt = Date()
            let generation = editGeneration
            let live = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            guard generation == editGeneration else { return }
            // A notification during the read invalidates that result.
            if lastSyncAt != nil { persistLiveCookies(live) }
        } while lastSyncAt == nil
    }

    private func persistLiveCookies(_ cookies: [HTTPCookie]) {
        let now = Date().timeIntervalSince1970
        let live = cookies.filter { ($0.expiresDate?.timeIntervalSince1970 ?? .infinity) > now }

        // Domains whose last real visit is older than the retention window are
        // aged out entirely: their backup is dropped and they are not
        // restored. A live cookie counts as an implicit visit (the store still
        // holds it because the page was just loaded), so an actively-used
        // domain never ages out even if navigate wasn't the triggering action.
        var visits = loadVisitMap()
        for cookie in live {
            visits[Self.registrableDomain(cookie.domain)] = now
        }
        var droppedDomains = Set(visits.filter { now - $0.value > Self.domainRetention }.keys)

        // Hard cap on the number of backed-up domains. If more than
        // `maxDomains` survive the time-based sweep, evict the oldest-visited
        // ones (never a domain that has a live cookie right now, which is
        // implicitly the freshest). Bounds the backup even if 1000+ distinct
        // domains are visited within the retention window.
        let liveDomains = Set(live.map { Self.registrableDomain($0.domain) })
        let survivors = visits.keys.filter { !droppedDomains.contains($0) }
        if survivors.count > Self.maxDomains {
            let evictable = survivors
                .filter { !liveDomains.contains($0) }
                .sorted { (visits[$0] ?? 0) < (visits[$1] ?? 0) }  // oldest first
            let overflow = survivors.count - Self.maxDomains
            for domain in evictable.prefix(overflow) {
                droppedDomains.insert(domain)
            }
        }
        for domain in droppedDomains { visits.removeValue(forKey: domain) }
        var snapshot: [String: BackupCookie] = [:]
        for cookie in live {
            let entry = BackupCookie(from: cookie)
            snapshot[entry.key] = entry
        }

        persistVisitMap(visits)
        persistBackup(Array(snapshot.values))
        // A legacy backup must never outlive an authoritative WebKit snapshot.
        try? FileManager.default.removeItem(at: legacyJSON)
        logBackupSummary(snapshot)
    }

    /// Log what the backup now contains, grouped per domain. The full listing
    /// is emitted only when the key set changed since the last sync; steady
    /// state logs a single concise line.
    private func logBackupSummary(_ merged: [String: BackupCookie]) {
        let keys = Set(merged.keys)
        let domains = Set(merged.values.map(\.domain))
        guard keys != lastLoggedKeys else {
            logger.info("backup unchanged: \(merged.count) cookie(s) across \(domains.count) domain(s)")
            return
        }
        lastLoggedKeys = keys

        logger.info("backup updated: \(merged.count) cookie(s) across \(domains.count) domain(s)")
        let byDomain = Dictionary(grouping: merged.values, by: \.domain)
        for (domain, entries) in byDomain.sorted(by: { $0.key < $1.key }) {
            let labels = entries.sorted { $0.name < $1.name }.map(\.logLabel)
            logger.info("  backup \(domain): \(labels.joined(separator: ", "))")
        }
    }

    // MARK: - Persistence (local per-domain Netscape cookies.txt files)

    private func loadBackup() -> [BackupCookie] {
        var entries: [BackupCookie] = []
        for (_, text) in allCookieFiles() {
            entries.append(contentsOf: Self.parseNetscape(text))
        }
        migrateLegacyJSONIfNeeded(into: &entries)
        return entries
    }

    private func persistBackup(_ entries: [BackupCookie]) {
        let byDomain = Dictionary(grouping: entries) { Self.registrableDomain($0.domain) }
        for (domain, cookies) in byDomain {
            let text = Self.renderNetscape(cookies)
            let url = cookieFileURL(domain: domain)
            // Skip rewriting a file whose content is unchanged — the 60s
            // cadence would otherwise re-encrypt every domain each tick.
            if let existing = try? String(contentsOf: url, encoding: .utf8), existing == text { continue }
            writeProtected(text, to: url, label: "\(domain).txt")
        }
        // Drop files for domains that no longer have any cookie (all expired),
        // so stale files don't resurrect on the next load.
        let liveNames = Set(byDomain.keys.map { "\($0).txt" })
        for (domain, _) in allCookieFiles() where !liveNames.contains("\(domain).txt") {
            try? FileManager.default.removeItem(at: cookieFileURL(domain: domain))
        }
    }

    /// Every `<domain>.txt` in the backup dir, keyed by registrable domain →
    /// Netscape text. The visit map (`.lastVisit.json`) is skipped by extension.
    private func allCookieFiles() -> [String: String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: backupDirURL,
                                                                  includingPropertiesForKeys: nil)) ?? []
        var result: [String: String] = [:]
        for file in files where file.pathExtension == "txt" {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else {
                logger.error("backup file unreadable: \(file.lastPathComponent) — skipping")
                continue
            }
            result[file.deletingPathExtension().lastPathComponent] = text
        }
        return result
    }

    private var legacyJSON: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BrowserCookieBackup.json")
    }

    /// Fold the pre-directory single-JSON backup in once, then delete it so no
    /// stale plaintext copy lingers. (The per-domain .txt files are the
    /// current format and are read directly by `allCookieFiles`.)
    private func migrateLegacyJSONIfNeeded(into entries: inout [BackupCookie]) {
        guard let data = try? Data(contentsOf: legacyJSON),
              let legacy = try? JSONDecoder().decode([BackupCookie].self, from: data) else { return }
        entries.append(contentsOf: legacy)
        try? FileManager.default.removeItem(at: legacyJSON)
        logger.info("migrated \(legacy.count) cookie(s) from legacy JSON backup")
    }

    private func loadVisitMap() -> [String: Double] {
        guard let data = try? Data(contentsOf: visitMapURL),
              let map = try? JSONDecoder().decode([String: Double].self, from: data) else { return [:] }
        return map
    }

    private func persistVisitMap(_ map: [String: Double]) {
        guard let data = try? JSONEncoder().encode(map),
              let text = String(data: data, encoding: .utf8) else { return }
        writeProtected(text, to: visitMapURL, label: ".lastVisit.json")
    }

    /// Atomic write with at-rest file protection (unreadable before first
    /// unlock). The directory is already excluded from backup.
    private func writeProtected(_ text: String, to url: URL, label: String) {
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: url.path)
        } catch {
            logger.error("failed to persist \(label): \(error.localizedDescription)")
        }
    }

    // MARK: - Netscape cookies.txt format

    /// Render cookies in Netscape cookies.txt format — the line-based
    /// industry standard consumed by curl/wget/yt-dlp and already accepted
    /// by our own `set_cookies` import. Fields are TAB-separated:
    ///   domain, includeSubdomains(TRUE/FALSE), path, secure(TRUE/FALSE),
    ///   expiry(unix seconds; 0 = session cookie), name, value
    /// HttpOnly uses curl's convention: the domain field is prefixed with
    /// `#HttpOnly_`.
    private static func renderNetscape(_ cookies: [BackupCookie]) -> String {
        var lines = ["# Netscape HTTP Cookie File", "# Written by Psyche CookieBackupStore — do not edit while the app runs", ""]
        for c in cookies.sorted(by: { ($0.domain, $0.path, $0.name) < ($1.domain, $1.path, $1.name) }) {
            let domainField = (c.httpOnly ? "#HttpOnly_" : "") + c.domain
            let includeSubdomains = c.domain.hasPrefix(".") ? "TRUE" : "FALSE"
            let secure = c.secure ? "TRUE" : "FALSE"
            let expiry = c.expires.map { String(Int($0)) } ?? "0"
            lines.append([domainField, includeSubdomains, c.path, secure, expiry, c.name, c.value]
                .joined(separator: "\t"))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func parseNetscape(_ text: String) -> [BackupCookie] {
        var result: [BackupCookie] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            var line = String(rawLine)
            var httpOnly = false
            if line.hasPrefix("#HttpOnly_") {
                httpOnly = true
                line = String(line.dropFirst("#HttpOnly_".count))
            } else if line.hasPrefix("#") {
                continue  // comment
            }
            let fields = line.components(separatedBy: "\t")
            guard fields.count == 7 else { continue }
            let expiry = Double(fields[4]) ?? 0
            var entry = BackupCookie(name: fields[5], value: fields[6],
                                     domain: fields[0], path: fields[2],
                                     expires: expiry > 0 ? expiry : nil,
                                     secure: fields[3] == "TRUE",
                                     httpOnly: httpOnly)
            // The includeSubdomains flag is redundant with the leading dot in
            // our writes, but honor it for hand-imported files: TRUE with a
            // bare domain means a domain cookie.
            if fields[1] == "TRUE" && !entry.domain.hasPrefix(".") {
                entry.domain = "." + entry.domain
            }
            result.append(entry)
        }
        return result
    }
}

extension CookieBackupStore: WKHTTPCookieStoreObserver {
    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor in
            // A logout can delete even the last cookie between two actions.
            self.observedChange = true
            self.lastSyncAt = nil
            await self.syncIfNeeded()
        }
    }
}
