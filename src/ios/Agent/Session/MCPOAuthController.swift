// Native MCP OAuth handles interactive authorization and stores the client
// secret and tokens in the local Keychain. The guest HTTP transport reads
// and refreshes them through a mode-0600 bridge file. Keep that file out of
// servers.json, sync fingerprints and cloud records.

import Foundation
import AuthenticationServices
import CryptoKit
import SafariServices
import Security
import UIKit

/// Discovery metadata is remote input. Check every network hop before
/// sending registration details or credentials, including redirects.
enum MCPOAuthTransport {
    static func permitted(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil else { return false }
        switch url.scheme?.lowercased() {
        case "https": return true
        case "http": return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        default: return false
        }
    }

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            guard let url = request.url, MCPOAuthTransport.permitted(url),
                  url.scheme == response.url?.scheme,
                  url.host?.lowercased() == response.url?.host?.lowercased(),
                  url.port == response.url?.port else { completionHandler(nil); return }
            completionHandler(request)
        }
    }

    static func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url, permitted(url) else { throw URLError(.appTransportSecurityRequiresSecureConnection) }
        return try await URLSession.shared.data(for: request, delegate: RedirectPolicy())
    }
}

/// Non-secret OAuth config stored inside servers.json (syncs with the server).
struct MCPOAuthConfig: Codable, Hashable {
    /// "static" = user-supplied client credentials (this implementation);
    /// "dynamic" reserved for discovery+DCR (design-only for now).
    var mode: String = "static"
    var clientId: String = ""
    var authorizationEndpoint: String = ""
    var tokenEndpoint: String = ""
    /// Space-separated scopes, e.g. "openid email https://www.googleapis.com/auth/calendar".
    var scopes: String?
    /// Custom redirect URI. Default psyche-mcp://oauth/callback; Google installed
    /// apps need the reversed-client-id scheme (com.googleusercontent.apps.X:/oauth2redirect).
    var redirectURI: String?
}

@MainActor
final class MCPOAuthController: NSObject, ObservableObject {
    static let shared = MCPOAuthController()

    private let logger = AppLogger(category: "MCPOAuth")
    private var activeSession: ASWebAuthenticationSession?
    private var schemeRequest: (id: UUID, reply: CheckedContinuation<URL, Error>)?
    private var authorizing = false
    /// Loopback path state (RFC 8252): local HTTP
    /// server + in-app Safari, same pattern as ClaudeOAuthManager /
    /// CodexOAuthManager. OAuthCallbackServer is the shared implementation
    /// from ClaudeOAuthManager.swift (internal — same target).
    private var callbackServer: OAuthCallbackServer?
    private weak var safariVC: SFSafariViewController?

    /// Fixed loopback port for MCP OAuth. Chosen clear
    /// of the ports the other managers hold: Claude 54545, Codex 1455,
    /// Gemini 8085, Antigravity 8086, OpenRouter 3000, xAI 56121.
    static let loopbackPort: UInt16 = 54546
    /// Default redirect: loopback HTTP (Google "Web application"/"Desktop"
    /// clients accept http://localhost:*; custom schemes they reject).
    /// A custom-scheme redirect (e.g. reversed Google iOS client id) still
    /// works — authorize() auto-falls back to ASWebAuthenticationSession
    /// when the redirect URI isn't http(s)://localhost|127.0.0.1.
    static let defaultRedirectURI = "http://localhost:\(loopbackPort)/callback"

    enum OAuthError: LocalizedError {
        case badConfig(String)
        case cancelled
        /// The user pressed Deny on the consent page. Kept
        /// apart from `exchangeFailed` so the UI can say something human
        /// instead of surfacing the raw `access_denied` OAuth code — a
        /// deliberate decision by the user is not a malfunction.
        case denied
        case exchangeFailed(String)

        var errorDescription: String? {
            switch self {
            case .badConfig(let m): return m
            case .cancelled: return AppLocalized("Authorization was cancelled.")
            case .denied: return AppLocalized("Access was not granted. You can try connecting again.")
            case .exchangeFailed(let m): return m
            }
        }
    }

    // MARK: - Keychain (non-synchronizable — secrets never ride iCloud)

    nonisolated private static let keychainService = "com.psyche.app.mcp-oauth"

    @discardableResult
    nonisolated private static func keychainSet(_ data: Data, account: String) -> Bool {
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var status = SecItemUpdate(match as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = match
            add.merge(attrs) { _, new in new }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        if status != errSecSuccess {
            AppLogger(category: "MCPOAuth").error("[Keychain] save failed account=\(account) status=\(status)")
        }
        return status == errSecSuccess
    }

    nonisolated private static func keychainGet(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    nonisolated private static func keychainDelete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Client secret

    static func setClientSecret(_ secret: String, server: String) {
        let account = "\(server)#secret"
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            keychainDelete(account: account)
        } else {
            keychainSet(Data(trimmed.utf8), account: account)
        }
    }

    static func clientSecret(server: String) -> String? {
        keychainGet(account: "\(server)#secret").flatMap { String(data: $0, encoding: .utf8) }
    }

    // MARK: - CLI-seeded client secret [T-mcp-cli-oauth-flags]

    /// `psyche-mcp-cli add --oauth-client-secret` can't reach the Keychain from
    /// the guest, so it seeds <mcp-servers>/oauth/<name>.secret. Import it
    /// into the Keychain (the authority) and delete the file. Called when the
    /// server's edit form opens and before authorize — the seed is a handoff,
    /// not a storage location. Returns true when a seed was imported.
    @discardableResult
    static func importPendingSecretIfAny(server: String) -> Bool {
        guard validServerName(server) else { return false }
        let url = AIChatViewModel.psycheMcpServersPersistentDir
            .appendingPathComponent("oauth", isDirectory: true)
            .appendingPathComponent("\(server).secret")
        guard let data = try? Data(contentsOf: url),
              let secret = String(data: data, encoding: .utf8)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !secret.isEmpty else { return false }
        guard keychainSet(Data(secret.utf8), account: "\(server)#secret"),
              clientSecret(server: server) == secret else { return false }
        try? FileManager.default.removeItem(at: url)
        AppLogger(category: "MCPOAuth").info("[SeedSecret] imported CLI-seeded client secret for '\(server)' into Keychain")
        return true
    }

    // MARK: - Token state

    struct StoredTokens: Codable {
        var accessToken: String
        var refreshToken: String?
        /// Epoch seconds; 0 = unknown.
        var expiresAt: TimeInterval
        var authorizedEndpoint: String? = nil
        var authorizedClientID: String? = nil
    }

    /// Write tokens back from a backup.
    ///
    /// Narrow entry point so the importer doesn't need `keychainSet` (private)
    /// widened for everyone. Takes the already-decoded blob so the importer
    /// never has to know this type's storage layout.
    static func restoreCredential(_ data: Data, server: String, isToken: Bool) -> KeychainCredentialWrite.Insertion {
        guard validServerName(server) else { return .failed }
        let account = server + (isToken ? "#tokens" : "#secret")
        return KeychainCredentialWrite.insertForRecovery(data, service: keychainService, account: account,
                                                        synchronizable: false)
    }

    static func restoreTokens(_ tokens: StoredTokens, server: String) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        keychainSet(data, account: "\(server)#tokens")
    }

    static func tokens(server: String) -> StoredTokens? {
        guard let data = keychainGet(account: "\(server)#tokens") else { return nil }
        return try? JSONDecoder().decode(StoredTokens.self, from: data)
    }

    static func isAuthorized(server: String) -> Bool {
        tokens(server: server) != nil
    }

    /// Sign out: drop Keychain tokens + the guest bridge file. Client secret is
    /// kept (it's configuration, not a session).
    static func signOut(server: String) {
        keychainDelete(account: "\(server)#tokens")
        if validServerName(server) { try? FileManager.default.removeItem(at: bridgeFileURL(server: server)) }
    }

    /// Full cleanup on server delete: secret + tokens + bridge file.
    static func purge(server: String) {
        keychainDelete(account: "\(server)#secret")
        signOut(server: server)
    }

    // MARK: - RFC 8707 resource indicator [T-mcp-oauth-resource]

    /// Canonical MCP server URI for the `resource` parameter (RFC 8707 §2,
    /// required by the MCP authorization spec in both authorization and
    /// token requests): absolute URI, fragment stripped, no trailing slash.
    /// Returns nil for empty/scheme-less values — the parameter is then
    /// simply omitted (older configs keep working).
    static func canonicalResourceURI(_ raw: String?) -> String? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if let hash = s.firstIndex(of: "#") { s = String(s[..<hash]) }
        while s.hasSuffix("/") { s.removeLast() }
        guard let url = URL(string: s), url.scheme != nil, url.host != nil else { return nil }
        return s
    }

    /// Resource URI for a configured server — reads the server's current
    /// `url` from MCPStore so authorize / bridge writes never disagree.
    private static func resourceURI(server: String) -> String? {
        canonicalResourceURI(MCPStore.shared.servers.first(where: { $0.id == server })?.url)
    }

    // MARK: - Guest bridge file

    nonisolated private static func validServerName(_ server: String) -> Bool {
        !server.isEmpty && server != "." && server != ".." &&
            !server.contains("/") && !server.contains("\\") && !server.contains("\0")
    }

    /// Host URL of the guest-visible token bridge for `server`
    /// (bind-mounted at /var/psyche/mcp-servers/oauth/<name>.json).
    nonisolated static func bridgeFileURL(server: String) -> URL {
        AIChatViewModel.psycheMcpServersPersistentDir
            .appendingPathComponent("oauth", isDirectory: true)
            .appendingPathComponent("\(server).json")
    }

    /// Write the bridge file the guest transport reads. Includes refresh
    /// material so the daemon can renew tokens without the app's help.
    /// [T-mcp-bridge-unreachable issue #380] Throws when the bridge file cannot be
    /// written OR cannot be read back, so an authorization is never reported as
    /// successful while the guest is unable to see the token.
    ///
    /// The failure this guards against is silent by construction: the host writes
    /// into its App Group and reports success, while the sandbox reads
    /// `/var/psyche/mcp-servers` — a symlink that a guest-created placeholder
    /// directory can shadow. Everything on the host side looks fine; the guest
    /// simply never finds a token and reports "not authorized" forever.
    private static func materializeBridge(server: String, oauth: MCPOAuthConfig, tokens: StoredTokens) throws {
        guard validServerName(server),
              let endpoint = URL(string: oauth.tokenEndpoint), MCPOAuthTransport.permitted(endpoint),
              tokens.authorizedEndpoint.map({ $0 == oauth.tokenEndpoint }) ?? true,
              tokens.authorizedClientID.map({ $0 == oauth.clientId }) ?? true else {
            throw OAuthError.badConfig(AppLocalized("Token Endpoint must be a valid https URL."))
        }
        var obj: [String: Any] = [
            "access_token": tokens.accessToken,
            "expires_at": Int(tokens.expiresAt),
            "token_endpoint": oauth.tokenEndpoint,
            "client_id": oauth.clientId,
        ]
        if let rt = tokens.refreshToken { obj["refresh_token"] = rt }
        if let secret = clientSecret(server: server), !secret.isEmpty {
            obj["client_secret"] = secret
        }
        // [T-mcp-oauth-resource] Ship the canonical resource URI so the
        // guest's refresh_token grant sends the same RFC 8707 parameter
        // without recomputing or hardcoding it.
        if let resource = resourceURI(server: server) {
            obj["resource"] = resource
        }
        let log = AppLogger(category: "MCPOAuth")
        let url = bridgeFileURL(server: server)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: obj)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            log.error("[Bridge] write failed")
            throw OAuthError.exchangeFailed(
                AppLocalized("Could not save the authorization for the sandbox to read.")
                + " (\(error.localizedDescription))"
            )
        }

        // Read back what was just written. A write that "succeeded" into a
        // directory the guest cannot reach is the #380 failure mode, and it is
        // indistinguishable from success unless the bytes are verified here.
        do {
            let readBack = try Data(contentsOf: url)
            guard let parsed = try JSONSerialization.jsonObject(with: readBack) as? [String: Any],
                  (parsed["access_token"] as? String) == tokens.accessToken else {
                throw OAuthError.exchangeFailed(
                    AppLocalized("The saved authorization could not be verified.")
                )
            }
        } catch let e as OAuthError {
            log.error("[Bridge] verify failed")
            throw e
        } catch {
            log.error("[Bridge] read-back failed")
            throw OAuthError.exchangeFailed(
                AppLocalized("The saved authorization could not be verified.")
                + " (\(error.localizedDescription))"
            )
        }
        // The read-back above uses the host URL it
        // just wrote, so it cannot fail in the #380 state. Verify through the
        // guest-visible path in the rootfs data tree as well.
        let guestDir = RootfsManager.shared.dataPath
            .appendingPathComponent(String(AIChatViewModel.psycheMcpServersLinuxDir.dropFirst()), isDirectory: true)
        if let problem = guestBridgeProblem(guestDir: guestDir, server: server, accessToken: tokens.accessToken) {
            log.error("[Bridge] guest cannot see the bridge")
            throw OAuthError.exchangeFailed(
                AppLocalized("The saved authorization could not be verified.") + " (\(problem))"
            )
        }
        log.info("[Bridge] materialized + verified for '\(server)' (expiresAt=\(Int(tokens.expiresAt)))")
    }

    /// Why the guest cannot read the bridge file at
    /// `guestDir` (the host location of `/var/psyche/mcp-servers`), or nil when
    /// it can. lstat, not stat: a guest-made real directory at that path is
    /// exactly the #380 shadow, and following links would hide the difference.
    /// A missing path is accepted: the rootfs has not been mounted yet, and the
    /// next mount links it to the persistent dir that already holds the file.
    private static func guestBridgeProblem(guestDir: URL, server: String, accessToken: String) -> String? {
        var st = stat()
        guard lstat(guestDir.path, &st) == 0 else {
            if errno == ENOENT { return nil }
            return "lstat \(guestDir.path) failed: errno=\(errno)"
        }
        guard (st.st_mode & S_IFMT) == S_IFLNK else {
            // Before the kernel boots, a real directory here (e.g. the legacy
            // pre-mount layout) is migrated and replaced by the link on the
            // next performMount, so the guest will still see the file.
            if !ISHKernel.shared.isBooted { return nil }
            return "\(guestDir.path) is not a link to the config dir (mode=0o\(String(st.st_mode & S_IFMT, radix: 8))); a guest-created directory is shadowing it"
        }
        let resolved = guestDir.resolvingSymlinksInPath().standardized.path
        let expected = AIChatViewModel.psycheMcpServersPersistentDir.resolvingSymlinksInPath().standardized.path
        guard resolved == expected else {
            return "\(guestDir.path) links to \(resolved), expected \(expected)"
        }
        let guestFile = guestDir
            .appendingPathComponent("oauth", isDirectory: true)
            .appendingPathComponent("\(server).json")
        guard let data = try? Data(contentsOf: guestFile),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (parsed["access_token"] as? String) == accessToken else {
            return "the token is not readable through \(guestFile.path)"
        }
        return nil
    }

    // MARK: - PKCE Authorization Code flow

    /// Run the interactive authorization for `server`. Presents the system
    /// auth sheet; on success stores tokens (Keychain) and materializes the
    /// guest bridge file.
    func authorize(server: String, oauth: MCPOAuthConfig) async throws {
        guard !authorizing, Self.validServerName(server) else { throw OAuthError.cancelled }
        authorizing = true
        defer { authorizing = false }
        try Task.checkCancellation()
        guard !oauth.clientId.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw OAuthError.badConfig(AppLocalized("Client ID is required."))
        }
        guard let authBase = URL(string: oauth.authorizationEndpoint),
              MCPOAuthTransport.permitted(authBase) else {
            throw OAuthError.badConfig(AppLocalized("Authorization Endpoint must be a valid https URL."))
        }
        guard let tokenURL = URL(string: oauth.tokenEndpoint), MCPOAuthTransport.permitted(tokenURL) else {
            throw OAuthError.badConfig(AppLocalized("Token Endpoint must be a valid https URL."))
        }
        let redirect = (oauth.redirectURI?.isEmpty == false ? oauth.redirectURI! : Self.defaultRedirectURI)
        guard let redirectURL = URL(string: redirect), let scheme = redirectURL.scheme else {
            throw OAuthError.badConfig(AppLocalized("Redirect URI is invalid."))
        }
        // Loopback redirect (the default) → local HTTP
        // server + in-app Safari (RFC 8252; what Google et al. accept).
        // Anything else (custom scheme) → ASWebAuthenticationSession fallback.
        let isLoopback = scheme == "http"
            && ["localhost", "127.0.0.1"].contains(redirectURL.host?.lowercased() ?? "")

        // PKCE verifier/challenge (RFC 7636, S256).
        let verifier = Self.randomURLSafe(length: 64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8)))
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let state = Self.randomURLSafe(length: 24)

        guard var comps = URLComponents(url: authBase, resolvingAgainstBaseURL: false) else {
            throw OAuthError.badConfig(AppLocalized("Authorization Endpoint must be a valid https URL."))
        }
        var items = comps.queryItems ?? []
        items.append(contentsOf: [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: oauth.clientId),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            // Ask for a refresh token where the provider supports these hints
            // (Google requires both; other providers ignore unknown params).
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ])
        // [T-mcp-oauth-resource] RFC 8707 Resource Indicator — the MCP auth
        // spec REQUIRES it on both the authorization and token requests,
        // valued as the MCP server's canonical URI. Servers that don't
        // understand it must ignore unknown parameters (RFC 6749 §3.1), so
        // this is a compatibility-safe addition.
        let resource = Self.resourceURI(server: server)
        if let resource {
            items.append(URLQueryItem(name: "resource", value: resource))
        }
        if let scopes = oauth.scopes, !scopes.trimmingCharacters(in: .whitespaces).isEmpty {
            items.append(URLQueryItem(name: "scope", value: scopes))
        }
        comps.queryItems = items
        guard let authURL = comps.url else {
            throw OAuthError.badConfig(AppLocalized("Could not build the authorization URL."))
        }

        logger.info("[Authorize] '\(server)' starting (endpointHost=\(authBase.host ?? "?"), mode=\(isLoopback ? "loopback" : "scheme:\(scheme)"))")
        let code: String
        if isLoopback {
            code = try await runLoopbackFlow(authURL: authURL, redirectURL: redirectURL, state: state)
        } else if scheme == "http" || scheme == "https" {
            // A public http(s) redirect can't be intercepted by a native app
            // (that's a web-app flow). Point the user at the loopback form.
            throw OAuthError.badConfig(AppLocalized("An http(s) Redirect URI must use localhost, e.g. \(Self.defaultRedirectURI)."))
        } else {
            code = try await runSchemeFlow(authURL: authURL, redirectURL: redirectURL, scheme: scheme, state: state)
        }

        // Token exchange.
        var form: [String: String] = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirect,
            "client_id": oauth.clientId,
            "code_verifier": verifier,
        ]
        if let secret = Self.clientSecret(server: server), !secret.isEmpty {
            form["client_secret"] = secret
        }
        // [T-mcp-oauth-resource] Same RFC 8707 parameter on the token request.
        if let resource {
            form["resource"] = resource
        }
        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = form.map { "\($0.key)=\(Self.formEncode($0.value))" }
            .joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await MCPOAuthTransport.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            logger.error("[Authorize] '\(server)' token exchange HTTP \((resp as? HTTPURLResponse)?.statusCode ?? -1)")
            throw OAuthError.exchangeFailed(AppLocalized("Token exchange failed."))
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = obj["access_token"] as? String, !access.isEmpty else {
            throw OAuthError.exchangeFailed(AppLocalized("Token endpoint returned no access_token."))
        }
        let expiresIn = min(31_536_000, max(0, (obj["expires_in"] as? NSNumber)?.doubleValue ?? 0))
        let stored = StoredTokens(
            accessToken: access,
            refreshToken: obj["refresh_token"] as? String,
            expiresAt: expiresIn > 0 ? Date().timeIntervalSince1970 + expiresIn : 0,
            authorizedEndpoint: oauth.tokenEndpoint,
            authorizedClientID: oauth.clientId
        )
        try Task.checkCancellation()
        guard Self.keychainSet(try JSONEncoder().encode(stored), account: "\(server)#tokens") else {
            throw OAuthError.exchangeFailed(AppLocalized("Unable to save credentials. Unlock your device and try again."))
        }
        try Self.materializeBridge(server: server, oauth: oauth, tokens: stored)
        logger.info("[Authorize] '\(server)' OK (hasRefresh=\(stored.refreshToken != nil), expiresIn=\(Int(expiresIn))s)")
    }

    // MARK: - Presentation flows

    /// RFC 8252 loopback: local HTTP server on the
    /// redirect URI's port/path + in-app Safari. Mirrors ClaudeOAuthManager.
    private func runLoopbackFlow(authURL: URL, redirectURL: URL, state: String) async throws -> String {
        // Defensive cleanup of a previous failed attempt.
        callbackServer?.stop()
        callbackServer = nil
        defer {
            callbackServer?.stop()
            callbackServer = nil
            safariVC?.dismiss(animated: true)
            safariVC = nil
        }
        guard let port = UInt16(exactly: redirectURL.port ?? Int(Self.loopbackPort)), port > 0 else {
            throw OAuthError.badConfig(AppLocalized("Redirect URI is invalid."))
        }
        let path = redirectURL.path.isEmpty ? "/callback" : redirectURL.path
        let server = OAuthCallbackServer(port: port, callbackPath: path, expectedState: state)
        callbackServer = server
        try server.start()

        presentSafari(url: authURL)
        let result: OAuthCallbackResult
        do {
            result = try await server.waitForCallback(timeout: 300)
        } catch OAuthCallbackFailure.denied {
            throw OAuthError.denied
        }
        guard result.state == state else {
            throw OAuthError.exchangeFailed(AppLocalized("State mismatch in the OAuth callback."))
        }
        return result.code
    }

    /// Custom-scheme fallback (e.g. Google iOS-client reversed client id).
    private func completeScheme(_ id: UUID, _ result: Result<URL, Error>) {
        guard let request = schemeRequest, request.id == id else { return }
        schemeRequest = nil
        let session = activeSession
        activeSession = nil
        if case .failure = result { session?.cancel() }
        request.reply.resume(with: result)
    }

    private func runSchemeFlow(authURL: URL, redirectURL: URL, scheme: String, state: String) async throws -> String {
        let id = UUID()
        let deadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 300_000_000_000) } catch { return }
            self?.completeScheme(id, .failure(OAuthError.cancelled))
        }
        defer { deadline.cancel() }
        let callbackURL: URL = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                schemeRequest = (id, cont)
                let session = ASWebAuthenticationSession(url: authURL, callbackURLScheme: scheme) { [weak self] url, _ in
                    Task { @MainActor in
                        if let url { self?.completeScheme(id, .success(url)) }
                        else { self?.completeScheme(id, .failure(OAuthError.cancelled)) }
                    }
                }
                session.presentationContextProvider = self
                session.prefersEphemeralWebBrowserSession = false
                activeSession = session
                if !session.start() {
                    completeScheme(id, .failure(OAuthError.exchangeFailed(AppLocalized("Could not present the authorization page."))))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.completeScheme(id, .failure(OAuthError.cancelled)) }
        }
        try Task.checkCancellation()
        guard callbackURL.scheme?.lowercased() == scheme.lowercased(),
              callbackURL.host?.lowercased() == redirectURL.host?.lowercased(),
              callbackURL.port == redirectURL.port, callbackURL.path == redirectURL.path else {
            throw OAuthError.badConfig(AppLocalized("Redirect URI is invalid."))
        }
        guard callbackURL.user == nil, callbackURL.password == nil, callbackURL.fragment == nil,
              let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems,
              items.filter({ $0.name == "state" }).count == 1,
              items.first(where: { $0.name == "state" })?.value == state else {
            throw OAuthError.exchangeFailed(AppLocalized("State mismatch in the OAuth callback."))
        }
        guard !items.contains(where: { $0.name == "error" }),
              items.filter({ $0.name == "code" }).count == 1,
              let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw OAuthError.denied
        }
        return code
    }

    /// Present the authorization page in in-app Safari, on top of whatever is
    /// currently presented (the MCP form sheet). Mirrors ClaudeOAuthManager.
    private func presentSafari(url: URL) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first,
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return }
        var topVC = root
        while let presented = topVC.presentedViewController { topVC = presented }
        let vc = SFSafariViewController(url: url)
        vc.delegate = self
        topVC.present(vc, animated: true)
        safariVC = vc
    }

    /// Re-materialize the bridge (e.g. after the user edits the client secret
    /// while already authorized, so the guest sees the new refresh material).
    static func refreshBridgeIfAuthorized(server: String, oauth: MCPOAuthConfig) {
        guard validServerName(server), let t = tokens(server: server) else { return }
        guard let endpoint = URL(string: oauth.tokenEndpoint), MCPOAuthTransport.permitted(endpoint),
              t.authorizedEndpoint.map({ $0 == oauth.tokenEndpoint }) ?? true,
              t.authorizedClientID.map({ $0 == oauth.clientId }) ?? true else {
            // Discard only the generated bridge. Keep credentials for reauthorization.
            try? FileManager.default.removeItem(at: bridgeFileURL(server: server))
            return
        }
        // [issue #380] Best-effort: this runs on a settings edit, not on an
        // authorization, so there is no result to report and nothing to abort.
        // It is still logged as an error — the same unreachable-bridge condition
        // that fails an authorize will fail here, and a silent catch is what made
        // #380 invisible in the first place.
        do {
            try materializeBridge(server: server, oauth: oauth, tokens: t)
        } catch {
            AppLogger(category: "MCPOAuth").error("[Bridge] refresh for '\(server)' failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Helpers

    private static func randomURLSafe(length: Int) -> String {
        let chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        return String((0..<length).compactMap { _ in chars.randomElement() })
    }

    private static func formEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

extension MCPOAuthController: SFSafariViewControllerDelegate {
    /// User closed Safari manually — stop the server, which resumes the
    /// in-flight waitForCallback with "cancelled" (OAuthCallbackServer.stop
    /// serializes against a racing successful callback, see its comments).
    nonisolated func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
        MainActor.assumeIsolated {
            callbackServer?.stop()
        }
    }
}

extension MCPOAuthController: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }
                .first ?? ASPresentationAnchor()
        }
    }
}
